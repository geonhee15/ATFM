import AppKit
import Observation

/// Why a round ended without an idea, apart from what the API itself reports.
enum IdeaFailure: Error {
    /// Both tries came back as something already in the archive.
    case repeated
}

/// The factories, their archives, and the one loop that runs them: ask Claude, wait out the minimum think
/// time, ring, put the idea in the menu bar, record the answer, rest, again. One idea is in the works at a
/// time however many factories are on, and between rounds all there is is a single timer.
@MainActor
@Observable
final class IdeaFactoryCenter {
    private(set) var factories: [IdeaFactory] = []
    private(set) var apiKey = ""
    /// Whether `apiKey` is to be believed yet. The keychain is asked in the background (see `KeyVault`), so for a
    /// moment after launch — or for as long as macOS waits for the user's answer — there is neither a key nor none.
    private(set) var keyStatus = KeyStatus.known
    var showKeyEditor = false
    /// Said under the key field when the keychain would not take the key.
    private(set) var keyNote: String?
    /// The key changed, or the keychain has answered.
    @ObservationIgnored var keyChanged: (() -> Void)?
    /// Where the saved key comes from. Nil: nowhere — runs on scratch data never go near the keychain.
    @ObservationIgnored private let keychain: (() async -> KeyVault.Lookup)?
    @ObservationIgnored private var keyJob: Task<Void, Never>?
    /// Counts the keys typed in: the keychain's answer to an older question does not undo a newer key.
    @ObservationIgnored private var keyStamp = 0
    /// The factory the tab opens on (set when the words of an idea in the menu bar were clicked).
    var focus: UUID?

    var chimeOn: Bool { didSet { if !Self.scratch { UserDefaults.standard.set(chimeOn, forKey: "ideaChimeOn") } } }
    /// How long an idea stays in the menu bar unanswered. 0: until ✓ or ✗ is clicked.
    var holdSeconds: Double { didSet { if !Self.scratch { UserDefaults.standard.set(holdSeconds, forKey: "ideaHoldSeconds") } } }
    /// No new ideas while nobody has touched the Mac for a while.
    var restsWhenAway: Bool { didSet { if !Self.scratch { UserDefaults.standard.set(restsWhenAway, forKey: "ideaRestWhenAway") } } }

    static let holds: [(seconds: Double, title: String)] = [(15, "15초"), (30, "30초"), (60, "1분"), (120, "2분"), (0, "누를 때까지")]

    enum Phase: Equatable {
        case idle
        case thinking(UUID, since: Date)
        /// The idea is in the archive and waits for the menu bar to be free.
        case waiting(UUID)
        case showing(UUID)

        var factory: UUID? {
            switch self {
            case .idle: return nil
            case .thinking(let id, _), .waiting(let id), .showing(let id): return id
            }
        }
    }
    private(set) var phase = Phase.idle

    /// Something that keeps every factory waiting until the user does something about it.
    enum Halt: Equatable { case badKey, billing }
    private(set) var halt: Halt?

    /// Why nothing is being made right now though a factory is due.
    enum Rest: Equatable { case screenOff, away }
    private(set) var rest: Rest?

    /// Puts a line with ✓ and ✗ in the menu bar. False: the menu bar is taken right now.
    @ObservationIgnored var present: ((String, TimeInterval?, @escaping (TickerAnswer) -> Void) -> Bool)?
    /// Opens the bubble on this tab.
    @ObservationIgnored var reveal: (() -> Void)?
    /// Puts a line on the checklist. The flag: as a "someday" task instead of on today's list.
    @ObservationIgnored var addToChecklist: ((String, Bool) -> Void)?

    /// "키우기": the approved ideas whose three-line plan is being written right now.
    private(set) var planning: Set<UUID> = []
    /// Why the last request for an idea's plan came to nothing.
    private(set) var planErrors: [UUID: String] = [:]
    @ObservationIgnored private var planJobs: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored var copyToPasteboard: ((String) -> Void)?

    /// The least time between asking and showing, however fast the answer came. There is no upper limit.
    static let minimumThink: TimeInterval = {
        ProcessInfo.processInfo.environment["ATFM_DEBUG_IDEAS_THINK"].flatMap(Double.init) ?? 20
    }()
    static let awayAfter: TimeInterval = 600
    /// Runs on scratch data (screenshots, probes) never reach the API, never read the real key and never ring.
    static let scratch = ProcessInfo.processInfo.environment["ATFM_DEBUG_DATA_DIR"] != nil
    static let live = !scratch || ClaudeAPI.debugBase != nil

    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var failures: [UUID: Int] = [:]
    @ObservationIgnored private var displaysAsleep = false
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private var started = false
    /// Debug: called with one line for each thing the loop does.
    @ObservationIgnored var trace: ((String) -> Void)?

