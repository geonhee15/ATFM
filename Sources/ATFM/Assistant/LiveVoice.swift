import AVFoundation
import CoreAudio

/// How long a silence ends what the user was saying.
enum VoicePatience: String, CaseIterable, Identifiable {
    case short, normal, long

    var id: String { rawValue }
    var title: String {
        switch self {
        case .short: return "짧게"
        case .normal: return "보통"
        case .long: return "길게"
        }
    }
    var seconds: Double {
        switch self {
        case .short: return 0.55
        case .normal: return 0.85
        case .long: return 1.4
        }
    }
}

/// What to do with what the microphone hears while the Mac itself is playing something out loud (a video, a
/// lecture): most of it is not the user then.
enum LoudMode: String, CaseIterable, Identifiable {
    /// The Mac's own sound is taken out of what the microphone hears: the user's voice is what is left.
    case separate
    case call, all, none

    var id: String { rawValue }
    var title: String {
        switch self {
        case .separate: return "내 목소리만 가려 듣기"
        case .call: return "\"클로드\"라고 부를 때만"
        case .all: return "다 듣기"
        case .none: return "듣지 않기"
        }
    }

    var about: String {
        switch self {
        case .separate: return "맥에서 나는 소리(영상 · 음악)는 덜어 내고 내 목소리만 들어요. 맥의 소리는 덜어 내는 데만 쓰고(최근 45초만 메모리에 둬요), 그 소리에 대해 물을 때만 맥 안에서 받아 적어요. 맥의 소리를 읽으려면 macOS가 \"시스템 오디오 녹음\" 권한을 한 번 물을 수 있어요. 권한이 없거나 소리를 읽지 못하면 \"클로드\"라고 부를 때만 들어요."
        case .call: return "맥에서 소리가 나는 동안에는 \"클로드\"라고 부른 말만 받아요."
        case .all: return "맥에서 소리가 나도 들리는 말을 모두 받아요. 영상 속의 말에 반응할 수 있어요."
        case .none: return "맥에서 소리가 나는 동안에는 마이크를 듣지 않아요."
        }
    }
}

