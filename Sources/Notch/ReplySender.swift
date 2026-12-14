import AppKit
import ApplicationServices
import NotchCore

/// Presses Cmd-V and Return in the session the notch just opened. Needs Accessibility permission,
/// and only types once the expected app is frontmost, so a reply can't land in another window.
enum ReplySender {
    /// The last reply failed for lack of Accessibility permission.
    static var needsPermission = false

    /// The app a jump target opens in.
    static func bundleID(for target: JumpTarget) -> String? {
        switch target {
        case .app(let id): return id
        case .url(let url):
            switch url.scheme {
            case "claude": return "com.anthropic.claudefordesktop"
            case "codex": return CodexService.bundleID
            default: return nil
            }
        }
    }

    /// Each step goes to ~/.notch/reply.log, so a reply that didn't send can be traced.
    static func log(_ message: String) {
        let path = Config.directory + "/reply.log"
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        let line = "\(formatter.string(from: Date())) \(message)\n"
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = FileHandle(forWritingAtPath: path) else { return }
        handle.seekToEndOfFile()
        handle.write(Data(line.utf8))
        try? handle.close()
    }

    static func send(to target: JumpTarget, done finish: @escaping (Bool) -> Void) {
        let done: (Bool) -> Void = { sent in
            log(sent ? "sent" : "not sent, left on clipboard")
            finish(sent)
        }
        log("reply for \(target): trusted=\(AXIsProcessTrusted()) front=\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?")")
        // Asks once for Accessibility; until it's granted, the reply stays on the clipboard.
        guard AXIsProcessTrusted() else {
            log("no Accessibility permission: opening its Settings page")
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
            needsPermission = true
            return done(false)
        }
        needsPermission = false
        guard let app = bundleID(for: target) else { return done(false) }
        waitForFront(app, tries: 20) { front in
            log("waiting for \(app): \(front ? "in front" : "never came forward, front is \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?")")")
            guard front else { return done(false) }
            // Give the session a moment to load and focus its message box.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == app else { return done(false) }
                log("pressing Cmd-V")
                press(9, flags: .maskCommand) // V
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == app else { return done(false) }
                    press(36) // Return
                    done(true)
                }
            }
        }
    }

    private static func waitForFront(_ app: String, tries: Int, _ then: @escaping (Bool) -> Void) {
        if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == app { return then(true) }
        guard tries > 0 else { return then(false) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { waitForFront(app, tries: tries - 1, then) }
    }

    private static func press(_ key: CGKeyCode, flags: CGEventFlags = []) {
        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
    }
}
