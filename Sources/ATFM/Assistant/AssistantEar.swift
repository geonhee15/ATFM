import AVFAudio
import Accelerate
import CoreAudio
import CoreMedia
import SoundAnalysis
import Speech

/// What has been heard over the last minutes: what kind of sound it was, and the words that were said.
/// Held in memory only and forgotten after five minutes; nothing of it is written to disk.
struct EarTimeline: Equatable {
    struct Line: Equatable, Identifiable {
        var id = UUID()
        var at: Date
        var text: String
    }

    /// One listened-to stretch (a second or two): how sure the classifier was of each kind, 0…1.
    struct Mix: Equatable {
        var at: Date
        var kinds: [String: Double]
    }

    static let keeps: TimeInterval = 300
    /// A kind counts from this certainty on.
    static let floor = 0.25

    private(set) var lines: [Line] = []
    private(set) var mixes: [Mix] = []
    private(set) var lastSound: Date?

    mutating func heard(kinds: [String: Double], at now: Date) {
        mixes.append(Mix(at: now, kinds: kinds))
        if kinds.contains(where: { $0.value >= Self.floor && !Self.silent.contains($0.key) }) { lastSound = max(lastSound ?? now, now) }
        trim(at: now)
    }

    mutating func said(_ text: String, at now: Date) {
        let text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 2 else { return }
        lines.append(Line(at: now, text: String(text.prefix(600))))
        lastSound = max(lastSound ?? now, now)
        trim(at: now)
    }

    mutating func trim(at now: Date) {
        let limit = now.addingTimeInterval(-Self.keeps)
        if let first = lines.first, first.at < limit { lines.removeAll { $0.at < limit } }
        if let first = mixes.first, first.at < limit { mixes.removeAll { $0.at < limit } }
    }

    mutating func clear() { self = EarTimeline() }

    /// Letters said since a moment.
    func words(since: Date) -> Int { lines.reduce(0) { $0 + ($1.at > since ? $1.text.count : 0) } }

    func sounded(within seconds: TimeInterval, at now: Date) -> Bool { lastSound.map { now.timeIntervalSince($0) <= seconds } ?? false }

    /// The kinds heard since a moment, the most present first, each with its share of the time 0…1.
    func kinds(since: Date, now: Date) -> [(name: String, share: Double)] {
        let window = mixes.filter { $0.at > since && $0.at <= now }
        guard !window.isEmpty else { return [] }
        // Counted by the name shown: "speech" and "whispering" are both 말소리, and count once a window.
        var sums: [String: Double] = [:]
        for mix in window {
            var present = Set<String>()
            for (kind, value) in mix.kinds where value >= Self.floor && !Self.silent.contains(kind) { present.insert(Self.name(kind)) }
            for name in present { sums[name, default: 0] += 1 }
        }
        var found: [(name: String, share: Double)] = []
        for (name, count) in sums {
            let share = count / Double(window.count)
            if share >= 0.15 { found.append((name: name, share: share)) }
        }
        found.sort { a, b in a.share != b.share ? a.share > b.share : a.name < b.name }
        return Array(found.prefix(4))
    }

    /// For the tab: "말소리 · 음악", or nil when it has been quiet.
    func headline(at now: Date) -> String? {
        guard sounded(within: 6, at: now) else { return nil }
        let found = kinds(since: now.addingTimeInterval(-8), now: now).prefix(2).map(\.name)
        return found.isEmpty ? "소리" : found.joined(separator: " · ")
    }

