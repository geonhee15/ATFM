import AppKit
import Observation

/// ATFM Assistant: watches the screen now and then, stays quiet, and speaks up when it seems wanted — or when
/// ⌘F1 is pressed. It keeps a diary of what it sees, learns from "응" and "아니" when to offer, and looks after
/// what all of this costs.
///
/// There are two ways to watch. "실시간" (`WatchStyle.live`): the screen — and, when asked for, what is playing —
/// comes in without a break through `LiveWatch`; that part runs on the Mac alone and costs no money. Claude is
/// shown only what changed, once it has settled (`FeedMind`), by the cheapest model; before the user is
/// disturbed a stronger one looks again. "가끔 한 장" (`WatchStyle.photo`): a timer asks the system how long ago
/// a key was touched, and only when `WatchSense` finds a moment worth a look is one picture taken.
@MainActor
@Observable
final class AssistantCenter {
    /// Why nothing is being looked at although watching is on.
    enum Rest: Equatable {
        case away, locked, secret, privateWindow, limit, noKey, notAllowed
        case hidden(String)
        /// Something went wrong; tried again at the given time.
        case trouble(String, until: Date)
    }

    struct HiddenApp: Codable, Equatable, Identifiable {
        var id: String              // bundle identifier
        var name: String
    }

    struct Spent: Codable, Equatable {
        var watching = 0.0
        var helping = 0.0
        var looks = 0
        var total: Double { watching + helping }
    }

    // Settings
    private(set) var isWatching = false
    /// The always-on watcher is put away for now: it does not run and cannot be switched on — not by its
    /// shortcut, not from the menu, not from the palette — and its settings, its notes and what it learned sit
    /// in a section of their own at the bottom of the tab. Nothing is deleted: taking it out brings it all back.
    var watchArchived: Bool {
        didSet {
            guard watchArchived != oldValue else { return }
            keep(watchArchived, "assistantWatchArchived")
            if watchArchived { setWatching(false, told: false) }
            archiveChanged?()
        }
    }
    /// The shortcut and the menu follow.
    @ObservationIgnored var archiveChanged: (() -> Void)?
    var pace: LookPace { didSet { keep(pace.rawValue, "assistantPace"); sense.pace = pace.seconds } }
    var style: WatchStyle { didSet { keep(style.rawValue, "assistantStyle"); if style != oldValue { styleChanged() } } }
    /// The least time between two looks at the live feed.
    var feedPace: FeedPace { didSet { keep(feedPace.rawValue, "assistantFeedPace") } }
    /// Who watches the live feed.
    var watcher: AssistantModel { didSet { keep(watcher.rawValue, "assistantWatcher") } }
    /// Also listen to what the Mac is playing.
    var listens: Bool { didSet { keep(listens, "assistantListens"); if listens != oldValue { styleChanged() } } }
    /// Write down what is said in it.
    var writesWords: Bool { didSet { keep(writesWords, "assistantWritesWords"); live.setEar(writes: writesWords, language: earLanguage, hidden: hiddenIDs) } }
    var earLanguage: EarLanguage { didSet { keep(earLanguage.rawValue, "assistantEarLanguage"); live.setEar(writes: writesWords, language: earLanguage, hidden: hiddenIDs) } }
    /// Dollars a day for watching and tidying. Help the user asks for is never held back.
    var dayLimit: Double { didSet { keep(dayLimit, "assistantDayLimit") } }
    /// Switch off by itself after an hour without a touch.
    var offAfterHour: Bool { didSet { keep(offAfterHour, "assistantOffAfterHour") } }
    private(set) var hiddenApps: [HiddenApp]

    // State
    private(set) var rest: Rest?
    private(set) var isLooking = false
    private(set) var lastLook: Date?
    /// Set when watching switched itself off.
    private(set) var wentQuietAt: Date?
    private(set) var policy = HelpPolicy()
    private(set) var offers: [HelpOffer] = []
    private(set) var spent: [String: Spent] = [:]
    private(set) var session: AssistantSession?
    private(set) var isTidying = false
    private(set) var tidyProblem: String?
    private(set) var lacksAccessibility = false

    let memory: AssistantMemory
    /// The feed, the ear, and what of them is worth showing.
    let live = LiveWatch()
    /// The live bar at the top of the screen: talked to, it answers in text and with the mouse and keyboard.
    @ObservationIgnored private(set) var talk: LiveTalk!
    /// What ⌘F1 does: wake the live bar (and put it back to sleep), or open the conversation card as it used to.
    var shortcutIsLive: Bool { didSet { keep(shortcutIsLive, "assistantShortcutIsLive") } }

    // Lent by the rest of ATFM
    @ObservationIgnored var key: () -> String = { "" }
    /// Whether the key is to be believed yet: it is read from the keychain in the background, and that can take
    /// as long as the user takes to answer macOS.
    @ObservationIgnored var keyStatus: () -> KeyStatus = { .known }
    /// "다시 읽기": asks the keychain once more.
    @ObservationIgnored var rereadKey: (() -> Void)?
    /// Watching was asked for while the key was still being read (at launch, mostly): it goes on once the key is in.
    private(set) var watchesOnceKeyed = false
    @ObservationIgnored var notify: ((_ text: String, _ symbol: String) -> Void)?
    @ObservationIgnored var addToChecklist: ((String, Bool) -> Void)?
    /// The card follows: a session appeared, moved on, or went.
    @ObservationIgnored var cardChanged: (() -> Void)?
    /// Claude has the mouse (or gives it back), and what it is doing.
    @ObservationIgnored var bannerChanged: ((Bool, String) -> Void)?
    @ObservationIgnored var trace: ((String) -> Void)?

    static let scratch = ProcessInfo.processInfo.environment["ATFM_DEBUG_DATA_DIR"] != nil
    /// Runs on scratch data never reach the real API.
    static let live = !scratch || ClaudeAPI.debugBase != nil
    static let hour: TimeInterval = 3600
    /// How long an offer waits for an answer.
    static let offerHold: TimeInterval = {
        scratch ? ProcessInfo.processInfo.environment["ATFM_DEBUG_ASSISTANT_HOLD"].flatMap(Double.init) ?? 25 : 25
    }()
    private static let beat: TimeInterval = {
        scratch ? ProcessInfo.processInfo.environment["ATFM_DEBUG_ASSISTANT_BEAT"].flatMap(Double.init) ?? 10 : 10
    }()
    /// How soon after a frame of the live feed the next beat comes: time for the change to settle.
    private static let liveBeat: TimeInterval = 1.5
    /// Hands off this long is "nobody there" even while a film plays.
    static let awayForSure: TimeInterval = 1800
    /// A made-up run may set its own pace (seconds).
    private static let debugGap: TimeInterval? = scratch ? ProcessInfo.processInfo.environment["ATFM_DEBUG_ASSISTANT_GAP"].flatMap(Double.init) : nil

