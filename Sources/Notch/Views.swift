import AppKit
import NotchCore
import ServiceManagement
import SwiftUI

struct Matte {
    let scheme: ColorScheme
    var panel: Color { scheme == .dark ? Color.black : Color(red: 0.93, green: 0.935, blue: 0.945) }
    var card: Color { scheme == .dark ? Color.white.opacity(0.1) : Color.white.opacity(0.85) }
    var primary: Color { scheme == .dark ? Color.white.opacity(0.94) : Color.black.opacity(0.86) }
    var secondary: Color { scheme == .dark ? Color.white.opacity(0.55) : Color.black.opacity(0.5) }
    var tertiary: Color { scheme == .dark ? Color.white.opacity(0.32) : Color.black.opacity(0.3) }
}

/// The notch outline: flat along the top of the screen, flaring out at the top corners.
struct NotchShape: Shape {
    var top: CGFloat
    var bottom: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(top, bottom) }
        set { top = newValue.first; bottom = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.minX + top, y: rect.minY + top), control: CGPoint(x: rect.minX + top, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.minX + top, y: rect.maxY - bottom))
        path.addQuadCurve(to: CGPoint(x: rect.minX + top + bottom, y: rect.maxY), control: CGPoint(x: rect.minX + top, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - top - bottom, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - top, y: rect.maxY - bottom), control: CGPoint(x: rect.maxX - top, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX - top, y: rect.minY + top))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: rect.maxX - top, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

/// A blur and fade that scales from the top edge, so content grows out of the notch.
private struct NotchContentEffect: ViewModifier {
    let hidden: Bool

    func body(content: Content) -> some View {
        content
            .blur(radius: hidden ? 8 : 0)
            .scaleEffect(hidden ? 0.96 : 1, anchor: .top)
            .opacity(hidden ? 0 : 1)
    }
}

extension AnyTransition {
    static var notchContent: AnyTransition {
        .modifier(active: NotchContentEffect(hidden: true), identity: NotchContentEffect(hidden: false))
    }
}

struct RootView: View {
    @ObservedObject var store: NotchStore
    @Environment(\.colorScheme) private var scheme

    /// Critically damped, so opening and closing glide with no wobble. Only the hover nudge bounces.
    private var motion: Animation {
        if store.nudged { return .bouncy.speed(1.2) }
        return store.isPanel
            ? .spring(response: 0.42, dampingFraction: 1.0)
            : .spring(response: 0.45, dampingFraction: 1.0)
    }

    private var contentTransition: AnyTransition {
        .asymmetric(
            insertion: .notchContent.animation(.smooth(duration: 0.32).delay(0.06)),
            removal: .notchContent.animation(.smooth(duration: 0.16))
        )
    }

    var body: some View {
        let surface = store.surface
        let size = store.surfaceSize
        let isPanel = store.isPanel
        let shape = NotchShape(top: store.topRadius, bottom: store.bottomRadius)

        ZStack(alignment: .top) {
            (isPanel ? Matte(scheme: scheme).panel : Color.black)
            if isPanel { PanelView(store: store).transition(contentTransition) }
            if surface == .wings { WingsView(store: store).transition(contentTransition) }
            if surface == .peek, let peek = store.peek { PeekView(peek: peek, top: store.notchHeight, accept: store.acceptPeek).transition(contentTransition) }
            // The hardware notch stays black in either theme.
            UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10)
                .fill(Color.black)
                .frame(width: store.notchWidth, height: store.notchHeight)
        }
        .frame(width: size.width + store.topRadius * 2, height: size.height, alignment: .top)
        .clipShape(shape)
        .overlay { if store.nagging && surface == .request { NagGlow(shape: shape) } }
        .background(shape.fill(Color.black.opacity(0.001)).shadow(color: .black.opacity(isPanel ? 0.3 : 0), radius: 12, y: 5))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(motion, value: surface)
        .animation(motion, value: size)
    }
}

// MARK: Compact

/// Minutes until class, from when you have to leave. Orange once the walk takes longer than that.
struct LeavingBadge: View {
    let leaving: Leaving

    var body: some View {
        HStack(spacing: 1.5) {
            Image(systemName: "figure.walk").font(.system(size: 11, weight: .medium))
            Text("\(leaving.minutes)").font(.system(size: 12.5, weight: .semibold)).monospacedDigit()
        }
        .foregroundStyle(leaving.late ? Color.orange : .white)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Class in \(leaving.minutes) minutes, time to leave")
    }
}