    /// For Claude: what was heard since a moment, as text. Nil when there was nothing.
    func report(since: Date, now: Date, limit: Int = 1200) -> String? {
        let found = kinds(since: since, now: now)
        let said = lines.filter { $0.at > since }
        guard !found.isEmpty || !said.isEmpty else { return nil }
        let seconds = max(1, Int(now.timeIntervalSince(since).rounded()))
        let span = seconds >= 120 ? "\(seconds / 60)분" : "\(seconds)초"
        var out: [String] = []
        if found.isEmpty {
            out.append("소리 (지난 \(span)): 말소리")
        } else {
            out.append("소리 (지난 \(span)): " + found.map { "\($0.name)\($0.share >= 0.6 ? "(대부분)" : $0.share < 0.3 ? "(잠깐)" : "")" }.joined(separator: ", "))
        }
        if !said.isEmpty {
            out.append("받아 적은 말 (기계가 받아 적어서 틀린 낱말이 있을 수 있음):")
            var rows: [String] = [], used = 0
            for line in said.reversed() {                   // the newest are kept when there is too much
                guard used + line.text.count <= limit || rows.isEmpty else { break }
                rows.append("- \(Self.clock.string(from: line.at)) \(String(line.text.prefix(limit)))")
                used += line.text.count
            }
            if rows.count < said.count { out.append("- (앞부분 \(said.count - rows.count)줄은 줄임)") }
            out.append(contentsOf: rows.reversed())
        }
        return out.joined(separator: "\n")
    }

    private static let clock: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "HH:mm:ss"
        return format
    }()

    /// The time of day to the second: what the feed and the ear stamp things with.
    static func second(_ date: Date) -> String { clock.string(from: date) }

    /// What the classifier calls no sound at all.
    static let silent: Set<String> = ["silence"]

    /// The classifier's names in Korean; the rest go through as they are.
    static func name(_ kind: String) -> String {
        if let known = names[kind] { return known }
        if kind.contains("music") || musical.contains(where: { kind.contains($0) }) { return "음악" }
        if kind.contains("sing") || kind.contains("choir") || kind == "rapping" || kind == "humming" { return "노래" }
        if kind.contains("speech") || kind == "whispering" || kind == "shout" || kind == "yell" || kind == "children_shouting" { return "말소리" }
        if kind.contains("laugh") || kind == "giggling" || kind == "chuckle_chortle" || kind == "snicker" { return "웃음" }
        if kind.contains("alarm") || kind.contains("siren") || kind.contains("beep") || kind.contains("bell") || kind.contains("ring") { return "알림음" }
        return kind.replacingOccurrences(of: "_", with: " ")
    }

    private static let musical = ["guitar", "piano", "drum", "violin", "bass", "synth", "orchestra", "trumpet", "flute", "saxophone", "organ", "cello", "harp", "banjo", "ukulele", "percussion", "cymbal", "keyboard_musical"]
    private static let names: [String: String] = [
        "speech": "말소리", "music": "음악", "singing": "노래", "applause": "박수", "clapping": "박수", "cheering": "환호", "crowd": "사람들 소리",
        "typing": "타자 소리", "typing_computer_keyboard": "타자 소리", "click": "딸깍 소리", "noise": "잡음", "static": "잡음", "white_noise": "잡음",
        "crying_sobbing": "울음", "cough": "기침", "dog_bark": "개 짖는 소리", "telephone_ringing": "전화벨", "gunshot_gunfire": "총소리", "explosion": "폭발음",
        "engine": "엔진 소리", "rain": "빗소리", "wind": "바람 소리", "water": "물소리", "footsteps": "발소리", "knock": "노크 소리", "door": "문 소리",
    ]
}

/// Whether the words in the sound can be written down, and why not.
enum SpeechState: Equatable, Sendable {
    /// Not asked for.
    case off
    /// Needs macOS 26.
    case old
    /// This Mac or this language cannot.
    case unsupported
    /// The language's model is not on this Mac yet.
    case missing
    case downloading(Double)
    case ready
    case failed(String)
}

/// The languages words can be written down in.
enum EarLanguage: String, CaseIterable, Identifiable {
    case korean = "ko-KR", english = "en-US", japanese = "ja-JP"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .korean: return "한국어"
        case .english: return "English"
        case .japanese: return "日本語"
        }
    }

    /// From a word for it, as a model would write one: "ko", "en-US", "日本語".
    init?(word: String) {
        let word = word.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !word.isEmpty else { return nil }
        if word.hasPrefix("ko") || word.contains("한국") { self = .korean }
        else if word.hasPrefix("en") || word.contains("영어") { self = .english }
        else if word.hasPrefix("ja") || word.hasPrefix("jp") || word.contains("일본") || word.contains("日本") { self = .japanese }
        else { return nil }
    }

    static var standard: EarLanguage {
        switch Locale.current.language.languageCode?.identifier {
        case "ko": return .korean
        case "ja": return .japanese
        default: return .english
        }
    }
}

