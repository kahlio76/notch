import AppKit
import CryptoKit
import Network
import NotchCore
import Security

/// Reads the current Discord voice call over the local socket the Discord app opens. It needs an application
/// id of your own (see the README); the sign-in it gets back is kept in the Keychain.
final class DiscordService {
    static private(set) weak var shared: DiscordService?
    private let store: NotchStore
    private var connection: NWConnection?
    private var session = DiscordSession(token: nil)
    private var tokens = Tokens.load()
    private var verifier = ""
    /// Only ask Discord to show its approval window when you picked Connect, never on its own.
    private var userAsked = false
    private var refreshed = false
    private var retry: DispatchWorkItem?
    /// People who just left, held briefly in case it was only a dropped connection.
    private var leaving: [String: DispatchWorkItem] = [:]
    private static let rejoinGrace: TimeInterval = 4
    /// People come and go all the time in a big public channel, so don't announce them there.
    private static let crowd = 10

    private static let idKey = "discordClientID"
    private static let redirect = "http://127.0.0.1"
    private var clientID: String? { UserDefaults.standard.string(forKey: Self.idKey) }
    var connected: Bool { tokens != nil }

    init(store: NotchStore) {
        self.store = store
        Self.shared = self
        if clientID != nil, tokens != nil { connect() }
    }

    // MARK: Menu