    @ObservationIgnored private let directory: URL
    @ObservationIgnored private var sense = WatchSense()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var tidyJob: Task<Void, Never>?
    @ObservationIgnored private var offerTimer: Timer?
    @ObservationIgnored private var lastPrint: [UInt8]?
    @ObservationIgnored private var quietUntil = Date.distantPast
    @ObservationIgnored private var lastTouch = Date()
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var displaysAsleep = false
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var lastTidy = Date.distantPast
    @ObservationIgnored private var started = false
    /// What Claude said it saw the last few times; goes back with the next look.
    @ObservationIgnored private var seen: [(at: Date, text: String)] = []
    /// The stronger model is not asked to look again before this: a watcher that raises its hand at everything
    /// must not cost a second opinion every few seconds.
    @ObservationIgnored private var confirmAfter = Date.distantPast
    @ObservationIgnored private var feedStarting = false
    @ObservationIgnored private var feedRetryAt = Date.distantPast
    @ObservationIgnored private var offDisplayBeats = 0

    private struct Saved: Codable { var policy: HelpPolicy; var offers: [HelpOffer] }

    init(directory: URL) {
        self.directory = directory
        memory = AssistantMemory(directory: directory)
        let defaults = UserDefaults.standard, real = !Self.scratch
        pace = (real ? LookPace(rawValue: defaults.integer(forKey: "assistantPace")) : nil) ?? .standard
        dayLimit = (real ? defaults.object(forKey: "assistantDayLimit") as? Double : nil) ?? DayLimit.standard
        offAfterHour = (real ? defaults.object(forKey: "assistantOffAfterHour") as? Bool : nil) ?? true
        let environment = ProcessInfo.processInfo.environment
        style = (real ? defaults.string(forKey: "assistantStyle") : environment["ATFM_DEBUG_ASSISTANT_STYLE"]).flatMap { WatchStyle(rawValue: $0) } ?? .live
        feedPace = (real ? FeedPace(rawValue: defaults.integer(forKey: "assistantFeedPace")) : nil) ?? .standard
        watcher = (real ? defaults.string(forKey: "assistantWatcher") : environment["ATFM_DEBUG_ASSISTANT_WATCHER"]).flatMap { AssistantModel(rawValue: $0) }.flatMap { AssistantModel.watchers.contains($0) ? $0 : nil } ?? .haiku
        listens = (real ? defaults.object(forKey: "assistantListens") as? Bool : nil) ?? true
        writesWords = (real ? defaults.object(forKey: "assistantWritesWords") as? Bool : nil) ?? true
        earLanguage = (real ? defaults.string(forKey: "assistantEarLanguage").flatMap { EarLanguage(rawValue: $0) } : nil) ?? .standard
        let stored = real ? defaults.data(forKey: "assistantHiddenApps").flatMap { try? JSONDecoder().decode([HiddenApp].self, from: $0) } : nil
        hiddenApps = stored ?? ScreenEye.hiddenAtFirst.map { HiddenApp(id: $0.id, name: $0.name) }
        shortcutIsLive = (real ? defaults.object(forKey: "assistantShortcutIsLive") as? Bool : nil) ?? true
        // Put away unless the user took it out. (The checks were written against a watcher that can be switched on.)
        watchArchived = real ? defaults.object(forKey: "assistantWatchArchived") as? Bool ?? true : environment["ATFM_DEBUG_ASSISTANT_ARCHIVED"] == "1"
        sense.pace = pace.seconds
        live.onFrame = { [weak self] in self?.frameArrived() }
        live.onStop = { [weak self] byUser in self?.feedEnded(byUser) }
        if let data = try? Data(contentsOf: stateURL), let saved = try? Self.decoder.decode(Saved.self, from: data) {
            policy = saved.policy
            offers = saved.offers
        }
        if let data = try? Data(contentsOf: spentURL), let saved = try? JSONDecoder().decode([String: Spent].self, from: data) { spent = saved }
        talk = LiveTalk(center: self)
        talk.trace = { [weak self] in self?.trace?($0) }
    }

    private func keep(_ value: Any, _ key: String) { if !Self.scratch { UserDefaults.standard.set(value, forKey: key) } }

    // MARK: Looking things up

    var hasKey: Bool { !key().isEmpty }
    /// What someone who needs the key is told while there is none: it is still being read, the keychain kept
    /// it, or it was never put in. `casual`: the way the live bar talks.
    func keyWords(casual: Bool = false) -> String {
        switch keyStatus() {
        case .reading:
            return casual ? "키체인에서 Claude API 키를 읽는 중이야. macOS가 묻고 있으면 답해 줘" : "키체인에서 Claude API 키를 읽는 중이에요 · macOS가 묻고 있다면 답해 주세요"
        case .refused:
            return casual ? "키체인이 Claude API 키를 내주지 않았어. 아이디어 공장 탭에서 다시 읽어 줘" : "키체인이 Claude API 키를 내주지 않았어요 · 아이디어 공장 탭에서 다시 읽어 주세요"
        case .known:
            return casual ? "먼저 아이디어 공장 탭에서 Claude API 키를 넣어 줘" : "먼저 아이디어 공장 탭에서 Claude API 키를 넣어 주세요"
        }
    }
    var hiddenIDs: Set<String> { Set(hiddenApps.map(\.id)) }
    var spentToday: Spent { spent[AssistantMemory.key(Date())] ?? Spent() }
    var spentThisMonth: Double {
        let month = String(AssistantMemory.key(Date()).prefix(7))
        return spent.reduce(0) { $0 + ($1.key.hasPrefix(month) ? $1.value.total : 0) }
    }
    private var isOverLimit: Bool { dayLimit > 0 && spentToday.watching >= dayLimit }
    /// The least time between two looks at the live feed right now: the pace, stretched as the day's money runs out.
    var gap: TimeInterval { Self.debugGap ?? FeedPace.gap(feedPace, used: dayLimit > 0 ? spentToday.watching / dayLimit : 0) }
    /// What the Mac was playing in the last seconds, as text. Nil when nothing was heard (or nobody listens).
    func heardReport(seconds: TimeInterval, limit: Int = 2400) -> String? {
        isWatching && listens ? live.report(seconds: min(max(seconds, 10), EarTimeline.keeps), limit: limit) : nil
    }

    func appName(_ id: String) -> String { offers.last { $0.signal.app == id }?.signal.appName ?? id }

    // MARK: On and off

