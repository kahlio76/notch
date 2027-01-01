import Foundation

/// A class on the calendar. Anything with a course number in its title, like "BIOL 11000", counts.
public struct ClassMeeting: Equatable {
    public var title: String
    /// The building's name, without its code or a room.
    public var building: String
    /// "Biology Lec", without the course number or room.
    public var name: String
    /// "SMTH 101", or as much of that as the event says.
    public var place: String
    public var start: Date
    public var end: Date

    public init?(title: String, location: String?, start: Date, end: Date) {
        guard title.range(of: #"\b[A-Z]{2,5} ?\d{5}\b"#, options: .regularExpression) != nil, let location else { return nil }
        // "Smith Hall (SMTH) 101" is "Smith Hall" to a map.
        let name = location.replacingOccurrences(of: #"\s*\(.*$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        self.title = title
        building = name
        self.name = title.replacingOccurrences(of: #"\s*\([^)]*\)|\s*@.*$"#, with: "", options: .regularExpression)
        func find(_ pattern: String, in text: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: 1), in: text) else { return nil }
            return String(text[range])
        }
        let room = find(#"@\s*(?:Rm\.?\s*)?([A-Z]?\d+[A-Z]?)\b"#, in: title) ?? find(#"\)\s*([A-Z]?\d+[A-Z]?)\b"#, in: location)
        place = [find(#"\(([A-Z]{2,5}\d*)\)"#, in: location) ?? name, room].compactMap { $0 }.joined(separator: " ")
        self.start = start
        self.end = end
    }
}

/// The next class you have to walk to, and where from.
public struct ClassWalk: Equatable {
    public var meeting: ClassMeeting
    /// Nil when you've been free long enough that you could be anywhere.
    public var from: String?
    public var previousEnd: Date?

    /// Time to pack up before walking.
    public static let margin: TimeInterval = 3 * 60
    /// After a longer gap than this, the last class says nothing about where you are.
    public static let longestGap: TimeInterval = 90 * 60

    /// Nil when there's no class left to walk to, including when the next one is in the building you're already in.
    public static func next(in meetings: [ClassMeeting], at now: Date) -> ClassWalk? {
        let sorted = meetings.sorted { $0.start < $1.start }
        guard let next = sorted.first(where: { $0.start > now }) else { return nil }
        let previous = sorted.filter { $0.start < next.start && next.start.timeIntervalSince($0.end) <= longestGap }.max { $0.end < $1.end }
        if previous?.building == next.building { return nil }
        return ClassWalk(meeting: next, from: previous?.building, previousEnd: previous?.end)
    }

    /// When to start showing it: time to leave, but never in the middle of the class before.
    public func leave(walking: TimeInterval) -> Date {
        max(meeting.start.addingTimeInterval(-walking - Self.margin), previousEnd ?? .distantPast)
    }
}

/// The countdown in the notch.
public struct Leaving: Equatable {
    public var minutes: Int
    /// There's less time left than the walk takes.
    public var late: Bool
    public var name: String
    public var place: String
    /// Minutes on foot, or nil when that's only a guess.
    public var walk: Int?

    public init(minutes: Int, late: Bool, name: String = "", place: String = "", walk: Int? = nil) {
        self.minutes = minutes
        self.late = late
        self.name = name
        self.place = place
        self.walk = walk
    }

    public init?(_ walk: ClassWalk, walking: TimeInterval, guessed: Bool = false, at now: Date) {
        let left = walk.meeting.start.timeIntervalSince(now)
        guard left > 0, now >= walk.leave(walking: walking) else { return nil }
        minutes = Int((left / 60).rounded(.up))
        late = left < walking
        name = walk.meeting.name
        place = walk.meeting.place
        self.walk = guessed ? nil : Int((walking / 60).rounded())
    }
}
