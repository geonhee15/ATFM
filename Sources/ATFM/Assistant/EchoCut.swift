import Accelerate
import Foundation

/// Takes what the Mac itself is playing out of what the microphone hears.
///
/// Both sounds come in at 16 kHz, mono, each chunk with the time of its first sample (seconds, one clock for
/// both). Nothing here knows about devices: the same samples always give the same result.
///
/// How: the delay between the two is found by matching where their loudness jumps. Then, frame by frame and
/// frequency by frequency, the microphone's power is set against the power of what the Mac played that much
/// earlier, and against what still rings in the room from just before. How much of each arrives at the
/// microphone is learned from how the microphone's power moves when the Mac's does: a voice in the room goes its
/// own way, so it adds to the scatter of that and not to its slope. What the Mac's sound accounts for is turned
/// down; what is left is the room — the user's voice.
///
/// A suppressor, not a canceller: it works on power, not on the waveform, so it needs the delay only to a few
/// milliseconds and does not mind two devices whose clocks drift. What it cannot do is take one voice out from
/// under another at the same frequency in the same instant; there the louder one wins.
final class EchoCut {
    static let rate = 16_000.0
    static let size = 512
    static let hop = 256
    static let bins = size / 2 + 1
    /// A chunk that starts further than this from where the one before ended starts its line anew (30 ms).
    static let slack = 480
    /// …and one that is this many samples off (half a millisecond) is met by one sample.
    static let patience = 8
    /// Loudness is followed in steps of this many samples (4 ms); the delay is found to one of them.
    static let block = 64
    /// The echo is looked for from this many blocks before the Mac's sound to this many after (−64…600 ms).
    static let earliest = -16, latest = 150
    /// The bins a voice lives in: 220 Hz to 4 kHz.
    static let voice = 7...128
    private static let blocks = 1024
    /// A full-scale tone reads as about 1 in its bin.
    private static let norm: Float = 1 / (0.3183 * 512 * 0.3183 * 512)

    /// The Mac's part is taken out this many times over: what arrives swings around what is expected.
    var over: Float = 2.5
    /// …and counted this many times over when asked how much of a sound was the Mac's.
    var fair: Float = 1.5
    /// What is turned down is never turned down further than this (as power: −30 dB).
    var floorGain: Float = 0.001
    /// How fast the Mac's sound dies away in the room, frame to frame.
    var decay: Float = 0.6
    /// Below this the Mac is not playing at a frequency at all.
    var quiet: Float = 1e-9
    /// How many frames of sound the learning looks back over.
    var memoryFrames = 120.0
    /// From what share of a frame on it counts as the Mac's all over, and from where on fully.
    var allOver: ClosedRange<Float> = 0.55...0.75
    /// How far such a frame is turned down on top (as power: −24 dB).
    var deepest: Float = 0.004
    /// How alike the microphone's spectrum and the expected one have to be for "this is the Mac's sound, only
    /// louder" (1 is the same shape).
    var sameShape: Float = 0.8

    struct Frame: Equatable {
        /// The microphone's power where a voice lives, and how much of it the Mac's own sound accounts for.
        var raw: Float
        var mac: Float
        /// What was let through.
        var kept: Float
        /// The Mac was playing something that could be in it.
        var playing: Bool
    }

    struct Out {
        var samples: [Float] = []
        /// The time of the first sample.
        var time = 0.0
        /// One for every `hop` samples.
        var frames: [Frame] = []
    }

    /// What was learned, to start from next time (the same room, the same Mac).
    struct Memory {
        var direct: [Float]
        var ringing: [Float]
        var known: [Bool]
        var lag: Int
    }

    private struct Line {
        var first = 0
        var samples: [Float] = []
        var began = false
        var end: Int { first + samples.count }
        /// Loudness, block by block.
        var loud = [Float](repeating: 0, count: EchoCut.blocks)
        var loudIndex = [Int](repeating: Int.min, count: EchoCut.blocks)
        var measured = Int.min
        private var before: Float = 0

