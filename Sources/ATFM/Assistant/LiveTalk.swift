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
///   either goes on or says in a sentence what it did.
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
    }

    init(center: AssistantCenter, world: HandsWorld? = nil, quick: Bool = AssistantHands.dry) {
        self.center = center
        self.world = world ?? SystemWorld.shared
        self.quick = quick
        opensMicrophone = world == nil && !AssistantCenter.scratch
        let defaults = UserDefaults.standard, scratch = AssistantCenter.scratch
        stays = scratch ? true : defaults.object(forKey: "liveStays") as? Bool ?? true
        speed = LiveSpeed(rawValue: scratch ? "" : defaults.string(forKey: "liveSpeed") ?? "") ?? .balanced
        pace = AssistantHands.Pace(rawValue: scratch ? "" : defaults.string(forKey: "livePace") ?? "") ?? .balanced
        listens = scratch ? true : defaults.object(forKey: "liveListens") as? Bool ?? true
        patience = VoicePatience(rawValue: scratch ? "" : defaults.string(forKey: "livePatience") ?? "") ?? .normal
        asksFirst = scratch ? false : defaults.bool(forKey: "liveAsksFirst")
        ownCursor = scratch ? false : defaults.object(forKey: "liveOwnCursor") as? Bool ?? true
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
        restartVoice()
        clock?.invalidate()
        clock = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        changed?()
    }

    func sleep() {
        guard isAwake else { return }
        halt()
        // What is left of the turn ends on its own; it must not wake the bar again when it does.
        turnID += 1
        turn = nil
        hands = nil
        question = nil
        takenOverBy = nil
        weighing?.cancel()
        weighing = nil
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
        halt()
        stopVoice()
        clock?.invalidate()
    }

    private func tick() {
        guard isAwake else { return }
        let now = Date()
        if !isBusy, phase != .hearing, !isTyping, now.timeIntervalSince(lastWords) > Self.sleepsAfter {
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

    /// An utterance, spoken or typed.
    func take(_ words: String, spoken: Bool) {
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
            if isBusy { stop("멈췄어") }
            return
        }
        guard center.hasKey else {
            note = center.keyWords(casual: true)
            keyWords = note
            replyDone = Date()
            return
        }
        begin(words, spoken: spoken)
    }

    /// The stop button, Esc, or "멈춰".
    func stop(_ words: String = "멈췄어") {
        guard isBusy else { return }
        trace?("live: stopped by the user")
        stopNote = words
        halt()
    }

    /// Ends the turn at hand: the request, the hands, a question that waits.
    private func halt() {
        turn?.cancel()
        hands?.releaseAll("halt")
        if let pending {
            self.pending = nil
            pending.resume(returning: false)
        }
    }

    private func begin(_ words: String, spoken: Bool) {
        let old = turn
        var cut: String?
        if old != nil, isBusy {
            let did = hands.flatMap { $0.stats.actions > 0 ? $0.summary : nil } ?? "아직 아무것도 하지 않음"
            cut = "\"\(String(said.prefix(120)))\" — 그때까지 한 것: \(did)"
            trace?("live: cut by new words")
            stopNote = ""
            halt()
        }
        turnID += 1
        let id = turnID
        said = words
        reply = ""
        raw = ""
        note = nil
        question = nil
        activity = ""
        takenOverBy = nil
        phase = .thinking
        replyDone = .distantFuture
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
        var answer = "", problem: String?
        do {
            answer = try await converse(words, spoken: spoken, loud: loud, cut: cut, hands: hands)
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
        // The own cursor goes with the turn: the next one starts from the screen as it is.
        ghost?.reset()
        if self.ghost === ghost { self.ghost = nil }
        let opens = opened.turn == id ? opened.count : 0, menus = picked.turn == id ? picked.count : 0
        let acted = hands.stats.actions > 0 || opens > 0 || menus > 0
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
        let silent = answer.trimmingCharacters(in: .whitespacesAndNewlines) == "∅" || (answer.isEmpty && problem == nil && !acted)
        if silent {
            // Not meant for the bar: nothing is shown and nothing is remembered.
            reply = ""
            said = ""
            trace?("live: not addressed")
            if spoken {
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
        var lastAction: AssistantMessage.ToolCall?
        var stop: Error?
        var next: AssistantModel?
        var allowed = false
        /// The models this answer's model may pass the turn up to.
        var above: [AssistantModel] = []
    }

    private func converse(_ words: String, spoken: Bool, loud: Bool, cut: String?, hands: AssistantHands) async throws -> String {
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
                                                  problem: blind, now: Date())
        if let picture {
            opening += " (\(picture.width) × \(picture.height)"
            if all.count > 1, let index = all.firstIndex(where: { $0.id == picture.display }) { opening += ", 디스플레이 \(all.count)개 중 \(index + 1)번. 다른 디스플레이는 switch_display로 봄" }
            opening += ")"
        }
        var first: [[String: Any]] = [["type": "text", "text": opening]]
        if let picture { first.append(picture.block) }
        var messages: [[String: Any]] = [["role": "user", "content": first]]

        var setup = speed
        let memory = center.memory.prompt(whileLooking: false)
        let options = handsOptions ?? AssistantHands.Options.current
        var retried = false, recovered = false
        var rounds = 0
        while rounds < Self.mostRounds {
            rounds += 1
            try Task.checkCancellation()
            if phase != .working { phase = .thinking }
            // "결과 확인 중" is over once the picture is taken: from here the model is deciding.
            if rounds > 1, takenOverBy == nil { activity = "다음 할 일 정하는 중" }
            let call = AssistantAPI.Call(apiKey: key, model: setup.model, effort: setup.effort, system: AssistantPrompt.liveSystem(memory: memory, speed: setup, ownCursor: ghost != nil),
                                         messages: messages, tools: AssistantPrompt.liveTools(speed: setup, zoom: options.zooms, displays: all.count, ownCursor: ghost != nil),
                                         maxTokens: 6000, thinking: setup.thinking, fallback: setup.fallback)
            trace?("live asks \(setup.model.word) · \(messages.count) messages")
            let round = Round()
            round.above = setup.above
            let (stream, feed) = AsyncStream<AssistantMessage.ToolCall>.makeStream()
            // Carries the calls out one by one, as they arrive — while the answer is still streaming in.
            let runner = Task { @MainActor [weak self] in
                for await call in stream {
                    guard let self, round.stop == nil, !Task.isCancelled else { continue }
                    await self.carryOut(call, round: round, hands: hands, handsOff: handsOff, shownOnly: shownOnly)
                }
            }
            freshText = true
            let reply: AssistantMessage
            do {
                reply = try await withTaskCancellationHandler {
                    try await ask(call, { [weak self] event in self?.show(event) }, { call in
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
            await withTaskCancellationHandler { await runner.value } onCancel: { runner.cancel() }
            stats.requests += 1
            let cost = reply.usage.dollars(setup.model)
            stats.dollars += cost
            center.charge(cost, help: true)
            if let stop = round.stop { throw stop }
            try Task.checkCancellation()

            let calls = reply.toolCalls
            // Cut off at the length limit: a half-finished call cannot stay in the conversation unanswered.
            if reply.stopReason == "max_tokens", !calls.isEmpty { throw ClaudeError.stream(type: "max_tokens", message: "") }
            let content = reply.replay
            guard !content.isEmpty else { throw ClaudeError.empty(stopReason: reply.stopReason) }
            messages.append(["role": "assistant", "content": content])
            if calls.isEmpty {
                if reply.stopReason == "pause_turn" { continue }
                return reply.text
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

        if call.toolset == "computer" || call.name == "switch_display" {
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
                phase = .working
                var failed = round.failed
                result = try await hands.result(for: call, first: round.seen == 0, failed: &failed)
                round.failed = failed
                round.seen += 1
                round.lastAction = call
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
            // "∅" means the words were not for the bar: it never shows.
            let shown = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            reply = shown.hasPrefix("∅") ? "" : shown
        case .began(let kind, let name):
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
            if phase == .idle { phase = .hearing } else if isBusy { hearingOver = true }
        case .draft(let text):
            heard = text
            // "멈춰" does not wait for the pause after it.
            if isBusy, VoiceWords.isStop(text) { stop("멈췄어") }
        case .said(let text):
            heard = ""
            if phase == .hearing { phase = .idle }
            hearingOver = false
            let part = macPart
            macPart = nil
            trace?("live: heard \(text.count) characters" + (part.map { ", \(Int($0 * 100))% of the sound the Mac's own" } ?? ""))
            receive(text, mac: part)
        case .mac(let part):
            macPart = part
        case .dropped:
            heard = ""
            macPart = nil
            hearingOver = false
            if phase == .hearing { phase = .idle }
        case .failed(let words):
            mic = .failed(words)
            if phase == .hearing { phase = .idle }
        }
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
        // The Mac's sound was in it: the words may be the video's. A quick judge reads them, conversation or not;
        // when it cannot be asked, the louder side wins.
        if mixed, !guarded { return weigh(text, otherwise: (part ?? 0) < Self.macsLikely && !isBusy, mixed: true) }
        // Not called by name: that only counts while a conversation is going on, and then a quick judge decides.
        guard isBusy || Date().timeIntervalSince(lastWords) < Self.followsFor else { return trace?("live: not called by name") ?? () }
        weigh(text, otherwise: !guarded)
    }

    /// `otherwise` is what happens to the words when nobody can be asked: what used to happen to them anyway.
    private func weigh(_ text: String, otherwise: Bool, mixed: Bool = false) {
        weighing?.cancel()
        let task = said, busy = isBusy
        trace?("live: weighing words that were not plainly for the bar")
        weighing = Task { [weak self] in
            guard let self else { return }
            let mine = await self.ruled(text, task: task, busy: busy, otherwise: otherwise, mixed: mixed)
            guard !Task.isCancelled, self.isAwake else { return }
            self.trace?("live: weighed — \(mine ? "for the bar" : "not for the bar")")
            if mine { self.take(text, spoken: true) }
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
        let limit = Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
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

    // MARK: Debug

    /// The bar in one of its states, on made-up words: for pictures of it.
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
        default: break
        }
        replyDone = .distantFuture
        changed?()
    }

    // MARK: Typing

    /// The bar was clicked: it takes the keyboard for a line.
    func startTyping() {
        if !isAwake { wake() }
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
