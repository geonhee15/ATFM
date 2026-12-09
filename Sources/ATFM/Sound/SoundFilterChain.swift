import AVFAudio
import CoreAudio
import Foundation
import os

/// The effects of the sound filter: an `AVAudioEngine` in realtime manual-rendering mode (it never touches
/// an audio device — the tap route's IO callback hands it samples and takes the result), followed by a
/// small hand-written stage for the 8D orbit, a soft limiter and the fade-in.
///
///     tap → [pitch → tone/band EQ → distortion → echo → reverb] → orbit → limiter → output device
///
/// The pitch unit holds the sound back by about 85 ms even while bypassed, so it is only part of the graph
/// of a chain built `pitched`; without it the chain adds no delay at all. Whoever owns the chain builds a new
/// one when the pitch effect is switched on or off.
///
/// `process`/`render` run on the audio IO thread and allocate nothing; `apply` runs on the main thread.
final class SoundFilterChain: @unchecked Sendable {
    let maxFrames: Int

    struct ChainError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Stereo queue between the tap and the engine's source node. Pushed and pulled on the same thread
    /// within one render call, so it needs no locking. With every effect that keeps time (all but pitch)
    /// the engine pulls exactly what was just pushed and the queue stays empty.
    private final class Feed {
        let capacity: Int
        private let mask: Int
        private let left: UnsafeMutablePointer<Float>
        private let right: UnsafeMutablePointer<Float>
        private var head = 0
        private(set) var count = 0
        /// Frames the engine asked for during the current render call.
        var pulled = 0
        /// Silence handed out because the engine asked for more than had arrived (the pitch unit reading ahead).
        private(set) var starved = 0

        init(capacity: Int) {
            self.capacity = capacity
            mask = capacity - 1
            left = .allocate(capacity: capacity)
            right = .allocate(capacity: capacity)
            left.initialize(repeating: 0, count: capacity)
            right.initialize(repeating: 0, count: capacity)
        }

        deinit {
            left.deallocate()
            right.deallocate()
        }

        func push(_ l: UnsafePointer<Float>, _ r: UnsafePointer<Float>, _ frames: Int) {
            if count + frames > capacity { drop(count + frames - capacity) }
            var write = (head + count) & mask
            for i in 0..<frames {
                left[write] = l[i]
                right[write] = r[i]
                write = (write + 1) & mask
            }
            count += frames
        }

        /// Forgets the oldest `frames`.
        func drop(_ frames: Int) {
            let n = min(frames, count)
            head = (head + n) & mask
            count -= n
        }

        /// Takes back the newest `frames` (a render that never happened must not leave them queued).
        func unpush(_ frames: Int) {
            count -= min(frames, count)
        }

        /// Silence goes first when there is not enough: whoever read ahead then holds what it needs, and the
        /// queue settles at the smallest delay that keeps it fed.
        func pop(_ frames: Int, into list: UnsafeMutableAudioBufferListPointer) {
            pulled += frames
            let have = min(frames, count)
            let gap = frames - have
            for index in 0..<list.count {
                guard let data = list[index].mData else { continue }
                let out = data.assumingMemoryBound(to: Float.self)
                let source = index == 0 ? left : right
                for i in 0..<gap { out[i] = 0 }
                var read = head
                for i in 0..<have {
                    out[gap + i] = source[read]
                    read = (read + 1) & mask
                }
            }
            head = (head + have) & mask
            count -= have
            starved += gap
        }
    }

    let sampleRate: Double
    let pitched: Bool

    private let engine = AVAudioEngine()
    private let pitch = AVAudioUnitTimePitch()
    private let eq = AVAudioUnitEQ(numberOfBands: 6)   // 0 bass shelf · 1 treble shelf · 2–3 high-pass · 4–5 low-pass
    private let grit = AVAudioUnitDistortion()
    private let delay = AVAudioUnitDelay()
    private let reverb = AVAudioUnitReverb()
    private let source: AVAudioSourceNode
    private let feed: Feed
    private let block: AVAudioEngineManualRenderingBlock