    private struct Saved: Codable { var factories: [IdeaFactory] }

    /// `keychain`: a stand-in for the keychain (probes). Without one the real key is read — in the background, and
    /// never by a run on scratch data.
    init(directory: URL, keychain standIn: (() async -> KeyVault.Lookup)? = nil) {
        fileURL = directory.appendingPathComponent("idea-factories.json")
        let defaults = UserDefaults.standard
        let environment = ProcessInfo.processInfo.environment
        var source = standIn
        if Self.scratch {
            let key = environment["ATFM_DEBUG_CLAUDE_KEY"] ?? ""
            // ATFM_DEBUG_KEY_WAIT="<seconds>[:refuse|:none]": a made-up keychain that takes its time, as when macOS
            // asks the user first — then hands the made-up key over, has none, or refuses once ("다시 읽기" gets the key).
            if source == nil, let words = environment["ATFM_DEBUG_KEY_WAIT"]?.split(separator: ":"), let seconds = words.first.flatMap({ Double($0) }) {
                let has: KeyVault.Lookup = key.isEmpty ? .missing : .found(key)
                let how = words.count > 1 ? String(words[1]) : ""
                var asked = 0
                source = {
                    asked += 1
                    return await KeyVault.pretend(how == "none" ? .missing : (how == "refuse" && asked == 1 ? .refused(errSecAuthFailed) : has), after: seconds)
                }
            }
            if source == nil { apiKey = key }
            chimeOn = true
            holdSeconds = environment["ATFM_DEBUG_IDEAS_HOLD"].flatMap(Double.init) ?? 60
            restsWhenAway = false
        } else {
            // Not here and now: the keychain may stop to ask the user, and launching must not wait for the answer.
            if source == nil { source = { await KeyVault.lookUpInBackground(KeyVault.claudeService) } }
            chimeOn = defaults.object(forKey: "ideaChimeOn") as? Bool ?? true
            holdSeconds = defaults.object(forKey: "ideaHoldSeconds") as? Double ?? 60
            restsWhenAway = defaults.object(forKey: "ideaRestWhenAway") as? Bool ?? true
        }
        keychain = source
        load()
        if factories.isEmpty, environment["ATFM_DEBUG_IDEAS_SAMPLE"] == "1" { factories = Self.sample() }
        if environment["ATFM_DEBUG_IDEAS_OPEN"] == "1" { focus = factories.first?.id }       // screenshots: the first archive open
        // Screenshots of "키우기": "wait:<number>" a plan being written, "error:<number>" a request that failed
        // (ideas of the first factory, by their numbers; never a request).
        if Self.scratch, let words = environment["ATFM_DEBUG_IDEAS_PLAN"], let first = factories.first {
            for word in words.split(separator: ",") {
                let parts = word.split(separator: ":")
                guard parts.count == 2, let number = Int(parts[1]), let idea = first.ideas.first(where: { $0.number == number }) else { continue }
                if parts[0] == "wait" { planning.insert(idea.id) }
                if parts[0] == "error" { planErrors[idea.id] = "Claude가 지금 붐벼요. 잠시 뒤 다시 눌러 주세요." }
            }
        }
        readKey()
    }

    // MARK: Looking things up

    var hasKey: Bool { !apiKey.isEmpty }
    /// No key yet, but there may well be one: the keychain has not said.
    var keyIsLoading: Bool { keyStatus == .reading }
    var anyRunning: Bool { factories.contains { $0.isRunning } }

    func factory(_ id: UUID) -> IdeaFactory? { factories.first { $0.id == id } }
    private func index(of id: UUID) -> Int? { factories.firstIndex { $0.id == id } }

    /// The approved ideas of a factory as a numbered list, for pasting somewhere else.
    func approvedText(for id: UUID) -> String {
        guard let factory = factory(id) else { return "" }
        return factory.ideas.filter { $0.verdict == .approved }.map { "#\($0.number) \($0.text)" }.joined(separator: "\n")
    }

    // MARK: What the user does

