import XCTest
@testable import NotchCore

final class DiscordMuteTests: XCTestCase {
    func testMutingYourself() {
        var session = DiscordSession(token: "t")
        func state(_ id: String, _ voice: [String: Any]) -> [String: Any] { ["user": ["id": id, "username": id], "voice_state": voice] }
        _ = session.receive(["cmd": "AUTHENTICATE", "data": ["user": ["id": "me"]]])
        _ = session.receive(["cmd": "GET_SELECTED_VOICE_CHANNEL", "data": ["id": "c", "name": "Lounge", "voice_states": [state("me", [:]), state("b", [:])]]])
        XCTAssertEqual(session.call?.me, "me")
        func args(_ body: [String: Any]?) -> [String: Bool]? { body?["args"] as? [String: Bool] }
        XCTAssertEqual(args(session.toggleMute()), ["mute": true])
        _ = session.receive(["cmd": "DISPATCH", "evt": "VOICE_STATE_UPDATE", "data": state("me", ["self_mute": true])])
        XCTAssertEqual(args(session.toggleMute()), ["mute": false, "deaf": false])
        // The server muted you, so your own switch is still off.
        _ = session.receive(["cmd": "DISPATCH", "evt": "VOICE_STATE_UPDATE", "data": state("me", ["mute": true])])
        XCTAssertEqual(args(session.toggleMute()), ["mute": true])
        guard case .muteFailed? = session.receive(["cmd": "SET_VOICE_SETTINGS", "evt": "ERROR", "data": ["message": "no"]]).first else { return XCTFail() }
        XCTAssertTrue(session.receive(["cmd": "SET_VOICE_SETTINGS", "data": ["mute": true]]).isEmpty)
        _ = session.receive(["cmd": "GET_SELECTED_VOICE_CHANNEL", "data": NSNull()])
        XCTAssertNil(session.toggleMute())
    }
}
