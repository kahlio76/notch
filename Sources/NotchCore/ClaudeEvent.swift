import Foundation

/// One Claude Code hook payload, as sent by notch-hook.
public struct ClaudeEvent {
    public let name: String
    public let sessionID: String
    public let cwd: String
    public let toolName: String?
    public let toolInput: [String: Any]
    public let transcriptPath: String?
    /// Sent with Stop by newer Claude Code versions.
    public let lastAssistantMessage: String?
    /// From the status line: Claude.ai usage windows ("five_hour", "seven_day").
    public let rateLimits: [String: Any]
    /// Added by notch-hook: the desktop app's session id (local_…) and the app the session runs in.
    public let hostSessionID: String?
    public let appBundleID: String?

    public init?(json: Data) {
        guard let object = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any],
              let name = object["hook_event_name"] as? String else { return nil }
        self.name = name
        sessionID = object["session_id"] as? String ?? "unknown"
        cwd = object["cwd"] as? String ?? ""
        toolName = object["tool_name"] as? String
        toolInput = object["tool_input"] as? [String: Any] ?? [:]
        transcriptPath = object["transcript_path"] as? String
        lastAssistantMessage = object["last_assistant_message"] as? String
        rateLimits = object["rate_limits"] as? [String: Any] ?? [:]
        hostSessionID = object["notch_host_session_id"] as? String
        appBundleID = object["notch_app"] as? String
    }

    public var project: String { (cwd as NSString).lastPathComponent }

    /// Where clicking this session in the notch should take you.
    public var jumpTarget: JumpTarget? {
        if let host = hostSessionID, host.hasPrefix("local_"),
           let url = URL(string: "claude://code/continue?session=\(host)") { return .url(url) }
        if let app = appBundleID { return .app(app) }
        return nil
    }

    /// The start of Claude's final reply, as plain text, for the done banner.
    public var resultPreview: String? {
        let text = lastAssistantMessage ?? transcriptPath.flatMap(Self.lastReply(inTranscript:))
        return text.map(Self.preview).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// The text of the last assistant message in a transcript, read from its end.
    public static func lastReply(inTranscript path: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd() else { return nil }
        try? handle.seek(toOffset: end > 262_144 ? end - 262_144 : 0)
        guard let data = try? handle.readToEnd() else { return nil }
        for line in data.split(separator: 0x0A).reversed() {
            guard let object = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any],
                  object["type"] as? String == "assistant", object["isApiErrorMessage"] as? Bool != true,
                  let content = (object["message"] as? [String: Any])?["content"] as? [[String: Any]] else { continue }
            let text = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n")
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
        }
        return nil
    }

    /// Markdown flattened to one line of plain text: the first paragraph that isn't a heading,
    /// table or code, with links, emphasis and list marks removed.
    public static func preview(_ markdown: String) -> String {
        var inCode = false
        var paragraph: [String] = []
        for raw in markdown.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") { inCode.toggle(); continue }
            if inCode { continue }
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix("|") || line.hasPrefix(">") || line == "---" {
                if !paragraph.isEmpty { break }
                continue
            }
            paragraph.append(line)
        }
        var text = paragraph.joined(separator: " ")
        let rules: [(String, String)] = [
            (#"\[([^\]]+)\]\([^)]*\)"#, "$1"),      // [text](url) → text
            (#"^(?:[-*+]|\d+\.)\s+"#, ""),           // leading list mark
            (#"\s(?:[-*+]|\d+\.)\s+"#, " "),        // list marks of joined lines
            (#"\*\*|__|`"#, ""),                       // bold, code
            (#"\s+"#, " "),
        ]
        for (pattern, template) in rules {
            text = text.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// False for tools whose prompt carries more than a yes or no: a plain Allow
    /// would answer a question with nothing, or wave through an unread plan.
    public var isApprovableFromNotch: Bool {
        let tool = toolName ?? ""
        if ["AskUserQuestion", "ExitPlanMode"].contains(tool) { return false }
        // Access requests (computer use, the browser) are granted in the Claude app's own
        // dialog, so an Allow from the notch can't answer them and the card would hang.
        if tool.hasPrefix("mcp__"), tool.hasSuffix("request_access") || tool.hasSuffix("request_full_control") {
            return false
        }
        return true
    }

    /// A short line for what Claude is doing with this tool, e.g. "Editing Views.swift".
    public var activity: String {
        let tool = toolName ?? ""
        let file = ((toolInput["file_path"] ?? toolInput["notebook_path"]) as? String)
            .map { ($0 as NSString).lastPathComponent } ?? ""
        switch tool {
        case "Bash":
            if let description = toolInput["description"] as? String, !description.isEmpty { return description }
            return "Running \(toolInput["command"] as? String ?? "a command")"
        case "Edit", "MultiEdit", "NotebookEdit": return "Editing \(file)"
        case "Write": return "Writing \(file)"
        case "Read": return "Reading \(file)"
        case "Grep", "Glob": return "Searching for \(toolInput["pattern"] as? String ?? "files")"
        case "WebFetch": return "Reading \(URL(string: toolInput["url"] as? String ?? "")?.host ?? "a web page")"
        case "WebSearch": return "Searching the web for \(toolInput["query"] as? String ?? "")"
        case "Agent", "Task": return "Subagent: \(toolInput["description"] as? String ?? "working")"
        case "Skill": return "Using \(toolInput["skill"] as? String ?? "a skill")"
        case "AskUserQuestion": return "Asking you a question"
        default:
            guard tool.hasPrefix("mcp__") else { return tool.isEmpty ? "Working" : tool }
            // mcp__server__tool_name → "server: tool name"; long uuid-like server names are dropped.
            let parts = tool.dropFirst(5).components(separatedBy: "__")
            let name = (parts.last ?? tool).replacingOccurrences(of: "_", with: " ")
            let server = parts.count > 1 ? parts[0] : ""
            guard !server.isEmpty, server.count <= 20 else { return name }
            return server.replacingOccurrences(of: "_", with: " ") + ": " + name
        }
    }

    /// Claude's multiple-choice questions, when this is an AskUserQuestion the notch can show.
    /// Empty if anything about them doesn't fit, and then the question stays in Claude.
    public var questions: [ClaudeQuestion] {
        guard toolName == "AskUserQuestion", let raw = toolInput["questions"] as? [[String: Any]], !raw.isEmpty else { return [] }
        let parsed = raw.compactMap(ClaudeQuestion.init)
        return parsed.count == raw.count ? parsed : []
    }

    /// The file a successful tool call changed, if any.
    public var changedFile: String? {
        guard ["Edit", "MultiEdit", "Write", "NotebookEdit"].contains(toolName ?? "") else { return nil }
        return (toolInput["file_path"] ?? toolInput["notebook_path"]) as? String
    }

    /// What is being approved, in full. The card scrolls rather than truncating.
    public var summary: String {
        let tool = toolName ?? "Tool"
        switch tool {
        case "Bash":
            return toolInput["command"] as? String ?? tool
        case "Edit", "MultiEdit", "Write", "Read", "NotebookEdit":
            let path = (toolInput["file_path"] ?? toolInput["notebook_path"]) as? String ?? ""
            return "\(tool) \(relative(path))"
        case "WebFetch":
            return "Fetch \(toolInput["url"] as? String ?? "")"
        case "WebSearch":
            return "Search \(toolInput["query"] as? String ?? "")"
        default:
            guard !toolInput.isEmpty,
                  let data = try? JSONSerialization.data(withJSONObject: toolInput, options: [.sortedKeys]),
                  let text = String(data: data, encoding: .utf8) else { return tool }
            return "\(tool) \(text)"
        }
    }

    private func relative(_ path: String) -> String {
        let prefix = cwd.hasSuffix("/") ? cwd : cwd + "/"
        return !cwd.isEmpty && path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
    }
}

/// The single JSON line Claude Code reads from the hook's stdout.
public func permissionDecision(allow: Bool) -> Data {
    var decision: [String: Any] = ["behavior": allow ? "allow" : "deny"]
    if !allow { decision["message"] = "Denied from the notch." }
    let output: [String: Any] = ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": decision]]
    return (try? JSONSerialization.data(withJSONObject: output, options: [.sortedKeys])) ?? Data()
}

/// Answers an AskUserQuestion: Claude Code reads the picks from the tool input's `answers`,
/// keyed by question text, exactly as its own prompt fills them in.
public func questionDecision(toolInput: [String: Any], answers: [String: String]) -> Data {
    var input = toolInput
    input["answers"] = answers
    let decision: [String: Any] = ["behavior": "allow", "updatedInput": input]
    let output: [String: Any] = ["hookSpecificOutput": ["hookEventName": "PermissionRequest", "decision": decision]]
    return (try? JSONSerialization.data(withJSONObject: output, options: [.sortedKeys])) ?? Data()
}

public struct ClaudeQuestion: Equatable {
    public struct Option: Equatable {
        public let label: String
        public let detail: String
    }

    public let question: String
    public let header: String
    public let options: [Option]
    public let multiSelect: Bool

    /// The notch has room for four options, which is also the most Claude offers.
    init?(_ object: [String: Any]) {
        guard let question = object["question"] as? String,
              let options = object["options"] as? [[String: Any]], (1...4).contains(options.count) else { return nil }
        let parsed = options.compactMap { option in
            (option["label"] as? String).map { Option(label: $0, detail: option["description"] as? String ?? "") }
        }
        guard parsed.count == options.count else { return nil }
        self.question = question
        header = object["header"] as? String ?? ""
        self.options = parsed
        multiSelect = object["multiSelect"] as? Bool ?? false
    }

    /// Lines the question takes in the notch, up to `QuestionLayout.maxQuestionLines`.
    /// Multi-select questions have a narrower text column (two buttons beside it).
    public var questionLines: Int {
        QuestionLayout.lines(question, perLine: multiSelect ? 32 : 48, max: QuestionLayout.maxQuestionLines)
    }

    /// True when some option's description needs a second line.
    public var hasLongDetail: Bool { options.contains { $0.detail.count > 36 } }

    /// Several picks go back as one string, the way Claude Code's own prompt joins them.
    public static func answer(_ labels: [String]) -> String { labels.joined(separator: ", ") }
}

/// Somewhere to open from the notch: a deep link, or just an app to bring forward.
public enum JumpTarget: Equatable {
    case url(URL)
    case app(String)
}

/// How much of an agent's usage window is used, and when it resets.
public struct UsageReading: Equatable {
    public var percent: Double
    public var resetsAt: Date?
    /// "5h" or "week".
    public var window: String

    public init(percent: Double, resetsAt: Date?, window: String) {
        self.percent = percent
        self.resetsAt = resetsAt
        self.window = window
    }

    /// A window whose reset has passed counts as empty until fresh numbers arrive.
    public func current(at now: Date = Date()) -> UsageReading {
        guard let resetsAt, resetsAt <= now else { return self }
        return UsageReading(percent: 0, resetsAt: nil, window: window)
    }

    /// The fuller of several windows, since that's the one that will run out first.
    public static func binding(_ readings: [UsageReading], at now: Date = Date()) -> UsageReading? {
        readings.map { $0.current(at: now) }.max { $0.percent < $1.percent }
    }

    /// Reads a reset time given as epoch seconds, epoch milliseconds, or ISO 8601.
    public static func date(_ value: Any?) -> Date? {
        if let number = value as? NSNumber {
            let seconds = number.doubleValue > 1e12 ? number.doubleValue / 1000 : number.doubleValue
            return Date(timeIntervalSince1970: seconds)
        }
        if let text = value as? String {
            if let seconds = Double(text) { return date(NSNumber(value: seconds)) }
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let parsed = formatter.date(from: text) { return parsed }
            formatter.formatOptions = [.withInternetDateTime]
            return formatter.date(from: text)
        }
        return nil
    }

    /// Claude Code's status line `rate_limits`: five_hour / seven_day with used_percentage and resets_at.
    public static func claude(_ limits: [String: Any]) -> UsageReading? {
        let windows: [(String, String)] = [("five_hour", "5h"), ("seven_day", "week")]
        let readings = windows.compactMap { key, label -> UsageReading? in
            guard let window = limits[key] as? [String: Any],
                  let used = ((window["used_percentage"] ?? window["utilization"]) as? NSNumber)?.doubleValue else { return nil }
            return UsageReading(percent: used, resetsAt: date(window["resets_at"]), window: label)
        }
        return binding(readings)
    }
}

/// Rough text measuring for sizing the question card before SwiftUI lays it out.
public enum QuestionLayout {
    public static let maxQuestionLines = 4

    /// Lines `text` wraps to at about `perLine` characters a line, breaking between words.
    public static func lines(_ text: String, perLine: Int, max: Int) -> Int {
        var lines = 1, used = 0
        for word in text.split(separator: " ") {
            let length = word.count
            if used == 0 { used = length; continue }
            if used + 1 + length > perLine { lines += 1; used = length } else { used += 1 + length }
        }
        return min(lines, max)
    }
}

public func doneDuration(_ seconds: Double) -> String {
    let s = Int(seconds.rounded())
    if s < 60 { return "Done in \(s) s" }
    if s < 3600 { return "Done in \(s / 60) min" }
    return "Done in \(s / 3600) h \((s % 3600) / 60) min"
}