    /// Called once everything is wired up. Watching goes on if it was on when ATFM quit.
    func start() {
        guard !started else { return }
        started = true
        guard Self.live else { return }
        let center = NSWorkspace.shared.notificationCenter
        func watch(_ name: Notification.Name, _ body: @escaping (AssistantCenter) -> Void) {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { body(self) } }
            })
        }
        watch(NSWorkspace.didActivateApplicationNotification) { if $0.isWatching { $0.sense.switchedApp(at: Date()) } }
        // An app that is not to be seen was opened after the feed began: the feed has to be told to leave it out.
        observers.append(center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier ?? ""
            MainActor.assumeIsolated {
                guard let self, self.live.isRunning, ScreenEye.alwaysHidden.contains(id) || self.hiddenIDs.contains(id) else { return }
                self.live.refilter(hidden: self.hiddenIDs)
            }
        })
        // Runs on made-up data go by their script, not by what the real display happens to do meanwhile.
        watch(NSWorkspace.screensDidSleepNotification) { $0.displaysAsleep = !Self.scratch }
        // Nobody is at a Mac whose display is off or that belongs to another user now: the bar stops listening.
        watch(NSWorkspace.screensDidSleepNotification) { if !Self.scratch { $0.talk.sleep() } }
        watch(NSWorkspace.sessionDidResignActiveNotification) { $0.talk.sleep() }
        watch(NSWorkspace.willSleepNotification) { $0.talk.sleep() }
        if !Self.scratch {
            observers.append(DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.talk.sleep() }
            })
        }
        watch(NSWorkspace.screensDidWakeNotification) { $0.displaysAsleep = false }
        if !Self.scratch, UserDefaults.standard.bool(forKey: "assistantWatching") {
            // Put away while it was on: taking it out later must not start it behind the user's back.
            if watchArchived { keep(false, "assistantWatching") } else { setWatching(true, told: false) }
        }
    }

    /// The key is in, was changed, or the keychain said no.
    func keyChanged() {
        talk.keyChanged()
        // A "no" from the keychain is not the end of it ("다시 읽기"): what waits for the key keeps waiting.
        guard watchesOnceKeyed, keyStatus() == .known else { return }
        watchesOnceKeyed = false
        if hasKey { setWatching(true, told: false) }
    }

    func shutdown() {
        timer?.invalidate()
        offerTimer?.invalidate()
        job?.cancel()
        tidyJob?.cancel()
        session?.close()
        live.stop()
        talk.shutdown()
        for token in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
            DistributedNotificationCenter.default().removeObserver(token)
        }
        observers = []
    }

    func toggleWatching() { setWatching(!isWatching, told: true) }

    func setWatching(_ on: Bool, told: Bool) {
        if !on, watchesOnceKeyed { watchesOnceKeyed = false }
        guard on != isWatching else { return }
        if on, watchArchived {
            if told { notify?("상시 감시는 보관해 뒀어요 · ATFM Assistant 탭 맨 아래 보관함에서 다시 꺼낼 수 있어요", "archivebox") }
            return
        }
        if on, !hasKey {
            // Still being read from the keychain (at launch, mostly): not "no key" — watching goes on when it is in.
            let reading = keyStatus() == .reading
            if reading { watchesOnceKeyed = true }
            if told || !reading { notify?(reading ? "키체인에서 Claude API 키를 읽는 중이에요 · 읽히는 대로 상시 감시를 켤게요" : keyWords(), "key") }
            return
        }
        isWatching = on
        keep(on, "assistantWatching")
        wentQuietAt = nil
        rest = nil
        failures = 0
        trace?("watching \(on ? "on" : "off")")
        if on {
            sense.begin(at: Date())
            live.mind.begin(at: Date(), gap: gap)
            seen = []
            feedRetryAt = .distantPast
            lastTouch = Date()
            lastPrint = nil
            beat(after: style == .live ? 0.4 : Self.beat)
            if told {
                if ScreenEye.isAllowed { notify?("상시 감시를 켰어요", "eye") } else { notify?("화면 기록 권한이 없어서 아직 볼 수 없어요 · ATFM Assistant 탭을 열어 주세요", "eye.trianglebadge.exclamationmark") }
            }
            tidyIfDue()
        } else {
            timer?.invalidate()
            timer = nil
            job?.cancel()
            job = nil
            isLooking = false
            live.stop()
            if session?.stage == .offer { withdrawOffer() }
            if told { notify?("상시 감시를 껐어요", "eye.slash") }
            tidyIfDue()
        }
    }

    func hide(_ app: HiddenApp) {
        guard !hiddenApps.contains(where: { $0.id == app.id }) else { return }
        hiddenApps.append(app)
        if let data = try? JSONEncoder().encode(hiddenApps) { keep(data, "assistantHiddenApps") }
        live.refilter(hidden: hiddenIDs)
    }

    func unhide(_ id: String) {
        hiddenApps.removeAll { $0.id == id }
        if let data = try? JSONEncoder().encode(hiddenApps) { keep(data, "assistantHiddenApps") }
        live.refilter(hidden: hiddenIDs)
    }

    /// The way of watching, or whether to listen, changed while watching: the feed starts over.
    private func styleChanged() {
        guard isWatching else { return }
        job?.cancel()
        job = nil
        isLooking = false
        live.stop()
        live.mind.begin(at: Date(), gap: gap)
        seen = []
        feedRetryAt = .distantPast
        beat(after: 0.3)
    }

    // MARK: The heartbeat

    private func beat(after delay: TimeInterval) {
        timer?.invalidate()
        let next = Timer(timeInterval: delay, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        next.tolerance = delay * 0.3
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }

    private func setRest(_ next: Rest?) {
        guard rest != next else { return }
        rest = next
        trace?("rest \(next.map { "\($0)" } ?? "over")")
    }

    private func tick() {
        guard isWatching else { return }
        let now = Date(), idle = ScreenEye.idle
        // The time since the last beat counts too: a night asleep in the bag is an hour without a touch as well.
        let quiet = max(idle, now.timeIntervalSince(lastTouch))
        lastTouch = now.addingTimeInterval(-idle)
        if offAfterHour, quiet >= Self.hour {
            setWatching(false, told: false)
            wentQuietAt = now
            notify?("1시간 동안 조용해서 상시 감시를 껐어요", "eye.slash")
            return
        }
        if memory.turnPage(to: now) { tidyIfDue() }
        let scene = ScreenEye.scene()
        let reason = restReason(scene: scene, idle: idle, at: now)
        setRest(reason)
        steerFeed(reason, at: now)
        live.publishHearing(at: now)
        defer { if isWatching { beat(after: pause(reason, at: Date())) } }
        // While a card is up the user is being looked after already.
        guard reason == nil, session == nil, !isLooking else { return }
        if style == .photo {
            if let trigger = sense.reason(at: now, idle: idle) { look(trigger, scene: scene, idle: idle) }
        } else if let trigger = liveReason(at: now, idle: idle) {
            glance(trigger, scene: scene, idle: idle)
        }
    }

    /// Until the next beat.
    private func pause(_ reason: Rest?, at now: Date) -> TimeInterval {
        if reason == .away || reason == .locked { return Self.beat * 3 }
        guard style == .live, reason == nil, session == nil, live.isRunning, live.mind.pending.share >= FeedMind.drip else { return Self.beat }
        // Something is waiting to be shown: back when it may be, and then often enough to catch it settling.
        let since = live.mind.lastGlance.map { now.timeIntervalSince($0) } ?? .infinity
        let left = live.mind.wait(gap: gap, at: now) - since
        return min(Self.beat, max(Self.liveBeat, left + 0.2))
    }

    /// Nobody there? With the live feed a film or a lecture counts as somebody watching — for half an hour.
    private func isAway(idle: TimeInterval, at now: Date) -> Bool {
        guard WatchSense.isAway(idle: idle) else { return false }
        guard style == .live, idle < Self.awayForSure else { return true }
        return !(live.mind.moved(within: 60, at: now) || live.timeline.sounded(within: 60, at: now))
    }

    private func restReason(scene: ScreenScene, idle: TimeInterval, at now: Date) -> Rest? {
        if displaysAsleep || (!Self.scratch && StatusTicker.screenIsLocked) { return .locked }
        if !hasKey { return .noKey }
        if isAway(idle: idle, at: now) { return .away }
        if isOverLimit { return .limit }
        if case .trouble(_, let until) = rest, now < until { return rest }
        if !ScreenEye.isAllowed { return .notAllowed }
        if ScreenEye.isTypingSecret { return .secret }
        if ScreenEye.alwaysHidden.contains(scene.bundleID) || hiddenIDs.contains(scene.bundleID) { return .hidden(scene.appName) }
        if scene.isPrivateWindow { return .privateWindow }
        return nil
    }

    // MARK: A look

    private func look(_ trigger: LookTrigger, scene: ScreenScene, idle: TimeInterval) {
        isLooking = true
        sense.looked(trigger, at: Date(), idle: idle)
        trace?("look \(trigger.rawValue)")
        job = Task { [weak self] in
            guard let self else { return }
            do {
                let picture = try await ScreenEye.look(width: 1440, hiding: self.hiddenIDs)
                try Task.checkCancellation()
                let changed = self.lastPrint.map { ScreenEye.difference($0, picture.print) } ?? 1
                if trigger == .routine, changed < 0.015 {
                    // The same screen as last time: nothing to pay for. The last note goes on.
                    self.trace?(String(format: "same screen (%.3f)", changed))
                    self.memory.note(title: "", detail: "", app: scene.appName, dayTitle: "", at: Date())
                } else {
                    let look = try await self.read(picture, scene: scene, trigger: trigger, idle: idle)
                    try Task.checkCancellation()
                    self.lastPrint = picture.print
                    self.lastLook = Date()
                    self.memory.note(title: look.noteTitle, detail: look.note, app: scene.appName, dayTitle: look.dayTitle, at: Date())
                    self.consider(look, trigger: trigger, scene: scene, picture: picture)
                }
                self.failures = 0
            } catch {
                if Task.isCancelled { return }
                self.stumbled(error)
            }
            self.isLooking = false
            self.job = nil
        }
    }

    // MARK: The live feed

    /// A frame came in: the next beat comes soon enough to show it once it has settled.
    private func frameArrived() {
        guard isWatching, style == .live, rest == nil, !isLooking, let timer else { return }
        let wanted = pause(nil, at: Date())
        if timer.fireDate.timeIntervalSinceNow > wanted + 0.3 { beat(after: wanted) }
    }

    /// The feed runs while there is something to watch or to listen to, and takes nothing in while it must not.
    private func steerFeed(_ reason: Rest?, at now: Date) {
        var wanted = isWatching && (style == .live || listens)
        var gate = false
        switch reason {
        case .locked, .noKey, .notAllowed, .limit: wanted = false
        case .secret, .privateWindow, .hidden: gate = true
        default: break
        }
        guard wanted else { return live.stop() }
        live.setGate(gate, at: now)
        if !live.isRunning {
            guard !feedStarting, now >= feedRetryAt else { return }
            feedStarting = true
            trace?("feed start")
            Task { [weak self] in
                guard let self else { return }
                do {
                    try await self.live.start(hidden: self.hiddenIDs, video: self.style == .live, listens: self.listens, writes: self.writesWords, language: self.earLanguage)
                } catch {
                    self.feedRetryAt = Date().addingTimeInterval(60)
                    self.trace?("feed failed")
                    if case ScreenEyeError.notAllowed = error { self.setRest(.notAllowed) } else if self.style == .live { self.setRest(.trouble("화면을 받아 오지 못했어요", until: self.feedRetryAt)) }
                }
                self.feedStarting = false
                if !self.isWatching { self.live.stop() }
            }
        } else if !Self.scratch, style == .live {
            // The pointer has been on another display for two beats: the feed follows it.
            offDisplayBeats = LiveFeed.displayUnderPointer() == live.displayID ? 0 : offDisplayBeats + 1
            if offDisplayBeats >= 2 {
                offDisplayBeats = 0
                live.refilter(hidden: hiddenIDs)
            }
        }
    }

    private func feedEnded(_ byUser: Bool) {
        trace?("feed ended byUser=\(byUser)")
        guard isWatching else { return }
        if byUser {
            setWatching(false, told: false)
            notify?("화면 공유를 멈춰서 상시 감시를 껐어요", "eye.slash")
        } else {
            feedRetryAt = Date().addingTimeInterval(20)
        }
    }

    /// Why to show Claude the feed now, if at all.
    private func liveReason(at now: Date, idle: TimeInterval) -> LookTrigger? {
        guard live.isRunning else { return nil }
        if let trigger = sense.reason(at: now, idle: idle), trigger != .routine { return live.latest == nil ? nil : trigger }
        if live.mind.due(at: now, gap: gap) { return .routine }
        // Sound while the screen stands still: a lecture behind another window, a podcast.
        let since = live.mind.lastGlance ?? .distantPast
        if listens, now.timeIntervalSince(since) >= (Self.debugGap.map { $0 * 2 } ?? max(gap * 2, Self.heardGap)), live.timeline.words(since: since) >= Self.heardWords { return .heard }
        return nil
    }

    static func words(for plan: FeedMind.Plan) -> String {
        var words: String
        switch plan.shape {
        case .same: words = "그대로"
        case .patch: words = "한 부분만 바뀜"
        case .full: words = plan.change.share >= FeedMind.cut ? "장면이 바뀜" : plan.change.share >= 0.08 ? "꽤 바뀜" : plan.change.share >= FeedMind.drip ? "조금 바뀜" : "거의 그대로"
        }
        if plan.steady { words += " · 쉬지 않고 움직이는 중 (영상이나 스크롤)" }
        if !plan.earlier.isEmpty { words += " · 그사이 다른 화면이 \(plan.earlier.count)번 지나감" }
        return words
    }

    /// Shows Claude what changed on the feed since the last time.
    private func glance(_ trigger: LookTrigger, scene: ScreenScene, idle: TimeInterval) {
        let now = Date()
        let plan = live.mind.plan(at: now, whole: trigger == .stall || trigger == .thrash)
        guard live.latest != nil || trigger == .heard else { return }
        let shot = live.shot(plan)
        isLooking = true
        // Only the looks the hands brought about count for the next pause: the feed shows something every few seconds.
        if trigger == .stall || trigger == .thrash { sense.looked(trigger, at: now, idle: idle) }
        let since = live.mind.lastGlance.map { max($0, now.addingTimeInterval(-EarTimeline.keeps)) } ?? now.addingTimeInterval(-60)
        var words = AssistantPrompt.LiveWords(seen: seen, screen: live.mind.sent == nil ? "처음 보는 화면" : Self.words(for: plan), heard: nil, listening: listens && live.earPaused == nil)
        if listens { words.heard = live.timeline.report(since: since, now: now) }
        live.mind.glanced(at: now, shape: plan.shape)
        let model = watcher
        trace?(String(format: "glance %@ %@ earlier=%d change=%.3f gap=%.0f", trigger.rawValue, "\(plan.shape)".components(separatedBy: "(")[0], plan.earlier.count, plan.change.share, gap))
        job = Task { [weak self] in
            guard let self else { return }
            do {
                let clip = await LiveWatch.clip(shot)
                try Task.checkCancellation()
                self.trace?("clip \(clip.parts.map { "\($0.width)x\($0.height)" }.joined(separator: " ")) ≈\(clip.tokens) tokens")
                var by = model
                var seenNow: ScreenLook?
                do {
                    seenNow = try await self.read(clip.blocks, scene: scene, trigger: trigger, idle: idle, model: model, live: words)
                } catch ClaudeError.refusal where model == .haiku {
                    // The small model has nobody to hand a declined request to; the stronger one has, so it looks
                    // instead — but not every few seconds.
                    if Date() >= self.confirmAfter {
                        self.trace?("watcher declined; the stronger model looks")
                        self.confirmAfter = Date().addingTimeInterval(Self.confirmGap)
                        by = .sonnet
                        seenNow = try await self.read(clip.blocks, scene: scene, trigger: trigger, idle: idle, model: .sonnet, live: words, caches: false)
                    } else {
                        self.trace?("watcher declined; skipped")
                    }
                }
                try Task.checkCancellation()
                guard let look = seenNow else {
                    self.isLooking = false
                    self.job = nil
                    return
                }
                self.lastLook = Date()
                if !look.seen.isEmpty, look.seen != self.seen.last?.text {
                    self.seen.append((Date(), look.seen))
                    if self.seen.count > 6 { self.seen.removeFirst(self.seen.count - 6) }
                }
                self.memory.note(title: look.noteTitle, detail: look.note, app: scene.appName, dayTitle: look.dayTitle, at: Date())
                try await self.weigh(look, by: by, frame: shot.frame, trigger: trigger, scene: scene, idle: idle, live: words)
                self.failures = 0
            } catch {
                if Task.isCancelled { return }
                self.stumbled(error)
            }
            self.isLooking = false
            self.job = nil
        }
    }

    /// The watcher thinks help is wanted. When the watcher is the small model, that is only a hand raised:
    /// before the user is disturbed, Sonnet looks at the whole sharp picture — unless what has been learnt says
    /// the offer would not be made anyway.
    private func weigh(_ look: ScreenLook, by model: AssistantModel, frame: FeedFrame?, trigger: LookTrigger, scene: ScreenScene, idle: TimeInterval,
                       live words: AssistantPrompt.LiveWords) async throws {
        guard look.needsHelp, !look.situation.isEmpty, session == nil, isWatching, Date() >= quietUntil, let frame else { return }
        guard model != .sonnet else {
            if let picture = await LiveWatch.picture(of: frame) { consider(look, trigger: trigger, scene: scene, picture: picture) }
            return
        }
        let signal = HelpSignal(kind: look.kind, trigger: trigger, app: scene.bundleID.isEmpty ? scene.appName : scene.bundleID, appName: scene.appName, confidence: look.confidence)
        guard look.confidence >= Self.handRaised, policy.chance(signal) >= 0.3 else {
            trace?(String(format: "hand raised, not passed on (sure %.2f, chance %.2f)", look.confidence, policy.chance(signal)))
            return
        }
        guard Date() >= confirmAfter else { trace?("hand raised, second look not yet"); return }
        guard let picture = await LiveWatch.picture(of: frame) else { return }
        try Task.checkCancellation()
        var again = words
        again.screen = ""
        again.guess = "\(look.situation) (확신 \(Int(look.confidence * 100))%)"
        confirmAfter = Date().addingTimeInterval(Self.confirmGap)
        let second = try await read([picture.block], scene: scene, trigger: trigger, idle: idle, model: .sonnet, live: again, caches: false)
        try Task.checkCancellation()
        // "No" from the stronger model: the same hand is not looked at again for a while.
        if !second.needsHelp { confirmAfter = Date().addingTimeInterval(Self.confirmGap * 3) }
        consider(second, trigger: trigger, scene: scene, picture: picture)
    }

    /// Sound alone brings a look about when this many letters were said since the last one …
    static let heardWords = 120
    /// … and no more often than this.
    static let heardGap: TimeInterval = 30
    /// How sure the watcher has to be before the stronger model is asked.
    static let handRaised = 0.5
    /// The least time between two second looks.
    static let confirmGap: TimeInterval = scratch ? 0 : 60

    /// One picture to Claude: what is going on, is help wanted, what to write down.
    func read(_ picture: ScreenPicture, scene: ScreenScene, trigger: LookTrigger, idle: TimeInterval = 0, spent onSpent: ((Double) -> Void)? = nil) async throws -> ScreenLook {
        var words = AssistantPrompt.LiveWords(seen: isWatching ? seen : [], listening: isWatching && listens && live.earPaused == nil)
        words.heard = heardReport(seconds: 60, limit: 1200)
        return try await read([picture.block], scene: scene, trigger: trigger, idle: idle, model: .sonnet, live: words, caches: style == .photo && pace.seconds < 300, spent: onSpent)
    }

    /// Pictures and words to Claude; what comes back says what it saw, whether help is wanted, what to write down.
    func read(_ pictures: [[String: Any]], scene: ScreenScene, trigger: LookTrigger, idle: TimeInterval, model: AssistantModel, live words: AssistantPrompt.LiveWords,
              caches: Bool = true, spent onSpent: ((Double) -> Void)? = nil) async throws -> ScreenLook {
        let now = Date()
        let text = AssistantPrompt.lookText(scene: scene, trigger: trigger, idle: idle, switches: sense.switchCount(at: now), now: now, day: memory.today, offers: offers, live: words)
        let call = AssistantAPI.Call(apiKey: key(), model: model, effort: "low", system: AssistantPrompt.lookSystem(memory: memory.prompt(whileLooking: true)),
                                     messages: [["role": "user", "content": pictures + [["type": "text", "text": text]]]],
                                     schema: AssistantPrompt.lookSchema, maxTokens: 5000, caches: caches)
        let reply = try await AssistantAPI.send(call)
        let cost = reply.usage.dollars(model)
        charge(cost, help: trigger == .asked, isLook: trigger != .asked)
        onSpent?(cost)
        guard let look = ScreenLook(json: reply.text) else { throw ClaudeError.empty(stopReason: reply.stopReason) }
        trace?("saw by=\(model.word) kind=\(look.kind.rawValue) help=\(look.needsHelp) sure=\(look.confidence) helper=\(look.helper.word) note=\(look.note.isEmpty ? 0 : 1) seen=\(look.seen.count)")
        return look
    }

    private func stumbled(_ error: Error) {
        failures += 1
        if case ScreenEyeError.notAllowed = error { return setRest(.notAllowed) }
        var wait = min(1800, 60 * pow(2, Double(failures - 1)))
        if case ClaudeError.http(let status, _, _, let retryAfter) = error {
            if status == 401 || status == 402 || status == 403 { wait = 1800 }
            wait = max(wait, retryAfter ?? 0)
        }
        trace?("stumbled: \(AssistantAPI.words(for: error)) wait \(Int(wait))")
        setRest(.trouble(AssistantAPI.words(for: error), until: Date().addingTimeInterval(wait)))
    }

    /// "다시 시도" in the tab.
    func tryAgain() {
        failures = 0
        rest = nil
        if isWatching { beat(after: 0.5) }
    }

    // MARK: Speaking up

    private func consider(_ look: ScreenLook, trigger: LookTrigger, scene: ScreenScene, picture: ScreenPicture) {
        guard look.needsHelp, !look.situation.isEmpty, session == nil, isWatching else { return }
        // What was read is a few seconds old by now: help for a screen the user has already left is not offered.
        guard ScreenEye.scene().bundleID == scene.bundleID else { trace?("stale: the app in front changed while reading"); return }
        let now = Date()
        guard now >= quietUntil else { trace?("keeps quiet for \(Int(quietUntil.timeIntervalSince(now)))s more"); return }
        let signal = HelpSignal(kind: look.kind, trigger: trigger, app: scene.bundleID.isEmpty ? scene.appName : scene.bundleID, appName: scene.appName, confidence: look.confidence)
        let chance = policy.chance(signal)
        guard policy.offers(signal, dice: Double.random(in: 0..<1)) else { trace?(String(format: "not offered (%.2f)", chance)); return }
        let offer = HelpOffer(at: now, signal: signal, situation: look.situation, chance: chance)
        offers.append(offer)
        if offers.count > 400 { offers.removeFirst(offers.count - 400) }
        session = AssistantSession(offer: offer, look: look, scene: scene, picture: picture, in: self)
        trace?(String(format: "offer (%.2f)", chance))
        save()
        cardChanged?()
        waitForAnswer()
    }

    private func waitForAnswer() {
        offerTimer?.invalidate()
        let timer = Timer(timeInterval: Self.offerHold, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.withdrawOffer() }
        }
        RunLoop.main.add(timer, forMode: .common)
        offerTimer = timer
    }

    /// The pointer is on the card: whoever is about to answer gets the time to.
    func offerHovered(_ inside: Bool) {
        guard session?.stage == .offer else { return }
        if inside { offerTimer?.invalidate(); offerTimer = nil } else { waitForAnswer() }
    }

    /// Nobody answered. Noted as that — not as a "no".
    private func withdrawOffer() {
        guard let session, session.stage == .offer else { return }
        answered(.none, session.offerID)
        end(session)
    }

    func answered(_ answer: OfferAnswer, _ id: UUID?) {
        offerTimer?.invalidate()
        offerTimer = nil
        guard let index = offers.lastIndex(where: { $0.id == id }) else { return }
        let signal = offers[index].signal
        offers[index].answer = answer
        policy.learn(signal, answer)
        quietUntil = Date().addingTimeInterval(policy.pause)
        trace?(String(format: "answer %@ → chance now %.2f, quiet %.0fs", answer.rawValue, policy.chance(signal), policy.pause))
        save()
    }

    // MARK: The shortcut

    /// ⌘F1: yes to an offer that is up, the card to the front when one is open, and otherwise the live bar wakes
    /// (or goes back to sleep) — or, for whoever set it so, the conversation card opens as it used to.
    func callForHelp() {
        if let session {
            if session.stage == .offer { session.acceptOffer() } else { cardChanged?() }
            return
        }
        if shortcutIsLive { return talk.toggle() }
        openCard()
    }

    /// The conversation card ("지금 상황 보니까 ___ 같은데 맞아?"): attachments, the larger models, longer answers.
    func openCard() {
        if session != nil {
            cardChanged?()
            return
        }
        guard Self.live else { return }
        guard hasKey else {
            notify?(keyWords(), "key")
            return
        }
        let session = AssistantSession(askedIn: self)
        self.session = session
        trace?("called")
        cardChanged?()
        session.readScreen()
    }

    func sessionMoved() { cardChanged?() }

    /// The card goes away. `solved`: the user said so.
    func end(_ ended: AssistantSession, solved: Bool = false) {
        guard session === ended else { return }
        ended.close()
        if let note = ended.record(solved: solved) {
            memory.note(title: note.title, detail: note.detail, app: ended.appName, dayTitle: "", at: Date(), isHelp: true)
            quietUntil = max(quietUntil, Date().addingTimeInterval(300))
        }
        session = nil
        trace?("card closed")
        cardChanged?()
    }

    func controlChanged(_ on: Bool, _ step: String) { bannerChanged?(on, step) }

    /// Only the moment is kept, and only while the Mac is being operated: if ATFM goes away in the middle,
    /// the next start says so instead of leaving it a mystery. Nothing is ever picked up again by itself.
    static let openControlKey = "assistantControlOpenedAt"
    private(set) var leftover: Date? = AssistantCenter.takeLeftover()

    private static func takeLeftover() -> Date? {
        guard !scratch, let at = UserDefaults.standard.object(forKey: openControlKey) as? Date else { return nil }
        UserDefaults.standard.removeObject(forKey: openControlKey)
        return at
    }

    func controlOpened() { if !Self.scratch { UserDefaults.standard.set(Date(), forKey: Self.openControlKey) } }
    func controlClosed() { if !Self.scratch { UserDefaults.standard.removeObject(forKey: Self.openControlKey) } }
    func dismissLeftover() { leftover = nil }
    func needsAccessibility() { lacksAccessibility = true }
    func refreshPermissions() {
        if lacksAccessibility, AXIsProcessTrusted() { lacksAccessibility = false }
        if rest == .notAllowed, ScreenEye.isAllowed { rest = nil }
    }

    // MARK: Money

    func charge(_ dollars: Double, help: Bool, isLook: Bool = false) {
        let day = AssistantMemory.key(Date())
        var today = spent[day] ?? Spent()
        if help { today.helping += dollars } else { today.watching += dollars }
        if isLook { today.looks += 1 }
        spent[day] = today
        if spent.count > 120, let oldest = spent.keys.min() { spent[oldest] = nil }
        if let data = try? JSONEncoder().encode(spent) { try? data.write(to: spentURL, options: .atomic) }
    }

    // MARK: Tidying the memory

    /// Works yesterday's (and older) notes into the long-term memory; today's too once there are enough of them
    /// and watching stops.
    private func tidyIfDue() {
        guard Self.live, hasKey, !isOverLimit, tidyJob == nil, Date().timeIntervalSince(lastTidy) > 3600 else { return }
        let today = AssistantMemory.key(Date())
        var days = memory.untidied(before: today)
        if !isWatching, let now = memory.today, now.day == today, now.notes.count - now.tidied >= 8 { days.append(now) }
        guard !days.isEmpty else { return }
        tidy(days)
    }

    /// "지금 정리" in the tab.
    func tidyNow() {
        guard Self.live, hasKey, tidyJob == nil else { return }
        var days = memory.untidied(before: AssistantMemory.key(Date()))
        if let now = memory.today, !now.notes.isEmpty { days.append(now) }
        guard !days.isEmpty else { return }
        tidy(Array(days.suffix(3)))
    }

    private func tidy(_ days: [WatchDay]) {
        isTidying = true
        tidyProblem = nil
        lastTidy = Date()
        tidyJob = Task { [weak self] in
            for day in days {
                guard let self, !Task.isCancelled else { return }
                do { try await self.tidy(day) } catch {
                    if Task.isCancelled { return }
                    self.tidyProblem = AssistantAPI.words(for: error)
                    self.trace?("tidy failed")
                    break
                }
            }
            self?.isTidying = false
            self?.tidyJob = nil
        }
    }

    private func tidy(_ day: WatchDay) async throws {
        let files = Dictionary(uniqueKeysWithValues: MemoryFile.allCases.map { ($0, memory.read($0)) })
        let answered = offers.filter { AssistantMemory.key($0.at) == day.day }
        let model = AssistantModel.opus
        let call = AssistantAPI.Call(apiKey: key(), model: model, effort: "medium", system: AssistantPrompt.tidySystem,
                                     messages: [["role": "user", "content": AssistantPrompt.tidyText(day: day, files: files, offers: answered, told: memory.toldText(day: day.day))]],
                                     schema: AssistantPrompt.tidySchema, maxTokens: 20000, caches: false)
        trace?("tidy \(day.notes.count) notes")
        let reply = try await AssistantAPI.send(call)
        charge(reply.usage.dollars(model), help: false)
        guard let object = (try? JSONSerialization.jsonObject(with: Data(reply.text.utf8))) as? [String: Any] else { throw ClaudeError.empty(stopReason: reply.stopReason) }
        var changed = 0
        // A file the user edited while Claude was writing is left as the user left it.
        for file in MemoryFile.allCases where memory.read(file) == files[file] {
            if let body = object[file.rawValue] as? String, memory.accept(body, for: file) { changed += 1 }
        }
        var latest = memory.load(day.day) ?? day                    // notes may have been added meanwhile
        if let title = object["day_title"] as? String, !title.isEmpty { latest.title = String(title.prefix(60)) }
        if let summary = object["day_summary"] as? String, !summary.isEmpty { latest.summary = summary }
        latest.tidied = day.notes.count
        memory.save(latest)
        trace?("tidied: \(changed) files")
    }

    func forgetEverything() {
        tidyJob?.cancel()
        tidyJob = nil
        isTidying = false
        memory.erase()
        policy = HelpPolicy()
        offers = []
        quietUntil = .distantPast
    }

    // MARK: Keeping

    private var stateURL: URL { directory.appendingPathComponent("Assistant/learning.json") }
    private var spentURL: URL { directory.appendingPathComponent("assistant-spent.json") }

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private func save() {
        _ = memory.prepareFolder()
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(Saved(policy: policy, offers: offers)) { try? data.write(to: stateURL, options: .atomic) }
    }

    // MARK: Debug

    /// Made-up learning, notes and spending for pictures of the tab (scratch data only).
    func debugFill() {
        guard Self.scratch else { return }
        let now = Date()
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        let xcode = HelpSignal(kind: .error, trigger: .stall, app: "com.apple.dt.Xcode", appName: "Xcode", confidence: 0.8)
        let safari = HelpSignal(kind: .searching, trigger: .thrash, app: "com.apple.Safari", appName: "Safari", confidence: 0.6)
        for (signal, answer, minutes) in [(xcode, OfferAnswer.yes, 300.0), (safari, .no, 240), (xcode, .yes, 180), (xcode, .none, 120), (safari, .no, 60), (xcode, .yes, 30)] {
            offers.append(HelpOffer(at: ago(minutes), signal: signal, situation: "서명 설정 오류에서 막힌 것", chance: policy.chance(signal), answer: answer))
            policy.learn(signal, answer)
        }
        let day = AssistantMemory.key(now)
        memory.save(WatchDay(day: day, title: "노치 애니메이션 다듬고 물리 숙제", summary: "", notes: [
            WatchNote(from: ago(95), until: ago(70), app: "Xcode", title: "노치 넓어지는 동작 손보기", detail: "NotchTitle.swift에서 양쪽 너비를 같게 맞추는 중. 스프링 값은 0.42 / 0.84로 정함."),
            WatchNote(from: ago(64), until: ago(40), app: "Safari", title: "CAShapeLayer 문서 읽기", detail: "path 애니메이션이 끊기는 이유를 찾는 중."),
            WatchNote(from: ago(30), until: ago(29), app: "Xcode", title: "도움 · 서명 설정 오류에서 막힌 것", detail: "결과: 해결됐다고 함", isHelp: true),
            WatchNote(from: ago(22), until: ago(3), app: "미리보기", title: "물리 숙제 3번", detail: "등가속도 운동 문제. 나중 속도를 구하는 데서 멈춤."),
        ]))
        memory.save(WatchDay(day: AssistantMemory.key(ago(1440)), title: "사운드 필터 만들기", notes: [WatchNote(from: ago(1500), until: ago(1440), app: "Xcode", title: "필터 체인", detail: "")]))
        memory.write("- 맥 유틸리티 앱을 Swift로 만드는 걸 좋아함\n- 한국어로 짧게 답하는 걸 좋아함", to: .aboutMe)
        memory.write("- 오류 화면 앞에서 멈췄을 때는 반김\n- 사파리에서 탭을 옮겨 다닐 때는 싫어함", to: .whenToHelp)
        memory.write("- ATFM 노치 기능: 양쪽 같은 너비로 넓어지는 동작까지 끝남", to: .projects)
        memory.tell("이름은 김하늘\n한빛고등학교 2학년\n말 놓는 게 편해\n오늘 물리 수행평가 발표했어\n내일 1교시에 수학 쪽지 시험")
        spent[day] = Spent(watching: 0.31, helping: 0.12, looks: 38)
        isWatching = !watchArchived          // put away, it does not watch — the picture must not say it does
        lastLook = ago(2)
    }

    /// A card in a made-up state, for pictures.
    func debugCard(_ name: String) {
        guard Self.scratch else { return }
        let made = AssistantSession(askedIn: self)
        made.debugShow(name)
        session = made
        cardChanged?()
    }

    /// Goes through the motions of a user, one word after the other, on scratch data only:
    /// "look:stall;yes;right:설명;say:…;attach:/path;allow;refuse;solved;close;call;watch;idle:3700;wait:2;tidy".
    func debugPlay(_ script: String) async {
        guard Self.scratch, Self.live else { return }
        func nap(_ seconds: Double) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
        func settle() async {
            for _ in 0..<400 where isLooking || isTidying || session?.stage == .looking || (session?.busy == true && session?.permission == nil) || (session?.loadingAttachments ?? 0) > 0 { await nap(0.05) }
        }
        await nap(1)
        for written in script.components(separatedBy: ";") {
            // "allow!": on to the next step at once, without waiting for things to settle.
            let hurried = written.hasSuffix("!"), step = hurried ? String(written.dropLast()) : written
            let parts = step.split(separator: ":", maxSplits: 1).map(String.init), rest = parts.count > 1 ? parts[1] : ""
            switch parts[0] {
            case "look": debugLook(LookTrigger(rawValue: rest) ?? .routine)
            case "slept": lastTouch = Date().addingTimeInterval(-(Double(rest) ?? 0))
            case "forgetprint": lastPrint = nil; quietUntil = .distantPast
            case "watch": setWatching(!isWatching, told: true)
            case "idle": ScreenEye.pretendIdle = Double(rest) ?? 2
            case "scene": let s = rest.components(separatedBy: "|"); ScreenEye.pretendScene = ScreenScene(appName: s[0], bundleID: s.count > 1 ? s[1] : "", windowTitle: s.count > 2 ? s[2] : "")
            case "wait": await nap(Double(rest) ?? 1)
            case "call": callForHelp()
            case "yes": session?.acceptOffer()
            case "no": session?.declineOffer()
            case "right": session?.draft = rest; session?.guessIsRight()
            case "wrong": session?.draft = rest; session?.guessIsWrong()
            case "say": session?.draft = rest; session?.send()
            case "attach": session?.attach(files: [URL(fileURLWithPath: rest)])
            case "allow": session?.settlePermission(true)
            case "refuse": session?.settlePermission(false)
            case "stop": session?.stopAnswer()
            case "retry": session?.retry()
            case "solved": if let session { end(session, solved: true) }
            case "close": if let session { end(session) }
            case "tidy": tidyNow()
            case "tell": trace?("told \(memory.tell(rest).map { "\($0.day == nil ? "늘" : "오늘"): \($0.text)" })")
            case "limit": dayLimit = Double(rest) ?? 1
            case "frame": if let frame = FeedSample.frame(rest) { live.took(frame) }
            case "heard": live.heard(.said(rest))
            case "kinds":
                var kinds: [String: Double] = [:]
                for pair in rest.components(separatedBy: ",") { let p = pair.components(separatedBy: "="); if p.count == 2 { kinds[p[0]] = Double(p[1]) ?? 0 } }
                live.heard(.kinds(kinds))
            case "beat": tick()
            case "style": style = WatchStyle(rawValue: rest) ?? .live
            case "listens": listens = rest != "off"
            case "watcher": watcher = AssistantModel(rawValue: rest) ?? AssistantModel.watchers.first { $0.word == rest } ?? .haiku
            case "speech": live.debugSpeech(rest == "missing" ? .missing : rest == "ready" ? .ready : rest == "old" ? .old : .off)
            case "paused": live.debugSpeech(live.speech, paused: rest.isEmpty ? nil : rest)
            default: continue
            }
            if !["say-now", "stop"].contains(parts[0]), !hurried { await settle() } else { await nap(0.05) }
            let last = session?.bubbles.last.map { "\($0.role): \($0.text.replacingOccurrences(of: "\n", with: "⏎")) [\($0.sources.count) sources]" } ?? "-"
            trace?("PLAY \(step.prefix(60)) → \(session.map { "\($0.stage)" } ?? "no card") wantsWords=\(session?.wantsWords == true) situation=\(session?.situation ?? "-") model=\(session?.model.word ?? "-") permission=\(session?.permission != nil) problem=\(session?.problem ?? "-") watching=\(isWatching) rest=\(self.rest.map { "\($0)" } ?? "none") last=\(last)")
        }
        trace?("PLAY done spent=\(String(format: "%.4f/%.4f", spentToday.watching, spentToday.helping)) looks=\(spentToday.looks) policy yes=\(policy.yes) no=\(policy.no) missed=\(policy.missed)")
    }

    /// Runs one look right away, as if this reason had come up.
    func debugLook(_ trigger: LookTrigger) { if Self.scratch { look(trigger, scene: ScreenEye.scene(), idle: trigger == .stall ? 45 : 2) } }
}