    private let inL: UnsafeMutablePointer<Float>
    private let inR: UnsafeMutablePointer<Float>
    private let outL: UnsafeMutablePointer<Float>
    private let outR: UnsafeMutablePointer<Float>
    private let renderList: UnsafeMutableAudioBufferListPointer

    // Main thread only: what the units were last told, so that presets are not reloaded on every slider step.
    private var applied: SoundFilterSettings?

    // Shared with the IO thread.
    private var postLock = os_unfair_lock()
    private var orbitTarget: Float = 0
    private var orbitStep: Float = 0          // turns per frame

    // IO thread only.
    private var orbitDepth: Float = 0
    private var orbitPhase: Float = 0.25      // starts in the middle, moving right
    private var fade: Float = 0
    private let fadeStep: Float
    private let depthSlew: Float
    private var steady = 0
    private(set) var failures = 0             // renders the engine refused (played dry instead)
    /// Something other than silence has come in from the tap. It stays false when macOS withholds the audio
    /// (no "system audio recording" permission) — and then nothing would be heard at all.
    private(set) var heardInput = false

    init(sampleRate: Double, pitched: Bool, maxFrames: Int = 4096) throws {
        guard sampleRate.isFinite, sampleRate >= 8000,
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else {
            throw ChainError(message: "지원하지 않는 샘플레이트예요 (\(Int(sampleRate)))")
        }
        self.sampleRate = sampleRate
        self.pitched = pitched
        self.maxFrames = maxFrames
        fadeStep = Float(1 / (0.12 * sampleRate))
        depthSlew = Float(1 / (0.25 * sampleRate))

        let feed = Feed(capacity: 32768)
        self.feed = feed
        inL = .allocate(capacity: maxFrames)
        inR = .allocate(capacity: maxFrames)
        outL = .allocate(capacity: maxFrames)
        outR = .allocate(capacity: maxFrames)
        for pointer in [inL, inR, outL, outR] { pointer.initialize(repeating: 0, count: maxFrames) }
        renderList = AudioBufferList.allocate(maximumBuffers: 2)
        renderList.count = 2
        renderList[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 0, mData: UnsafeMutableRawPointer(outL))
        renderList[1] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 0, mData: UnsafeMutableRawPointer(outR))

        source = AVAudioSourceNode(format: format) { [feed] isSilence, _, frameCount, outputData in
            feed.pop(Int(frameCount), into: UnsafeMutableAudioBufferListPointer(outputData))
            isSilence.pointee = false
            return noErr
        }

        do {
            // Manual rendering first: in this mode the engine has no input or output device at all.
            try engine.enableManualRenderingMode(.realtime, format: format, maximumFrameCount: AVAudioFrameCount(maxFrames))
        } catch {
            Self.release(inL, inR, outL, outR, renderList)
            throw ChainError(message: "효과 엔진을 준비하지 못했어요 (\(error.localizedDescription))")
        }

        eq.bands[0].filterType = .lowShelf
        eq.bands[0].frequency = 110
        eq.bands[1].filterType = .highShelf
        eq.bands[1].frequency = 6500
        for index in 2...3 { eq.bands[index].filterType = .highPass }
        for index in 4...5 { eq.bands[index].filterType = .lowPass }
        for band in eq.bands { band.bypass = true }
        pitch.bypass = true
        eq.bypass = true
        grit.bypass = true
        delay.bypass = true
        reverb.bypass = true
        delay.lowPassCutoff = 9000