    /// Asks the keychain for the key, in the background: at launch, and again on "다시 읽기". Everything else
    /// goes on meanwhile; when the answer is in, whatever waited for a key is told.
    func readKey() {
        guard let keychain, keyJob == nil else { return }
        if keyStatus != .reading { keyStatus = .reading }
        let stamp = keyStamp
        trace?("key: asking the keychain")
        keyJob = Task { [weak self] in
            let answer = await keychain()
            guard let self else { return }
            self.keyJob = nil
            // A key typed in while the keychain was silent is the one that counts.
            guard stamp == self.keyStamp else { return }
            switch answer {
            case .found(let key):
                self.apiKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
                self.keyStatus = .known
                self.trace?("key: there")
            case .missing:
                self.apiKey = ""
                self.keyStatus = .known
                self.trace?("key: none")
            case .refused(let status):
                self.keyStatus = .refused
                self.trace?("key: refused (\(status))")
            }
            self.keyChanged?()
            self.schedule()
        }
    }

    func saveAPIKey(_ key: String) {
        apiKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        keyStamp += 1
        keyStatus = .known
        keyNote = nil
        showKeyEditor = false
        if !Self.scratch {
            // In the background as well: a build the keychain does not know yet is asked before it may write.
            let value = apiKey, stamp = keyStamp
            Task { [weak self] in
                let status = await KeyVault.writeInBackground(value, to: KeyVault.claudeService)
                guard let self, status != errSecSuccess, stamp == self.keyStamp else { return }
                self.keyNote = "키체인에 저장하지 못했어요(\(status)). ATFM을 끌 때까지만 이 키를 써요."
                self.showKeyEditor = true
            }
        }
        if halt == .badKey { halt = nil }
        keyChanged?()
        schedule()
    }

    /// "다시 시도": whatever stopped everything has been dealt with.
    func resume() {
        halt = nil
        schedule()
    }

    @discardableResult
    func create(name: String, keywords: String, model: ClaudeModel, depth: ThinkDepth, pace: Double) -> UUID {
        let words = keywords.trimmingCharacters(in: .whitespacesAndNewlines)
        var name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { name = IdeaFactory.suggestedName(for: words) }
        let factory = IdeaFactory(name: name, keywords: words, createdAt: Date(), model: model.rawValue, depth: depth, pace: pace)
        factories.insert(factory, at: 0)
        save()
        return factory.id
    }

    func start(_ id: UUID, for length: RunLength) {
        guard let index = index(of: id) else { return }
        let now = Date()
        factories[index].run = FactoryRun(startedAt: now, until: length.end(from: now), remaining: length.count, nextAt: now)
        factories[index].lastError = nil
        failures[id] = 0
        trace?("start \(factories[index].name) · \(length.title)")
        save()
        schedule()
    }

    func stop(_ id: UUID) {
        guard let index = index(of: id) else { return }
        factories[index].run = nil
        if case .thinking(id, _) = phase {          // nothing has come of this round yet: drop it
            job?.cancel()
            job = nil
            setPhase(.idle)
        }
        trace?("stop \(factories[index].name)")
        save()
        schedule()
    }

    func delete(_ id: UUID) {
        guard let index = index(of: id) else { return }
        if case .thinking(id, _) = phase {
            job?.cancel()
            job = nil
            setPhase(.idle)
        }
        for idea in factories[index].ideas.map(\.id) { dropPlanJob(idea) }
        factories.remove(at: index)
        failures[id] = nil
        if focus == id { focus = nil }
        save()
        schedule()
    }

    func rename(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let index = index(of: id), !name.isEmpty, factories[index].name != name else { return }
        factories[index].name = name
        save()
    }

    func setKeywords(_ id: UUID, to keywords: String) {
        let words = keywords.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let index = index(of: id), !words.isEmpty, factories[index].keywords != words else { return }
        factories[index].keywords = words
        save()
    }

    func setModel(_ id: UUID, to model: ClaudeModel) {
        guard let index = index(of: id), factories[index].model != model.rawValue else { return }
        factories[index].model = model.rawValue
        factories[index].lastError = nil
        save()
    }

    func setDepth(_ id: UUID, to depth: ThinkDepth) {
        guard let index = index(of: id), factories[index].depth != depth else { return }
        factories[index].depth = depth
        save()
    }

    func setPace(_ id: UUID, to pace: Double) {
        guard let index = index(of: id), factories[index].pace != pace else { return }
        factories[index].pace = pace
        // A shorter rest counts from now on, not only after the next idea.
        if var run = factories[index].run, phase.factory != id {
            run.nextAt = min(run.nextAt, Date().addingTimeInterval(pace))
            factories[index].run = run
        }
        save()
        schedule()
    }

