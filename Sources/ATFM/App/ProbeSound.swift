import Accelerate
import Foundation

/// The live bar's ears, checked on made-up sound: a "video" that talks, the way from the speakers to the
/// microphone, a voice in the room. Nothing is played and nothing is listened to — the sounds are numbers, and
/// they go through the code a real microphone and the Mac's real output go through: down to 16 kHz
/// (`ToSixteen`), the Mac's own sound taken out (`EchoCut`), utterances cut out of what is left (`VoiceSense`,
/// `VoiceTurns`), and how much of each was the Mac's (`MacShare`).
enum ProbeSound {
    static let rate = 48_000.0

    struct Dice {
        var state: UInt64
        init(_ seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 &+ 0x1234_5678 }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func unit() -> Double { Double(next() >> 11) / Double(1 << 53) }
        mutating func between(_ a: Double, _ b: Double) -> Double { a + (b - a) * unit() }
        mutating func bell() -> Double { (-2 * log(max(1e-12, unit()))).squareRoot() * cos(2 * .pi * unit()) }
    }

    static func loudness(_ x: ArraySlice<Float>) -> Float {
        guard !x.isEmpty else { return 0 }
        var sum: Float = 0
        x.withUnsafeBufferPointer { vDSP_measqv($0.baseAddress!, 1, &sum, vDSP_Length($0.count)) }
        return sum.squareRoot()
    }

    static func scaled(_ x: [Float], to level: Float, over stretch: Range<Int>? = nil) -> [Float] {
        let now = loudness(stretch.map { x[$0] } ?? x[...])
        guard now > 0 else { return x }
        var factor = level / now
        var out = [Float](repeating: 0, count: x.count)
        vDSP_vsmul(x, 1, &factor, &out, 1, vDSP_Length(x.count))
        return out
    }

    static func plus(_ a: [Float], _ b: [Float]) -> [Float] {
        var out = [Float](repeating: 0, count: min(a.count, b.count))
        vDSP_vadd(a, 1, b, 1, &out, 1, vDSP_Length(out.count))
        return out
    }

    /// Something like talk: syllables with a pitch and a few resonances, short gaps, now and then a hiss.
    static func talk(seed: UInt64, seconds: Double, pitch: ClosedRange<Double>, from: Double = 0.2, to: Double? = nil, rate: Double = rate) -> [Float] {
        var dice = Dice(seed)
        var out = [Float](repeating: 0, count: Int(seconds * rate))
        var t = from
        let end = (to ?? seconds) - 0.35
        while t < end {
            let length = dice.between(0.12, 0.32)
            let first = Int(t * rate), count = Int(length * rate)
            if dice.unit() < 0.82 {
                let startPitch = dice.between(pitch.lowerBound, pitch.upperBound), endPitch = startPitch * dice.between(0.85, 1.15)
                let peaks = [dice.between(300, 900), dice.between(1000, 2300), dice.between(2500, 3400)]
                // How strong each harmonic is, from where the mouth resonates.
                var weights: [Float] = []
                var harmonic = 1.0
                while harmonic * startPitch < 4000 {
                    let frequency = harmonic * startPitch
                    var weight = 0.02
                    for peak in peaks { weight += exp(-pow((frequency - peak) / 180, 2)) }
                    weights.append(Float(weight / (1 + frequency / 1500)))
                    harmonic += 1
                }
                var phase = 0.0
                for i in 0..<count where first + i < out.count {
                    let x = Double(i) / Double(count)
                    phase += 2 * .pi * (startPitch + (endPitch - startPitch) * x) / rate
                    var sum: Float = 0
                    for (index, weight) in weights.enumerated() { sum += weight * Float(sin(Double(index + 1) * phase)) }
                    out[first + i] += sum * Float(pow(sin(.pi * x), 0.6))
                }
            } else {
                var last = 0.0
                for i in 0..<count where first + i < out.count {
                    let r = dice.bell()
                    out[first + i] += Float((r - 0.9 * last) * 0.25 * sin(.pi * Double(i) / Double(count)))
                    last = r
                }
            }
            t += length + dice.between(0.03, 0.18)
        }
        return out
    }

