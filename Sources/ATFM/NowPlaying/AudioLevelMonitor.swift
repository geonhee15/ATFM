import Accelerate
import AudioToolbox
import CoreAudio
import Foundation
import Observation
import os

/// Reads the system output mix through a Core Audio process tap (macOS 14.2+) and reduces it to
/// five band levels for the mini player's visualizer and a finer spectrum for the notch visualizer.
/// Needs the "system audio recording" grant; until real signal shows up the view falls back to its
/// decorative animation.
///
/// The two visualizers share the one tap: each says whether it wants it (`setWanted`), and it runs while
/// either does.
///
/// The levels themselves are not observable. Both visualizers read them on their own clock (`readLevels`,
/// `readSpectrum`) and draw outside SwiftUI; the only thing published is that sound has arrived (`signalSeen`).
/// As an observable property the levels invalidated every view that looked at them thirty times a second.
@MainActor
@Observable
final class AudioLevelMonitor {
    enum Status: Equatable {
        case idle, running
        case unavailable(String)
    }

    private(set) var status: Status = .idle
    private(set) var isRunning = false
    /// True once non-silent audio has arrived (so silence vs. missing permission can be told apart).
    private(set) var signalSeen = false

    @ObservationIgnored private var tapID = AudioObjectID(kAudioObjectUnknown)
    @ObservationIgnored private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    @ObservationIgnored private var ioProcID: AudioDeviceIOProcID?
    @ObservationIgnored private let analyzer = BandAnalyzer()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var clients: Set<String> = []

    static let miniClient = "mini"
    static let notchClient = "notch"

    /// ATFM_DEBUG_VISUALIZER_SAMPLE=1: made-up music goes through the real analyzer in place of the tap, so the
    /// live bars can be looked at and measured without a sound — nothing is played and nothing is listened to.
    static let sampleSignal = ProcessInfo.processInfo.environment["ATFM_DEBUG_VISUALIZER_SAMPLE"] == "1"
    @ObservationIgnored private var sampleFeed: VisualizerSampleFeed?

    /// The tap runs while any client wants it.
    func setWanted(_ wanted: Bool, for client: String) {
        if wanted { clients.insert(client) } else { clients.remove(client) }
        if clients.isEmpty { stop() } else { start() }
        syncSignalWatch()
    }

    /// The five band levels (0…1, bass first), straight from the analyzer. Returns whether any sound has
    /// arrived since the tap started.
    func readLevels(into values: inout [Float]) -> Bool {
        analyzer.readLevels(into: &values)
    }

    /// The finer spectrum (`BandAnalyzer.spectrumCount` values, 0…1, bass first), straight from the analyzer.
    /// Returns whether any sound has arrived since the tap started.
    func readSpectrum(into values: inout [Float]) -> Bool {
        analyzer.readSpectrum(into: &values)
    }

    /// The output device changed: the tap is tied to the old one, so it is made again.
    func restartIfRunning() {
        guard isRunning, sampleFeed == nil, #available(macOS 14.2, *) else { return }
        teardown()
        do {
            try createTap()
            Self.note("restart ok tap=\(tapID) aggregate=\(aggregateID)")
        } catch {
            isRunning = false
            status = .unavailable(error.localizedDescription)
            Self.note("restart failed: \(error.localizedDescription)")
            teardown()
            syncSignalWatch()
        }
    }