    /// ✓ or ✗ from the archive. Clicking the mark an idea already has takes it back.
    func judge(_ idea: UUID, in id: UUID, _ verdict: IdeaVerdict) {
        guard let index = index(of: id), let spot = factories[index].ideas.firstIndex(where: { $0.id == idea }) else { return }
        let next = factories[index].ideas[spot].verdict == verdict ? IdeaVerdict.pending : verdict
        factories[index].ideas[spot].verdict = next
        factories[index].ideas[spot].judgedAt = next == .pending ? nil : Date()
        save()
    }

    // MARK: Growing an approved idea

    /// Whether a plan can be asked for: there is a key, and a run on scratch data has a stand-in server to ask.
    var canPlan: Bool { hasKey && Self.live }

    private func spot(of idea: UUID, in id: UUID) -> (factory: Int, idea: Int)? {
        guard let index = index(of: id), let spot = factories[index].ideas.firstIndex(where: { $0.id == idea }) else { return nil }
        return (index, spot)
    }

    private func dropPlanJob(_ idea: UUID) {
        planJobs[idea]?.cancel()
        planJobs[idea] = nil
        planning.remove(idea)
        planErrors[idea] = nil
    }

    /// Asks Claude for the three-line plan of an approved idea: one request, on the factory's model, made
    /// because the user clicked — never by itself. The plan replaces whatever plan the idea had.
    func requestPlan(for idea: UUID, in id: UUID) {
        guard canPlan, !planning.contains(idea), let factory = factory(id),
              let item = factory.ideas.first(where: { $0.id == idea }), item.verdict == .approved else { return }
        planning.insert(idea)
        planErrors[idea] = nil
        let request = ClaudeAPI.Request(apiKey: apiKey, model: factory.model, effort: factory.depth.rawValue,
                                        system: IdeaPlan.system, user: IdeaPlan.user(for: item, in: factory),
                                        fallbacks: factory.claudeModel.takesFallbacks, maxTokens: IdeaPlan.maxTokens)
        trace?("plan asked for #\(item.number) of \(factory.name) · \(factory.model) · \(factory.depth.rawValue)")
        planJobs[idea] = Task { [weak self] in
            do {
                let reply = try await ClaudeAPI.send(request)
                try Task.checkCancellation()
                guard let self else { return }
                self.charge(id, reply)
                let lines = IdeaPlan.lines(from: reply.text)
                guard !lines.isEmpty else { throw ClaudeError.empty(stopReason: reply.stopReason) }
                self.planArrived(lines, for: idea, in: id)
            } catch {
                if Task.isCancelled { return }
                self?.planFailed(error, for: idea)
            }
        }
    }

    private func planArrived(_ lines: [String], for idea: UUID, in id: UUID) {
        planJobs[idea] = nil
        planning.remove(idea)
        guard let place = spot(of: idea, in: id) else { return }
        factories[place.factory].ideas[place.idea].plan = lines
        factories[place.factory].ideas[place.idea].plannedAt = Date()
        factories[place.factory].ideas[place.idea].stepSentAt = nil         // a new plan has a new first step
        trace?("plan of \(lines.count) lines: " + lines.joined(separator: " / "))
        save()
    }

    private func planFailed(_ error: Error, for idea: UUID) {
        planJobs[idea] = nil
        planning.remove(idea)
        let message: String
        switch error {
        case ClaudeError.http(let status, let type, let detail, _):
            switch status {
            case 401:
                halt = .badKey
                showKeyEditor = true
                message = "API 키가 올바르지 않아요. 키를 다시 넣어 주세요."
            case 402:
                halt = .billing
                message = "API 크레딧이 부족해요. Console에서 충전한 뒤 다시 눌러 주세요."
            case 403:
                message = "이 키로는 이 공장의 모델을 쓸 수 없어요. 공장 설정에서 다른 모델을 골라 보세요."
            case 429:
                message = "요청이 너무 잦아요. 잠시 뒤 다시 눌러 주세요."
            case 400, 404, 413:
                message = "요청이 거절됐어요 (\(type.isEmpty ? String(status) : type)): \(String(detail.prefix(140)))"
            default:
                message = status == 529 ? "Claude가 지금 붐벼요. 잠시 뒤 다시 눌러 주세요." : "서버 오류(\(status))가 났어요. 잠시 뒤 다시 눌러 주세요."
            }
        case ClaudeError.stream(let type, _):
            message = type == "overloaded_error" ? "Claude가 지금 붐벼요. 잠시 뒤 다시 눌러 주세요." : "답이 오다가 끊겼어요. 다시 눌러 주세요."
        case ClaudeError.refusal:
            message = "Claude가 이 아이디어의 계획은 쓰지 않았어요."
        case ClaudeError.empty:
            message = "답이 비어서 왔어요. 다시 눌러 주세요."
        case is URLError:
            message = "네트워크에 연결하지 못했어요. 잠시 뒤 다시 눌러 주세요."
        default:
            message = "알 수 없는 문제가 생겼어요. 다시 눌러 주세요."
        }
        planErrors[idea] = message
        trace?("plan failed: \(message)")
    }