        let effects: [AVAudioNode] = (pitched ? [pitch] : []) + [eq, grit, delay, reverb]
        engine.attach(source)
        for node in effects { engine.attach(node) }
        var previous: AVAudioNode = source
        for node in effects {
            engine.connect(previous, to: node, format: format)
            previous = node
        }
        engine.connect(previous, to: engine.mainMixerNode, format: format)
        engine.prepare()
        do {
            try engine.start()
        } catch {
            Self.release(inL, inR, outL, outR, renderList)
            throw ChainError(message: "효과 엔진을 시작하지 못했어요 (\(error.localizedDescription))")
        }
        block = engine.manualRenderingBlock
    }

    deinit {
        engine.stop()
        Self.release(inL, inR, outL, outR, renderList)
    }

    private static func release(_ a: UnsafeMutablePointer<Float>, _ b: UnsafeMutablePointer<Float>, _ c: UnsafeMutablePointer<Float>,
                                _ d: UnsafeMutablePointer<Float>, _ list: UnsafeMutableAudioBufferListPointer) {
        a.deallocate(); b.deallocate(); c.deallocate(); d.deallocate()
        free(list.unsafeMutablePointer)
    }

    // MARK: Settings (main thread)

    func apply(_ raw: SoundFilterSettings) {
        let s = raw.clamped
        let last = applied
        guard s != last else { return }
        applied = s

        if pitched {
            if s.needsPitch { pitch.pitch = Float(s.pitch * 100) }
            if pitch.bypass == s.needsPitch { pitch.bypass = !s.needsPitch }
        }

        let toneActive = s.toneOn && (abs(s.bass) >= 0.05 || abs(s.treble) >= 0.05)
        eq.bands[0].gain = Float(toneActive ? s.bass : 0)
        eq.bands[1].gain = Float(toneActive ? s.treble : 0)
        eq.bands[0].bypass = !(toneActive && abs(s.bass) >= 0.05)
        eq.bands[1].bypass = !(toneActive && abs(s.treble) >= 0.05)
        let corners = s.bandOn ? s.band.corners : (highPass: nil, lowPass: nil)
        let ceiling = sampleRate * 0.45
        for index in 2...3 {
            if let frequency = corners.highPass { eq.bands[index].frequency = Float(min(frequency, ceiling)) }
            eq.bands[index].bypass = corners.highPass == nil
        }
        for index in 4...5 {
            if let frequency = corners.lowPass { eq.bands[index].frequency = Float(min(frequency, ceiling)) }
            eq.bands[index].bypass = corners.lowPass == nil
        }
        let eqActive = toneActive || s.bandOn
        if eq.bypass == eqActive { eq.bypass = !eqActive }

        let gritActive = s.gritOn && s.gritMix >= 0.5
        if gritActive {
            if last?.grit != s.grit || !(last?.gritOn ?? false) { grit.loadFactoryPreset(Self.preset(s.grit)) }
            grit.wetDryMix = Float(s.gritMix)
        }
        if grit.bypass == gritActive { grit.bypass = !gritActive }

        let echoActive = s.echoOn && s.echoMix >= 0.5
        if echoActive {
            delay.delayTime = s.echoTime
            delay.feedback = Float(s.echoFeedback)
            delay.wetDryMix = Float(s.echoMix * Self.echoMixScale)
        }
        if delay.bypass == echoActive { delay.bypass = !echoActive }

        let reverbActive = s.reverbOn && s.reverbMix >= 0.5
        if reverbActive {
            if last?.reverbRoom != s.reverbRoom || !(last?.reverbOn ?? false) { reverb.loadFactoryPreset(Self.preset(s.reverbRoom)) }
            reverb.wetDryMix = Float(s.reverbMix)
        }
        if reverb.bypass == reverbActive { reverb.bypass = !reverbActive }

        os_unfair_lock_lock(&postLock)
        orbitTarget = s.orbitOn ? 0.88 : 0
        orbitStep = Float(1 / (s.orbitSeconds * sampleRate))
        os_unfair_lock_unlock(&postLock)
    }

    /// The echo slider's 100 % is "as loud as the original", not "only the echo".
    static let echoMixScale = 0.5

    private static func preset(_ room: SoundFilterSettings.Room) -> AVAudioUnitReverbPreset {
        switch room {
        case .smallRoom: .smallRoom
        case .largeRoom: .largeRoom
        case .hall: .mediumHall
        case .largeHall: .largeHall
        case .cathedral: .cathedral
        case .plate: .plate
        }
    }

    private static func preset(_ grit: SoundFilterSettings.Grit) -> AVAudioUnitDistortionPreset {
        switch grit {
        case .brokenSpeaker: .multiBrokenSpeaker
        case .radio: .speechRadioTower
        case .bitCrush: .multiDecimated2
        case .overdrive: .multiDistortedSquared
        case .alien: .speechAlienChatter
        }
    }

    // MARK: Rendering (IO thread)

    /// Reads the tap from the device's input buffers, runs it through the effects and writes every output
    /// channel. The tap is the last two input channels: when the output device has inputs of its own
    /// (a USB headset's microphone), those come first and must not be played.
    func process(input: UnsafePointer<AudioBufferList>, output: UnsafeMutablePointer<AudioBufferList>, gain: Float) {
        let inList = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        let outList = UnsafeMutableAudioBufferListPointer(output)

        var leftBase: UnsafeMutablePointer<Float>?
        var leftStride = 1, leftFrames = 0
        var rightBase: UnsafeMutablePointer<Float>?
        var rightStride = 1, rightFrames = 0
        for index in 0..<inList.count {
            guard let data = inList[index].mData else { continue }
            let channels = max(1, Int(inList[index].mNumberChannels))
            let frames = Int(inList[index].mDataByteSize) / (MemoryLayout<Float>.size * channels)
            let base = data.assumingMemoryBound(to: Float.self)
            for channel in 0..<channels {
                leftBase = rightBase; leftStride = rightStride; leftFrames = rightFrames
                rightBase = base + channel; rightStride = channels; rightFrames = frames
            }
        }
        if leftBase == nil { leftBase = rightBase; leftStride = rightStride; leftFrames = rightFrames }

        var outFrames = 0, outChannels = 0
        for index in 0..<outList.count {
            guard outList[index].mData != nil else { continue }
            let channels = max(1, Int(outList[index].mNumberChannels))
            outFrames = max(outFrames, Int(outList[index].mDataByteSize) / (MemoryLayout<Float>.size * channels))
            outChannels += channels
        }

        var done = 0
        while done < outFrames {
            let count = min(maxFrames, outFrames - done)
            if let leftBase, let rightBase, gain > 0 {
                for i in 0..<count {
                    let frame = done + i
                    inL[i] = frame < leftFrames ? leftBase[frame * leftStride] * gain : 0
                    inR[i] = frame < rightFrames ? rightBase[frame * rightStride] * gain : 0
                }
            } else {
                for i in 0..<count { inL[i] = 0; inR[i] = 0 }
            }
            if !heardInput {
                var level: Float = 0
                for i in 0..<count { level += abs(inL[i]) + abs(inR[i]) }
                if level > 1e-4 { heardInput = true }
            }
            render(count)
            if outChannels == 1 {
                for i in 0..<count { outL[i] = (outL[i] + outR[i]) * 0.5 }
            }
            var position = 0
            for index in 0..<outList.count {
                guard let data = outList[index].mData else { continue }
                let channels = max(1, Int(outList[index].mNumberChannels))
                let frames = Int(outList[index].mDataByteSize) / (MemoryLayout<Float>.size * channels)
                let base = data.assumingMemoryBound(to: Float.self)
                let writable = max(0, min(count, frames - done))
                for channel in 0..<channels {
                    let rendered = position % 2 == 0 ? outL : outR
                    for i in 0..<writable { base[(done + i) * channels + channel] = rendered[i] }
                    position += 1
                }
            }
            done += count
        }
    }

    /// `count` (≤ maxFrames) frames from inL/inR to outL/outR.
    private func render(_ count: Int) {
        feed.pulled = 0
        feed.push(inL, inR, count)
        let bytes = UInt32(count * MemoryLayout<Float>.size)
        var status = AVAudioEngineManualRenderingStatus.error
        var attempt = 0
        repeat {
            renderList[0].mData = UnsafeMutableRawPointer(outL)
            renderList[1].mData = UnsafeMutableRawPointer(outR)
            renderList[0].mDataByteSize = bytes
            renderList[1].mDataByteSize = bytes
            var code: OSStatus = noErr
            status = block(AVAudioFrameCount(count), renderList.unsafeMutablePointer, &code)
            attempt += 1
            // The engine says "not now" while the main thread is changing a setting; that lasts microseconds.
        } while status == .cannotDoInCurrentContext && attempt < 8

        if status == .success, renderList[0].mDataByteSize == bytes, renderList[1].mDataByteSize == bytes {
            // The engine may have rendered into memory of its own.
            if let data = renderList[0].mData, data != UnsafeMutableRawPointer(outL) {
                outL.update(from: data.assumingMemoryBound(to: Float.self), count: count)
            }
            if let data = renderList[1].mData, data != UnsafeMutableRawPointer(outR) {
                outR.update(from: data.assumingMemoryBound(to: Float.self), count: count)
            }
            // A queue that stays filled while the engine takes exactly what arrives is only delay (the pitch
            // unit was switched off with samples still waiting): let it go.
            if feed.pulled == count, feed.count > 0 {
                steady += 1
                if steady >= 64 { feed.drop(feed.count); steady = 0 }
            } else {
                steady = 0
            }
        } else {
            // Never silence: play the sound as it came in.
            if feed.pulled == 0 { feed.unpush(count) }
            outL.update(from: inL, count: count)
            outR.update(from: inR, count: count)
            failures += 1
        }
        finish(count)
    }

    /// 8D orbit, soft limiter and the fade-in.
    private func finish(_ count: Int) {
        os_unfair_lock_lock(&postLock)
        let target = orbitTarget
        let step = orbitStep
        os_unfair_lock_unlock(&postLock)

        if target > 0 || orbitDepth > 0.0005 {
            for i in 0..<count {
                orbitDepth += min(depthSlew, max(-depthSlew, target - orbitDepth))
                orbitPhase += step
                if orbitPhase >= 1 { orbitPhase -= 1 }
                // −1 (left) … +1 (right), equal power; the mono sum is what travels around.
                let side = sinf(orbitPhase * 2 * .pi)
                let angle = (side + 1) * (.pi / 4)
                let mono = (outL[i] + outR[i]) * 0.5
                outL[i] += orbitDepth * (1.41421356 * cosf(angle) * mono - outL[i])
                outR[i] += orbitDepth * (1.41421356 * sinf(angle) * mono - outR[i])
            }
        } else {
            orbitDepth = 0
        }

        let knee: Float = 0.89          // about −1 dBFS; below it nothing is touched
        let room = 1 - knee
        for i in 0..<count {
            if fade < 1 { fade = min(1, fade + fadeStep) }
            var l = outL[i] * fade
            var r = outR[i] * fade
            if !(l.isFinite && r.isFinite) { l = 0; r = 0 }
            let peakL = abs(l), peakR = abs(r)
            if peakL > knee { l = (knee + room * tanhf((peakL - knee) / room)) * (l < 0 ? -1 : 1) }
            if peakR > knee { r = (knee + room * tanhf((peakR - knee) / room)) * (r < 0 ? -1 : 1) }
            outL[i] = l
            outR[i] = r
        }
    }

    // MARK: Diagnostics

    /// Frames waiting between the tap and the engine (the pitch unit's read-ahead shows up here and as `starved`).
    var queued: Int { feed.count }
    var starved: Int { feed.starved }
}
