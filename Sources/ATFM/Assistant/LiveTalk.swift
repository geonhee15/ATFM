import AppKit
import AVFoundation
import Observation

/// The live bar: it floats at the top of the screen, the user talks to it (or types), and it answers with a
/// line of text and with the mouse and keyboard.
///
/// One utterance is one turn, and a turn is as short as it can be made:
/// - the words and a fresh picture of the screen go out in ONE request — no "let me look first" round trip;
/// - the model answers without thinking first where it can (`LiveSpeed`), with text, with actions, or both;
/// - every action is carried out the moment its block has arrived, while the rest of the answer is still
///   streaming in, so the first click does not wait for the last one to be written;
/// - when the actions are done, the screen as it came to rest goes back with their results, and the model
///   either goes on or says in a sentence what it did — unless the model ended the answer with `finish`, which
///   ends the turn on the spot (no second request) when everything it asked for was carried out;
/// - what needs no model at all is done without one (`LiveReflex`: a scroll, a new tab, opening an app);
/// - and nothing waits for a question that can be answered meanwhile: the request leaves when the pause after
///   the words has passed, while the transcriber is still having its last word, and while a quick model reads
///   whether the words were for the bar at all — what comes of it is held at a gate until that is known.
///
/// What keeps that safe is the same as for every use of the hands, and none of it waits for the model: any
/// touch of the mouse or keyboard ends the turn and lets go of what is held; a new utterance cuts the turn off;
/// "멈춰" is recognised on the Mac itself; a password field, a system prompt or an app the user left out means
/// hands off; and before something that cannot be undone the model has to ask (`confirm`).
///
/// Nothing runs while the bar is asleep: no microphone, no picture, no request. Waking it is the user's doing
/// (⌘F1 or a click), and it goes back to sleep by itself when nobody has talked to it for a while.
@MainActor
@Observable
final class LiveTalk {
    enum Phase: Equatable { case asleep, idle, hearing, thinking, working, asking }

    /// Why a turn cannot go on, in the bar's own words.
    enum Problem: Error { case noKey, locked }

    // MARK: What the bar shows

    private(set) var phase = Phase.asleep
    /// What is being said right now, as far as it is written down.
    private(set) var heard = ""
    /// The words the turn at hand answers.
    private(set) var said = ""
    private(set) var reply = ""
    /// What the hands are doing.
    private(set) var activity = ""
    /// A question that waits for yes or no.
    private(set) var question: String?
    /// A grey line: why it stopped, what is missing.
    private(set) var note: String?
    private(set) var level: Float = 0
    private(set) var mic = VoiceState.off
    /// The model that has taken a turn over from the usual one, while it has.
    private(set) var takenOverBy: AssistantModel?
    /// Somebody is speaking while a turn is under way: the bar shows that it hears.
    private(set) var hearingOver = false
    /// The Mac itself is playing something out loud, and only what calls the bar by name gets through.
    private(set) var loudNow = false
    /// The Mac's own sound is being taken out of what the microphone hears right now.
    private(set) var separatesNow = false
    private(set) var focusRequests = 0
    /// What speaking needs that is not there (asked without any prompt, for the settings).
    private(set) var missing: VoiceState.Need?
    /// Fetching the language's transcriber: 0...1 while it is under way.
    private(set) var fetching: Double?
    private(set) var fetchProblem: String?
    var draft = ""
    var isTyping = false

    // MARK: Settings

    /// The bar stays on screen (asleep, as a small pill) when nobody is talking to it.
    var stays: Bool { didSet { keep(stays, "liveStays"); changed?() } }
    var speed: LiveSpeed { didSet { keep(speed.rawValue, "liveSpeed") } }
    var pace: AssistantHands.Pace { didSet { keep(pace.rawValue, "livePace") } }
    /// The microphone is on while the bar is awake. Off: typing only.
    var listens: Bool { didSet { keep(listens, "liveListens"); if listens != oldValue, isAwake { restartVoice() } } }
    var patience: VoicePatience { didSet { keep(patience.rawValue, "livePatience"); pushVoiceSettings() } }
    /// Ask before the first action of every turn, not only before the ones that cannot be undone.
    var asksFirst: Bool { didSet { keep(asksFirst, "liveAsksFirst") } }
    /// Work with a cursor of its own in one window, leaving the pointer and the keyboard to the user.
    var ownCursor: Bool { didSet { keep(ownCursor, "liveOwnCursor") } }
    /// A turn's request leaves when the pause after the words has passed, before the transcriber's last word.
    var sendsEarly: Bool { didSet { keep(sendsEarly, "liveSendsEarly") } }
    /// The few commands that need no model are done without one.
    var reflexes: Bool { didSet { keep(reflexes, "liveReflexes") } }
    /// The conversation of a turn is kept on the API's side for up to an hour, so that each later request of the
    /// turn carries only what is new (a beta of the API; off unless the user turns it on).
    var threads: Bool { didSet { keep(threads, "liveThreads") } }
    /// Opus writes its answers out faster, at twice the price.
    var fastOutput: Bool { didSet { keep(fastOutput, "liveFastOutput") } }
    /// Where the last turns spent their time. In memory only.
    private(set) var timings: [LiveTiming] = []
    /// What is done with words heard while the Mac itself is playing something out loud.
    var loudMode: LoudMode {
        didSet {
            keep(loudMode.rawValue, "liveLoudMode")
            syncSound()
        }
    }

    var isAwake: Bool { phase != .asleep }
    /// Too much of what was heard was not meant for the bar: until it is called by its name (or written to), spoken words are let pass.
    private(set) var nameOnly = false
    @ObservationIgnored private var strangers = 0
    @ObservationIgnored private var nameOnlySince = Date.distantPast
    /// Words that were not plainly for the bar, being weighed.
    @ObservationIgnored private var weighing: Task<Void, Never>?
    /// Apps and addresses opened in a turn (they count as something done).
    @ObservationIgnored private var opened = (turn: 0, count: 0)
    /// Decides whether words heard meanwhile were meant for the bar (words, the task, busy). Nil: the fast model is asked.
    @ObservationIgnored var judge: ((String, String, Bool) async -> Bool)?
    /// Whether an app of that name is on this Mac, plainly enough to open it without asking a model.
    @ObservationIgnored var knowsApp: (String) -> Bool = { AssistantCenter.scratch ? false : LiveReflex.knows($0) }
    /// Opens the connection to the API ahead of the request; the checks count the calls.
    @ObservationIgnored var warm: () -> Void = { ClaudeAPI.warm() }
    /// Opens an app or an address (app, url, in the background); the checks put a made-up one here.
    @ObservationIgnored var opener: (String?, String?, Bool) async -> (ok: Bool, words: String, pid: pid_t?) = { await LiveOpen.open(app: $0, url: $1, background: $2) }
    /// Finds the window the own cursor works in. Nil (a run on made-up data): no own cursor.
    @ObservationIgnored var ghostFinder: GhostFinder? = AssistantCenter.scratch ? nil : RealGhostFinder()
    /// Draws the own cursor.
    @ObservationIgnored var cursor: (@MainActor (CGPoint?, Bool) -> Void)? = { point, pressed in
        if !AssistantCenter.scratch { GhostCursor.shared.show(at: point, pressed: pressed) }
    }
    /// This turn's own cursor, while there is one.
    @ObservationIgnored private var ghost: GhostWorld?
    @ObservationIgnored private var picked = (turn: 0, count: 0)
    /// What this turn deals with: the window the own cursor works in, or the Mac itself.
    private var stage: HandsWorld { ghost ?? world }
    var isBusy: Bool { phase == .thinking || phase == .working || phase == .asking }

    // MARK: Again and again (`LiveRoutine`)

    /// What the Mac is doing again and again right now, by itself: no model is asked between two rounds.
    private(set) var routine: LiveRoutine?
    private(set) var routineRounds = 0
    /// Held back by a word ("잠깐") until another one ("계속").
    private(set) var routinePaused = false
    var isRepeating: Bool { routine != nil }
    /// The bar's line for it: "2초마다 다음 쇼츠 · 7번".
    var routineLine: String? { routine.map { $0.line(rounds: routineRounds, paused: routinePaused) } }
    @ObservationIgnored private var routineTask: Task<Void, Never>?
    @ObservationIgnored private var routineID = 0
    @ObservationIgnored private var routineHands: AssistantHands?
    @ObservationIgnored private var routineGhost: GhostWorld?
    @ObservationIgnored private var routineBegan = Date.distantPast
    /// The turn whose own hands are at work meanwhile: the rounds wait until it is over.
    @ObservationIgnored private var routineYields: Int?
    /// What an answer asked to be repeated: it starts once its turn has let go of everything.
    @ObservationIgnored private var planned: (turn: Int, routine: LiveRoutine)?
    /// How the last one ended, for the next request's opening.
    @ObservationIgnored private var routineEnded: (words: String, at: Date)?

    var isOnScreen: Bool { isAwake || stays }
    var hasCard: Bool { !reply.isEmpty || question != nil || note != nil }

    /// The bar has to be put on screen or taken away, or wants the keyboard.
    @ObservationIgnored var changed: (() -> Void)?
    @ObservationIgnored var trace: ((String) -> Void)?
    /// The way to the model; the checks put a scripted one here.
    @ObservationIgnored var ask: (AssistantAPI.Call, @escaping (AssistantStream.Event) -> Void, @escaping (AssistantMessage.ToolCall) -> Void) async throws -> AssistantMessage
        = { call, onEvent, onCall in try await AssistantAPI.send(call, onEvent: onEvent, onCall: onCall) }
    /// Whether the Mac itself is playing something (what the microphone hears may be that) — as far as can be
    /// told without listening to it: some app has a way out for sound open. A browser keeps one open long after
    /// its video is over, so this says yes too often; `soundsNow` asks the sound itself where it can.
    @ObservationIgnored var isPlaying: () -> Bool = {
        let me = ProcessInfo.processInfo.processIdentifier
        return AudioProcesses.list().contains { $0.isRunningOutput && $0.pid != me } && VoiceRoute.playsAloud()
    }
    /// The Mac's own sound, read from the system's output. Nil on made-up data: nothing is tapped then.
    @ObservationIgnored var macSound: MacSoundSource? = AssistantCenter.scratch ? nil : MacSound.shared
    /// The way out the Mac's sound takes, where it reaches the microphone (see `VoiceRoute.room`).
    @ObservationIgnored var soundRoom: () -> String? = { VoiceRoute.room() }
    /// Listens to what the Mac played: seconds back, seconds ahead, the language. Nil: the Mac's own ears.
    @ObservationIgnored var hearMac: ((Double, Double, EarLanguage) async -> String)?
    @ObservationIgnored private var soundWanted = false
    @ObservationIgnored private var room: String?
    @ObservationIgnored private var cutRoom: String?
    /// How much of the utterance that is about to arrive was the Mac's own sound.
    @ObservationIgnored private var macPart: Float?

    /// From this much of an utterance on, the Mac said it itself: it is no request and no answer.
    static let macsOwn: Float = 0.78
    /// …from this much on it is hard to say whose words they were: a "yes" is not taken.
    static let macsLikely: Float = 0.6
    /// …and from this much on the Mac's sound was at least part of it: a quick judge looks at the words.
    static let macsPart: Float = 0.3

    static let mostRounds = 16
    /// Spoken words in a row that were not meant for the bar before it only answers to its name: a room full of
    /// talk must not turn into a request for every sentence.
    static let strangersAllowed = 3
    /// Nobody said anything for this long: the microphone goes off and the bar back to sleep.
    static let sleepsAfter: TimeInterval = 600
    /// An answer stays in the bar this long after it is finished.
    static let replyStays: TimeInterval = 25
    /// After words that were for the bar, what follows within this long may be too, without its name.
    static let followsFor: TimeInterval = 60
    /// "Only by name" wears off: a room that talked a while ago is not a reason to stay deaf.
    static let nameOnlyFor: TimeInterval = 180

