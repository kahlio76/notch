import XCTest
@testable import NotchCore

final class SpotifyQueueTests: XCTestCase {
    func testQueue() {
        let json = #"{"currently_playing":null,"queue":[{"name":"One","artists":[{"name":"A"},{"name":"B"}]},{"name":"Talk","show":{"name":"Pod"}},{"id":"x"},{"name":"Three","artists":[]},{"name":"Four"}]}"#
        XCTAssertEqual(QueuedSong.parse(Data(json.utf8)), [QueuedSong(name: "One", artist: "A, B"), QueuedSong(name: "Talk", artist: "Pod"),
                                                          QueuedSong(name: "Three", artist: "")])
        XCTAssertNil(QueuedSong.parse(Data("[]".utf8)))
    }

    func testClock() {
        XCTAssertEqual(clock(62.9), "1:02")
        XCTAssertEqual(clock(3723), "1:02:03")
        XCTAssertEqual(clock(-1), "0:00")
        XCTAssertEqual(clock(.nan), "0:00")
    }
}
