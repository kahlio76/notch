import AppKit
import Combine
import CoreAudio
import NotchCore

/// Live bar heights for the equalizer. Empty means there's no real signal yet,
/// and the bars fall back to their idle wiggle.
final class AudioLevels: ObservableObject {
    static let shared = AudioLevels()
    @Published var bars: [Float] = []
}

/// Listens to Spotify's own output through a Core Audio process tap (macOS 14.2+), only while
/// it's playing. Nothing is recorded or stored: each block is turned into band levels and dropped.
final class AudioTap {
    private let store: NotchStore
    private var subscriptions = Set<AnyCancellable>()
    /// A `ProcessTap`; stored untyped because that needs macOS 14.2.
    private var tap: AnyObject?
    private let queue = DispatchQueue(label: "notch.audiotap", qos: .userInteractive)

    // Only touched on `queue`.
    private let spectrum = Spectrum()
    private var meter = BandMeter(count: Spectrum.bands.count)
    private var pending: [Float] = []
    private var sampleRate = 48_000.0
    private var heardSignal = false
    private var lastPublish: UInt64 = 0
    private var published: [Float] = []

    /// The bars only need to look alive, so redraw them about 20 times a second rather than on
    /// every block (around 47 a second), and skip frames where nothing visibly moved.
    private static let publishInterval: UInt64 = 50_000_000
    private static let minChange: Float = 0.02

    // Main thread only. The tap runs only while Spotify plays and someone can see the screen.
    private var playing = false
    private var screenAwake = true

    init(store: NotchStore) {
        self.store = store
        guard #available(macOS 14.2, *) else { return }
        store.$isPlaying
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] playing in
                self?.playing = playing
                self?.update()
            }
            .store(in: &subscriptions)
        // Analysing audio nobody can see is wasted battery, so pause while the display sleeps or the Mac is locked.
        let workspace = NSWorkspace.shared.notificationCenter
        for (name, awake) in [(NSWorkspace.screensDidSleepNotification, false), (NSWorkspace.sessionDidResignActiveNotification, false),
                              (NSWorkspace.screensDidWakeNotification, true), (NSWorkspace.sessionDidBecomeActiveNotification, true)] {
            workspace.publisher(for: name)
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in
                    self?.screenAwake = awake
                    self?.update()
                }
                .store(in: &subscriptions)
        }
        // The tap's clock comes from the output device, so follow it when headphones come and go.
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { [weak self] _, _ in
            guard let self, self.tap != nil else { return }
            self.stop()
            self.start()
        }
    }

    private func update() {
        playing && screenAwake ? start() : stop()
    }

    private func start() {
        guard #available(macOS 14.2, *), tap == nil else { return }
        // Spotify plays from more than one process, so tap every one of them.
        let processes = AudioProcesses.all().filter { $0.bundleID.hasPrefix("com.spotify.client") }.map(\.object)
        queue.sync {
            meter = BandMeter(count: Spectrum.bands.count)
            pending.removeAll(keepingCapacity: true)
            heardSignal = false
            lastPublish = 0
            published = []
        }
        guard let new = ProcessTap(processes, name: "Notch equalizer", queue: queue, io: { [weak self] input, _ in
            self?.receive(input)
        }) else { return }
        tap = new
        queue.async { self.sampleRate = new.sampleRate }
    }

    private func stop() {
        guard #available(macOS 14.2, *) else { return }
        (tap as? ProcessTap)?.stop()
        tap = nil
        AudioLevels.shared.bars = []
    }

    /// Mixes the tap's buffers down to mono and analyses every full block.
    private func receive(_ input: UnsafeMutableAudioBufferListPointer) {
        for buffer in input {
            guard let data = buffer.mData else { continue }
            let channels = max(1, Int(buffer.mNumberChannels))
            let frames = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size / channels
            let samples = data.assumingMemoryBound(to: Float.self)
            for frame in 0..<frames {
                var sum: Float = 0
                for channel in 0..<channels { sum += samples[frame * channels + channel] }
                pending.append(sum / Float(channels))
            }
        }
        while pending.count >= spectrum.size {
            let block = Array(pending.prefix(spectrum.size))
            pending.removeFirst(spectrum.size)
            let decibels = spectrum.decibels(block, sampleRate: sampleRate)
            let levels = meter.update(decibels)
            // Without the audio-capture permission the tap delivers silence, so keep the wiggle until real sound shows up.
            if !heardSignal, decibels.max() ?? -120 > -70 { heardSignal = true }
            guard heardSignal else { continue }
            let now = DispatchTime.now().uptimeNanoseconds
            guard now - lastPublish >= Self.publishInterval else { continue }
            if published.count == levels.count,
               zip(published, levels).allSatisfy({ abs($0 - $1) < Self.minChange }) { continue }
            lastPublish = now
            published = levels
            DispatchQueue.main.async {
                guard self.tap != nil else { return }
                AudioLevels.shared.bars = levels
            }
        }
    }
}
