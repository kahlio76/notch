import XCTest
@testable import NotchCore

final class CallTests: XCTestCase {
    private func json(_ text: String) -> [String: Any] {
        try! JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any]
    }

    private func sent(_ actions: [DiscordSession.Action]) -> [String] {
        actions.compactMap {
            guard case .send(let body) = $0 else { return nil }
            return [body["cmd"] as? String, body["evt"] as? String].compactMap { $0 }.joined(separator: " ")
        }
    }

    private let channel = #"{"cmd":"GET_SELECTED_VOICE_CHANNEL","data":{"id":"9","name":"Lounge","voice_states":[{"nick":"Sam","user":{"id":"1","username":"sam1","avatar":"abc"},"voice_state":{"self_mute":false}},{"nick":null,"user":{"id":"2","username":"alex","global_name":"Alex","avatar":null},"voice_state":{"self_mute":true}}]}}"#

    private func inCall() -> DiscordSession {
        var session = DiscordSession(token: "t")
        _ = session.receive(json(channel))
        return session
    }

    func testFrameRoundTrip() {
        let data = DiscordFrame.encode(opcode: 1, ["a": "é"])
        let header = DiscordFrame.header(data.prefix(8))
        XCTAssertEqual(header?.opcode, 1)
        XCTAssertEqual(header?.length, data.count - 8)
        XCTAssertNil(DiscordFrame.header(Data([1, 0, 0])))
        XCTAssertNil(DiscordFrame.header(Data([1, 0, 0, 0, 255, 255, 255, 255])))
    }

    func testSignIn() {
        var fresh = DiscordSession(token: nil)
        guard case .needsAuthorization? = fresh.receive(json(#"{"cmd":"DISPATCH","evt":"READY","data":{}}"#)).first else { return XCTFail() }
        guard case .exchange(let code)? = fresh.receive(json(#"{"cmd":"AUTHORIZE","data":{"code":"xyz"}}"#)).first else { return XCTFail() }
        XCTAssertEqual(code, "xyz")
        var known = DiscordSession(token: "t")
        XCTAssertEqual(sent(known.receive(json(#"{"cmd":"DISPATCH","evt":"READY","data":{}}"#))), ["AUTHENTICATE"])
        XCTAssertEqual(sent(known.receive(json(#"{"cmd":"AUTHENTICATE","data":{"user":{"id":"1"}}}"#))),
                       ["SUBSCRIBE VOICE_CHANNEL_SELECT", "GET_SELECTED_VOICE_CHANNEL"])
        guard case .tokenRejected? = known.receive(json(#"{"cmd":"AUTHENTICATE","evt":"ERROR","data":{"code":4009}}"#)).first else { return XCTFail() }
    }

    func testJoiningListsPeopleAndSubscribes() {
        var session = DiscordSession(token: "t")
        XCTAssertEqual(sent(session.receive(json(channel))).count, 5)
        XCTAssertEqual(session.call?.title, "Lounge")
        XCTAssertEqual(session.call?.people.map(\.name), ["Sam", "Alex"])
        XCTAssertEqual(session.call?.people.map(\.muted), [false, true])
        XCTAssertNotNil(session.call?.people[0].avatar)
        XCTAssertNil(session.call?.people[1].avatar)
        // Asking again in the same channel doesn't subscribe twice.
        XCTAssertTrue(sent(session.receive(json(channel))).isEmpty)
    }

    func testSpeakingAndSpotlight() {
        var session = inCall()
        _ = session.receive(json(#"{"cmd":"DISPATCH","evt":"SPEAKING_START","data":{"user_id":"1"}}"#))
        XCTAssertEqual(session.call?.spotlight.map(\.name), ["Sam"])
        // Muting or renaming someone mid-sentence keeps them lit.
        _ = session.receive(json(#"{"cmd":"DISPATCH","evt":"VOICE_STATE_UPDATE","data":{"nick":"Sammy","user":{"id":"1","username":"sam1"}}}"#))
        XCTAssertEqual(session.call?.people[0].speaking, true)
        _ = session.receive(json(#"{"cmd":"DISPATCH","evt":"SPEAKING_STOP","data":{"user_id":"1"}}"#))
        XCTAssertEqual(session.call?.people.contains(where: \.speaking), false)
        XCTAssertEqual(session.call?.spotlight.map(\.name), ["Sammy"])
    }

    func testPeopleComeAndGo() {
        var session = inCall()
        _ = session.receive(json(#"{"cmd":"DISPATCH","evt":"VOICE_STATE_CREATE","data":{"nick":"Jo","user":{"id":"3","username":"jo"}}}"#))
        XCTAssertEqual(session.call?.people.count, 3)
        _ = session.receive(json(#"{"cmd":"DISPATCH","evt":"VOICE_STATE_DELETE","data":{"user":{"id":"1","username":"sam1"}}}"#))
        XCTAssertEqual(session.call?.people.map(\.name), ["Alex", "Jo"])
        XCTAssertEqual(sent(session.receive(json(#"{"cmd":"DISPATCH","evt":"VOICE_CHANNEL_SELECT","data":{"channel_id":null}}"#))).count, 5)
        XCTAssertNil(session.call)
    }

    func testAnnouncesOthersButNotYou() {
        func names(_ actions: [DiscordSession.Action]) -> [String] {
            actions.compactMap {
                switch $0 {
                case .joined(let person): return "+" + person.name
                case .left(let person): return "-" + person.name
                default: return nil
                }
            }
        }
        func state(_ event: String, _ id: String, _ name: String) -> [String: Any] {
            json(#"{"cmd":"DISPATCH","evt":"VOICE_STATE_\#(event)","data":{"nick":"\#(name)","user":{"id":"\#(id)","username":"x"}}}"#)
        }
        var session = DiscordSession(token: "t")
        _ = session.receive(json(#"{"cmd":"AUTHENTICATE","data":{"user":{"id":"1"}}}"#))
        // People already there when you join aren't news.
        XCTAssertEqual(names(session.receive(json(channel))), [])
        XCTAssertEqual(names(session.receive(state("CREATE", "3", "Jo"))), ["+Jo"])
        XCTAssertEqual(names(session.receive(state("UPDATE", "3", "Jo"))), [])
        XCTAssertEqual(names(session.receive(state("DELETE", "3", "Jo"))), ["-Jo"])
        XCTAssertEqual(names(session.receive(state("DELETE", "3", "Jo"))), [])
        XCTAssertEqual(names(session.receive(state("DELETE", "1", "Me"))), [])
        XCTAssertEqual(names(session.receive(state("CREATE", "1", "Me"))), [])
    }

    func testSpeechGateBridgesShortGaps() {
        var gate = SpeechGate(hold: 0.4)
        XCTAssertFalse(gate.update(decibels: -60, threshold: -40, at: 0))
        XCTAssertTrue(gate.update(decibels: -30, threshold: -40, at: 1))
        XCTAssertTrue(gate.update(decibels: -60, threshold: -40, at: 1.3))
        XCTAssertFalse(gate.update(decibels: -60, threshold: -40, at: 1.5))
    }
}
