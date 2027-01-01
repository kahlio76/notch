import XCTest
@testable import NotchCore

final class AudioOutputTests: XCTestCase {
    func testNamesAndSymbols() {
        func check(_ device: String, _ connection: AudioOutput.Connection, _ name: String, _ symbol: String, line: UInt = #line) {
            XCTAssertEqual(AudioOutput(device: device, connection: connection), AudioOutput(name: name, symbol: symbol), line: line)
        }
        check("MacBook Air Speakers", .builtIn, "Mac", "laptopcomputer")
        check("External Headphones", .builtIn, "Wired", "headphones")
        check("Sam’s AirPods Pro", .bluetooth, "AirPods", "airpodspro")
        check("AirPods Max", .bluetooth, "AirPods", "airpodsmax")
        check("JBL Flip 6", .bluetooth, "JBL Flip 6", "hifispeaker.fill")
        check("Living Room", .airPlay, "Living Room", "airplayaudio")
        check("LG HDR 4K", .display, "LG HDR 4K", "display")
    }
}