    static func hiss(seed: UInt64, count: Int, level: Float) -> [Float] {
        var dice = Dice(seed)
        return (0..<count).map { _ in Float(dice.bell()) * level }
    }

    static func tone(_ frequency: Double, seconds: Double, rate: Double, level: Float = 0.25) -> [Float] {
        (0..<Int(seconds * rate)).map { level * Float(sin(2 * .pi * frequency * Double($0) / rate)) }
    }

    /// From the Mac's speakers to its microphone: the short way, then a few walls.
    static func room(_ x: [Float], delay: Double, seed: UInt64, rate: Double = rate) -> [Float] {
        var dice = Dice(seed)
        var out = [Float](repeating: 0, count: x.count)
        var ways: [(shift: Int, gain: Float)] = [(Int(delay * rate), 1)]
        for wall in 1...10 {
            let later = dice.between(0.002, 0.012) * Double(wall)
            ways.append((Int((delay + later) * rate), Float(dice.between(-0.45, 0.45) * pow(0.78, Double(wall)))))
        }
        x.withUnsafeBufferPointer { sound in
            out.withUnsafeMutableBufferPointer { target in
                for way in ways where way.shift < x.count {
                    var gain = way.gain
                    vDSP_vsma(sound.baseAddress!, 1, &gain, target.baseAddress! + way.shift, 1, target.baseAddress! + way.shift, 1, vDSP_Length(x.count - way.shift))
                }
            }
        }
        return out
    }

    struct Utterance {
        /// When it was handed over, in seconds from the start of the sound.
        var at: Double
        /// How much of it was the Mac's own sound. Nil where that is not told apart.
        var share: Float?
    }

    struct Heard {
        var said: [Utterance] = []
        var began = 0
        var dropped = 0
        /// Over the stretch that was asked about: what the microphone took in, the Mac's part of it, what was let through.
        var raw: Float = 0
        var mac: Float = 0
        var kept: Float = 0
        var delay = 0.0
        var learned = 0
        var memory: EchoCut.Memory?

        var keptDB: Float { 10 * log10(max(kept, 1e-20) / max(raw, 1e-20)) }
        var share: Float { raw > 0 ? mac / raw : 0 }
    }