    func start() {
        guard !isRunning else { return }
        if Self.sampleSignal {
            sampleFeed = VisualizerSampleFeed(analyzer: analyzer)
            isRunning = true
            status = .running
            syncSignalWatch()
            return
        }
        guard #available(macOS 14.2, *) else {
            status = .unavailable("macOS 14.2 이상에서만 가능해요")
            return
        }
        do {
            try createTap()
            isRunning = true
            status = .running
            syncSignalWatch()
            Self.note("start ok tap=\(tapID) aggregate=\(aggregateID)")
        } catch {
            status = .unavailable(error.localizedDescription)
            Self.note("start failed: \(error.localizedDescription)")
            teardown()
        }
    }

    /// Whether sound has arrived is looked up ten times a second, and only until it has: the mini player
    /// shows its decorative animation up to then, and reads the levels itself afterwards. Only while the tap
    /// runs for the mini player (or was started directly).
    private func syncSignalWatch() {
        let wanted = isRunning && (clients.isEmpty || clients.contains(Self.miniClient))
        if wanted {
            guard !signalSeen, timer == nil else { return }
            let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.lookForSignal() }
            }
            timer.tolerance = 0.02
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
            lookForSignal()         // the notch visualizer may have had the tap running, with sound, for a while
        } else {
            timer?.invalidate()
            timer = nil
            // Nobody is looking any more: the mini player goes back to its decorative animation.
            if signalSeen { signalSeen = false }
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        teardown()
        if isRunning { Self.note("stop signalSeen=\(signalSeen)") }
        isRunning = false
        if signalSeen { signalSeen = false }
        if status == .running { status = .idle }
    }

    private func lookForSignal() {
        var levels = [Float](repeating: 0, count: BandAnalyzer.bandCount)
        guard analyzer.readLevels(into: &levels) else { return }
        timer?.invalidate()
        timer = nil
        signalSeen = true
        Self.note("signal seen levels=\(levels.map { String(format: "%.2f", $0) }.joined(separator: " "))")
    }

    // MARK: Core Audio plumbing

    private struct TapError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @available(macOS 14.2, *)
    private func createTap() throws {
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.uuid = UUID()
        description.name = "ATFM 비주얼라이저"
        description.muteBehavior = .unmuted
        description.isPrivate = true
        description.isMixdown = true

        var tap = AudioObjectID(kAudioObjectUnknown)
        var status = AudioHardwareCreateProcessTap(description, &tap)
        guard status == noErr, tap != kAudioObjectUnknown else { throw TapError(message: "오디오 탭을 만들지 못했어요 (\(status))") }
        tapID = tap

        // Tap stream format (sample rate / channel layout of the output mix).
        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        status = AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &format)
        guard status == noErr else { throw TapError(message: "탭 포맷을 읽지 못했어요 (\(status))") }
        analyzer.configure(sampleRate: format.mSampleRate, channels: Int(format.mChannelsPerFrame),
                           interleaved: format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0)

        // Default output device UID → aggregate device that hosts the tap.
        var outputDevice = AudioObjectID(kAudioObjectUnknown)
        size = UInt32(MemoryLayout<AudioObjectID>.size)
        address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                             mScope: kAudioObjectPropertyScopeGlobal,
                                             mElement: kAudioObjectPropertyElementMain)
        status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &outputDevice)
        guard status == noErr, outputDevice != kAudioObjectUnknown else { throw TapError(message: "출력 장치를 찾지 못했어요") }
        var uid: CFString = "" as CFString
        size = UInt32(MemoryLayout<CFString>.size)
        address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID,
                                             mScope: kAudioObjectPropertyScopeGlobal,
                                             mElement: kAudioObjectPropertyElementMain)
        status = withUnsafeMutablePointer(to: &uid) { AudioObjectGetPropertyData(outputDevice, &address, 0, nil, &size, $0) }
        guard status == noErr else { throw TapError(message: "출력 장치 UID를 읽지 못했어요") }

        let aggregate: [String: Any] = [
            "name": "ATFM Visualizer Tap",
            "uid": "com.geonhee.atfm.visualizer.\(UUID().uuidString)",
            "master": uid as String,
            "private": true,
            "stacked": false,
            "tapautostart": true,
            "subdevices": [["uid": uid as String]],
            "taps": [["uid": description.uuid.uuidString, "drift": true]],
        ]
        var aggregateDevice = AudioObjectID(kAudioObjectUnknown)
        status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateDevice)
        guard status == noErr, aggregateDevice != kAudioObjectUnknown else { throw TapError(message: "집계 장치를 만들지 못했어요 (\(status))") }
        aggregateID = aggregateDevice

        let analyzer = self.analyzer
        var procID: AudioDeviceIOProcID?
        status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, nil) { _, inputData, _, _, _ in
            analyzer.process(inputData)
        }
        guard status == noErr, let procID else { throw TapError(message: "오디오 콜백을 만들지 못했어요 (\(status))") }
        ioProcID = procID
        status = AudioDeviceStart(aggregateID, procID)
        guard status == noErr else { throw TapError(message: "오디오 장치를 시작하지 못했어요 (\(status))") }
    }

    private func teardown() {
        sampleFeed?.stop()
        sampleFeed = nil
        if let ioProcID, aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, ioProcID)
            AudioDeviceDestroyIOProcID(aggregateID, ioProcID)
        }
        ioProcID = nil
        if aggregateID != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = kAudioObjectUnknown
        }
        if tapID != kAudioObjectUnknown {
            if #available(macOS 14.2, *) { AudioHardwareDestroyProcessTap(tapID) }
            tapID = kAudioObjectUnknown
        }
        analyzer.reset()
    }

    func debugNote(_ prefix: String) {
        var levels = [Float](repeating: 0, count: BandAnalyzer.bandCount)
        _ = analyzer.readLevels(into: &levels)
        Self.note("\(prefix) status=\(status) signal=\(signalSeen) levels=\(levels.map { String(format: "%.2f", $0) }.joined(separator: " "))")
    }

    /// Small diagnostics trail next to the app data (see also screen-access.txt). A run on made-up music
    /// leaves the trail of the real tap alone.
    private static func note(_ text: String) {
        guard !sampleSignal, let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return }
        let url = base.appendingPathComponent("ATFM/audio-tap.txt")
        let line = "\(Date()) \(text)\n"
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