/// Which class the countdown is for, and the room.
struct ClassRow: View {
    let leaving: Leaving
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let matte = Matte(scheme: scheme)
        HStack(spacing: 8) {
            Image(systemName: "figure.walk").font(.system(size: 13)).foregroundStyle(matte.secondary).frame(width: 22)
            Text(leaving.place).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(matte.primary).layoutPriority(1)
            Text(leaving.name).font(.system(size: 12)).foregroundStyle(matte.secondary).truncationMode(.tail)
            Spacer(minLength: 8)
            if let walk = leaving.walk {
                Text("\(walk) min walk").font(.system(size: 11)).foregroundStyle(matte.tertiary).layoutPriority(1)
            }
            Text("in \(leaving.minutes) min").font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(leaving.late ? Color.orange : matte.secondary).layoutPriority(1)
        }
        .lineLimit(1)
        .padding(.leading, 8)
        .padding(.trailing, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(matte.card))
    }
}

struct WingsView: View {
    @ObservedObject var store: NotchStore

    var body: some View {
        HStack(spacing: 0) {
            Group {
                if let leaving = store.leaving {
                    LeavingBadge(leaving: leaving)
                } else if let call = store.call {
                    CallBadge(call: call)
                } else if store.track != nil, store.isPlaying {
                    ArtworkView(image: store.artwork, corner: 5).frame(width: 22, height: 22)
                }
            }
            .frame(width: NotchStore.wingWidth)
            Spacer(minLength: store.notchWidth)
            Group {
                if !store.workingAgents.isEmpty {
                    // One grid per busy agent, left to right: Claude, Codex, Grok. More grids, smaller grids.
                    let count = store.workingAgents.count
                    // Widths 16.5 / 27.6 / 29.9 pt, leaving at least 6 pt each side of a 42 pt wing.
                    HStack(spacing: count > 2 ? 2.5 : 4) {
                        ForEach(store.workingAgents.indices, id: \.self) { index in
                            PixelGrid(state: .working, cell: [2.5, 1.8, 1.3][count - 1], gap: [1, 0.7, 0.45][count - 1],
                                      tint: store.workingAgents[index])
                        }
                    }
                } else if store.isPlaying {
                    EqualizerBars()
                }
            }
            // Centred between the hardware notch and the drawn edge, whatever the number of grids.
            .frame(width: NotchStore.wingWidth)
        }
        // Exactly the visible shape: each wing is the gap between the hardware notch and the drawn edge,
        // so centring in a wing centres in that gap. Without the fixed width the spacer stretched the
        // wings under the corner flares, pushing everything 6 pt outward.
        .frame(width: store.notchWidth + NotchStore.wingWidth * 2, height: store.notchHeight)
    }
}

struct PeekView: View {
    let peek: Peek
    let top: CGFloat
    var accept: () -> Void = {}

    var body: some View {
        HStack(spacing: 7) {
            if let person = peek.person {
                AvatarView(person: person, size: 18)
            } else if let icon = peek.icon {
                Image(nsImage: icon).resizable().frame(width: 18, height: 18)
            } else if let symbol = peek.symbol {
                Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
            }
            Text(peek.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white)
            Text(peek.detail).font(.system(size: 12)).foregroundStyle(.white.opacity(0.55))
            if let offer = peek.offer {
                Button(action: accept) {
                    Text(offer.title).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.black)
                        .padding(.horizontal, 9).frame(height: 20)
                        .background(Capsule().fill(.white)).contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .layoutPriority(1)
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 12)
        .padding(.top, top + (peek.offer == nil ? 7 : 5))
    }
}

// MARK: Panel

struct PanelView: View {
    @ObservedObject var store: NotchStore
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 0) {
            TopRow(store: store).frame(height: store.notchHeight)
            switch store.surface {
            case .request:
                RequestCard(store: store).transition(.notchContent)
            case .alert:
                AlertCard(store: store).transition(.notchContent)
            case .done:
                DoneCard(store: store).transition(.notchContent)
            case .limit:
                LimitCard(store: store).transition(.notchContent)
            default:
                WidgetsView(store: store).transition(.notchContent)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .frame(width: NotchStore.panelWidth)
    }
}

struct TopRow: View {
    @ObservedObject var store: NotchStore
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let matte = Matte(scheme: scheme)
        HStack(spacing: 0) {
            HStack(spacing: 14) {
                SettingsMenu(color: matte.secondary)
                IconButton(symbol: "speaker.wave.2", color: store.activeSlider == .volume ? matte.primary : matte.secondary, help: "Volume") {
                    store.volume = SystemControls.volume()
                    store.activeSlider = store.activeSlider == .volume ? nil : .volume
                }
                if SystemControls.hasBrightness {
                    IconButton(symbol: "sun.max", color: store.activeSlider == .brightness ? matte.primary : matte.secondary, help: "Brightness") {
                        store.brightness = SystemControls.brightness()
                        store.activeSlider = store.activeSlider == .brightness ? nil : .brightness
                    }
                }
                IconButton(symbol: "slider.vertical.3", color: store.showMixer ? matte.primary : matte.secondary, help: "Volume of each app") {
                    Mixer.shared.refresh()
                    store.showMixer.toggle()
                }
                IconButton(symbol: "circle.lefthalf.filled", color: matte.secondary, help: "Switch the Mac between dark and light") {
                    SystemControls.toggleDarkMode()
                }
            }
            Spacer(minLength: store.notchWidth + 8)
            HStack(spacing: 10) {
                ForEach(store.pinnedApps, id: \.self) { AppButton(bundleID: $0) }
                if store.surface != .request {
                    Button { store.dismissPanel() } label: {
                        Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold)).foregroundStyle(matte.secondary)
                            .frame(width: 18, height: 18).background(Circle().fill(matte.card))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("Close")
                }
            }
        }
    }
}