/// Where the Mac's sound comes out.
enum VoiceRoute {
    /// Whether what the Mac plays can reach its own microphone: not when it goes to headphones (something in the
    /// built-in jack, or Bluetooth). Unknown counts as out loud.
    static func playsAloud() -> Bool {
        guard let device = AudioProcesses.defaultOutputDevice() else { return true }
        func number(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> UInt32? {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectHasProperty(device.id, &address) else { return nil }
            var value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
            return AudioObjectGetPropertyData(device.id, &address, 0, nil, &size, &value) == noErr ? value : nil
        }
        let transport = number(kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal)
        if transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE { return false }
        // The built-in output with something in the jack reads 'hdpn'.
        if transport == kAudioDeviceTransportTypeBuiltIn, number(kAudioDevicePropertyDataSource, kAudioObjectPropertyScopeOutput) == 0x6864_706E { return false }
        return true
    }

    /// Nothing comes out although something plays: the output is muted, or turned all the way down.
    static func isSilenced() -> Bool {
        guard let device = AudioProcesses.defaultOutputDevice() else { return false }
        var mute = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var muted: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectHasProperty(device.id, &mute), AudioObjectGetPropertyData(device.id, &mute, 0, nil, &size, &muted) == noErr, muted != 0 { return true }
        // 'vmvc': the volume as the menu bar shows it.
        var volume = AudioObjectPropertyAddress(mSelector: 0x766D_7663, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
        var value: Float32 = 1
        size = UInt32(MemoryLayout<Float32>.size)
        if AudioObjectHasProperty(device.id, &volume), AudioObjectGetPropertyData(device.id, &volume, 0, nil, &size, &value) == noErr, value < 0.005 { return true }
        return false
    }

    /// The Mac's sound reaches its microphone, and from where: the device it comes out of, by the system's own
    /// name for it. Nil when it does not (headphones, muted). What was learned about one way out is no use for
    /// another; the name never leaves the app's memory.
    static func room() -> String? {
        guard playsAloud(), !isSilenced() else { return nil }
        return AudioProcesses.defaultOutputDevice()?.uid ?? "?"
    }
}

/// Whose turn it is to talk, from how loud the microphone is and what the transcriber has written so far.
///
/// No clock of its own and no I/O: time is the length of the sound it was given, so the same sound always gives
/// the same turns. The transcriber is only fed while somebody speaks (`begin` … `say`/`drop`); a quiet room costs
/// one loudness measurement per buffer and nothing else.
struct VoiceTurns {
    struct Settings: Equatable {
        /// Silence after speech that ends it.
        var endPause = VoicePatience.normal.seconds
        /// The quietest a voice is taken to be, in dB below full scale.
        var floor: Float = -44
        /// How far above the room's own noise a voice has to be.
        var margin: Float = 9
        /// Loud for this long: somebody is speaking (a click or a key is shorter).
        var attack = 0.09
        /// After the end: how long the transcriber gets to hand over the last words.
        var grace = 1.3
        /// Final texts stop coming for this long: that was all of it.
        var settle = 0.18
        /// Nobody talks to a bar for longer than this in one breath.
        var longest = 45.0
        /// A short burst of sound needs this much voice in it (seconds) to be an utterance: a tap on the desk, a
        /// puff of air and a key have none, whatever the transcriber makes of them.
        var voicedLeast = 0.1
        /// Sounds that are loud for longer than this in all are not judged by that: a whisper has no pitch either.
        var burst = 1.0
        /// Words that are plainly a finished request ("…해 줘") are not waited on for the whole pause.
        var hurries = true
    }

    enum Command: Equatable {
        /// Speech began: feed the transcriber, starting a little before now.
        case begin
        /// Speech ended: have the transcriber finish what it has.
        case finalize
        /// It had not ended after all: the speaker went on after a breath.
        case resume
        /// What has been written down so far, for the bar.
        case draft(String)
        /// A whole utterance.
        case say(String)
        /// It began and came to nothing (a cough, a door).
        case drop
    }

    private enum State { case idle, speaking, closing }

    var settings: Settings
    private(set) var clock = 0.0
    private var state = State.idle
    /// The room: follows the quiet stretches slowly.
    private(set) var noise: Float = -60
    private var loudFor = 0.0
    private var lastLoud = 0.0
    private var beganAt = 0.0
    private var closingSince = 0.0
    private var lastFinal: Double?
    private var finals: [String] = []
    private var volatile = ""
    /// The utterance was ended for its length: what is said next is a new one.
    private var capped = false
    /// How loud the last second and a bit were: the quietest moment in it is the room, whatever else goes on.
    private var recent: [(at: Double, level: Float)] = []
    /// How much voice there was in the loud stretch that may become an utterance, and in the utterance itself.
    private var voicedRun = 0.0
    private var voicedTotal = 0.0
    /// For how long the utterance was loud, its pauses left out.
    private var loudTotal = 0.0
    /// Whether anybody measured that for this utterance.
    private var judged = false
    /// What is written down so far reads as a finished request.
    private var hurried = false
    /// The silence that ended the last utterance, in seconds.
    private(set) var lastPause = 0.0

    init(settings: Settings = Settings()) { self.settings = settings }

    /// What is written down of the utterance under way.
    var draft: String { text }
    /// The silence that ends the utterance as it stands: shorter once it reads as a finished request.
    var pause: Double { hurried && settings.hurries ? max(0.4, settings.endPause * 0.6) : settings.endPause }

    var threshold: Float { max(settings.floor, noise + settings.margin) }
    var isIdle: Bool { state == .idle }
    /// Sound is wanted by the transcriber right now.
    var isFeeding: Bool { state != .idle }

    private var text: String {
        (finals + [volatile]).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// One buffer of sound: its loudness (dB below full scale), how long it is, and — where it was measured — how
    /// many seconds of it had a voice's pitch.
    mutating func level(_ decibels: Float, seconds: Double, voiced: Double? = nil) -> [Command] {
        clock += seconds
        recent.append((clock, decibels))
        if let first = recent.first, clock - first.at > 1.2 { recent.removeAll { clock - $0.at > 1.2 } }
        let loud = decibels > threshold
        switch state {
        case .idle:
            if loud {
                loudFor += seconds
                voicedRun += voiced ?? 0
            } else {
                loudFor = 0
                voicedRun = 0
                noise += (max(-80, decibels) - noise) * Float(min(1, seconds / 1.5))
            }
            guard loudFor >= settings.attack else { return [] }
            state = .speaking
            beganAt = clock
            lastLoud = clock
            loudFor = 0
            voicedTotal = voicedRun
            voicedRun = 0
            loudTotal = settings.attack
            judged = voiced != nil
            finals = []
            volatile = ""
            lastFinal = nil
            hurried = false
            return [.begin]
        case .speaking:
            // Sound that goes on and on without the transcriber making a word of it is the room, not a voice (a
            // fan, a hum, rain): the room's level follows its quietest moments up, and the "speech" ends by itself.
            if text.isEmpty, clock - beganAt > 1.2, let quietest = recent.map(\.level).min(), quietest > noise {
                noise += (quietest - noise) * Float(min(1, seconds))
            }
            if decibels > threshold - 4 {
                lastLoud = clock
                loudTotal += seconds
            }
            voicedTotal += voiced ?? 0
            let tooLong = clock - beganAt >= settings.longest
            guard clock - lastLoud >= pause || tooLong else { return [] }
            lastPause = clock - lastLoud
            state = .closing
            capped = tooLong
            closingSince = clock
            loudFor = 0
            return [.finalize]
        case .closing:
            // Went on talking after a pause that was only a breath: it is still the same utterance.
            voicedTotal += voiced ?? 0
            if loud {
                loudFor += seconds
                loudTotal += seconds
            } else {
                loudFor = 0
                noise += (max(-80, decibels) - noise) * Float(min(1, seconds / 1.5))
            }
            if loudFor >= settings.attack, !capped, lastFinal == nil || text.isEmpty {
                state = .speaking
                lastLoud = clock
                loudFor = 0
                return [.resume]
            }
            if let lastFinal, clock - lastFinal >= settings.settle { return finish() }
            if clock - closingSince >= settings.grace { return finish() }
            return []
        }
    }

    /// What the transcriber wrote: a draft of the part still being said (it replaces the draft before it), or a
    /// part that will not change any more.
    mutating func heard(_ words: String, final: Bool) -> [Command] {
        guard state != .idle else { return [] }           // a straggler from an utterance that is over
        if final {
            finals.append(words)
            volatile = ""
            if state == .closing { lastFinal = clock }
        } else {
            volatile = words
        }
        hurried = VoiceWords.isRequest(text)
        return [.draft(text)]
    }

    /// Forget what is going on (the microphone was taken away, the bar went to sleep).
    mutating func reset() {
        state = .idle
        capped = false
        loudFor = 0
        voicedRun = 0
        voicedTotal = 0
        finals = []
        volatile = ""
        lastFinal = nil
        hurried = false
    }

    private mutating func finish() -> [Command] {
        var said = text
        // A short burst with no voice in it: whatever was written down, nobody said it.
        if judged, loudTotal < settings.burst, voicedTotal < settings.voicedLeast { said = "" }
        voicedTotal = 0
        state = .idle
        capped = false
        finals = []
        volatile = ""
        lastFinal = nil
        loudFor = 0
        hurried = false
        return said.isEmpty ? [.drop] : [.say(said)]
    }
}

/// The few words that are answered on the Mac itself, before any model hears them: stop, yes, no.
enum VoiceWords {
    enum Verdict: Equatable { case yes, no, other }

    private static let stops: Set<String> = ["멈춰", "멈춰줘", "멈춰봐", "그만", "그만해", "그만해줘", "스톱", "정지", "취소", "취소해", "취소해줘", "하지마", "stop", "cancel", "stopit"]
    private static let yeses: Set<String> = ["응", "어", "네", "예", "그래", "좋아", "해", "해줘", "해도돼", "허락", "허락해", "허락할게", "진행해", "계속해", "맞아", "오케이", "ㅇㅇ",
                                              "yes", "yeah", "yep", "ok", "okay", "sure", "doit", "goahead"]
    private static let noes: Set<String> = ["아니", "아니야", "아니요", "아뇨", "안돼", "하지마", "취소", "취소해", "싫어", "됐어", "멈춰", "그만", "no", "nope", "dont", "cancel", "stop"]

    /// The names the bar answers to, as the transcriber may write them.
    private static let names = ["클로드", "끌로드", "클로우드", "클라우드", "클로디", "claude", "cloud"]

    /// The utterance calls the bar by name.
    static func calls(_ text: String) -> Bool {
        let plain = plain(text)
        return names.contains { plain.contains($0) }
    }

    /// Lower case, without spaces and punctuation: "그만 해 줘." → "그만해줘".
    static func plain(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || (0x3131...0x318E).contains($0.value) })
    }

    /// What a transcriber makes of a cough, a hum or a breath: a syllable or two that asks for nothing.
    private static let hums: Set<Character> = ["음", "어", "아", "흠", "으", "에", "오", "우", "하", "허", "흐", "응", "엉", "앗", "헉", "쯧", "읏", "ㅎ", "ㅋ", "ㅇ"]
    private static let humWords: Set<String> = ["hm", "hmm", "hmmm", "mm", "mmm", "mhm", "um", "umm", "uh", "uhh", "ah", "ahh", "oh", "ohh", "eh", "huh", "ha", "haha"]

    /// Too little to be a request: one syllable, or nothing but humming. (Yes, no and stop are asked about first.)
    static func isNoise(_ text: String) -> Bool {
        let plain = plain(text)
        if plain.count < 2 { return true }
        if humWords.contains(plain) { return true }
        return plain.count <= 4 && plain.allSatisfy { hums.contains($0) }
    }

    /// Short, and nothing but "stop": a sentence that merely has the word in it is a request like any other.
    static func isStop(_ text: String) -> Bool {
        let plain = plain(text)
        return !plain.isEmpty && plain.count <= 8 && stops.contains(plain)
    }

    private static let corrections = ["아니", "아냐", "그거말고", "그게아니라", "그말고", "말고", "잠깐", "잠시", "다시", "대신", "그리고", "아그리고", "근데", "wait", "actually", "instead", "nonot"]

    /// Begins the way a correction of something under way does: "아니 그거 말고 두 번째", "잠깐 그 전에 …",
    /// "그리고 제목도 …". While a task is under way such words are the user's, about that task.
    static func isCorrection(_ text: String) -> Bool {
        let plain = plain(text)
        return plain.count >= 5 && corrections.contains { plain.hasPrefix($0) }
    }

    /// The endings of a sentence that asks somebody to do something, as it is said to an assistant.
    private static let asks = ["해주세요", "해줄래요", "주세요", "줄래요", "줄래", "줘봐", "줘요", "줘라", "주라", "줘", "해봐", "해봐요"]

    /// Plainly a finished request: it ends the way a request to do something ends. ("사파리 열어 줘" does;
    /// "사파리 열어" may still be going on, and "그거 어디 있어?" may be for anybody.) Used to stop waiting for more
    /// words sooner, and to take a plain request without first asking a model whose words they were.
    static func isRequest(_ text: String) -> Bool {
        let plain = plain(text)
        guard plain.count >= 4 else { return false }
        return asks.contains { plain.hasSuffix($0) }
    }

    static func verdict(_ text: String) -> Verdict {
        let plain = plain(text)
        guard !plain.isEmpty, plain.count <= 8 else { return .other }
        if yeses.contains(plain) { return .yes }
        if noes.contains(plain) { return .no }
        return .other
    }
}

/// How much of an utterance was the Mac's own sound: the microphone's power while somebody (or something) was
/// as loud as a voice, and the part of it the Mac's sound accounts for. The pause after the words does not
/// count — that belongs to the Mac anyway — and what was loud just before the utterance was noticed does.
struct MacShare {
    private var lately: [(raw: Float, mac: Float, loud: Bool)] = []
    private var counting = false
    private var raw: Float = 0
    private var mac: Float = 0

