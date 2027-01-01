import AppKit
import NotchCore
import SwiftUI

/// `Notch --snapshot <dir>` renders every surface to PNGs with demo data, without
/// touching Spotify, the socket or the real window. Used to check the layout.
@MainActor
enum Snapshot {
    static func run(to directory: String) {
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let art = NSImage(size: NSSize(width: 80, height: 80), flipped: false) { rect in
            NSColor.systemIndigo.setFill(); rect.fill()
            return true
        }
        func demo() -> NotchStore {
            let store = NotchStore()
            store.notchHeight = 37
            store.pinnedApps = Config().pinnedApps
            store.track = Track(id: "1", name: "Low Tide", artist: "Nova Lane", album: "", duration: 200, artURL: "")
            store.isPlaying = true
            store.artwork = art
            store.lyrics = [LyricLine(time: 0, text: "Blue on blue, the harbor hums"), LyricLine(time: 999, text: "Low tide, low tide, here it comes")]
            store.positionAnchor = (1, Date())
            store.weather = WeatherNow(city: "Cupertino", temperature: 60, high: 61, low: 55, symbol: "cloud.rain.fill", label: "Rain")
            store.sessions["s"] = ClaudeSession(project: "notch", startedAt: Date(), activity: "Editing Views.swift")
            store.grok = GrokStatus(running: true, working: false, line: "Idle")
            store.codex = CodexStatus(running: true, working: true, line: "Lean verified the cloning inequality", project: "lean-proofs")
            store.usage = ["Claude Code": UsageReading(percent: 34, resetsAt: Date().addingTimeInterval(7200), window: "5h"),
                           "Codex": UsageReading(percent: 78, resetsAt: Date().addingTimeInterval(3000), window: "5h"),
                           "Grok Bot": UsageReading(percent: 15, resetsAt: Date().addingTimeInterval(4 * 86400), window: "week")]
            return store
        }
        var cases: [(String, NotchStore)] = []
        let widgets = demo(); widgets.hovering = true
        cases.append(("widgets", widgets))
        let empty = demo(); empty.hovering = true; empty.track = nil; empty.isPlaying = false; empty.activeSlider = .volume; empty.volume = 0.6
        cases.append(("empty-slider", empty))
        let request = demo()
        request.add(ApprovalRequest(id: UUID(), sessionID: "s", summary: "vercel deploy --prod && rm -rf ./build && echo a much longer command that has to wrap onto more than one line so it scrolls", project: "portfolio", respond: { _ in }, cancel: {}))
        cases.append(("request", request))
        let question = demo()
        let ask = #"{"hook_event_name":"PermissionRequest","session_id":"s","cwd":"/a/portfolio","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Should I deploy the new homepage now, or wait for the image fixes?","header":"Deploy","multiSelect":false,"options":[{"label":"Deploy now","description":"Ship it; images follow later"},{"label":"Wait","description":"Hold until the fixes land"},{"label":"Preview only","description":"Deploy to a preview URL"}]},{"question":"Anything else?","header":"More","options":[{"label":"No"}]}]}}"#
        if let event = ClaudeEvent(json: Data(ask.utf8)) {
            question.add(ApprovalRequest(id: UUID(), sessionID: "s", summary: event.summary, project: event.project,
                                         questions: event.questions, respond: { _ in }, cancel: {}))
        }
        cases.append(("question", question))
        let long = demo()
        let longAsk = #"{"hook_event_name":"PermissionRequest","session_id":"s","cwd":"/a/notch","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Test 4 (long text): this question is deliberately much longer than usual, to check whether a question that wraps onto several lines still makes it into the notch, or whether the extra length is what makes some questions skip it. Did it show?","header":"Test 4","multiSelect":false,"options":[{"label":"Showed in notch","description":"The notch expanded with this question, even though the text and these option descriptions run long enough that they may need to wrap or be cut off"},{"label":"Not in notch","description":"Only Claude's own window showed it, so long text could be the reason some questions don't appear"},{"label":"Showed but cut off","description":"It appeared, but the question or the options were clipped badly enough to be hard to read"}]}]}}"#
        if let event = ClaudeEvent(json: Data(longAsk.utf8)) {
            long.add(ApprovalRequest(id: UUID(), sessionID: "s", summary: event.summary, project: event.project,
                                     questions: event.questions, respond: { _ in }, cancel: {}))
        }
        cases.append(("question-long", long))
        let nag = demo()
        nag.add(ApprovalRequest(id: UUID(), sessionID: "s", summary: "rm -rf ./build", project: "portfolio", respond: { _ in }, cancel: {}))
        nag.nagging = true
        cases.append(("request-nag", nag))
        let done = demo(); done.done = DoneBanner(title: "Done in 10 s", preview: "The agent icons now sit centred in the gap between the real notch and the drawn one, and they recentre whenever an agent starts or stops.", meta: "portfolio · 2 files changed", jump: .app("com.anthropic.claudefordesktop"))
        cases.append(("done", done))
        let codexDone = demo(); codexDone.done = DoneBanner(agent: "Codex", title: "Done in 4 m", preview: "Lean verified the cloning inequality. It gives the bound we wanted for every graph with at least five vertices.", meta: "lean-proofs")
        cases.append(("done-codex", codexDone))
        let alert = demo()
        let plist = try? PropertyListSerialization.data(fromPropertyList: ["app": "com.apple.mobilesms", "date": Date().timeIntervalSinceReferenceDate,
            "req": ["titl": "Sam", "body": "are we still on for dinner at 7? i can drive if you want"]], format: .binary, options: 0)
        if let plist, let note = SystemNotification(id: 1, plist: plist) { alert.alert = NotchAlert(note) }
        cases.append(("alert", alert))
        let limit = demo(); limit.limit = LimitBanner(agent: "Codex", reached: true, detail: "Resets at 8:43 PM")
        cases.append(("limit", limit))
        let back = demo(); back.limit = LimitBanner(agent: "Claude Code", reached: false, detail: "Usage is available again")
        cases.append(("limit-back", back))
        let peek = demo(); peek.peek = Peek(symbol: "bolt.fill", icon: nil, title: "Charging", detail: "82%")
        cases.append(("peek", peek))
        let joined = demo(); joined.peek = Peek(person: CallPerson(id: "Alex", name: "Alex"), title: "Alex", detail: "joined")
        cases.append(("peek-joined", joined))
        let wings = demo(); wings.sessions["s"] = ClaudeSession(project: "x", startedAt: Date())
        cases.append(("wings", wings))
        let solo = demo(); solo.codex = CodexStatus(running: true, working: false, line: "Idle")
        solo.sessions["s"] = ClaudeSession(project: "x", startedAt: Date())
        cases.append(("wings-claude-only", solo))
        let three = demo(); three.sessions["s"] = ClaudeSession(project: "x", startedAt: Date())
        three.grok = GrokStatus(running: true, working: true, line: "Logging the paninis", bot: "Dietition", color: "orange")
        cases.append(("wings-three", three))

        var people = ["Sam", "Alex", "Jordan Lee", "Priya"].map { CallPerson(id: $0, name: $0) }
        people[0].speaking = true
        people[2].muted = true
        let discord = demo(); discord.hovering = true
        discord.discordCall = Call(app: .discord, title: "Lounge", people: people, lastSpeaker: "Sam")
        cases.append(("call-discord", discord))
        let crowd = demo(); crowd.hovering = true; crowd.activeSlider = .volume
        crowd.discordCall = Call(app: .discord, title: "Game night", people: (1...14).map { CallPerson(id: "\($0)", name: "Person \($0)", speaking: $0 == 12) })
        cases.append(("call-crowd", crowd))
        let faceTime = demo(); faceTime.hovering = true
        faceTime.faceTimeCall = Call(app: .faceTime, title: "FaceTime", people: [CallPerson(id: "them", name: "Them", speaking: true), CallPerson(id: "you", name: "You")])
        cases.append(("call-facetime", faceTime))
        for (name, output) in [("out-mac", AudioOutput(device: "MacBook Air Speakers", connection: .builtIn)),
                               ("out-airpods", AudioOutput(device: "Sam’s AirPods Pro", connection: .bluetooth)),
                               ("out-long", AudioOutput(device: "External Headphones", connection: .builtIn)),
                               ("out-phone", .elsewhere)] {
            let music = demo(); music.hovering = true; music.output = output
            cases.append((name, music))
        }
        for (name, heart) in [("heart-on", Heart.on), ("heart-off", .off)] {
            let song = demo(); song.hovering = true; song.heart = heart; song.output = AudioOutput(device: "AirPods Pro", connection: .bluetooth)
            song.positionAnchor = (71, Date())
            if heart == .off { song.track?.name = "A song with a name that is much too long to fit" }
            cases.append((name, song))
        }
        let low = demo(); low.hovering = true; low.output = AudioOutput(device: "AirPods Pro", connection: .bluetooth); low.outputBattery = 14
        cases.append(("battery", low))
        let offer = demo(); offer.peek = Peek(symbol: "iphone", title: "iPhone", detail: "playing", offer: PeekOffer(title: "Play here") {})
        cases.append(("play-here", offer))
        for (name, minutes, late) in [("leaving", 12, false), ("leaving-late", 8, true)] {
            let walk = demo(); walk.leaving = Leaving(minutes: minutes, late: late)
            cases.append((name, walk))
        }
        let due = demo(); due.hovering = true
        due.tasks = [DueTask(id: "a", projectID: "p", title: "Calc HW 12 on MyLab, which has a title long enough that it has to be cut off before the end", due: Date().addingTimeInterval(2400)),
                     DueTask(id: "b", projectID: "p", title: "Lab report", due: Date().addingTimeInterval(9000))]
        cases.append(("due", due))
        let room = demo(); room.hovering = true
        room.leaving = Leaving(minutes: 12, late: false, name: "Biology Lec", place: "SMTH 101", walk: 9)
        cases.append(("class-room", room))
        let tall = demo(); tall.hovering = true; tall.activeSlider = .volume; tall.discordCall = discord.discordCall
        tall.tasks = [DueTask(id: "a", projectID: "p", title: "Lab report", due: Date().addingTimeInterval(9000))]
        tall.checkedTasks = ["a"]
        tall.leaving = Leaving(minutes: 8, late: true, name: "Biology Lec", place: "SMTH 101", walk: 12)
        cases.append(("due-tallest", tall))
        people[1].speaking = true
        let talking = demo(); talking.discordCall = Call(app: .discord, title: "Lounge", people: people)
        cases.append(("wings-call", talking))
        let quiet = demo(); quiet.discordCall = Call(app: .discord, title: "Lounge", people: [CallPerson(id: "a", name: "Alex")], lastSpeaker: "a")
        cases.append(("wings-call-quiet", quiet))

        for (name, store) in cases {
            for (schemeName, scheme) in [("dark", ColorScheme.dark)] {
                let size = store.surfaceSize
                let view = RootView(store: store)
                    .environment(\.colorScheme, scheme)
                    .frame(width: size.width + store.topRadius * 2, height: size.height)
                    .background(Color(red: 0.4, green: 0.45, blue: 0.55))
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                guard let image = renderer.cgImage,
                      let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { continue }
                try? png.write(to: URL(fileURLWithPath: "\(directory)/\(name)-\(schemeName).png"))
            }
        }
    }
}
