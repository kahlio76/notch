import XCTest
@testable import NotchCore

final class SpotifyDeviceTests: XCTestCase {
    func testDevices() {
        let json = #"{"devices":[{"id":"a","name":"Sam’s iPhone","type":"Smartphone","is_active":true,"is_restricted":false},{"id":"b","name":"Den","type":"Speaker","is_active":false,"is_restricted":true},{"id":null,"name":"Web","type":"Computer"},{"id":"c","name":"Living Room","type":"TV","is_active":false}]}"#
        let devices = SpotifyDevice.parse(Data(json.utf8))
        XCTAssertEqual(devices?.map(\.id), ["a", "c"])
        XCTAssertEqual(devices?[0].output, AudioOutput(name: "iPhone", symbol: "iphone"))
        XCTAssertEqual(devices?[0].active, true)
        XCTAssertEqual(devices?.map(\.personal), [true, false])
        XCTAssertEqual(devices?[1].output, AudioOutput(name: "Living Room", symbol: "tv"))
        XCTAssertNil(SpotifyDevice.parse(Data("{}".utf8)))
    }

    func testCallback() {
        func parse(_ line: String) -> SignInCallback? { SignInCallback(request: line + "\r\nHost: x\r\n\r\n", path: "/callback", state: "s1") }
        XCTAssertEqual(parse("GET /callback?code=abc&state=s1 HTTP/1.1"), .code("abc"))
        XCTAssertEqual(parse("GET /callback?error=access_denied&state=s1 HTTP/1.1"), .refused)
        XCTAssertNil(parse("GET /callback?code=abc&state=other HTTP/1.1"))
        XCTAssertNil(parse("GET /favicon.ico HTTP/1.1"))
        XCTAssertNil(parse(""))
    }
}