    func clearPlan(for idea: UUID, in id: UUID) {
        guard let place = spot(of: idea, in: id), factories[place.factory].ideas[place.idea].plan != nil else { return }
        factories[place.factory].ideas[place.idea].plan = nil
        factories[place.factory].ideas[place.idea].plannedAt = nil
        factories[place.factory].ideas[place.idea].stepSentAt = nil
        planErrors[idea] = nil
        save()
    }

    /// The idea itself goes on the checklist, as a "someday" task: something to build one day.
    func sendToChecklist(_ idea: UUID, in id: UUID) {
        guard let place = spot(of: idea, in: id), let add = addToChecklist else { return }
        let item = factories[place.factory].ideas[place.idea]            // read first: one access to the list at a time
        guard item.verdict == .approved else { return }
        add(item.text, true)
        factories[place.factory].ideas[place.idea].sentAt = Date()
        trace?("idea #\(item.number) → checklist (someday)")
        save()
    }

    /// The plan's first step goes on today's list.
    func sendFirstStep(_ idea: UUID, in id: UUID) {
        guard let place = spot(of: idea, in: id), let add = addToChecklist else { return }
        let item = factories[place.factory].ideas[place.idea]
        guard item.verdict == .approved, let step = item.firstStep else { return }
        add(step, false)
        factories[place.factory].ideas[place.idea].stepSentAt = Date()
        trace?("first step of #\(item.number) → checklist (today)")
        save()
    }

    // MARK: The loop

    /// Called once the menu bar is ready.
    func start() {
        guard !started else { return }
        started = true
        guard Self.live else { return }
        let workspace = NSWorkspace.shared.notificationCenter
        watch(workspace, NSWorkspace.screensDidSleepNotification) { $0.displaysAsleep = true }
        watch(workspace, NSWorkspace.screensDidWakeNotification) { $0.displaysAsleep = false; $0.nudge() }
        watch(workspace, NSWorkspace.didWakeNotification) { $0.nudge() }
        watch(DistributedNotificationCenter.default(), Notification.Name("com.apple.screenIsUnlocked")) { $0.nudge() }
        schedule()
    }

    func shutdown() {
        timer?.invalidate()
        timer = nil
        job?.cancel()
        job = nil
        for job in planJobs.values { job.cancel() }
        planJobs = [:]
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
        flush()
    }

