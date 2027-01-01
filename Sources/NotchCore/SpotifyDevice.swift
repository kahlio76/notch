import Foundation

/// A phone, computer or speaker signed in to your Spotify account.
public struct SpotifyDevice: Equatable {
    public var id: String
    public var name: String
    public var type: String
    public var active: Bool

    public init(id: String, name: String, type: String, active: Bool) {
        self.id = id
        self.name = name
        self.type = type
        self.active = active
    }

    /// Reads `/me/player/devices`, leaving out devices that Spotify won't let apps control.
    public static func parse(_ json: Data) -> [SpotifyDevice]? {
        guard let root = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
              let devices = root["devices"] as? [[String: Any]] else { return nil }
        return devices.compactMap(SpotifyDevice.init)
    }

    /// Reads `/me/player`: the device in use, and whether it's playing.
    public static func playing(_ json: Data) -> (device: SpotifyDevice, playing: Bool)? {
        guard let root = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
              let device = (root["device"] as? [String: Any]).flatMap(SpotifyDevice.init) else { return nil }
        return (device, root["is_playing"] as? Bool ?? false)
    }

    private init?(_ device: [String: Any]) {
        guard let id = device["id"] as? String, let name = device["name"] as? String,
              device["is_restricted"] as? Bool != true else { return nil }
        self.init(id: id, name: name, type: (device["type"] as? String ?? "").lowercased(),
                  active: device["is_active"] as? Bool ?? false)
    }

    /// Yours to carry around. TVs and speakers can belong to anyone on the same Wi-Fi.
    public var personal: Bool { ["smartphone", "tablet", "computer"].contains(type) }

    public var output: AudioOutput {
        let symbols = ["smartphone": "iphone", "tablet": "ipad", "computer": "desktopcomputer", "tv": "tv", "castvideo": "tv",
                       "gameconsole": "gamecontroller.fill", "automobile": "car.fill"]
        return AudioOutput(name: AudioOutput.withoutOwner(name), symbol: symbols[type] ?? "hifispeaker.fill")
    }
}

/// What the browser brings back after you approve Notch on Spotify's page.
public enum SignInCallback: Equatable {
    case code(String)
    case refused

    /// Nil for anything that isn't the answer to the sign-in with this state.
    public init?(request: String, path: String, state: String) {
        let parts = request.prefix { $0 != "\r" && $0 != "\n" }.split(separator: " ")
        guard parts.count >= 2, parts[0] == "GET", let url = URLComponents(string: String(parts[1])), url.path == path else { return nil }
        func value(_ name: String) -> String? { url.queryItems?.first { $0.name == name }?.value }
        guard value("state") == state else { return nil }
        if let code = value("code"), !code.isEmpty { self = .code(code) } else { self = .refused }
    }
}
