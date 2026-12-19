import AppKit
import Observation

/// One time the assistant is there for the user: from "도와줄게" to the last word. It holds what the card shows
/// and the conversation behind it; the center lends it the key, the memory and the rest of ATFM.
@MainActor
@Observable
final class AssistantSession {
    enum Stage: Equatable {
        case looking            // asked for: the screen is being read
        case offer              // "도와줄게" · 응 / 아니
        case guess              // "지금 상황 보니까 ___ 같은데 맞아?"
        case talk
    }

    struct Bubble: Identifiable {
        enum Role { case user, assistant, note }
        struct Piece: Identifiable { var id = UUID(); var name: String; var icon: String; var thumbnail: NSImage? }
        var id = UUID()
        var role: Role
        var text: String
        var pieces: [Piece] = []
        var sources: [WebSource] = []
    }

    /// Claude asks to take the mouse; nothing moves until the user presses "허락".
    struct Permission: Identifiable {
        var id = UUID()
        var task: String
        var plan: String
    }

    enum Verdict { case right, wrong, explained }

    private(set) var stage: Stage
    /// Whether the user called (and not Claude spoke up).
    let asked: Bool
    private(set) var offerID: UUID?
    private(set) var situation = ""
    /// "아니" was pressed without a word: the card asks what it is then.
    private(set) var wantsWords = false
    /// Why there is no picture of the screen, when there is none.
    private(set) var blind: Blind?
    enum Blind: Equatable { case notAllowed, secret, failed }

    private(set) var bubbles: [Bubble] = []
    private(set) var busy = false
    private(set) var activity = ""
    private(set) var problem: String?
    private(set) var permission: Permission?
    private(set) var controlling = false
    private(set) var model = AssistantModel.opus
    private(set) var dollars = 0.0

    var draft = ""
    private(set) var attachments: [AssistantAttachment] = []
    private(set) var loadingAttachments = 0
    private(set) var attachmentProblem: String?
    /// Goes up when the text field should take the keyboard.
    private(set) var focusRequests = 0