    /// One buffer: the microphone's power, the Mac's part of it, and whether what is left is as loud as a voice.
    mutating func add(raw: Float, mac: Float, loud: Bool) {
        if counting, loud {
            self.raw += raw
            self.mac += mac
        }
        lately.append((raw, mac, loud))
        if lately.count > 6 { lately.removeFirst() }
    }

    /// An utterance began, a few buffers ago.
    mutating func begin() {
        counting = true
        raw = 0
        mac = 0
        for past in lately where past.loud {
            raw += past.raw
            mac += past.mac
        }
    }

    /// How it stands for the utterance under way.
    var part: Float? { counting ? (raw > 0 ? min(1, mac / raw) : 0) : nil }

    /// It is over. Nil when none was under way.
    mutating func end() -> Float? {
        guard counting else { return nil }
        counting = false
        return raw > 0 ? min(1, mac / raw) : 0
    }

    mutating func reset() {
        counting = false
        lately = []
    }
}

/// What the microphone side tells the bar. Everything arrives on the main thread, in order.
enum VoiceEvent: Equatable {
    /// How loud it is right now, 0...1, for the orb.
    case level(Float)
    case began
    case draft(String)
    case said(String)
    case dropped
    case failed(String)
    /// How much of the utterance that `said` is about to bring was the Mac's own sound, 0...1. Only comes while
    /// that sound is being taken out of the microphone's, and then right before every `said`.
    case mac(Float)
    /// The pause that ends an utterance has passed, and the transcriber is having its last word: what is written
    /// down so far, how much of the sound was the Mac's own so far (where that is told apart), and how long the
    /// pause was. `said` or `dropped` follows — or `resumed`, when the speaker went on after all.
    case closing(String, mac: Float?, after: Double)
    case resumed
}

/// Where the microphone stands.
enum VoiceState: Equatable {
    case off
    case starting
    case on
    /// Not listening for now, and why (another app has the microphone).
    case paused(String)
    /// The user has to do something first: allow the microphone, fetch the language model.
    case needs(Need)
    case failed(String)