    func connectFromMenu() {
        let alert = NSAlert()
        alert.messageText = "Connect Discord"
        alert.informativeText = "Paste the Application ID of your own Discord app. The README has the steps. "
            + "Then approve the request that Discord shows."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "Application ID"
        field.stringValue = clientID ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Open Discord's Developer Page")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            let id = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (15...22).contains(id.count), id.allSatisfy(\.isASCII), id.allSatisfy(\.isNumber) else {
                return say("That isn't an Application ID", "It's a number of about 19 digits, under General Information.")
            }
            UserDefaults.standard.set(id, forKey: Self.idKey)
            userAsked = true
            connect()
        case .alertSecondButtonReturn:
            NSWorkspace.shared.open(URL(string: "https://discord.com/developers/applications")!)
        default:
            break
        }
    }

    func disconnect() {
        tokens = nil
        Tokens.save(nil)
        close()
    }

    private func say(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private func fail(_ detail: String) {
        let asked = userAsked
        userAsked = false
        close()
        if asked { say("Couldn't connect to Discord", detail) }
    }

    // MARK: Connection

    private func close() {
        retry?.cancel()
        retry = nil
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        forgetLeaving()
        if store.discordCall != nil { store.discordCall = nil }
    }

    /// Discord may be closed or restarting, so look again shortly.
    private func reconnectLater() {
        close()
        guard tokens != nil else { return }
        let work = DispatchWorkItem { [weak self] in self?.connect() }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: work)
    }

    private func connect() {
        close()
        guard let clientID else { return }
        let directory = NSTemporaryDirectory()
        guard let path = (0..<10).map({ directory + "discord-ipc-\($0)" }).first(where: FileManager.default.fileExists) else {
            if userAsked { return fail("Open the Discord app first, then try again.") }
            return reconnectLater()
        }
        session = DiscordSession(token: tokens?.access)
        let connection = NWConnection(to: .unix(path: path), using: .tcp)
        self.connection = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.write(0, ["v": 1, "client_id": clientID])
            case .failed, .waiting: self?.lost("Discord isn't answering. Restart it, then try again.")
            default: break
            }
        }
        connection.start(queue: .main)
        readHeader(connection)
    }

    private func lost(_ reason: String) { userAsked ? fail(reason) : reconnectLater() }

    private func write(_ opcode: UInt32, _ body: [String: Any]) {
        connection?.send(content: DiscordFrame.encode(opcode: opcode, body), completion: .contentProcessed { _ in })
    }

    private func readHeader(_ from: NWConnection) {
        from.receive(minimumIncompleteLength: DiscordFrame.headerSize, maximumLength: DiscordFrame.headerSize) { [weak self] data, _, _, _ in
            guard let self, from === self.connection else { return }
            guard let data, let header = DiscordFrame.header(data) else { return self.lost("Discord closed the connection.") }
            guard header.length > 0 else { return self.readHeader(from) }
            from.receive(minimumIncompleteLength: header.length, maximumLength: header.length) { [weak self] body, _, _, _ in
                guard let self, from === self.connection else { return }
                guard let body, body.count == header.length else { return self.lost("Discord closed the connection.") }
                self.handle(header.opcode, (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:])
                if from === self.connection { self.readHeader(from) }
            }
        }
    }

    private func handle(_ opcode: UInt32, _ body: [String: Any]) {
        switch opcode {
        case 1:
            for action in session.receive(body) { perform(action) }
            if session.call == nil { forgetLeaving() }
            if store.discordCall != session.call, connection != nil { store.discordCall = session.call }
        case 2: lost(body["message"] as? String ?? "Discord refused the connection.")
        case 3: write(4, body)
        default: break
        }
    }

    private func perform(_ action: DiscordSession.Action) {
        switch action {
        case .send(let body):
            write(1, body)
        case .needsAuthorization:
            guard userAsked, let clientID else { return close() }
            verifier = Self.randomVerifier()
            let digest = Data(SHA256.hash(data: Data(verifier.utf8)))
            write(1, session.authorize(clientID: clientID, challenge: Self.base64URL(digest)))
        case .exchange(let code):
            requestToken(["grant_type": "authorization_code", "code": code, "code_verifier": verifier,
                          "redirect_uri": Self.redirect])
        case .tokenRejected:
            // Sign-ins last about a week, and the refresh token gets a new one.
            guard let refresh = tokens?.refresh, !refreshed else {
                disconnect()
                return fail("Discord no longer accepts the saved sign-in. Connect again.")
            }
            refreshed = true
            requestToken(["grant_type": "refresh_token", "refresh_token": refresh])
        case .authorizationFailed(let reason):
            fail(reason)
        case .joined(let person):
            if let work = leaving.removeValue(forKey: person.id) { return work.cancel() }
            announce(person, "joined")
        case .left(let person):
            leaving[person.id]?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.leaving[person.id] = nil
                self?.announce(person, "left")
            }
            leaving[person.id] = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.rejoinGrace, execute: work)
        }
    }

    private func announce(_ person: CallPerson, _ what: String) {
        guard let call = session.call, call.people.count <= Self.crowd else { return }
        // Just the picture: no speaking ring or muted fade.
        store.show(peek: Peek(person: CallPerson(id: person.id, name: person.name, avatar: person.avatar),
                              title: person.name, detail: what))
    }

    private func forgetLeaving() {
        leaving.values.forEach { $0.cancel() }
        leaving = [:]
    }

    // MARK: Sign-in

    private func requestToken(_ fields: [String: String]) {
        guard let clientID else { return }
        var form = URLComponents()
        form.queryItems = (fields.merging(["client_id": clientID]) { $1 }).map { URLQueryItem(name: $0, value: $1) }
        var request = URLRequest(url: URL(string: "https://discord.com/api/v10/oauth2/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        URLSession.shared.dataTask(with: request) { [weak self] data, response, error in
            DispatchQueue.main.async {
                guard let self else { return }
                let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
                if let access = json?["access_token"] as? String, let refresh = json?["refresh_token"] as? String {
                    let tokens = Tokens(access: access, refresh: refresh)
                    self.tokens = tokens
                    Tokens.save(tokens)
                    self.userAsked = false
                    self.refreshed = false
                    self.write(1, self.session.authenticate(access))
                } else if error != nil || (response as? HTTPURLResponse)?.statusCode ?? 500 >= 500 {
                    // Offline or Discord is down: keep the sign-in and try again later.
                    self.refreshed = false
                    self.lost("Discord's sign-in server didn't answer. Try again in a minute.")
                } else {
                    self.disconnect()
                    self.fail("Discord turned down the sign-in. In your Discord app's OAuth2 page, check that Public Client is on "
                        + "and that \(Self.redirect) is listed as a redirect.")
                }
            }
        }.resume()
    }

    private static func randomVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 48)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URL(Data(bytes))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private struct Tokens: Codable {
        var access: String
        var refresh: String

        private static let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                                   kSecAttrService as String: "io.github.kahlio76.notch.discord",
                                                   kSecAttrAccount as String: "tokens"]

        static func load() -> Tokens? {
            var result: CFTypeRef?
            let read = query.merging([kSecReturnData as String: true]) { $1 }
            guard SecItemCopyMatching(read as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
            return try? JSONDecoder().decode(Tokens.self, from: data)
        }

        static func save(_ tokens: Tokens?) {
            SecItemDelete(query as CFDictionary)
            guard let tokens, let data = try? JSONEncoder().encode(tokens) else { return }
            SecItemAdd(query.merging([kSecValueData as String: data]) { $1 } as CFDictionary, nil)
        }
    }
}
