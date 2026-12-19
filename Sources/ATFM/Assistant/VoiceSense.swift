import Accelerate

/// Whether a stretch of sound has a voice in it. A voice has a pitch: the sound repeats itself every few
/// milliseconds, and goes on doing so. A breath across the microphone and the hiss of a fan do not; a tap on
/// the desk rings for a moment and dies away.
///
/// Fed buffer by buffer; between buffers it keeps the last few milliseconds and nothing else.
struct VoiceSense {
    /// What the analysis runs at: enough for the pitch of a voice (75–400 Hz), and cheap to work through.
    private static let rate = 8000.0
    private static let frame = 256          // 32 ms
    private static let hop = 128            // 16 ms

    /// A frame counts as voiced from this much sameness with itself one pitch period later (1 is a pure tone).
    var sameness: Float = 0.45
    /// …and only while it is within this much of the loudest frame so far (as a share of its loudness): the ring
    /// of a knock has a pitch too, but it is on its way out at once.
    var nearPeak: Float = 0.25
    /// The sound as it came, and with each sample less the one before it.
    private var plain: [Float] = []
    private var sharp: [Float] = []
    private var last: Float = 0
    private var peak: Float = 0

    /// How much of one buffer is voiced, in seconds. Frames quieter than `floor` (dB below full scale) do not count.
    mutating func voiced(_ samples: UnsafePointer<Float>, count: Int, rate: Double, floor: Float = -120) -> Double {
        guard count > 0, rate >= Self.rate else { return 0 }
        // Down to about 8 kHz by averaging; then each sample less the one before it, which takes out the rumble
        // of breath and wind (it is nearly the same from one sample to the next) and leaves a voice its pitch.
        let step = max(1, Int((rate / Self.rate).rounded()))
        var index = 0
        while index + step <= count {
            var mean: Float = 0
            vDSP_meanv(samples + index, 1, &mean, vDSP_Length(step))
            plain.append(mean)
            sharp.append(mean - 0.97 * last)
            last = mean
            index += step
        }
        let real = rate / Double(step)
        let least = powf(10, floor / 20), sameness = sameness, nearPeak = nearPeak
        var seconds = 0.0, start = 0, loudest = peak
        plain.withUnsafeBufferPointer { plain in
            sharp.withUnsafeBufferPointer { sharp in
                guard let plainBase = plain.baseAddress, let sharpBase = sharp.baseAddress else { return }
                while sharp.count - start >= Self.frame {
                    var power: Float = 0
                    vDSP_measqv(plainBase + start, 1, &power, vDSP_Length(Self.frame))
                    let loudness = power.squareRoot()
                    loudest = max(loudest, loudness)
                    if loudness >= least, loudness >= loudest * nearPeak, Self.isVoiced(sharpBase + start, rate: real, sameness: sameness) {
                        seconds += Double(Self.hop) / real
                    }
                    start += Self.hop
                }
            }
        }
        peak = loudest
        if start > 0 {
            plain.removeFirst(start)
            sharp.removeFirst(start)
        }
        return seconds
    }

    mutating func reset() {
        plain = []
        sharp = []
        last = 0
        peak = 0
    }

    /// One frame: does it repeat itself at some period between 2.5 and 13 ms?
    static func isVoiced(_ frame: UnsafePointer<Float>, rate: Double, sameness: Float) -> Bool {
        let count = Self.frame
        var energy: Float = 0
        vDSP_svesq(frame, 1, &energy, vDSP_Length(count))
        guard energy > 1e-8 else { return false }
        let shortest = max(2, Int(rate / 400)), longest = min(count / 2, Int(rate / 75))
        guard shortest < longest else { return false }
        var best: Float = 0
        for lag in shortest...longest {
            let length = vDSP_Length(count - lag)
            var cross: Float = 0
            vDSP_dotpr(frame, 1, frame + lag, 1, &cross, length)
            guard cross > 0 else { continue }
            var here: Float = 0, there: Float = 0
            vDSP_svesq(frame, 1, &here, length)
            vDSP_svesq(frame + lag, 1, &there, length)
            let value = cross / max(1e-12, (here * there).squareRoot())
            if value > best { best = value }
        }
        return best >= sameness
    }
}
