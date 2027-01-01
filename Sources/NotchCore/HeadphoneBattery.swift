import Foundation

public enum HeadphoneBattery {
    /// The emptier earbud, from `system_profiler SPBluetoothDataType -json`. The case doesn't count.
    public static func lowest(of name: String, in json: Data) -> Int? {
        guard let root = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
              let sections = root["SPBluetoothDataType"] as? [[String: Any]] else { return nil }
        let connected = sections.flatMap { $0["device_connected"] as? [[String: Any]] ?? [] }
        guard let device = connected.compactMap({ $0[name] as? [String: Any] }).first else { return nil }
        return ["device_batteryLevelLeft", "device_batteryLevelRight", "device_batteryLevelMain"]
            .compactMap { (device[$0] as? String).flatMap { Int($0.trimmingCharacters(in: CharacterSet(charactersIn: "% "))) } }
            .min()
    }
}
