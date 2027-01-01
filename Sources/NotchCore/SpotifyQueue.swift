import Foundation

/// A song waiting to play.
public struct QueuedSong: Equatable {
    public var name: String
    public var artist: String

    public init(name: String, artist: String) {
        self.name = name
        self.artist = artist
    }

    /// The next few songs in `/me/player/queue`.
    public static func parse(_ json: Data, limit: Int = 3) -> [QueuedSong]? {
        guard let root = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
              let queue = root["queue"] as? [[String: Any]] else { return nil }
        return Array(queue.compactMap { item -> QueuedSong? in
            guard let name = item["name"] as? String else { return nil }
            let artists = (item["artists"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            // Podcasts have a show instead of artists.
            let show = (item["show"] as? [String: Any])?["name"] as? String
            return QueuedSong(name: name, artist: artists.isEmpty ? show ?? "" : artists.joined(separator: ", "))
        }.prefix(limit))
    }
}

/// "1:02", or "1:02:03" for something long.
public func clock(_ seconds: Double) -> String {
    let total = Int(max(0, seconds.isFinite ? seconds : 0))
    let (hours, minutes, rest) = (total / 3600, total / 60 % 60, total % 60)
    return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
}
