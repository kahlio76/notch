import Combine
import CoreAudio
import Foundation
import NotchCore

/// Works out where Spotify's sound is going. Spotify's Mac app follows along when another device plays,
/// but doesn't say so to other apps. What gives it away is "playing" while its own process is silent.
final class OutputService {
    private let store: NotchStore
    private var subscription: AnyCancellable?
    private var check: DispatchWorkItem?
    private var elsewhere = false
    /// Starting, skipping and buffering are silent for a moment too.
    private static let settle: TimeInterval = 2

    init(store: NotchStore) {
        self.store = store
        AudioProcessMonitor.shared.onChange { [weak self] _ in self?.update() }
        subscription = store.$isPlaying.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.update() }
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
                }
                check = work
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.settle, execute: work)
            }
        }
        show()
    }

    private func show() {
        let output = elsewhere ? .elsewhere : Self.mac()
        if store.output != output { store.output = output }
    }

    private static var spotifyIsAudible: Bool {
        AudioProcesses.all().contains { $0.playing && AudioProcesses.owner(of: $0.pid)?.bundleIdentifier == "com.spotify.client" }
    }

    static func mac() -> AudioOutput? {
        guard let device = AudioProcesses.defaultDevice(kAudioHardwarePropertyDefaultOutputDevice),
              let name = AudioProcesses.string(device, kAudioObjectPropertyName) else { return nil }
        var transport: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioProcesses.address(kAudioDevicePropertyTransportType)
        AudioObjectGetPropertyData(device, &address, 0, nil, &size, &transport)
        let connection: AudioOutput.Connection
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: connection = .builtIn
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: connection = .bluetooth
        case kAudioDeviceTransportTypeAirPlay: connection = .airPlay
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: connection = .display
        default: connection = .other
        }
        return AudioOutput(device: name, connection: connection)
    }
}