    @ObservationIgnored unowned let center: AssistantCenter
    @ObservationIgnored private let world: HandsWorld
    /// Waits are cut short where nothing real happens (made-up data, the checks).
    @ObservationIgnored private let quick: Bool
    @ObservationIgnored private var turn: Task<Void, Never>?
    @ObservationIgnored private var turnID = 0
    @ObservationIgnored private var hands: AssistantHands?
    /// What holds the turn at hand back until its words are known to be the bar's, and heard right.
    @ObservationIgnored private var gate: (id: Int, gate: LiveGate)?
    /// A turn begun on the words as they stood when the pause came.
    @ObservationIgnored private var early: (id: Int, plain: String, gate: LiveGate)?
    /// A turn whose words turned out not to be the bar's (or not what was said): it ends without a trace.
    @ObservationIgnored private var dismissed: (id: Int, counts: Bool)?
    /// The turn at hand, timed.
    @ObservationIgnored private var clocking: LiveTiming?
    /// What the turn that is about to begin has already waited: for the pause, for the judge.
    @ObservationIgnored private var waitedToHear: Double?
    @ObservationIgnored private var waitedForJudge: Double?
    @ObservationIgnored private var closingAt: (at: Date, after: Double)?
    @ObservationIgnored private var warmedAt = Date.distantPast
    /// The API said no to keeping conversations, or to writing faster: not asked again while the app runs.
    @ObservationIgnored private var threadsBroken = false
    @ObservationIgnored private var fastBroken = false
    /// What the input of a turn's first request costs, as last seen: a request that was thrown away is charged that.
    @ObservationIgnored private var firstInputCost: Double?
    @ObservationIgnored private var pending: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var history: [AssistantPrompt.LiveExchange] = []
    @ObservationIgnored private var raw = ""
    @ObservationIgnored private var freshText = true
    @ObservationIgnored private var stopNote: String?
    /// The line about a key that is missing or still being read, while it may still be the one on the bar.
    @ObservationIgnored private var keyWords: String?
    @ObservationIgnored private var lastWords = Date()
    @ObservationIgnored private var replyDone = Date.distantFuture
    @ObservationIgnored private var hovered = false
    @ObservationIgnored private var clock: Timer?
    @ObservationIgnored private var voice: AnyObject?
    @ObservationIgnored private var voiceID = 0
    /// A real microphone is only ever opened by the installed app: never on made-up data, never for a made-up Mac.
    @ObservationIgnored private let opensMicrophone: Bool
    /// How the hands go about it; the checks set their own.
    @ObservationIgnored var handsOptions: AssistantHands.Options?
    /// Where marks are drawn; the checks use a board that draws nothing.
    @ObservationIgnored var board: ScreenMarks = .shared
    @ObservationIgnored private(set) var stats = Stats()

    /// What a turn took, for the measurements.
    struct Stats: Equatable {
        var turns = 0, requests = 0, actions = 0
        /// From the words to the first input posted, and to the end of the turn (the last turn that acted).
        var firstAction: TimeInterval?, done: TimeInterval?
        var dollars = 0.0
        /// Turns that ended with their last action, without another request; turns that needed no request at all.
        var oneShots = 0, reflexes = 0
        /// Requests that left before the transcriber's last word, and how many of them were thrown away.
        var early = 0, earlyLost = 0
        /// Times the quick judge was asked, and times the words were taken without asking it.
        var judged = 0, unjudged = 0
        /// Things started to be repeated by the Mac itself, and words that changed their pace without a model.
        var routines = 0, adjusted = 0
    }

    init(center: AssistantCenter, world: HandsWorld? = nil, quick: Bool = AssistantHands.dry) {
        self.center = center
        self.world = world ?? SystemWorld.shared
        self.quick = quick
        opensMicrophone = world == nil && !AssistantCenter.scratch
        let defaults = UserDefaults.standard, scratch = AssistantCenter.scratch
        stays = scratch ? true : defaults.object(forKey: "liveStays") as? Bool ?? true
        // Until the user picks one: the quickest model (it passes what is hard up to the next one by itself).
        // The checks keep the one they were written against.
        speed = LiveSpeed(rawValue: scratch ? "" : defaults.string(forKey: "liveSpeed") ?? "") ?? (scratch ? .balanced : .fastest)
        pace = AssistantHands.Pace(rawValue: scratch ? "" : defaults.string(forKey: "livePace") ?? "") ?? .balanced
        listens = scratch ? true : defaults.object(forKey: "liveListens") as? Bool ?? true
        patience = VoicePatience(rawValue: scratch ? "" : defaults.string(forKey: "livePatience") ?? "") ?? .normal
        asksFirst = scratch ? false : defaults.bool(forKey: "liveAsksFirst")
        ownCursor = scratch ? false : defaults.object(forKey: "liveOwnCursor") as? Bool ?? true
        sendsEarly = scratch ? true : defaults.object(forKey: "liveSendsEarly") as? Bool ?? true
        reflexes = scratch ? true : defaults.object(forKey: "liveReflexes") as? Bool ?? true
        threads = scratch ? false : defaults.bool(forKey: "liveThreads")
        fastOutput = scratch ? false : defaults.bool(forKey: "liveFastOutput")
        loudMode = LoudMode(rawValue: scratch ? "" : defaults.string(forKey: "liveLoudMode") ?? "") ?? .separate
    }

    private func keep(_ value: Any, _ key: String) { if !AssistantCenter.scratch { UserDefaults.standard.set(value, forKey: key) } }

    // MARK: Awake and asleep

    /// ⌘F1, or a click on the sleeping pill.
    func toggle() { isAwake ? sleep() : wake() }

    /// The key is in, was changed, or the keychain said no: a line about the key that is still up follows.
    func keyChanged() {
        guard let said = keyWords else { return }
        keyWords = nil
        guard isAwake, note == said else { return }
        note = center.hasKey ? nil : center.keyWords(casual: true)
        keyWords = note
        changed?()
    }

    func wake() {
        guard !isAwake else { return }
        phase = .idle
        note = center.hasKey ? nil : center.keyWords(casual: true)
        keyWords = note
        lastWords = Date()
        strangers = 0
        nameOnly = false
        trace?("live: awake")
        warmUp()
        restartVoice()
        clock?.invalidate()
        clock = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        changed?()
    }

    func sleep() {
        guard isAwake else { return }
        endRoutine(nil)
        halt()
        // What is left of the turn ends on its own; it must not wake the bar again when it does.
        turnID += 1
        turn = nil
        hands = nil
        question = nil
        takenOverBy = nil
        weighing?.cancel()
        weighing = nil
        early?.gate.settle(false)
        early = nil
        gate?.gate.settle(false)
        gate = nil
        hearingOver = false
        loudNow = false
        stopVoice()
        clock?.invalidate()
        clock = nil
        phase = .asleep
        heard = ""
        said = ""
        reply = ""
        note = nil
        activity = ""
        level = 0
        isTyping = false
        draft = ""
        if !history.isEmpty {
            // One line for the day's notes; the words themselves are not kept.
            let acted = history.filter { !$0.did.isEmpty }.count
            center.memory.note(title: "라이브 바로 \(history.count)번 물어봄", detail: acted > 0 ? "그중 \(acted)번은 대신 조작" : "", app: "", dayTitle: "", at: Date(), isHelp: true)
            history = []
        }
        trace?("live: asleep")
        changed?()
    }

    /// ATFM is quitting.
    func shutdown() {
        endRoutine(nil)
        halt()
        stopVoice()
        clock?.invalidate()
    }

    private func tick() {
        guard isAwake else { return }
        let now = Date()
        if !isBusy, routine == nil, phase != .hearing, !isTyping, now.timeIntervalSince(lastWords) > Self.sleepsAfter {
            trace?("live: quiet for long, going to sleep")
            sleep()
            return
        }
        if !isBusy, !hovered, !reply.isEmpty || note != nil, now.timeIntervalSince(replyDone) > Self.replyStays {
            reply = ""
            note = nil
            said = ""
        }
        if nameOnly, now.timeIntervalSince(nameOnlySince) > Self.nameOnlyFor {
            nameOnly = false
            strangers = 0
            trace?("live: listening to everything again")
        }
        checkMicrophone()
        syncSound()
        let loud = (loudMode == .call || (loudMode == .separate && !separatesNow)) && mic == .on && soundsNow
        if loud != loudNow { loudNow = loud }
    }

    /// Something a microphone could take for a voice is coming out of the Mac right now. Where the Mac's sound
    /// is being read, and has proved that it can be, it is asked itself: silence is silence, whoever holds a
    /// way out open.
    private var soundsNow: Bool {
        // Only where the bar itself reads that sound: for a moment it may run for somebody else (the model asked
        // to hear what is playing), and then where the sound goes has not been looked at.
        if soundWanted, let macSound, macSound.isRunning, macSound.isTrusted { return macSound.isSounding && room != nil }
        return isPlaying()
    }