struct IconButton: View {
    let symbol: String
    let color: Color
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .regular))
                .foregroundStyle(color)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

struct SettingsMenu: View {
    let color: Color
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Menu {
            Toggle("Launch at Login", isOn: Binding(
                get: { launchAtLogin },
                set: { on in
                    try? on ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                    launchAtLogin = SMAppService.mainApp.status == .enabled
                }
            ))
            Button("Edit Settings File…") { NSWorkspace.shared.open(URL(fileURLWithPath: Config.path)) }
            if DiscordService.shared?.connected == true {
                Button("Disconnect Discord") { DiscordService.shared?.disconnect() }
            } else {
                Button("Connect Discord…") { DiscordService.shared?.connectFromMenu() }
            }
            if SpotifyAccount.shared.connected {
                Button("Disconnect Spotify") { SpotifyAccount.shared.disconnect() }
            }
            Divider()
            Button("Quit Notch") { NSApp.terminate(nil) }
        } label: {
            Image(systemName: "gearshape").font(.system(size: 13)).foregroundStyle(color)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

struct AppButton: View {
    let bundleID: String

    var body: some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            Button {
                NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            } label: {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .help(url.deletingPathExtension().lastPathComponent)
        }
    }
}

struct WidgetsView: View {
    @ObservedObject var store: NotchStore
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let matte = Matte(scheme: scheme)
        VStack(spacing: 0) {
            if let slider = store.activeSlider {
                SliderRow(store: store, kind: slider).frame(height: 32)
            }
            if let call = store.call {
                CallRow(call: call).frame(height: NotchStore.callRowHeight).padding(.top, 8)
            }
            Group {
                if store.showMixer {
                    MixerCard()
                } else {
                    HStack(spacing: 8) {
                        MusicCard(store: store)
                        AgentsCard(store: store)
                    }
                }
            }
            .frame(height: NotchStore.cardsHeight)
            .padding(.top, 8)
            if let leaving = store.leaving {
                ClassRow(leaving: leaving).frame(height: NotchStore.dueRowHeight).padding(.top, 8)
            }
            let due = store.dueTasks
            if let next = due.first {
                DueRow(store: store, task: next, more: due.count - 1)
                    .frame(height: NotchStore.dueRowHeight).padding(.top, 8)
            }
            if store.track != nil {
                LyricsView(store: store, matte: matte).frame(height: 50)
            }
        }
    }
}

struct SliderRow: View {
    @ObservedObject var store: NotchStore
    let kind: ControlSlider
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: kind == .volume ? "speaker.fill" : "sun.min.fill")
                .font(.system(size: 11)).foregroundStyle(Matte(scheme: scheme).secondary).frame(width: 16)
            Slider(value: kind == .volume
                ? Binding(get: { store.volume }, set: { store.volume = $0; SystemControls.setVolume($0) })
                : Binding(get: { store.brightness }, set: { store.brightness = $0; SystemControls.setBrightness($0) }),
                in: 0...1)
                .controlSize(.small)
        }
        .padding(.horizontal, 6)
    }
}

struct Card<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 15, style: .continuous).fill(Matte(scheme: scheme).card))
    }
}

struct ArtworkView: View {
    let image: NSImage?
    let corner: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    Color.gray.opacity(0.3)
                    Image(systemName: "music.note").foregroundStyle(.secondary)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }
}

