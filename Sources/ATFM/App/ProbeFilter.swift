import AVFAudio
import CoreAudio
import Foundation

extension Probe {
    /// ATFM_PROBE_FILTER: the sound filter checked on numbers alone. Made-up signals go through the effect
    /// chain in memory, the same way the audio callback feeds it; no tap is created, no device is opened and
    /// nothing is played.
    static func probeFilter(_ mode: String) {
        if mode == "plan" { return probeFilterPlan() }
        if mode == "panel" { return MainActor.assumeIsolated { probeFilterPanel() } }
        let rate = 48000.0
        func make(_ change: (inout SoundFilterSettings) -> Void) -> SoundFilterSettings {
            var s = SoundFilterSettings()
            change(&s)
            return s
        }
        func sine(_ frequency: Double, _ amplitude: Float, _ frame: Int) -> Float {
            amplitude * Float(sin(2 * Double.pi * frequency * Double(frame) / rate))
        }
        func rms(_ x: [Float], _ from: Double, _ to: Double) -> Double {
            let a = max(0, Int(from * rate)), b = min(x.count, Int(to * rate))
            guard b > a else { return 0 }
            var sum = 0.0
            for i in a..<b { sum += Double(x[i]) * Double(x[i]) }
            return (sum / Double(b - a)).squareRoot()
        }
        func peak(_ x: [Float], _ from: Double = 0, _ to: Double = 1e9) -> Float {
            let a = max(0, Int(from * rate)), b = min(x.count, Int(min(to, 1e6) * rate))
            guard b > a else { return 0 }
            return x[a..<b].reduce(0) { max($0, abs($1)) }
        }
        func dB(_ ratio: Double) -> String { ratio <= 1e-9 ? "  -inf" : String(format: "%+6.1f", 20 * log10(ratio)) }
        /// Frequency from upward zero crossings.
        func frequency(_ x: [Float], _ from: Double, _ to: Double) -> Double {
            let a = max(1, Int(from * rate)), b = min(x.count, Int(to * rate))
            var first = -1.0, last = -1.0, crossings = 0
            for i in a..<b where x[i - 1] < 0 && x[i] >= 0 {
                let t = Double(i - 1) + Double(-x[i - 1]) / Double(x[i] - x[i - 1])
                if first < 0 { first = t } else { crossings += 1 }
                last = t
            }
            return crossings > 0 ? Double(crossings) * rate / (last - first) : 0
        }
        /// Stereo signal through a chain in interleaved blocks, as the IO callback would hand them over.
        func run(_ settings: SoundFilterSettings, seconds: Double, block: Int = 512, gain: Float = 1, pitched: Bool? = nil, maxFrames: Int = 4096,
                 _ signal: (Int) -> (Float, Float)) -> (l: [Float], r: [Float], chain: SoundFilterChain)? {
            let chain: SoundFilterChain
            do { chain = try SoundFilterChain(sampleRate: rate, pitched: pitched ?? settings.needsPitch, maxFrames: maxFrames) } catch {
                print("filter probe: chain FAILED \(error.localizedDescription)")
                return nil
            }
            chain.apply(settings)
            let total = Int(seconds * rate)
            var l = [Float](repeating: 0, count: total), r = [Float](repeating: 0, count: total)
            let input = UnsafeMutablePointer<Float>.allocate(capacity: block * 2)
            let output = UnsafeMutablePointer<Float>.allocate(capacity: block * 2)
            defer { input.deallocate(); output.deallocate() }
            var done = 0
            while done < total {
                let n = min(block, total - done)
                for i in 0..<n {
                    let (a, b) = signal(done + i)
                    input[i * 2] = a
                    input[i * 2 + 1] = b
                }
                var inList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(n * 8), mData: input))
                var outList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(n * 8), mData: output))
                chain.process(input: &inList, output: &outList, gain: gain)
                for i in 0..<n {
                    l[done + i] = output[i * 2]
                    r[done + i] = output[i * 2 + 1]
                }
                done += n
            }
            return (l, r, chain)
        }

        print("filter probe: presets \(SoundFilterSettings.presets.map { "\($0.name)[\($0.settings.activeLabels.joined(separator: "+"))]" }.joined(separator: " "))")
        print("filter probe: initial = \(SoundFilterSettings.initial.presetID ?? "-") · neutral default \(SoundFilterSettings().isNeutral)")

        // 1. Nothing switched on: the sound must come out exactly as it went in, with no delay.
        if let out = run(SoundFilterSettings(), seconds: 1.5, { (sine(440, 0.5, $0), sine(660, 0.5, $0)) }) {
            var worst: Float = 0
            for i in Int(0.5 * rate)..<out.l.count {
                worst = max(worst, abs(out.l[i] - sine(440, 0.5, i)), abs(out.r[i] - sine(660, 0.5, i)))
            }
            print(String(format: "filter probe: off → largest difference %.6f · fade-in first sample %.4f, at 60 ms %.3f · failures %d queued %d",
                         worst, out.l[1], out.l[Int(0.06 * rate) + 27] / sine(440, 0.5, Int(0.06 * rate) + 27), out.chain.failures, out.chain.queued))
        }
        // The same with the pitch unit in the graph: how long it holds a click back, idle and working, per engine block size.
        for maxFrames in [4096, 1024] {
            var parts: [String] = []
            for (name, settings) in [("idle", SoundFilterSettings()), ("+4", make { $0.pitchOn = true; $0.pitch = 4 })] {
                guard let out = run(settings, seconds: 2, pitched: true, maxFrames: maxFrames, { $0 == Int(rate) ? (0.8, 0.8) : (0, 0) }) else { continue }
                var best = Int(rate)
                for i in Int(rate)..<out.l.count where abs(out.l[i]) > abs(out.l[best]) { best = i }
                parts.append(String(format: "%@ %.1f ms", name, Double(best - Int(rate)) / rate * 1000))
            }
            print("filter probe: pitch unit in the graph, engine block \(maxFrames) → click arrives after \(parts.joined(separator: " · "))")
        }

        // 2. Echo: one click, and where its repeats land.
        if let out = run(make { $0.echoOn = true; $0.echoTime = 0.25; $0.echoFeedback = 50; $0.echoMix = 60 }, seconds: 2.6,
                         { $0 == Int(rate) ? (0.8, 0.8) : (0, 0) }) {
            var hits: [String] = []
            var i = Int(rate)
            while i < out.l.count, hits.count < 6 {
                if abs(out.l[i]) > 0.004 {
                    var best = i
                    for j in i..<min(out.l.count, i + 400) where abs(out.l[j]) > abs(out.l[best]) { best = j }
                    hits.append(String(format: "%.0fms %.3f", Double(best - Int(rate)) / rate * 1000, out.l[best]))
                    i = best + 2400
                } else { i += 1 }
            }
            print("filter probe: echo 0.25 s · 50 % · mix 60 → \(hits.joined(separator: " | "))")
        }

        // 3. Reverb: one click, and how long the room rings.
        var burstSeed: UInt64 = 88172645463325252
        func burst() -> Float {
            burstSeed ^= burstSeed << 13; burstSeed ^= burstSeed >> 7; burstSeed ^= burstSeed << 17
            return Float(Int64(bitPattern: burstSeed) >> 40) / Float(1 << 23) * 0.3
        }
        for room in SoundFilterSettings.Room.allCases {
            // Noise from 0.5 s to 1.5 s, then silence: the level while it plays, and how the room rings on.
            guard let out = run(make { $0.reverbOn = true; $0.reverbRoom = room; $0.reverbMix = 50 }, seconds: 5,
                                { f in f >= Int(0.5 * rate) && f < Int(1.5 * rate) ? { let v = burst(); return (v, v) }() : (0, 0) }) else { continue }
            let playing = 0.3 / 3.0.squareRoot()
            let label = room.label.padding(toLength: 6, withPad: " ", startingAt: 0)
            print("filter probe: reverb \(label) while playing \(dB(rms(out.l, 1.0, 1.5) / playing)) dB · after it stops: 0–0.2 s \(dB(rms(out.l, 1.5, 1.7) / playing)) · 0.2–0.5 s \(dB(rms(out.l, 1.7, 2) / playing)) · 0.5–1 s \(dB(rms(out.l, 2, 2.5) / playing)) · 1–2 s \(dB(rms(out.l, 2.5, 3.5) / playing)) · 2–3 s \(dB(rms(out.l, 3.5, 4.5) / playing))")
        }
        if let out = run(make { $0.reverbOn = true; $0.reverbMix = 50 }, seconds: 1.2, { $0 == Int(rate) ? (0.8, 0.8) : (0, 0) }) {
            print(String(format: "filter probe: reverb click at the moment it goes in %.3f (no delay when > 0)", peak(out.l, 1.0, 1.0002)))
        }

        // 4. Pitch: a 440 Hz tone that starts at 1.0 s.
        for semitones in [12.0, 6, 3, -6, -12] {
            guard let out = run(make { $0.pitchOn = true; $0.pitch = semitones }, seconds: 4,
                                { $0 >= Int(rate) ? (sine(440, 0.4, $0), sine(440, 0.4, $0)) : (0, 0) }) else { continue }
            var onset = Int(rate)
            while onset < out.l.count, abs(out.l[onset]) < 0.04 { onset += 1 }
            print(String(format: "filter probe: pitch %+3.0f → %.1f Hz (expected %.1f) · level %@ dB · delay %.0f ms · queued %d starved %d failures %d",
                         semitones, frequency(out.l, 2.5, 4), 440 * pow(2, semitones / 12), dB(rms(out.l, 2.5, 4) / rms((0..<out.l.count).map { sine(440, 0.4, $0) }, 2.5, 4)),
                         Double(onset - Int(rate)) / rate * 1000, out.chain.queued, out.chain.starved, out.chain.failures))
        }

        // 5–6. Tone and band filters: gain at a few frequencies.
        func response(_ settings: SoundFilterSettings, _ frequencies: [Double]) -> String {
            frequencies.map { f -> String in
                guard let out = run(settings, seconds: 1.2, { (sine(f, 0.1, $0), sine(f, 0.1, $0)) }) else { return "?" }
                return "\(Int(f)) Hz \(dB(rms(out.l, 0.7, 1.2) / (0.1 / 2.0.squareRoot())))"
            }.joined(separator: " · ")
        }
        print("filter probe: bass +12    → \(response(make { $0.toneOn = true; $0.bass = 12 }, [50, 110, 1000, 8000]))")
        print("filter probe: bass −12    → \(response(make { $0.toneOn = true; $0.bass = -12 }, [50, 110, 1000, 8000]))")
        print("filter probe: treble +12  → \(response(make { $0.toneOn = true; $0.treble = 12 }, [100, 1000, 6500, 12000]))")
        for band in SoundFilterSettings.Band.allCases {
            let label = band.label.padding(toLength: 6, withPad: " ", startingAt: 0)
            print("filter probe: band \(label) → \(response(make { $0.bandOn = true; $0.band = band }, [100, 300, 1000, 3000, 8000]))")
        }

        // 7. Distortion: how loud each kind comes out.
        for grit in SoundFilterSettings.Grit.allCases {
            var parts: [String] = []
            for mix in [100.0, 40] {
                guard let out = run(make { $0.gritOn = true; $0.grit = grit; $0.gritMix = mix }, seconds: 2,
                                    { let v = sine(220, 0.25, $0) + sine(2200, 0.1, $0); return (v, v) }) else { continue }
                let dry = rms((0..<Int(2 * rate)).map { sine(220, 0.25, $0) + sine(2200, 0.1, $0) }, 1, 2)
                parts.append(String(format: "mix %3.0f: level %@ dB peak %.2f", mix, dB(rms(out.l, 1, 2) / dry), peak(out.l, 1, 2)))
            }
            print("filter probe: grit \(grit.label.padding(toLength: 8, withPad: " ", startingAt: 0)) \(parts.joined(separator: " · "))")
        }

        // 8. Orbit: left and right take turns.
        if let out = run(make { $0.orbitOn = true; $0.orbitSeconds = 4 }, seconds: 6.5, { (sine(440, 0.3, $0), sine(440, 0.3, $0)) }) {
            let steps = stride(from: 0.5, to: 6.5, by: 0.5).map { String(format: "%.2f/%.2f", rms(out.l, $0, $0 + 0.5), rms(out.r, $0, $0 + 0.5)) }
            print("filter probe: orbit 4 s, L/R per half second → \(steps.joined(separator: " "))")
        }

        // 9. Limiter: too loud in, never above 1 out; normal levels untouched.
        if let loud = run(SoundFilterSettings(), seconds: 1, { (sine(300, 1.8, $0), sine(300, 1.8, $0)) }),
           let normal = run(SoundFilterSettings(), seconds: 1, { (sine(300, 0.85, $0), sine(300, 0.85, $0)) }) {
            print(String(format: "filter probe: limiter · 1.8 in → peak %.3f · 0.85 in → peak %.3f", peak(loud.l, 0.5, 1), peak(normal.l, 0.5, 1)))
        }

        // 10. Everything at once, and what it costs.
        let everything = make {
            $0.reverbOn = true; $0.reverbRoom = .cathedral; $0.reverbMix = 50
            $0.echoOn = true; $0.echoFeedback = 60; $0.echoMix = 60
            $0.pitchOn = true; $0.pitch = 4
            $0.toneOn = true; $0.bass = 8; $0.treble = 6
            $0.bandOn = true; $0.band = .tinny
            $0.gritOn = true; $0.gritMix = 50
            $0.orbitOn = true
        }
        var seed: UInt64 = 0x2545F4914F6CDD1D
        func noise() -> Float {
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return Float(Int64(bitPattern: seed) >> 40) / Float(1 << 23)
        }
        for (name, settings) in [("everything", everything), ("hall only", SoundFilterSettings.initial), ("pitch only", make { $0.pitchOn = true; $0.pitch = 5 })] {
            let started = CFAbsoluteTimeGetCurrent()
            guard let out = run(settings, seconds: 20, { let v = noise() * 0.3 + sine(330, 0.3, $0); return (v, v * 0.8) }) else { continue }
            let took = CFAbsoluteTimeGetCurrent() - started
            let clean = out.l.allSatisfy(\.isFinite) && out.r.allSatisfy(\.isFinite)
            print(String(format: "filter probe: %@ (%@) · 20 s of audio in %.2f s = %.1f %% of one core · peak %.3f · finite %d · failures %d · queued %d",
                         name, settings.activeLabels.joined(separator: "+"), took, took / 20 * 100, max(peak(out.l), peak(out.r)), clean ? 1 : 0, out.chain.failures, out.chain.queued))
        }

        // 11. Buffer layouts the device may hand over.
        if let chain = try? SoundFilterChain(sampleRate: rate, pitched: false) {
            chain.apply(SoundFilterSettings())
            let frames = 512
            func buffer(_ channels: Int, _ fill: (Int, Int) -> Float) -> UnsafeMutablePointer<Float> {
                let p = UnsafeMutablePointer<Float>.allocate(capacity: frames * channels)
                for f in 0..<frames { for c in 0..<channels { p[f * channels + c] = fill(f, c) } }
                return p
            }
            func list(_ buffers: [(UnsafeMutablePointer<Float>, Int, Int)]) -> UnsafeMutableAudioBufferListPointer {
                let l = AudioBufferList.allocate(maximumBuffers: buffers.count)
                for (i, b) in buffers.enumerated() {
                    l[i] = AudioBuffer(mNumberChannels: UInt32(b.1), mDataByteSize: UInt32(b.2 * b.1 * 4), mData: UnsafeMutableRawPointer(b.0))
                }
                return l
            }
            // Run a second of blocks first so the fade-in is over.
            let warmIn = buffer(2) { _, _ in 0 }, warmOut = buffer(2) { _, _ in 0 }
            let warmInList = list([(warmIn, 2, frames)]), warmOutList = list([(warmOut, 2, frames)])
            for _ in 0..<100 { chain.process(input: warmInList.unsafePointer, output: warmOutList.unsafeMutablePointer, gain: 1) }

            let mic = buffer(1) { _, _ in 0.9 }                              // a microphone stream that must not be heard
            let tap = buffer(2) { f, c in c == 0 ? 0.25 : -0.5 }              // L = 0.25, R = −0.5
            let input = list([(mic, 1, frames), (tap, 2, frames)])
            let stereo = buffer(2) { _, _ in 9 }
            let stereoList = list([(stereo, 2, frames)])
            chain.process(input: input.unsafePointer, output: stereoList.unsafeMutablePointer, gain: 1)
            print(String(format: "filter probe: layout mic+tap → stereo L %.3f R %.3f (want 0.250 −0.500)", stereo[200], stereo[201]))
            chain.process(input: input.unsafePointer, output: stereoList.unsafeMutablePointer, gain: 0.5)
            print(String(format: "filter probe: layout gain 0.5 → L %.3f R %.3f (want 0.125 −0.250)", stereo[200], stereo[201]))
            let mono = buffer(1) { _, _ in 9 }
            let monoList = list([(mono, 1, frames)])
            chain.process(input: input.unsafePointer, output: monoList.unsafeMutablePointer, gain: 1)
            print(String(format: "filter probe: layout → mono %.3f (want −0.125)", mono[100]))
            let splitL = buffer(1) { _, _ in 9 }, splitR = buffer(1) { _, _ in 9 }
            let splitList = list([(splitL, 1, frames), (splitR, 1, frames)])
            chain.process(input: input.unsafePointer, output: splitList.unsafeMutablePointer, gain: 1)
            print(String(format: "filter probe: layout → two mono streams L %.3f R %.3f", splitL[100], splitR[100]))
            let quad = buffer(4) { _, _ in 9 }
            let quadList = list([(quad, 4, frames)])
            chain.process(input: input.unsafePointer, output: quadList.unsafeMutablePointer, gain: 1)
            print(String(format: "filter probe: layout → four channels %.3f %.3f %.3f %.3f", quad[400], quad[401], quad[402], quad[403]))
            let short = list([(tap, 2, 256)])                                  // fewer frames in than out
            chain.process(input: short.unsafePointer, output: stereoList.unsafeMutablePointer, gain: 1)
            print(String(format: "filter probe: layout short input → frame 100 %.3f · frame 400 %.3f (want 0.250 · 0.000)", stereo[200], stereo[800]))
            let empty = AudioBufferList.allocate(maximumBuffers: 1)
            empty[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: 0, mData: nil)
            chain.process(input: empty.unsafePointer, output: stereoList.unsafeMutablePointer, gain: 1)
            print(String(format: "filter probe: layout no input → %.3f (want 0.000) · failures %d", stereo[200], chain.failures))
            let big = UnsafeMutablePointer<Float>.allocate(capacity: 10000 * 2)
            let bigOut = UnsafeMutablePointer<Float>.allocate(capacity: 10000 * 2)
            for i in 0..<20000 { big[i] = 0.3; bigOut[i] = 9 }
            let bigIn = list([(big, 2, 10000)]), bigOutList = list([(bigOut, 2, 10000)])
            chain.process(input: bigIn.unsafePointer, output: bigOutList.unsafeMutablePointer, gain: 1)
            print(String(format: "filter probe: layout 10000 frames at once → first %.3f middle %.3f last %.3f (want 0.300)", bigOut[0], bigOut[9000], bigOut[19999]))
        }

        // 12. Settings changed from another thread while rendering (a slider being dragged).
        if mode == "stress", let chain = try? SoundFilterChain(sampleRate: rate, pitched: true) {
            chain.apply(everything)
            let finished = DispatchSemaphore(value: 0)
            let blocks = 40000                                                   // ≈ 7 minutes of audio, as fast as it goes
            let thread = Thread {
                let input = UnsafeMutablePointer<Float>.allocate(capacity: 1024)
                let output = UnsafeMutablePointer<Float>.allocate(capacity: 1024)
                for i in 0..<1024 { input[i] = Float(i % 50) / 100 - 0.25 }
                var inList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: 4096, mData: input))
                var outList = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: 4096, mData: output))
                for _ in 0..<blocks { chain.process(input: &inList, output: &outList, gain: 1) }
                finished.signal()
            }
            thread.start()
            var changes = 0
            var current = everything
            while finished.wait(timeout: .now()) == .timedOut {
                current.reverbMix = Double(changes % 100)
                current.echoTime = 0.1 + Double(changes % 37) / 40
                current.pitch = Double(changes % 24) - 12
                current.bass = Double(changes % 20) - 10
                current.gritMix = Double(changes % 90) + 5
                if changes % 50 == 0 { current.reverbRoom = SoundFilterSettings.Room.allCases[(changes / 50) % 6] }
                if changes % 70 == 0 { current.grit = SoundFilterSettings.Grit.allCases[(changes / 70) % 5] }
                if changes % 90 == 0 { current.bandOn.toggle() }
                if changes % 130 == 0 { current.pitchOn.toggle() }
                chain.apply(current)
                changes += 1
            }
            print("filter probe: stress · \(blocks) blocks rendered while \(changes) setting changes came in → \(chain.failures) played dry")
        }

        // 13. ATFM's own process object (what a global tap has to leave out). A property read; creates nothing.
        let me = ProcessInfo.processInfo.processIdentifier
        print("filter probe: own process object \(AudioProcesses.processObject(for: me).map(String.init) ?? "none") (pid \(me))")
        if let output = AudioProcesses.defaultOutputDevice() {
            print("filter probe: output device sample rate \(AudioProcesses.sampleRate(of: output.id).map { String(Int($0)) } ?? "?")")
        }
    }
}

