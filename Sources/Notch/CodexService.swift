import AppKit

/// Reads what Codex is doing from the rollout logs it writes to ~/.codex/sessions.
/// Every few seconds it stats the newest logs and reads only the end of one that changed.
final class CodexService {
    static let bundleID = "com.openai.codex"
    private static let folder = NSHomeDirectory() + "/.codex/sessions"
    /// A log untouched this long isn't working, even without a closing event (killed mid-turn).
    private static let staleAfter: TimeInterval = 600
    /// How much of the end of a log to read. Logs reach tens of MB.
    private static let tailBytes = 384 * 1024

    private struct Summary {
        var started = false
        var ended = false
        var line = ""
        var project = ""
    }

    private let store: NotchStore
    private var timer: Timer?
    private let queue = DispatchQueue(label: "notch.codex", qos: .utility)
    private var parsed: [String: (date: Date, summary: Summary)] = [:]

    init(store: NotchStore) {
        self.store = store
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.refresh() }
        timer?.tolerance = 1
        refresh()
    }

    private func refresh() {
        queue.async { [weak self] in
            guard let self else { return }
            let status = self.status()
            DispatchQueue.main.async { if self.store.codex != status { self.store.codex = status } }
        }
    }

    private func status() -> CodexStatus {
        let appOpen = !NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).isEmpty
        let logs = recentLogs()
        var working: (Date, Summary)?
        var seen = Set<String>()
        for (path, date) in logs {
            seen.insert(path)
            let summary: Summary
            if let cached = parsed[path], cached.date == date {
                summary = cached.summary
            } else {
                summary = read(path)
                parsed[path] = (date, summary)
            }
            let isWorking = !summary.ended && Date().timeIntervalSince(date) < Self.staleAfter
            if isWorking, working == nil || date > working!.0 { working = (date, summary) }
        }
        parsed = parsed.filter { seen.contains($0.key) }
        if let (_, summary) = working {
            return CodexStatus(running: true, working: true, line: summary.line.isEmpty ? "Thinking" : summary.line,
                               project: summary.project)
        }
        return CodexStatus(running: appOpen, working: false, line: appOpen ? "Idle" : "Not open", project: "")
    }

    /// Logs changed in the last ten minutes, from the last two day folders (a turn can cross midnight).
    private func recentLogs() -> [(String, Date)] {
        let manager = FileManager.default
        func newest(_ path: String, _ count: Int) -> [String] {
            let names = (try? manager.contentsOfDirectory(atPath: path))?.filter { Int($0) != nil } ?? []
            return names.sorted { Int($0)! > Int($1)! }.prefix(count).map { path + "/" + $0 }
        }
        var days: [String] = []
        for year in newest(Self.folder, 1) {
            for month in newest(year, 2) { days += newest(month, 2) }
        }
        let cutoff = Date().addingTimeInterval(-Self.staleAfter)
        var logs: [(String, Date)] = []
        for day in days {
            for name in (try? manager.contentsOfDirectory(atPath: day)) ?? [] where name.hasSuffix(".jsonl") {
                let path = day + "/" + name
                guard let date = (try? manager.attributesOfItem(atPath: path))?[.modificationDate] as? Date,
                      date > cutoff else { continue }
                logs.append((path, date))
            }
        }
        return logs
    }

    private func read(_ path: String) -> Summary {
        var summary = Summary()
        guard let handle = FileHandle(forReadingAtPath: path) else { return summary }
        defer { try? handle.close() }
        // The first line holds the session's folder.
        if let head = try? handle.read(upToCount: 64 * 1024), let text = String(data: head, encoding: .utf8),
           let range = text.range(of: #""cwd":"([^"]*)""#, options: .regularExpression) {
            let cwd = text[range].dropFirst(7).dropLast()
            summary.project = (String(cwd) as NSString).lastPathComponent
        }
        guard let end = try? handle.seekToEnd() else { return summary }
        try? handle.seek(toOffset: end > UInt64(Self.tailBytes) ? end - UInt64(Self.tailBytes) : 0)
        guard let data = try? handle.readToEnd() else { return summary }
        var lines = data.split(separator: 0x0A)
        if end > UInt64(Self.tailBytes), !lines.isEmpty { lines.removeFirst() } // cut mid-line
        for line in lines {
            guard let object = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let payload = object["payload"] as? [String: Any] else { continue }
            let kind = payload["type"] as? String
            switch (object["type"] as? String, kind) {
            case ("event_msg", "task_started"):
                summary.started = true
                summary.ended = false
                summary.line = "Thinking"
            case ("event_msg", "task_complete"), ("event_msg", "turn_aborted"):
                summary.ended = true
            case ("response_item", "message") where payload["role"] as? String == "assistant":
                let content = payload["content"] as? [[String: Any]] ?? []
                if let text = content.compactMap({ $0["text"] as? String }).last {
                    let line = Self.oneLine(text)
                    if !line.isEmpty { summary.line = line }
                }
            case ("response_item", "custom_tool_call"), ("response_item", "function_call"):
                if summary.line.isEmpty { summary.line = "Running a command" }
            default:
                break
            }
        }
        return summary
    }

    private static func oneLine(_ text: String) -> String {
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return first.replacingOccurrences(of: "`", with: "").replacingOccurrences(of: "**", with: "")
            .trimmingCharacters(in: .whitespaces)
    }
}
