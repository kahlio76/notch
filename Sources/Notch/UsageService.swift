import Foundation
import NotchCore

/// Watches Claude Code, Codex and Grok Bot for usage limits. Drops a banner when one runs out,
/// and another when its reset time passes and it can be used again.
final class UsageService {
    enum Agent: String, CaseIterable { case claude = "Claude Code", codex = "Codex", grok = "Grok Bot" }

    private let store: NotchStore
    private var timer: Timer?
    private let queue = DispatchQueue(label: "notch.usage", qos: .utility)
    /// When each limited agent can be used again. Absent means not limited.
    private var limitedUntil: [Agent: Date] = [:]
    private var firstPass = true
    /// Claude transcripts already read, so only changed ones are read again.
    private var claudeSeen: [String: Date] = [:]
    private var claudeLimit: Date?
    private var grokPath: String?
    private var codexReading: UsageReading?
    private var grokReading: UsageReading?

    init(store: NotchStore, watch: Bool = true) {
        self.store = store
        guard watch else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in self?.refresh() }
        timer?.tolerance = 3
        refresh()
    }

    private func refresh() {
        queue.async { [weak self] in
            guard let self else { return }
            let now = Date()
            let current: [Agent: Date?] = [.claude: self.claudeReset(), .codex: self.codexReset(), .grok: self.grokReset()]
            for agent in Agent.allCases {
                let reset = current[agent].flatMap { $0 }.flatMap { $0 > now ? $0 : nil }
                let before = self.limitedUntil[agent]
                self.limitedUntil[agent] = reset
                // At launch an existing limit is noted quietly; its reset still gets a banner later.
                if self.firstPass { continue }
                if let reset, before == nil {
                    self.post(LimitBanner(agent: agent.rawValue, reached: true, detail: "Resets " + Self.describe(reset)))
                } else if reset == nil, before != nil {
                    self.post(LimitBanner(agent: agent.rawValue, reached: false, detail: "Usage is available again"))
                }
            }
            self.firstPass = false
            // A limited agent's meter reads full, with its reset time, whatever its last numbers said.
            func full(_ reading: UsageReading?, _ agent: Agent) -> UsageReading? {
                guard let until = self.limitedUntil[agent] else { return reading }
                return UsageReading(percent: 100, resetsAt: until, window: reading?.window ?? "5h")
            }
            let readings = [Agent.codex.rawValue: full(self.codexReading, .codex),
                            Agent.grok.rawValue: full(self.grokReading, .grok)]
            // Claude's percentage only comes from a terminal session's status line. When the
            // desktop app is all that runs, a limit from the transcripts still fills its meter.
            let claudeLimit = self.limitedUntil[.claude]
            DispatchQueue.main.async {
                for (agent, reading) in readings where self.store.usage[agent] != reading {
                    self.store.usage[agent] = reading
                }
                let claude = self.store.usage[Agent.claude.rawValue]
                if let claudeLimit, claude == nil || claude!.current().percent < 100 {
                    self.store.usage[Agent.claude.rawValue] = UsageReading(percent: 100, resetsAt: claudeLimit, window: "5h")
                }
            }
        }
    }

    /// `Notch --usage`: what each reader sees right now, for checking the parsers.
    static func report() -> String {
        let service = UsageService(store: NotchStore(), watch: false)
        func show(_ date: Date?) -> String { date.map { "limited until \($0) (\(describe($0)))" } ?? "not limited" }
        func meter(_ reading: UsageReading?) -> String {
            reading.map { "; meter \(Int($0.percent.rounded()))% of \($0.window)" + ($0.resetsAt.map { ", resets \(describe($0))" } ?? "") } ?? ""
        }
        let claude = show(service.claudeReset()), codex = show(service.codexReset()), grok = show(service.grokReset())
        return ["Claude Code: " + claude + " (percentage needs a terminal session's status line)",
                "Codex: " + codex + meter(service.codexReading),
                "Grok Bot: " + grok + meter(service.grokReading)].joined(separator: "\n")
    }

    private func post(_ banner: LimitBanner) {
        DispatchQueue.main.async { self.store.show(limit: banner) }
    }

    /// "8:43 PM" today, "tomorrow 2 AM", or "Thursday 3 PM".
    static func describe(_ date: Date) -> String {
        let time = DateFormatter()
        time.dateFormat = Calendar.current.component(.minute, from: date) == 0 ? "h a" : "h:mm a"
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "at " + time.string(from: date) }
        if calendar.isDateInTomorrow(date) { return "tomorrow at " + time.string(from: date) }
        let day = DateFormatter()
        day.dateFormat = "EEEE"
        return day.string(from: date) + " at " + time.string(from: date)
    }

    // MARK: Codex

    /// From the newest rollout log: a rate-limit window at 100%, or a turn that ended on a usage-limit error.
    private func codexReset() -> Date? {
        guard let path = newestCodexLog(), let text = tail(path, bytes: 512 * 1024) else { return nil }
        var reset: Date?
        var errorAt: Date?
        var errorText = ""
        for line in text.split(separator: "\n") {
            guard line.contains("\"rate_limits\"") || line.contains("usage_limit_exceeded") || line.contains("\"task_started\""),
                  let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                  let payload = object["payload"] as? [String: Any] else { continue }
            if let limits = (payload["rate_limits"] ?? (payload["info"] as? [String: Any])?["rate_limits"]) as? [String: Any] {
                let windows = [("primary", "5h"), ("secondary", "week")].compactMap { key, label -> UsageReading? in
                    guard let window = limits[key] as? [String: Any],
                          let used = (window["used_percent"] as? NSNumber)?.doubleValue else { return nil }
                    return UsageReading(percent: used, resetsAt: UsageReading.date(window["resets_at"]), window: label)
                }
                // Codex also logs other limits (e.g. "premium") with no windows; those say nothing about these.
                guard !windows.isEmpty else { continue }
                reset = nil
                codexReading = UsageReading.binding(windows)
                for key in ["primary", "secondary"] {
                    guard let window = limits[key] as? [String: Any],
                          let used = (window["used_percent"] as? NSNumber)?.doubleValue, used >= 100,
                          let at = (window["resets_at"] as? NSNumber)?.doubleValue else { continue }
                    let date = Date(timeIntervalSince1970: at)
                    reset = max(reset ?? date, date)
                }
            }
            switch payload["type"] as? String {
            case "task_started":
                errorAt = nil
            case "task_complete":
                guard let error = payload["error"] as? [String: Any],
                      error["codex_error_info"] as? String == "usage_limit_exceeded" else { errorAt = nil; continue }
                errorText = error["message"] as? String ?? ""
                errorAt = (object["timestamp"] as? String).flatMap(Self.iso)
            default:
                break
            }
        }
        if let reset { return reset }
        // "…or try again at 8:43 PM."
        if let errorAt, let range = errorText.range(of: "try again at ") {
            return Self.nextTime(String(errorText[range.upperBound...]), after: errorAt, zone: .current)
        }
        return nil
    }

    private func newestCodexLog() -> String? {
        let manager = FileManager.default
        let root = NSHomeDirectory() + "/.codex/sessions"
        func newest(_ path: String, _ count: Int) -> [String] {
            let names = (try? manager.contentsOfDirectory(atPath: path))?.filter { Int($0) != nil } ?? []
            return names.sorted { Int($0)! > Int($1)! }.prefix(count).map { path + "/" + $0 }
        }
        var best: (String, Date)?
        for year in newest(root, 1) {
            for month in newest(year, 2) {
                for day in newest(month, 2) {
                    for name in (try? manager.contentsOfDirectory(atPath: day)) ?? [] where name.hasSuffix(".jsonl") {
                        let path = day + "/" + name
                        guard let date = (try? manager.attributesOfItem(atPath: path))?[.modificationDate] as? Date else { continue }
                        if best == nil || date > best!.1 { best = (path, date) }
                    }
                }
            }
        }
        return best?.0
    }

    // MARK: Grok Bot

    /// From Grok Bot's cached weekly usage reading.
    private func grokReset() -> Date? {
        let folder = NSHomeDirectory() + "/Library/Application Support/Grok Bot/sand-client-persistence"
        if grokPath == nil {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [] where name.hasSuffix(".blob") {
                if GrokService.decodeName(String(name.dropLast(5)))?.hasSuffix(".weekly-usage.cache") == true {
                    grokPath = folder + "/" + name
                }
            }
        }
        guard let grokPath, let data = FileManager.default.contents(atPath: grokPath),
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let usage = (((root["value"] as? [String: Any])?["reading"] as? [String: Any])?["usage"]) as? [String: Any],
              let next = (usage["nextResetMs"] as? NSNumber)?.doubleValue else { return nil }
        let used = (usage["percentUsed"] as? NSNumber)?.doubleValue ?? 0
        let refuses = usage["wouldRefuseSend"] as? Bool ?? false
        grokReading = UsageReading(percent: refuses ? max(used, 100) : used,
                                   resetsAt: Date(timeIntervalSince1970: next / 1000), window: "week")
        return refuses || used >= 100 ? Date(timeIntervalSince1970: next / 1000) : nil
    }

    // MARK: Claude Code

    /// From transcripts: Claude Code logs "You've hit your 5-hour limit · resets 6:20pm (America/Indianapolis)".
    private func claudeReset() -> Date? {
        let manager = FileManager.default
        let root = NSHomeDirectory() + "/.claude/projects"
        // A limit lasts at most a week; at launch look back six hours, after that only at what changed.
        let cutoff = Date().addingTimeInterval(-6 * 3600)
        for project in (try? manager.contentsOfDirectory(atPath: root)) ?? [] {
            let folder = root + "/" + project
            for name in (try? manager.contentsOfDirectory(atPath: folder)) ?? [] where name.hasSuffix(".jsonl") {
                let path = folder + "/" + name
                guard let date = (try? manager.attributesOfItem(atPath: path))?[.modificationDate] as? Date,
                      date > cutoff, claudeSeen[path] != date else { continue }
                claudeSeen[path] = date
                guard let text = tail(path, bytes: 128 * 1024) else { continue }
                for line in text.split(separator: "\n") where line.contains("\"type\":\"assistant\"") {
                    guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any],
                          let at = (object["timestamp"] as? String).flatMap(Self.iso) else { continue }
                    if object["error"] as? String == "rate_limit" {
                        let content = (object["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
                        let message = content.compactMap { $0["text"] as? String }.joined()
                        if at > claudeLimitAt ?? .distantPast, let reset = Self.claudeResetTime(message, at: at) {
                            claudeLimit = reset
                            claudeLimitAt = at
                        }
                    } else if object["isApiErrorMessage"] as? Bool != true {
                        claudeLastReply = max(claudeLastReply, at)
                    }
                }
            }
        }
        claudeSeen = claudeSeen.filter { $0.value > cutoff }
        // A normal answer after the limit means it was lifted early (e.g. extra usage was bought).
        if let limitAt = claudeLimitAt, claudeLastReply > limitAt { claudeLimit = nil; claudeLimitAt = nil }
        return claudeLimit
    }
    private var claudeLimitAt: Date?
    private var claudeLastReply = Date.distantPast

    /// "resets 6:20pm (America/Indianapolis)" or "resets Dec 18, 6pm (…)".
    static func claudeResetTime(_ message: String, at: Date) -> Date? {
        guard let range = message.range(of: "resets ") else { return nil }
        let rest = String(message[range.upperBound...])
        var zone = TimeZone.current
        if let open = rest.firstIndex(of: "("), let close = rest.firstIndex(of: ")"), open < close,
           let named = TimeZone(identifier: String(rest[rest.index(after: open)..<close])) {
            zone = named
        }
        return nextTime(rest, after: at, zone: zone)
    }

    /// The next moment matching "6:20pm", "10 PM" or "Dec 18, 6pm" after `after`.
    static func nextTime(_ text: String, after: Date, zone: TimeZone) -> Date? {
        // Also "Dec 14th, 2026 3:32 AM", as Codex writes it.
        let pattern = #"(?i)^\s*(?:([A-Z][a-z]{2})\s+(\d{1,2})(?:st|nd|rd|th)?,?\s+(?:(\d{4}),?\s+)?(?:at\s+)?)?(\d{1,2})(?::(\d{2}))?\s*([ap])\.?m"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        func group(_ index: Int) -> String? {
            guard let range = Range(match.range(at: index), in: text) else { return nil }
            return String(text[range])
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        guard var hour = group(4).flatMap(Int.init) else { return nil }
        let minute = group(5).flatMap(Int.init) ?? 0
        let pm = group(6)?.lowercased() == "p"
        if hour == 12 { hour = 0 }
        if pm { hour += 12 }
        var parts = DateComponents(hour: hour, minute: minute, second: 0)
        if let month = group(1), let day = group(2).flatMap(Int.init) {
            let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
            guard let index = months.firstIndex(of: month.lowercased()) else { return nil }
            parts.month = index + 1
            parts.day = day
            if let year = group(3).flatMap(Int.init) { parts.year = year }
        }
        return calendar.nextDate(after: after, matching: parts, matchingPolicy: .nextTime)
    }

    // MARK: Helpers

    private static let isoFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static func iso(_ text: String) -> Date? { isoFormatter.date(from: text) }

    /// The last `bytes` of a file, starting at a whole line.
    private func tail(_ path: String, bytes: Int) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd() else { return nil }
        let start = end > UInt64(bytes) ? end - UInt64(bytes) : 0
        try? handle.seek(toOffset: start)
        guard let data = try? handle.readToEnd(), var text = String(data: data, encoding: .utf8) else { return nil }
        if start > 0, let newline = text.firstIndex(of: "\n") { text = String(text[text.index(after: newline)...]) }
        return text
    }
}