extension Probe {
    /// ATFM_PROBE_FILTER=plan: which sounds the filter would take for "모든 소리" and "고른 앱만" — plain values only,
    /// no tap, no device, nothing played.
    static func probeFilterPlan() {
        typealias Plan = SoundFilterPlan
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String) {
            print("    \(ok ? "PASS" : "FAIL") \(name) — \(detail)")
            if !ok { failures += 1 }
        }
        func show(_ plan: Plan) -> String {
            let tap: String
            switch plan.tap {
            case .none: tap = "tap none"
            case .everythingExcept(let ids): tap = "tap everything except \(ids)"
            case .only(let ids): tap = "tap only \(ids)"
            }
            return "\(tap) · effects on routes \(plan.chained.sorted()) · \(plan.isActive ? "active" : "idle")"
        }
        let own: AudioObjectID = 1
        // Made-up apps: a music player with two helper processes, a video player, a call app.
        let music = Plan.App(key: "app:music", storageKey: "com.example.music", objectIDs: [12, 11], isPlaying: true)
        let video = Plan.App(key: "app:video", storageKey: "com.example.video", objectIDs: [20], isPlaying: false)
        let call = Plan.App(key: "app:call", storageKey: "com.example.call", objectIDs: [30], isPlaying: true)
        let apps = [music, video, call]
        func make(_ scope: SoundFilterScope, _ chosen: Set<String>, apps list: [Plan.App]? = nil, routed: [String: [AudioObjectID]] = [:]) -> Plan {
            Plan.make(scope: scope, chosen: chosen, apps: list ?? apps, routed: routed, own: own)
        }
        func expects(_ scope: SoundFilterScope, _ chosen: Set<String>, apps list: [Plan.App]? = nil, routed: [String: [AudioObjectID]] = [:], others: Bool = true) -> Bool {
            Plan.expectsInput(scope: scope, chosen: chosen, apps: list ?? apps, routed: routed, othersPlaying: others)
        }