        /// True when the chunk did not follow the one before.
        ///
        /// A device counts its samples by its own clock, and that is never quite the clock the times are told by:
        /// over minutes the two walk apart. So the line follows the times, a sample per chunk at most — one
        /// sample left out or said twice, which nothing here can hear — and never has to start anew for that.
        mutating func add(_ chunk: [Float], at time: Double) -> Bool {
            let index = Int((time * EchoCut.rate).rounded())
            var anew = false
            let off = began ? index - end : 0
            if !began || abs(off) > EchoCut.slack {
                first = index
                samples = []
                began = true
                anew = true
                measured = Int.min
                before = 0
            }
            if off >= EchoCut.patience, let again = chunk.first {
                samples.append(again)
                samples.append(contentsOf: chunk)
            } else if off <= -EchoCut.patience, chunk.count > 1 {
                samples.append(contentsOf: chunk[1...])
            } else {
                samples.append(contentsOf: chunk)
            }
            measure()
            return anew
        }

        /// The loudness of every whole block there now is, with the rumble taken off (each sample less the one
        /// before it): a fan under the microphone would otherwise be all there is to see.
        private mutating func measure() {
            var next = measured == Int.min ? EchoCut.floorDivide(first + EchoCut.block - 1, EchoCut.block) : measured + 1
            while (next + 1) * EchoCut.block <= end {
                let from = next * EchoCut.block - first
                var sum: Float = 0
                var last = from > 0 ? samples[from - 1] : before
                for index in from..<(from + EchoCut.block) {
                    let sharp = samples[index] - 0.95 * last
                    sum += sharp * sharp
                    last = samples[index]
                }
                let slot = EchoCut.slot(next, EchoCut.blocks)
                loud[slot] = sum
                loudIndex[slot] = next
                measured = next
                next += 1
            }
        }

        mutating func drop(before index: Int) {
            let count = min(samples.count, max(0, index - first))
            guard count > 0 else { return }
            before = samples[count - 1]
            samples.removeFirst(count)
            first += count
        }

        func loudness(_ block: Int) -> Float? {
            let slot = EchoCut.slot(block, EchoCut.blocks)
            return loudIndex[slot] == block ? loud[slot] : nil
        }
    }

    private let forward: vDSP_DFT_Setup
    private let inverse: vDSP_DFT_Setup
    private var window = [Float](repeating: 0, count: EchoCut.size)
    private var zeros = [Float](repeating: 0, count: EchoCut.size)
    private var windowed = [Float](repeating: 0, count: EchoCut.size)
    private var real = [Float](repeating: 0, count: EchoCut.size)
    private var imaginary = [Float](repeating: 0, count: EchoCut.size)
    private var otherReal = [Float](repeating: 0, count: EchoCut.size)
    private var otherImaginary = [Float](repeating: 0, count: EchoCut.size)

    private var far = Line()
    private var near = Line()
    /// Where the next frame of the microphone starts.
    private var nearNext = 0

    /// Per frequency: the Mac's sound of the frame before, and what rings on from the frames before that.
    private var lastDirect = [Float](repeating: 0, count: EchoCut.bins)
    private var ringing = [Float](repeating: 0, count: EchoCut.bins)
    private var lastGain = [Float](repeating: 1, count: EchoCut.bins)
    private var gains = [Float](repeating: 1, count: EchoCut.bins)
    private var tail = [Float](repeating: 0, count: EchoCut.hop)

    /// Running sums per frequency, fading: frames, direct, ringing, heard, and their products.
    private var sums = [Double](repeating: 0, count: EchoCut.bins * 9)
    private var fresh = [Bool](repeating: false, count: EchoCut.bins)
    private var forDirect = [Float](repeating: 0, count: EchoCut.bins)
    private var forRinging = [Float](repeating: 0, count: EchoCut.bins)
    /// What a plain average says (too much rather than too little): what is gone by while little has been seen.
    private var roughly = [Float](repeating: 0, count: EchoCut.bins)
    private var trust = [Float](repeating: 0, count: EchoCut.bins)
    private var known = [Bool](repeating: false, count: EchoCut.bins)
    /// For the frequencies nothing is known about yet: well above what is known of the others.
    private var fill: Float?
    /// Everything arrives this much louder than learned (the volume was turned, the lid moved): found within a
    /// few frames from sounds that have the Mac's shape and not its expected size.
    private(set) var scale: Float = 1
    private var sizesHeard = [Float](repeating: 0, count: 24)
    private var sizesWanted = [Float](repeating: 0, count: 24)
    private var sizeCount = 0
    /// How much of the last few frames was the Mac's.
    private var shares = [Float](repeating: 0, count: 5)
    private var expected = [Float](repeating: 0, count: EchoCut.bins)
    private var heardNow = [Float](repeating: 0, count: EchoCut.bins)
    /// The delay, in blocks.
    private(set) var lag = 8
    private var candidate = Int.min
    private var votes = 0
    /// How often the two sounds fitted each other clearly at the delay in use. Three times: it has proved itself.
    private var confirmed = 0
    /// A fit this good is the Mac's sound in the microphone and nothing much else. While somebody talks over it
    /// the two fit each other nowhere (0.3 to 0.5 on made-up talk, against 0.9 without the voice).
    static let clear: Float = 0.6
    private var count = 0