    private func watch(_ center: NotificationCenter, _ name: Notification.Name, _ body: @escaping (IdeaFactoryCenter) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { body(self) } }
        }
        observers.append((center, token))
    }

    /// Someone is back: do not wait for the slow re-check.
    private func nudge() {
        guard rest != nil else { return }
        timer?.invalidate()
        wake(after: 2, tolerance: 1)
    }

    private func setPhase(_ next: Phase) { if phase != next { phase = next } }
    private func setRest(_ next: Rest?) { if rest != next { rest = next } }

    private func wake(after delay: TimeInterval, tolerance: TimeInterval) {
        let next = Timer(timeInterval: max(0.2, delay), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        next.tolerance = tolerance
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }

    /// Factories whose time is up switch themselves off.
    private func expire() {
        let now = Date()
        var changed = false
        for index in factories.indices {
            guard let run = factories[index].run, phase.factory != factories[index].id else { continue }
            if let until = run.until, until <= now { factories[index].run = nil; changed = true }
            if let left = run.remaining, left <= 0 { factories[index].run = nil; changed = true }
        }
        if changed { save() }
    }

    /// One timer for whatever comes first: a factory's next idea, or the end of a factory's run.
    private func schedule() {
        timer?.invalidate()
        timer = nil
        expire()
        guard started, Self.live, phase == .idle else { return }
        let running = factories.compactMap(\.run)
        guard !running.isEmpty else { return setRest(nil) }
        var next = running.compactMap(\.until).min()
        if hasKey, halt == nil, let due = running.map(\.nextAt).min() { next = min(next ?? due, due) }
        guard let next else { return }
        let delay = max(0.5, next.timeIntervalSinceNow)
        wake(after: delay, tolerance: min(30, delay * 0.1))
    }

    private func restReason() -> Rest? {
        if displaysAsleep || StatusTicker.screenIsLocked { return .screenOff }
        if restsWhenAway, let any = CGEventType(rawValue: ~0),
           CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: any) > Self.awayAfter { return .away }
        return nil
    }

    private func tick() {
        timer = nil
        expire()
        guard phase == .idle, hasKey, halt == nil else { return schedule() }
        let now = Date()
        guard let due = factories.filter({ ($0.run?.nextAt ?? .distantFuture) <= now.addingTimeInterval(0.5) })
            .min(by: { $0.run!.nextAt < $1.run!.nextAt }) else { return schedule() }
        if let reason = restReason() {
            // Nobody is there to see an idea: none is made (or paid for). Look again in a while.
            if rest != reason { trace?("rest \(reason)") }
            setRest(reason)
            return wake(after: 30, tolerance: 10)
        }
        setRest(nil)
        produce(due.id)
    }

    private func produce(_ id: UUID) {
        guard let factory = factory(id) else { return schedule() }
        let began = Date(), key = apiKey
        setPhase(.thinking(id, since: began))
        trace?("ask #\(factory.nextNumber) of \(factory.name) · \(factory.model) · \(factory.depth.rawValue)")
        job = Task { [weak self] in
            do {
                var avoid: (text: String, number: Int)?
                var found: String?
                for attempt in 0..<2 {
                    guard let self, let current = self.factory(id) else { return }
                    let request = ClaudeAPI.Request(apiKey: key, model: current.model, effort: current.depth.rawValue,
                                                    system: IdeaPrompt.system, user: IdeaPrompt.user(for: current, avoid: avoid),
                                                    fallbacks: current.claudeModel.takesFallbacks)
                    let reply = try await ClaudeAPI.send(request)
                    self.charge(id, reply)
                    let text = IdeaPrompt.clean(reply.text)
                    guard !text.isEmpty else { throw ClaudeError.empty(stopReason: reply.stopReason) }
                    guard let twin = IdeaPrompt.twin(of: text, in: self.factory(id)?.ideas ?? []) else {
                        found = text
                        break
                    }
                    self.trace?("repeat of #\(twin.number): \(text)")
                    avoid = (text, twin.number)
                    if attempt == 1 { throw IdeaFailure.repeated }
                }
                guard let found else { return }
                let left = Self.minimumThink - Date().timeIntervalSince(began)
                if left > 0 { try await Task.sleep(nanoseconds: UInt64(left * 1_000_000_000)) }
                try Task.checkCancellation()
                self?.arrived(found, for: id, began: began)
            } catch {
                if Task.isCancelled { return }
                self?.failed(error, for: id)
            }
        }
    }

    private func charge(_ id: UUID, _ reply: ClaudeReply) {
        guard let index = index(of: id) else { return }
        let price = factories[index].claudeModel.price
        factories[index].usage.requests += 1
        factories[index].usage.input += reply.inputTokens
        factories[index].usage.output += reply.outputTokens
        factories[index].usage.dollars += (Double(reply.inputTokens) * price.input + Double(reply.outputTokens) * price.output) / 1_000_000
        trace?("reply in \(reply.inputTokens) out \(reply.outputTokens) tokens · stop \(reply.stopReason ?? "-") · \(reply.model ?? "-")")
        save()
    }

    private func arrived(_ text: String, for id: UUID, began: Date) {
        job = nil
        guard let index = index(of: id), factories[index].isRunning else {
            setPhase(.idle)
            return schedule()
        }
        let idea = Idea(number: factories[index].nextNumber, text: text, createdAt: Date(), thinkSeconds: Date().timeIntervalSince(began))
        factories[index].ideas.append(idea)
        factories[index].nextNumber += 1
        factories[index].lastError = nil
        if let left = factories[index].run?.remaining { factories[index].run?.remaining = left - 1 }
        failures[id] = 0
        trace?(String(format: "idea #%d after %.1fs: %@", idea.number, idea.thinkSeconds, text))
        save()
        setPhase(.waiting(id))
        offer(idea.id, in: id, attempt: 0)
    }

    /// Rings and shows the idea, or — while the bubble is open, a timer is counting in the menu bar or
    /// another line is up — tries again a little later. After about five minutes it stays unjudged in the archive.
    private func offer(_ idea: UUID, in id: UUID, attempt: Int) {
        timer = nil
        guard let factory = factory(id), factory.isRunning,
              let item = factory.ideas.first(where: { $0.id == idea }), item.verdict == .pending else { return endRound(id) }
        // With several factories on, the line says which one is speaking.
        let line = factories.filter(\.isRunning).count > 1 ? "\(factory.name) · \(item.text)" : item.text
        let shown = present?(line, holdSeconds > 0 ? holdSeconds : nil) { [weak self] answer in
            self?.answered(answer, idea: idea, in: id)
        } ?? false
        if shown {
            trace?("show #\(item.number)\(chimeOn ? " + chime" : "")")
            setPhase(.showing(id))
            if chimeOn { IdeaChime.play() }
            return
        }
        guard attempt < 16 else {
            trace?("gave up showing #\(item.number)")
            return endRound(id)
        }
        let delay = min(30, 3 * pow(1.5, Double(attempt)))
        let next = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.offer(idea, in: id, attempt: attempt + 1) }
        }
        next.tolerance = delay * 0.2
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }

    private func answered(_ answer: TickerAnswer, idea: UUID, in id: UUID) {
        trace?("answer \(answer.rawValue)")
        if let index = index(of: id), let spot = factories[index].ideas.firstIndex(where: { $0.id == idea }) {
            switch answer {
            case .approve, .reject:
                factories[index].ideas[spot].verdict = answer == .approve ? .approved : .rejected
                factories[index].ideas[spot].judgedAt = Date()
            case .opened:
                focus = id
                reveal?()
            case .timedOut, .cancelled:
                break                                   // stays in the archive, unjudged
            }
        }
        endRound(id)
    }

    /// The round is over: rest for the factory's pace, then the next one.
    private func endRound(_ id: UUID) {
        setPhase(.idle)
        if let index = index(of: id), factories[index].run != nil {
            let next = Date().addingTimeInterval(factories[index].pace)     // read first: one access to the list at a time
            factories[index].run?.nextAt = next
        }
        save()
        schedule()
    }

    private func failed(_ error: Error, for id: UUID) {
        job = nil
        setPhase(.idle)
        let count = (failures[id] ?? 0) + 1
        failures[id] = count
        let backoff = min(900, 30 * pow(2, Double(count - 1)))
        var message: String
        var wait = backoff
        var stops = false
        switch error {
        case ClaudeError.http(let status, let type, let detail, let retryAfter):
            switch status {
            case 401:
                halt = .badKey
                showKeyEditor = true
                message = "API 키가 올바르지 않아요. 키를 다시 넣어 주세요."
            case 402:
                halt = .billing
                message = "API 크레딧이 부족해요. Console에서 충전한 뒤 \"다시 시도\"를 눌러 주세요."
            case 403:
                stops = true
                message = "이 키로는 이 모델을 쓸 수 없어요. 다른 모델을 골라 보세요."
            case 429:
                wait = max(backoff, retryAfter ?? 0)
                message = "요청이 너무 잦아 잠시 쉬어요."
            case 400, 404, 413:
                stops = true
                message = "요청이 거절됐어요 (\(type.isEmpty ? String(status) : type)): \(String(detail.prefix(140)))"
            default:
                wait = max(backoff, retryAfter ?? 0)
                message = status == 529 ? "Claude가 지금 붐벼요. 잠시 뒤 다시 해 볼게요." : "서버 오류(\(status))가 났어요. 잠시 뒤 다시 해 볼게요."
            }
        case ClaudeError.stream(let type, _):
            message = type == "overloaded_error" ? "Claude가 지금 붐벼요. 잠시 뒤 다시 해 볼게요." : "답이 오다가 끊겼어요. 잠시 뒤 다시 해 볼게요."
        case ClaudeError.refusal:
            message = "이 주제로는 Claude가 답을 거절했어요."
            stops = count >= 3
        case ClaudeError.empty:
            message = "답이 비어서 왔어요. 다시 해 볼게요."
        case IdeaFailure.repeated:
            message = "이미 있는 아이디어와 겹치는 답이 두 번 나와서 버렸어요. 다음 차례에 다시 찾아요."
            wait = max(30, factory(id)?.pace ?? 30)
        case is URLError:
            message = "네트워크에 연결하지 못했어요. 잠시 뒤 다시 해 볼게요."
        default:
            message = "알 수 없는 문제가 생겼어요. 잠시 뒤 다시 해 볼게요."
        }
        if count >= 6, halt == nil { stops = true }
        trace?("failed (\(count)): \(message)")
        if let index = index(of: id) {
            if stops {
                factories[index].run = nil
                message += " 공장을 멈췄어요."
            } else if factories[index].run != nil {
                factories[index].run?.nextAt = Date().addingTimeInterval(wait)
            }
            factories[index].lastError = message
        }
        save()
        schedule()
    }

    // MARK: Keeping

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let saved = try? decoder.decode(Saved.self, from: data) else { return }
        factories = saved.factories
        // A factory that was on when ATFM quit goes on from where it was — not in the first seconds after launch.
        let now = Date()
        for index in factories.indices {
            guard let run = factories[index].run else { continue }
            if let until = run.until, until <= now {
                factories[index].run = nil
            } else {
                factories[index].run?.nextAt = max(run.nextAt, now.addingTimeInterval(15))
            }
        }
    }

    nonisolated private static func write(_ saved: Saved, to url: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(saved) else { return }
        try? data.write(to: url, options: .atomic)
    }

    private func save() {
        saveTask?.cancel()
        let saved = Saved(factories: factories), url = fileURL
        saveTask = Task.detached(priority: .utility) {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            Self.write(saved, to: url)
        }
    }

    func flush() {
        guard saveTask != nil else { return }
        saveTask?.cancel()
        saveTask = nil
        Self.write(Saved(factories: factories), to: fileURL)
    }

    // MARK: Sample data (screenshots)

    private static func sample() -> [IdeaFactory] {
        let now = Date()
        var coding = IdeaFactory(name: "코딩", keywords: "맥 앱, 자동화, 학생이 쓸 만한 것", createdAt: now.addingTimeInterval(-86400))
        let lines: [(String, IdeaVerdict)] = [
            ("시험 범위를 넣으면 하루치로 쪼개 주는 달력", .approved), ("스크린샷 속 글자만 바로 번역", .approved),
            ("터미널 명령어 사전", .rejected), ("복사한 색상 코드를 모아 두는 팔레트", .approved),
            ("할 일을 미루면 벌점이 쌓이는 타이머", .rejected), ("폴더가 지저분해지면 알려 주는 정리 알림", .approved),
            ("타자 속도 대결", .pending), ("수업 녹음을 문단별 요약으로", .approved), ("창 배치를 과목별로 기억하기", .pending),
        ]
        for (offset, line) in lines.enumerated() {
            coding.ideas.append(Idea(number: offset + 1, text: line.0, createdAt: now.addingTimeInterval(Double(offset - lines.count) * 300),
                                     verdict: line.1, thinkSeconds: 24))
        }
        coding.ideas[3].plan = ["⌘C로 복사한 #RRGGBB가 자동으로 쌓이는 메뉴 막대 목록", "클립보드 변화를 지켜보다 정규식으로 색상 코드만 골라 저장",
                                "색상 코드를 찾아내는 정규식을 플레이그라운드에서 다섯 개 예시로 시험"]
        coding.ideas[3].plannedAt = now.addingTimeInterval(-600)
        coding.ideas[1].sentAt = now.addingTimeInterval(-1200)
        coding.nextNumber = lines.count + 1
        coding.run = FactoryRun(startedAt: now.addingTimeInterval(-2700), until: now.addingTimeInterval(8100), remaining: nil, nextAt: now.addingTimeInterval(180))
        coding.usage = TokenUsage(input: 9_840, output: 21_300, requests: 9, dollars: 0.47)
        var video = IdeaFactory(name: "영상 주제", keywords: "유튜브 쇼츠, 과학 실험", createdAt: now.addingTimeInterval(-172800),
                                model: ClaudeModel.haiku.rawValue, depth: .low, pace: 900)
        video.ideas = [Idea(number: 1, text: "얼음으로 불 붙이기", createdAt: now.addingTimeInterval(-90000), verdict: .approved, thinkSeconds: 21),
                       Idea(number: 2, text: "콜라로 녹 지우기 타임랩스", createdAt: now.addingTimeInterval(-89000), verdict: .rejected, thinkSeconds: 20)]
        video.nextNumber = 3
        video.usage = TokenUsage(input: 1_200, output: 3_100, requests: 2, dollars: 0.002)
        return [coding, video]
    }
}