    /// Addresses in what is being typed: shown as chips, opened by Claude itself.
    var links: [String] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        var hosts: [String] = []
        for match in detector.matches(in: draft, range: NSRange(draft.startIndex..., in: draft)) {
            if let url = match.url, url.scheme?.hasPrefix("http") == true, let host = url.host, !hosts.contains(host) { hosts.append(host) }
        }
        return Array(hosts.prefix(3))
    }

    @ObservationIgnored private unowned let center: AssistantCenter
    @ObservationIgnored private var scene: ScreenScene?
    @ObservationIgnored private var picture: ScreenPicture?
    @ObservationIgnored private var pictureAt = Date.distantPast
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var messages: [[String: Any]] = []
    /// Set once, when the conversation starts: changing it midway would throw away the API's cache and the models' thinking.
    @ObservationIgnored private var system = ""
    @ObservationIgnored private var answerPermission: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var lastFlush = Date.distantPast
    @ObservationIgnored private var unshown = ""
    @ObservationIgnored private var paused = false

    static let mostTurns = 14
    static let pictureWidth: CGFloat = 1680

    /// The user pressed the shortcut.
    init(askedIn center: AssistantCenter) {
        self.center = center
        asked = true
        stage = .looking
    }

    /// Claude thinks help is wanted.
    init(offer: HelpOffer, look: ScreenLook, scene: ScreenScene, picture: ScreenPicture, in center: AssistantCenter) {
        self.center = center
        asked = false
        stage = .offer
        offerID = offer.id
        situation = look.situation
        model = look.helper
        self.scene = scene
        self.picture = picture
        pictureAt = Date()
    }

    // MARK: Reading the screen when asked

    func readScreen() {
        job = Task { [weak self] in
            guard let self else { return }
            let scene = ScreenEye.scene()
            self.scene = scene
            do {
                if ScreenEye.isTypingSecret { throw AssistantHands.Stop.secret }
                let picture = try await ScreenEye.look(width: Self.pictureWidth, hiding: self.center.hiddenIDs)
                self.picture = picture
                self.pictureAt = Date()
                let look = try await self.center.read(picture, scene: scene, trigger: .asked) { self.dollars += $0 }
                try Task.checkCancellation()
                self.situation = look.situation
                self.model = look.helper
            } catch {
                if Task.isCancelled { return }
                switch error {
                case ScreenEyeError.notAllowed: self.blind = .notAllowed
                case AssistantHands.Stop.secret: self.blind = .secret
                case is ScreenEyeError: self.blind = .failed
                default: self.problem = AssistantAPI.words(for: error)
                }
            }
            self.job = nil
            self.wantsWords = self.situation.isEmpty
            self.stage = .guess
            self.focusRequests += 1
            self.center.sessionMoved()
        }
    }

    // MARK: What the user does

    func acceptOffer() {
        guard stage == .offer else { return }
        center.answered(.yes, offerID)
        stage = .guess
        wantsWords = situation.isEmpty
        focusRequests += 1
        center.sessionMoved()
    }

    func declineOffer() {
        guard stage == .offer else { return }
        center.answered(.no, offerID)
        center.end(self)
    }

    func guessIsRight() {
        guard stage == .guess else { return }
        begin(.right)
    }

    func guessIsWrong() {
        guard stage == .guess else { return }
        if hasWords { return begin(.wrong) }
        wantsWords = true
        focusRequests += 1
    }

    var hasWords: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty }
    var canSend: Bool { hasWords && !busy && loadingAttachments == 0 && stage != .offer && stage != .looking }

    func send() {
        guard canSend else { return }
        if stage == .guess { return begin(wantsWords && !situation.isEmpty ? .wrong : .explained) }
        let words = takeWords()
        // An answer that broke off in the middle of a search cannot be followed by new words.
        if paused, messages.last?["role"] as? String == "assistant" { messages.removeLast() }
        paused = false
        messages.append(["role": "user", "content": words.blocks])
        bubbles.append(words.bubble)
        run()
    }

    /// A ready-made line from a button.
    func say(_ text: String) {
        guard stage == .talk, !busy else { return }
        draft = text
        send()
    }

    func retry() {
        guard stage == .talk, !busy, !messages.isEmpty else { return }
        run()
    }

    func stopAnswer() {
        job?.cancel()
        job = nil
        settlePermission(false)
        flush(force: true)
        busy = false
        activity = ""
        controlling = false
        if let last = bubbles.indices.last, bubbles[last].role == .assistant, bubbles[last].text.isEmpty { bubbles.remove(at: last) }
    }

    /// "응, 맞아", "아니" with an explanation, or just the explanation: the conversation starts.
    private func begin(_ verdict: Verdict) {
        let words = takeWords()
        let spoken = words.bubble.text
        stage = .talk
        problem = nil
        system = AssistantPrompt.helpSystem(memory: center.memory.prompt(whileLooking: false))
        bubbles = [Bubble(role: .note, text: situation.isEmpty ? "도움을 시작했어" : "\(verdict == .right ? "" : "처음 짐작: ")\(situation)")]
        if verdict != .right || !spoken.isEmpty || !words.bubble.pieces.isEmpty { bubbles.append(words.bubble) }
        center.sessionMoved()
        // What the Mac was playing in the last minute and a half, when the ear is on: "방금 뭐라고 했어?" needs it.
        let heard = center.heardReport(seconds: 90, limit: 1800)
        func open() {
            let text = AssistantPrompt.helpOpening(scene: scene, situation: situation, verdict: verdict, words: spoken,
                                                   asked: asked, now: Date(), hasPicture: picture != nil, heard: heard)
            messages = [["role": "user", "content": (picture.map { [$0.block] } ?? []) + [["type": "text", "text": text]] + words.attached]]
        }
        open()
        // A newer and sharper picture, when the one at hand is small or a little old — unless the user has moved on
        // to another app since: then the old one shows what this is about.
        guard blind == nil, !asked || Date().timeIntervalSince(pictureAt) > 20, ScreenEye.scene().bundleID == scene?.bundleID, !ScreenEye.isTypingSecret else { return run() }
        busy = true
        activity = "화면 보는 중"
        job = Task { [weak self] in
            guard let self else { return }
            let fresh = try? await ScreenEye.look(width: Self.pictureWidth, hiding: self.center.hiddenIDs)
            guard !Task.isCancelled else { return }
            if let fresh {
                self.picture = fresh
                open()
            }
            self.run()
        }
    }

    private func takeWords() -> (bubble: Bubble, blocks: [[String: Any]], attached: [[String: Any]]) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let attached = attachments.flatMap(\.blocks)
        let bubble = Bubble(role: .user, text: text, pieces: attachments.map { .init(name: $0.name, icon: $0.icon, thumbnail: $0.thumbnail) })
        draft = ""
        attachments = []
        attachmentProblem = nil
        return (bubble, attached + (text.isEmpty ? [] : [["type": "text", "text": text]]), attached)
    }

    // MARK: Attachments

    func attach(files: [URL]) {
        for url in files.prefix(8) {
            loadingAttachments += 1
            attachmentProblem = nil
            Task { [weak self] in
                let result: Result<AssistantAttachment, Error>
                do { result = .success(try await Task.detached(priority: .userInitiated) { try await AssistantAttachment.load(url) }.value) } catch { result = .failure(error) }
                guard let self else { return }
                self.loadingAttachments -= 1
                switch result {
                case .success(let attachment): self.attachments.append(attachment)
                case .failure(let error): self.attachmentProblem = (error as? AssistantAttachment.Problem)?.message ?? "\(url.lastPathComponent)을(를) 읽지 못했어."
                }
            }
        }
    }

    func attach(picture: CGImage, name: String) {
        do { attachments.append(try AssistantAttachment.picture(picture, name: name)) } catch { attachmentProblem = (error as? AssistantAttachment.Problem)?.message }
        focusRequests += 1
    }

    func complain(_ text: String) { attachmentProblem = text }

    func detach(_ id: UUID) { attachments.removeAll { $0.id == id } }

    // MARK: The conversation

    private func run() {
        busy = true
        problem = nil
        activity = "생각하는 중"
        unshown = ""
        brokeOff = false
        let bubble = Bubble(role: .assistant, text: "")
        bubbles.append(bubble)
        let place = bubble.id
        job = Task { [weak self] in
            do {
                try await self?.converse(into: place)
            } catch {
                if Task.isCancelled { return }
                self?.problem = AssistantAPI.words(for: error)
            }
            guard let self, !Task.isCancelled else { return }
            self.flush(force: true)
            self.busy = false
            self.activity = ""
            self.job = nil
            if let index = self.bubbles.firstIndex(where: { $0.id == place }), self.bubbles[index].text.isEmpty { self.bubbles.remove(at: index) }
            self.focusRequests += 1
        }
    }

    private func converse(into place: UUID) async throws {
        for _ in 0..<Self.mostTurns {
            let call = AssistantAPI.Call(apiKey: center.key(), model: model, effort: model.helpEffort, system: system, messages: messages,
                                         tools: AssistantPrompt.helpTools, maxTokens: 24000)
            center.trace?("help asks \(model.word) · \(messages.count) messages")
            let reply = try await AssistantAPI.send(call) { [weak self] in self?.show($0, in: place) }
            let cost = reply.usage.dollars(model)
            dollars += cost
            center.charge(cost, help: true)
            flush(force: true)
            if let index = bubbles.firstIndex(where: { $0.id == place }) {
                for source in reply.sources where !bubbles[index].sources.contains(where: { $0.uri == source.uri }) { bubbles[index].sources.append(source) }
            }
            let calls = reply.toolCalls
            // Cut off at the length limit: a half-finished call cannot stay in the conversation unanswered.
            if reply.stopReason == "max_tokens", !calls.isEmpty { throw ClaudeError.stream(type: "max_tokens", message: "") }
            let content = reply.replay
            guard !content.isEmpty else { throw ClaudeError.empty(stopReason: reply.stopReason) }
            if !calls.isEmpty {
                var results: [[String: Any]] = []
                for call in calls { results.append(await answer(call)) }
                // Stopped meanwhile: calls and results go in together or not at all.
                try Task.checkCancellation()
                messages.append(["role": "assistant", "content": content])
                messages.append(["role": "user", "content": results])
                activity = "생각하는 중"
                continue
            }
            messages.append(["role": "assistant", "content": content])
            paused = reply.stopReason == "pause_turn"
            if paused { continue }
            return
        }
        throw ClaudeError.stream(type: "too_many_turns", message: "")
    }

    /// Text goes into the bubble a dozen times a second at most, however fast it streams in.
    private func show(_ event: AssistantStream.Event, in place: UUID) {
        switch event {
        case .text(let piece):
            unshown += piece
            if activity != "" { activity = "" }
            flush(force: false)
        case .began(let kind, let name):
            if kind == "thinking", bubbles.last?.text.isEmpty == true { activity = "생각하는 중" }
            if kind == "server_tool_use" { activity = name == "web_fetch" ? "페이지 읽는 중" : "웹에서 찾는 중" }
            // Text that goes on after a tool starts on a line of its own.
            if kind == "text", let last = bubbles.last, last.role == .assistant, !(last.text + unshown).isEmpty, !(last.text + unshown).hasSuffix("\n"), brokeOff { unshown += "\n\n" }
            brokeOff = kind != "text"
        case .called(let name, let query):
            if name == "web_search", let query { activity = "찾는 중: \(String(query.prefix(40)))" }
            if name == "web_fetch", let query { activity = "읽는 중: \(URL(string: query)?.host ?? String(query.prefix(40)))" }
        }
    }
    @ObservationIgnored private var brokeOff = false

    private func flush(force: Bool) {
        guard !unshown.isEmpty, force || Date().timeIntervalSince(lastFlush) > 0.08 else { return }
        lastFlush = Date()
        guard let index = bubbles.lastIndex(where: { $0.role == .assistant }) else { unshown = ""; return }
        let piece = unshown
        unshown = ""
        bubbles[index].text += piece
    }

    // MARK: Claude's tools

    private func answer(_ call: AssistantMessage.ToolCall) async -> [String: Any] {
        var result: [String: Any] = ["type": "tool_result", "tool_use_id": call.id]
        func say(_ text: String) -> [String: Any] { result["content"] = text; return result }
        func refuse(_ text: String) -> [String: Any] { result["is_error"] = true; return say(text) }
        guard !call.broken else { return refuse("인자가 올바른 JSON이 아님. 다시 부를 것") }
        func text(_ key: String) -> String { (call.input[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        center.trace?("tool \(call.name)")
        switch call.name {
        case "look_at_screen":
            activity = "화면 보는 중"
            guard !ScreenEye.isTypingSecret else { return refuse("비밀번호 입력칸이 열려 있어서 화면을 찍지 않음") }
            do {
                let picture = try await ScreenEye.look(width: Self.pictureWidth, hiding: center.hiddenIDs)
                let scene = ScreenEye.scene()
                result["content"] = [picture.block, ["type": "text", "text": "앞에 있는 앱: \(scene.appName)\(scene.windowTitle.isEmpty ? "" : " · 창: \(scene.windowTitle)")"]] as [[String: Any]]
                return result
            } catch {
                return refuse("화면을 찍지 못함 (화면 기록 권한이 없을 수 있음). 사용자에게 말로 물어볼 것")
            }
        case "listen":
            activity = "들은 것 떠올리는 중"
            let seconds = (call.input["seconds"] as? NSNumber)?.doubleValue ?? 60
            guard center.isWatching, center.listens else { return say("들은 것이 없음: 상시 감시의 \"나오는 소리도 듣기\"가 꺼져 있음. 켜 두면 그때부터 들을 수 있다고 알려 줄 것") }
            return say(center.heardReport(seconds: seconds) ?? "지난 \(Int(min(max(seconds, 10), 300)))초 동안 들린 소리가 없음")
        case "search_notes":
            activity = "기억 찾아보는 중"
            return say(center.memory.search(text("query")))
        case "remember":
            guard let file = MemoryFile(rawValue: text("category")), !text("fact").isEmpty else { return refuse("category 또는 fact가 올바르지 않음") }
            center.memory.add(String(text("fact").prefix(300)), to: file)
            return say("기억함")
        case "switch_model":
            guard let next = AssistantModel(word: text("model")) else { return refuse("모르는 모델") }
            guard next != model else { return say("이미 \(next.title)임. 그대로 이어서 답할 것") }
            model = next
            return say("이제부터 \(next.title)가 이어받음. 이어서 답할 것")
        case "add_to_checklist":
            guard !text("text").isEmpty, let add = center.addToChecklist else { return refuse("넣을 내용이 없음") }
            add(text("text"), call.input["someday"] as? Bool ?? false)
            return say("체크리스트에 넣음")
        case "control_computer":
            return say(await control(task: text("task"), plan: text("plan")))
        default:
            return refuse("없는 도구")
        }
    }

    private func control(task: String, plan: String) async -> String {
        guard !task.isEmpty else { return "무엇을 할지 적혀 있지 않아서 시작하지 않음" }
        activity = ""
        let allowed = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            answerPermission = continuation
            permission = Permission(task: task, plan: plan.isEmpty ? task : plan)
        }
        guard allowed, !Task.isCancelled else { return "사용자가 허락하지 않음. 직접 하는 방법을 알려 줄 것" }
        guard AssistantHands.isAllowed else {
            center.needsAccessibility()
            return "손쉬운 사용 권한이 없어서 시작하지 못함. 사용자에게 시스템 설정 → 개인정보 보호 및 보안 → 손쉬운 사용에서 ATFM을 켜 달라고 할 것"
        }
        controlling = true
        center.controlChanged(true, "곧 시작해 · 마우스와 키보드에서 손을 떼 줘")
        defer {
            controlling = false
            center.controlChanged(false, "")
        }
        let hands = AssistantHands()
        hands.hidden = center.hiddenIDs
        hands.trace = center.trace
        hands.onStep = { [weak self] in self?.center.controlChanged(true, $0) }
        hands.onUsage = { [weak self] usage in
            guard let self else { return }
            let cost = usage.dollars(self.model)
            self.dollars += cost
            self.center.charge(cost, help: true)
        }
        do {
            try await Task.sleep(nanoseconds: AssistantHands.dry ? 100_000_000 : 2_200_000_000)
            return "한 일: " + (try await hands.run(task: task, apiKey: center.key(), model: model))
        } catch let stop as AssistantHands.Stop {
            return "중간에 멈춤: \(stop.words). 어디까지 됐는지는 look_at_screen으로 확인할 수 있음"
        } catch {
            return "중간에 멈춤: \(Task.isCancelled ? "사용자가 멈춤" : AssistantAPI.words(for: error))"
        }
    }

    func settlePermission(_ allowed: Bool) {
        permission = nil
        guard let answer = answerPermission else { return }
        answerPermission = nil
        answer.resume(returning: allowed)
    }

    // MARK: Debug

    /// A made-up state for pictures of the card (scratch data only).
    func debugShow(_ name: String) {
        guard AssistantCenter.scratch else { return }
        situation = "Xcode에서 서명 설정 오류 때문에 빌드가 안 되는 것"
        switch name {
        case "looking": stage = .looking
        case "offer": stage = .offer
        case "guess": stage = .guess
        case "words": stage = .guess; wantsWords = true
        case "blind": stage = .guess; situation = ""; wantsWords = true; blind = .notAllowed
        default:
            stage = .talk
            dollars = 0.034
            bubbles = [Bubble(role: .note, text: situation), Bubble(role: .user, text: "어제는 됐는데 오늘 갑자기 이래",
                                                                  pieces: [.init(name: "오류 화면.png", icon: "photo", thumbnail: nil)])]
            if name == "thinking" { busy = true; activity = "찾는 중: Xcode 서명 인증서 만료"; return }
            bubbles.append(Bubble(role: .assistant, text: "인증서가 하루 사이에 만료된 것 같아. 이렇게 하면 될 거야:\n\n1. **Signing & Capabilities** 탭을 열어\n2. `Team`을 None으로 바꿨다가 다시 골라\n3. 그래도 안 되면 터미널에 이걸 넣어 봐\n\n```\nsecurity find-identity -v -p codesigning\n```\n\n목록에 **CSSMERR_TP_CERT_EXPIRED**가 보이면 만료된 거야. 어때?",
                                  sources: [WebSource(title: "Apple Developer — Certificates", uri: "https://developer.apple.com/support/certificates/")]))
            if name == "permission" { permission = Permission(task: "", plan: "Xcode에서 Signing 탭을 열고 Team을 다시 고를게."); busy = true }
            if name == "problem" { problem = "네트워크에 연결하지 못했어. 잠시 뒤에 다시 해 줘." }
        }
    }

    // MARK: The end

    /// What is worth writing down about it, once it is over.
    func record(solved: Bool) -> (title: String, detail: String)? {
        guard stage == .talk, let answer = bubbles.last(where: { $0.role == .assistant && !$0.text.isEmpty }) else { return nil }
        let words = bubbles.filter { $0.role == .user && !$0.text.isEmpty }.map(\.text).joined(separator: " / ")
        var parts: [String] = []
        if !words.isEmpty { parts.append("사용자가 한 말: \(String(words.prefix(300)))") }
        parts.append("마지막 답: \(String(answer.text.prefix(500)))")
        parts.append(solved ? "결과: 해결됐다고 함" : "결과: 말없이 닫음")
        return ("도움 · \(situation.isEmpty ? String(words.prefix(40)) : situation)", parts.joined(separator: "\n"))
    }

    var appName: String { scene?.appName ?? "" }

    func close() {
        job?.cancel()
        job = nil
        settlePermission(false)
        busy = false
    }
}