/// Stands in for the tap in a debug run (`AudioLevelMonitor.sampleSignal`): four seconds of made-up music — a
/// beat in pink noise under a gliding tone — handed to the analyzer in 512-frame stereo buffers at the pace
/// of a 48 kHz device, on a thread of its own as the tap's callback is.
private final class VisualizerSampleFeed {
    private static let rate = 48000
    private static let block = 512
    private let timer: DispatchSourceTimer

    init(analyzer: BandAnalyzer) {
        let frames = Self.rate * 4                      // a whole number of blocks
        let samples = UnsafeMutablePointer<Float>.allocate(capacity: frames * 2)
        var seed: UInt64 = 0x9E3779B97F4A7C15
        var b0: Float = 0, b1: Float = 0, b2: Float = 0
        for frame in 0..<frames {
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            let white = Float(Int64(bitPattern: seed) >> 40) / Float(1 << 23)
            b0 = 0.99765 * b0 + white * 0.0990460       // Paul Kellet's economy filter: −3 dB per octave
            b1 = 0.96300 * b1 + white * 0.2965164
            b2 = 0.57000 * b2 + white * 1.0526913
            let pink = (b0 + b1 + b2 + white * 0.1848) * 0.2
            let t = Double(frame) / Double(Self.rate)
            let beat = Float(pow(max(0, sin(t * .pi * 4)), 8))
            let value = pink * (0.25 + 0.75 * beat) + 0.15 * Float(sin(2 * Double.pi * (300 + 250 * sin(t * 1.3)) * t))
            samples[frame * 2] = value
            samples[frame * 2 + 1] = value
        }
        analyzer.configure(sampleRate: Double(Self.rate), channels: 2, interleaved: true)
        var position = 0
        timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "com.geonhee.atfm.visualizer.sample", qos: .userInteractive))
        timer.schedule(deadline: .now(), repeating: Double(Self.block) / Double(Self.rate), leeway: .milliseconds(1))
        timer.setEventHandler {
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(Self.block * 8),
                                                                                mData: samples + position * 2))
            analyzer.process(&list)
            position = (position + Self.block) % frames
        }
        timer.setCancelHandler { samples.deallocate() }
        timer.resume()
    }

    func stop() { timer.cancel() }
}

