import SwiftUI

/// The 아이디어 공장 tab: throw a few keywords in at the bottom, name the factory, switch it on — and look
/// through what it has made, all of it or only what was approved.
struct IdeaFactoryView: View {
    @Bindable var center: IdeaFactoryCenter
    @State private var keyDraft = ""
    @State private var input = ""
    @State private var draft: Draft?
    @State private var opened: UUID?
    @State private var filter = Filter.all
    @State private var shownRows = IdeaFactoryView.pageSize
    @State private var confirmDelete: UUID?
    /// The factory whose name and keywords are being changed.
    @State private var editing: UUID?
    @State private var copied: UUID?
    /// "키우기": the approved ideas whose plan area is open under their line.
    @State private var openPlans: Set<UUID> = []
    @FocusState private var inputFocused: Bool
    @FocusState private var nameFocused: Bool
    @Environment(\.colorScheme) private var scheme

    static let pageSize = 60

    struct Draft {
        var name: String
        var keywords: String
        var model = ClaudeModel.standard
        var depth = ThinkDepth.medium
        var pace = IdeaFactory.standardPace
        var length = RunLength.hours(3)
    }

    enum Filter: String, CaseIterable {
        case all = "전체", approved = "승인", rejected = "거절", pending = "미평가"

        func takes(_ idea: Idea) -> Bool {
            switch self {
            case .all: return true
            case .approved: return idea.verdict == .approved
            case .rejected: return idea.verdict == .rejected
            case .pending: return idea.verdict == .pending
            }
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            header
            // "No key" only once the keychain has said so: while it is still being read (macOS may be asking the
            // user), or was not handed over, the card says that instead of asking for a key.
            if center.showKeyEditor || (!center.hasKey && center.keyStatus == .known) { keyCard } else if !center.hasKey { keyWaitCard }
            if let halt = center.halt { haltBar(halt) }
            ScrollView {
                VStack(spacing: 10) {
                    if draft != nil { draftCard }
                    if center.factories.isEmpty, draft == nil { emptyState }
                    ForEach(center.factories) { factory in
                        factoryCard(factory)
                    }
                }
                .padding(.bottom, 2)
            }
            .scrollIndicators(.never)
            inputBar
        }
        .padding(.horizontal, 20)
        .defaultFocus($inputFocused, true)
        .onAppear {
            // The cursor starts in the keyword box, not in an open factory's name field where a stray key would rename it.
            inputFocused = true
            takeFocus()
            if draft == nil, let words = ProcessInfo.processInfo.environment["ATFM_DEBUG_IDEAS_DRAFT"] {    // screenshots
                draft = Draft(name: IdeaFactory.suggestedName(for: words), keywords: words)
            }
            // Screenshots of "키우기": "open:4,ask:1,wait:2,error:6" opens the plan area of those ideas of the first factory.
            if let words = ProcessInfo.processInfo.environment["ATFM_DEBUG_IDEAS_PLAN"], let first = center.factories.first {
                let numbers = Set(words.split(separator: ",").compactMap { $0.split(separator: ":").last.flatMap { Int($0) } })
                openPlans = Set(first.ideas.filter { numbers.contains($0.number) }.map(\.id))
            }
        }
        .onChange(of: center.focus) { takeFocus() }
    }

    /// The words of an idea in the menu bar were clicked: open that factory's archive.
    private func takeFocus() {
        guard let id = center.focus else { return }
        open(id)
        center.focus = nil
    }

