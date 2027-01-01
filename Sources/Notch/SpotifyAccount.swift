import AppKit
import Network
import NotchCore

/// Your Spotify account's devices, over Spotify's Web API. It needs a client ID of your own (see the README);
/// the sign-in is kept in the Keychain.
final class SpotifyAccount {
    static let shared = SpotifyAccount()
    static var accounts = "https://accounts.spotify.com"
    static var api = "https://api.spotify.com/v1"
    static let port: UInt16 = 43117
    static let redirect = "http://127.0.0.1:\(port)/callback"

    private static let idKey = "spotifyClientID"
    /// Where the sign-in is kept in the Keychain.
    static var keychain = "spotify"
    private static let scopes = "user-read-playback-state user-modify-playback-state user-library-read user-library-modify"
    private var tokens = Tokens.load(SpotifyAccount.keychain)
    private var expires = Date.distantPast
    private var refreshing: [(Bool) -> Void] = []
    private var listener: NWListener?
    private var clientID: String? { UserDefaults.standard.string(forKey: Self.idKey) }
    var connected: Bool { tokens != nil && clientID != nil }

    // MARK: Devices

    func devices(_ done: @escaping ([SpotifyDevice]?) -> Void) {
        call("GET", "/me/player/devices") { status, data in done(status == 200 ? data.flatMap(SpotifyDevice.parse) : nil) }
    }

    func nowPlaying(_ done: @escaping ((device: SpotifyDevice, playing: Bool)?) -> Void) {
        call("GET", "/me/player") { status, data in done(status == 200 ? data.flatMap(SpotifyDevice.playing) : nil) }
    }

    /// Moves the music to a device. It keeps playing, or stays paused, unless told to play.
    func move(to id: String, play: Bool = false, _ done: @escaping (Bool) -> Void) {
        call("PUT", "/me/player", body: play ? ["device_ids": [id], "play": true] : ["device_ids": [id]]) { status, _ in done(200..<300 ~= status) }
    }

    // MARK: Songs

    /// Sign-ins from before the heart button don't cover Liked Songs.
    var canLike: Bool { tokens?.scope?.contains("user-library-modify") == true }

    func liked(_ uri: String, _ done: @escaping (Bool?) -> Void) {
        call("GET", "/me/library/contains?uris=" + uri) { status, data in
            let answer = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [Bool]
            done(status == 200 ? answer?.first : nil)
        }
    }

    func setLiked(_ uri: String, _ liked: Bool, _ done: @escaping (Bool) -> Void) {
        call(liked ? "PUT" : "DELETE", "/me/library?uris=" + uri) { status, _ in done(200..<300 ~= status) }
    }

    func queue(_ done: @escaping ([QueuedSong]?) -> Void) {
        call("GET", "/me/player/queue") { status, data in done(status == 200 ? data.flatMap { QueuedSong.parse($0) } : nil) }
    }

    func seek(to position: Double) {
        call("PUT", "/me/player/seek?position_ms=\(Int(position * 1000))") { status, _ in
            if !(200..<300 ~= status) { NSSound.beep() }
        }
    }