struct MusicCard: View {
    @ObservedObject var store: NotchStore
    /// The mouse is on the album art.
    @State var onArt = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let matte = Matte(scheme: scheme)
        Card {
            HStack(spacing: 12) {
                ArtworkView(image: store.track == nil ? nil : store.artwork, corner: 10).frame(width: 80, height: 80)
                    .background(HoverArea {
                        onArt = $0
                        if $0 { SongService.shared?.loadQueue() }
                    })
                if onArt, store.track != nil, !store.upNext.isEmpty {
                    UpNextView(songs: store.upNext, matte: matte).lineLimit(1)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        if let track = store.track {
                            HStack(spacing: 4) {
                                Text(track.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(matte.primary)
                                Spacer(minLength: 0)
                                if let heart = store.heart { HeartButton(heart: heart, matte: matte) }
                            }
                            Text(track.artist).font(.system(size: 12)).foregroundStyle(matte.secondary)
                        } else if store.musicNeedsPermission {
                            Text("Spotify needs permission").font(.system(size: 13, weight: .semibold)).foregroundStyle(matte.primary)
                            Text("Allow Notch under Privacy & Security → Automation").font(.system(size: 11)).foregroundStyle(matte.secondary)
                        } else {
                            Text("Nothing playing").font(.system(size: 13, weight: .semibold)).foregroundStyle(matte.primary)
                            Text(store.spotifyRunning ? "Press play in Spotify" : "Spotify isn't open").font(.system(size: 12)).foregroundStyle(matte.secondary)
                        }
                        Spacer(minLength: 0)
                        if let track = store.track {
                            if track.duration > 0 { ScrubBar(store: store, duration: track.duration, matte: matte).padding(.bottom, 3) }
                            HStack(spacing: 8) {
                                HStack(spacing: 14) {
                                    IconButton(symbol: "backward.fill", color: matte.primary, help: "Previous") { MusicService.send("previous track") }
                                    IconButton(symbol: store.isPlaying ? "pause.fill" : "play.fill", color: matte.primary, help: "Play or pause") { MusicService.send("playpause") }
                                    IconButton(symbol: "forward.fill", color: matte.primary, help: "Next") { MusicService.send("next track") }
                                }
                                Spacer(minLength: 0)
                                if let output = store.output {
                                    Button {
                                        // After the click is done, since the menu blocks until it closes.
                                        DispatchQueue.main.async { OutputService.shared?.openMenu() }
                                    } label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: output.symbol).font(.system(size: 10.5))
                                            Text(store.outputBattery.map { "\($0)%" } ?? output.name).font(.system(size: 10.5, weight: .medium)).truncationMode(.tail)
                                                .minimumScaleFactor(0.85)
                                        }
                                        .foregroundStyle(store.outputBattery == nil ? matte.secondary : .orange)
                                        .frame(height: 22).contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .help("Playing on " + (output == .elsewhere ? "your phone or another device" : output.name) + (store.outputBattery.map { " with \($0)% battery left" } ?? "") + ". Click to switch.")
                                }
                            }
                        }
                    }
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

/// What Claude Code, Codex and Grok Bot are doing, one row each.
struct AgentsCard: View {
    @ObservedObject var store: NotchStore
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let session = store.currentSession
        let claudeWorking = session?.working ?? false
        let claudeLine: String = {
            guard let session else { return "Idle" }
            guard session.working else { return "Idle" }
            return session.activity ?? "Working"
        }()
        Card {
            VStack(alignment: .leading, spacing: 0) {
                AgentRow(icon: AgentIcon.claude, name: "Claude Code",
                         detail: claudeWorking ? session?.project ?? "" : "",
                         line: claudeLine, working: claudeWorking, tint: PixelTint.claude,
                         usage: store.usage["Claude Code"],
                         open: { store.open(session?.jump ?? .app("com.anthropic.claudefordesktop")) })
                Spacer(minLength: 0)
                Divider().opacity(0.4)
                Spacer(minLength: 0)
                AgentRow(icon: AgentIcon.codex, name: "Codex",
                         detail: store.codex.working ? store.codex.project : "",
                         line: store.codex.line, working: store.codex.working, tint: PixelTint.codex,
                         usage: store.usage["Codex"],
                         open: { store.open(CodexService.jump(store.codex.threadID)) })
                Spacer(minLength: 0)
                Divider().opacity(0.4)
                Spacer(minLength: 0)
                AgentRow(icon: AgentIcon.grok, name: "Grok Bot", detail: store.grok.working ? store.grok.bot : "",
                         line: store.grok.line, working: store.grok.working, tint: PixelTint.grok(store.grok.color),
                         usage: store.usage["Grok Bot"],
                         open: { store.open(.app(GrokService.bundleID)) })
            }
        }
    }
}

enum AgentIcon {
    static let claude = icon(["com.anthropic.claudefordesktop"])
    static let grok = icon([GrokService.bundleID])
    static let codex = icon([CodexService.bundleID])

