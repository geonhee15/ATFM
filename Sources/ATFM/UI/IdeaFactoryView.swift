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
            if !center.hasKey || center.showKeyEditor { keyCard }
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
                if center.hasKey {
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
                    Text("API 키를 넣으면 그때부터 가동돼요.")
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
            parts.append("API 키를 기다리는 중")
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
                                judge: { center.judge(idea.id, in: factory.id, $0) },
                                copy: { center.copyToPasteboard?(idea.text) })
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

/// One line of the archive: its number, the idea, and ✓ / ✗.
private struct IdeaRow: View {
    let idea: Idea
    let judge: (IdeaVerdict) -> Void
    let copy: () -> Void
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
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
            mark(.approved, symbol: "checkmark", tint: .green, help: "승인")
            mark(.rejected, symbol: "xmark", tint: .red, help: "거절")
        }
        .padding(.vertical, 5)
        .padding(.horizontal, 4)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Theme.hoverFill(scheme) : Color.clear))
        .onHover { hovering = $0 }
        .contextMenu {
            Button("복사", action: copy)
            if idea.verdict != .pending { Button("평가 지우기") { judge(idea.verdict) } }
        }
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
