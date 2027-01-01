import Foundation

/// Discord's local RPC frames: a little-endian opcode and length, then JSON.
public enum DiscordFrame {
    public static let headerSize = 8
    /// Anything bigger than this isn't a frame we understand.
    public static let maxLength = 4 << 20

    public static func encode(opcode: UInt32, _ body: [String: Any]) -> Data {
        let json = (try? JSONSerialization.data(withJSONObject: body)) ?? Data("{}".utf8)
        var data = Data()
        for value in [opcode, UInt32(json.count)] {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        return data + json
    }

    public static func header(_ data: Data) -> (opcode: UInt32, length: Int)? {
        guard data.count == headerSize else { return nil }
        let bytes = [UInt8](data)
        func word(_ at: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(bytes[at + $1]) << (8 * UInt32($1)) } }
        let length = Int(word(4))
        return length <= maxLength ? (word(0), length) : nil
    }
}

/// Discord's side of the conversation with no I/O: messages go in, what to do next comes out.
public struct DiscordSession {
    public enum Action {
        case send([String: Any])
        /// Connected, but there's no token yet.
        case needsAuthorization
        case exchange(code: String)
        case tokenRejected
        case authorizationFailed(String)
        case muteFailed(String)
        /// Someone else came into or left the call you're in.
        case joined(CallPerson)
        case left(CallPerson)
    }

    public static let scopes = ["rpc", "rpc.voice.read", "identify"]
    /// Only asked for once you mute yourself from the notch.
    public static let muteScope = "rpc.voice.write"

    public private(set) var call: Call?
    private var token: String?
    private var channelID: String?
    private var myID: String?
    private var nonce = 0
    /// You muted or deafened yourself, as opposed to the server doing it.
    private var silenced = false

    public init(token: String?) { self.token = token }

    public mutating func authorize(clientID: String, challenge: String, muting: Bool = false) -> [String: Any] {
        command("AUTHORIZE", ["client_id": clientID, "scopes": Self.scopes + (muting ? [Self.muteScope] : []),
                              "code_challenge": challenge, "code_challenge_method": "S256"])
    }

    public mutating func authenticate(_ token: String) -> [String: Any] {
        self.token = token
        return command("AUTHENTICATE", ["access_token": token])
    }

    /// Mutes you, or turns your mic (and sound) back on. Nil outside a call.
    public mutating func toggleMute() -> [String: Any]? {
        guard call != nil, myID != nil else { return nil }
        return command("SET_VOICE_SETTINGS", silenced ? ["mute": false, "deaf": false] : ["mute": true])
    }

    public mutating func receive(_ message: [String: Any]) -> [Action] {
        let event = message["evt"] as? String
        let data = message["data"] as? [String: Any]
        switch message["cmd"] as? String {
        case "AUTHORIZE":
            if event != "ERROR", let code = data?["code"] as? String { return [.exchange(code: code)] }
            return [.authorizationFailed(data?["message"] as? String ?? "Discord didn't approve the connection")]
        case "AUTHENTICATE":
            if event == "ERROR" { return [.tokenRejected] }
            myID = (data?["user"] as? [String: Any])?["id"] as? String
            return [.send(command("SUBSCRIBE", [:], event: "VOICE_CHANNEL_SELECT")),
                    .send(command("GET_SELECTED_VOICE_CHANNEL", [:]))]
        case "GET_SELECTED_VOICE_CHANNEL":
            return event == "ERROR" ? [] : select(data)
        case "SET_VOICE_SETTINGS":
            return event == "ERROR" ? [.muteFailed(data?["message"] as? String ?? "Discord didn't say why.")] : []
        case "DISPATCH":
            return dispatch(event, data ?? [:])
        default:
            return []
        }
    }

    private mutating func dispatch(_ event: String?, _ data: [String: Any]) -> [Action] {
        switch event {
        case "READY":
            guard let token else { return [.needsAuthorization] }
            return [.send(authenticate(token))]
        case "VOICE_CHANNEL_SELECT":
            // The event only names the channel, so ask for the people in it.
            guard data["channel_id"] is String else { return select(nil) }
            return [.send(command("GET_SELECTED_VOICE_CHANNEL", [:]))]
        case "VOICE_STATE_CREATE", "VOICE_STATE_UPDATE":
            guard var person = Self.person(data), call != nil else { return [] }
            noteMine([data])
            if let index = call?.people.firstIndex(where: { $0.id == person.id }) {
                person.speaking = call?.people[index].speaking ?? false
                call?.people[index] = person
            } else {
                call?.people.append(person)
                return person.id == myID ? [] : [.joined(person)]
            }
        case "VOICE_STATE_DELETE":
            guard let id = Self.person(data)?.id, let index = call?.people.firstIndex(where: { $0.id == id }),
                  let person = call?.people.remove(at: index) else { return [] }
            return id == myID ? [] : [.left(person)]
        case "SPEAKING_START", "SPEAKING_STOP":
            if let id = data["user_id"] as? String { call?.set(speaking: event == "SPEAKING_START", id: id) }
        default:
            break
        }
        return []
    }

    /// Switches to a voice channel, or to none, moving the per-channel subscriptions with it.
    private mutating func select(_ channel: [String: Any]?) -> [Action] {
        let new = channel?["id"] as? String
        var actions: [Action] = []
        if new != channelID {
            if let old = channelID { actions += subscriptions("UNSUBSCRIBE", old) }
            if let new { actions += subscriptions("SUBSCRIBE", new) }
            channelID = new
        }
        guard let channel, new != nil else {
            call = nil
            return actions
        }
        let name = channel["name"] as? String ?? ""
        let states = channel["voice_states"] as? [[String: Any]] ?? []
        call = Call(app: .discord, title: name.isEmpty ? "Discord call" : name, people: states.compactMap(Self.person), me: myID)
        noteMine(states)
        return actions
    }

    private mutating func noteMine(_ states: [[String: Any]]) {
        guard let myID, let mine = states.first(where: { ($0["user"] as? [String: Any])?["id"] as? String == myID }) else { return }
        let state = mine["voice_state"] as? [String: Any] ?? [:]
        silenced = state["self_mute"] as? Bool == true || state["self_deaf"] as? Bool == true
    }

    private mutating func subscriptions(_ name: String, _ channel: String) -> [Action] {
        ["VOICE_STATE_CREATE", "VOICE_STATE_UPDATE", "VOICE_STATE_DELETE", "SPEAKING_START", "SPEAKING_STOP"]
            .map { .send(command(name, ["channel_id": channel], event: $0)) }
    }

    private mutating func command(_ name: String, _ args: [String: Any], event: String? = nil) -> [String: Any] {
        nonce += 1
        var body: [String: Any] = ["cmd": name, "args": args, "nonce": "notch-\(nonce)"]
        if let event { body["evt"] = event }
        return body
    }

    private static func person(_ data: [String: Any]) -> CallPerson? {
        guard let user = data["user"] as? [String: Any], let id = user["id"] as? String else { return nil }
        let names = [data["nick"], user["global_name"], user["username"]].compactMap { $0 as? String }
        let state = data["voice_state"] as? [String: Any] ?? [:]
        let muted = ["mute", "self_mute", "deaf", "self_deaf", "suppress"].contains { state[$0] as? Bool == true }
        let avatar = (user["avatar"] as? String).flatMap {
            URL(string: "https://cdn.discordapp.com/avatars/\(id)/\($0).png?size=64")
        }
        return CallPerson(id: id, name: names.first { !$0.isEmpty } ?? "Someone", avatar: avatar, muted: muted)
    }
}