    static func icon(for agent: String) -> NSImage? {
        switch agent {
        case UsageService.Agent.claude.rawValue: return claude
        case UsageService.Agent.codex.rawValue: return codex
        default: return grok
        }
    }

    private static func icon(_ ids: [String]) -> NSImage? {
        for id in ids {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                return NSWorkspace.shared.icon(forFile: url.path)
            }
        }
        return nil
    }
}

struct AgentRow: View {
    let icon: NSImage?
    let name: String
    let detail: String
    let line: String
    let working: Bool
    var tint: Color = PixelTint.claude
    var usage: UsageReading? = nil
    /// Opens the agent's window.
    var open: () -> Void = {}
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let matte = Matte(scheme: scheme)
        HStack(spacing: 9) {
            Group {
                if let icon {
                    Image(nsImage: icon).resizable().interpolation(.high)
                } else {
                    Image(systemName: "sparkle").foregroundStyle(matte.secondary)
                }
            }
            .frame(width: 22, height: 22)
            .opacity(working ? 1 : 0.55)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(name).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(matte.primary)
                        .layoutPriority(1)
                    if !detail.isEmpty {
                        Text(detail).font(.system(size: 10.5)).foregroundStyle(matte.tertiary)
                    }
                    Spacer(minLength: 0)
                    if working {
                        PixelGrid(state: .working, cell: 2, gap: 0.8, tint: tint)
                    }
                }
                HStack(spacing: 8) {
                    Text(line).font(.system(size: 11)).foregroundStyle(working ? matte.secondary : matte.tertiary)
                        .truncationMode(.tail)
                        .help(line)
                    Spacer(minLength: 0)
                    if let usage { UsageMeter(reading: usage.current()).layoutPriority(1) }
                }
            }
            .lineLimit(1)
        }
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
    }
}

/// A thin bar of how much of the usage window is used, with the percent and when it resets.
struct UsageMeter: View {
    let reading: UsageReading
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let matte = Matte(scheme: scheme)
        let fraction = min(max(reading.percent / 100, 0), 1)
        let color: Color = fraction >= 0.9 ? Color(red: 0.95, green: 0.33, blue: 0.3)
            : fraction >= 0.7 ? Color(red: 0.98, green: 0.62, blue: 0.2) : Color(red: 0.2, green: 0.78, blue: 0.45)
        HStack(spacing: 5) {
            Capsule().fill(matte.tertiary.opacity(0.35))
                .frame(width: 30, height: 4)
                .overlay(alignment: .leading) { Capsule().fill(color).frame(width: max(30 * fraction, fraction > 0 ? 3 : 0)) }
            Text(label).font(.system(size: 10, weight: .medium).monospacedDigit()).foregroundStyle(matte.tertiary)
                .lineLimit(1).fixedSize()
        }
        .help(tooltip)
    }

    private var label: String {
        let percent = "\(Int(reading.percent.rounded()))%"
        guard let reset = reading.resetsAt else { return percent }
        return percent + " · " + Self.short(reset)
    }

    private var tooltip: String {
        let window = reading.window == "5h" ? "5-hour window" : "Weekly window"
        let reset = reading.resetsAt.map { ", resets " + UsageService.describe($0) } ?? ""
        return "\(window): \(Int(reading.percent.rounded()))% used" + reset
    }

    /// "8:43 PM" within the next day, else "Thursday 3 PM".
    static func short(_ date: Date) -> String {
        let time = DateFormatter()
        time.dateFormat = Calendar.current.component(.minute, from: date) == 0 ? "h a" : "h:mm a"
        if date.timeIntervalSinceNow < 86400 { return time.string(from: date) }
        let day = DateFormatter()
        day.dateFormat = "EEEE"
        return day.string(from: date) + " " + time.string(from: date)
    }
}