    /// What the microphone side does with sound, without a microphone. The transcriber is made up as well: it
    /// writes "들린 말" for anything that is taken for speech.
    ///
    /// With `separate`, both sounds go down to 16 kHz and the Mac's is taken out before anything else looks at
    /// the microphone's; without, the microphone's sound goes on as it is.
    static func hear(mac: [Float]?, mic: [Float], rate: Double = rate, separate: Bool = true, remembered: EchoCut.Memory? = nil, measure: ClosedRange<Double> = 0...1000) -> Heard {
        var heard = Heard()
        var turns = VoiceTurns()
        var sense = VoiceSense()
        var share = MacShare()
        let base = 500.0

        func take(_ samples: UnsafePointer<Float>, count: Int, rate: Double, at time: Double, whose: (raw: Float, mac: Float)?) {
            var mean: Float = 0
            vDSP_measqv(samples, 1, &mean, vDSP_Length(count))
            let decibels: Float = mean > 0 ? 10 * log10(mean) : -160
            let seconds = Double(count) / rate
            if let whose { share.add(raw: whose.raw, mac: whose.mac, loud: decibels > turns.threshold - 4) }
            var voiced = 0.0
            if decibels > turns.threshold - 10 {
                voiced = sense.voiced(samples, count: count, rate: rate, floor: turns.threshold - 6)
            } else {
                sense.reset()
            }
            var commands = turns.level(decibels, seconds: seconds, voiced: voiced)
            if commands.contains(.begin) {
                heard.began += 1
                if whose != nil { share.begin() } else { share.reset() }
                commands += turns.heard("들린 말", final: false)
            }
            if commands.contains(.finalize) { commands += turns.heard("들린 말", final: true) }
            for command in commands {
                switch command {
                case .say: heard.said.append(Utterance(at: time - base, share: share.end()))
                case .drop:
                    _ = share.end()
                    heard.dropped += 1
                default: break
                }
            }
        }

        guard separate, var micDown = ToSixteen(from: rate), var macDown = ToSixteen(from: rate) else {
            var at = 0
            mic.withUnsafeBufferPointer { sound in
                while at < sound.count {
                    let count = min(2048, sound.count - at)
                    take(sound.baseAddress! + at, count: count, rate: rate, at: base + Double(at) / rate, whose: nil)
                    at += count
                }
            }
            return heard
        }
        let cut = EchoCut()
        if let remembered { cut.memory = remembered }
        var cleaned: [Float] = [], frames: [EchoCut.Frame] = []
        var cleanedAt = 0.0

        func absorb(_ out: EchoCut.Out) {
            guard !out.samples.isEmpty else { return }
            if cleaned.isEmpty { cleanedAt = out.time }
            cleaned.append(contentsOf: out.samples)
            frames.append(contentsOf: out.frames)
            let size = 4 * EchoCut.hop
            while cleaned.count >= size {
                var raw: Float = 0, mac: Float = 0
                for (index, frame) in frames.prefix(4).enumerated() {
                    raw += frame.raw
                    mac += frame.mac
                    let time = cleanedAt + Double(index * EchoCut.hop) / EchoCut.rate - base
                    if measure.contains(time) {
                        heard.raw += frame.raw
                        heard.mac += frame.mac
                        heard.kept += frame.kept
                    }
                }
                cleaned.withUnsafeBufferPointer { take($0.baseAddress!, count: size, rate: EchoCut.rate, at: cleanedAt, whose: (raw, mac)) }
                cleaned.removeFirst(size)
                frames.removeFirst(min(4, frames.count))
                cleanedAt += Double(size) / EchoCut.rate
            }
        }

        let micStep = 2048, macStep = Int(0.04 * rate)
        var micAt = 0, macAt = 0
        while micAt < mic.count {
            let until = micAt + micStep
            if let mac {
                while macAt < min(mac.count, until + macStep) {
                    let count = min(macStep, mac.count - macAt)
                    let at = macDown.nextAt
                    let low = mac.withUnsafeBufferPointer { macDown.take($0.baseAddress! + macAt, count: count) }
                    if !low.isEmpty { absorb(cut.reference(low, at: base + at / rate)) }
                    macAt += count
                }
            }
            let count = min(micStep, mic.count - micAt)
            let at = micDown.nextAt
            let low = mic.withUnsafeBufferPointer { micDown.take($0.baseAddress! + micAt, count: count) }
            if !low.isEmpty { absorb(cut.microphone(low, at: base + at / rate)) }
            micAt += count
        }
        heard.delay = cut.lagSeconds
        heard.learned = cut.learned
        heard.memory = cut.memory
        return heard
    }