/// Listens to what the Mac is playing — the sound that comes with the live feed — and makes text of it on the
/// Mac itself: what kind of sound it is (Apple's sound classifier) and, when somebody speaks, what is said
/// (Apple's on-device transcriber, macOS 26). Claude never gets the sound, only that text.
///
/// Silence costs nothing: the classifier only runs while there is sound, the transcriber only while the
/// classifier hears speech. It does not listen while another app records from the microphone (a call, a
/// meeting, a voice memo: other people's words), nor while an app the user left out is the one making sound.
final class AssistantEar: NSObject, SNResultsObserving, @unchecked Sendable {
    enum Event: Sendable {
        case kinds([String: Double])
        case said(String)
        case speech(SpeechState)
        /// Why it is not listening right now (nil: it is).
        case paused(String?)
    }

    /// Below this the Mac is as good as silent (dB of full scale).
    static let quiet: Float = -52
    /// The classifier hears speech from this certainty on …
    static let speechOn = 0.4
    /// … and it is over when it stays below this for three stretches.
    static let speechOff = 0.2
    /// Sound kept from before speech was noticed, so its first words are not lost.
    static let preRoll = 3.0

    /// Every event comes on the ear's own queue.
    var onEvent: (@Sendable (Event) -> Void)?

    private let queue = DispatchQueue(label: "com.geonhee.atfm.ear", qos: .utility)
    private var analyzer: SNAudioStreamAnalyzer?
    private var analyzerFormat: AVAudioFormat?
    private var position: AVAudioFramePosition = 0
    private var lastLoud = Date.distantPast
    private var lastCheck = Date.distantPast
    private var pausedFor: String?
    private var hidden: Set<String> = []

    private var writes = false
    private var language = EarLanguage.standard
    private var writer: AnyObject?              // SpeechWriter, macOS 26
    private var state = SpeechState.off
    private var feeding = false
    private var dullStretches = 0
    private var roll: [AVAudioPCMBuffer] = []
    private var rollFrames = 0
    private var generation = 0

    /// What to listen for. `writes`: also write down what is said.
    func configure(writes: Bool, language: EarLanguage, hidden: Set<String>) {
        queue.async {
            self.hidden = hidden
            guard writes != self.writes || language != self.language || (writes && self.writer == nil && self.state != .missing) else { return }
            self.writes = writes
            self.language = language
            self.restartWriter()
        }
    }

    /// The feed stopped: everything in progress is let go.
    func reset() {
        queue.async {
            self.analyzer = nil
            self.analyzerFormat = nil
            self.stopFeeding()
            self.roll = []
            self.rollFrames = 0
            self.pausedFor = nil
        }
    }

    func take(_ buffer: AVAudioPCMBuffer) { queue.async { self.process(buffer) } }

    // MARK: Sound

