import AppKit
import Observation

/// ATFM Assistant: watches the screen now and then, stays quiet, and speaks up when it seems wanted — or when
/// ⌘F1 is pressed. It keeps a diary of what it sees, learns from "응" and "아니" when to offer, and looks after
/// what all of this costs.
///
/// Watching costs nothing by itself: a timer asks the system how long ago a key was touched. Only when
/// `WatchSense` finds a moment worth a look is one picture taken, and only a picture that differs from the
/// last one is sent.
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
    var pace: LookPace { didSet { keep(pace.rawValue, "assistantPace"); sense.pace = pace.seconds } }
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

    // Lent by the rest of ATFM
    @ObservationIgnored var key: () -> String = { "" }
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

    private struct Saved: Codable { var policy: HelpPolicy; var offers: [HelpOffer] }

    init(directory: URL) {
        self.directory = directory
        memory = AssistantMemory(directory: directory)
        let defaults = UserDefaults.standard, real = !Self.scratch
        pace = (real ? LookPace(rawValue: defaults.integer(forKey: "assistantPace")) : nil) ?? .standard
        dayLimit = (real ? defaults.object(forKey: "assistantDayLimit") as? Double : nil) ?? DayLimit.standard
        offAfterHour = (real ? defaults.object(forKey: "assistantOffAfterHour") as? Bool : nil) ?? true
        let stored = real ? defaults.data(forKey: "assistantHiddenApps").flatMap { try? JSONDecoder().decode([HiddenApp].self, from: $0) } : nil
        hiddenApps = stored ?? ScreenEye.hiddenAtFirst.map { HiddenApp(id: $0.id, name: $0.name) }
        sense.pace = pace.seconds
        if let data = try? Data(contentsOf: stateURL), let saved = try? Self.decoder.decode(Saved.self, from: data) {
            policy = saved.policy
            offers = saved.offers
        }
        if let data = try? Data(contentsOf: spentURL), let saved = try? JSONDecoder().decode([String: Spent].self, from: data) { spent = saved }
    }

    private func keep(_ value: Any, _ key: String) { if !Self.scratch { UserDefaults.standard.set(value, forKey: key) } }

    // MARK: Looking things up

    var hasKey: Bool { !key().isEmpty }
    var hiddenIDs: Set<String> { Set(hiddenApps.map(\.id)) }
    var spentToday: Spent { spent[AssistantMemory.key(Date())] ?? Spent() }
    var spentThisMonth: Double {
        let month = String(AssistantMemory.key(Date()).prefix(7))
        return spent.reduce(0) { $0 + ($1.key.hasPrefix(month) ? $1.value.total : 0) }
    }
    private var isOverLimit: Bool { dayLimit > 0 && spentToday.watching >= dayLimit }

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
        watch(NSWorkspace.screensDidSleepNotification) { $0.displaysAsleep = true }
        watch(NSWorkspace.screensDidWakeNotification) { $0.displaysAsleep = false }
        if !Self.scratch, UserDefaults.standard.bool(forKey: "assistantWatching") { setWatching(true, told: false) }
    }

    func shutdown() {
        timer?.invalidate()
        offerTimer?.invalidate()
        job?.cancel()
        tidyJob?.cancel()
        session?.close()
        for token in observers { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        observers = []
    }

    func toggleWatching() { setWatching(!isWatching, told: true) }

    func setWatching(_ on: Bool, told: Bool) {
        guard on != isWatching else { return }
        if on, !hasKey {
            notify?("먼저 아이디어 공장 탭에서 Claude API 키를 넣어 주세요", "key")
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
            lastTouch = Date()
            lastPrint = nil
            beat(after: Self.beat)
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
            if session?.stage == .offer { withdrawOffer() }
            if told { notify?("상시 감시를 껐어요", "eye.slash") }
            tidyIfDue()
        }
    }

    func hide(_ app: HiddenApp) {
        guard !hiddenApps.contains(where: { $0.id == app.id }) else { return }
        hiddenApps.append(app)
        if let data = try? JSONEncoder().encode(hiddenApps) { keep(data, "assistantHiddenApps") }
    }

    func unhide(_ id: String) {
        hiddenApps.removeAll { $0.id == id }
        if let data = try? JSONEncoder().encode(hiddenApps) { keep(data, "assistantHiddenApps") }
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
        defer { if isWatching { beat(after: reason == .away || reason == .locked ? Self.beat * 3 : Self.beat) } }
        // While a card is up the user is being looked after already.
        guard reason == nil, session == nil, !isLooking, let trigger = sense.reason(at: now, idle: idle) else { return }
        look(trigger, scene: scene, idle: idle)
    }

    private func restReason(scene: ScreenScene, idle: TimeInterval, at now: Date) -> Rest? {
        if displaysAsleep || (!Self.scratch && StatusTicker.screenIsLocked) { return .locked }
        if !hasKey { return .noKey }
        if WatchSense.isAway(idle: idle) { return .away }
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

    /// One picture to Claude: what is going on, is help wanted, what to write down.
    func read(_ picture: ScreenPicture, scene: ScreenScene, trigger: LookTrigger, idle: TimeInterval = 0, spent onSpent: ((Double) -> Void)? = nil) async throws -> ScreenLook {
        let now = Date()
        let text = AssistantPrompt.lookText(scene: scene, trigger: trigger, idle: idle, switches: sense.switchCount(at: now), now: now, day: memory.today, offers: offers)
        let model = AssistantModel.sonnet
        let call = AssistantAPI.Call(apiKey: key(), model: model, effort: "low", system: AssistantPrompt.lookSystem(memory: memory.prompt(whileLooking: true)),
                                     messages: [["role": "user", "content": [picture.block, ["type": "text", "text": text]] as [[String: Any]]]],
                                     schema: AssistantPrompt.lookSchema, maxTokens: 5000, caches: pace.seconds < 300)
        let reply = try await AssistantAPI.send(call)
        let cost = reply.usage.dollars(model)
        charge(cost, help: trigger == .asked, isLook: trigger != .asked)
        onSpent?(cost)
        guard let look = ScreenLook(json: reply.text) else { throw ClaudeError.empty(stopReason: reply.stopReason) }
        trace?("saw kind=\(look.kind.rawValue) help=\(look.needsHelp) sure=\(look.confidence) helper=\(look.helper.word) note=\(look.note.isEmpty ? 0 : 1)")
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

    /// ⌘F1: yes to an offer that is up, the card to the front when one is open, and otherwise "help me now".
    func callForHelp() {
        if let session {
            if session.stage == .offer { session.acceptOffer() } else { cardChanged?() }
            return
        }
        guard Self.live else { return }
        guard hasKey else {
            notify?("먼저 아이디어 공장 탭에서 Claude API 키를 넣어 주세요", "key")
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
        isWatching = true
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
        for step in script.components(separatedBy: ";") {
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
            default: continue
            }
            if !["say-now", "stop"].contains(parts[0]), !step.hasSuffix("!") { await settle() } else { await nap(0.15) }
            let last = session?.bubbles.last.map { "\($0.role): \($0.text.replacingOccurrences(of: "\n", with: "⏎")) [\($0.sources.count) sources]" } ?? "-"
            trace?("PLAY \(step.prefix(60)) → \(session.map { "\($0.stage)" } ?? "no card") wantsWords=\(session?.wantsWords == true) situation=\(session?.situation ?? "-") model=\(session?.model.word ?? "-") permission=\(session?.permission != nil) problem=\(session?.problem ?? "-") watching=\(isWatching) rest=\(self.rest.map { "\($0)" } ?? "none") last=\(last)")
        }
        trace?("PLAY done spent=\(String(format: "%.4f/%.4f", spentToday.watching, spentToday.helping)) looks=\(spentToday.looks) policy yes=\(policy.yes) no=\(policy.no) missed=\(policy.missed)")
    }

    /// Runs one look right away, as if this reason had come up.
    func debugLook(_ trigger: LookTrigger) { if Self.scratch { look(trigger, scene: ScreenEye.scene(), idle: trigger == .stall ? 45 : 2) } }
}
