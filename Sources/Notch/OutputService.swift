import AppKit
import Combine
import CoreAudio
import NotchCore

/// Works out where Spotify's sound is going, and moves it. Spotify's Mac app follows along when another device
/// plays, but doesn't say so to other apps. What gives it away is "playing" while its own process is silent.
/// With a Spotify account connected, the device has a name and can be picked too.
final class OutputService {
    static private(set) weak var shared: OutputService?
    private let store: NotchStore
    private var subscriptions = Set<AnyCancellable>()
    private var check: DispatchWorkItem?
    private(set) var elsewhere = false
    private var devices: [SpotifyDevice] = []
    private var menu: OutputMenu?
    /// The Mac's output as of the last change, to notice headphones being connected.
    private var lastOutput = AudioProcesses.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
    private var battery: (device: String, percent: Int)?
    private var batteryChecked = Date.distantPast
    private static let lowBattery = 20
    /// Starting, skipping and buffering are silent for a moment too.
    private static let settle: TimeInterval = 2

    init(store: NotchStore) {
        self.store = store
        Self.shared = self
        AudioProcessMonitor.shared.onChange { [weak self] deviceChanged in
            if deviceChanged { self?.outputChanged() }
            self?.update()
        }
        store.$isPlaying.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.update() }
            .store(in: &subscriptions)
        store.$hovering.removeDuplicates().filter { $0 }
            .sink { [weak self] _ in
                self?.loadDevices()
                self?.checkBattery()
            }
            .store(in: &subscriptions)
    }

    private func update() {
        check?.cancel()
        check = nil
        // Paused says nothing new: whichever device played last is still the one that resumes.
        if store.isPlaying {
            if Self.spotifyIsAudible {
                elsewhere = false
            } else if !elsewhere {
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.store.isPlaying, !Self.spotifyIsAudible else { return }
                    self.elsewhere = true
                    self.show()
                    self.loadDevices()
                }
                check = work
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.settle, execute: work)
            }
        }
        show()
    }

    private func show() {
        let remote = devices.first { $0.active && !Self.isThisMac($0) }?.output
        let mac = Self.macOutputs().first { $0.current }
        let output = elsewhere ? remote ?? .elsewhere : mac?.output
        if store.output != output { store.output = output }
        let low = battery.flatMap { !elsewhere && $0.device == mac?.name && $0.percent < Self.lowBattery ? $0.percent : nil }
        if store.outputBattery != low { store.outputBattery = low }
    }

    // MARK: Headphones

    private func outputChanged() {
        guard let mac = Self.macOutputs().first(where: \.current), mac.id != lastOutput else { return }
        lastOutput = mac.id
        guard mac.bluetooth else { return }
        batteryChecked = .distantPast
        checkBattery()
        offerToPlayHere()
    }

    /// You put your headphones on at the Mac while your phone is still playing.
    private func offerToPlayHere() {
        let account = SpotifyAccount.shared
        guard account.connected, !(store.isPlaying && Self.spotifyIsAudible) else { return }
        // Right away, because a phone pauses when its headphones leave.
        account.nowPlaying { [weak self] now in
            guard let now, now.playing, now.device.personal, !Self.isThisMac(now.device) else { return }
            account.devices { devices in
                // Spotify has to be open on the Mac to play there.
                guard let self, let here = devices?.first(where: Self.isThisMac) else { return }
                self.devices = devices ?? []
                let output = now.device.output
                self.store.show(peek: Peek(symbol: output.symbol, title: output.name, detail: "playing",
                                           offer: PeekOffer(title: "Play here") { [weak self] in self?.move(to: here, play: true) }))
            }
        }
    }

    /// Asks macOS at most once a minute, off the main thread.
    private func checkBattery() {
        guard Date().timeIntervalSince(batteryChecked) > 60, let mac = Self.macOutputs().first(where: \.current), mac.bluetooth else { return }
        batteryChecked = Date()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
            process.arguments = ["SPBluetoothDataType", "-json"]
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return }
            let percent = HeadphoneBattery.lowest(of: mac.name, in: pipe.fileHandleForReading.readDataToEndOfFile())
            process.waitUntilExit()
            DispatchQueue.main.async {
                self?.battery = percent.map { (mac.name, $0) }
                self?.show()
            }
        }
    }

    private func loadDevices() {
        guard SpotifyAccount.shared.connected else { return }
        SpotifyAccount.shared.devices { [weak self] devices in
            guard let self, let devices else { return }
            self.devices = devices
            if let active = devices.first(where: \.active), !(self.store.isPlaying && Self.spotifyIsAudible) {
                self.elsewhere = !Self.isThisMac(active)
            }
            self.show()
            self.menu?.fill()
        }
    }

    private static var spotifyIsAudible: Bool {
        AudioProcesses.all().contains { $0.playing && AudioProcesses.owner(of: $0.pid)?.bundleIdentifier == "com.spotify.client" }
    }

    private static func isThisMac(_ device: SpotifyDevice) -> Bool {
        device.type == "computer" && device.name == Host.current().localizedName
    }

    // MARK: Picking

    func openMenu() {
        let menu = OutputMenu { [weak self] in self?.items() ?? [] }
        self.menu = menu
        loadDevices()
        store.holdOpen = true
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        store.holdOpen = false
        self.menu = nil
    }

    func items() -> [NSMenuItem] {
        var items = [NSMenuItem.sectionHeader(title: "This Mac")]
        for mac in Self.macOutputs() {
            items.append(OutputMenu.item(mac.name, mac.output.symbol, checked: mac.current && !elsewhere) { [weak self] in self?.pick(mac) })
        }
        items.append(.sectionHeader(title: "Spotify"))
        if SpotifyAccount.shared.connected {
            let others = devices.filter { !Self.isThisMac($0) }
            func item(_ device: SpotifyDevice) -> NSMenuItem {
                OutputMenu.item(device.name, device.output.symbol, checked: device.active && elsewhere) { [weak self] in self?.move(to: device) }
            }
            // A hotel or dorm lists every TV on the network, so those take an extra step to reach.
            let near = others.filter { $0.personal || ($0.active && elsewhere) }
            let shared = others.filter { device in !near.contains { $0.id == device.id } }
            items += near.map(item)
            if !others.contains(where: \.personal) {
                // Without an action it's grey, which is right for a hint.
                items.append(NSMenuItem(title: "Open Spotify on your phone to see it here", action: nil, keyEquivalent: ""))
            }
            if !shared.isEmpty {
                let parent = NSMenuItem(title: "TVs and speakers", action: nil, keyEquivalent: "")
                parent.image = NSImage(systemSymbolName: "tv", accessibilityDescription: nil)
                let submenu = NSMenu()
                shared.sorted { $0.name < $1.name }.map(item).forEach(submenu.addItem)
                parent.submenu = submenu
                items.append(parent)
            }
        } else {
            items.append(OutputMenu.item("Connect Spotify…", "link", checked: false) { [weak self] in
                DispatchQueue.main.async { SpotifyAccount.shared.connectFromMenu { self?.loadDevices() } }
            })
        }
        return items
    }

    func pick(_ mac: MacOutput) {
        // You're choosing already, so there's no need to offer.
        lastOutput = mac.id
        if !AudioProcesses.setDefaultOutput(mac.id) { NSSound.beep() }
        if elsewhere, let here = devices.first(where: Self.isThisMac) { move(to: here) } else { show() }
    }

    private func move(to device: SpotifyDevice, play: Bool = false) {
        SpotifyAccount.shared.move(to: device.id, play: play) { [weak self] ok in
            guard let self else { return }
            guard ok else { return NSSound.beep() }
            for index in self.devices.indices { self.devices[index].active = self.devices[index].id == device.id }
            self.elsewhere = !Self.isThisMac(device)
            self.show()
        }
    }

    // MARK: This Mac

    struct MacOutput {
        var id: AudioDeviceID
        var name: String
        var output: AudioOutput
        var current: Bool
        var bluetooth: Bool
    }

    static func macOutputs() -> [MacOutput] {
        let current = AudioProcesses.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice)
        return AudioProcesses.outputDevices().compactMap { device in
            guard let name = AudioProcesses.string(device, kAudioObjectPropertyName) else { return nil }
            let connection: AudioOutput.Connection
            switch AudioProcesses.number(device, kAudioDevicePropertyTransportType) {
            case kAudioDeviceTransportTypeBuiltIn: connection = .builtIn
            case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: connection = .bluetooth
            case kAudioDeviceTransportTypeAirPlay: connection = .airPlay
            case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: connection = .display
            default: connection = .other
            }
            return MacOutput(id: device, name: name, output: AudioOutput(device: name, connection: connection), current: device == current,
                             bluetooth: connection == .bluetooth)
        }
    }
}

/// A menu that can fill itself again while it's open, for when Spotify's devices arrive late.
final class OutputMenu: NSMenu {
    private let content: () -> [NSMenuItem]

    init(_ content: @escaping () -> [NSMenuItem]) {
        self.content = content
        super.init(title: "")
        fill()
    }

    required init(coder: NSCoder) { fatalError("not used") }

    func fill() {
        removeAllItems()
        content().forEach(addItem)
    }

    static func item(_ title: String, _ symbol: String, checked: Bool, _ action: @escaping () -> Void) -> NSMenuItem {
        let item = ActionItem(title, action)
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        item.state = checked ? .on : .off
        return item
    }

    private final class ActionItem: NSMenuItem {
        private let run: () -> Void

        init(_ title: String, _ run: @escaping () -> Void) {
            self.run = run
            super.init(title: title, action: #selector(act), keyEquivalent: "")
            target = self
        }

        required init(coder: NSCoder) { fatalError("not used") }
        @objc private func act() { run() }
    }
}