    private func open(_ id: UUID?) {
        opened = id
        filter = .all
        shownRows = Self.pageSize
        confirmDelete = nil
        editing = nil
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Text("아이디어 공장")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
            let running = center.factories.filter(\.isRunning).count
            if running > 0 {
                Text("가동 중 \(running)")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Theme.accent.opacity(0.14)))
            }
            Spacer()
            Menu {
                Toggle("아이디어가 나오면 알림음", isOn: $center.chimeOn)
                Button { IdeaChime.play() } label: { Label("알림음 들어 보기", systemImage: "bell") }
                Divider()
                Picker("메뉴 막대에 머무는 시간", selection: $center.holdSeconds) {
                    ForEach(IdeaFactoryCenter.holds, id: \.seconds) { hold in
                        Text(hold.title).tag(hold.seconds)
                    }
                }
                Toggle("자리에 없으면 쉬기 (10분 넘게 손대지 않으면)", isOn: $center.restsWhenAway)
                Divider()
                Button { center.showKeyEditor = true } label: { Label("Claude API 키 변경…", systemImage: "key") }
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, 2)
    }

    // MARK: Key

    private var keyCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: "key.fill").foregroundStyle(Theme.accent)
                Text("Claude API 키").font(.system(size: 13, weight: .semibold))
                Spacer()
                if center.hasKey || center.keyStatus != .known {
                    Button("닫기") { center.showKeyEditor = false }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.accent)
                }
            }
            SecureField(center.hasKey ? "새 키를 입력하면 교체됩니다" : "sk-ant-… 로 시작하는 키", text: $keyDraft)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .onSubmit(saveKey)
            HStack {
                Button("키 발급받기") {
                    NSWorkspace.shared.open(URL(string: "https://platform.claude.com/keys/api-keys")!)
                }
                .buttonStyle(.link)
                .font(.system(size: 11))
                Spacer()
                Button("저장", action: saveKey)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            if let note = center.keyNote {
                Text(note)
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("키는 이 Mac의 키체인에만 저장되고 Anthropic 외의 곳으로 보내지 않아요. API 사용료는 Claude 구독과 따로, Console 계정에 청구돼요.")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .card()
    }

    /// The key is in the keychain (or may be), but not here: still being read, or not handed over.
    private var keyWaitCard: some View {
        let reading = center.keyStatus == .reading
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "key.fill").foregroundStyle(Theme.accent)
                Text(reading ? "키체인에서 Claude API 키를 읽는 중이에요" : "키체인이 Claude API 키를 내주지 않았어요").font(.system(size: 13, weight: .semibold))
                Spacer()
                if reading { ProgressView().controlSize(.small) }
            }
            Text(reading
                 ? "macOS가 키체인 창으로 묻고 있다면 거기에 답해 주세요. \"항상 허용\"을 고르면 지금 설치된 ATFM은 다시 묻지 않아요. 그동안 다른 기능은 그대로 쓸 수 있어요."
                 : "키체인 창에서 거부했거나 창을 닫으면 이렇게 돼요. 다시 읽으면 macOS가 한 번 더 물어요.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                if !reading {
                    Button("다시 읽기") { center.readKey() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
                Button("새 키 넣기") { center.showKeyEditor = true }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
                Spacer()
            }
        }
        .padding(12)
        .card()
    }

    /// Why nothing that needs the key happens, in a few words.
    private var keyWait: String {
        switch center.keyStatus {
        case .reading: return "키체인에서 키를 읽는 중"
        case .refused: return "키체인이 키를 내주지 않음"
        case .known: return "API 키를 기다리는 중"
        }
    }

    private func saveKey() {
        center.saveAPIKey(keyDraft)
        keyDraft = ""
    }

    private func haltBar(_ halt: IdeaFactoryCenter.Halt) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(halt == .badKey ? "API 키가 올바르지 않아 모든 공장이 기다리고 있어요." : "API 크레딧이 부족해 모든 공장이 기다리고 있어요.")
                .font(.system(size: 11))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if halt == .billing {
                Button("다시 시도") { center.resume() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(10)
        .card()
    }

    // MARK: Making a factory

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "lightbulb")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.tertiary)
            Text("아직 공장이 없어요")
                .font(.system(size: 13, weight: .semibold))
            Text("아래에 주제 키워드를 몇 개 던지면 공장이 만들어져요.\n가동해 두면 아이디어가 하나씩 메뉴 막대에 떠요.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
    }

    private var draftCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            // What was thrown in, as it would sit in a chat.
            HStack {
                Spacer(minLength: 40)
                Text(draft?.keywords ?? "")
                    .font(.system(size: 12))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.accent))
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 6) {
                    Image(systemName: "lightbulb.fill").foregroundStyle(Theme.accent)
                    Text("이 주제로 공장을 만들까요?").font(.system(size: 13, weight: .semibold))
                }
                field("이름") {
                    TextField("공장 이름", text: Binding(get: { draft?.name ?? "" }, set: { draft?.name = $0 }))
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .focused($nameFocused)
                }
                field("가동") {
                    lengthMenu(Binding(get: { draft?.length ?? .hours(3) }, set: { draft?.length = $0 }))
                }
                field("쉬는 시간") {
                    paceMenu(Binding(get: { draft?.pace ?? IdeaFactory.standardPace }, set: { draft?.pace = $0 }))
                }
                field("모델") {
                    modelMenu(Binding(get: { draft?.model ?? .standard }, set: { draft?.model = $0 }))
                }
                field("생각 깊이") {
                    depthMenu(Binding(get: { draft?.depth ?? .medium }, set: { draft?.depth = $0 }))
                }
                if !center.hasKey {
                    Text(center.keyStatus == .reading ? "키체인에서 키를 읽는 대로 가동돼요." : (center.keyStatus == .refused ? "키체인에서 키를 다시 읽거나 새 키를 넣으면 가동돼요." : "API 키를 넣으면 그때부터 가동돼요."))
                        .font(.system(size: 10))
                        .foregroundStyle(.orange)
                }
                HStack(spacing: 6) {
                    Button("취소") { draft = nil }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("만들기만") { make(starting: false) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    Button("만들고 가동") { make(starting: true) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
            }
            .padding(12)
            .card()
        }
    }

    private func make(starting: Bool) {
        guard let draft else { return }
        let id = center.create(name: draft.name, keywords: draft.keywords, model: draft.model, depth: draft.depth, pace: draft.pace)
        if starting { center.start(id, for: draft.length) }
        self.draft = nil
        open(id)
    }

    private func field<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 54, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
    }

    private func menuLabel(_ text: String) -> some View {
        HStack(spacing: 3) {
            Text(text).font(.system(size: 11, weight: .medium))
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .semibold))
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Capsule().fill(Theme.chipFill(scheme)))
        .contentShape(Capsule())
    }

    private func lengthMenu(_ selection: Binding<RunLength>) -> some View {
        Menu {
            lengthChoices { selection.wrappedValue = $0 }
        } label: { menuLabel(selection.wrappedValue.startTitle) }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }

    @ViewBuilder
    private func lengthChoices(_ pick: @escaping (RunLength) -> Void) -> some View {
        Section("시간으로") {
            ForEach(RunLength.byTime) { length in Button(length.startTitle) { pick(length) } }
        }
        Section("개수로") {
            ForEach(RunLength.byCount) { length in Button(length.startTitle) { pick(length) } }
        }
        Button(RunLength.untilOff.startTitle) { pick(.untilOff) }
    }

    private func paceMenu(_ selection: Binding<Double>) -> some View {
        Menu {
            Picker("아이디어 사이에 쉬는 시간", selection: selection) {
                ForEach(IdeaFactory.paces, id: \.seconds) { pace in Text(pace.title).tag(pace.seconds) }
            }
            .pickerStyle(.inline)
        } label: { menuLabel(IdeaFactory.paces.first { $0.seconds == selection.wrappedValue }?.title ?? "\(Int(selection.wrappedValue / 60))분") }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }

    private func modelMenu(_ selection: Binding<ClaudeModel>) -> some View {
        Menu {
            Picker("모델", selection: selection) {
                ForEach(ClaudeModel.allCases) { model in Text("\(model.title) — \(model.note)").tag(model) }
            }
            .pickerStyle(.inline)
        } label: { menuLabel(selection.wrappedValue.title) }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }

    private func depthMenu(_ selection: Binding<ThinkDepth>) -> some View {
        Menu {
            Picker("생각 깊이", selection: selection) {
                ForEach(ThinkDepth.allCases) { depth in Text(depth.title).tag(depth) }
            }
            .pickerStyle(.inline)
        } label: { menuLabel(selection.wrappedValue.title) }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    }

    // MARK: A factory

    private func factoryCard(_ factory: IdeaFactory) -> some View {
        let isOpen = opened == factory.id
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(factory.isRunning ? Color.green : Color.secondary.opacity(0.35))
                    .frame(width: 7, height: 7)
                Text(factory.name)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text("\(factory.ideas.count)개 · ✓ \(factory.count(.approved))")
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                if factory.isRunning {
                    Button("멈춤") { center.stop(factory.id) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                } else {
                    Menu {
                        lengthChoices { center.start(factory.id, for: $0) }
                    } label: {
                        Label("가동", systemImage: "play.fill").font(.system(size: 11, weight: .semibold))
                    }
                    .menuStyle(.button)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .fixedSize()
                }
                Button { open(isOpen ? nil : factory.id) } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isOpen ? "보관함 닫기" : "보관함 열기")
            }
            Text(factory.keywords)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(isOpen ? 4 : 1)
            statusLine(factory)
            if let error = factory.lastError {
                Text(error)
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if isOpen {
                Divider().opacity(0.5)
                settings(factory)
                Divider().opacity(0.5)
                archive(factory)
            }
        }
        .padding(12)
        .card()
    }

    private static func clock(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? date.formatted(date: .omitted, time: .shortened)
            : date.formatted(.dateTime.month().day().hour().minute())
    }

    @ViewBuilder
    private func statusLine(_ factory: IdeaFactory) -> some View {
        let font = Font.system(size: 11)
        if let run = factory.run {
            switch center.phase {
            case .thinking(factory.id, let since):
                TimelineView(.periodic(from: since, by: 1)) { context in
                    Label("생각하는 중… \(max(0, Int(context.date.timeIntervalSince(since))))초", systemImage: "ellipsis.bubble")
                        .font(font.monospacedDigit())
                        .foregroundStyle(Theme.accent)
                }
            case .waiting(factory.id):
                Label("아이디어가 나왔어요 · 메뉴 막대가 비기를 기다리는 중", systemImage: "hourglass").font(font).foregroundStyle(Theme.accent)
            case .showing(factory.id):
                Label("메뉴 막대에 아이디어가 떠 있어요", systemImage: "lightbulb.fill").font(font).foregroundStyle(Theme.accent)
            default:
                Text(runText(run)).font(font).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        } else {
            Text(factory.ideas.isEmpty ? "아직 가동한 적이 없어요" : "멈춰 있어요").font(font).foregroundStyle(.tertiary)
        }
    }

    private func runText(_ run: FactoryRun) -> String {
        var parts = ["가동 중"]
        if let until = run.until { parts.append("\(Self.clock(until))까지") }
        if let left = run.remaining { parts.append("\(left)개 남음") }
        if run.until == nil, run.remaining == nil { parts.append("끌 때까지") }
        if !center.hasKey {
            parts.append(keyWait)
        } else if center.halt != nil {
            parts.append("기다리는 중")
        } else if let rest = center.rest {
            parts.append(rest == .screenOff ? "화면이 꺼져 있어 쉬는 중" : "자리에 없어 쉬는 중")
        } else if center.phase == .idle {
            parts.append(run.nextAt.timeIntervalSinceNow < 20 ? "곧 다음 아이디어" : "다음 아이디어 \(Self.clock(run.nextAt))쯤")
        } else {
            parts.append("차례를 기다리는 중")
        }
        return parts.joined(separator: " · ")
    }

    private func settings(_ factory: IdeaFactory) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if editing == factory.id {
                field("이름") {
                    CommitField(text: factory.name, prompt: "공장 이름") { center.rename(factory.id, to: $0) }
                }
                field("키워드") {
                    CommitField(text: factory.keywords, prompt: "주제 키워드") { center.setKeywords(factory.id, to: $0) }
                }
            }
            field("쉬는 시간") {
                paceMenu(Binding(get: { factory.pace }, set: { center.setPace(factory.id, to: $0) }))
            }
            field("모델") {
                modelMenu(Binding(get: { factory.claudeModel }, set: { center.setModel(factory.id, to: $0) }))
                depthMenu(Binding(get: { factory.depth }, set: { center.setDepth(factory.id, to: $0) }))
            }
            HStack(spacing: 6) {
                Text(usageText(factory.usage))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.tertiary)
                Spacer()
                if confirmDelete == factory.id {
                    Text("보관함까지 지워져요").font(.system(size: 10)).foregroundStyle(.secondary)
                    Button("취소") { confirmDelete = nil }
                        .buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    Button("삭제") {
                        center.delete(factory.id)
                        confirmDelete = nil
                        opened = nil
                    }
                    .buttonStyle(.plain).font(.system(size: 11, weight: .semibold)).foregroundStyle(.red)
                } else {
                    Button { editing = editing == factory.id ? nil : factory.id } label: {
                        Image(systemName: editing == factory.id ? "checkmark" : "pencil")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                            .frame(width: 18, height: 18).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(editing == factory.id ? "고치기 끝" : "이름 · 키워드 고치기")
                    Button { confirmDelete = factory.id } label: {
                        Image(systemName: "trash").font(.system(size: 11)).foregroundStyle(.secondary)
                            .frame(width: 18, height: 18).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("공장 삭제")
                }
            }
        }
    }

    private func usageText(_ usage: TokenUsage) -> String {
        guard usage.requests > 0 else { return "아직 요청 없음" }
        let dollars = usage.dollars < 0.01 ? "$0.01 미만" : String(format: "약 $%.2f", usage.dollars)
        return "요청 \(usage.requests)회 · \(dollars) (정가 기준 추정)"
    }

    // MARK: The archive

    private func archive(_ factory: IdeaFactory) -> some View {
        let rows = factory.ideas.filter(filter.takes).reversed()
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                ForEach(Filter.allCases, id: \.self) { item in
                    let count = item == .all ? factory.ideas.count : factory.ideas.filter(item.takes).count
                    Button { filter = item; shownRows = Self.pageSize } label: {
                        Text("\(item.rawValue) \(count)")
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .foregroundStyle(filter == item ? Color.white : Color.primary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(filter == item ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.chipFill(scheme))))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
                if factory.count(.approved) > 0 {
                    Button {
                        center.copyToPasteboard?(center.approvedText(for: factory.id))
                        flash(factory.id)
                    } label: {
                        Image(systemName: copied == factory.id ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("승인한 아이디어를 모두 복사")
                }
            }
            if rows.isEmpty {
                Text(factory.ideas.isEmpty ? "가동하면 여기에 아이디어가 번호와 함께 쌓여요." : "여기에 해당하는 아이디어가 없어요.")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 6)
            } else {
                VStack(spacing: 0) {
                    ForEach(rows.prefix(shownRows)) { idea in
                        IdeaRow(idea: idea,
                                modelTitle: factory.claudeModel.title,
                                isPlanning: center.planning.contains(idea.id),
                                planError: center.planErrors[idea.id],
                                hasKey: center.hasKey,
                                keyStatus: center.keyStatus,
                                canPlan: center.canPlan,
                                planOpen: openPlans.contains(idea.id),
                                judge: { center.judge(idea.id, in: factory.id, $0) },
                                copy: { center.copyToPasteboard?(idea.text) },
                                act: { grow($0, idea, in: factory) })
                    }
                }
                if rows.count > shownRows {
                    Button("이전 아이디어 더 보기 (\(rows.count - shownRows)개)") { shownRows += Self.pageSize }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.accent)
                }
            }
        }
    }

    /// "키우기": what the buttons on an approved idea do.
    private func grow(_ action: IdeaRow.Action, _ idea: Idea, in factory: IdeaFactory) {
        switch action {
        case .togglePlan:
            if openPlans.contains(idea.id) { openPlans.remove(idea.id) } else { openPlans.insert(idea.id) }
        case .askPlan:
            openPlans.insert(idea.id)
            center.requestPlan(for: idea.id, in: factory.id)
        case .clearPlan:
            center.clearPlan(for: idea.id, in: factory.id)
            openPlans.remove(idea.id)
        case .copyPlan:
            center.copyToPasteboard?(IdeaPlan.text(for: idea))
        case .sendIdea:
            center.sendToChecklist(idea.id, in: factory.id)
        case .sendStep:
            center.sendFirstStep(idea.id, in: factory.id)
        }
    }

    private func flash(_ id: UUID) {
        copied = id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { if copied == id { copied = nil } }
    }

    // MARK: Throwing keywords in

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("주제 키워드를 던져 보세요 — 예: 맥 앱, 자동화, 학생", text: $input, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .lineLimit(1...4)
                .focused($inputFocused)
                .onSubmit(throwIn)
            Button(action: throwIn) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(input.isEmpty ? Color.secondary : Theme.accent)
            }
            .buttonStyle(.plain)
            .disabled(input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .help("이 키워드로 공장 만들기 (Return)")
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .card(radius: 12)
    }

    private func throwIn() {
        let words = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        draft = Draft(name: IdeaFactory.suggestedName(for: words), keywords: words)
        input = ""
        DispatchQueue.main.async { nameFocused = true }         // next: give the factory its name
    }
}