    static func level(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return -160 }
        var rms: Float = 0
        vDSP_rmsqv(data[0], 1, &rms, vDSP_Length(buffer.frameLength))
        return rms > 0 ? 20 * log10(rms) : -160
    }

    private func process(_ buffer: AVAudioPCMBuffer) {
        let now = Date()
        if now.timeIntervalSince(lastCheck) >= 1 {
            lastCheck = now
            setPaused(Self.reasonNotToListen(hidden: hidden))
        }
        guard pausedFor == nil else { return }
        if Self.level(buffer) > Self.quiet { lastLoud = now }
        let sounding = now.timeIntervalSince(lastLoud) < 1.2
        if !sounding {
            if feeding, now.timeIntervalSince(lastLoud) > 4 { stopFeeding() }
            if !feeding { return }
        }
        if sounding { classify(buffer) }
        if feeding { feed(buffer) } else { remember(buffer) }
    }

    private func setPaused(_ reason: String?) {
        guard reason != pausedFor else { return }
        pausedFor = reason
        if reason != nil {
            stopFeeding()
            roll = []
            rollFrames = 0
        }
        onEvent?(.paused(reason))
    }

    static func reasonNotToListen(hidden: Set<String>) -> String? {
        reasonNotToListen(AudioProcesses.list(), hidden: hidden, me: ProcessInfo.processInfo.processIdentifier, mine: Bundle.main.bundleIdentifier)
    }

    /// What plays during a call is somebody else talking, so it is not listened to: another app has the
    /// microphone (a call, a meeting, a recording). Apple's own listeners — the wake word, dictation — only take
    /// the microphone in and are no call; one that takes it in and plays as well (FaceTime, a call in Safari) is.
    /// ATFM's own sound features read the output the same way a recorder would and do not count. Nor is it
    /// listened to while an app that is not to be looked at is the one playing.
    static func reasonNotToListen(_ processes: [AudioProcess], hidden: Set<String>, me: pid_t, mine: String?) -> String? {
        for process in processes where process.pid != me && (mine == nil || process.bundleID != mine) {
            let bundle = process.bundleID ?? ""
            if process.isRunningInput {
                let system = bundle.isEmpty || bundle.hasPrefix("com.apple.")
                if !system || process.isRunningOutput { return "다른 앱이 마이크를 쓰는 중이라 듣지 않아요 (통화 · 회의 · 녹음)" }
            }
            if process.isRunningOutput, hidden.contains(where: { bundle == $0 || bundle.hasPrefix($0 + ".") }) { return "안 보는 앱이 소리를 내는 중이라 듣지 않아요" }
        }
        return nil
    }

    private func classify(_ buffer: AVAudioPCMBuffer) {
        if analyzer == nil || analyzerFormat != buffer.format {
            let analyzer = SNAudioStreamAnalyzer(format: buffer.format)
            guard let request = try? SNClassifySoundRequest(classifierIdentifier: .version1) else { return }
            request.windowDuration = Self.window(for: request, wanted: 1.5)
            request.overlapFactor = 0
            guard (try? analyzer.add(request, withObserver: self)) != nil else { return }
            self.analyzer = analyzer
            analyzerFormat = buffer.format
            position = 0
        }
        analyzer?.analyze(buffer, atAudioFramePosition: position)
        position += AVAudioFramePosition(buffer.frameLength)
    }

    static func window(for request: SNClassifySoundRequest, wanted: Double) -> CMTime {
        var seconds = wanted
        switch request.windowDurationConstraint {
        case .durationRange(let range):
            seconds = min(max(wanted, range.start.seconds), range.end.seconds)
        case .enumeratedDurations(let choices):
            seconds = choices.map(\.seconds).min { abs($0 - wanted) < abs($1 - wanted) } ?? wanted
        @unknown default:
            break
        }
        return CMTime(seconds: seconds, preferredTimescale: 48_000)
    }

    /// The four kinds the classifier is surest of, by its own names.
    static func top(_ result: SNClassificationResult) -> [String: Double] {
        var kinds: [String: Double] = [:]
        for found in result.classifications.prefix(4) where found.confidence >= 0.1 { kinds[found.identifier] = found.confidence }
        return kinds
    }

    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let result = result as? SNClassificationResult else { return }
        let kinds = Self.top(result), speech = result.classification(forIdentifier: "speech")?.confidence ?? 0
        queue.async {
            guard self.pausedFor == nil else { return }
            self.onEvent?(.kinds(kinds))
            self.heardSpeech(speech)
        }
    }

    // MARK: Words

    private func heardSpeech(_ certainty: Double) {
        guard writes, writer != nil else { return }
        if !feeding {
            if certainty >= Self.speechOn { startFeeding() }
        } else if certainty < Self.speechOff {
            dullStretches += 1
            if dullStretches >= 3 { stopFeeding() }
        } else {
            dullStretches = 0
        }
    }

    private func remember(_ buffer: AVAudioPCMBuffer) {
        guard writes, writer != nil else { return }
        roll.append(buffer)
        rollFrames += Int(buffer.frameLength)
        let most = Int(Self.preRoll * buffer.format.sampleRate)
        while rollFrames > most, let first = roll.first {
            rollFrames -= Int(first.frameLength)
            roll.removeFirst()
        }
    }

    private func startFeeding() {
        feeding = true
        dullStretches = 0
        for buffer in roll { feed(buffer) }
        roll = []
        rollFrames = 0
    }

    private func stopFeeding() {
        guard feeding else { return }
        feeding = false
        if #available(macOS 26.0, *), let writer = writer as? SpeechWriter { writer.pause() }
    }

    private func feed(_ buffer: AVAudioPCMBuffer) {
        if #available(macOS 26.0, *), let writer = writer as? SpeechWriter { writer.feed(buffer) }
    }

    private func setState(_ next: SpeechState) {
        guard next != state else { return }
        state = next
        onEvent?(.speech(next))
    }

    private func restartWriter() {
        generation += 1
        let mine = generation
        feeding = false
        if #available(macOS 26.0, *) {
            (writer as? SpeechWriter)?.stop()
            writer = nil
            guard writes else { return setState(.off) }
            let language = language
            Task {
                let (found, locale) = await SpeechWriter.check(Locale(identifier: language.rawValue))
                var made: SpeechWriter?
                var state = found
                if found == .ready, let locale {
                    let writer = SpeechWriter(locale: locale)
                    writer.onLine = { [weak self] text in self?.queue.async { if self?.generation == mine { self?.onEvent?(.said(text)) } } }
                    writer.onFail = { [weak self] words in self?.queue.async { if self?.generation == mine { self?.writer = nil; self?.feeding = false; self?.setState(.failed(words)) } } }
                    do { try await writer.start(); made = writer } catch { state = .failed("받아 적기를 시작하지 못했어요") }
                }
                let ready = made
                self.queue.async {
                    guard self.generation == mine else { ready?.stop(); return }
                    self.writer = ready
                    self.setState(state)
                }
            }
        } else {
            writer = nil
            setState(writes ? .old : .off)
        }
    }

    /// "받기" in the tab: fetches the language's model from Apple, then starts writing down.
    func installLanguage() {
        queue.async {
            guard self.writes, self.state == .missing || { if case .failed = self.state { return true } else { return false } }() else { return }
            let mine = self.generation, language = self.language
            self.setState(.downloading(0))
            if #available(macOS 26.0, *) {
                Task {
                    do {
                        try await SpeechWriter.install(Locale(identifier: language.rawValue)) { [weak self] done in
                            self?.queue.async { if self?.generation == mine, case .downloading = self?.state { self?.setState(.downloading(done)) } }
                        }
                        self.queue.async { if self.generation == mine { self.restartWriter() } }
                    } catch {
                        self.queue.async { if self.generation == mine { self.setState(.failed("모델을 받지 못했어요")) } }
                    }
                }
            }
        }
    }
}

