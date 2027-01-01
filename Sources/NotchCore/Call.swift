import Foundation

public struct CallPerson: Equatable, Identifiable {
    public var id: String
    public var name: String
    public var avatar: URL?
    public var speaking = false
    public var muted = false

    public init(id: String, name: String, avatar: URL? = nil, speaking: Bool = false, muted: Bool = false) {
        self.id = id
        self.name = name
        self.avatar = avatar
        self.speaking = speaking
        self.muted = muted
    }
}

/// A call in progress, and who's talking in it.
public struct Call: Equatable {
    public enum App: Equatable { case discord, faceTime }
    public var app: App
    public var title: String
    public var people: [CallPerson]
    /// Whoever spoke last, so the compact notch has someone to show between sentences.
    public var lastSpeaker: String?
    /// Your own id, when the app lets Notch mute you.
    public var me: String?

    public init(app: App, title: String, people: [CallPerson], lastSpeaker: String? = nil, me: String? = nil) {
        self.app = app
        self.title = title
        self.people = people
        self.lastSpeaker = lastSpeaker
        self.me = me
    }

    public mutating func set(speaking: Bool, id: String) {
        guard let index = people.firstIndex(where: { $0.id == id }) else { return }
        people[index].speaking = speaking
        if speaking { lastSpeaker = id }
    }

    /// Who the compact notch shows: up to two people talking, else the last speaker.
    public var spotlight: [CallPerson] {
        let talking = people.filter(\.speaking)
        if !talking.isEmpty { return Array(talking.prefix(2)) }
        return people.filter { $0.id == lastSpeaker }
    }
}

/// Turns sound levels into "talking" or "not talking". Stays on through the short gaps between words.
public struct SpeechGate {
    private let hold: TimeInterval
    private var lastLoud = -Double.infinity
    public private(set) var open = false

    public init(hold: TimeInterval = 0.45) { self.hold = hold }

    public mutating func update(decibels: Float, threshold: Float, at time: TimeInterval) -> Bool {
        if decibels > threshold { lastLoud = time }
        open = time - lastLoud < hold
        return open
    }
}