    enum Need: Equatable {
        case microphone
        /// The language's transcriber is not on this Mac yet.
        case model
        case newerMac
        case language
    }
}

/// The microphone, turned into utterances on this Mac: loudness decides whose turn it is (`VoiceTurns`), Apple's
/// on-device transcriber (macOS 26) writes down what is said. No sound is kept and none leaves the Mac; the
/// model only ever gets the finished text.
///
/// The built-in microphone is used when there is one, whatever the system's input is set to: opening the
/// microphone of Bluetooth headphones would drop their music to call quality.
@available(macOS 26.0, *)
final class MicVoice: @unchecked Sendable {
    var onEvent: (@MainActor (VoiceEvent) -> Void)?

    private var engine = AVAudioEngine()
    /// The Mac's own microphone could not be tapped after choosing it by hand: the system's input is used as it is.
    private var plain = false
    private var reopening: DispatchWorkItem?
    /// When the engine last had to be set up again, to stop if that never ends.
    private var reopened: [Date] = []
    private let queue = DispatchQueue(label: "com.geonhee.atfm.live.voice", qos: .userInitiated)
    private var turns = VoiceTurns()
    private var sense = VoiceSense()
    private var writer: SpeechWriter?
    /// The last half second, so that an utterance's first syllable reaches the transcriber too.
    private var recent: [AVAudioPCMBuffer] = []
    private var recentSeconds = 0.0
    private var gated = false
    private var running = false
    private var lastLevel = Date.distantPast
    private var observer: NSObjectProtocol?
    /// Takes the Mac's own sound out, while that is wanted; the way out the sound takes that it has learned.
    private var cut: EchoCut?
    private var room = ""
    private var down: ToSixteen?
    private var downFed = 0
    /// What has come out of `cut` and is not a whole buffer yet.
    private var cleaned: [Float] = []
    private var cleanedFrames: [EchoCut.Frame] = []
    private var share = MacShare()
    /// What each way out has taught, for the next time it is the one (in memory only).
    private static let rooms = Rooms()

