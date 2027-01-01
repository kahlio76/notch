import XCTest
@testable import NotchCore

final class DueTaskTests: XCTestCase {
    private func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    private func task(_ start: String, due: String? = nil, allDay: Bool, zone: String, status: Int = 0) -> String {
        let end = due.map { #","dueDate":"\#($0)""# } ?? ""
        return #"[{"date":1,"id":null,"tasks":[{"id":"a","projectId":"p","title":"T","status":\#(status),"priority":3,"isAllDay":\#(allDay),"startDate":"\#(start)"\#(end),"timeZone":"\#(zone)"}]}]"#
    }

    private func due(_ json: String, in zone: String) -> Date? {
        DueTask.parse(Data(json.utf8), calendar: calendar(zone))?.first?.due
    }

    func testAllDayIsTheSameDateEverywhere() {
        // January 4 in Los Angeles is due at the end of January 4 in Hawaii and in Indiana.
        let json = task("2027-01-04T08:00:00+0000", allDay: true, zone: "America/Los_Angeles")
        XCTAssertEqual(due(json, in: "Pacific/Honolulu"), date("2027-01-05T09:59:59Z"))
        XCTAssertEqual(due(json, in: "America/Indiana/Indianapolis"), date("2027-01-05T04:59:59Z"))
    }

    func testAllDayRangeEndsOnItsLastDay() {
        let json = task("2027-01-04T05:00:00+0000", due: "2027-01-06T05:00:00+0000", allDay: true, zone: "America/Indiana/Indianapolis")
        XCTAssertEqual(due(json, in: "America/Indiana/Indianapolis"), date("2027-01-06T04:59:59Z"))
    }

    func testTimedTasksAndBadInput() {
        XCTAssertEqual(due(task("2027-01-04T22:30:00+0000", allDay: false, zone: "America/Los_Angeles"), in: "Pacific/Honolulu"),
                       date("2027-01-04T22:30:00Z"))
        XCTAssertEqual(DueTask.parse(Data(task("2027-01-04T22:30:00+0000", allDay: false, zone: "UTC", status: 2).utf8)), [])
        XCTAssertNil(DueTask.parse(Data("missing value".utf8)))
    }

    func testOnlyTheNextDayCounts() {
        let now = date("2027-01-04T12:00:00Z")
        func at(_ hours: Double, _ id: String, priority: Int = 0) -> DueTask {
            DueTask(id: id, projectID: "p", title: id, due: now.addingTimeInterval(hours * 3600), priority: priority)
        }
        let tasks = [at(30, "later"), at(-1, "overdue"), at(5, "low"), at(5, "high", priority: 5), at(1, "soon")]
        XCTAssertEqual(DueTask.upcoming(tasks, at: now).map(\.id), ["soon", "high", "low"])
    }

    func testLabels() {
        let zone = calendar("America/Indiana/Indianapolis")
        let now = date("2027-01-04T17:00:00Z") // noon
        func label(_ due: String, allDay: Bool = false) -> String {
            DueTask(id: "a", projectID: "p", title: "", due: date(due), allDay: allDay).label(at: now, calendar: zone)
        }
        XCTAssertEqual(label("2027-01-04T17:39:30Z"), "in 40 min")
        XCTAssertEqual(label("2027-01-04T22:30:00Z"), "5:30 PM")
        XCTAssertEqual(label("2027-01-05T14:00:00Z"), "Tomorrow 9 AM")
        XCTAssertEqual(label("2027-01-05T04:59:59Z", allDay: true), "Today")
    }
}
