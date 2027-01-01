import AppKit
import CoreAudio

/// One process Core Audio knows about.
struct AudioProcess {
    let object: AudioObjectID
    let pid: pid_t
    let bundleID: String
    var playing: Bool { AudioProcesses.flag(object, kAudioProcessPropertyIsRunningOutput) }
    var recording: Bool { AudioProcesses.flag(object, kAudioProcessPropertyIsRunningInput) }
}

/// Core Audio lookups shared by the equalizer, FaceTime and the mixer.
enum AudioProcesses {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    static func objects() -> [AudioObjectID] {
        var address = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var objects = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &objects) == noErr else { return [] }
        return Array(objects.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    static func all() -> [AudioProcess] {
        objects().map { object in
            var pid: pid_t = 0
            var size = UInt32(MemoryLayout<pid_t>.size)
            var address = address(kAudioProcessPropertyPID)
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, &pid)
            return AudioProcess(object: object, pid: pid, bundleID: string(object, kAudioProcessPropertyBundleID) ?? "")
        }
    }

    static func flag(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool {
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = address(selector)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr && value != 0
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var address = address(selector)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    static func defaultDevice(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = address(selector)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &device) == noErr, device != 0 else { return nil }
        return device
    }

    static func number(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> UInt32 {
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value)
        return value
    }

    /// Everything that can play sound, without the private devices that Notch's own taps make.
    static func outputDevices() -> [AudioDeviceID] {
        var address = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &devices) == noErr else { return [] }
        return devices.prefix(Int(size) / MemoryLayout<AudioDeviceID>.size).filter {
            number($0, kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeOutput) != 0
                && number($0, kAudioDevicePropertyIsHidden) == 0
                && !(number($0, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeAggregate
                    && string($0, kAudioObjectPropertyName)?.hasPrefix("Notch ") == true)
        }
    }

    static func setDefaultOutput(_ device: AudioDeviceID) -> Bool {
        var device = device
        var address = address(kAudioHardwarePropertyDefaultOutputDevice)
        return AudioObjectSetPropertyData(system, &address, 0, nil, UInt32(MemoryLayout<AudioDeviceID>.size), &device) == noErr
    }

    static func defaultOutputUID() -> String? {
        defaultDevice(kAudioHardwarePropertyDefaultOutputDevice).flatMap { string($0, kAudioDevicePropertyDeviceUID) }
    }

    private typealias Responsible = @convention(c) (pid_t) -> pid_t
    private static let responsible: Responsible? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        .map { unsafeBitCast($0, to: Responsible.self) }

    /// The app a helper process belongs to: Safari's sound comes from a WebKit process, Discord's from a helper.
    static func owner(of pid: pid_t) -> NSRunningApplication? {
        let parent = responsible?(pid) ?? pid
        return NSRunningApplication(processIdentifier: parent > 0 ? parent : pid) ?? NSRunningApplication(processIdentifier: pid)
    }
}

/// Calls back on the main thread when a process starts or stops making sound or using the mic, when
/// processes come and go, and when the output device changes. Listens rather than polls.
final class AudioProcessMonitor {
    static let shared = AudioProcessMonitor()
    private var handlers: [(_ deviceChanged: Bool) -> Void] = []
    private var watched: Set<AudioObjectID> = []
    private var scheduled = false
    private var deviceChanged = false
    private var changed: AudioObjectPropertyListenerBlock!

    private init() {
        changed = { [weak self] _, _ in self?.schedule() }
        var list = AudioProcesses.address(kAudioHardwarePropertyProcessObjectList)
        AudioObjectAddPropertyListenerBlock(AudioProcesses.system, &list, .main) { [weak self] _, _ in
            self?.watchProcesses()
            self?.schedule()
        }
        for selector in [kAudioHardwarePropertyDefaultOutputDevice, kAudioHardwarePropertyDefaultInputDevice] {
            var device = AudioProcesses.address(selector)
            AudioObjectAddPropertyListenerBlock(AudioProcesses.system, &device, .main) { [weak self] _, _ in
                self?.deviceChanged = true
                self?.schedule()
            }
        }
        watchProcesses()
    }