    private final class Rooms: @unchecked Sendable {
        private let lock = NSLock()
        private var known: [String: EchoCut.Memory] = [:]
        subscript(room: String) -> EchoCut.Memory? {
            get { lock.withLock { known[room] } }
            set { lock.withLock { known[room] = newValue } }
        }
    }

    static var isAllowed: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }

    func start(language: Locale, settings: VoiceTurns.Settings) async -> VoiceState {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined: guard await AVCaptureDevice.requestAccess(for: .audio) else { return .needs(.microphone) }
        case .denied, .restricted: return .needs(.microphone)
        default: break
        }
        let (found, match) = await SpeechWriter.check(language)
        guard let match else { return .needs(.language) }
        guard found == .ready else { return found == .unsupported ? .needs(.language) : .needs(.model) }
        let writer = SpeechWriter(locale: match, drafts: true)
        writer.onDraft = { [weak self] text in self?.queue.async { self?.heard(text, final: false) } }
        writer.onLine = { [weak self] text in self?.queue.async { self?.heard(text, final: true) } }
        writer.onFail = { [weak self] words in self?.queue.async { self?.tell(.failed(words)) } }
        do { try await writer.start() } catch { return .failed("받아 적기를 시작하지 못했어요") }
        let opened: Bool = queue.sync {
            self.writer = writer
            self.turns = VoiceTurns(settings: settings)
            self.gated = false
            self.share.reset()
            return self.open()
        }
        guard opened else {
            writer.stop()
            return .failed("마이크를 켜지 못했어요")
        }
        // Headphones plugged in, the lid closed, another microphone chosen: the engine stops itself and has to be
        // set up again. (Choosing the Mac's own microphone in `open` does this once, too.)
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil) { [weak self] note in
            let changed = note.object as AnyObject?
            self?.queue.async {
                guard let self, self.running, changed === self.engine else { return }
                self.reopenSoon()
            }
        }
        return .on
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        queue.sync {
            reopening?.cancel()
            reopening = nil
            reopened = []
            close()
            running = false
            writer?.stop()
            writer = nil
            turns.reset()
            recent = []
            recentSeconds = 0
            separate(from: nil)
        }
    }

    /// The Mac's own sound is taken out of what the microphone hears, while a room is given: the name of the way
    /// out the sound takes (`VoiceRoute.room`). Nil: the microphone's sound as it is.
    func setSeparation(room: String?, source: MacSound = .shared) {
        queue.async {
            guard self.running || room == nil else { return }
            self.separate(from: room, source: source)
        }
    }

    /// While on, nothing is heard: another app has the microphone (a call), or the bar does not want words now.
    func setGate(_ on: Bool) {
        queue.async {
            guard self.gated != on else { return }
            self.gated = on
            if on {
                if self.turns.isFeeding { self.writer?.pause() }
                self.turns.reset()
                self.tell(.dropped)
            }
        }
    }

    func update(_ settings: VoiceTurns.Settings) { queue.async { self.turns.settings = settings } }

    // MARK: On the queue

    private func separate(from next: String?, source: MacSound = .shared) {
        guard next != (cut == nil ? nil : room) else { return }
        if let cut {
            // Worth keeping once most of it is known.
            if cut.learned > EchoCut.bins / 2 { Self.rooms[room] = cut.memory }
            source.setListener(nil, for: "voice")
        }
        cut = nil
        down = nil
        downFed = 0
        cleaned = []
        cleanedFrames = []
        share.reset()
        // The sound changes its rate here: whoever was speaking says it again.
        if turns.isFeeding {
            writer?.pause()
            tell(.dropped)
        }
        turns.reset()
        sense.reset()
        recent = []
        recentSeconds = 0
        guard let next else { return }
        let cut = EchoCut()
        if let memory = Self.rooms[next] { cut.memory = memory }
        self.cut = cut
        room = next
        source.setListener({ [weak self] chunk, time in
            self?.queue.async { self?.reference(chunk, at: time) }
        }, for: "voice")
    }

    /// What the Mac played, from its tap.
    private func reference(_ chunk: [Float], at time: Double) {
        guard running, !gated, let cut else { return }
        absorb(cut.reference(chunk, at: time))
    }

    /// The microphone's sound goes through `cut`, at 16 kHz; what comes out goes on as the microphone's did.
    private func clean(_ buffer: AVAudioPCMBuffer, at time: Double, with cut: EchoCut) -> Bool {
        let rate = buffer.format.sampleRate
        if down == nil || down?.from != rate {
            down = ToSixteen(from: rate)
            downFed = 0
        }
        guard var down, let data = buffer.floatChannelData else { return false }
        let count = Int(buffer.frameLength)
        let at = down.nextAt
        let low = down.take(data[0], count: count)
        self.down = down
        // The first sample out lies this far into (or before) this buffer.
        let offset = (at - Double(downFed)) / rate
        downFed += count
        if !low.isEmpty { absorb(cut.microphone(low, at: time + offset)) }
        return true
    }

    private func absorb(_ out: EchoCut.Out) {
        guard !out.samples.isEmpty else { return }
        cleaned.append(contentsOf: out.samples)
        cleanedFrames.append(contentsOf: out.frames)
        // 64 ms at a time: four of its frames.
        let size = 4 * EchoCut.hop
        guard let format = AVAudioFormat(standardFormatWithSampleRate: EchoCut.rate, channels: 1) else { return }
        while cleaned.count >= size {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(size)), let data = buffer.floatChannelData else { break }
            cleaned.withUnsafeBufferPointer { data[0].update(from: $0.baseAddress!, count: size) }
            buffer.frameLength = AVAudioFrameCount(size)
            var raw: Float = 0, mac: Float = 0
            for frame in cleanedFrames.prefix(4) {
                raw += frame.raw
                mac += frame.mac
            }
            cleaned.removeFirst(size)
            cleanedFrames.removeFirst(min(4, cleanedFrames.count))
            hear(buffer, whose: (raw, mac))
        }
    }

    private func open() -> Bool {
        if listen(builtIn: !plain) {
            running = true
            return true
        }
        guard !plain else { return false }
        // Choosing the microphone by hand left this engine in a state it cannot listen in: a new one, with the
        // system's input as it is.
        plain = true
        engine.inputNode.removeTap(onBus: 0)
        if engine.isRunning { engine.stop() }
        engine = AVAudioEngine()
        guard listen(builtIn: false) else { return false }
        running = true
        return true
    }

    /// Taps the microphone and starts the engine.
    ///
    /// AVFAudio reports what it does not like here — a tap in another format than the microphone's, a second tap on
    /// a bus — as an Objective-C exception, which ends the app unless it is caught. Hence `ObjC.survives`.
    private func listen(builtIn: Bool) -> Bool {
        let engine = engine
        let input = engine.inputNode
        input.removeTap(onBus: 0)
        if builtIn { Self.preferBuiltIn(input) }
        // What the microphone delivers now. The node's own output format can still be that of the microphone it had
        // a moment ago (44.1 kHz of one, 48 kHz of the other): a tap asked for in that one is the exception above.
        let hardware = input.inputFormat(forBus: 0)
        guard hardware.sampleRate > 0, hardware.channelCount > 0 else {
            NSLog("ATFM live voice: no microphone format (%.0f Hz, %d ch)", hardware.sampleRate, Int(hardware.channelCount))
            return false
        }
        let tap: AVAudioNodeTapBlock = { [weak self] buffer, when in
            // The engine takes its buffer back after this call: what goes on to the queue is a copy.
            guard let self, let copy = Self.copy(buffer) else { return }
            let time = when.isHostTimeValid ? AVAudioTime.seconds(forHostTime: when.hostTime) : nil
            self.queue.async { self.process(copy, at: time) }
        }
        var tapped = ObjC.survives { input.installTap(onBus: 0, bufferSize: 2048, format: hardware, block: tap) }
        if !tapped {
            // Left to the engine, then: it takes the format the node has.
            input.removeTap(onBus: 0)
            tapped = ObjC.survives { input.installTap(onBus: 0, bufferSize: 2048, format: nil, block: tap) }
        }
        var started = false
        if tapped {
            ObjC.survives {
                engine.prepare()
                started = (try? engine.start()) != nil
            }
        }
        NSLog("ATFM live voice: microphone %.0f Hz, %d ch — built-in chosen %d, tapped %d, started %d", hardware.sampleRate, Int(hardware.channelCount),
              builtIn ? 1 : 0, tapped ? 1 : 0, started ? 1 : 0)
        if !started { input.removeTap(onBus: 0) }
        return started
    }

    private func close() {
        engine.inputNode.removeTap(onBus: 0)
        if engine.isRunning { engine.stop() }
    }

    /// The engine stopped because the sound hardware changed. Several of these come in a row; it is set up again
    /// once they are over — and not for ever: something that changes the hardware again every time would never end.
    private func reopenSoon() {
        reopening?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.running else { return }
            self.reopening = nil
            self.reopen(attempt: 0)
        }
        reopening = work
        queue.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func reopen(attempt: Int) {
        guard running else { return }
        let now = Date()
        reopened = reopened.filter { now.timeIntervalSince($0) < 10 } + [now]
        close()
        guard reopened.count <= 6 else {
            NSLog("ATFM live voice: the sound hardware keeps changing, giving up")
            return giveUp("마이크가 자꾸 바뀌어서 듣기를 멈췄어요")
        }
        if open() { return }
        // In the middle of a change the microphone may have no format yet.
        guard attempt < 3 else { return giveUp("마이크가 바뀌면서 끊겼어요") }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.reopening = nil
            self.reopen(attempt: attempt + 1)
        }
        reopening = work
        queue.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    /// Nothing is heard any more until listening is started again.
    private func giveUp(_ words: String) {
        running = false
        reopening?.cancel()
        reopening = nil
        writer?.stop()
        writer = nil
        turns.reset()
        recent = []
        recentSeconds = 0
        tell(.failed(words))
    }

    private func process(_ buffer: AVAudioPCMBuffer, at time: Double?) {
        guard running, !gated else { return }
        if let cut, let time, clean(buffer, at: time, with: cut) { return }
        hear(buffer, whose: nil)
    }

    /// One buffer of what is listened to: the microphone's sound, or that with the Mac's own taken out — then
    /// with how much of the microphone's power was the Mac's.
    private func hear(_ buffer: AVAudioPCMBuffer, whose: (raw: Float, mac: Float)?) {
        let seconds = Double(buffer.frameLength) / buffer.format.sampleRate
        let decibels = AssistantEar.level(buffer)
        let wasFeeding = turns.isFeeding
        if let whose { share.add(raw: whose.raw, mac: whose.mac, loud: decibels > turns.threshold - 4) }
        // Is there a voice in it? Only looked into when it is loud enough to matter.
        var voiced = 0.0
        if decibels > turns.threshold - 10, let data = buffer.floatChannelData {
            voiced = sense.voiced(data[0], count: Int(buffer.frameLength), rate: buffer.format.sampleRate, floor: turns.threshold - 6)
        } else {
            sense.reset()
        }
        let commands = turns.level(decibels, seconds: seconds, voiced: voiced)
        if commands.contains(.begin) {
            for old in recent { writer?.feed(old) }
            tell(.began)
            if whose != nil { share.begin() } else { share.reset() }
        }
        // From the first syllable to the pause after the last one — the pause too: whoever only took a breath is still heard.
        if wasFeeding || turns.isFeeding { writer?.feed(buffer) }
        if commands.contains(.finalize) {
            writer?.pause()
            tell(.closing(turns.draft, mac: cut != nil ? share.part : nil, after: turns.lastPause))
        }
        for command in commands { act(on: command) }
        recent.append(buffer)
        recentSeconds += seconds
        while recentSeconds > 0.5, let first = recent.first {
            recentSeconds -= Double(first.frameLength) / first.format.sampleRate
            recent.removeFirst()
        }
        let now = Date()
        if now.timeIntervalSince(lastLevel) > 0.066 {
            lastLevel = now
            // -50 dB and below reads as silence, -12 dB as full.
            tell(.level(max(0, min(1, (decibels + 50) / 38))))
        }
    }

    private func heard(_ text: String, final: Bool) {
        guard running, !gated else { return }
        for command in turns.heard(text, final: final) { act(on: command) }
    }

    private func act(on command: VoiceTurns.Command) {
        switch command {
        case .draft(let text): tell(.draft(text))
        case .say(let text):
            if let part = share.end(), cut != nil { tell(.mac(part)) }
            tell(.said(text))
        case .drop:
            _ = share.end()
            tell(.dropped)
        case .resume: tell(.resumed)
        case .begin, .finalize: break
        }
    }

    private func tell(_ event: VoiceEvent) {
        let onEvent = onEvent
        DispatchQueue.main.async { MainActor.assumeIsolated { onEvent?(event) } }
    }

    private static func copy(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else { return nil }
        copy.frameLength = buffer.frameLength
        let from = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList), to = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        for (source, target) in zip(from, to) {
            guard let bytes = source.mData, let room = target.mData else { continue }
            memcpy(room, bytes, Int(min(source.mDataByteSize, target.mDataByteSize)))
        }
        return copy
    }

    // MARK: Which microphone

    /// Points the engine's input at the Mac's own microphone, if it has one. Left alone when anything fails:
    /// the system's input is then used, as it would have been.
    private static func preferBuiltIn(_ input: AVAudioInputNode) {
        guard let device = builtInMicrophone(), let unit = input.audioUnit else { return }
        var id = device
        AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioDeviceID>.size))
    }

    static func builtInMicrophone() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr, size > 0 else { return nil }
        var devices = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &devices) == noErr else { return nil }
        for device in devices {
            var transport: UInt32 = 0, transportSize = UInt32(MemoryLayout<UInt32>.size)
            var transportAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(device, &transportAddress, 0, nil, &transportSize, &transport) == noErr, transport == kAudioDeviceTransportTypeBuiltIn else { continue }
            // It has to take sound in: the built-in speakers are a built-in device too.
            var streams = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
            var streamsSize: UInt32 = 0
            if AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &streamsSize) == noErr, streamsSize > 0 { return device }
        }
        return nil
    }
}