struct LyricsView: View {
    @ObservedObject var store: NotchStore
    let matte: Matte

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            let index = lyricIndex(in: store.lyrics, at: store.position)
            let current = index.map { store.lyrics[$0].text } ?? ""
            let nextIndex = (index ?? -1) + 1
            let next = nextIndex < store.lyrics.count ? store.lyrics[nextIndex].text : ""
            VStack(spacing: 3) {
                if store.lyrics.isEmpty {
                    Text("No synced lyrics for this song").font(.system(size: 12)).foregroundStyle(matte.tertiary)
                } else {
                    Text(current.isEmpty ? "♪" : current)
                        .font(.system(size: 13.5, weight: .semibold)).foregroundStyle(matte.primary)
                        .id(current).transition(.opacity)
                    Text(next).font(.system(size: 12)).foregroundStyle(matte.tertiary)
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeInOut(duration: 0.2), value: current)
        }
    }
}

// MARK: Claude cards

struct RequestCard: View {
    @ObservedObject var store: NotchStore
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let matte = Matte(scheme: scheme)
        if let request = store.requests.first, let question = store.currentQuestion {
            QuestionCard(store: store, request: request, question: question)
        } else if let request = store.requests.first {
            HStack(alignment: .center, spacing: 14) {
                PixelGrid(state: .waiting, cell: 6, gap: 2)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Claude needs your OK").font(.system(size: 14, weight: .semibold)).foregroundStyle(matte.primary)
                    ScrollView(.vertical) {
                        Text(request.summary)
                            .font(.system(size: 12, design: .monospaced)).foregroundStyle(matte.primary.opacity(0.75))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 48)
                    Text(store.requests.count > 1 ? "\(request.project)  ·  \(store.requests.count - 1) more waiting" : request.project)
                        .font(.system(size: 11)).foregroundStyle(matte.tertiary)
                }
                VStack(spacing: 7) {
                    DecisionButton(title: "Allow", keys: "⌃⌥Y", prominent: true) { store.decide(allow: true) }
                    DecisionButton(title: "Deny", keys: "⌃⌥N", prominent: false) { store.decide(allow: false) }
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 12)
        }
    }
}

/// Claude's multiple-choice question, one at a time, with its options as buttons.
struct QuestionCard: View {
    @ObservedObject var store: NotchStore
    let request: ApprovalRequest
    let question: ClaudeQuestion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let matte = Matte(scheme: scheme)
        let count = request.questions.count
        let caption = [question.header, count > 1 ? "\(store.questionStep + 1) of \(count)" : "", request.project]
            .filter { !$0.isEmpty }.joined(separator: "  ·  ")
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                PixelGrid(state: .waiting, cell: 4, gap: 1.5).padding(.top, 3)
                VStack(alignment: .leading, spacing: 3) {
                    Text(caption).font(.system(size: 11, weight: .medium)).foregroundStyle(matte.tertiary).lineLimit(1)
                    Text(question.question)
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(matte.primary)
                        .lineLimit(QuestionLayout.maxQuestionLines).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                HStack(spacing: 7) {
                    if question.multiSelect {
                        DecisionButton(title: "Submit", keys: "⌃⌥↩", prominent: true, width: 124) { store.submitPicks() }
                            .opacity(store.picked.isEmpty ? 0.4 : 1)
                    }
                    DecisionButton(title: "In Claude", keys: "⌃⌥N", prominent: false, width: 134) { store.passToClaude() }
                }
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(question.options.indices, id: \.self) { index in
                    OptionButton(number: index + 1, option: question.options[index], checkbox: question.multiSelect,
                                 height: question.hasLongDetail ? 52 : 38,
                                 selected: store.picked.contains(index)) { store.choose(option: index) }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.top, 12)
    }
}

struct OptionButton: View {
    let number: Int
    let option: ClaudeQuestion.Option
    let checkbox: Bool
    var height: CGFloat = 38
    let selected: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let matte = Matte(scheme: scheme)
        let dark = scheme == .dark
        let text = selected ? (dark ? Color.black : Color.white) : matte.primary
        Button(action: action) {
            HStack(spacing: 10) {
                Group {
                    if checkbox {
                        Image(systemName: selected ? "checkmark.square.fill" : "square").font(.system(size: 13))
                    } else {
                        Text("\(number)").font(.system(size: 11, weight: .bold, design: .rounded))
                            .frame(width: 18, height: 18)
                            .background(Circle().fill(text.opacity(0.12)))
                    }
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(option.label).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                    if !option.detail.isEmpty {
                        Text(option.detail).font(.system(size: 10.5)).opacity(0.6)
                            .lineLimit(height > 38 ? 2 : 1).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                Text("⌃⌥\(number)").font(.system(size: 10)).opacity(0.4)
            }
            .foregroundStyle(text)
            .padding(.horizontal, 11)
            .frame(height: height)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(selected ? (dark ? Color.white : Color.black) : matte.card))
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(option.detail)
    }
}

struct DecisionButton: View {
    let title: String
    let keys: String
    let prominent: Bool
    var width: CGFloat = 112
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let fill = prominent ? (dark ? Color.white : Color.black) : Matte(scheme: scheme).card
        let text = prominent ? (dark ? Color.black : Color.white) : Matte(scheme: scheme).primary
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 12.5, weight: .semibold))
                Spacer(minLength: 0)
                Text(keys).font(.system(size: 10.5)).opacity(0.55)
            }
            .foregroundStyle(text)
            .padding(.horizontal, 13)
            .frame(width: width, height: 30)
            .background(Capsule().fill(fill))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// A macOS notification, dropped from the notch instead of sliding in from the side.
