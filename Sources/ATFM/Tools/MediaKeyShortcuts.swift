import AppKit

/// Shortcuts on F keys, pressed without fn. On a MacBook a bare F1 is "darker" and F9 "next song": macOS never
/// sees an F key, so ⌘F1 cannot reach Carbon's hot keys. It does see "brightness down with ⌘ held" — this
/// turns that back into ⌘F1. A shortcut that matches is also kept from the system, so the screen does not get
/// darker and the song does not skip.
///
/// Keeping the key from the system needs the Accessibility permission. Without it nothing is installed and the
/// shortcut works as fn + ⌘ + F key only.
@MainActor
final class MediaKeyShortcuts {
    /// Called with the F key's combination; returns whether something was waiting for it.
    var onKey: ((KeyCombo) -> Bool)?
    /// The shortcuts in question. Nothing is listened to while none of them is on an F key.
    var combos: [KeyCombo] = [] { didSet { if combos != oldValue { refresh() } } }
    /// For the probe: the shortcuts without listening to anything.
    func debugSet(_ combos: [KeyCombo]) { pretend = combos }
    private var pretend: [KeyCombo]?
    private(set) var isListening = false

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    /// The key-up that belongs to a key-down we kept has to be kept as well.
    private var held: Int?

    /// NX key types on top of the F keys of Apple's keyboards → virtual key codes of F1 …
    static let functionKey: [Int: UInt16] = [
        3: 122, 2: 120,                       // brightness down, up → F1, F2
        18: 98, 20: 98, 16: 100, 17: 101, 19: 101,      // previous / rewind, play, next / fast → F7, F8, F9
        7: 109, 1: 103, 0: 111,               // mute, volume down, up → F10, F11, F12
    ]

    func refresh() {
        let wanted = combos.contains { Self.functionKey.values.contains($0.keyCode) }
        if wanted, AXIsProcessTrusted() { start() } else { stop() }
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        source = nil
        held = nil
        isListening = false
    }

    private func start() {
        guard tap == nil else { return }
        let mask = CGEventMask(1 << 14)                 // NX_SYSDEFINED only: no ordinary key ever comes through here
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            let shortcuts = Unmanaged<MediaKeyShortcuts>.fromOpaque(info).takeUnretainedValue()
            let keep = MainActor.assumeIsolated { shortcuts.handle(type, event) }
            return keep ? nil : Unmanaged.passUnretained(event)
        }, userInfo: me) else { return }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        isListening = true
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        guard type.rawValue == 14, let key = NSEvent(cgEvent: event), key.subtype.rawValue == 8 else { return false }
        return handle(data: key.data1, flags: key.modifierFlags)
    }

    /// `data1` of a media key event: the key in the upper half, down (0xA) or up (0xB) and "repeats" in the lower.
    func handle(data: Int, flags: NSEvent.ModifierFlags) -> Bool {
        let key = (data & 0xFFFF_0000) >> 16, state = (data & 0xFF00) >> 8, repeats = data & 1 == 1
        guard state == 0x0A else {
            guard held == key else { return false }
            held = nil
            return true
        }
        if held == key { return true }
        guard !repeats, let code = Self.functionKey[key] else { return false }
        let combo = KeyCombo(keyCode: code, flags: flags)
        guard combo.modifiers != 0, (pretend ?? combos).contains(combo), onKey?(combo) == true else { return false }
        held = key
        return true
    }
}