        print("filter plan probe: 모든 소리")
        var plan = make(.everything, [])
        check("전체를 가로채고 ATFM만 뺌", plan == Plan(tap: .everythingExcept([1]), chained: []), show(plan))
        plan = make(.everything, ["com.example.music"], routed: ["app:call": [30]])
        check("볼륨을 낮춘 앱은 전체에서 빼고 그 앱의 경로에 효과", plan == Plan(tap: .everythingExcept([1, 30]), chained: ["app:call"]), show(plan))
        check("고른 앱 목록은 무시", make(.everything, ["com.example.music"]) == make(.everything, []), "same plan")

        print("filter plan probe: 고른 앱만")
        plan = make(.chosen, [])
        check("아무것도 안 고르면 가로채지 않음", plan == Plan(tap: .none, chained: []) && !plan.isActive, show(plan))
        plan = make(.chosen, ["com.example.music"])
        check("고른 앱의 프로세스만 (헬퍼 포함, 정렬)", plan == Plan(tap: .only([11, 12]), chained: []), show(plan))
        plan = make(.chosen, ["com.example.music", "com.example.video"])
        check("여러 앱은 한 번에 섞어서", plan == Plan(tap: .only([11, 12, 20]), chained: []), show(plan))
        plan = make(.chosen, ["com.example.music", "com.example.call"], routed: ["app:call": [30]])
        check("볼륨을 낮춘 고른 앱은 그 앱의 경로에 효과", plan == Plan(tap: .only([11, 12]), chained: ["app:call"]), show(plan))
        plan = make(.chosen, ["com.example.music"], routed: ["app:call": [30]])
        check("고르지 않은 앱의 경로에는 효과 없음", plan == Plan(tap: .only([11, 12]), chained: []), show(plan))
        plan = make(.chosen, ["com.example.call"], routed: ["app:call": [30]])
        check("고른 앱이 전부 자기 경로를 가지면 따로 가로채지 않음", plan == Plan(tap: .none, chained: ["app:call"]) && plan.isActive, show(plan))
        plan = make(.chosen, ["com.example.gone"])
        check("고른 앱이 꺼져 있으면 쉼", plan == Plan(tap: .none, chained: []) && !plan.isActive, show(plan))
        plan = make(.chosen, ["com.example.music"], apps: [Plan.App(key: "app:music", storageKey: "com.example.music", objectIDs: [1, 11], isPlaying: true)])
        check("ATFM 자신은 절대 넣지 않음", plan == Plan(tap: .only([11]), chained: []), show(plan))