struct AlertCard: View {
    @ObservedObject var store: NotchStore
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let matte = Matte(scheme: scheme)
        if let alert = store.alert {
            HStack(spacing: 14) {
                Group {
                    if let icon = alert.icon {
                        Image(nsImage: icon).resizable().interpolation(.high)
                    } else {
                        Image(systemName: "bell.fill").font(.system(size: 22)).foregroundStyle(matte.secondary)
                    }
                }
                .frame(width: 38, height: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text(alert.appName).font(.system(size: 11, weight: .medium)).foregroundStyle(matte.tertiary)
                    Text(alert.headline).font(.system(size: 14, weight: .semibold)).foregroundStyle(matte.primary)
                    if !alert.detail.isEmpty {
                        Text(alert.detail).font(.system(size: 12)).foregroundStyle(matte.secondary)
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                Button { store.dismissAlert() } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(matte.tertiary)
                        .frame(width: 22, height: 22).background(Circle().fill(matte.card))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 8)
            .padding(.top, 8)
            .contentShape(Rectangle())
            .onTapGesture { store.openAlert() }
            // The id makes a queued notification swap in with the same transition as the first.
            .id(alert.id)
        }
    }
}

/// "Codex hit its usage limit · Resets at 8:43 PM", or "Codex is back".
struct LimitCard: View {
    @ObservedObject var store: NotchStore
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let matte = Matte(scheme: scheme)
        if let limit = store.limit {
            HStack(spacing: 14) {
                Group {
                    if let icon = AgentIcon.icon(for: limit.agent) {
                        Image(nsImage: icon).resizable().interpolation(.high)
                    } else {
                        Image(systemName: "sparkle").font(.system(size: 22)).foregroundStyle(matte.secondary)
                    }
                }
                .frame(width: 38, height: 38)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: limit.reached ? "hourglass.circle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(.white, limit.reached ? Color(red: 0.98, green: 0.62, blue: 0.2)
                                                               : Color(red: 0.2, green: 0.78, blue: 0.45))
                        .offset(x: 4, y: 4)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(limit.reached ? "\(limit.agent) hit its usage limit" : "\(limit.agent) is back")
                        .font(.system(size: 14, weight: .semibold)).foregroundStyle(matte.primary)
                    Text(limit.detail).font(.system(size: 12)).foregroundStyle(matte.secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                Button { store.dismissLimit() } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(matte.tertiary)
                        .frame(width: 22, height: 22).background(Circle().fill(matte.card))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 8)
            .padding(.top, 8)
            .id(limit.id)
        }
    }
}

/// Claude Code or Codex finished: its icon, how long it took, and the start of its reply.
struct DoneCard: View {
    @ObservedObject var store: NotchStore
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let matte = Matte(scheme: scheme)
        if let done = store.done {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 14) {
                    // Clicking the icon or text opens the session.
                    HStack(alignment: .top, spacing: 14) {
                        Group {
                            if let icon = AgentIcon.icon(for: done.agent) {
                                Image(nsImage: icon).resizable().interpolation(.high)
                            } else {
                                Image(systemName: "sparkle").font(.system(size: 22)).foregroundStyle(PixelTint.claude)
                            }
                        }
                        .frame(width: 38, height: 38)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(done.agent).font(.system(size: 14, weight: .semibold)).foregroundStyle(matte.primary)
                                Text(done.title).font(.system(size: 12)).foregroundStyle(matte.tertiary)
                            }
                            Text(done.preview).font(.system(size: 12)).foregroundStyle(matte.secondary)
                                .lineLimit(2).truncationMode(.tail)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(done.meta).font(.system(size: 11)).foregroundStyle(matte.tertiary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { store.openDone() }
                    .help(done.jump == nil ? "" : "Open this session")
                    Button { store.dismissPanel() } label: {
                        Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(matte.tertiary)
                            .frame(width: 22, height: 22).background(Circle().fill(matte.card))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.top, 8)
        }
    }
}

