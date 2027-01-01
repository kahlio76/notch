import XCTest
@testable import NotchCore

final class HeadphoneBatteryTests: XCTestCase {
    func testLowestEarbud() {
        let json = Data(#"{"SPBluetoothDataType":[{"device_connected":[{"Phone":{}},{"AirPods Pro":{"device_batteryLevelLeft":"93%","device_batteryLevelRight":"8 %","device_batteryLevelCase":"2%"}}],"device_not_connected":[{"Old":{"device_batteryLevelMain":"5%"}}]}]}"#.utf8)
        XCTAssertEqual(HeadphoneBattery.lowest(of: "AirPods Pro", in: json), 8)
        XCTAssertNil(HeadphoneBattery.lowest(of: "Phone", in: json))
        XCTAssertNil(HeadphoneBattery.lowest(of: "Old", in: json))
        XCTAssertNil(HeadphoneBattery.lowest(of: "AirPods Pro", in: Data()))
    }

    func testPlayer() {
        func parse(_ json: String) -> (device: SpotifyDevice, playing: Bool)? { SpotifyDevice.playing(Data(json.utf8)) }
        let device = #""device":{"id":"a","name":"Phone","type":"Smartphone","is_active":true,"is_restricted":false}"#
        XCTAssertEqual(parse("{\"is_playing\":true,\(device)}")?.playing, true)
        XCTAssertEqual(parse("{\"is_playing\":false,\(device)}")?.device.id, "a")
        XCTAssertNil(parse(#"{"is_playing":true,"device":null}"#))
        XCTAssertNil(parse(""))
    }
}