/// Runs on the audio thread: mixes to mono, 1024-point DFT, five log-spaced bands, smoothed — and the same
/// spectrum once more in 24 finer bands for the notch visualizer.
final class BandAnalyzer: @unchecked Sendable {
    static let bandCount = 5
    private static let n = 1024
    private static let bandEdgesHz: [Float] = [40, 160, 450, 1300, 4000, 12000]
    static let spectrumCount = 24
    /// Spectrum values are decibels on a 0…1 scale: 0 = −70 dBFS or less, 1 = 0 dBFS. Below `silenceLevel`
    /// (−56 dBFS) there is nothing worth showing.
    static let spectrumRangeDB: Float = 70
    static let silenceLevel: Float = 0.2
    private var spectrum = [Float](repeating: 0, count: BandAnalyzer.spectrumCount)
    private var spectrumBins = BandAnalyzer.spectrumBins(sampleRate: 48000)

    /// The DFT bins where each of the 24 bands starts (and the last one ends): spaced logarithmically from
    /// the first bin to 14 kHz, but never less than one bin wide — at 43 Hz a bin, the bass would otherwise
    /// be five bands reading the same bin and moving as one block.
    private static func spectrumBins(sampleRate: Float) -> [Int] {
        let binHz = sampleRate / Float(n)
        let last = min(Float(n / 2 - 1), max(Float(spectrumCount + 1), 14000 / binHz))
        var edges = [1]
        for index in 1...spectrumCount {
            let ideal = powf(last, Float(index) / Float(spectrumCount))
            edges.append(min(n / 2, max(edges[index - 1] + 1, Int(ideal.rounded()))))
        }
        return edges
    }

    private let setup = vDSP_DFT_zrop_CreateSetup(nil, vDSP_Length(BandAnalyzer.n), .FORWARD)
    private var window = [Float](repeating: 0, count: BandAnalyzer.n)
    private var ring = [Float](repeating: 0, count: BandAnalyzer.n)
    private var ringIndex = 0
    private var ordered = [Float](repeating: 0, count: BandAnalyzer.n)
    private var inReal = [Float](repeating: 0, count: BandAnalyzer.n / 2)
    private var inImag = [Float](repeating: 0, count: BandAnalyzer.n / 2)
    private var outReal = [Float](repeating: 0, count: BandAnalyzer.n / 2)
    private var outImag = [Float](repeating: 0, count: BandAnalyzer.n / 2)
    private var magnitudes = [Float](repeating: 0, count: BandAnalyzer.n / 2)
    private var smoothed = [Float](repeating: 0, count: BandAnalyzer.bandCount)
    private var signal = false
    private var lock = os_unfair_lock()
    private var sampleRate: Float = 48000
    private var channels = 2
    private var interleaved = false

    init() {
        vDSP_hann_window(&window, vDSP_Length(Self.n), Int32(vDSP_HANN_NORM))
    }

    func configure(sampleRate: Double, channels: Int, interleaved: Bool) {
        os_unfair_lock_lock(&lock)
        self.sampleRate = Float(sampleRate)
        spectrumBins = Self.spectrumBins(sampleRate: Float(sampleRate))
        self.channels = max(1, channels)
        self.interleaved = interleaved
        os_unfair_lock_unlock(&lock)
    }

    func reset() {
        os_unfair_lock_lock(&lock)
        smoothed = [Float](repeating: 0, count: Self.bandCount)
        spectrum = [Float](repeating: 0, count: Self.spectrumCount)
        ring = [Float](repeating: 0, count: Self.n)
        ringIndex = 0
        signal = false
        os_unfair_lock_unlock(&lock)
    }

    /// The five band levels, copied out (no array changes hands with the audio thread).
    func readLevels(into values: inout [Float]) -> Bool {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        for index in 0..<min(values.count, Self.bandCount) { values[index] = smoothed[index] }
        return signal
    }

    func readSpectrum(into values: inout [Float]) -> Bool {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        for index in 0..<min(values.count, Self.spectrumCount) { values[index] = spectrum[index] }
        return signal
    }