/// A slow amber pulse around a card that has waited too long for an answer.
struct NagGlow: View {
    let shape: NotchShape
    @State private var bright = false

    var body: some View {
        shape.stroke(Color(red: 0.98, green: 0.62, blue: 0.2), lineWidth: 2.5)
            .opacity(bright ? 0.95 : 0.2)
            .allowsHitTesting(false)
            .onAppear {
                withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { bright = true }
            }
    }
}

// MARK: Small animations

enum PixelState { case working, waiting, done }

/// Grid colours: orange for Claude Code, white for Codex, and a Grok bot's own avatar colour.
enum PixelTint {
    static let claude = Color(red: 0.85, green: 0.47, blue: 0.34)
    static let codex = Color.white

    /// Grok Bot's avatar palette. Black bots get light gray: the notch is black, and white is Codex.
    static func grok(_ id: String) -> Color {
        let hex: [String: UInt32] = [
            "black": 0xC4C4C4, "brown": 0x936439, "red": 0xFF263C, "orange": 0xFF6700, "yellow": 0xFF9800,
            "lemon": 0xFFD400, "green": 0x00C972, "cyan": 0x00BCA6, "blue": 0x1084FE, "violet": 0x9159FE,
            "magenta": 0xFF309B, "gray": 0x777777,
        ]
        let value = hex[id] ?? 0xC4C4C4
        return Color(red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255,
                     blue: Double(value & 0xFF) / 255)
    }
}

struct PixelGrid: View {
    let state: PixelState
    let cell: CGFloat
    let gap: CGFloat
    var tint: Color = PixelTint.claude

    var body: some View {
        TimelineView(.periodic(from: .now, by: state == .done ? 60 : 0.11)) { context in
            let tick = Int(context.date.timeIntervalSinceReferenceDate / 0.11)
            let size = cell * 5 + gap * 4
            Canvas { graphics, _ in
                for row in 0..<5 {
                    for column in 0..<5 {
                        let rect = CGRect(x: CGFloat(column) * (cell + gap), y: CGFloat(row) * (cell + gap), width: cell, height: cell)
                        let (color, opacity) = style(row: row, column: column, tick: tick)
                        graphics.fill(Path(roundedRect: rect, cornerRadius: cell * 0.2), with: .color(color.opacity(opacity)))
                    }
                }
            }
            .frame(width: size, height: size)
        }
    }

    private func style(row: Int, column: Int, tick: Int) -> (Color, Double) {
        switch state {
        case .done:
            return (Color(red: 0.36, green: 0.83, blue: 0.55), 0.95)
        case .waiting:
            let amber = Color(red: 0.98, green: 0.8, blue: 0.36)
            let hash = (row * 7 + column * 13) % 11
            let phase = (tick + hash * 3) % 22
            return phase < 4 ? (amber, 1 - Double(phase) * 0.2) : (Color.gray, 0.22)
        case .working:
            // A short tail running around the outer ring.
            let ring = [(0,0),(0,1),(0,2),(0,3),(0,4),(1,4),(2,4),(3,4),(4,4),(4,3),(4,2),(4,1),(4,0),(3,0),(2,0),(1,0)]
            if let position = ring.firstIndex(where: { $0 == (row, column) }) {
                let distance = (tick - position + 160) % ring.count
                return distance < 5 ? (tint, 1 - Double(distance) * 0.18) : (Color.gray, 0.28)
            }
            return (Color.gray, 0.16)
        }
    }
}

struct EqualizerBars: View {
    @ObservedObject private var levels = AudioLevels.shared

    var body: some View {
        Group {
            if levels.bars.isEmpty {
                // No live audio yet (or no permission): an idle wiggle so it still reads as "playing".
                // Stepped at 12 fps with no tweening: a linear animation between ticks keeps
                // the window redrawing at the display's full refresh rate the whole time.
                TimelineView(.periodic(from: .now, by: 1.0 / 12)) { context in
                    let t = context.date.timeIntervalSinceReferenceDate
                    bars((0..<Spectrum.bands.count).map { 0.5 + 0.5 * sin(t * (5 + Double($0) * 1.7) + Double($0) * 1.3) })
                }
            } else {
                bars(levels.bars.map(Double.init))
            }
        }
        .frame(height: 16)
    }

    private func bars(_ heights: [Double]) -> some View {
        HStack(spacing: 2) {
            ForEach(heights.indices, id: \.self) { bar in
                Capsule().fill(Color.white.opacity(0.85)).frame(width: 2.5, height: 3 + 13 * heights[bar])
            }
        }
    }
}