    init() {
        forward = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(Self.size), .FORWARD)!
        inverse = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(Self.size), .INVERSE)!
        // The sine window: its square, a hop apart, adds up to one.
        for index in 0..<Self.size { window[index] = sin(.pi * (Float(index) + 0.5) / Float(Self.size)) }
    }

    deinit {
        vDSP_DFT_DestroySetup(forward)
        vDSP_DFT_DestroySetup(inverse)
    }

    /// How long after the Mac plays a sound the microphone hears it, as far as found out.
    var lagSeconds: Double { Double(lag * Self.block) / Self.rate }
    /// At how many frequencies it is known how much arrives.
    var learned: Int { known.reduce(0) { $0 + ($1 ? 1 : 0) } }

    var memory: Memory {
        get { Memory(direct: forDirect, ringing: forRinging, known: known, lag: lag) }
        set {
            guard newValue.direct.count == Self.bins, newValue.ringing.count == Self.bins, newValue.known.count == Self.bins else { return }
            forDirect = newValue.direct
            forRinging = newValue.ringing
            known = newValue.known
            lag = min(Self.latest, max(Self.earliest, newValue.lag))
            // It was right last time: the first words over a video must not send it looking elsewhere.
            confirmed = newValue.known.contains(true) ? 3 : 0
            candidate = Int.min
            votes = 0
            // As good as seen: what comes now adds to it and does not start it over.
            for bin in 0..<Self.bins where known[bin] {
                trust[bin] = 1
                roughly[bin] = forDirect[bin] + forRinging[bin]
                fromBefore[bin] = true
            }
            refill()
        }
    }
    /// What is known of a frequency came from before and has not been learned again yet.
    private var fromBefore = [Bool](repeating: false, count: EchoCut.bins)

    // MARK: In

    /// What the Mac is playing. Anything the microphone side was waiting for comes out.
    func reference(_ chunk: [Float], at time: Double) -> Out {
        guard !chunk.isEmpty else { return Out() }
        _ = far.add(chunk, at: time)
        let out = work()
        // Kept as far back as an echo can come from.
        let needed = (near.began ? nearNext : far.end) - Self.latest * Self.block - Self.size
        far.drop(before: min(needed, far.end - Self.size))
        return out
    }

    /// What the microphone hears. Out comes the same sound, a frame late, with the Mac's part turned down.
    func microphone(_ chunk: [Float], at time: Double) -> Out {
        guard !chunk.isEmpty else { return Out() }
        if near.add(chunk, at: time) {
            nearNext = near.first
            tail = [Float](repeating: 0, count: Self.hop)
            lastGain = [Float](repeating: 1, count: Self.bins)
            lastDirect = [Float](repeating: 0, count: Self.bins)
            ringing = [Float](repeating: 0, count: Self.bins)
        }
        return work()
    }

    private func work() -> Out {
        var out = Out()
        while near.end >= nearNext + Self.size {
            // The Mac's sound for this moment has to be there first — unless it is plainly not coming.
            let ready = !far.began || far.end >= nearNext - lag * Self.block + Self.size
            let waited = near.end >= nearNext + 8 * Self.hop + Self.size
            guard ready || waited else { break }
            if out.samples.isEmpty { out.time = Double(nearNext) / Self.rate }
            out.frames.append(process(into: &out.samples))
            nearNext += Self.hop
        }
        near.drop(before: nearNext)
        return out
    }

    // MARK: One frame

    private func process(into samples: inout [Float]) -> Frame {
        // The Mac's sound of that much earlier, if it is there.
        let from = nearNext - lag * Self.block - far.first
        let has = far.began && from >= 0 && from + Self.size <= far.samples.count
        if has {
            analyse(far.samples, from: from)
            swap(&real, &otherReal)
            swap(&imaginary, &otherImaginary)
        }
        analyse(near.samples, from: nearNext - near.first)
        var raw: Float = 0, mac: Float = 0, kept: Float = 0, playing: Float = 0
        let fill = fill, fade = 1 - 1 / memoryFrames, scale = scale
        sums.withUnsafeMutableBufferPointer { sums in
            for bin in 0..<Self.bins {
                let heard = (real[bin] * real[bin] + imaginary[bin] * imaginary[bin]) * Self.norm
                let direct = has ? (otherReal[bin] * otherReal[bin] + otherImaginary[bin] * otherImaginary[bin]) * Self.norm : 0
                let ring = decay * (lastDirect[bin] + ringing[bin])
                lastDirect[bin] = direct
                ringing[bin] = ring
                let there = direct + ring
                var echo: Float = 0
                if there > quiet {
                    // Learn: how the microphone's power goes with the Mac's.
                    let s = sums.baseAddress! + bin * 9
                    let d = Double(direct), r = Double(ring), y = Double(heard)
                    s[0] = s[0] * fade + 1
                    s[1] = s[1] * fade + d
                    s[2] = s[2] * fade + r
                    s[3] = s[3] * fade + y
                    s[4] = s[4] * fade + d * d
                    s[5] = s[5] * fade + d * r
                    s[6] = s[6] * fade + r * r
                    s[7] = s[7] * fade + d * y
                    s[8] = s[8] * fade + r * y
                    fresh[bin] = true
                    if known[bin] {
                        let sure = trust[bin]
                        echo = scale * (sure * (forDirect[bin] * direct + forRinging[bin] * ring) + (1 - sure) * roughly[bin] * there)
                    } else if let fill {
                        echo = scale * fill * there
                    } else {
                        echo = .infinity
                    }
                }
                expected[bin] = echo
                heardNow[bin] = heard
                let wanted = max(floorGain, 1 - over * echo / max(heard, 1e-20))
                // Down at once, up again over a few frames.
                let gain = wanted < lastGain[bin] ? wanted : 0.5 * (wanted + lastGain[bin])
                lastGain[bin] = gain
                gains[bin] = gain.squareRoot()
                if Self.voice.contains(bin) {
                    raw += heard
                    mac += min(heard, fair * echo)
                    kept += gain * heard
                    playing += there
                }
            }
        }
        if playing > 1e-7 { size(raw) }
        // A frame that is the Mac's all over goes down as a whole, further than frequency by frequency: over a
        // hundred frequencies together say more surely whose sound it is than each one for itself. A frame with
        // a voice in it, or just after one, is left to the frequencies.
        let share = playing > 1e-7 && raw > 1e-9 ? mac / raw : 0
        shares[count % shares.count] = share
        let lately = shares.reduce(0, +) / Float(shares.count)
        let depth = min(1, max(0, (min(share, lately) - allOver.lowerBound) / (allOver.upperBound - allOver.lowerBound)))
        if depth > 0 {
            let extra = powf(deepest, depth), factor = extra.squareRoot()
            for bin in 0..<Self.bins { gains[bin] *= factor }
            kept *= extra
        }
        synthesise(into: &samples)
        count += 1
        if count % 4 == 0 { learn() }
        if count % 16 == 0 { align() }
        return Frame(raw: raw, mac: mac, kept: kept, playing: playing > 1e-7)
    }

    private func analyse(_ samples: [Float], from offset: Int) {
        samples.withUnsafeBufferPointer { source in
            vDSP_vmul(source.baseAddress! + offset, 1, window, 1, &windowed, 1, vDSP_Length(Self.size))
        }
        vDSP_DFT_Execute(forward, windowed, zeros, &real, &imaginary)
    }

    private func synthesise(into samples: inout [Float]) {
        for bin in 0..<Self.bins {
            real[bin] *= gains[bin]
            imaginary[bin] *= gains[bin]
        }
        for bin in Self.bins..<Self.size {
            real[bin] *= gains[Self.size - bin]
            imaginary[bin] *= gains[Self.size - bin]
        }
        vDSP_DFT_Execute(inverse, real, imaginary, &windowed, &zeros)
        var scale = 1 / Float(Self.size)
        vDSP_vsmul(windowed, 1, &scale, &windowed, 1, vDSP_Length(Self.size))
        vDSP_vmul(windowed, 1, window, 1, &windowed, 1, vDSP_Length(Self.size))
        for index in 0..<Self.hop { samples.append(tail[index] + windowed[index]) }
        for index in 0..<Self.hop { tail[index] = windowed[Self.hop + index] }
        vDSP_vclr(&zeros, 1, vDSP_Length(Self.size))
    }

    static func slot(_ index: Int, _ size: Int) -> Int { ((index % size) + size) % size }
    static func floorDivide(_ a: Int, _ b: Int) -> Int { a >= 0 ? a / b : -((-a + b - 1) / b) }

    // MARK: Learning

    /// Is all of it louder or quieter than expected? Only a sound with the Mac's shape says so: a voice in the room
    /// has its own.
    private func size(_ raw: Float) {
        var wanted: Float = 0, alike: Float = 0, heard: Float = 0
        for bin in Self.voice {
            let echo = expected[bin]
            guard echo.isFinite, known[bin] else { continue }
            wanted += echo
            heard += heardNow[bin]
            alike += (echo * heardNow[bin]).squareRoot()
        }
        guard wanted > 1e-9, heard > 1e-9, heard > 0.5 * raw else { return }
        guard alike / (wanted * heard).squareRoot() >= sameShape else { return }
        sizesHeard[sizeCount % sizesHeard.count] = heard
        sizesWanted[sizeCount % sizesWanted.count] = wanted / scale
        sizeCount += 1
        guard sizeCount >= 6 else { return }
        let found = sizesHeard.reduce(0, +) / max(sizesWanted.reduce(0, +), 1e-20)
        // About right is right: what was learned is not second-guessed for a few per cent.
        scale = found > 0.6 && found < 1.6 ? 1 : min(16, max(0.1, found))
    }

    /// From the running sums: how much of the Mac's sound, and of its ringing, arrives at each frequency.
    private func learn() {
        var changed = false
        for bin in 0..<Self.bins where fresh[bin] {
            fresh[bin] = false
            let s = bin * 9, n = sums[s]
            guard n >= (fromBefore[bin] ? 40 : 8) else { continue }
            fromBefore[bin] = false
            let d = sums[s + 1] / n, r = sums[s + 2] / n, y = sums[s + 3] / n
            let dd = sums[s + 4] / n - d * d, dr = sums[s + 5] / n - d * r, rr = sums[s + 6] / n - r * r
            let dy = sums[s + 7] / n - d * y, ry = sums[s + 8] / n - r * y
            var a = 0.0, b = 0.0
            let det = dd * rr - dr * dr
            if dd > 0, rr > 0, det > 0.02 * dd * rr {
                a = (dy * rr - ry * dr) / det
                b = (ry * dd - dy * dr) / det
                if a < 0 {
                    a = 0
                    b = max(0, ry / rr)
                } else if b < 0 {
                    b = 0
                    a = max(0, dy / dd)
                }
            } else if dd + 2 * dr + rr > 0 {
                // The two move as one: one figure for both.
                a = max(0, (dy + ry) / (dd + 2 * dr + rr))
                b = a
            }
            forDirect[bin] = Float(a)
            forRinging[bin] = Float(b)
            roughly[bin] = Float(y / max(d + r, 1e-30))
            // The slope is believed once enough has gone by; until then the plain average, which errs on the
            // side of taking too much out.
            let sure = Float(min(1, max(0, (n - 8) / 32)))
            trust[bin] = sure
            known[bin] = true
            changed = true
        }
        if changed { refill() }
    }

    private func refill() {
        var values: [Float] = []
        for bin in Self.voice where known[bin] { values.append(max(roughly[bin], forDirect[bin] + forRinging[bin])) }
        guard values.count >= 16 else { return fill = nil }
        values.sort()
        fill = 4 * values[values.count / 2]
    }

    /// Finds the delay: where the microphone's loudness jumps the way the Mac's did.
    private func align() {
        guard far.began, far.measured != Int.min, near.measured != Int.min else { return }
        // A jump is looked for over three blocks, in loudness averaged over four: a voice comes in pulses, one
        // every two blocks or so, and block by block every pulse would be a jump — the two sounds would then fit
        // each other just as well one pulse to the side as where they belong.
        let reach = 3, wide = 4
        let back = reach + wide - 1
        let end = min(near.measured, far.measured + Self.earliest)
        // Two seconds to go by, or what there is of them from half a second on.
        var width = 512
        while width > 128, near.loudness(end - width + 1 - back) == nil || far.loudness(end - width + 1 - Self.latest - back) == nil { width -= 64 }
        func jumps(_ line: Line, from: Int, count: Int) -> (values: [Float], active: Int)? {
            var each = [Float](repeating: 0, count: count + back)
            for step in 0..<each.count {
                guard let value = line.loudness(from - back + step) else { return nil }
                each[step] = value
            }
            var loud = [Float](repeating: 0, count: count + reach)
            var top: Float = 0
            for step in 0..<loud.count {
                var sum: Float = 0
                for index in 0..<wide { sum += each[step + index] }
                loud[step] = sum / Float(wide)
                top = max(top, loud[step])
            }
            guard top > 0 else { return nil }
            // No further down than 25 dB below the loudest: a pause is a pause, however deep.
            let least = max(top * 0.003, 1e-14)
            var active = 0
            var out = [Float](repeating: 0, count: count)
            for step in 0..<count {
                let now = log10(max(loud[step + reach], least)), was = log10(max(loud[step], least))
                out[step] = max(0, now - was)
                if loud[step + reach] > least { active += 1 }
            }
            return (out, active)
        }
        guard let mine = jumps(near, from: end - width + 1, count: width) else { return }
        let stretch = width + Self.latest - Self.earliest
        guard let theirs = jumps(far, from: end - width + 1 - Self.latest, count: stretch), theirs.active >= stretch / 8 else { return }
        var mineSquare: Float = 0
        vDSP_svesq(mine.values, 1, &mineSquare, vDSP_Length(width))
        guard mineSquare > 1e-6 else { return }
        // How well the two fit, for every delay.
        var fit = [Float](repeating: 0, count: Self.latest - Self.earliest + 1)
        theirs.values.withUnsafeBufferPointer { far in
            for shift in Self.earliest...Self.latest {
                // The Mac's jumps `shift` blocks before the microphone's.
                let start = Self.latest - shift
                var cross: Float = 0, square: Float = 0
                vDSP_dotpr(mine.values, 1, far.baseAddress! + start, 1, &cross, vDSP_Length(width))
                vDSP_svesq(far.baseAddress! + start, 1, &square, vDSP_Length(width))
                guard square > 1e-6 else { continue }
                fit[shift - Self.earliest] = cross / (mineSquare * square).squareRoot()
            }
        }
        guard let top = fit.max(), top > 0.25 else { return }
        // Music with a beat fits itself a beat later just as well. So: where the delay is now, if that still
        // fits about as well as anything; otherwise the shortest delay that does — sound does not take the long
        // way round to a microphone a hand's breadth away.
        func peak(_ shift: Int) -> Bool {
            let at = shift - Self.earliest, value = fit[at]
            return value >= 0.92 * top && (at == 0 || fit[at - 1] <= value) && (at == fit.count - 1 || fit[at + 1] < value)
        }
        var best = Int.min
        var near: Float = 0
        for shift in max(Self.earliest, lag - 1)...min(Self.latest, lag + 1) where fit[shift - Self.earliest] >= 0.92 * top && fit[shift - Self.earliest] > near {
            near = fit[shift - Self.earliest]
            best = shift
        }
        if best == Int.min {
            for shift in Self.earliest...Self.latest where peak(shift) && (best == Int.min || abs(shift) < abs(best)) { best = shift }
        }
        guard best != Int.min else { return }
        if best == lag {
            if top >= Self.clear { confirmed = min(3, confirmed + 1) }
            candidate = Int.min
            votes = 0
            return
        }
        // A delay that has proved itself is only left for one that fits as clearly, several times running. While
        // somebody talks over the Mac's sound the best of a bad lot is somewhere else every time, and going there
        // would throw away what was learned just when it is needed.
        let settled = confirmed >= 3
        if settled, top < Self.clear {
            candidate = Int.min
            votes = 0
            return
        }
        if candidate != Int.min, abs(best - candidate) <= 1 { votes += 1 } else { votes = 1 }
        candidate = best
        let off = abs(best - lag)
        guard votes >= (off == 1 ? 4 : settled ? 6 : 2) else { return }
        if off >= 4 {
            // What was learned at the wrong delay is about another sound.
            sums = [Double](repeating: 0, count: Self.bins * 9)
            known = [Bool](repeating: false, count: Self.bins)
            trust = [Float](repeating: 0, count: Self.bins)
            fill = nil
            fromBefore = [Bool](repeating: false, count: Self.bins)
            confirmed = 0
        }
        lag = best
        candidate = Int.min
        votes = 0
    }
}
