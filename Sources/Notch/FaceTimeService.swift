import AVFoundation
import CoreAudio
import NotchCore

/// Shows who's talking on a FaceTime call. macOS doesn't tell other apps who is on a call, so this goes by
/// sound: the call's own output is them, the microphone is you. Everyone else on a group call counts as "Them".
/// Only loudness is read, and nothing is kept.
final class FaceTimeService {
    private let store: NotchStore
    private let queue = DispatchQueue(label: "notch.facetime", qos: .userInitiated)
    /// A `ProcessTap`; stored untyped because that needs macOS 14.2.
    private var tap: AnyObject?
    private var mic: (device: AudioDeviceID, proc: AudioDeviceIOProcID)?
    private var inCall = false
    private var ending: DispatchWorkItem?

    // Only touched on `queue`.
    private var them = SpeechGate()
    private var you = SpeechGate()

    /// The daemon that carries FaceTime's audio.
    static let processID = "com.apple.avconferenced"
    private static let themThreshold: Float = -48
    private static let youThreshold: Float = -42
    /// While they talk, your speakers leak into your mic, so it takes more to count as you.
    private static let youOverThemThreshold: Float = -26

    init(store: NotchStore) {
        self.store = store
        AudioProcessMonitor.shared.onChange { [weak self] deviceChanged in self?.update(deviceChanged) }
        update(false)
    }

    private func update(_ deviceChanged: Bool) {
        // A call both plays and records; AirPlay and Continuity Camera use the same daemon for only one.
        let active = AudioProcesses.all().contains {
            $0.bundleID == Self.processID && $0.playing && ($0.recording || inCall)
        }
        if active {
            ending?.cancel()
            ending = nil
            if !inCall { begin() } else if deviceChanged { stopListening(); listen() }
        } else if inCall, ending == nil {
            // Switching headphones stops the audio for a moment, so wait before calling it over.
            let work = DispatchWorkItem { [weak self] in self?.end() }
            ending = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
        }
    }

    private func begin() {
        inCall = true
        store.faceTimeCall = Call(app: .faceTime, title: "FaceTime", people: [
            CallPerson(id: "them", name: "Them"), CallPerson(id: "you", name: "You"),
        ])
        listen()
    }

    private func end() {
        ending = nil
        inCall = false
        stopListening()
        store.faceTimeCall = nil
    }

    private func listen() {
        queue.async { self.them = SpeechGate(); self.you = SpeechGate() }
        if #available(macOS 14.2, *) {
            let processes = AudioProcesses.all().filter { $0.bundleID == Self.processID }.map(\.object)
            tap = ProcessTap(processes, name: "Notch call", queue: queue) { [weak self] input, _ in
                // The tap comes after any inputs the output device has of its own.
                guard let self, let last = input.last else { return }
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: last)
                let level = decibels(UnsafeMutableAudioBufferListPointer(&list))
                let was = self.them.open
                let now = self.them.update(decibels: level, threshold: Self.themThreshold, at: ProcessInfo.processInfo.systemUptime)
                if now != was { self.publish("them", now) }
            }
        }
        AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
            DispatchQueue.main.async { if granted { self?.startMic() } }
        }
    }

    private func startMic() {
        guard inCall, mic == nil, let device = AudioProcesses.defaultDevice(kAudioHardwarePropertyDefaultInputDevice) else { return }
        var proc: AudioDeviceIOProcID?
        let status = AudioDeviceCreateIOProcIDWithBlock(&proc, device, queue) { [weak self] _, input, _, _, _ in
            guard let self else { return }
            let level = decibels(UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)))
            let was = self.you.open
            let now = self.you.update(decibels: level, threshold: self.them.open ? Self.youOverThemThreshold : Self.youThreshold,
                                      at: ProcessInfo.processInfo.systemUptime)
            if now != was { self.publish("you", now) }
        }
        guard status == noErr, let proc else { return }
        mic = (device, proc)
        AudioDeviceStart(device, proc)
    }

    private func stopListening() {
        if #available(macOS 14.2, *) { (tap as? ProcessTap)?.stop() }
        tap = nil
        if let mic {
            AudioDeviceStop(mic.device, mic.proc)
            AudioDeviceDestroyIOProcID(mic.device, mic.proc)
        }
        mic = nil
    }

    private func publish(_ id: String, _ speaking: Bool) {
        DispatchQueue.main.async { self.store.faceTimeCall?.set(speaking: speaking, id: id) }
    }
}
