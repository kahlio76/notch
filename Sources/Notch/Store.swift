import AppKit
import Combine
import SwiftUI
import NotchCore

enum Surface: Equatable { case idle, wings, peek, widgets, request, alert, limit, done }
enum ControlSlider: Equatable { case volume, brightness }

struct Track: Equatable {
    var id: String
    var name: String
    var artist: String
    var album: String
    var duration: Double
    var artURL: String
}

struct WeatherNow: Equatable {
    var city: String
    var temperature: Int
    var high: Int
    var low: Int
    var symbol: String
    var label: String
}

struct Peek: Equatable {
    var symbol: String?
    var icon: NSImage?
    /// Shows this person's picture instead of an icon.
    var person: CallPerson?
    var title: String
    var detail: String
    /// A button, which also keeps the peek up longer.
    var offer: PeekOffer?
}

struct PeekOffer: Equatable {
    var title: String
    var accept: () -> Void
    static func == (a: PeekOffer, b: PeekOffer) -> Bool { a.title == b.title }
}

struct ApprovalRequest: Identifiable {
    let id: UUID
    let sessionID: String
    let summary: String
    let project: String
    /// Set when Claude is asking multiple-choice questions rather than for permission.
    var questions: [ClaudeQuestion] = []
    /// Which tool is asking, so the card can be dropped once that tool runs.
    var tool = ""
    let respond: (Bool) -> Void
    var answer: ([String: String]) -> Void = { _ in }
    /// Hands the prompt back to Claude's own window.
    let cancel: () -> Void
    /// The Claude window this came from.
    var jump: JumpTarget? = nil
}

/// What Grok Bot is up to, read from its local transcript.
struct GrokStatus: Equatable {
    var running = false
    var working = false
    var line = ""
    /// The bot that's working, and its avatar colour id from Grok Bot (e.g. "orange").
    var bot = ""
    var color = ""
}

/// What Codex is up to, read from its rollout logs.
struct CodexStatus: Equatable {
    var running = false
    var working = false
    var line = ""
    var project = ""
    /// The thread to open, from the newest working log.
    var threadID = ""
}

/// An agent ran out of usage, or got it back.
struct LimitBanner: Equatable {
    var id = UUID()
    var agent: String
    var reached: Bool
    var detail: String
}

struct DoneBanner: Equatable {
    /// Which agent finished: "Claude Code" or "Codex".
    var agent = "Claude Code"
    var title: String
    /// The start of Claude's final reply.
    var preview: String
    /// Project, plus files changed when there were any.
    var meta: String
    var jump: JumpTarget?
}

struct ClaudeSession {
    var project: String
    var startedAt: Date?
    var files: Set<String> = []
    var lastEvent = Date()
    /// What it's doing right now, e.g. "Editing Views.swift".
    var activity: String?
    /// Where to open this session.
    var jump: JumpTarget?
    var working: Bool { startedAt != nil }
}

/// All state the notch draws. Touched only on the main thread.
final class NotchStore: ObservableObject {
    static let panelWidth: CGFloat = 620
    /// The music card and the agents card (three rows: Claude Code, Codex, Grok Bot).
    static let cardsHeight: CGFloat = 138
    static let callRowHeight: CGFloat = 54
    static let dueRowHeight: CGFloat = 32
    /// Width of each side of the compact notch.
    static let wingWidth: CGFloat = 42

    @Published var notchWidth: CGFloat = 185
    @Published var notchHeight: CGFloat = 32
    @Published var hovering = false
    /// The mouse has rested on the notch but hasn't stayed long enough to open it.
    @Published var nudged = false
    @Published var pinnedApps: [String] = []
    @Published var activeSlider: ControlSlider?
    @Published var volume: Float = 0
    @Published var brightness: Float = 0

    @Published var peek: Peek?
    private var peekQueue: [Peek] = []
    private var peekTimer: Timer?
    @Published var alert: NotchAlert?
    private var alertQueue: [NotchAlert] = []
    private var alertTimer: Timer?

