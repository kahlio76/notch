import Foundation
import NotchCore

/// Writes each step of Claude's multiple-choice questions to ~/.notch/questions.log, so a question
/// that never reached the notch can be traced: did the hook fire, was it shown, what closed it.
enum QuestionLog {
    private static let queue = DispatchQueue(label: "notch.questionlog", qos: .utility)
    private static let path = Config.directory + "/questions.log"
    private static let keepLines = 400
    private static var writes = 0
    /// Sessions whose question was announced by PreToolUse and still awaits its PermissionRequest.
    private static var awaiting: [String: DispatchWorkItem] = [:]

    /// The first question's text, shortened, for telling log lines apart.
    static func label(_ event: ClaudeEvent) -> String {
        let raw = (event.toolInput["questions"] as? [[String: Any]])?.first?["question"] as? String ?? "?"
        return raw.count > 70 ? String(raw.prefix(70)) + "…" : raw
    }

    static func write(_ sessionID: String, _ project: String, _ message: String) {
        let line = "\(stamp()) [\(sessionID.prefix(8)) \(project)] \(message)\n"
        queue.async {
            if !FileManager.default.fileExists(atPath: path) {
                FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            guard let handle = FileHandle(forWritingAtPath: path) else { return }
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
            writes += 1
            if writes % 100 == 0 { trim() }
        }
    }

    /// PreToolUse for AskUserQuestion: a PermissionRequest should follow within moments.
    static func announced(_ event: ClaudeEvent) {
        write(event.sessionID, event.project, "asked (PreToolUse): \(label(event))")
        let check = DispatchWorkItem {
            awaiting[event.sessionID] = nil
            write(event.sessionID, event.project, "MISSED: no PermissionRequest reached the notch within 3 s")
        }
        queue.async {
            awaiting[event.sessionID]?.cancel()
            awaiting[event.sessionID] = check
            queue.asyncAfter(deadline: .now() + 3, execute: check)
        }
    }

    /// The PermissionRequest for a question arrived.
    static func arrived(_ event: ClaudeEvent, shown: Bool) {
        queue.async {
            awaiting[event.sessionID]?.cancel()
            awaiting[event.sessionID] = nil
        }
        if shown {
            write(event.sessionID, event.project, "shown in notch: \(label(event))")
        } else {
            let counts = (event.toolInput["questions"] as? [[String: Any]] ?? [])
                .map { ($0["options"] as? [Any])?.count ?? 0 }
            write(event.sessionID, event.project, "NOT shown, options don't fit the notch (option counts \(counts)): \(label(event))")
        }
    }

    private static func stamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: Date())
    }

    private static func trim() {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        guard lines.count > keepLines else { return }
        try? (lines.suffix(keepLines).joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }
}