    func onChange(_ handler: @escaping (_ deviceChanged: Bool) -> Void) { handlers.append(handler) }

    private func watchProcesses() {
        let now = Set(AudioProcesses.objects())
        for object in now.subtracting(watched) {
            for selector in [kAudioProcessPropertyIsRunningOutput, kAudioProcessPropertyIsRunningInput] {
                var address = AudioProcesses.address(selector)
                AudioObjectAddPropertyListenerBlock(object, &address, .main, changed)
            }
        }
        // Listeners on a process that quit go away with its object.
        watched = now
    }

    /// Several changes usually arrive together, so handle them once.
    private func schedule() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [self] in
            scheduled = false
            let device = deviceChanged
            deviceChanged = false
            handlers.forEach { $0(device) }
        }
    }
}

/// Whether macOS lets Notch hear other apps. Without it a tap delivers silence, so the mixer must not
/// take over an app's sound. There's no public way to ask, hence the private TCC calls.
enum AudioCapturePermission {
    private typealias Preflight = @convention(c) (CFString, CFDictionary?) -> Int
    private typealias Request = @convention(c) (CFString, CFDictionary?, @escaping @convention(block) (Bool) -> Void) -> Void
    private static let service = "kTCCServiceAudioCapture" as CFString
    private static let library = dlopen("/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC", RTLD_NOW)

    static var granted: Bool {
        guard let symbol = dlsym(library, "TCCAccessPreflight") else { return false }
        return unsafeBitCast(symbol, to: Preflight.self)(service, nil) == 0
    }

    static func request(_ done: @escaping (Bool) -> Void) {
        guard let symbol = dlsym(library, "TCCAccessRequest") else { return done(false) }
        unsafeBitCast(symbol, to: Request.self)(service, nil) { granted in DispatchQueue.main.async { done(granted) } }
    }
}

/// A Core Audio tap on some processes, run through a private device on the current output. The block gets
/// the tapped sound and the output's buffers. With `mutes`, the apps are only heard through those buffers.
@available(macOS 14.2, *)
final class ProcessTap {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var deviceID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private(set) var sampleRate = 48_000.0

    init?(_ processes: [AudioObjectID], name: String, mutes: Bool = false, queue: DispatchQueue? = nil,
          io: @escaping (_ input: UnsafeMutableAudioBufferListPointer, _ output: UnsafeMutableAudioBufferListPointer) -> Void) {
        guard !processes.isEmpty, let outputUID = AudioProcesses.defaultOutputUID() else { return nil }
        let description = CATapDescription(stereoMixdownOfProcesses: processes)
        description.uuid = UUID()
        description.name = name
        description.isPrivate = true
        description.muteBehavior = mutes ? .mutedWhenTapped : .unmuted
        guard AudioHardwareCreateProcessTap(description, &tapID) == noErr else { return nil }

        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioProcesses.address(kAudioTapPropertyFormat)
        if AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &format) == noErr, format.mSampleRate > 0 {
            sampleRate = format.mSampleRate
        }
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: name,
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true,
                                               kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        guard AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &deviceID) == noErr,
              AudioDeviceCreateIOProcIDWithBlock(&procID, deviceID, queue, { _, input, _, output, _ in
                  io(UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)),
                     UnsafeMutableAudioBufferListPointer(output))
              }) == noErr,
              AudioDeviceStart(deviceID, procID) == noErr
        else {
            stop()
            return nil
        }
    }

    func stop() {
        if deviceID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(deviceID, procID)
                AudioDeviceDestroyIOProcID(deviceID, procID)
            }
            AudioHardwareDestroyAggregateDevice(deviceID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        procID = nil
        deviceID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    deinit { stop() }
}

/// Loudness of a block of float samples, in dBFS.
func decibels(_ buffers: UnsafeMutableAudioBufferListPointer) -> Float {
    var sum: Float = 0
    var count = 0
    for buffer in buffers {
        guard let data = buffer.mData else { continue }
        let samples = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self),
                                          count: Int(buffer.mDataByteSize) / MemoryLayout<Float>.size)
        for sample in samples { sum += sample * sample }
        count += samples.count
    }
    return count == 0 ? -120 : max(-120, 10 * log10(sum / Float(count) + 1e-12))
}
