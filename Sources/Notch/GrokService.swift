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
    /// Parsed transcripts, keyed by path, kept until the file changes.
    private var parsed: [String: (date: Date, summary: Summary)] = [:]
    /// Bot id → (name, avatar colour id), from the sidebar roster.
    private var roster: [String: (name: String, color: String)] = [:]
    private var rosterDate = Date.distantPast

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
            let status = running ? self.status() : GrokStatus(running: false, working: false, line: "Not open")
            DispatchQueue.main.async { if self.store.grok != status { self.store.grok = status } }
        }
    }

    /// The most recently active working bot, if any.
    private func status() -> GrokStatus {
        let (transcripts, rosterFile) = files()
        if let rosterFile, rosterFile.date != rosterDate { readRoster(rosterFile.path); rosterDate = rosterFile.date }
        let now = Date().timeIntervalSince1970 * 1000
        var best: (latest: Double, status: GrokStatus)?
        var seen = Set<String>()
        for file in transcripts where Date().timeIntervalSince(file.date) < Self.replyWindow {
            seen.insert(file.path)
            let summary: Summary
            if let cached = parsed[file.path], cached.date == file.date {
                summary = cached.summary
            } else {
                summary = read(file.path)
                parsed[file.path] = (file.date, summary)
            }
            let latest = max(summary.lastUser, summary.lastBot)
            let awaitingReply = summary.lastUser > summary.lastBot && now - summary.lastUser < Self.replyWindow * 1000
            let busy = latest > 0 && now - latest < Self.busyWindow * 1000
            guard awaitingReply || busy, best == nil || latest > best!.latest else { continue }
            let line = summary.lastBot >= summary.lastUser && !summary.lastBotText.isEmpty ? summary.lastBotText : "Thinking"
            let bot = roster[file.agentID]
            best = (latest, GrokStatus(running: true, working: true, line: line, bot: bot?.name ?? "",
                                       color: bot?.color ?? ""))
        }
        parsed = parsed.filter { seen.contains($0.key) }
        return best?.status ?? GrokStatus(running: true, working: false, line: "Idle")
    }

    /// Every transcript (with the bot it belongs to) and the roster, found by decoding the base32 file names.
    private func files() -> ([(path: String, date: Date, agentID: String)], (path: String, date: Date)?) {
        let manager = FileManager.default
        guard let names = try? manager.contentsOfDirectory(atPath: Self.folder) else { return ([], nil) }
        var transcripts: [(String, Date, String)] = []
        var roster: (String, Date)?
        for name in names where name.hasSuffix(".blob") {
            guard let key = base32Decode(String(name.dropLast(5))) else { continue }
            let path = Self.folder + "/" + name
            guard let date = (try? manager.attributesOfItem(atPath: path))?[.modificationDate] as? Date else { continue }
            if let range = key.range(of: ".transcript.replicas.") {
                transcripts.append((path, date, String(key[range.upperBound...])))
            } else if key.hasSuffix(".roster.last-roster") {
                roster = (path, date)
            }
        }
        return (transcripts, roster)
    }

    private func readRoster(_ path: String) {
        guard let data = FileManager.default.contents(atPath: path),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rows = (root["value"] as? [String: Any])?["rows"] as? [[String: Any]] else { return }
        var next: [String: (String, String)] = [:]
        for row in rows {
            guard let id = row["id"] as? String else { continue }
            next[id] = (row["name"] as? String ?? "", row["avatarColor"] as? String ?? "")
        }
        roster = next
    }

    private func read(_ path: String) -> Summary {
        var next = Summary()
        guard let data = FileManager.default.contents(atPath: path),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let value = root["value"] as? [String: Any],
              let entries = value["entries"] as? [[String: Any]] else { return next }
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
        return next
    }

    private static func oneLine(_ text: String) -> String {
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return first.replacingOccurrences(of: "`", with: "").replacingOccurrences(of: "**", with: "")
            .trimmingCharacters(in: .whitespaces)
    }

    private func base32Decode(_ text: String) -> String? { Self.decodeName(text) }

    /// Grok Bot names its files with the base32 of their storage key.
    static func decodeName(_ text: String) -> String? {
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