    /// Answers on the main thread, with status 0 when there's no answer.
    private func call(_ method: String, _ path: String, body: [String: Any]? = nil, retried: Bool = false,
                      _ done: @escaping (Int, Data?) -> Void) {
        guard connected else { return done(0, nil) }
        guard expires > Date() else {
            return refresh { ok in ok && !retried ? self.call(method, path, body: body, retried: true, done) : done(0, nil) }
        }
        var request = URLRequest(url: URL(string: Self.api + path)!, timeoutInterval: 8)
        request.httpMethod = method
        request.setValue("Bearer " + (tokens?.access ?? ""), forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        URLSession.shared.dataTask(with: request) { data, response, _ in
            DispatchQueue.main.async {
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if status == 401, !retried {
                    self.expires = .distantPast
                    return self.call(method, path, body: body, done)
                }
                done(status, data)
            }
        }.resume()
    }

    private func refresh(_ done: @escaping (Bool) -> Void) {
        guard let refresh = tokens?.refresh else { return done(false) }
        // One at a time: a new refresh token can end the old one, so a second try with it would sign you out.
        refreshing.append(done)
        guard refreshing.count == 1 else { return }
        token(["grant_type": "refresh_token", "refresh_token": refresh]) { ok, _ in
            let waiting = self.refreshing
            self.refreshing = []
            waiting.forEach { $0(ok) }
        }
    }

    private func token(_ fields: [String: String], _ done: @escaping (_ ok: Bool, _ refused: Bool) -> Void) {
        guard let clientID else { return done(false, true) }
        let request = PKCE.post(Self.accounts + "/api/token", fields.merging(["client_id": clientID]) { $1 })
        URLSession.shared.dataTask(with: request) { data, response, _ in
            DispatchQueue.main.async {
                let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
                // Spotify only sometimes sends a new refresh token. Without one, the old one still works.
                if let access = json?["access_token"] as? String,
                   let refresh = json?["refresh_token"] as? String ?? fields["refresh_token"] {
                    let tokens = Tokens(access: access, refresh: refresh, scope: json?["scope"] as? String ?? self.tokens?.scope)
                    self.tokens = tokens
                    Tokens.save(tokens, Self.keychain)
                    self.expires = Date().addingTimeInterval((json?["expires_in"] as? Double ?? 3600) - 60)
                    return done(true, false)
                }
                let refused = (response as? HTTPURLResponse)?.statusCode == 400
                // Sign-ins run out after six months. Then the menu offers to connect again.
                if refused, fields["grant_type"] == "refresh_token" { self.disconnect() }
                done(false, refused)
            }
        }.resume()
    }

    // MARK: Sign-in

    func connectFromMenu(_ done: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = "Connect Spotify"
        alert.informativeText = "Paste the Client ID of your own Spotify app. The README has the steps. "
            + "Then approve Notch on the page that opens."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = "Client ID"
        field.stringValue = clientID ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Open Spotify's Developer Page")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            let id = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard id.count == 32, id.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
                return say("That isn't a Client ID", "It's 32 letters and numbers, on your Spotify app's page.")
            }
            UserDefaults.standard.set(id, forKey: Self.idKey)
            reconnect(done)
        case .alertSecondButtonReturn:
            NSWorkspace.shared.open(URL(string: "https://developer.spotify.com/dashboard")!)
        default:
            break
        }
    }

    /// Asks for approval in the browser, with the Client ID from last time.
    func reconnect(_ done: @escaping () -> Void) {
        signIn(open: { NSWorkspace.shared.open($0) }) { problem in
            if let problem { self.say("Couldn't connect to Spotify", problem) }
            done()
        }
    }

    func disconnect() {
        tokens = nil
        expires = .distantPast
        Tokens.save(nil, Self.keychain)
    }

    private func say(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    /// Opens Spotify's approval page and waits for the browser to come back to this Mac with a code.
    func signIn(open: @escaping (URL) -> Void, _ done: @escaping (_ problem: String?) -> Void) {
        guard let clientID else { return done("There's no Client ID.") }
        listener?.cancel()
        let verifier = PKCE.random(), state = PKCE.random()
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        // Only this Mac can reach it.
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!)
        guard let listener = try? NWListener(using: parameters) else { return done("Notch couldn't wait for Spotify's answer.") }
        self.listener = listener
        var finished = false
        func finish(_ problem: String?) {
            guard !finished else { return }
            finished = true
            listener.cancel()
            if self.listener === listener { self.listener = nil }
            done(problem)
        }
        listener.stateUpdateHandler = { status in
            switch status {
            case .ready:
                var page = URLComponents(string: Self.accounts + "/authorize")!
                page.queryItems = ["client_id": clientID, "response_type": "code", "redirect_uri": Self.redirect, "state": state,
                                   "scope": Self.scopes,
                                   "code_challenge_method": "S256", "code_challenge": PKCE.challenge(verifier)]
                    .map { URLQueryItem(name: $0, value: $1) }
                open(page.url!)
            case .failed: finish("Another app is using port \(Self.port). Quit it, then try again.")
            case .cancelled: finished = true
            default: break
            }
        }
        listener.newConnectionHandler = { connection in
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, _, _ in
                let answer = SignInCallback(request: data.flatMap { String(data: $0, encoding: .utf8) } ?? "", path: "/callback", state: state)
                let text: String
                switch answer {
                case .code: text = "Notch is connected to Spotify. You can close this page."
                case .refused: text = "Notch wasn't connected. You can close this page."
                case nil: text = "Not found"
                }
                let body = "<!doctype html><meta charset=utf-8><title>Notch</title><p style='font:18px system-ui;margin:20vh auto;text-align:center'>\(text)</p>"
                let reply = "HTTP/1.1 \(answer == nil ? "404 Not Found" : "200 OK")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                connection.send(content: Data(reply.utf8), completion: .contentProcessed { _ in
                    connection.cancel()
                    switch answer {
                    case .code(let code):
                        self.token(["grant_type": "authorization_code", "code": code, "redirect_uri": Self.redirect, "code_verifier": verifier]) { ok, refused in
                            finish(ok ? nil : refused ? "Spotify turned down the sign-in. Check that the Client ID is right and that \(Self.redirect) is listed as a redirect URI."
                                : "Spotify's sign-in server didn't answer. Try again in a minute.")
                        }
                    case .refused: finish("The request wasn't approved.")
                    case nil: break
                    }
                })
            }
        }
        listener.start(queue: .main)
        // Stop listening if the page is just closed.
        DispatchQueue.main.asyncAfter(deadline: .now() + 300) { if !finished { finished = true; listener.cancel() } }
    }
}