    @Published var track: Track?
    @Published var isPlaying = false
    @Published var artwork: NSImage?
    @Published var musicNeedsPermission = false
    @Published var spotifyRunning = false
    @Published var lyrics: [LyricLine] = []
    var positionAnchor: (position: Double, at: Date) = (0, Date())

    @Published var discordCall: Call?
    @Published var faceTimeCall: Call?
    var call: Call? { discordCall ?? faceTimeCall }
    /// The volume mixer is showing in place of the music and agents cards.
    @Published var showMixer = false

    /// Where the music is coming out.
    @Published var output: AudioOutput?
    /// Keeps the panel open while the mouse is in a menu that reaches past it, or dragging.
    var holdOpen = false
    /// Nil when there's no Spotify account, or the song can't be liked.
    @Published var heart: Heart?
    @Published var upNext: [QueuedSong] = []
    /// Only set when the headphones are running low.
    @Published var outputBattery: Int?

    /// Set while it's time to walk to class.
    @Published var leaving: Leaving?

    /// Unfinished TickTick tasks for the week, and the ones just ticked here.
    @Published var tasks: [DueTask] = []
    @Published var checkedTasks: Set<String> = []
    var dueTasks: [DueTask] { DueTask.upcoming(tasks, at: Date()) }

    @Published var weather: WeatherNow?
    @Published var grok = GrokStatus()
    @Published var codex = CodexStatus()
    /// Usage per agent name ("Claude Code", "Codex", "Grok Bot"), for the meters in the panel.
    @Published var usage: [String: UsageReading] = [:]
    /// Set by the dismiss button, so the panel doesn't reopen until the mouse leaves the notch.
    var hoverSuppressed = false

    @Published var requests: [ApprovalRequest] = []
    @Published var done: DoneBanner?
    @Published var limit: LimitBanner?
    /// The front permission or question card has waited too long.
    @Published var nagging = false
    private var nagTimer: Timer?
    static let nagAfter: TimeInterval = 120
    private var limitQueue: [LimitBanner] = []
    private var limitTimer: Timer?
    @Published var sessions: [String: ClaudeSession] = [:]
    /// Progress through the front request's questions.
    @Published var questionStep = 0
    @Published var picked: Set<Int> = []
    private var answers: [String: String] = [:]
    private var frontShownAt = Date.distantPast
    private var doneTimer: Timer?

    var claudeWorking: Bool { sessions.values.contains { $0.working } }

    /// Grid colours for each busy agent, in the order the compact notch shows them.
    var workingAgents: [Color] {
        var tints: [Color] = []
        if claudeWorking { tints.append(PixelTint.claude) }
        if codex.working { tints.append(PixelTint.codex) }
        if grok.working { tints.append(PixelTint.grok(grok.color)) }
        return tints
    }

    /// The session to show in the panel: the most recently active working one, else the latest.
    var currentSession: ClaudeSession? {
        sessions.values.max { ($0.working ? 1 : 0, $0.lastEvent) < ($1.working ? 1 : 0, $1.lastEvent) }
    }

    /// Folds the panel back up. Pending permission requests are left alone.
    func dismissPanel() {
        switch surface {
        case .alert: dismissAlert()
        case .done: doneTimer?.invalidate(); done = nil
        case .limit: dismissLimit()
        default: break
        }
        hoverSuppressed = hovering || hoverSuppressed
        hovering = false
        nudged = false
        activeSlider = nil
        showMixer = false
    }
    var position: Double {
        positionAnchor.position + (isPlaying ? Date().timeIntervalSince(positionAnchor.at) : 0)
    }

    var surface: Surface {
        if !requests.isEmpty { return .request }
        if hovering { return .widgets }
        if alert != nil { return .alert }
        if limit != nil { return .limit }
        if done != nil { return .done }
        if peek != nil { return .peek }
        if leaving != nil || call != nil || !workingAgents.isEmpty || (track != nil && isPlaying) { return .wings }
        return .idle
    }

