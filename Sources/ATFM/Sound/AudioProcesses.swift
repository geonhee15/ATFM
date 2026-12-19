import CoreAudio
import Foundation

/// A process Core Audio knows about (macOS 14.2+ process objects).
struct AudioProcess: Equatable {
    let objectID: AudioObjectID
    let pid: pid_t
    let bundleID: String?
    let isRunningOutput: Bool
    /// Recording from an input device (the microphone) right now.
    var isRunningInput = false
}

enum AudioProcesses {
    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }

    static func list() -> [AudioProcess] {
        var listAddress = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &listAddress, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &listAddress, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            var pidAddress = address(kAudioProcessPropertyPID)
            guard AudioObjectGetPropertyData(id, &pidAddress, 0, nil, &pidSize, &pid) == noErr, pid > 0 else { return nil }
            var bundle: CFString = "" as CFString
            var bundleSize = UInt32(MemoryLayout<CFString>.size)
            var bundleAddress = address(kAudioProcessPropertyBundleID)
            let gotBundle = withUnsafeMutablePointer(to: &bundle) {
                AudioObjectGetPropertyData(id, &bundleAddress, 0, nil, &bundleSize, $0) == noErr
            }
            let bundleID: String? = gotBundle ? (bundle as String) : nil
            var running: UInt32 = 0
            var runningSize = UInt32(MemoryLayout<UInt32>.size)
            var runningAddress = address(kAudioProcessPropertyIsRunningOutput)
            _ = AudioObjectGetPropertyData(id, &runningAddress, 0, nil, &runningSize, &running)
            var recording: UInt32 = 0
            var recordingSize = UInt32(MemoryLayout<UInt32>.size)
            var recordingAddress = address(kAudioProcessPropertyIsRunningInput)
            _ = AudioObjectGetPropertyData(id, &recordingAddress, 0, nil, &recordingSize, &recording)
            return AudioProcess(objectID: id, pid: pid, bundleID: (bundleID?.isEmpty ?? true) ? nil : bundleID, isRunningOutput: running != 0, isRunningInput: recording != 0)
        }
    }

    /// Whether any process other than this one is sending audio to an output device right now
    /// (one property per process; the pid is only read for those that are).
    static func someoneElseIsPlaying() -> Bool {
        var listAddress = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &listAddress, 0, nil, &size) == noErr, size > 0 else { return false }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &listAddress, 0, nil, &size, &ids) == noErr else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        for id in ids {
            var running: UInt32 = 0
            var runningSize = UInt32(MemoryLayout<UInt32>.size)
            var runningAddress = address(kAudioProcessPropertyIsRunningOutput)
            guard AudioObjectGetPropertyData(id, &runningAddress, 0, nil, &runningSize, &running) == noErr, running != 0 else { continue }
            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            var pidAddress = address(kAudioProcessPropertyPID)
            if AudioObjectGetPropertyData(id, &pidAddress, 0, nil, &pidSize, &pid) == noErr, pid != me { return true }
        }
        return false
    }

    /// The Core Audio process object of a pid (ATFM's own one keeps its output out of a global tap).
    static func processObject(for pid: pid_t) -> AudioObjectID? {
        var translate = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = pid
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &translate,
                                                UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    static func sampleRate(of device: AudioObjectID) -> Double? {
        var rate: Float64 = 0
        var size = UInt32(MemoryLayout<Float64>.size)
        var rateAddress = address(kAudioDevicePropertyNominalSampleRate)
        guard AudioObjectGetPropertyData(device, &rateAddress, 0, nil, &size, &rate) == noErr, rate > 0 else { return nil }
        return rate
    }

    static func defaultOutputDevice() -> (id: AudioObjectID, uid: String, name: String)? {
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var deviceAddress = address(kAudioHardwarePropertyDefaultOutputDevice)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &deviceAddress, 0, nil, &size, &id) == noErr,
              id != kAudioObjectUnknown else { return nil }
        var uid: CFString = "" as CFString
        size = UInt32(MemoryLayout<CFString>.size)
        var uidAddress = address(kAudioDevicePropertyDeviceUID)
        guard withUnsafeMutablePointer(to: &uid, { AudioObjectGetPropertyData(id, &uidAddress, 0, nil, &size, $0) }) == noErr else { return nil }
        var name: CFString = "" as CFString
        size = UInt32(MemoryLayout<CFString>.size)
        var nameAddress = address(kAudioObjectPropertyName)
        _ = withUnsafeMutablePointer(to: &name) { AudioObjectGetPropertyData(id, &nameAddress, 0, nil, &size, $0) }
        return (id, uid as String, name as String)
    }
}