    /// Called from the Core Audio IO thread with the tap's input buffers.
    func process(_ list: UnsafePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        guard let first = buffers.first, let base = first.mData else { return }
        os_unfair_lock_lock(&lock)
        let channels = self.channels
        let interleaved = self.interleaved
        var peak: Float = 0
        if interleaved {
            let count = Int(first.mDataByteSize) / MemoryLayout<Float>.size
            let samples = base.assumingMemoryBound(to: Float.self)
            let frames = count / channels
            for frame in 0..<frames {
                var sum: Float = 0
                for ch in 0..<channels { sum += samples[frame * channels + ch] }
                let mono = sum / Float(channels)
                ring[ringIndex] = mono
                ringIndex = (ringIndex + 1) % Self.n
                peak = max(peak, abs(mono))
            }
        } else {
            let frames = Int(first.mDataByteSize) / MemoryLayout<Float>.size
            let pointers = buffers.compactMap { $0.mData?.assumingMemoryBound(to: Float.self) }
            for frame in 0..<frames {
                var sum: Float = 0
                for p in pointers { sum += p[frame] }
                let mono = sum / Float(max(1, pointers.count))
                ring[ringIndex] = mono
                ringIndex = (ringIndex + 1) % Self.n
                peak = max(peak, abs(mono))
            }
        }
        if peak > 0.001 { signal = true }
        analyzeLocked()
        os_unfair_lock_unlock(&lock)
    }

    private func analyzeLocked() {
        guard let setup else { return }
        // Oldest → newest, windowed.
        for i in 0..<Self.n { ordered[i] = ring[(ringIndex + i) % Self.n] * window[i] }
        // Split even/odd for the real-to-complex DFT.
        for i in 0..<(Self.n / 2) {
            inReal[i] = ordered[2 * i]
            inImag[i] = ordered[2 * i + 1]
        }
        vDSP_DFT_Execute(setup, inReal, inImag, &outReal, &outImag)
        // The split-complex view must point at buffers that outlive the call (an inout `&array` doesn't).
        outReal.withUnsafeMutableBufferPointer { realPointer in
            outImag.withUnsafeMutableBufferPointer { imagPointer in
                guard let realBase = realPointer.baseAddress, let imagBase = imagPointer.baseAddress else { return }
                var split = DSPSplitComplex(realp: realBase, imagp: imagBase)
                vDSP_zvabs(&split, 1, &magnitudes, 1, vDSP_Length(Self.n / 2))
            }
        }
        var scale = 2 / Float(Self.n)          // unnormalized DFT → a full-scale sine reads ≈ 1.0 (0 dBFS)
        vDSP_vsmul(magnitudes, 1, &scale, &magnitudes, 1, vDSP_Length(Self.n / 2))
        let binHz = sampleRate / Float(Self.n)
        for band in 0..<Self.bandCount {
            let low = max(1, Int(Self.bandEdgesHz[band] / binHz))
            let high = min(Self.n / 2 - 1, max(low, Int(Self.bandEdgesHz[band + 1] / binHz)))
            var sum: Float = 0
            for bin in low...high { sum += magnitudes[bin] }
            let mean = sum / Float(high - low + 1)
            let db = 20 * log10(max(mean, 1e-6))
            let level = min(1, max(0, (db + 62) / 52))        // -62 dBFS → 0, -10 dBFS → 1
            let previous = smoothed[band]
            smoothed[band] = previous + (level - previous) * (level > previous ? 0.55 : 0.18)
        }
        // The finer bands take the loudest bin (a bass band is a single bin wide, a treble band dozens), and
        // lean the scale 3 dB per octave so that the quieter high end of music still shows.
        for band in 0..<Self.spectrumCount {
            let low = min(Self.n / 2 - 1, spectrumBins[band])
            let high = min(Self.n / 2 - 1, max(low, spectrumBins[band + 1] - 1))
            var loudest: Float = 0
            for bin in low...high { loudest = max(loudest, magnitudes[bin]) }
            let centreHz = (Float(low) * Float(high + 1)).squareRoot() * binHz
            let tilt = min(15, max(-3, 3 * log2f(centreHz / 200)))
            let db = 20 * log10(max(loudest, 1e-6)) + tilt
            let level = min(1, max(0, (db + Self.spectrumRangeDB) / Self.spectrumRangeDB))
            let previous = spectrum[band]
            spectrum[band] = previous + (level - previous) * (level > previous ? 0.6 : 0.2)
        }
    }
}
