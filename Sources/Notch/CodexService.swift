import AppKit
import NotchCore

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
        /// From the closing task_complete: Codex's final message, the turn's length, and whether it hit a limit.
        var finalMessage = ""
        var seconds: Double?
        var hitLimit = false
        /// From the log's file name: rollout-<time>-<thread id>.jsonl.
        var threadID = ""
    }

    private let store: NotchStore
    private var timer: Timer?
    private let queue = DispatchQueue(label: "notch.codex", qos: .utility)
    private var parsed: [String: (date: Date, summary: Summary)] = [:]
    /// Logs that were working at the last check, so a finished turn can be noticed.
    private var wasWorking = Set<String>()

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
        var nowWorking = Set<String>()
        defer { wasWorking = nowWorking }
        for (path, date) in logs {
            seen.insert(path)
            let summary: Summary
            if let cached = parsed[path], cached.date == date {
                summary = cached.summary
            } else {
                summary = read(path)
                parsed[path] = (date, summary)
            }
            let isWorking = summary.started && !summary.ended && Date().timeIntervalSince(date) < Self.staleAfter
            if isWorking, working == nil || date > working!.0 { working = (date, summary) }
            if isWorking {
                nowWorking.insert(path)
            } else if wasWorking.contains(path), summary.ended, !summary.hitLimit {
                finished(summary)
            }
        }
        parsed = parsed.filter { seen.contains($0.key) }
        if let (_, summary) = working {
            return CodexStatus(running: true, working: true, line: summary.line.isEmpty ? "Thinking" : summary.line,
                               project: summary.project, threadID: summary.threadID)
        }
        return CodexStatus(running: appOpen, working: false, line: appOpen ? "Idle" : "Not open", project: "")
    }

    /// Logs changed in the last ten minutes, from every day folder of the last two years.
    /// A log sits in the folder of the day its thread started, so a resumed old thread
    /// keeps writing to an old folder: checking only the newest days missed it.
    private func recentLogs() -> [(String, Date)] {
        let manager = FileManager.default
        func newest(_ path: String, _ count: Int = .max) -> [String] {
            let names = (try? manager.contentsOfDirectory(atPath: path))?.filter { Int($0) != nil } ?? []
            return names.sorted { Int($0)! > Int($1)! }.prefix(count).map { path + "/" + $0 }
        }
        var days: [String] = []
        for year in newest(Self.folder, 2) {
            for month in newest(year) { days += newest(month) }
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
        summary.threadID = String((path as NSString).lastPathComponent.dropLast(6).suffix(36))
        guard let handle = FileHandle(forReadingAtPath: path) else { return summary }
        defer { try? handle.close() }
        // The first line holds the session's folder.
        if let head = try? handle.read(upToCount: 64 * 1024), let text = String(data: head, encoding: .utf8) {
            let meta = text.prefix { $0 != "\n" }
            // Helper threads Codex starts inside a turn (e.g. the "guardian" that reviews risky commands)
            // log their own start and finish; only the main thread's turn counts.
            if meta.contains(#""parent_thread_id":""#) || meta.contains(#""subagent""#) { return summary }
            if let range = meta.range(of: #""cwd":"([^"]*)""#, options: .regularExpression) {
                let cwd = meta[range].dropFirst(7).dropLast()
                summary.project = (String(cwd) as NSString).lastPathComponent
            }
        }
        guard let end = try? handle.seekToEnd() else { return summary }
        try? handle.seek(toOffset: end > UInt64(Self.tailBytes) ? end - UInt64(Self.tailBytes) : 0)
        guard let data = try? handle.readToEnd() else { return summary }
        var lines = data.split(separator: 0x0A)
        let truncated = end > UInt64(Self.tailBytes)
        if truncated, !lines.isEmpty { lines.removeFirst() } // cut mid-line
        var sawTurnEvent = false, sawWork = false
        for line in lines {
            guard let object = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  let payload = object["payload"] as? [String: Any] else { continue }
            let kind = payload["type"] as? String
            switch (object["type"] as? String, kind) {
            case ("event_msg", "task_started"):
                sawTurnEvent = true
                summary.started = true
                summary.ended = false
                summary.line = "Thinking"
            case ("event_msg", "task_complete"):
                sawTurnEvent = true
                summary.ended = true
                summary.finalMessage = payload["last_agent_message"] as? String ?? ""
                let error = payload["error"] as? [String: Any]
                summary.hitLimit = error?["codex_error_info"] as? String == "usage_limit_exceeded"
                if let start = (payload["started_at"] as? NSNumber)?.doubleValue,
                   let end = (payload["completed_at"] as? NSNumber)?.doubleValue {
                    // Seconds, or milliseconds in some versions.
                    summary.seconds = end > 1e12 ? (end - start) / 1000 : end - start
                }
            case ("event_msg", "turn_aborted"):
                sawTurnEvent = true
                summary.ended = true
                summary.hitLimit = true // stopped by you: no done banner
            case ("response_item", "message") where payload["role"] as? String == "assistant":
                sawWork = true
                let content = payload["content"] as? [[String: Any]] ?? []
                if let text = content.compactMap({ $0["text"] as? String }).last {
                    let line = Self.oneLine(text)
                    if !line.isEmpty { summary.line = line }
                }
            case ("response_item", "custom_tool_call"), ("response_item", "function_call"):
                sawWork = true
                if summary.line.isEmpty { summary.line = "Running a command" }
            default:
                break
            }
        }
        // A log with no turn events (e.g. a background "guardian" review thread) isn't working,
        // unless it's a long turn whose start fell before the part read and work is still coming in.
        if !sawTurnEvent, truncated, sawWork { summary.started = true }
        return summary
    }

    /// A turn just ended: drop the done banner with the start of Codex's reply.
    private func finished(_ summary: Summary) {
        let preview = ClaudeEvent.preview(summary.finalMessage)
        let title = summary.seconds.map(doneDuration) ?? "Done"
        let banner = DoneBanner(agent: "Codex", title: title, preview: preview.isEmpty ? "Finished" : preview,
                                meta: summary.project, jump: Self.jump(summary.threadID))
        DispatchQueue.main.async { self.store.show(done: banner) }
    }

    /// codex://threads/<id>, or just the app when there's no thread.
    static func jump(_ threadID: String) -> JumpTarget {
        if !threadID.isEmpty, let url = URL(string: "codex://threads/\(threadID)") { return .url(url) }
        return .app(bundleID)
    }

    private static func oneLine(_ text: String) -> String {
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return first.replacingOccurrences(of: "`", with: "").replacingOccurrences(of: "**", with: "")
            .trimmingCharacters(in: .whitespaces)
    }
}