        print("filter plan probe: 바뀌면 다시 짜야 하는 경우")
        let before = make(.chosen, ["com.example.music"])
        var grown = music
        grown.objectIDs = [11, 12, 13]
        check("고른 앱에 헬퍼 프로세스가 생김", make(.chosen, ["com.example.music"], apps: [grown, video, call]) != before, "plan differs")
        check("고른 앱이 꺼짐", make(.chosen, ["com.example.music"], apps: [video, call]) != before, "plan differs")
        check("고르지 않은 앱이 켜지거나 꺼짐", make(.chosen, ["com.example.music"], apps: [music]) == before, "same plan")
        var paused = music
        paused.isPlaying = false
        check("재생 · 일시정지는 계획을 바꾸지 않음", make(.chosen, ["com.example.music"], apps: [paused, video, call]) == before, "same plan")

        print("filter plan probe: 소리가 들어와야 하는 때 (권한 안내용)")
        check("모든 소리: 누가 재생 중이면", expects(.everything, []) && !expects(.everything, [], others: false), "true / false")
        check("고른 앱만: 고른 앱이 재생 중일 때만", expects(.chosen, ["com.example.music"]) && !expects(.chosen, ["com.example.video"]), "true / false")
        check("고른 앱만: 자기 경로를 가진 앱은 세지 않음", !expects(.chosen, ["com.example.call"], routed: ["app:call": [30]]), "false")