    var surfaceSize: CGSize {
        let nudge: CGFloat = nudged ? 1 : 0
        switch surface {
        case .idle: return CGSize(width: notchWidth + 12 * nudge, height: notchHeight + 8 * nudge)
        case .wings: return CGSize(width: notchWidth + Self.wingWidth * 2 + 12 * nudge, height: notchHeight + 8 * nudge)
        case .peek: return CGSize(width: max(notchWidth + 40, 240) + 12 * nudge, height: notchHeight + 34 + 8 * nudge)
        case .widgets:
            let slider: CGFloat = activeSlider == nil ? 0 : 32
            let lyricsArea: CGFloat = track == nil ? 0 : 50
            let classRow: CGFloat = leaving == nil ? 0 : Self.dueRowHeight + 8
            let dueRow: CGFloat = dueTasks.isEmpty ? 0 : Self.dueRowHeight + 8
            let callRow: CGFloat = call == nil ? 0 : Self.callRowHeight + 8
            return CGSize(width: Self.panelWidth, height: notchHeight + 8 + callRow + Self.cardsHeight + slider + classRow + dueRow + lyricsArea + 14)
        case .request:
            guard let question = currentQuestion else { return CGSize(width: Self.panelWidth, height: notchHeight + 118) }
            let rows = CGFloat((question.options.count + 1) / 2)
            // The base height fits two lines of question; longer ones and two-line descriptions grow the card.
            let extraLines = CGFloat(max(0, question.questionLines - 2)) * 18
            let row: CGFloat = question.hasLongDetail ? 52 : 38
            return CGSize(width: Self.panelWidth, height: notchHeight + 92 + extraLines + rows * (row + 8))
        case .alert: return CGSize(width: Self.panelWidth, height: notchHeight + 80)
        case .done: return CGSize(width: Self.panelWidth, height: notchHeight + 92)
        case .limit: return CGSize(width: Self.panelWidth, height: notchHeight + 70)
        }
    }

    var isPanel: Bool { [.widgets, .request, .alert, .limit, .done].contains(surface) }
    /// How far the shape flares out where it meets the top of the screen.
    var topRadius: CGFloat { isPanel ? 19 : 6 }
    var bottomRadius: CGFloat { isPanel ? 24 : 14 }

    // MARK: Peeks

    func show(peek new: Peek) {
        if peek == nil { present(new) } else if peekQueue.count < 2 { peekQueue.append(new) }
    }

    private func present(_ new: Peek) {
        peek = new
        peekTimer?.invalidate()
        peekTimer = Timer.scheduledTimer(withTimeInterval: new.offer == nil ? 2.4 : 7, repeats: false) { [weak self] _ in self?.dismissPeek() }
    }

    private func dismissPeek() {
        peekTimer?.invalidate()
        peek = nil
        if !peekQueue.isEmpty { present(peekQueue.removeFirst()) }
    }

    func acceptPeek() {
        let offer = peek?.offer
        dismissPeek()
        offer?.accept()
    }

    // MARK: Notifications