/// Writes down what is said, on this Mac, with the system's transcriber (macOS 26).
@available(macOS 26.0, *)
final class SpeechWriter: @unchecked Sendable {
    var onLine: (@Sendable (String) -> Void)?
    /// What is being said right now, as far as it is written down: replaced by the next draft, then by a line.
    /// Only a writer made with `drafts` sends these (the live bar's, which shows the words while they are spoken).
    var onDraft: (@Sendable (String) -> Void)?
    var onFail: (@Sendable (String) -> Void)?

    private let transcriber: SpeechTranscriber
    private let analyzer: SpeechAnalyzer
    private let lock = NSLock()
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var format: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var reader: Task<Void, Never>?

    private static func module(_ locale: Locale, drafts: Bool = false) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: drafts ? [.volatileResults] : [], attributeOptions: [])
    }

    /// Whether this language can be written down here, and under which of the system's names for it.
    static func check(_ locale: Locale) async -> (SpeechState, Locale?) {
        guard SpeechTranscriber.isAvailable, let match = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { return (.unsupported, nil) }
        switch await AssetInventory.status(forModules: [module(match)]) {
        case .installed: return (.ready, match)
        case .downloading: return (.downloading(0), match)
        case .supported: return (.missing, match)
        default: return (.unsupported, nil)
        }
    }

    static func install(_ locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let match = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { throw CocoaError(.featureUnsupported) }
        guard let request = try await AssetInventory.assetInstallationRequest(supporting: [module(match)]) else { return }
        let watch = request.progress.observe(\.fractionCompleted) { made, _ in progress(made.fractionCompleted) }
        defer { watch.invalidate() }
        try await request.downloadAndInstall()
    }

    init(locale: Locale, drafts: Bool = false) {
        transcriber = Self.module(locale, drafts: drafts)
        analyzer = SpeechAnalyzer(modules: [transcriber])
    }

    func start() async throws {
        let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber])
        let (stream, input) = AsyncStream<AnalyzerInput>.makeStream()
        lock.withLock {
            self.format = format
            self.input = input
        }
        let results = transcriber.results
        reader = Task { [weak self] in
            do {
                for try await result in results {
                    let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { continue }
                    if result.isFinal { self?.onLine?(text) } else { self?.onDraft?(text) }
                }
            } catch {
                if !Task.isCancelled { self?.onFail?("받아 적다가 멈췄어요") }
            }
        }
        try await analyzer.start(inputSequence: stream)
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        let (input, format) = lock.withLock { (self.input, self.format) }
        guard let input else { return }
        guard let format, format != buffer.format else {
            input.yield(AnalyzerInput(buffer: buffer))
            return
        }
        if converter == nil || converter?.inputFormat != buffer.format { converter = AVAudioConverter(from: buffer.format, to: format) }
        let room = AVAudioFrameCount(Double(buffer.frameLength) * format.sampleRate / buffer.format.sampleRate) + 32
        guard let converter, let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: room) else { return }
        var given = false
        var problem: NSError?
        converter.convert(to: out, error: &problem) { _, status in
            if given {
                status.pointee = .noDataNow
                return nil
            }
            given = true
            status.pointee = .haveData
            return buffer
        }
        if problem == nil, out.frameLength > 0 { input.yield(AnalyzerInput(buffer: out)) }
    }

    /// The speech is over for now: what has been said so far is finished and handed over.
    func pause() {
        let analyzer = analyzer
        Task { try? await analyzer.finalize(through: nil) }
    }

    func stop() {
        let input = lock.withLock { () -> AsyncStream<AnalyzerInput>.Continuation? in
            let input = self.input
            self.input = nil
            return input
        }
        input?.finish()
        let analyzer = analyzer, reader = reader
        Task {
            await analyzer.cancelAndFinishNow()
            reader?.cancel()
        }
    }

    /// All the sound has been given: it is written down to the end, and the writer is done. Comes back when the
    /// last line is out — or after `seconds`, with what there is by then.
    func finish(within seconds: Double) async {
        let input = lock.withLock { () -> AsyncStream<AnalyzerInput>.Continuation? in
            let input = self.input
            self.input = nil
            return input
        }
        input?.finish()
        let analyzer = analyzer, reader = reader
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let once = Once { done.resume() }
            Task {
                try? await analyzer.finalizeAndFinishThroughEndOfInput()
                await reader?.value
                once.fire()
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(max(1, seconds) * 1_000_000_000))
                guard once.fire() else { return }
                reader?.cancel()
                await analyzer.cancelAndFinishNow()
            }
        }
    }

    /// Something that happens once, whoever gets there first.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var body: (() -> Void)?
        init(_ body: @escaping () -> Void) { self.body = body }

        /// True for the one who did it.
        @discardableResult func fire() -> Bool {
            let body = lock.withLock { () -> (() -> Void)? in
                let body = self.body
                self.body = nil
                return body
            }
            body?()
            return body != nil
        }
    }
}