        // What "고른 앱만" relies on to notice a ticked app starting later: Core Audio telling when the list of
        // processes that opened audio changes. Registering and removing the listener creates nothing and reads nothing.
        print("filter plan probe: 프로세스 목록 변화 알림 (등록만 해 보고 바로 해제)")
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let block: AudioObjectPropertyListenerBlock = { _, _ in }
        let has = AudioObjectHasProperty(AudioObjectID(kAudioObjectSystemObject), &address)
        let added = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, block)
        let removed = AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, block)
        check("이 맥에서 등록 · 해제가 됨", has && added == noErr && removed == noErr, "property \(has) · add \(added) · remove \(removed)")

        print(failures == 0 ? "filter plan probe: PASS" : "filter plan probe: FAIL (\(failures))")
    }
}

extension Probe {
    /// ATFM_PROBE_FILTER=panel with ATFM_DEBUG_FILTER_APPS="Music Box*,Video Player,Old Game*-,Quiet App~":
    /// the sound panel itself, on made-up apps and without any audio — the switch, the scope and the ticks.
    @MainActor
    static func probeFilterPanel() {
        guard SoundPanel.simulated, ProcessInfo.processInfo.environment["ATFM_DEBUG_FILTER_APPS"] != nil else {
            return print("filter panel probe: set ATFM_DEBUG_FILTER_APPS (made-up apps); this probe never looks at real ones")
        }
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print("    \(ok ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : " — \(detail)")")
            if !ok { failures += 1 }
        }
        let panel = SoundPanel()
        func list() -> String {
            panel.filterCandidates.map { "\($0.isChosen ? "☑" : "☐") \($0.name) (\($0.isPlaying ? "재생 중" : $0.isRunning ? "대기" : "오디오 안 엶"))" }.joined(separator: " · ")
        }
        func candidate(_ name: String) -> SoundFilterCandidate? { panel.filterCandidates.first { $0.name == name } }
        print("filter panel probe: \(panel.filterScope.title) · \(list())")
        check("가짜 앱이 대상 목록에", panel.filterScope == .chosen && panel.filterCandidates.count == 3 && candidate("Quiet App") == nil, list())
        check("꺼져 있는 고른 앱도 목록에 남음", candidate("Old Game").map { $0.isChosen && !$0.isRunning } ?? false)
        check("스위치가 꺼져 있으면 쉼", !panel.filterOn && !panel.filterRunning)
        panel.setFilter(on: true)
        check("켜면 고른 앱에 걸림", panel.filterRunning)
        if let app = candidate("Music Box") { panel.setFilterApp(app, chosen: false) }
        check("실행 중인 고른 앱이 없으면 쉼", panel.filterOn && !panel.filterRunning && candidate("Music Box")?.isChosen == false, list())
        if let app = candidate("Video Player") { panel.setFilterApp(app, chosen: true) }
        check("다른 앱을 고르면 다시 걸림", panel.filterRunning && panel.filterApps.count == 2, list())
        if let app = candidate("Old Game") { panel.setFilterApp(app, chosen: false) }
        check("꺼져 있는 앱의 체크를 풀면 목록에서 사라짐", candidate("Old Game") == nil && panel.filterRunning, list())
        panel.setFilterScope(.everything)
        check("모든 소리로 바꾸면 걸림", panel.filterRunning && panel.filterScope == .everything)
        panel.setFilterScope(.chosen)
        if let app = candidate("Video Player") { panel.setFilterApp(app, chosen: false) }
        check("고른 앱만 + 아무것도 안 고름: 쉼", !panel.filterRunning && panel.filterApps.isEmpty, list())
        panel.updateFilter { $0.reverbOn = false; $0.echoOn = false; $0.pitchOn = false; $0.toneOn = false; $0.bandOn = false; $0.gritOn = false; $0.orbitOn = false }
        check("효과가 없으면 쉼", !panel.filterRunning)
        panel.setFilter(on: false)
        check("끄면 쉼", !panel.filterOn && !panel.filterRunning)
        let saved = UserDefaults.standard
        check("가짜 실행은 설정을 저장하지 않음", saved.string(forKey: "soundFilterScope") == nil && saved.dictionary(forKey: "soundFilterApps") == nil)
        print(failures == 0 ? "filter panel probe: PASS" : "filter panel probe: FAIL (\(failures))")
    }
}