/// A small text field that keeps its own draft and hands it over on Return or when it loses the cursor.
private struct CommitField: View {
    let text: String
    let prompt: String
    let commit: (String) -> Void
    @State private var value = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(prompt, text: $value)
            .textFieldStyle(.roundedBorder)
            .controlSize(.small)
            .focused($focused)
            .onAppear { value = text }
            .onChange(of: text) { if !focused { value = text } }
            .onSubmit { commit(value) }
            .onChange(of: focused) { if !focused { commit(value) } }
    }
}

/// One line of the archive: its number, the idea, and ✓ / ✗. An approved idea can also be grown: sent to the
/// checklist, or given a three-line plan that opens under its line.
private struct IdeaRow: View {
    enum Action { case togglePlan, askPlan, clearPlan, copyPlan, sendIdea, sendStep }

    let idea: Idea
    /// The model a plan would be asked of (the factory's).
    let modelTitle: String
    let isPlanning: Bool
    let planError: String?
    let hasKey: Bool
    let keyStatus: KeyStatus
    let canPlan: Bool
    let planOpen: Bool
    let judge: (IdeaVerdict) -> Void
    let copy: () -> Void
    let act: (Action) -> Void
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme

    private var approved: Bool { idea.verdict == .approved }
    private var hasPlan: Bool { !(idea.plan ?? []).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text("#\(idea.number)")
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .frame(minWidth: 24, alignment: .trailing)
                Text(idea.text)
                    .font(.system(size: 12))
                    .foregroundStyle(idea.verdict == .rejected ? .secondary : .primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if approved {
                    tool("list.number", on: hasPlan || isPlanning,
                         help: planOpen ? "계획 접기" : hasPlan ? "세 줄 계획 보기" : isPlanning ? "계획을 쓰는 중" : "세 줄 계획 — 만들 것 · 방법 · 첫걸음") { act(.togglePlan) }
                    tool("checklist", on: idea.sentAt != nil,
                         help: idea.sentAt != nil ? "체크리스트의 \"언젠가\"에 보냈어요 (다시 보내려면 우클릭)" : "체크리스트의 \"언젠가\"로 보내기") {
                        if idea.sentAt == nil { act(.sendIdea) }
                    }
                }
                mark(.approved, symbol: "checkmark", tint: .green, help: "승인")
                mark(.rejected, symbol: "xmark", tint: .red, help: "거절")
            }
            if approved, planOpen {
                planArea
                    .padding(.leading, 31)
            }
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 4)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Theme.hoverFill(scheme) : Color.clear))
        .onHover { hovering = $0 }
        .contextMenu {
            Button("복사", action: copy)
            if approved {
                Divider()
                Button(idea.sentAt == nil ? "체크리스트로 보내기 (언젠가)" : "체크리스트로 다시 보내기 (언젠가)") { act(.sendIdea) }
                if hasPlan {
                    Button("계획 복사") { act(.copyPlan) }
                    Button("계획 다시 받기 (요청 1회)") { act(.askPlan) }
                        .disabled(!canPlan || isPlanning)
                    Button("계획 지우기") { act(.clearPlan) }
                        .disabled(isPlanning)
                }
                Divider()
            }
            if idea.verdict != .pending { Button("평가 지우기") { judge(idea.verdict) } }
        }
    }

    /// What is under an approved idea once its plan button was clicked: the question whether to ask (asking
    /// costs a request, so it is never done by the first click), the wait, or the three lines.
    @ViewBuilder private var planArea: some View {
        VStack(alignment: .leading, spacing: 6) {
            if isPlanning {
                HStack(spacing: 7) {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.75)
                        .frame(width: 14, height: 14)
                    note("Claude가 계획을 쓰는 중…")
                }
            } else if let plan = idea.plan, !plan.isEmpty {
                let labelled = plan.count == IdeaPlan.labels.count
                ForEach(Array(plan.enumerated()), id: \.offset) { index, line in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(labelled ? IdeaPlan.labels[index] : "\(index + 1)")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                            .frame(width: labelled ? 36 : 12, alignment: .leading)
                        Text(line)
                            .font(.system(size: 11))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if let planError { warning(planError) }
                HStack(spacing: 12) {
                    if idea.firstStep != nil {
                        if idea.stepSentAt == nil {
                            link("첫걸음을 오늘 할 일로", symbol: "arrow.turn.down.right") { act(.sendStep) }
                                .help("셋째 줄을 체크리스트의 오늘 목록에 추가")
                        } else {
                            Label("첫걸음을 오늘 할 일에 보냈어요", systemImage: "checkmark")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                    link("복사", symbol: "doc.on.doc") { act(.copyPlan) }
                        .help("아이디어와 세 줄을 함께 복사")
                }
                .padding(.top, 1)
            } else {
                if let planError { warning(planError) }
                if !hasKey {
                    note(keyStatus == .reading ? "키체인에서 API 키를 읽는 중이에요. 읽히면 Claude에게 세 줄 계획을 받을 수 있어요."
                         : (keyStatus == .refused ? "키체인이 API 키를 내주지 않았어요. 위에서 다시 읽으면 세 줄 계획을 받을 수 있어요." : "API 키를 넣으면 Claude에게 세 줄 계획을 받을 수 있어요."))
                } else if !canPlan {
                    note("테스트 실행에서는 요청을 보내지 않아요.")
                } else {
                    note("Claude에게 만들 것 · 방법 · 첫걸음 세 줄을 받아요. \(modelTitle)로 요청 한 번만큼 API 요금이 나가요.")
                    Button(planError == nil ? "계획 받기" : "다시 시도") { act(.askPlan) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.chipFill(scheme)))
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func warning(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5))
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func link(_ title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Theme.accent)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// A small round button of an approved idea's line; filled once what it stands for is there.
    private func tool(_ symbol: String, on: Bool, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(on ? Color.white : Color.secondary)
                .frame(width: 18, height: 18)
                .background(Circle().fill(on ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.chipFill(scheme))))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func mark(_ verdict: IdeaVerdict, symbol: String, tint: Color, help: String) -> some View {
        let on = idea.verdict == verdict
        return Button { judge(verdict) } label: {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(on ? Color.white : Color.secondary)
                .frame(width: 18, height: 18)
                .background(Circle().fill(on ? AnyShapeStyle(tint) : AnyShapeStyle(Theme.chipFill(scheme))))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(on ? "\(help) 취소" : help)
    }
}