    static func run(_ check: (String, Bool, String) -> Void) {
        print("live probe: 16 kHz로 낮추기")
        do {
            func low(_ sound: [Float], from: Double, pieces: Int = 4096) -> [Float] {
                guard var down = ToSixteen(from: from) else { return [] }
                var out: [Float] = [], at = 0
                sound.withUnsafeBufferPointer { all in
                    while at < all.count {
                        let count = min(pieces, all.count - at)
                        out += down.take(all.baseAddress! + at, count: count)
                        at += count
                    }
                }
                return out
            }
            func decibels(_ sound: [Float]) -> Float { 20 * log10(max(loudness(sound.dropFirst(800).dropLast(100)), 1e-9) / (0.25 / Float(2).squareRoot())) }
            let speech = low(tone(1000, seconds: 1, rate: 48_000), from: 48_000)
            let high = low(tone(10_000, seconds: 1, rate: 48_000), from: 48_000)
            let other = low(tone(1000, seconds: 1, rate: 44_100), from: 44_100)
            check("48 kHz의 1 kHz 소리는 16 kHz에서도 그 크기", abs(decibels(speech)) < 0.3 && abs(speech.count - 16_000) < 40, "\(decibels(speech)) dB, \(speech.count)개")
            check("16 kHz가 담지 못하는 10 kHz 소리는 사라짐", decibels(high) < -40, "\(decibels(high)) dB")
            check("44.1 kHz에서도 같음", abs(decibels(other)) < 0.3 && abs(other.count - 16_000) < 40, "\(decibels(other)) dB, \(other.count)개")
            let voice = talk(seed: 3, seconds: 1, pitch: 120...160)
            let whole = low(voice, from: 48_000, pieces: 48_000), bits = low(voice, from: 48_000, pieces: 7), odd = low(voice, from: 48_000, pieces: 2048)
            check("어떻게 잘라서 주어도 같은 결과", whole == bits && whole == odd && !whole.isEmpty, "\(whole.count) \(bits.count) \(odd.count)")
            // A click has to come out where it went in.
            var click = [Float](repeating: 0, count: 48_000)
            click[24_000] = 1
            guard var down = ToSixteen(from: 48_000) else { return check("자리를 지킴", false, "") }
            let first = down.nextAt
            let out = click.withUnsafeBufferPointer { down.take($0.baseAddress!, count: $0.count) }
            let peak = out.indices.max { abs(out[$0]) < abs(out[$1]) } ?? 0
            let place = first + Double(peak) * 3
            check("나온 샘플이 들어간 소리의 어디인지 정확히 앎", abs(place - 24_000) <= 1.5, "\(place)")
            check("16 kHz보다 낮은 소리는 맡지 않음", ToSixteen(from: 8000) == nil && ToSixteen(from: 16_000) != nil, "")
        }

        print("live probe: 맥 소리와 내 목소리 가리기 (만든 소리)")
        do {
            // A video talks for nine seconds; then a second and a half in which whatever was begun can end.
            let seconds = 10.5, count = Int(seconds * rate)
            let video = scaled(talk(seed: 11, seconds: seconds, pitch: 95...150, to: 9), to: 0.08, over: 0..<Int(9 * rate))
            let noise = hiss(seed: 12, count: count, level: 0.0006)
            // The speakers are right next to the microphone: what arrives is about as loud as it was played.
            let echo = scaled(room(video, delay: 0.045, seed: 13), to: 0.05, over: 0..<Int(9 * rate))
            let stretch = Int(5.2 * rate)..<Int(7.4 * rate)
            let words = talk(seed: 14, seconds: seconds, pitch: 170...240, from: 5, to: 7.8)
            let voice = scaled(words, to: 0.1, over: stretch)

            let plain = hear(mac: nil, mic: plus(echo, noise), separate: false)
            check("가려 듣지 않으면 영상의 말이 사람 말로 들림", !plain.said.isEmpty, "시작 \(plain.began) · 넘김 \(plain.said.count) · 버림 \(plain.dropped)")

            let alone = hear(mac: video, mic: plus(echo, noise), measure: 3...8.6)
            let own = alone.said.filter { ($0.share ?? 0) >= LiveTalk.macsOwn }.count
            let unsure = alone.said.filter { ($0.share ?? 0) < LiveTalk.macsOwn && ($0.share ?? 0) >= LiveTalk.macsLikely }.count
            check("스피커에서 마이크까지 걸리는 시간을 찾음", abs(alone.delay - 0.045) < 0.009, "\(Int(alone.delay * 1000)) ms")
            check("영상 소리만 날 때: 크게 덜어 냄", alone.keptDB < -12, String(format: "%.1f dB", alone.keptDB))
            check("…남은 것이 말로 잡혀도 내 말로 치지 않음", alone.said.allSatisfy { ($0.share ?? 0) >= LiveTalk.macsLikely },
                  alone.said.map { String(format: "%.1fs %.2f", $0.at, $0.share ?? -1) }.joined(separator: ", "))
            print(String(format: "       영상만: %.1f dB로 줄임 · 맥 소리의 몫 %.2f · 말로 잡힌 것 %d개(맥의 것 %d · 애매한 것 %d) · 찾은 지연 %d ms · 익힌 주파수 %d/%d",
                         alone.keptDB, alone.share, alone.said.count, own, unsure, Int(alone.delay * 1000), alone.learned, EchoCut.bins))

            let over = hear(mac: video, mic: plus(plus(echo, noise), voice), measure: 5.2...7.4)
            let mine = over.said.filter { $0.at > 5.2 && $0.at < 9.5 }
            check("영상 위에 말하면: 내 말이 들림", mine.count == 1 && over.said.count == 1, over.said.map { String(format: "%.1fs %.2f", $0.at, $0.share ?? -1) }.joined(separator: ", "))
            check("…그 말은 맥의 것으로 치지 않음", mine.allSatisfy { ($0.share ?? 1) < LiveTalk.macsLikely } && !mine.isEmpty, mine.map { String(format: "%.2f", $0.share ?? -1) }.joined(separator: ", "))
            check("…목소리는 깎이지 않음", over.keptDB > -4, String(format: "%.1f dB", over.keptDB))
            print(String(format: "       영상 + 내 말(영상보다 6 dB 큼): 말하는 동안 %.1f dB · 맥 소리의 몫 %.2f · 그 말의 몫 %@", over.keptDB, over.share,
                         mine.map { String(format: "%.2f", $0.share ?? -1) }.joined(separator: ", ")))

            let quietVoice = scaled(words, to: 0.05, over: stretch)
            let level = hear(mac: video, mic: plus(plus(echo, noise), quietVoice), measure: 5.2...7.4)
            let soft = level.said.filter { $0.at > 5.2 && $0.at < 9.5 }
            check("영상만큼만 크게 말해도 맥의 것으로 버리지 않음", soft.count == 1 && soft.allSatisfy { ($0.share ?? 1) < LiveTalk.macsOwn },
                  level.said.map { String(format: "%.1fs %.2f", $0.at, $0.share ?? -1) }.joined(separator: ", "))
            print("       영상 + 내 말(영상과 같은 크기): 그 말의 몫 " + soft.map { String(format: "%.2f", $0.share ?? -1) }.joined(separator: ", "))

            let silent = hear(mac: [Float](repeating: 0, count: count), mic: plus(noise, voice), measure: 5.2...7.4)
            check("…영상이 이어져도 말이 끝난 것을 조용한 방에서만큼 빨리 앎", mine.count == 1 && silent.said.count == 1 && abs((mine.first?.at ?? 0) - (silent.said.first?.at ?? 99)) < 0.2,
                  "\(mine.first?.at ?? -1) / \(silent.said.first?.at ?? -1)")
            check("맥이 조용하면: 내 말 그대로", silent.said.count == 1 && silent.said.allSatisfy { ($0.share ?? 1) < 0.05 } && abs(silent.keptDB) < 0.5,
                  silent.said.map { String(format: "%.2f", $0.share ?? -1) }.joined(separator: ", ") + String(format: " %.2f dB", silent.keptDB))

            let again = hear(mac: video, mic: plus(echo, noise), remembered: alone.memory, measure: 0.3...1.5)
            check("한 번 익힌 길은 다음에 처음부터 덜어 냄", again.keptDB < -12 && again.said.allSatisfy { ($0.share ?? 0) >= LiveTalk.macsLikely },
                  String(format: "%.1f dB, ", again.keptDB) + again.said.map { String(format: "%.2f", $0.share ?? -1) }.joined(separator: ", "))
            print(String(format: "       익힌 뒤 다시: 첫 1초 %.1f dB · 말로 잡힌 것 %d개", again.keptDB, again.said.count))
        }

        print("live probe: 한 마디에서 맥 소리의 몫")
        do {
            var share = MacShare()
            check("시작한 말이 없으면 몫도 없음", share.end() == nil, "")
            share.add(raw: 1, mac: 0.9, loud: false)
            share.add(raw: 1, mac: 0.1, loud: true)
            share.begin()
            share.add(raw: 3, mac: 0.3, loud: true)
            // The pause after the words: the video goes on, the voice does not.
            for _ in 0..<12 { share.add(raw: 1, mac: 0.9, loud: false) }
            let part = share.end() ?? -1
            check("말소리만큼 큰 동안만 셈 (말 뒤의 쉼 · 시작 전의 조용함은 빼고, 알아채기 직전은 넣고)", abs(part - 0.1) < 0.001, "\(part)")
            share.begin()
            share.add(raw: 2, mac: 5, loud: true)
            check("몫은 1을 넘지 않음", share.end() == 1, "")
        }
    }
}
