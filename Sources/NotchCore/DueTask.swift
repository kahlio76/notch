import Foundation

/// A TickTick task with a deadline.
public struct DueTask: Equatable, Identifiable {
    public var id: String
    public var projectID: String
    public var title: String
    public var due: Date
    public var allDay: Bool
    /// TickTick's own scale: 0, 1, 3 or 5.
    public var priority: Int

    public init(id: String, projectID: String, title: String, due: Date, allDay: Bool = false, priority: Int = 0) {
        self.id = id
        self.projectID = projectID
        self.title = title
        self.due = due
        self.allDay = allDay
        self.priority = priority
    }

    public static let window: TimeInterval = 24 * 3600

    /// Opens this task in the TickTick app, the way TickTick's own Raycast extension does.
    public var url: URL? { URL(string: "ticktick://widget.view.task.in.project/\(projectID)/\(id)") }

    /// Reads the unfinished tasks out of TickTick's `next7days tasks`, which is groups of tasks by day.
    public static func parse(_ json: Data, calendar: Calendar = .current) -> [DueTask]? {
        guard let groups = (try? JSONSerialization.jsonObject(with: json)) as? [[String: Any]] else { return nil }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZ"
        return groups.flatMap { $0["tasks"] as? [[String: Any]] ?? [] }.compactMap { task in
            guard let id = task["id"] as? String, let project = task["projectId"] as? String,
                  let title = task["title"] as? String, task["status"] as? Int == 0,
                  let start = (task["startDate"] as? String).flatMap(format.date(from:)) else { return nil }
            let allDay = task["isAllDay"] as? Bool ?? false
            let end = (task["dueDate"] as? String).flatMap(format.date(from:))
            var due = end ?? start
            if allDay {
                // A day is a day wherever you are: take the date in the task's own time zone, and
                // count it as due at the end of that date here. An end date is the midnight after.
                if let end, end > start { due = end.addingTimeInterval(-1) }
                var home = Calendar(identifier: .gregorian)
                home.timeZone = (task["timeZone"] as? String).flatMap(TimeZone.init(identifier:)) ?? calendar.timeZone
                let day = home.dateComponents([.year, .month, .day], from: due)
                guard let midnight = calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day)),
                      let next = calendar.date(byAdding: .day, value: 1, to: midnight) else { return nil }
                due = next.addingTimeInterval(-1)
            }
            return DueTask(id: id, projectID: project, title: title, due: due, allDay: allDay,
                           priority: task["priority"] as? Int ?? 0)
        }
    }

    /// What's worth showing: due within a day and not past, soonest first. Overdue tasks stay out, or
    /// one forgotten task would sit in the notch forever.
    public static func upcoming(_ tasks: [DueTask], at now: Date) -> [DueTask] {
        tasks.filter { $0.due > now && $0.due.timeIntervalSince(now) <= window }
            .sorted { ($0.due, -$0.priority, $0.title) < ($1.due, -$1.priority, $1.title) }
    }

    /// "Today", "in 40 min", "5:30 PM" or "Tomorrow 9 AM".
    public func label(at now: Date, calendar: Calendar = .current) -> String {
        if allDay { return calendar.isDate(due, inSameDayAs: now) ? "Today" : "Tomorrow" }
        let minutes = Int((due.timeIntervalSince(now) / 60).rounded(.up))
        if minutes <= 60 { return "in \(max(minutes, 1)) min" }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.timeZone = calendar.timeZone
        format.dateFormat = calendar.component(.minute, from: due) == 0 ? "h a" : "h:mm a"
        return (calendar.isDate(due, inSameDayAs: now) ? "" : "Tomorrow ") + format.string(from: due)
    }
}