    /// Shows a notification for a few seconds. A burst waits its turn, keeping only the newest few.
    func show(alert new: NotchAlert) {
        guard alert == nil else {
            alertQueue.append(new)
            if alertQueue.count > 3 { alertQueue.removeFirst() }
            return
        }
        alert = new
        alertTimer?.invalidate()
        alertTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in self?.dismissAlert() }
    }

    func openAlert() {
        guard let alert else { return }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: alert.bundleID) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
        dismissAlert()
    }

    /// The panel folds back up before the next one drops, so each reads as its own arrival.
    func dismissAlert() {
        alertTimer?.invalidate()
        alert = nil
        guard !alertQueue.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self, self.alert == nil, !self.alertQueue.isEmpty else { return }
            self.show(alert: self.alertQueue.removeFirst())
        }
    }

    // MARK: Usage limits

    /// Shows a limit banner for a few seconds; several at once take turns.
    func show(limit new: LimitBanner) {
        guard limit == nil else { limitQueue.append(new); return }
        limit = new
        limitTimer?.invalidate()
        limitTimer = Timer.scheduledTimer(withTimeInterval: 7, repeats: false) { [weak self] _ in self?.dismissLimit() }
    }

    func dismissLimit() {
        limitTimer?.invalidate()
        limit = nil
        guard !limitQueue.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            guard let self, self.limit == nil, !self.limitQueue.isEmpty else { return }
            self.show(limit: self.limitQueue.removeFirst())
        }
    }

    // MARK: Claude

    func handle(_ event: ClaudeEvent, preview: String? = nil) {
        if event.name == "StatusLine" {
            if let reading = UsageReading.claude(event.rateLimits), usage["Claude Code"] != reading {
                usage["Claude Code"] = reading
            }
            return
        }
        var session = sessions[event.sessionID] ?? ClaudeSession(project: event.project)
        session.lastEvent = Date()
        if let jump = event.jumpTarget { session.jump = jump }
        switch event.name {
        case "SessionStart":
            sessions[event.sessionID] = session
        case "UserPromptSubmit":
            session.startedAt = Date()
            session.files = []
            session.activity = "Thinking"
            sessions[event.sessionID] = session
            cancelRequests(for: event.sessionID, reason: "you sent a message (UserPromptSubmit)")
        case "PreToolUse":
            if session.startedAt == nil { session.startedAt = Date() }
            session.activity = event.activity
            sessions[event.sessionID] = session
        case "PostToolUse":
            // Covers sessions that started before the app did.
            if session.startedAt == nil { session.startedAt = Date() }
            if let file = event.changedFile { session.files.insert(file) }
            session.activity = "Thinking"
            sessions[event.sessionID] = session
            // The tool ran, so its prompt was answered somewhere else (the Claude app or terminal).
            for request in requests where request.sessionID == event.sessionID
                && request.tool == (event.toolName ?? "") && request.summary == event.summary {
                if !request.questions.isEmpty {
                    QuestionLog.write(request.sessionID, request.project, "closed: answered somewhere else (PostToolUse)")
                }
                request.cancel()
                remove(requestID: request.id)
            }
        case "Stop":
            if let started = session.startedAt {
                let count = session.files.count
                let files = count == 0 ? "" : " · \(count) file\(count == 1 ? "" : "s") changed"
                show(done: DoneBanner(title: doneDuration(Date().timeIntervalSince(started)),
                                      preview: preview ?? "Finished", meta: session.project + files, jump: session.jump))
            }
            session.startedAt = nil
            session.activity = nil
            sessions[event.sessionID] = session
            cancelRequests(for: event.sessionID, reason: "Claude's turn ended (Stop)")
        case "SessionEnd":
            sessions[event.sessionID] = nil
            cancelRequests(for: event.sessionID, reason: "session ended")
        default:
            break
        }
    }

    /// A session killed mid-turn never sends Stop, so a quiet one stops counting as working.
    func expireQuietSessions() {
        for (id, session) in sessions where session.working && Date().timeIntervalSince(session.lastEvent) > 900 {
            sessions[id]?.startedAt = nil
            sessions[id]?.activity = nil
        }
    }

    /// Keeps the done banner up while the mouse is on it.
    func holdDone() { doneTimer?.invalidate() }

    private var bannerUnderMouse = false

    /// The mouse moved onto or off a banner: the done banner waits while it's under the mouse,
    /// and closes a few seconds after the mouse leaves.
    func bannerHovered(_ inside: Bool) {
        guard inside != bannerUnderMouse else { return }
        bannerUnderMouse = inside
        guard done != nil else { return }
        if inside {
            holdDone()
        } else {
            doneTimer = Timer.scheduledTimer(withTimeInterval: 4, repeats: false) { [weak self] _ in self?.done = nil }
        }
    }


    func show(done banner: DoneBanner) {
        // You're already looking at Claude, so its banner would only repeat what's on screen.
        if banner.agent == "Claude Code",
           NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.anthropic.claudefordesktop" { return }
        done = banner
        bannerUnderMouse = false
        doneTimer?.invalidate()
        doneTimer = Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { [weak self] _ in self?.done = nil }
    }

    func add(_ request: ApprovalRequest) {
        if requests.isEmpty { newFront() }
        requests.append(request)
    }

    func remove(requestID: UUID) {
        let wasFront = requests.first?.id == requestID
        requests.removeAll { $0.id == requestID }
        if wasFront { newFront() }
        if requests.isEmpty { nagTimer?.invalidate(); nagging = false }
    }

    private func newFront() {
        frontShownAt = Date()
        questionStep = 0
        picked = []
        answers = [:]
        // A card left unanswered for two minutes pulses and chimes once, in case you walked away.
        nagging = false
        nagTimer?.invalidate()
        nagTimer = Timer.scheduledTimer(withTimeInterval: Self.nagAfter, repeats: false) { [weak self] _ in
            guard let self, !self.requests.isEmpty else { return }
            self.nagging = true
            NSSound(named: "Glass")?.play()
        }
    }

    /// The question on screen, if the front request is asking questions.
    var currentQuestion: ClaudeQuestion? {
        guard let questions = requests.first?.questions, questionStep < questions.count else { return nil }
        return questions[questionStep]
    }

    /// Picks an option. On a multi-select question it toggles instead, and `submitPicks` moves on.
    func choose(option index: Int) {
        guard let question = currentQuestion, index < question.options.count, settled else { return }
        if question.multiSelect {
            if picked.contains(index) { picked.remove(index) } else { picked.insert(index) }
        } else {
            record(question, [question.options[index].label])
        }
    }

    func submitPicks() {
        guard let question = currentQuestion, question.multiSelect, !picked.isEmpty, settled else { return }
        record(question, picked.sorted().map { question.options[$0].label })
    }

    /// Leaves the prompt for Claude's own window, e.g. to type an answer that isn't on the list.
    func passToClaude() {
        guard let front = requests.first, settled else { return }
        if !front.questions.isEmpty { QuestionLog.write(front.sessionID, front.project, "closed: you chose In Claude") }
        front.cancel()
        remove(requestID: front.id)
        if let jump = front.jump ?? sessions[front.sessionID]?.jump { open(jump) }
    }

    /// Opens a session's window, or brings its app forward.
    func open(_ target: JumpTarget) {
        switch target {
        case .url(let url):
            NSWorkspace.shared.open(url)
        case .app(let bundleID):
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
                app.activate()
            } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            }
        }
    }

    /// Opens what the done banner is about, and folds the panel.
    func openDone() {
        guard let jump = done?.jump else { return }
        dismissPanel()
        open(jump)
    }

    private func record(_ question: ClaudeQuestion, _ labels: [String]) {
        guard let front = requests.first else { return }
        answers[question.question] = ClaudeQuestion.answer(labels)
        if questionStep + 1 < front.questions.count {
            questionStep += 1
            picked = []
            // A quick double click shouldn't also answer the next question.
            frontShownAt = Date()
        } else {
            QuestionLog.write(front.sessionID, front.project, "answered in notch")
            front.answer(answers)
            remove(requestID: front.id)
        }
    }

    private var settled: Bool { Date().timeIntervalSince(frontShownAt) > 0.4 }

    private func cancelRequests(for sessionID: String, reason: String) {
        for request in requests where request.sessionID == sessionID {
            if !request.questions.isEmpty { QuestionLog.write(sessionID, request.project, "closed: " + reason) }
            request.cancel()
            remove(requestID: request.id)
        }
    }

    /// Ignores input in the first moments a card is up, so a click or keypress
    /// meant for something else can't approve a request that just appeared.
    func decide(allow: Bool) {
        guard let front = requests.first, front.questions.isEmpty, settled else { return }
        front.respond(allow)
        remove(requestID: front.id)
    }
}
