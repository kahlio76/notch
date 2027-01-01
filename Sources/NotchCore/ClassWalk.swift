import Foundation

/// A class on the calendar. Anything with a course number in its title, like "BIOL 11000", counts.
public struct ClassMeeting: Equatable {
    public var title: String
    /// The building's name, without its code or a room.
    public var building: String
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

    public init(minutes: Int, late: Bool) {
        self.minutes = minutes
        self.late = late
    }

    public init?(_ walk: ClassWalk, walking: TimeInterval, at now: Date) {
        let left = walk.meeting.start.timeIntervalSince(now)
        guard left > 0, now >= walk.leave(walking: walking) else { return nil }
        minutes = Int((left / 60).rounded(.up))
        late = left < walking
    }
}
