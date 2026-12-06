import AppKit

/// Reads what Grok Bot is doing from the chat transcript it keeps on disk.
/// It only stats the folder every few seconds and parses a transcript when it changes.
final class GrokService {
    static let bundleID = "com.anysphere.sand"
    private static let folder = NSHomeDirectory() + "/Library/Application Support/Grok Bot/sand-client-persistence"
    /// Activity this recent counts as Grok still working.
    private static let busyWindow: TimeInterval = 30
    /// A message from you with no reply yet counts as working for this long.
    private static let replyWindow: TimeInterval = 120

    private struct Summary {
        var lastUser: Double = 0
        var lastBot: Double = 0
        var lastBotText = ""
    }

    private let store: NotchStore
    private var timer: Timer?
    private let queue = DispatchQueue(label: "notch.grok", qos: .utility)
    private var parsedPath = ""
    private var parsedDate = Date.distantPast
    private var summary = Summary()

    init(store: NotchStore) {
        self.store = store
        timer = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { [weak self] _ in self?.refresh() }
        timer?.tolerance = 1
        refresh()
    }

    private func refresh() {
        queue.async { [weak self] in
            guard let self else { return }
            let running = !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty
            if running { self.readTranscriptIfChanged() }
            let status = self.status(running: running)
            DispatchQueue.main.async { if self.store.grok != status { self.store.grok = status } }
        }
    }

    private func status(running: Bool) -> GrokStatus {
        guard running else { return GrokStatus(running: false, working: false, line: "Not open") }
        let now = Date().timeIntervalSince1970 * 1000
        let latest = max(summary.lastUser, summary.lastBot)
        let awaitingReply = summary.lastUser > summary.lastBot && now - summary.lastUser < Self.replyWindow * 1000
        let busy = latest > 0 && now - latest < Self.busyWindow * 1000
        guard awaitingReply || busy else { return GrokStatus(running: true, working: false, line: "Idle") }
        let line = summary.lastBot >= summary.lastUser && !summary.lastBotText.isEmpty ? summary.lastBotText : "Thinking"
        return GrokStatus(running: true, working: true, line: line)
    }

    /// The newest transcript file, found by decoding the base32 file names.
    private func newestTranscript() -> (path: String, date: Date)? {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: Self.folder) else { return nil }
        var best: (String, Date)?
        for name in names where name.hasSuffix(".blob") {
            guard let key = base32Decode(String(name.dropLast(5))), key.contains(".transcript.replicas.") else { continue }
            let path = Self.folder + "/" + name
            guard let date = (try? manager.attributesOfItem(atPath: path))?[.modificationDate] as? Date else { continue }
            if best == nil || date > best!.1 { best = (path, date) }
        }
        return best
    }

    private func readTranscriptIfChanged() {
        guard let (path, date) = newestTranscript(), path != parsedPath || date != parsedDate else { return }
        parsedPath = path
        parsedDate = date
        guard let data = FileManager.default.contents(atPath: path),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let value = root["value"] as? [String: Any],
              let entries = value["entries"] as? [[String: Any]] else { return }
        var next = Summary()
        for entry in entries {
            let time = (entry["timestampMs"] as? NSNumber)?.doubleValue ?? 0
            switch entry["kind"] as? String {
            case "message" where entry["role"] as? String == "user":
                next.lastUser = max(next.lastUser, time)
            case "send-message", "voice-call":
                guard time >= next.lastBot else { continue }
                next.lastBot = time
                let message = entry["message"] as? [String: Any]
                if message?["type"] as? String == "text", let text = message?["content"] as? String {
                    next.lastBotText = Self.oneLine(text)
                }
            default:
                break
            }
        }
        summary = next
    }

    private static func oneLine(_ text: String) -> String {
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return first.replacingOccurrences(of: "`", with: "").replacingOccurrences(of: "**", with: "")
            .trimmingCharacters(in: .whitespaces)
    }

    private func base32Decode(_ text: String) -> String? {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz234567")
        var bits = 0, value = 0
        var bytes: [UInt8] = []
        for character in text {
            guard let index = alphabet.firstIndex(of: character) else { return nil }
            value = (value << 5) | index
            bits += 5
            if bits >= 8 {
                bytes.append(UInt8((value >> (bits - 8)) & 0xFF))
                bits -= 8
                value &= (1 << bits) - 1
            }
        }
        return String(bytes: bytes, encoding: .utf8)
    }
}