    /// The Mac's own sound is read while that is of use — the bar awake, listening, and set to tell that sound
    /// from the user's voice — and the microphone side is told whether to take it out: only where it can reach
    /// the microphone at all (not into headphones, not muted), and only while it is really arriving.
    ///
    /// Looked at again every second while awake, and when the setting or the microphone changes. (Not private:
    /// the checks on made-up data do not wait for the clock.)
    func syncSound() {
        let wants = isAwake && loudMode == .separate && mic == .on
        if wants != soundWanted {
            soundWanted = wants
            macSound?.setWanted(wants, for: "live")
            // It takes a moment to start; the next look does not wait for the clock.
            if wants { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.syncSound() } }
        }
        room = wants ? soundRoom() : nil
        // A tap that has never delivered a sound is not believed: without the permission it hands over silence
        // and nobody says so, and the Mac's sound would then pass for a voice with nothing to hold it back.
        let reads = (macSound?.isRunning ?? false) && (macSound?.isTrusted ?? false)
        let next = wants && reads ? room : nil
        guard next != cutRoom else { return }
        cutRoom = next
        separatesNow = next != nil
        trace?("live: the Mac's own sound is \(next != nil ? "taken out" : "left in")")
        if #available(macOS 26.0, *), let voice = voice as? MicVoice { voice.setSeparation(room: next) }
    }

    /// The pointer is over the bar: what it says stays.
    func hover(_ inside: Bool) {
        hovered = inside
        if !inside, replyDone != .distantFuture { replyDone = max(replyDone, Date().addingTimeInterval(-Self.replyStays + 6)) }
    }

    func dismiss() {
        guard !isBusy else { return }
        reply = ""
        note = nil
        said = ""
    }

    // MARK: Words

    /// The text field of the bar.
    func send() {
        let words = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        draft = ""
        // The keyboard goes back to the app the user was in before anything is done there: what Claude types must not land in the bar.
        endTyping()
        take(words, spoken: false)
    }

    /// The connection to the API is opened ahead of the words: on waking, at the first syllable, at the first key.
    /// It costs nothing (no key, no content), and spares the first request its handshake.
    private func warmUp() {
        guard center.hasKey, Date().timeIntervalSince(warmedAt) > 45 else { return }
        warmedAt = Date()
        warm()
    }

    /// An utterance, spoken or typed. With a gate, what comes of it waits there (see `LiveGate`).
    func take(_ words: String, spoken: Bool, gate: LiveGate? = nil) {
        let words = String(words.trimmingCharacters(in: .whitespacesAndNewlines).prefix(4000))
        guard !words.isEmpty else { return }
        if !isAwake { wake() }
        // Only what was meant for the bar keeps it awake (see the end of a turn): talk in the room does not.
        if !spoken {
            lastWords = Date()
            strangers = 0
            nameOnly = false
        }
        // A question that waits takes a plain yes or no; anything else is a new request and answers it with no.
        if pending != nil {
            switch VoiceWords.verdict(words) {
            case .yes: return settle(true)
            case .no: return settle(false)
            case .other: break
            }
        }
        if VoiceWords.isStop(words) {
            if isBusy || routine != nil { stop("멈췄어") }
            return
        }
        // What is being repeated takes a word about its pace by itself: "더 빨리", "3초로", "잠깐", "계속".
        if gate == nil, pending == nil, routine != nil, let change = LiveRoutine.change(words) { return adjust(change, by: words) }
        // What needs no model is done without one — and without a key.
        if gate == nil, reflexes, !isBusy, pending == nil, let reflex = LiveReflex.match(words, knows: knowsApp), react(reflex, to: words, spoken: spoken) { return }
        guard center.hasKey else {
            note = center.keyWords(casual: true)
            keyWords = note
            replyDone = Date()
            return
        }
        begin(words, spoken: spoken, gate: gate)
    }

    // MARK: Without a model

    /// The window in front, where it may be worked in: not while the screen is locked, a password is being
    /// typed, or what is in front is something the hands keep away from.
    private func reflexTarget() -> GhostTarget? {
        guard !world.isLocked, !world.isTypingSecret, let target = ghostFinder?.front(), !target.isTypingSecret,
              !AssistantHands.guarded.union(center.hiddenIDs).contains(target.bundleID), target.obstacle() == nil else { return nil }
        return target
    }

    /// Does it, where it can be done; false sends the words to the model after all.
    private func react(_ reflex: LiveReflex, to words: String, spoken: Bool) -> Bool {
        let began = Date()
        func shown(_ line: String, problem: String? = nil) {
            said = words
            raw = ""
            reply = problem == nil ? line : ""
            note = problem
            question = nil
            activity = ""
            takenOverBy = nil
            phase = .idle
            replyDone = Date()
            lastWords = Date()
            strangers = 0
            stats.turns += 1
            stats.reflexes += 1
            history.append(AssistantPrompt.LiveExchange(words: words, reply: problem ?? line, did: "모델 없이 맥에서 바로 함", cut: "", at: began))
            if history.count > 12 { history.removeFirst(history.count - 12) }
            var timing = LiveTiming(id: turnID, at: began, model: "맥", spoken: spoken)
            timing.reflex = true
            timing.heardFor = waitedToHear
            timing.actions = 1
            timing.firstAction = Date().timeIntervalSince(began)
            timing.total = timing.firstAction ?? 0
            waitedToHear = nil
            waitedForJudge = nil
            keepTiming(timing)
            trace?("live: done without a model")
            changed?()
        }
        switch reflex {
        case .key(let code, let flags, let did):
            guard let target = reflexTarget() else { return false }
            let held = CGEventFlags(rawValue: flags)
            guard target.key(code: code, down: true, flags: held) == nil else { return false }
            _ = target.key(code: code, down: false, flags: held)
            target.leave()
            turnID += 1
            shown(did)
        case .scroll(let pages, let did):
            guard let target = reflexTarget(), let frame = target.frame else { return false }
            // Where the pointer is, when it is over that window: that is the part the user is looking at.
            let spot = frame.contains(world.mouse) ? world.mouse : CGPoint(x: frame.midX, y: frame.midY)
            guard target.scroll(at: spot, down: pages * Double(frame.height), right: 0) == nil else { return false }
            target.leave()
            turnID += 1
            shown(did)
        case .open, .visit:
            var name: String?, address: String?
            if case .open(let app) = reflex { name = app }
            if case .visit(let url, _) = reflex { address = url }
            turnID += 1
            let id = turnID
            said = words
            reply = ""
            raw = ""
            note = nil
            question = nil
            activity = name.map { "\($0) 여는 중" } ?? "여는 중"
            phase = .working
            replyDone = .distantFuture
            let old = turn
            turn = Task { [weak self] in
                await old?.value
                guard let self, self.turnID == id else { return }
                let done = await self.opener(name, address, false)
                guard self.turnID == id else { return }
                self.turn = nil
                if Task.isCancelled {
                    // "멈춰" while it was opening.
                    self.activity = ""
                    self.phase = .idle
                    self.note = self.stopNote.flatMap { $0.isEmpty ? nil : $0 }
                    self.stopNote = nil
                    self.replyDone = Date()
                    return
                }
                shown(reflex.did, problem: done.ok ? nil : (name.map { "\($0) 열지 못했어" } ?? "열지 못했어"))
            }
        }
        return true
    }

    private func keepTiming(_ timing: LiveTiming) {
        timings.append(timing)
        if timings.count > 12 { timings.removeFirst(timings.count - 12) }
    }

    /// The numbers the tab shows are thrown away.
    func clearTimings() { timings = [] }

    /// The stop button, Esc, or "멈춰".
    func stop(_ words: String = "멈췄어") {
        // What the Mac repeats by itself stops with everything else.
        if routine != nil {
            trace?("live: repeating stopped by the user")
            endRoutine(isBusy ? nil : words)
        }
        guard isBusy else { return }
        trace?("live: stopped by the user")
        stopNote = words
        halt()
    }

    /// Ends the turn at hand: the request, the hands, a question that waits.
    private func halt() {
        turn?.cancel()
        // Whatever waited at a gate is not going to pass it.
        if let held = gate {
            gate = nil
            held.gate.settle(false)
        }
        hands?.releaseAll("halt")
        if let pending {
            self.pending = nil
            pending.resume(returning: false)
        }
    }

    private func begin(_ words: String, spoken: Bool, gate: LiveGate? = nil) {
        let old = turn
        var cut: String?
        if old != nil, isBusy {
            let did = hands.flatMap { $0.stats.actions > 0 ? $0.summary : nil } ?? "아직 아무것도 하지 않음"
            cut = "\"\(String(said.prefix(300)))\" — 그때까지 한 것: \(did)"
            trace?("live: cut by new words")
            stopNote = ""
            halt()
        }
        turnID += 1
        let id = turnID
        self.gate = gate.map { (id, $0) }
        said = words
        reply = ""
        raw = ""
        note = nil
        question = nil
        activity = ""
        takenOverBy = nil
        phase = .thinking
        replyDone = .distantFuture
        warmUp()
        let loud = spoken && soundsNow
        turn = Task { [weak self] in
            // The turn before has let go of everything before this one looks at the screen.
            await old?.value
            guard let self, !Task.isCancelled, self.turnID == id else { return }
            await self.run(words, spoken: spoken, loud: loud, cut: cut, id: id)
        }
    }

    // MARK: A turn

    private func run(_ words: String, spoken: Bool, loud: Bool, cut: String?, id: Int) async {
        let began = Date()
        stopNote = nil
        stats.turns += 1
        var timing = LiveTiming(id: id, at: began, model: speed.model.word, spoken: spoken)
        timing.heardFor = waitedToHear
        timing.judged = waitedForJudge
        timing.early = early?.id == id
        waitedToHear = nil
        waitedForJudge = nil
        clocking = timing
        // From the first word on: by the time the hands start, it is known whether the user's own are still busy.
        world.watchTouches(true)
        defer { world.watchTouches(false) }
        // Its own cursor: the work goes into one window, and the pointer and keyboard stay the user's.
        let ghost = ownCursor ? ghostFinder.map { GhostWorld(base: world, finder: $0) } : nil
        if let ghost {
            let offLimits = AssistantHands.guarded.union(center.hiddenIDs)
            ghost.refusal = { offLimits.contains($0) ? "그 창은 대신 조작하지 않는 앱의 것임 (시스템 설정, 시스템 확인 창, 비밀번호 앱, 사용자가 빼 둔 앱). 사용자가 직접 해야 함" : nil }
            ghost.onCursor = cursor
            ghost.trace = trace
            ghost.keysElsewhere = { [weak self] in self?.isTyping ?? false }
        }
        self.ghost = ghost
        let hands = AssistantHands(world: ghost ?? world, options: handsOptions ?? .current, quick: quick)
        hands.pace = pace
        hands.hidden = center.hiddenIDs
        hands.trace = trace
        hands.onStep = { [weak self] step in if self?.turnID == id { self?.activity = step } }
        hands.onTrip = { [weak self, weak hands, weak ghost] stop in
            guard let self, self.turnID == id else { return }
            self.trace?("live: the watch ended the turn (\(stop))")
            if self.stopNote == nil {
                self.stopNote = Self.words(for: stop, by: hands?.touchedBy, locked: hands?.lockedOut ?? false, inWindow: ghost?.isBound ?? false, obstruction: hands?.obstruction)
            }
            self.turn?.cancel()
        }
        self.hands = hands
        var firstPost: Date?
        hands.onPost = { if firstPost == nil { firstPost = Date() } }
        // An app opened or a menu picked is something done too, though no input was posted for it.
        var firstDone: Date? { (opened.turn == id && opened.count > 0) || (picked.turn == id && picked.count > 0) ? doneAt : nil }
        var answer = "", problem: String?
        do {
            answer = try await converse(words, spoken: spoken, loud: loud, cut: cut, hands: hands, id: id)
        } catch {
            if let stopNote { problem = stopNote }
            else if Task.isCancelled || error is CancellationError { problem = "" }
            else if let stop = error as? AssistantHands.Stop {
                problem = Self.words(for: stop, by: hands.touchedBy, locked: hands.lockedOut, inWindow: ghost?.isBound ?? false, obstruction: hands.obstruction)
                if stop == .notAllowed { center.needsAccessibility() }
            }
            else if let trouble = error as? Problem { problem = trouble == .noKey ? center.keyWords(casual: true) : "화면이 잠겨 있어서 아무것도 하지 않았어" }
            else { problem = AssistantAPI.words(for: error) }
        }
        hands.release()
        // What the answer asked to be repeated starts here, in the window the turn worked in (its own cursor
        // goes on with it). Otherwise the own cursor goes with the turn: the next one starts from the screen as it is.
        let plan = planned.flatMap { $0.turn == id ? $0.routine : nil }
        if planned?.turn == id { planned = nil }
        if let plan, problem == nil, turnID == id, isAwake {
            startRoutine(plan, ghost: ghost)
        } else {
            ghost?.reset()
        }
        if self.ghost === ghost { self.ghost = nil }
        // What was being repeated waited for this turn's hands: it goes on.
        if routineYields == id { routineYields = nil }
        let opens = opened.turn == id ? opened.count : 0, menus = picked.turn == id ? picked.count : 0
        let acted = hands.stats.actions > 0 || opens > 0 || menus > 0
        let gone = dismissed?.id == id
        if gate?.id == id { gate = nil }
        if var timing = clocking, timing.id == id {
            clocking = nil
            timing.settled = hands.stats.settled
            timing.actions = hands.stats.actions + opens + menus
            timing.firstAction = (firstPost ?? firstDone).map { $0.timeIntervalSince(began) }
            timing.total = Date().timeIntervalSince(began)
            // A turn that was thrown away is not one of the turns the numbers are about.
            if !gone, timing.requests > 0 { keepTiming(timing) }
        }
        if hands.stats.actions > 0 {
            stats.actions += hands.stats.actions
            stats.firstAction = firstPost.map { $0.timeIntervalSince(began) }
            stats.done = Date().timeIntervalSince(began)
            trace?(String(format: "live turn: first action %.3f s, done %.3f s, %d actions", stats.firstAction ?? -1, stats.done ?? -1, hands.stats.actions))
        }
        // A turn that new words cut off leaves the bar to the turn that follows.
        guard turnID == id else {
            if isAwake, acted || !answer.isEmpty { remember(words, answer, hands, opens: opens, menus: menus, cut: "끼어들어서 끊김", at: began) }
            return
        }
        self.hands = nil
        turn = nil
        pending = nil
        question = nil
        activity = ""
        takenOverBy = nil
        let silent = gone || answer.trimmingCharacters(in: .whitespacesAndNewlines) == "∅" || (answer.isEmpty && problem == nil && !acted)
        if silent {
            // Not meant for the bar: nothing is shown and nothing is remembered.
            reply = ""
            said = ""
            trace?("live: not addressed")
            let counts = dismissed.map { $0.id != id || $0.counts } ?? true
            if gone { dismissed = nil }
            if spoken, counts {
                strangers += 1
                if strangers >= Self.strangersAllowed, !nameOnly {
                    nameOnly = true
                    nameOnlySince = Date()
                    note = "나한테 하는 말이 아닌 것 같아서, 이제 \"클로드\"라고 부를 때만 들을게"
                    trace?("live: name only from here")
                }
            }
        } else {
            strangers = 0
            lastWords = Date()
            reply = answer.hasPrefix("∅") ? "" : answer
            if let problem, !problem.isEmpty { note = problem }
            remember(words, reply, hands, opens: opens, menus: menus, cut: problem.map { $0.isEmpty ? "중간에 멈춤" : $0 } ?? "", at: began)
        }
        phase = .idle
        replyDone = Date()
    }

    private func remember(_ words: String, _ answer: String, _ hands: AssistantHands, opens: Int = 0, menus: Int = 0, cut: String, at: Date) {
        let did = [hands.stats.actions > 0 ? hands.summary : "", opens > 0 ? "앱 · 주소 열기 \(opens)번" : "", menus > 0 ? "메뉴 고르기 \(menus)번" : ""]
            .filter { !$0.isEmpty }.joined(separator: ", ")
        history.append(AssistantPrompt.LiveExchange(words: words, reply: answer, did: did, cut: cut, at: at))
        if history.count > 12 { history.removeFirst(history.count - 12) }
    }

    static func words(for stop: AssistantHands.Stop, by kind: TouchKind? = nil, locked: Bool = false, inWindow: Bool = false, obstruction: String? = nil) -> String {
        switch stop {
        case .touched:
            if locked { return "화면이 잠겨서 멈췄어" }
            // With its own cursor only a touch of the very window it works in ends the work.
            if inWindow { return kind == .key ? "내가 일하던 창에 네가 직접 입력해서 멈췄어" : "내가 일하던 창을 네가 직접 눌러서 멈췄어" }
            return kind?.words ?? "네가 직접 하길래 멈췄어"
        case .obstructed: return obstruction ?? "일하던 창을 쓸 수 없게 돼서 멈췄어"
        case .secret: return "비밀번호 칸이나 시스템 창이 나와서 멈췄어. 여기는 직접 해 줘"
        case .notAllowed: return "손쉬운 사용 권한이 없어서 대신 누를 수 없어"
        case .blind: return "화면 기록 권한이 없어서 화면을 볼 수 없어"
        case .tooLong: return "너무 오래 걸려서 멈췄어"
        case .unsteady: return "화면이 계속 바뀌어서 멈췄어"
        }
    }

    /// One round's bookkeeping, shared between the stream that hands calls over and the runner that carries them out.
    @MainActor
    private final class Round {
        var results: [String: [String: Any]] = [:]
        var handed: Set<String> = []
        var failed = false
        /// Computer calls carried out or refused in this answer.
        var seen = 0
        /// Those of them that went out as a key or a mouse signal: only the screen can tell whether they took.
        /// (What was pressed by what the app says of itself, or picked by name, is known to be done.)
        var unsure = 0
        var lastAction: AssistantMessage.ToolCall?
        var stop: Error?
        var next: AssistantModel?
        var allowed = false
        /// The models this answer's model may pass the turn up to.
        var above: [AssistantModel] = []
        /// The answer asked to end the turn here (`finish`), and with what words.
        var finish: (id: String, say: String)?
        /// The answer asked for something to be repeated from here on (`repeat`).
        var routine: (id: String, plan: LiveRoutine, say: String)?
        /// When the first sign of the answer arrived.
        var firstSign: Date?
    }

    /// When an app was last opened or a menu picked by the turn at hand.
    @ObservationIgnored private var doneAt: Date?

    /// The turn at hand may show and do things: its words are known to be the bar's, and heard right.
    private func passes(_ id: Int) async -> Bool {
        guard let held = gate, held.id == id else { return true }
        return await held.gate.wait()
    }

    /// The gate of a turn opens: what was held back is shown.
    private func open(_ gate: LiveGate, of id: Int) {
        gate.settle(true)
        guard turnID == id else { return }
        if self.gate?.id == id { self.gate = nil }
        let shown = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !shown.isEmpty, !shown.hasPrefix("∅") { reply = shown }
    }

    /// The words of a turn were not the bar's, or not what was said: it ends, and leaves nothing behind. A
    /// request that had already left is charged for what was sent.
    private func dismiss(_ gate: LiveGate, of id: Int, counts: Bool) {
        gate.settle(false)
        guard turnID == id, isBusy else { return }
        dismissed = (id, counts)
        if let cost = firstInputCost, clocking?.id == id {
            stats.dollars += cost
            center.charge(cost, help: true)
        }
        trace?("live: a turn was thrown away before it did anything")
        stopNote = ""
        halt()
        // Whatever follows is not cutting anything off.
        phase = .idle
        said = ""
        reply = ""
        activity = ""
    }

    private func converse(_ words: String, spoken: Bool, loud: Bool, cut: String?, hands: AssistantHands, id: Int) async throws -> String {
        let key = center.key()
        guard !key.isEmpty else { throw Problem.noKey }
        let world = stage
        guard !world.isLocked else { throw Problem.locked }
        let hidden = center.hiddenIDs

        // The screen, in the same breath as the words. Where the hands must not go, it is looked at only.
        var handsOff: String?, blind: String?, picture: ScreenPicture?
        var shownOnly: ScreenMarks.Shown?
        let front = world.frontApp
        if world.isTypingSecret {
            handsOff = "비밀번호 입력칸이 열려 있어서 화면을 보지 않았고, 대신 조작하지도 않음. 사용자가 직접 해야 함"
            blind = "비밀번호 입력칸이 열려 있어서 지금 화면은 보지 않았습니다."
        } else if AssistantHands.guarded.union(hidden).contains(front) {
            handsOff = "지금 앞에 있는 것은 대신 조작하지 않는 화면임 (시스템 설정, 시스템 확인 창, 비밀번호 앱, 사용자가 빼 둔 앱). 사용자가 직접 해야 함"
            if ScreenEye.alwaysHidden.union(hidden).contains(front) {
                blind = "지금 앞에 있는 앱은 사용자가 보지 않기로 한 앱이라 화면은 보지 않았습니다."
            } else if let seen = try? await world.look(display: nil, width: AssistantHands.pictureWidth, hiding: hidden) {
                picture = seen
                shownOnly = (seen, front, world.windows())
            }
        } else {
            do { picture = try await hands.see() } catch AssistantHands.Stop.blind {
                blind = "화면 기록 권한이 없어서 지금 화면은 보지 못했습니다. 화면을 봐야 답할 수 있으면 시스템 설정 → 개인정보 보호 및 보안 → 화면 기록에서 ATFM을 켜 달라고 말합니다."
                handsOff = "화면을 볼 수 없어서 대신 조작하지 않음"
            }
        }
        try Task.checkCancellation()
        if picture == nil, blind == nil { blind = "지금 화면은 찍지 못했습니다." }

        let scene = quick ? front : { () -> String in
            let scene = ScreenEye.scene()
            return scene.appName + (scene.windowTitle.isEmpty ? "" : " — \(String(scene.windowTitle.prefix(80)))")
        }()
        let all = world.displays
        var opening = AssistantPrompt.liveOpening(words: words, spoken: spoken, loud: loud, scene: scene, history: history, cut: cut,
                                                  problem: blind, now: Date(), routine: routineNote)
        if let picture {
            opening += " (\(picture.width) × \(picture.height)"
            if all.count > 1, let index = all.firstIndex(where: { $0.id == picture.display }) { opening += ", 디스플레이 \(all.count)개 중 \(index + 1)번. 다른 디스플레이는 switch_display로 봄" }
            opening += ")"
        }
        var first: [[String: Any]] = [["type": "text", "text": opening]]
        if let picture { first.append(picture.block) }
        // What the window in front lets be pressed by its name, as the app itself tells it.
        if picture != nil, handsOff == nil, let named = hands.named { first.append(["type": "text", "text": named]) }
        var messages: [[String: Any]] = [["role": "user", "content": first]]

        var setup = speed
        let memory = center.memory.prompt(whileLooking: false)
        let options = handsOptions ?? AssistantHands.Options.current
        var retried = false, recovered = false
        var rounds = 0
        // The conversation kept on the API's side: the answer to carry on from, and how much of it is there already.
        var keeps = threads && !threadsBroken, keptAfter: String?, keptCount = 0
        if let since = clocking?.at { clocking?.prepared = Date().timeIntervalSince(since) }
        while rounds < Self.mostRounds {
            rounds += 1
            try Task.checkCancellation()
            if phase != .working { phase = .thinking }
            // "결과 확인 중" is over once the picture is taken: from here the model is deciding.
            if rounds > 1, takenOverBy == nil { activity = "다음 할 일 정하는 중" }
            var call = AssistantAPI.Call(apiKey: key, model: setup.model, effort: setup.effort, system: AssistantPrompt.liveSystem(memory: memory, speed: setup, ownCursor: ghost != nil),
                                         messages: messages, tools: AssistantPrompt.liveTools(speed: setup, zoom: options.zooms, displays: all.count, ownCursor: ghost != nil),
                                         maxTokens: 6000, thinking: setup.thinking, fallback: setup.fallback)
            call.fast = fastOutput && !fastBroken && setup.model.hasFastMode
            if keeps {
                if let keptAfter {
                    call.thread = .carryOn(after: keptAfter)
                    call.messages = Array(messages[keptCount...])
                    clocking?.kept = true
                } else {
                    call.thread = .create
                }
            }
            trace?("live asks \(setup.model.word) · \(call.messages.count) of \(messages.count) messages\(call.thread == nil ? "" : " · kept")\(call.fast ? " · fast" : "")")
            let round = Round()
            round.above = setup.above
            let (stream, feed) = AsyncStream<AssistantMessage.ToolCall>.makeStream()
            // Carries the calls out one by one, as they arrive — while the answer is still streaming in.
            let runner = Task { @MainActor [weak self] in
                for await call in stream {
                    guard let self, round.stop == nil, !Task.isCancelled else { continue }
                    // Nothing is done before the words are known to be the bar's, and heard right.
                    guard await self.passes(id), !Task.isCancelled else { continue }
                    await self.carryOut(call, round: round, hands: hands, handsOff: handsOff, shownOnly: shownOnly)
                }
            }
            freshText = true
            let reply: AssistantMessage
            let asked = Date()
            do {
                reply = try await withTaskCancellationHandler {
                    try await ask(call, { [weak self] event in
                        if round.firstSign == nil { round.firstSign = Date() }
                        self?.show(event)
                    }, { call in
                        if round.firstSign == nil { round.firstSign = Date() }
                        round.handed.insert(call.id)
                        feed.yield(call)
                    })
                } onCancel: {
                    runner.cancel()
                }
                // What the stream did not hand over one by one (an answer that came whole): now, in order.
                for call in reply.toolCalls where !round.handed.contains(call.id) { feed.yield(call) }
                feed.finish()
            } catch {
                feed.finish()
                await runner.value
                if let stop = round.stop { throw stop }
                if !Task.isCancelled, round.seen == 0 {
                    // The API would not keep the conversation, or not write faster: the same request without
                    // that, and not asked for again. (A kept conversation that has merely run out is normal.)
                    if let trouble = error as? AssistantAPI.ThreadTrouble, call.thread != nil {
                        trace?("live: the conversation could not be kept (\(trouble.code)); sending all of it")
                        if !trouble.isExpiry { threadsBroken = true }
                        keeps = false
                        keptAfter = nil
                        rounds -= 1
                        continue
                    }
                    if call.fast, case ClaudeError.http(let status, _, _, _) = error, status == 400 || status == 403 || status == 429 {
                        trace?("live: faster writing was refused (\(status)); at the usual speed from here")
                        fastBroken = true
                        rounds -= 1
                        continue
                    }
                }
                // Whatever went wrong: what follows in this turn is sent whole.
                keeps = false
                keptAfter = nil
                guard !Task.isCancelled, AssistantHands.isPassing(error) else { throw error }
                stats.requests += 1
                if round.seen == 0, !retried {
                    // Nothing was done yet: the same request once more.
                    retried = true
                    rounds -= 1
                    trace?("live: request failed; trying again")
                    activity = "연결이 끊겨서 다시 시도하는 중"
                    try await Task.sleep(nanoseconds: quick ? 30_000_000 : 1_200_000_000)
                    activity = ""
                    continue
                }
                guard round.seen > 0, !recovered, handsOff == nil else { throw error }
                // The answer broke off after some of its actions were carried out. It is never sent again as it
                // was: the model is told what happened and shown the screen as it is now.
                recovered = true
                trace?("live: answer broke off after \(round.seen) action(s); looking again")
                let seen = try await hands.see()
                var tail = messages[messages.count - 1]["content"] as? [[String: Any]] ?? []
                tail.append(["type": "text", "text": "(방금 답은 오다가 연결이 끊겼습니다. 끊기기 전에 그 답의 동작 \(round.seen)개가 이미 실행됐습니다: \(hands.summary). 같은 동작을 되풀이하지 말고, 지금 화면(\(seen.width) × \(seen.height))을 보고 남은 일만 이어서 하세요.)"])
                tail.append(seen.block)
                messages[messages.count - 1]["content"] = tail
                continue
            }
            let answered = Date(), sign = round.firstSign ?? answered
            await withTaskCancellationHandler { await runner.value } onCancel: { runner.cancel() }
            stats.requests += 1
            let cost = reply.usage.dollars(setup.model) * (call.fast ? 2 : 1)
            stats.dollars += cost
            center.charge(cost, help: true)
            if rounds == 1 {
                var input = reply.usage
                input.output = 0
                firstInputCost = input.dollars(setup.model) * (call.fast ? 2 : 1)
            }
            if clocking?.id == id {
                clocking?.requests += 1
                clocking?.waited += sign.timeIntervalSince(asked)
                if clocking?.firstWait == nil { clocking?.firstWait = sign.timeIntervalSince(asked) }
                clocking?.wrote += answered.timeIntervalSince(sign)
                clocking?.cached += reply.usage.cacheRead
                clocking?.fresh += reply.usage.input + reply.usage.cacheWrite
            }
            trace?(String(format: "live answer: first sign after %.3f s, whole after %.3f s", sign.timeIntervalSince(asked), answered.timeIntervalSince(asked)))
            if let stop = round.stop { throw stop }
            try Task.checkCancellation()

            let calls = reply.toolCalls
            // Cut off at the length limit: a half-finished call cannot stay in the conversation unanswered.
            if reply.stopReason == "max_tokens", !calls.isEmpty { throw ClaudeError.stream(type: "max_tokens", message: "") }
            let content = reply.replay
            guard !content.isEmpty else { throw ClaudeError.empty(stopReason: reply.stopReason) }
            messages.append(["role": "assistant", "content": content])
            // From here the API has this much of the conversation (where it keeps it at all).
            if keeps, let answer = reply.id, reply.stopReason != "pause_turn" {
                keptAfter = answer
                keptCount = messages.count
            } else {
                keeps = false
                keptAfter = nil
            }
            if calls.isEmpty {
                if reply.stopReason == "pause_turn" { continue }
                guard await passes(id) else { throw CancellationError() }
                return reply.text
            }
            // The answer ended with `repeat`: from here the Mac goes on by itself, at its pace, and the turn is
            // over — no picture, no second request. (A `finish` right after it only says the same.)
            if let asked = round.routine {
                let last = calls.last?.id, before = calls.dropLast().last?.id
                var why: String?
                if !(last == asked.id || (round.finish != nil && last == round.finish?.id && before == asked.id)) {
                    why = "repeat가 그 답의 맨 마지막이 아니어서 시작하지 않음. 준비 동작이 있으면 먼저 하고, repeat는 답의 맨 마지막에 한 번만 부를 것"
                } else if handsOff != nil || round.failed {
                    why = "앞의 동작 가운데 실행되지 않은 것이 있어서 되풀이를 시작하지 않음. 결과와 사진을 보고 다시 정할 것"
                }
                guard let why else {
                    planned = (id, asked.plan)
                    stats.oneShots += 1
                    if clocking?.id == id { clocking?.oneShot = true }
                    trace?("live: the Mac repeats from here, without a model")
                    let line = [asked.say, round.finish?.say ?? "", reply.text].first { !$0.isEmpty }
                    return line ?? "\(asked.plan.cadence) 되풀이할게. 그만하려면 \"멈춰\"라고 해"
                }
                trace?("live: repeat not started")
                round.results[asked.id] = ["type": "tool_result", "tool_use_id": asked.id, "is_error": true, "content": why]
            }
            // The answer ended with `finish`: when everything before it was carried out, the turn is over here —
            // no picture, no second request. What went out as a key or a mouse signal has to show on the screen
            // first; what was pressed or picked by name is known to be done, and is not looked at again. And a
            // `finish` by itself is simply the end: the model has seen what it needed (it used to be sent
            // back for one more answer that said the same in words).
            if let finish = round.finish {
                var why: String?
                if calls.last?.id != finish.id {
                    why = "finish가 그 답의 맨 마지막이 아니어서 끝내지 않음"
                } else if round.failed || (handsOff != nil && calls.count > 1) {
                    why = "앞의 동작 가운데 실행되지 않은 것이 있어서 끝내지 않음. 결과와 사진을 보고 이어서 할 것"
                } else if round.unsure > 0, try await !hands.showsChange() {
                    why = "동작 뒤에 화면이 전혀 달라지지 않아서 끝내지 않음. 사진에서 동작이 먹혔는지 확인할 것"
                }
                guard let why else {
                    if round.seen > 0 {
                        stats.oneShots += 1
                        if clocking?.id == id { clocking?.oneShot = true }
                    }
                    trace?(round.seen == 0 ? "live: ended on a finish by itself" : round.unsure == 0 ? "live: ended on the last action, known to be done" : "live: ended on the last action, without another request")
                    return finish.say.isEmpty ? reply.text : finish.say
                }
                trace?("live: finish not honoured")
                round.results[finish.id] = ["type": "tool_result", "tool_use_id": finish.id, "is_error": true, "content": why]
            }
            var results: [[String: Any]] = calls.map { call in
                round.results[call.id] ?? ["type": "tool_result", "tool_use_id": call.id, "is_error": true, "content": "Not executed."]
            }
            // The screen once it has come to rest, on the last action's result.
            if handsOff == nil, options.observes, !round.failed, let last = round.lastAction, !AssistantHands.lookers.contains(last.name),
               let index = calls.firstIndex(where: { $0.id == last.id }) {
                let before = results[index]["content"] as? [[String: Any]] ?? []
                results[index]["content"] = before + (try await hands.aftermath(of: round.seen))
            }
            messages.append(["role": "user", "content": results])
            if let next = round.next, next != setup.model {
                // Another model: what the API kept was this one's conversation.
                keeps = false
                keptAfter = nil
                setup = LiveSpeed.speed(of: next)
                takenOverBy = next
                activity = "\(next.title)에게 넘기는 중"
                trace?("live: handed over to \(next.word)")
            }
        }
        throw AssistantHands.Stop.tooLong
    }

    /// One tool call of an answer. Its result is kept for the request that follows.
    private func carryOut(_ call: AssistantMessage.ToolCall, round: Round, hands: AssistantHands, handsOff: String?, shownOnly: ScreenMarks.Shown?) async {
        var result: [String: Any] = ["type": "tool_result", "tool_use_id": call.id]
        if let toolset = call.toolset { result["toolset_name"] = toolset }
        func say(_ text: String) { result["content"] = text }
        func refuse(_ text: String) { result["is_error"] = true; result["content"] = text }
        func text(_ key: String) -> String { (call.input[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        defer { round.results[call.id] = result }

        // The own cursor's tools that go by name are the hands' as much as a click is.
        let byName = call.name == "context_menu" || call.name == "press"
        if byName, ghost == nil { return refuse("여기서는 쓸 수 없음. 좌표로 누를 것") }
        if call.toolset == "computer" || call.name == "switch_display" || byName {
            if let handsOff { return refuse(handsOff) }
            do {
                if !hands.isHolding {
                    if asksFirst, !round.allowed, !AssistantHands.lookers.contains(call.name) {
                        guard await confirm("대신 조작해도 돼?") else {
                            round.failed = true
                            return refuse("사용자가 지금은 대신 조작하지 말라고 함. 조작하지 말고, 직접 하는 방법을 짧게 말할 것")
                        }
                        round.allowed = true
                    }
                    if isTyping { endTyping() }
                    phase = .working
                    changed?()                  // the bar lets clicks through from here on
                    try await hands.hold()
                }
                // What the Mac repeats by itself waits while this turn's own hands are at work.
                if routine != nil, !AssistantHands.lookers.contains(call.name) { routineYields = turnID }
                phase = .working
                var failed = round.failed
                result = try await hands.result(for: call, first: round.seen == 0, failed: &failed)
                round.failed = failed
                round.seen += 1
                round.lastAction = call
                if !failed, !AssistantHands.lookers.contains(call.name), call.name != "wait", !hands.tookForSure { round.unsure += 1 }
            } catch {
                round.stop = error
                refuse("Stopped.")
            }
            return
        }
        guard !call.broken else { return refuse("인자가 올바른 JSON이 아님. 다시 부를 것") }
        trace?("live tool \(call.name)")
        let world = stage
        switch call.name {
        case "point_at_screen":
            activity = "화면에 표시하는 중"
            board.trace = trace
            let pointed = ScreenMarks.point(call.input["marks"] as? [[String: Any]], shown: hands.shown ?? shownOnly, world: world, hiding: center.hiddenIDs, board: board)
            pointed.refused ? refuse(pointed.words) : say(pointed.words)
        case "open":
            let app = text("app"), address = text("url")
            guard !app.isEmpty || !address.isEmpty else { return refuse("app이나 url 가운데 하나는 있어야 함") }
            if asksFirst, !round.allowed {
                guard await confirm(app.isEmpty ? "이 주소를 열어도 돼?" : "\(app) 열어도 돼?") else {
                    round.failed = true
                    return refuse("사용자가 지금은 열지 말라고 함. 열지 말고, 직접 여는 방법을 짧게 말할 것")
                }
                round.allowed = true
            }
            if isTyping { endTyping() }
            phase = .working
            activity = app.isEmpty ? "주소 여는 중" : "\(app) 여는 중"
            let done = await opener(app.isEmpty ? nil : app, address.isEmpty ? nil : address, call.input["in_background"] as? Bool ?? false)
            guard !Task.isCancelled else { return refuse("Stopped.") }
            guard done.ok else { return refuse(done.words) }
            opened = opened.turn == turnID ? (turnID, opened.count + 1) : (turnID, 1)
            doneAt = doneAt.flatMap { opened.count > 1 ? $0 : nil } ?? Date()
            hands.expecting(0.8)
            // With its own cursor: the window that was opened is where the work goes on. A cold start may take a
            // moment before there is a window at all.
            if let ghost, !ghost.usesScreen, let pid = done.pid {
                var tries = 0
                while !ghost.bind(pid: pid), tries < (quick ? 1 : 8), !Task.isCancelled {
                    tries += 1
                    try? await Task.sleep(nanoseconds: quick ? 10_000_000 : 250_000_000)
                }
            }
            // What the screen looks like now goes back with it, as after any action of the hands — unless what came
            // to the front is something the hands keep away from (System Settings, a password field).
            let offLimits = AssistantHands.guarded.contains(world.frontApp) || world.isTypingSecret
            result["content"] = [["type": "text", "text": done.words + (offLimits ? ". 지금 앞에 있는 것은 보지도 조작하지도 않는 화면이라, 여기서부터는 사용자가 직접 해야 함" : "")]] as [[String: Any]]
            if handsOff == nil, !offLimits {
                round.seen += 1
                round.lastAction = call
            }
        case "menu":
            guard let ghost else { return refuse("여기서는 쓸 수 없음") }
            if let handsOff { return refuse(handsOff) }
            let path = (call.input["path"] as? [String] ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            guard !path.isEmpty else { return refuse("path가 비어 있음. 예: [\"파일\", \"새로운 탭\"]") }
            guard !ghost.usesScreen else { return refuse("지금은 진짜 마우스를 쓰는 중이라 메뉴는 화면에서 직접 누를 것") }
            if asksFirst, !round.allowed {
                guard await confirm("대신 조작해도 돼?") else {
                    round.failed = true
                    return refuse("사용자가 지금은 대신 조작하지 말라고 함. 조작하지 말고, 직접 하는 방법을 짧게 말할 것")
                }
                round.allowed = true
            }
            if isTyping { endTyping() }
            phase = .working
            activity = "메뉴에서 고르는 중"
            if let why = ghost.menu(path) { return refuse(why) }
            picked = picked.turn == turnID ? (turnID, picked.count + 1) : (turnID, 1)
            if opened.turn != turnID, picked.count == 1 { doneAt = Date() }
            hands.expecting(0.4)
            result["content"] = [["type": "text", "text": "메뉴 \(path.joined(separator: " → ")) 고름"]] as [[String: Any]]
            round.seen += 1
            round.lastAction = call
        case "use_real_mouse":
            guard let ghost else { return refuse("여기서는 쓸 수 없음") }
            if let handsOff { return refuse(handsOff) }
            guard !ghost.usesScreen else { return say("이미 사용자의 진짜 마우스와 키보드를 쓰는 중") }
            if isTyping { endTyping() }
            phase = .working
            activity = "네 마우스를 쓰려고 기다리는 중"
            // The pointer is the user's: it is taken only once their hands are off it.
            guard await hands.retake({ ghost.useScreen() }, undo: { ghost.useWindow() }) else {
                return refuse("사용자가 지금 마우스나 키보드를 쓰고 있어서 진짜 마우스를 가져오지 못함. 전용 커서로 할 수 있는 다른 길이 없으면, 이 일에는 사용자의 마우스가 필요하니 손을 잠깐 떼고 다시 말해 달라고 한 문장으로 말할 것")
            }
            ghost.bringForward()
            try? await Task.sleep(nanoseconds: quick ? 10_000_000 : 450_000_000)
            guard !Task.isCancelled else { return refuse("Stopped.") }
            result["content"] = [["type": "text", "text": "이제부터 사용자의 진짜 마우스와 키보드를 씀. 사용자가 손을 대면 그 자리에서 멈춤. 일하던 창을 앞으로 가져왔고, 아래 사진은 전체 화면임"]] as [[String: Any]]
            round.seen += 1
            round.lastAction = call
        case "repeat":
            if let handsOff { return refuse(handsOff) }
            let read = LiveRoutine.read(call.input)
            guard let plan = read.routine else { return refuse(read.why ?? "repeat를 읽지 못함") }
            guard AssistantHands.isAllowed else {
                round.stop = AssistantHands.Stop.notAllowed
                return refuse("Stopped.")
            }
            if asksFirst, !round.allowed {
                guard await confirm("\(plan.cadence) 되풀이해도 돼?") else {
                    round.failed = true
                    return refuse("사용자가 지금은 하지 말라고 함. 하지 말고, 하지 않았다고 한 문장으로 말할 것")
                }
                round.allowed = true
            }
            round.routine = (call.id, plan, text("say"))
            say("되풀이를 시작함")
        case "stop_repeat":
            guard let running = routine else { return say("지금 되풀이하는 것이 없음") }
            let line = running.line(rounds: routineRounds, paused: false)
            endRoutine(nil)
            say("되풀이를 멈춤 (\(line))")
        case "confirm":
            let action = text("action")
            guard !action.isEmpty else { return refuse("action이 비어 있음") }
            // The user's hand may go to the button: the Mac is given back while the question is up.
            hands.release()
            if await confirm(action) {
                round.allowed = true
                say("사용자가 허락함. 이어서 할 것")
            } else {
                say("사용자가 허락하지 않음. 그 동작은 하지 말고, 하지 않았다고 한 문장으로 말할 것")
            }
        case "remember":
            guard let file = MemoryFile(rawValue: text("category")), !text("fact").isEmpty else { return refuse("category 또는 fact가 올바르지 않음") }
            center.memory.add(String(text("fact").prefix(300)), to: file)
            say("기억함")
        case "search_notes":
            activity = "기억 찾아보는 중"
            say(center.memory.search(text("query")))
        case "add_to_checklist":
            guard !text("text").isEmpty, let add = center.addToChecklist else { return refuse("넣을 내용이 없음") }
            add(text("text"), call.input["someday"] as? Bool ?? false)
            say("체크리스트에 넣음")
        case "listen":
            let back = (call.input["seconds"] as? NSNumber)?.doubleValue ?? 20
            let ahead = min(max(0, (call.input["wait"] as? NSNumber)?.doubleValue ?? 0), MacEar.longestAhead)
            let language = EarLanguage(word: text("language")) ?? center.earLanguage
            // The watching side has been writing it down as it went, and reaches further back.
            if ahead <= 0, center.isWatching, center.listens, let report = center.heardReport(seconds: back) { return say(report) }
            activity = ahead > 0 ? "맥에서 나오는 소리 듣는 중" : "방금 나온 소리 받아 적는 중"
            let hidden = center.hiddenIDs
            let words: String
            if let hearMac {
                words = await hearMac(min(max(0, back), MacEar.furthestBack), ahead, language)
            } else {
                words = await MacEar.listen(back: back, ahead: ahead, language: language, hidden: hidden)
            }
            guard !Task.isCancelled else { return }
            say(words)
        case "finish":
            // Whether the turn ends here is decided when the whole answer is in (see `converse`).
            round.finish = (call.id, text("say"))
            say("끝냄")
        case "hand_over":
            guard let next = AssistantModel(word: text("to")), round.above.contains(next) else { return refuse("넘길 수 없는 모델") }
            round.next = next
            say("\(next.title)가 이어받음. 지금까지의 화면과 결과를 보고 이어서 답할 것")
        default:
            refuse("\(call.name)은 여기서 쓸 수 없음")
        }
    }

    private func confirm(_ words: String) async -> Bool {
        guard !Task.isCancelled else { return false }
        question = words
        phase = .asking
        trace?("live: asking")
        let yes = await withCheckedContinuation { pending = $0 }
        question = nil
        if !Task.isCancelled { phase = yes ? .working : .thinking }
        return yes
    }

    /// 응 / 아니 — by the buttons, by voice, or typed.
    func settle(_ yes: Bool) {
        guard let pending else { return }
        self.pending = nil
        lastWords = Date()
        trace?("live: answered \(yes ? "yes" : "no")")
        pending.resume(returning: yes)
    }

    private func show(_ event: AssistantStream.Event) {
        switch event {
        case .text(let piece):
            if freshText {
                freshText = false
                raw = ""
            }
            raw += piece
            // Nothing shows before the words are known to be the bar's.
            if let gate, gate.id == turnID, gate.gate.verdict == nil { return }
            // "∅" means the words were not for the bar: it never shows.
            let shown = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            reply = shown.hasPrefix("∅") ? "" : shown
        case .began(let kind, let name):
            if let gate, gate.id == turnID, gate.gate.verdict == nil { return }
            if kind == "server_tool_use" { activity = name == "web_fetch" ? "페이지 읽는 중" : "웹에서 찾는 중" }
        case .called:
            break
        }
    }

    // MARK: The microphone

    private func restartVoice() {
        stopVoice()
        guard listens else { return mic = .off }
        // A run on made-up data never opens a microphone: its words come from a script.
        guard opensMicrophone else { return mic = .on }
        guard #available(macOS 26.0, *) else { return mic = .needs(.newerMac) }
        mic = .starting
        voiceID += 1
        let id = voiceID
        let voice = MicVoice()
        voice.onEvent = { [weak self] event in
            guard let self, self.voiceID == id else { return }
            self.heardFromMicrophone(event)
        }
        self.voice = voice
        let language = Locale(identifier: center.earLanguage.rawValue), settings = voiceSettings
        Task { [weak self] in
            let state = await voice.start(language: language, settings: settings)
            guard let self, self.voiceID == id, self.isAwake else { return voice.stop() }
            self.mic = state
            if state != .on { self.voice = nil }
            self.trace?("live: microphone \(state)")
            self.syncSound()
        }
    }

    private func stopVoice() {
        voiceID += 1
        if #available(macOS 26.0, *), let voice = voice as? MicVoice { voice.stop() }
        voice = nil
        mic = .off
        level = 0
        heard = ""
        if phase == .hearing { phase = .idle }
        // The next microphone starts with the sound as it is.
        cutRoom = nil
        separatesNow = false
        macPart = nil
        closingAt = nil
        if let early {
            self.early = nil
            dismiss(early.gate, of: early.id, counts: false)
        }
        syncSound()
    }

    private var voiceSettings: VoiceTurns.Settings {
        var settings = VoiceTurns.Settings()
        settings.endPause = patience.seconds
        return settings
    }

    private func pushVoiceSettings() {
        if #available(macOS 26.0, *), let voice = voice as? MicVoice { voice.update(voiceSettings) }
    }

    /// The microphone button of the bar.
    func toggleListening() { listens.toggle() }

    /// After the user allowed the microphone or fetched the language model.
    func retryVoice() { if isAwake { restartVoice() } }

    /// What speaking would need, found out without asking for anything: the settings show it before the bar is ever woken.
    func checkVoice() {
        guard opensMicrophone else { return }
        guard #available(macOS 26.0, *) else { return missing = .newerMac }
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        if status == .denied || status == .restricted { return missing = .microphone }
        let language = Locale(identifier: center.earLanguage.rawValue)
        Task { [weak self] in
            let (state, _) = await SpeechWriter.check(language)
            self?.missing = state == .ready ? nil : state == .unsupported ? .language : .model
        }
    }

    /// "받기": the language's transcriber comes from Apple, and only when the user asks for it.
    func fetchModel() {
        guard opensMicrophone, fetching == nil, #available(macOS 26.0, *) else { return }
        fetching = 0
        fetchProblem = nil
        let language = Locale(identifier: center.earLanguage.rawValue)
        Task { [weak self] in
            do {
                try await SpeechWriter.install(language) { done in
                    Task { @MainActor in if self?.fetching != nil { self?.fetching = done } }
                }
                self?.fetching = nil
                self?.missing = nil
                self?.retryVoice()
            } catch {
                self?.fetching = nil
                self?.fetchProblem = "모델을 받지 못했어요"
            }
        }
    }

    /// While another app has the microphone (a call, a meeting, a recording), the bar does not listen in.
    private func checkMicrophone() {
        guard #available(macOS 26.0, *), let voice = voice as? MicVoice else { return }
        var reason = AssistantEar.reasonNotToListen(hidden: [])
        if reason == nil, loudMode == .none, soundsNow { reason = "맥에서 소리가 나는 동안에는 듣지 않아요" }
        switch (mic, reason) {
        case (.on, let reason?):
            voice.setGate(true)
            mic = .paused(reason.contains("마이크") ? "다른 앱이 마이크를 쓰는 중이라 듣지 않아요" : reason)
            level = 0
        case (.paused, nil):
            voice.setGate(false)
            mic = .on
        default:
            break
        }
    }

    /// What the microphone side heard. Also the way in for a scripted voice.
    func heardFromMicrophone(_ event: VoiceEvent) {
        guard isAwake else { return }
        switch event {
        case .level(let value):
            level = value
        case .began:
            heard = ""
            macPart = nil
            closingAt = nil
            warmUp()
            if phase == .idle { phase = .hearing } else if isBusy { hearingOver = true }
        case .draft(let text):
            heard = text
            // The words are still changing: what was sent ahead was not what was said.
            if let early, VoiceWords.plain(text) != early.plain { abandonEarly() }
            // "멈춰" does not wait for the pause after it. (For what the Mac repeats by itself only in a quiet
            // room: over a video it waits until it is known whose word it was.)
            if isBusy || (routine != nil && !soundsNow), early == nil, VoiceWords.isStop(text) { stop("멈췄어") }
        case .closing(let text, let part, let after):
            closingAt = (Date(), after)
            sendEarly(text, mac: part)
        case .resumed:
            closingAt = nil
            abandonEarly()
        case .said(let text):
            heard = ""
            if phase == .hearing { phase = .idle }
            hearingOver = false
            let part = macPart
            macPart = nil
            // From the last sound to here: the pause that ended it, and the transcriber's last word.
            waitedToHear = closingAt.map { $0.after + Date().timeIntervalSince($0.at) }
            closingAt = nil
            trace?("live: heard \(text.count) characters" + (part.map { ", \(Int($0 * 100))% of the sound the Mac's own" } ?? ""))
            if let early {
                // The turn that left at the pause: it goes on if these are the words it left with.
                self.early = nil
                if early.id == turnID, isBusy, VoiceWords.plain(text) == early.plain, (part ?? 0) < Self.macsPart {
                    said = text
                    if clocking?.id == early.id { clocking?.heardFor = waitedToHear }
                    waitedToHear = nil
                    trace?("live: the words sent ahead were the words said")
                    return open(early.gate, of: early.id)
                }
                stats.earlyLost += 1
                dismiss(early.gate, of: early.id, counts: false)
            }
            receive(text, mac: part)
        case .mac(let part):
            macPart = part
        case .dropped:
            heard = ""
            macPart = nil
            closingAt = nil
            abandonEarly()
            hearingOver = false
            if phase == .hearing { phase = .idle }
        case .failed(let words):
            mic = .failed(words)
            if phase == .hearing { phase = .idle }
        }
    }

    /// The pause after the words has passed, and the transcriber is having its last word on them (a few tenths
    /// of a second, sometimes a whole one). Where the words as they stand would go straight to the model anyway,
    /// they go now: the picture is taken and the request leaves, and what comes back waits at a gate until
    /// `said` brings the same words. If it brings others, that turn is thrown away and the right one begins.
    private func sendEarly(_ text: String, mac part: Float?) {
        guard sendsEarly, early == nil, !isBusy, pending == nil, phase == .hearing || phase == .idle, center.hasKey else { return }
        let plain = VoiceWords.plain(text)
        guard plain.count >= 4, !VoiceWords.isNoise(text), !VoiceWords.isStop(text), VoiceWords.verdict(text) == .other else { return }
        // A word about the pace of what is being repeated never goes to a model.
        guard !(routine != nil && LiveRoutine.change(text) != nil) else { return }
        // Only what `receive` would take as it is: no Mac's sound in it, no room that has been talking to itself.
        guard (part ?? 0) < Self.macsPart else { return }
        guard VoiceWords.calls(text) || !(nameOnly || (loudMode != .all && !separatesNow && soundsNow)) else { return }
        // What is done without a model waits for the last word: it is done in no time anyway.
        guard !(reflexes && LiveReflex.match(text, knows: knowsApp) != nil) else { return }
        let gate = LiveGate(), before = turnID
        take(text, spoken: true, gate: gate)
        guard turnID != before else { return }
        early = (turnID, plain, gate)
        stats.early += 1
        trace?("live: sent ahead of the transcriber's last word")
    }

    /// The speaker went on, or it came to nothing: what was sent ahead is thrown away.
    private func abandonEarly() {
        guard let early else { return }
        self.early = nil
        stats.earlyLost += 1
        dismiss(early.gate, of: early.id, counts: false)
    }

    /// A spoken utterance. What is plainly for the bar goes through at once (its name, "stop" while it works, yes
    /// or no while it asks); what is plainly nothing (a hum, one syllable) is dropped. Anything else is taken as
    /// it is in a quiet room with nothing under way — and weighed first wherever taking it would cost something:
    /// a task that would be cut off, a Mac that is itself talking, a room that has been talking to itself.
    ///
    /// `part` is how much of the utterance's sound was the Mac's own, where that is being told apart: what the
    /// Mac said itself (a video, a song) is nobody's request and nobody's answer; where its sound was only part
    /// of it, the words are looked at before anything is done with them.
    private func receive(_ text: String, mac part: Float? = nil) {
        let asking = pending != nil
        // "Stop" stops, whoever said it: the worst that comes of it is a task to ask for again.
        if isBusy, VoiceWords.isStop(text) { return take(text, spoken: true) }
        if let part, part >= Self.macsOwn { return trace?("live: the Mac's own sound, not a voice") ?? () }
        // What the Mac repeats by itself: "멈춰" stops it, and a word about its pace changes it — on the spot,
        // with nobody asked, also over the sound of the very video it is turning the pages of. Only where that
        // sound cannot be told from a voice at all, or made up most of the word, is it left to the usual rules.
        if routine != nil, !asking {
            if VoiceWords.isStop(text) { return take(text, spoken: true) }
            if LiveRoutine.change(text) != nil, (part ?? 0) < Self.macsLikely, loudMode == .all || separatesNow || !soundsNow || VoiceWords.calls(text) {
                return take(text, spoken: true)
            }
        }
        let verdict = VoiceWords.verdict(text)
        if asking, verdict != .other {
            // Whose "yes" it was cannot be said: the question stays. A "no" is safe to take from anybody.
            if let part, part >= Self.macsLikely, verdict == .yes { return trace?("live: a yes that may have been the Mac's") ?? () }
            return take(text, spoken: true)
        }
        if VoiceWords.isNoise(text) { return trace?("live: a sound, not words") ?? () }
        if VoiceWords.calls(text) {
            strangers = 0
            nameOnly = false
            return take(text, spoken: true)
        }
        let mixed = (part ?? 0) >= Self.macsPart
        let guarded = nameOnly || (loudMode != .all && !separatesNow && soundsNow)
        guard guarded || isBusy || mixed else { return take(text, spoken: true) }
        // A plain request while a task is under way, with none of the Mac's sound in it and in a room where
        // nobody else has been talking: the user is correcting the bar. Nobody needs to be asked.
        // (So is what begins the way a correction does: "아니 그거 말고 …", "잠깐 …", "그리고 …".)
        if isBusy, !mixed, !guarded, VoiceWords.isRequest(text) || VoiceWords.isCorrection(text) {
            stats.unjudged += 1
            return take(text, spoken: true)
        }
        // The Mac's sound was in it: the words may be the video's. A quick judge reads them, conversation or not;
        // when it cannot be asked, the louder side wins — and a plain request in the user's own voice is not
        // lost for it, task under way or not.
        if mixed, !guarded { return weigh(text, otherwise: (part ?? 0) < Self.macsLikely && (!isBusy || VoiceWords.isRequest(text)), mixed: true) }
        // Not called by name: that only counts while a conversation is going on, and then a quick judge decides.
        guard isBusy || routine != nil || Date().timeIntervalSince(lastWords) < Self.followsFor else { return trace?("live: not called by name") ?? () }
        weigh(text, otherwise: !guarded)
    }

    /// `otherwise` is what happens to the words when nobody can be asked: what used to happen to them anyway.
    ///
    /// With nothing under way and words that read as a request, the turn begins at once and is held at a gate
    /// until the judge has spoken: the judge is the quicker of the two, so its question costs no time. While a
    /// task is under way the judge is waited for — the task must not be cut off for somebody else's words.
    private func weigh(_ text: String, otherwise: Bool, mixed: Bool = false) {
        // What the Mac repeats by itself is what the bar is doing, as far as the judge is concerned.
        let repeated = routine.map { "\($0.cadence) \($0.label.isEmpty ? "같은 동작을" : $0.label) 되풀이하는 중" }
        let task = isBusy ? said : repeated ?? said, busy = isBusy || repeated != nil, began = Date()
        stats.judged += 1
        trace?("live: weighing words that were not plainly for the bar")
        if !isBusy, pending == nil, center.hasKey, VoiceWords.isRequest(text), !(reflexes && LiveReflex.match(text, knows: knowsApp) != nil),
           !(routine != nil && LiveRoutine.change(text) != nil) {
            let gate = LiveGate(), before = turnID
            take(text, spoken: true, gate: gate)
            if turnID != before {
                let id = turnID
                Task { [weak self] in
                    guard let self else { return }
                    let mine = await self.ruled(text, task: task, busy: repeated != nil, otherwise: otherwise, mixed: mixed)
                    self.trace?("live: weighed meanwhile — \(mine ? "for the bar" : "not for the bar")")
                    if self.clocking?.id == id { self.clocking?.judged = Date().timeIntervalSince(began) }
                    mine ? self.open(gate, of: id) : self.dismiss(gate, of: id, counts: true)
                }
                return
            }
        }
        weighing?.cancel()
        weighing = Task { [weak self] in
            guard let self else { return }
            let mine = await self.ruled(text, task: task, busy: busy, otherwise: otherwise, mixed: mixed)
            guard !Task.isCancelled, self.isAwake else { return }
            self.trace?("live: weighed — \(mine ? "for the bar" : "not for the bar")")
            if mine {
                self.waitedForJudge = Date().timeIntervalSince(began)
                self.take(text, spoken: true)
            }
        }
    }

    /// Were these words meant for the bar? The fastest model says yes or no from the words and the task alone
    /// (no picture). When it cannot be asked, the answer is what used to happen anyway: in a quiet room the words
    /// are taken (and cut a task under way), a Mac that is talking is not listened to.
    private func ruled(_ words: String, task: String, busy: Bool, otherwise: Bool, mixed: Bool = false) async -> Bool {
        if let judge { return await judge(words, task, busy) }
        let key = center.key()
        guard !AssistantCenter.scratch, !key.isEmpty else { return otherwise }
        let system = """
        맥에서 사용자를 돕는 도우미 Claude가 마이크로 말소리를 들었습니다. 그 말이 도우미에게 한 말인지 가려냅니다.
        Y: 도우미에게 하는 지시, 정정, 질문, 멈추라는 말, 도우미가 하고 있는 일이나 방금 한 일에 대한 반응.
        N: 옆 사람과 나누는 말, 혼잣말, 영상 · 노래 · 방송에서 나온 말, 받아쓰기가 잘못 만든 뜻 없는 말이나 반 토막.
        Y 또는 N 한 글자만 답합니다.
        """
        let about = task.isEmpty ? "" : (busy ? "도우미가 지금 하고 있는 일: " : "도우미가 조금 전에 한 일: ") + String(task.prefix(200)) + "\n"
        let fast = LiveSpeed.fastest
        let call = AssistantAPI.Call(apiKey: key, model: fast.model, effort: fast.effort, system: system,
                                     messages: [["role": "user", "content": about + (mixed ? "맥에서 영상이나 음악 소리가 함께 나고 있었습니다. 그 소리 속의 말이 섞였을 수 있습니다.\n" : "")
                                                 + "방금 들린 말: " + String(words.prefix(300))]],
                                     maxTokens: 16, caches: false, thinking: fast.thinking, fallback: fast.fallback)
        let work = Task { try await AssistantAPI.send(call) }
        // Longer than this and the answer is not worth waiting for: the words go the way they used to.
        let limit = Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            work.cancel()
        }
        defer { limit.cancel() }
        guard let reply = try? await work.value else { return otherwise }
        let cost = reply.usage.dollars(fast.model)
        stats.dollars += cost
        center.charge(cost, help: true)
        let answer = reply.text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return answer.hasPrefix("Y") ? true : answer.hasPrefix("N") ? false : otherwise
    }

    // MARK: Again and again

    /// What a request is told about what the Mac is repeating (or was, a moment ago).
    private var routineNote: String? {
        if let routine {
            let steps = routine.steps.map(\.words).joined(separator: " → ")
            return "지금 맥이 혼자 되풀이하는 중: \(routine.cadence) \(steps)" + (routine.label.isEmpty ? "" : " (\(routine.label))")
                + ", 지금까지 \(routineRounds)번" + (routinePaused ? ", 사용자가 잠깐 멈춰 둠" : "")
                + ". 사용자의 말이 이 되풀이를 바꾸라는 것이면 repeat를 새로 부르고(새것으로 바뀜), 그만하라는 것이거나 새 부탁이 이 되풀이와 함께 갈 수 없으면 stop_repeat를 부르고, 상관없는 부탁이면 그대로 둡니다. 이 답이 computer 도구를 쓰는 동안에는 되풀이가 기다렸다가 답이 끝나면 이어집니다."
        }
        if let ended = routineEnded, Date().timeIntervalSince(ended.at) < 300 { return "조금 전까지 맥이 혼자 되풀이하던 것: \(ended.words)" }
        return nil
    }

    /// From here on the Mac does it by itself, at its pace. `ghost` is the own cursor of the turn that asked for
    /// it: the window it worked in is where the rounds go — or, where it had none yet, the window in front.
    private func startRoutine(_ plan: LiveRoutine, ghost: GhostWorld?) {
        endRoutine(nil)
        routineID += 1
        let id = routineID
        if let ghost, !ghost.isBound, !ghost.usesScreen { ghost.bindFront() }
        let hands = AssistantHands(world: ghost ?? world, options: handsOptions ?? .current, quick: quick)
        hands.pace = pace
        hands.hidden = center.hiddenIDs
        hands.trace = trace
        hands.onTrip = { [weak self, weak hands, weak ghost] stop in
            guard let self, self.routineID == id else { return }
            self.trace?("live: the watch ended the repeating (\(stop))")
            self.endRoutine(Self.words(for: stop, by: hands?.touchedBy, locked: hands?.lockedOut ?? false, inWindow: ghost?.isBound ?? false, obstruction: hands?.obstruction))
        }
        routine = plan
        routineRounds = 0
        routinePaused = false
        routineYields = nil
        routineHands = hands
        routineGhost = ghost
        routineBegan = Date()
        routineEnded = nil
        stats.routines += 1
        trace?(String(format: "live: repeating every %.2f s", plan.every))
        routineTask = Task { [weak self] in await self?.repeatLoop(id, hands: hands, ghost: ghost) }
        changed?()
    }

    /// The rounds. The pace holds from the start of one to the start of the next, whatever a round itself takes;
    /// a new pace counts from the round that is waiting.
    private func repeatLoop(_ id: Int, hands: AssistantHands, ghost: GhostWorld?) async {
        var why: String?
        do {
            try await hands.hold()
            guard routineID == id, let first = routine else { return }
            // A spot is given in the picture the model decided from: the same picture once more, to find it by.
            if first.steps.contains(where: { $0.input["coordinate"] != nil }) { _ = try await hands.see() }
            var started = Date.distantPast
            rounds: while routineID == id, let plan = routine {
                try Task.checkCancellation()
                // Held back by a word, or while a turn's own hands are at work.
                if routinePaused || routineYields != nil {
                    try await Task.sleep(nanoseconds: 40_000_000)
                    continue
                }
                let due = started.addingTimeInterval(plan.every), now = Date()
                if now < due {
                    try await Task.sleep(nanoseconds: UInt64(max(0.004, min(0.04, due.timeIntervalSince(now))) * 1_000_000_000))
                    continue
                }
                if now.timeIntervalSince(routineBegan) > LiveRoutine.longest {
                    why = "30분 동안 되풀이해서 여기서 멈췄어"
                    break
                }
                // On the beat where it can be kept; after a pause, from now.
                started = now.timeIntervalSince(due) < plan.every ? due : now
                for step in plan.steps {
                    var failed = false
                    let call = AssistantMessage.ToolCall(id: "routine", name: step.name, toolset: "computer", input: step.input, broken: false)
                    _ = try await hands.result(for: call, first: false, failed: &failed)
                    guard routineID == id else { return }
                    if failed {
                        why = "되풀이하던 동작이 거기서 안 돼서 멈췄어"
                        break rounds
                    }
                }
                routineRounds += 1
                if let times = plan.times, routineRounds >= times {
                    why = "\(routineRounds)번 다 했어"
                    break
                }
            }
        } catch {
            guard routineID == id else { return }
            if let stop = error as? AssistantHands.Stop {
                why = Self.words(for: stop, by: hands.touchedBy, locked: hands.lockedOut, inWindow: ghost?.isBound ?? false, obstruction: hands.obstruction)
                if stop == .notAllowed { center.needsAccessibility() }
            } else if !(error is CancellationError), !Task.isCancelled {
                why = "되풀이하다가 문제가 생겨서 멈췄어"
            }
        }
        guard routineID == id else { return }
        endRoutine(why)
    }

    /// Ends what is being repeated, and lets go of its window. `why` is the grey line the bar shows for it.
    private func endRoutine(_ why: String?) {
        guard let ended = routine else { return }
        routineID += 1
        routineTask?.cancel()
        routineTask = nil
        routineHands?.release()
        routineHands = nil
        routineGhost?.reset()
        routineGhost = nil
        routine = nil
        routinePaused = false
        routineYields = nil
        routineEnded = ("\(ended.cadence) \(ended.steps.map(\.words).joined(separator: " → "))" + (ended.label.isEmpty ? "" : " (\(ended.label))")
                        + "를 \(routineRounds)번 하고 끝남" + (why.map { $0.isEmpty ? "" : ": \($0)" } ?? ""), Date())
        trace?("live: repeating ended after \(routineRounds) round(s)")
        lastWords = Date()
        // A turn that is under way has the bar: its own lines come first.
        if let why, !why.isEmpty, isAwake, !isBusy {
            reply = ""
            note = why
            replyDone = Date()
        }
        changed?()
    }

    /// A word about the pace of what is being repeated, understood on the Mac itself.
    private func adjust(_ change: LiveRoutine.Change, by words: String) {
        guard var plan = routine else { return }
        let line: String
        switch change {
        case .pause:
            routinePaused = true
            line = "잠깐 멈췄어. \"계속\"이라고 하면 이어서 할게"
        case .resume:
            routinePaused = false
            line = "이어서 할게"
        case .faster, .slower, .every:
            plan.every = plan.paced(change)
            routine = plan
            routinePaused = false
            line = "이제 \(plan.cadence) 할게"
        }
        stats.adjusted += 1
        lastWords = Date()
        strangers = 0
        trace?("live: the pace was changed by a word, without a model")
        // A turn that is under way has the bar: the routine's own line shows the new pace.
        if !isBusy {
            said = words
            reply = line
            note = nil
            replyDone = Date()
        }
        changed?()
    }

    // MARK: Debug

    /// The bar in one of its states, on made-up words: for pictures of it.
    /// Made-up numbers for a picture of the tab.
    func debugTimings() {
        guard AssistantCenter.scratch else { return }
        func made(_ id: Int, _ model: String, first: Double?, waited: Double, wrote: Double, total: Double, act: Double?, requests: Int, change: (inout LiveTiming) -> Void = { _ in }) -> LiveTiming {
            var timing = LiveTiming(id: id, at: Date(), model: model, spoken: true)
            timing.requests = requests
            timing.firstWait = first
            timing.waited = waited
            timing.wrote = wrote
            timing.total = total
            timing.firstAction = act
            timing.actions = act == nil ? 0 : 2
            timing.heardFor = requests == 0 ? nil : 0.6
            change(&timing)
            return timing
        }
        timings = [
            made(1, "Sonnet", first: 1.1, waited: 2.3, wrote: 1.6, total: 5.2, act: 1.6, requests: 2) { $0.settled = 0.4 },
            made(2, "Sonnet", first: 0.9, waited: 0.9, wrote: 0.7, total: 2.1, act: 1.3, requests: 1) { $0.oneShot = true; $0.early = true; $0.settled = 0.2 },
            made(3, "맥", first: nil, waited: 0, wrote: 0, total: 0.02, act: 0.02, requests: 0) { $0.reflex = true },
            made(4, "Sonnet", first: 1.3, waited: 1.3, wrote: 0.5, total: 2.4, act: nil, requests: 1) { $0.judged = 0.5 },
        ]
        changed?()
    }

    func debugShow(_ name: String) {
        guard AssistantCenter.scratch else { return }
        if name == "asleep" { return }
        wake()
        note = nil
        let asked = "사파리에서 한빛고등학교 급식 메뉴 찾아서 메모에 적어 줘"
        switch name {
        case "hearing":
            phase = .hearing
            heard = "사파리에서 한빛고등학교 급식 메뉴 찾아서"
            level = 0.7
        case "thinking":
            said = asked
            phase = .thinking
        case "working":
            said = asked
            phase = .working
            activity = "글자를 입력하는 중"
        case "ask":
            said = "이 메일 하늘이한테 보내 줘"
            phase = .asking
            question = "이 메일을 김하늘에게 보낼게"
        case "reply":
            said = asked
            reply = "오늘 급식은 **제육볶음 · 미역국 · 깍두기**야. 메모 앱 맨 위에 적어 놨어."
        case "code":
            said = "이 폴더에서 png만 세는 명령어 알려 줘"
            reply = "이거 한 줄이면 돼:\n```\nls *.png | wc -l\n```\n하위 폴더까지 세려면 `find`를 써."
        case "stopped":
            said = asked
            note = "네가 직접 하길래 멈췄어"
        case "mic":
            mic = .needs(.microphone)
        case "typing":
            isTyping = true
            draft = "어디 눌러야 저장돼?"
        case "routine", "routine-paused":
            said = "2초마다 다음 쇼츠로 넘겨 줘"
            routine = LiveRoutine(label: "다음 쇼츠", steps: [LiveRoutine.Step(name: "key", input: ["text": "Down"])], every: 2, times: nil)
            routineRounds = 12
            routinePaused = name == "routine-paused"
            reply = routinePaused ? "잠깐 멈췄어. \"계속\"이라고 하면 이어서 할게" : "2초마다 넘길게. 그만하려면 \"멈춰\"라고 해"
        default: break
        }
        replyDone = .distantFuture
        changed?()
    }

    // MARK: Typing

    /// The bar was clicked: it takes the keyboard for a line.
    func startTyping() {
        if !isAwake { wake() }
        warmUp()
        isTyping = true
        focusRequests += 1
        changed?()
    }

    func endTyping() {
        guard isTyping else { return }
        isTyping = false
        changed?()
    }
}
