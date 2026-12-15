import AppKit

/// The factory's own "띵": one small bright bell, made here rather than borrowed from the system sounds so
/// that it cannot be mistaken for a mail or a message. Synthesised once (about 1.2 s of mono samples).
enum IdeaChime {
    static let sampleRate = 44100.0
    static let length = 1.2
    /// The strike: E6, with the stretched overtones that make a bar of metal sound like a bell and not a beep.
    static let pitch = 1318.51
    static let partials: [(ratio: Double, level: Double, decay: Double)] = [
        (0.5, 0.16, 0.55), (1.0, 1.00, 0.40), (2.0, 0.26, 0.24), (2.76, 0.22, 0.17), (5.40, 0.09, 0.07),
    ]
    /// The loudest sample (−8 dBFS): a ding, not an alarm.
    static let peak: Float = 0.4

    static func samples() -> [Float] {
        let count = Int(sampleRate * length)
        var values = [Float](repeating: 0, count: count)
        for index in 0..<count {
            let t = Double(index) / sampleRate
            var value = 0.0
            for partial in partials {
                value += partial.level * exp(-t / partial.decay) * sin(2 * .pi * pitch * partial.ratio * t)
            }
            let attack = min(1, t / 0.004)                                   // no click at the start
            let release = min(1, (length - t) / 0.05)                        // nor at the end
            values[index] = Float(value * (0.5 - 0.5 * cos(.pi * attack)) * release)
        }
        let loudest = values.reduce(Float(0)) { max($0, abs($1)) }
        if loudest > 0 { for index in values.indices { values[index] *= peak / loudest } }
        return values
    }

    /// The samples as a 16-bit mono WAV file in memory.
    static func wav() -> Data {
        let values = samples()
        var data = Data()
        func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = UInt32(values.count * 2)
        data.append(contentsOf: Array("RIFF".utf8)); append(UInt32(36) + bytes)
        data.append(contentsOf: Array("WAVEfmt ".utf8)); append(UInt32(16)); append(UInt16(1)); append(UInt16(1))
        append(UInt32(sampleRate)); append(UInt32(sampleRate) * 2); append(UInt16(2)); append(UInt16(16))
        data.append(contentsOf: Array("data".utf8)); append(bytes)
        for value in values { append(Int16(max(-1, min(1, value)) * 32767)) }
        return data
    }

    @MainActor private static var sound: NSSound?

    /// Plays it at the system's current volume (`volume` scales it down further).
    @MainActor static func play(volume: Float = 1) {
        guard !IdeaFactoryCenter.scratch else { return }        // screenshot and probe runs make no sound
        if sound == nil { sound = NSSound(data: wav()) }
        guard let sound else { return }
        sound.stop()
        sound.volume = max(0, min(1, volume))
        sound.play()
    }
}
