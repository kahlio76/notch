import XCTest
@testable import NotchCore

final class ClassWalkTests: XCTestCase {
    private let noon = Date(timeIntervalSince1970: 1_800_000_000)

    private func at(_ minutes: Double) -> Date { noon.addingTimeInterval(minutes * 60) }

    private func meeting(_ building: String, _ start: Double, _ end: Double) -> ClassMeeting {
        ClassMeeting(title: "Biology (BIOL 11000)", location: building, start: at(start), end: at(end))!
    }

    func testOnlyClassesWithABuildingCount() {
        let meeting = ClassMeeting(title: "Biology (BIOL 11000) Lec", location: "Smith Hall (SMTH) 101", start: noon, end: noon)
        XCTAssertEqual(meeting?.building, "Smith Hall")
        XCTAssertNil(ClassMeeting(title: "Haircut", location: "405 Main St", start: noon, end: noon))
        XCTAssertNil(ClassMeeting(title: "Flight to Las Vegas (WN 4156)", location: "SNA", start: noon, end: noon))
        XCTAssertNil(ClassMeeting(title: "BIOL 11000", location: nil, start: noon, end: noon))
    }

    func testNamesAndRooms() {
        func check(_ title: String, _ location: String, _ name: String, _ place: String, line: UInt = #line) {
            let meeting = ClassMeeting(title: title, location: location, start: noon, end: noon)
            XCTAssertEqual(meeting?.name, name, line: line)
            XCTAssertEqual(meeting?.place, place, line: line)
        }
        check("Biology (BIOL 11000) Lec @Rm101", "Smith Hall (SMTH)", "Biology Lec", "SMTH 101")
        check("BIOL 11000 @RmB12", "Smith Hall (SMTH)", "BIOL 11000", "SMTH B12")
        check("Biology (BIOL 11000) Exam 1", "Smith Hall (SMTH) G126", "Biology Exam 1", "SMTH G126")
        check("BIOL 11000", "Smith Hall", "BIOL 11000", "Smith Hall")
    }

    func testAppearsWhenItsTimeToLeaveAndGoesWhenClassStarts() {
        let walk = ClassWalk.next(in: [meeting("A", -60, 0), meeting("B", 60, 110)], at: at(5))!
        XCTAssertEqual(walk.from, "A")
        func leaving(_ minute: Double) -> Leaving? { Leaving(walk, walking: 9 * 60, at: at(minute)) }
        XCTAssertNil(leaving(47))
        XCTAssertEqual(leaving(48)?.minutes, 12)
        XCTAssertEqual(leaving(48)?.late, false)
        XCTAssertEqual(leaving(48)?.walk, 9)
        XCTAssertNil(Leaving(walk, walking: 9 * 60, guessed: true, at: at(48))?.walk)
        XCTAssertEqual(leaving(52)?.late, true)
        XCTAssertEqual(leaving(59.5)?.minutes, 1)
        XCTAssertNil(leaving(60))
    }

    func testWaitsForTheClassBeforeToEnd() {
        // A 17 minute walk in a 10 minute break: nothing during class, then late from the first second.
        let walk = ClassWalk.next(in: [meeting("A", -50, 0), meeting("B", 10, 60)], at: at(-20))!
        XCTAssertNil(Leaving(walk, walking: 17 * 60, at: at(-5)))
        XCTAssertEqual(Leaving(walk, walking: 17 * 60, at: at(0))?.late, true)
    }

    func testSameBuildingAndLongGaps() {
        XCTAssertNil(ClassWalk.next(in: [meeting("A", -50, 0), meeting("A", 10, 60)], at: at(1)))
        let later = ClassWalk.next(in: [meeting("A", -50, 0), meeting("A", 300, 350)], at: at(1))
        XCTAssertNotNil(later)
        XCTAssertNil(later?.from)
        XCTAssertNil(ClassWalk.next(in: [meeting("A", -50, 0)], at: at(1)))
    }
}
