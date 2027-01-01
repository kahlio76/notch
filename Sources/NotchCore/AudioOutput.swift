/// Where music is coming out: a short name and an SF Symbol.
public struct AudioOutput: Equatable {
    public var name: String
    public var symbol: String

    public init(name: String, symbol: String) {
        self.name = name
        self.symbol = symbol
    }

    /// Spotify says it's playing, but not through this Mac.
    public static let elsewhere = AudioOutput(name: "Phone", symbol: "iphone")

    public enum Connection { case builtIn, bluetooth, airPlay, display, other }

    public init(device: String, connection: Connection) {
        // "Sam’s AirPods Pro" is just "AirPods Pro" to Sam.
        var name = device
        for mark in ["’s ", "'s "] {
            if let range = name.range(of: mark) { name = String(name[range.upperBound...]) }
        }
        let lower = name.lowercased()
        let symbol: String
        if lower.contains("airpods max") {
            symbol = "airpodsmax"
        } else if lower.contains("airpods pro") {
            symbol = "airpodspro"
        } else if lower.contains("airpods") {
            symbol = "airpods"
        } else if lower.contains("headphone") || lower.contains("headset") || lower.contains("buds") || lower.contains("beats") {
            symbol = "headphones"
        } else {
            switch connection {
            case .builtIn: symbol = "laptopcomputer"
            case .airPlay: symbol = "airplayaudio"
            case .display: symbol = "display"
            case .bluetooth, .other: symbol = "hifispeaker.fill"
            }
        }
        // There's only room for about ten letters, and the symbol already tells AirPods apart.
        if symbol.hasPrefix("airpods") { name = "AirPods" }
        if connection == .builtIn { name = lower.contains("headphone") ? "Wired" : "Mac" }
        self.init(name: name, symbol: symbol)
    }
}
