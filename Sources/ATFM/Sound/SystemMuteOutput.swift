import CoreAudio
import Foundation

/// Tells headphones from speakers by what Core Audio says about an output.
enum OutputKind {
    static func fourCC(_ text: String) -> UInt32 { text.utf8.reduce(0) { $0 << 8 | UInt32($1) } }

    static let bluetooth = fourCC("blue")
    static let bluetoothLE = fourCC("blea")
    /// The built-in device's "headphones" data source (Macs where the speakers and the jack are one device).
    static let headphoneSource = fourCC("hdpn")

    private static let headphoneWords = ["headphone", "headset", "earphone", "earpods", "airpods", "earbud", "buds", "헤드폰", "이어폰", "헤드셋"]
    private static let speakerWords = ["speaker", "soundbar", "스피커", "사운드바"]

    /// Only the wearer hears it. A Bluetooth device counts unless its name says it is a speaker.
    static func isPersonal(transport: UInt32, uid: String, name: String, dataSource: UInt32?) -> Bool {
        if dataSource == headphoneSource { return true }
        let text = (uid + " " + name).lowercased()
        if headphoneWords.contains(where: text.contains) { return true }
        if speakerWords.contains(where: text.contains) { return false }
        return transport == bluetooth || transport == bluetoothLE
    }
}

/// The Mac's default sound output, as "수업 중 자동 음소거" sees it: which output it is, its mute switch, and
/// word from Core Audio when either changes. Only the mute switch is written, never the volume.
@MainActor
final class SystemMuteOutput: MuteOutput {
    var onChange: (() -> Void)?

    private var watching = false
    private var bound = AudioObjectID(kAudioObjectUnknown)
    private var deviceBlock: AudioObjectPropertyListenerBlock?
    private var routeBlock: AudioObjectPropertyListenerBlock?
    private var watched: [AudioObjectPropertyAddress] = []

    private static let system = AudioObjectID(kAudioObjectSystemObject)
    private static let defaultAddress = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                                   mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    private static let muteAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                                                mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    private static let sourceAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDataSource,
                                                                  mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
    private static let transportAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType,
                                                                     mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)

    // MARK: Reading

    private static func number(_ device: AudioObjectID, _ address: AudioObjectPropertyAddress) -> UInt32? {
        var address = address
        guard AudioObjectHasProperty(device, &address) else { return nil }
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    var route: String? {
        guard let device = AudioProcesses.defaultOutputDevice() else { return nil }
        return Self.number(device.id, Self.sourceAddress).map { "\(device.uid)|\($0)" } ?? device.uid
    }

    var canMute: Bool {
        guard let device = AudioProcesses.defaultOutputDevice() else { return false }
        var address = Self.muteAddress
        var settable: DarwinBoolean = false
        return AudioObjectHasProperty(device.id, &address)
            && AudioObjectIsPropertySettable(device.id, &address, &settable) == noErr && settable.boolValue
    }

    var isMuted: Bool {
        guard let device = AudioProcesses.defaultOutputDevice() else { return false }
        return Self.number(device.id, Self.muteAddress).map { $0 != 0 } ?? false
    }

    var isPersonal: Bool {
        guard let device = AudioProcesses.defaultOutputDevice() else { return false }
        return OutputKind.isPersonal(transport: Self.number(device.id, Self.transportAddress) ?? 0, uid: device.uid, name: device.name,
                                     dataSource: Self.number(device.id, Self.sourceAddress))
    }

    var isPlaying: Bool { AudioProcesses.someoneElseIsPlaying() }

    // MARK: Writing

    func setMuted(_ muted: Bool) -> Bool {
        guard let device = AudioProcesses.defaultOutputDevice() else { return false }
        var address = Self.muteAddress
        guard AudioObjectHasProperty(device.id, &address) else { return false }
        var value: UInt32 = muted ? 1 : 0
        return AudioObjectSetPropertyData(device.id, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }

    // MARK: Listening

    func watch(_ on: Bool) {
        guard on != watching else { return }
        watching = on
        var address = Self.defaultAddress
        if on {
            let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.bind(); self?.onChange?() } }
            }
            deviceBlock = block
            AudioObjectAddPropertyListenerBlock(Self.system, &address, DispatchQueue.main, block)
            bind()
        } else {
            if let block = deviceBlock { AudioObjectRemovePropertyListenerBlock(Self.system, &address, DispatchQueue.main, block) }
            deviceBlock = nil
            unbind()
        }
    }

    /// Follows the mute switch and the speakers-or-jack choice of whatever the default output is now.
    private func bind() {
        unbind()
        guard watching, let device = AudioProcesses.defaultOutputDevice() else { return }
        bound = device.id
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.onChange?() } }
        }
        routeBlock = block
        for var address in [Self.muteAddress, Self.sourceAddress] where AudioObjectHasProperty(bound, &address) {
            if AudioObjectAddPropertyListenerBlock(bound, &address, DispatchQueue.main, block) == noErr { watched.append(address) }
        }
    }

    private func unbind() {
        if let block = routeBlock, bound != kAudioObjectUnknown {
            for var address in watched { AudioObjectRemovePropertyListenerBlock(bound, &address, DispatchQueue.main, block) }
        }
        watched = []
        routeBlock = nil
        bound = AudioObjectID(kAudioObjectUnknown)
    }

    // MARK: Debug

    /// What this Mac's output looks like, without its name (probes).
    var debugDescription: String {
        guard let device = AudioProcesses.defaultOutputDevice() else { return "no output" }
        func code(_ value: UInt32?) -> String {
            guard let value, value != 0 else { return "none" }
            let bytes = [24, 16, 8, 0].map { UInt8((value >> $0) & 0xFF) }
            return String(bytes: bytes, encoding: .ascii).map { "'\($0)'" } ?? "\(value)"
        }
        let builtIn = device.uid.hasPrefix("BuiltIn")
        if watching { return "listening to \(watched.count) of the output's properties" }
        return "transport \(code(Self.number(device.id, Self.transportAddress))) · source \(code(Self.number(device.id, Self.sourceAddress)))"
            + " · uid \(builtIn ? device.uid : "(\(device.uid.count) characters)") · can mute \(canMute) · muted \(isMuted) · personal \(isPersonal) · playing \(isPlaying)"
    }
}
