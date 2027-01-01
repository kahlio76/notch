import AppKit
import CoreAudio

struct MixerApp: Identifiable, Equatable {
    /// Bundle id.
    let id: String
    let name: String
    let icon: NSImage?
    var volume: Float
    var playing: Bool
}

/// Turns single apps down. macOS has no per-app volume, so a turned-down app is tapped, silenced, and played
/// back quieter through Notch. Apps at full volume are left completely alone, and if Notch quits, every app
/// goes back to normal.
final class Mixer: ObservableObject {
    static let shared = Mixer()
    @Published private(set) var apps: [MixerApp] = []
    @Published private(set) var needsPermission = false

    private var volumes = UserDefaults.standard.dictionary(forKey: "mixer") as? [String: Float] ?? [:]
    private var channels: [String: Channel] = [:]
    /// Apps that have made sound since they opened, so one doesn't vanish from the list when it pauses.
    private var heard: Set<String> = []
    private var idle: [String: DispatchWorkItem] = [:]
    /// Replaying a call through Notch would hide it from FaceTime's echo cancelling.
    private static let excluded: Set<String> = [FaceTimeService.processID, Bundle.main.bundleIdentifier ?? ""]

    private final class Channel {
        let objects: Set<AudioObjectID>
        let tap: AnyObject
        /// Read on the audio thread, so a plain pointer: one aligned float, written only from the main thread.
        let gain: UnsafeMutablePointer<Float>

        @available(macOS 14.2, *)
        init?(_ objects: Set<AudioObjectID>, volume: Float) {
            let gain = UnsafeMutablePointer<Float>.allocate(capacity: 1)
            gain.initialize(to: volume)
            var current = volume
            guard let tap = ProcessTap(objects.sorted(), name: "Notch mixer", mutes: true, io: { input, output in
                current = Mixer.play(input, output, from: current, to: gain.pointee)
            }) else {
                gain.deallocate()
                return nil
            }
            self.objects = objects
            self.tap = tap
            self.gain = gain
        }

        deinit {
            // Stopping waits for the audio block to finish, so the pointer is free after it.
            if #available(macOS 14.2, *) { (tap as? ProcessTap)?.stop() }
            gain.deallocate()
        }
    }

    private init() {
        AudioProcessMonitor.shared.onChange { [weak self] deviceChanged in
            if deviceChanged { self?.channels.removeAll() }
            self?.refresh()
        }
        refresh()
    }

    func setVolume(_ volume: Float, for id: String) {
        // The slider rarely lands on exactly 1, and full volume should mean hands off.
        let volume = volume > 0.985 ? 1 : max(0, volume)
        volumes[id] = volume < 1 ? volume : nil
        UserDefaults.standard.set(volumes, forKey: "mixer")
        if let index = apps.firstIndex(where: { $0.id == id }) { apps[index].volume = volume }
        if let channel = channels[id], volume < 1 { channel.gain.pointee = Self.gain(volume) } else { refresh() }
    }

    func askPermission() {
        AudioCapturePermission.request { [weak self] granted in
            if !granted, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(url)
            }
            self?.refresh()
        }
    }

    /// Loudness is heard on a curve, so half the slider should sound like half as loud.
    private static func gain(_ volume: Float) -> Float { volume * volume }

    func refresh() {
        guard #available(macOS 14.2, *) else { return }
        var groups: [String: (app: NSRunningApplication, processes: [AudioProcess])] = [:]
        for process in AudioProcesses.all() where !Self.excluded.contains(process.bundleID) {
            guard let app = AudioProcesses.owner(of: process.pid), let id = app.bundleIdentifier,
                  app.activationPolicy != .prohibited, !Self.excluded.contains(id) else { continue }
            groups[id, default: (app, [])].processes.append(process)
        }
        let permitted = AudioCapturePermission.granted
        if needsPermission == permitted { needsPermission = !permitted }
        heard.formIntersection(groups.keys)

        var list: [MixerApp] = []
        for (id, group) in groups {
            let playing = group.processes.contains(where: \.playing)
            if playing { heard.insert(id) }
            let volume = volumes[id] ?? 1
            if heard.contains(id) {
                list.append(MixerApp(id: id, name: group.app.localizedName ?? id, icon: group.app.icon, volume: volume, playing: playing))
            }
            let objects = Set(group.processes.map(\.object))
            if volume >= 1 || !permitted {
                drop(id)
            } else if playing {
                idle.removeValue(forKey: id)?.cancel()
                if channels[id]?.objects != objects {
                    channels[id] = nil
                    channels[id] = Channel(objects, volume: Self.gain(volume))
                }
            } else if channels[id] != nil, idle[id] == nil {
                // Keep a paused app's tap for a while so resuming is smooth, then let the audio device rest.
                let work = DispatchWorkItem { [weak self] in self?.drop(id) }
                idle[id] = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 30, execute: work)
            }
        }
        for id in channels.keys where groups[id] == nil { drop(id) }
        list.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if apps.map(\.id) != list.map(\.id) || apps.map(\.playing) != list.map(\.playing) || apps.map(\.volume) != list.map(\.volume) {
            apps = list
        }
    }

    private func drop(_ id: String) {
        idle.removeValue(forKey: id)?.cancel()
        channels[id] = nil
    }

    /// Copies the tapped sound to the output, sliding the gain across the block so changes don't click.
    /// Runs on the audio thread: no allocation, no locks.
    static func play(_ input: UnsafeMutableAudioBufferListPointer, _ output: UnsafeMutableAudioBufferListPointer,
                     from: Float, to: Float) -> Float {
        for buffer in output { if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) } }
        // The tap comes after any inputs the output device has of its own (a headset's mic, say).
        guard input.count > 0, output.count > 0 else { return to }
        let source = input[input.count - 1]
        guard let from32 = source.mData?.assumingMemoryBound(to: Float.self), source.mNumberChannels > 0 else { return to }
        let sourceChannels = Int(source.mNumberChannels)
        let frames = Int(source.mDataByteSize) / MemoryLayout<Float>.size / sourceChannels
        guard frames > 0 else { return to }
        let step = (to - from) / Float(frames)
        // Left and right go to the first two output channels, whether they share a buffer or not.
        var channel = 0
        for buffer in output {
            let width = Int(buffer.mNumberChannels)
            guard width > 0, let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let count = min(frames, Int(buffer.mDataByteSize) / MemoryLayout<Float>.size / width)
            for slot in 0..<width where channel + slot < 2 {
                let pick = min(channel + slot, sourceChannels - 1)
                for frame in 0..<count {
                    data[frame * width + slot] = from32[frame * sourceChannels + pick] * (from + step * Float(frame))
                }
            }
            channel += width
            if channel >= 2 { break }
        }
        return to
    }
}
