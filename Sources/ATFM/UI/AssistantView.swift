import SwiftUI

/// The ATFM Assistant tab: switch the watching on and off, see what it has noted and learnt, and keep an eye
/// on what it costs. The assistant itself speaks from its own card (`AssistantCardView`).
struct AssistantView: View {
    @Bindable var center: AssistantCenter
    let hotkeys: ToolHotkeys
    let openKey: () -> Void
    @State private var memory: [MemoryFile: String] = [:]
    @State private var showAllNotes = false
    @State private var confirmForget = false
    @State private var trusted = true
    @AppStorage(AssistantHands.Options.key) private var carefulHands = true
    @State private var canSee = true
    /// What is being typed into the box at the bottom, and where it would go if not guessed.
    @State private var telling = ProcessInfo.processInfo.environment["ATFM_DEBUG_ASSISTANT_TELLING"] ?? ""
    @State private var tellAs: ToldKind?
    @State private var showAllTold = false
    @State private var freshlyTold: Set<String> = []
    @State private var toldJump = 0
    /// The section of what is put away is open.
    @State private var showsArchive = ProcessInfo.processInfo.environment["ATFM_DEBUG_ASSISTANT_ARCHIVE_OPEN"] == "1"
    @FocusState private var tellFocused: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 10) {
            header
            ScrollViewReader { scroller in
            ScrollView {
                VStack(spacing: 10) {
                    if !center.hasKey { keyCard }
                    if !canSee { permissionCard("화면 기록 권한이 필요해요", "화면을 봐야 도와줄 수 있어요. 허용한 뒤 ATFM을 다시 실행해 주세요.", "Privacy_ScreenCapture") }
                    if let at = center.leftover { leftoverCard(at) }
                    liveCard
                    if !center.watchArchived { watchCard }
                    shortcutCard
                    handsCard
                    if center.lacksAccessibility { permissionCard("대신 조작하려면 손쉬운 사용 권한이 필요해요", "대신 해 달라고 부탁할 때만 써요.", "Privacy_Accessibility") }
                    if !center.watchArchived {
                        notesCard
                        learningCard
                    }
                    memoryCard
                    moneyCard
                    hiddenCard
                    toldCard.id("told")
                    if center.watchArchived {
                        archiveCard
                        if showsArchive {
                            // As it was left: to be looked at, not to be switched on from in here.
                            watchCard.disabled(true).opacity(0.55)
                            notesCard.opacity(0.75)
                            learningCard.opacity(0.75)
                        }
                    }
                }
                .padding(.bottom, 4)
            }
            .scrollIndicators(.never)
            .onChange(of: toldJump) { withAnimation(.snappy(duration: 0.25)) { scroller.scrollTo("told", anchor: .bottom) } }
            }
            composer
        }
        .padding(.horizontal, 20)
        .onAppear(perform: refresh)
        .onChange(of: center.memory.revision) { readMemory() }
    }

    private func refresh() {
        center.refreshPermissions()
        trusted = AssistantCenter.scratch || AXIsProcessTrusted()
        if !AssistantCenter.scratch { hotkeys.mediaKeys.refresh() }         // the permission may have been given since
        canSee = ScreenEye.isAllowed
        center.memory.readTold()                // the file may have been edited by hand
        readMemory()
        center.talk.checkVoice()
    }

    private func readMemory() { memory = Dictionary(uniqueKeysWithValues: MemoryFile.allCases.map { ($0, center.memory.read($0)) }) }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Text("ATFM Assistant").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
            if center.isWatching {
                Text("감시 중").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.accent)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(Theme.accent.opacity(0.14)))
            }
            Spacer()
            Menu {
                Button { openKey() } label: { Label("Claude API 키 변경…", systemImage: "key") }
                Button { NSWorkspace.shared.open(center.memory.prepareFolder()) } label: { Label("기억 폴더 열기", systemImage: "folder") }
                Divider()
                Button(role: .destructive) { confirmForget = true } label: { Label("기억과 학습 모두 지우기…", systemImage: "trash") }
            } label: {
                Image(systemName: "slider.horizontal.3").font(.system(size: 15, weight: .medium)).foregroundStyle(.secondary)
                    .frame(width: 26, height: 26).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        }
        .padding(.horizontal, 2)
    }

    /// No key here: it was never put in — or it is still being read from the keychain, or was not handed over.
    @ViewBuilder private var keyCard: some View {
        let status = center.keyStatus()
        VStack(alignment: .leading, spacing: 8) {
            switch status {
            case .reading:
                HStack {
                    Label("키체인에서 Claude API 키를 읽는 중이에요", systemImage: "key.fill").font(.system(size: 13, weight: .semibold))
                    Spacer()
                    ProgressView().controlSize(.small)
                }
                Text("macOS가 키체인 창으로 묻고 있다면 거기에 답해 주세요. 키가 읽히면 여기도 바로 켜져요.").font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .refused:
                Label("키체인이 Claude API 키를 내주지 않았어요", systemImage: "key.fill").font(.system(size: 13, weight: .semibold))
                Text("키체인 창에서 거부했거나 창을 닫으면 이렇게 돼요. 다시 읽으면 macOS가 한 번 더 물어요.").font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("다시 읽기") { center.rereadKey?() }.controlSize(.small)
                    Button("아이디어 공장에서 새 키 넣기", action: openKey).controlSize(.small)
                }
            case .known:
                Label("Claude API 키가 필요해요", systemImage: "key.fill").font(.system(size: 13, weight: .semibold))
                Text("아이디어 공장과 같은 키를 써요. 거기에 넣으면 여기서도 바로 돼요.").font(.system(size: 11)).foregroundStyle(.secondary)
                Button("아이디어 공장에서 키 넣기", action: openKey).controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .card()
    }

    private func permissionCard(_ title: String, _ detail: String, _ pane: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.shield").font(.system(size: 18)).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12, weight: .semibold))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button("설정 열기") {
                if pane == "Privacy_ScreenCapture" { CGRequestScreenCaptureAccess() }
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(url) }
            }
            .controlSize(.small)
        }
        .padding(12)
        .card()
    }

    // MARK: The live bar

    private var liveStatus: String {
        let talk = center.talk!
        if !center.hasKey {
            switch center.keyStatus() {
            case .reading: return "키체인에서 Claude API 키를 읽는 중이에요"
            case .refused: return "키체인이 Claude API 키를 내주지 않았어요"
            case .known: return "Claude API 키를 넣으면 쓸 수 있어요"
            }
        }
        switch talk.phase {
        case .asleep: return talk.stays ? "화면 맨 위의 작은 알약을 누르거나 ⌘F1로 깨워요" : "⌘F1로 깨워요"
        case .idle: return talk.mic == .on ? "깨어 있어요 — 말하면 들어요" : "깨어 있어요 — 바를 눌러 글로 써요"
        case .hearing: return "듣는 중"
        case .thinking: return "생각하는 중"
        case .working: return "대신 조작하는 중 — 마우스나 키보드를 건드리면 멈춰요"
        case .asking: return "허락을 기다리는 중"
        }
    }

    private var liveCard: some View {
        @Bindable var talk: LiveTalk = center.talk
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: talk.isAwake ? "waveform.circle.fill" : "waveform.circle").font(.system(size: 18, weight: .medium))
                    .foregroundStyle(talk.isAwake ? Theme.accent : Color.secondary).frame(width: 28)
                    .contentTransition(.symbolEffect(.replace))
                VStack(alignment: .leading, spacing: 2) {
                    Text("라이브").font(.system(size: 14, weight: .semibold))
                    Text(liveStatus).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Toggle("", isOn: Binding(get: { talk.isAwake }, set: { $0 ? talk.wake() : talk.sleep() }))
                    .toggleStyle(.switch).labelsHidden().disabled(!center.hasKey)
            }
            Divider().opacity(0.5)
            Toggle("평소에도 화면 맨 위에 띄워 두기 (자는 동안에는 아무것도 듣거나 보지 않아요)", isOn: $talk.stays).font(.system(size: 12)).toggleStyle(.checkbox)
            settingRow("⌘F1이 하는 일") {
                Picker("", selection: $center.shortcutIsLive) {
                    Text("라이브 바").tag(true)
                    Text("대화 카드").tag(false)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
            }
            settingRow("답하는 속도") {
                Picker("", selection: $talk.speed) { ForEach(LiveSpeed.allCases) { Text($0.title).tag($0) } }
                    .labelsHidden().fixedSize().controlSize(.small)
            }
            Text(talk.speed.detail).font(.system(size: 10.5)).foregroundStyle(.tertiary)
            settingRow("조작 속도") {
                Picker("", selection: $talk.pace) { ForEach(AssistantHands.Pace.allCases) { Text($0.title).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
            }
            Toggle("처음 누르기 전에 한 번 물어보기", isOn: $talk.asksFirst).font(.system(size: 12)).toggleStyle(.checkbox)
            Toggle("전용 커서로 일하기", isOn: $talk.ownCursor).font(.system(size: 12)).toggleStyle(.checkbox)
            Text(talk.ownCursor ? "내 마우스와 키보드는 그대로 두고, Claude가 자기 커서로 창 하나 안에서 일해요(누르기 · 끌기 · ⌘ 누른 채 누르기 · 입력 · 스크롤). 그 창을 덮거나 닫으면 멈춰요. 뒤에서 보낸 마우스 신호를 받지 않는 앱에서는 그때만 내 마우스를 빌려요."
                                : "Claude가 내 마우스와 키보드를 직접 움직여요. 손을 대면 멈춰요.")
                .font(.system(size: 10.5)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
            Divider().opacity(0.5)
            liveSpeedRows(talk)
            Divider().opacity(0.5)
            HStack(spacing: 8) {
                Image(systemName: talk.listens ? "mic.fill" : "mic.slash").font(.system(size: 13)).foregroundStyle(talk.listens ? Theme.accent : Color.secondary).frame(width: 18)
                VStack(alignment: .leading, spacing: 1) {
                    Text("깨어 있는 동안 말 듣기").font(.system(size: 12))
                    Text(talk.listens ? "\(center.earLanguage.title)로 받아 적어요. 언어는 아래 \"말을 받아 적기\" 옆에서 바꿔요." : "꺼 두면 바를 눌러 글로만 써요.")
                        .font(.system(size: 10.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                Toggle("", isOn: $talk.listens).toggleStyle(.switch).labelsHidden().controlSize(.small)
            }
            if talk.listens {
                settingRow("말이 끝났다고 보는 쉼") {
                    Picker("", selection: $talk.patience) { ForEach(VoicePatience.allCases) { Text($0.title).tag($0) } }
                        .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
                }
                settingRow("맥 스피커로 소리가 나는 동안") {
                    Picker("", selection: $talk.loudMode) { ForEach(LoudMode.allCases) { Text($0.title).tag($0) } }
                        .labelsHidden().fixedSize().controlSize(.small)
                }
                Text(talk.loudMode.about).font(.system(size: 10.5)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
                liveVoiceNotice(talk)
            }
            Text("깨어 있는 동안: 마이크 소리는 맥 안에서 글로 옮기고 그 글만 Claude(Anthropic)에게 가요. 말할 때마다 그 순간의 화면 사진 한 장이 함께 가고, 대신 조작하는 동안에는 동작 묶음마다 한 장씩 더 가요. 보내기 · 지우기 · 결제 같은 일은 하기 전에 물어봐요. 10분 동안 말이 없으면 저절로 자요.")
                .font(.system(size: 10.5)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                linkButton("대화 카드 열기 (파일 첨부 · 긴 답)") { center.openCard() }
            }
        }
        .padding(14)
        .card()
    }

    /// What makes a turn shorter, and where the last turns spent their time.
    @ViewBuilder private func liveSpeedRows(_ talk: LiveTalk) -> some View {
        @Bindable var talk = talk
        Text("빠르게").font(.system(size: 12, weight: .semibold))
        Toggle("뻔한 명령은 모델 없이 바로 하기 (스크롤 · 새 탭 · 뒤로 · 새로고침 · 앱 열기)", isOn: $talk.reflexes).font(.system(size: 12)).toggleStyle(.checkbox)
        Toggle("말이 끝나는 대로 미리 보내기", isOn: $talk.sendsEarly).font(.system(size: 12)).toggleStyle(.checkbox)
        Text("받아쓰기가 마지막 글자를 확정하기 전에 요청을 먼저 보내요. 확정된 말이 달라지면 그 요청은 버리고 다시 보내서, 그만큼 요금이 더 나갈 수 있어요.")
            .font(.system(size: 10.5)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        Toggle("한 번의 일 동안 대화를 Anthropic 쪽에 맡겨 두고 새 내용만 보내기 (베타)", isOn: $talk.threads).font(.system(size: 12)).toggleStyle(.checkbox)
        Text("여러 단계짜리 일에서 두 번째 요청부터 가벼워져요. 그 대화는 Anthropic 쪽에 최대 1시간 남아요. 아직 실제로 확인하지 못한 기능이라, 거절되면 저절로 예전 방식으로 보내요.")
            .font(.system(size: 10.5)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        if talk.speed.model.hasFastMode {
            Toggle("\(talk.speed.model.title)의 답을 더 빨리 쓰게 하기 (요금 2배)", isOn: $talk.fastOutput).font(.system(size: 12)).toggleStyle(.checkbox)
        }
        if !talk.timings.isEmpty {
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 3) {
                    if let summary = LiveTiming.summary(talk.timings) {
                        Text(summary).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    ForEach(talk.timings.suffix(6).reversed()) { timing in
                        Text(timing.line).font(.system(size: 10.5)).monospacedDigit().foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack {
                        Text("말이나 화면은 적지 않고 숫자만, 앱을 끌 때까지만 둬요.").font(.system(size: 10)).foregroundStyle(.tertiary)
                        Spacer()
                        linkButton("지우기") { talk.clearTimings() }
                    }
                }
                .padding(.top, 4)
            } label: {
                Text("최근에 걸린 시간 (\(talk.timings.count)번)").font(.system(size: 12))
            }
        }
    }

    @ViewBuilder private func liveVoiceNotice(_ talk: LiveTalk) -> some View {
        if let done = talk.fetching {
            HStack(spacing: 8) {
                ProgressView(value: done).controlSize(.small)
                Text("모델 받는 중 \(Int(done * 100))%").font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
            }
        } else {
            switch talk.missing {
            case .microphone:
                HStack(spacing: 8) {
                    Text("마이크 권한이 꺼져 있어요.").font(.system(size: 11)).foregroundStyle(.orange)
                    Spacer()
                    Button("설정 열기") { if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") { NSWorkspace.shared.open(url) } }.controlSize(.small)
                }
            case .model:
                HStack(spacing: 8) {
                    Text(talk.fetchProblem ?? "\(center.earLanguage.title) 받아쓰기 모델이 이 맥에 없어요.").font(.system(size: 11)).foregroundStyle(.orange)
                    Spacer()
                    Button(talk.fetchProblem == nil ? "받기" : "다시") { talk.fetchModel() }.controlSize(.small)
                }
            case .language:
                Text("이 맥은 \(center.earLanguage.title)를 받아 적지 못해요. 글로는 쓸 수 있어요.").font(.system(size: 11)).foregroundStyle(.orange)
            case .newerMac:
                Text("말로 하기는 macOS 26부터 돼요. 글로는 쓸 수 있어요.").font(.system(size: 11)).foregroundStyle(.orange)
            case nil:
                EmptyView()
            }
        }
    }

    // MARK: Put away

    /// The always-on watcher, put away: it does not run, and nothing switches it on until it is taken out.
    private var archiveCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { withAnimation(.snappy(duration: 0.22)) { showsArchive.toggle() } } label: {
                HStack(spacing: 12) {
                    Image(systemName: "archivebox").font(.system(size: 17, weight: .medium)).foregroundStyle(.secondary).frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("보관함 · 상시 감시").font(.system(size: 14, weight: .semibold))
                        Text("지금은 쓰지 않아요. 화면을 지켜보지 않고, 단축키 · 메뉴 · 명령 팔레트로도 켜지지 않아요.")
                            .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(showsArchive ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if showsArchive {
                Divider().opacity(0.5)
                Text("상시 감시는 켜 두면 화면을 계속 지켜보다가 먼저 말을 거는 기능이에요. 부를 때만 보는 라이브 바(\(hotkeys.combo(for: .assistantHelp).display))와는 따로 돌아요. 설정, 그동안의 감시 노트, 언제 도울지 배운 것은 아래에 그대로 남아 있어요.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("다시 꺼내 쓰기") { withAnimation(.snappy(duration: 0.25)) { center.watchArchived = false } }.controlSize(.small)
                    Text("꺼내면 원래 자리로 돌아오고, 꺼진 채로 있어요.").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                    Spacer()
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .card()
    }

    // MARK: Watching

    private var watchCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: center.isWatching ? "eye.fill" : "eye.slash").font(.system(size: 18, weight: .medium))
                    .foregroundStyle(center.isWatching ? Theme.accent : Color.secondary).frame(width: 28)
                    .contentTransition(.symbolEffect(.replace))
                VStack(alignment: .leading, spacing: 2) {
                    Text("상시 감시").font(.system(size: 14, weight: .semibold))
                    Text(statusLine).font(.system(size: 11)).foregroundStyle(statusIsBad ? Color.orange : Color.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Toggle("", isOn: Binding(get: { center.isWatching }, set: { center.setWatching($0, told: false) }))
                    .toggleStyle(.switch).labelsHidden().disabled(!center.hasKey)
            }
            if case .trouble = center.rest { Button("다시 시도") { center.tryAgain() }.controlSize(.small) }
            Divider().opacity(0.5)
            settingRow("보는 방식") {
                Picker("", selection: $center.style) { ForEach(WatchStyle.allCases) { Text($0.title).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().fixedSize().controlSize(.small)
            }
            if center.style == .live {
                settingRow("Claude에게 보여 주는 간격") {
                    Picker("", selection: $center.feedPace) { ForEach(FeedPace.allCases) { Text($0.title).tag($0) } }
                        .labelsHidden().fixedSize().controlSize(.small)
                }
                settingRow("지켜보는 모델") {
                    Picker("", selection: $center.watcher) { ForEach(AssistantModel.watchers, id: \.self) { Text($0.title).tag($0) } }
                        .labelsHidden().fixedSize().controlSize(.small)
                }
            } else {
                settingRow("훑어보는 간격") {
                    Picker("", selection: $center.pace) { ForEach(LookPace.allCases) { Text($0.title).tag($0) } }
                        .labelsHidden().fixedSize().controlSize(.small)
                }
            }
            Toggle("1시간 동안 조용하면 저절로 끄기", isOn: $center.offAfterHour).font(.system(size: 12)).toggleStyle(.checkbox)
            Text(center.style == .live
                 ? "화면은 맥 안에서 끊김 없이 지켜보고, 달라진 장면만 간격을 두고 Claude(Anthropic)에게 보내요. 화면이 그대로면 아무것도 보내지 않고, 사진은 맥에 저장하지 않아요. \(center.watcher == .haiku ? "Haiku가 지켜보다가 도울 일 같으면 Sonnet이 한 번 더 확인하고 말을 걸어요." : "Sonnet이 직접 지켜봐요. Haiku보다 20배쯤 비싸요.")"
                 : "켜 두면 화면 사진이 Claude(Anthropic)에게 가요. 사진은 맥에 저장하지 않고, 화면이 그대로면 보내지 않아요.")
                .font(.system(size: 10.5)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
            Divider().opacity(0.5)
            earRows
        }
        .padding(14)
        .card()
    }

    private func settingRow(_ title: String, @ViewBuilder control: () -> some View) -> some View {
        HStack {
            Text(title).font(.system(size: 12))
            Spacer()
            control()
        }
    }

    // MARK: Listening

    @ViewBuilder private var earRows: some View {
        HStack(spacing: 8) {
            Image(systemName: center.listens ? "ear.fill" : "ear").font(.system(size: 13)).foregroundStyle(center.listens && center.isWatching ? Theme.accent : Color.secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text("나오는 소리도 듣기").font(.system(size: 12))
                Text(earLine).font(.system(size: 10.5)).foregroundStyle(earIsBad ? Color.orange : Color.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Toggle("", isOn: $center.listens).toggleStyle(.switch).labelsHidden().controlSize(.small)
        }
        if center.listens {
            HStack(spacing: 8) {
                Toggle("말을 받아 적기", isOn: $center.writesWords).font(.system(size: 12)).toggleStyle(.checkbox)
                Spacer()
                if center.writesWords {
                    Picker("", selection: $center.earLanguage) { ForEach(EarLanguage.allCases) { Text($0.title).tag($0) } }
                        .labelsHidden().fixedSize().controlSize(.small)
                }
            }
            if center.writesWords, center.isWatching {
                switch center.live.speech {
                case .missing:
                    HStack(spacing: 8) {
                        Text("\(center.earLanguage.title) 음성 인식 모델이 이 맥에 없어요.").font(.system(size: 11)).foregroundStyle(.orange)
                        Spacer()
                        Button("받기") { center.live.installLanguage() }.controlSize(.small)
                    }
                case .downloading(let done):
                    HStack(spacing: 8) {
                        ProgressView(value: done).controlSize(.small)
                        Text("모델 받는 중 \(Int(done * 100))%").font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                    }
                case .failed(let words):
                    HStack(spacing: 8) {
                        Text(words).font(.system(size: 11)).foregroundStyle(.orange)
                        Spacer()
                        Button("다시") { center.live.installLanguage() }.controlSize(.small)
                    }
                default: EmptyView()
                }
            }
            if center.isWatching, !center.live.lastWords.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(center.live.lastWords) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(AssistantMemory.clock(line.at)).font(.system(size: 10)).monospacedDigit().foregroundStyle(.tertiary)
                            Text(line.text).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.05)))
            }
            Text("소리 자체는 어디에도 보내거나 저장하지 않아요. 맥 안에서 소리의 종류를 알아내고 말을 글로 옮겨서, 그 글만 화면과 함께 Claude에게 가요. 다른 앱이 마이크를 쓰는 동안(통화 · 회의 · 녹음)과 안 보는 앱이 소리를 내는 동안은 듣지 않아요.")
                .font(.system(size: 10.5)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var earIsBad: Bool {
        guard center.listens, center.isWatching else { return false }
        if case .failed = center.live.speech { return center.writesWords }
        return center.writesWords && (center.live.speech == .missing || center.live.speech == .unsupported)
    }

    private var earLine: String {
        guard center.listens else { return "꺼져 있어요. 켜면 영상 · 강의 · 음악에서 나오는 소리도 함께 알아들어요" }
        guard center.isWatching else { return "상시 감시를 켜면 함께 들어요" }
        if let paused = center.live.earPaused { return paused }
        if !center.live.isRunning { return "쉬는 중" }
        var tail = ""
        if center.writesWords {
            switch center.live.speech {
            case .old: tail = " · 말 받아 적기는 macOS 26부터 돼요"
            case .unsupported: tail = " · \(center.earLanguage.title)는 이 맥에서 받아 적지 못해요"
            case .missing: tail = " · 받아 적을 모델이 없어요"
            default: break
            }
        }
        return (center.live.hearingNow.map { "듣는 중 · \($0)" } ?? "듣는 중 · 지금은 조용함") + tail
    }

    private var statusIsBad: Bool {
        switch center.rest {
        case .trouble, .limit, .notAllowed, .noKey: return center.isWatching
        default: return false
        }
    }

    private var statusLine: String {
        guard center.isWatching else {
            if center.watchesOnceKeyed { return "Claude API 키가 읽히는 대로 켜져요" }
            return center.wentQuietAt.map { "\(AssistantMemory.clock($0))에 1시간 동안 조용해서 저절로 꺼졌어요" } ?? "꺼져 있어요. 켜면 조용히 지켜보다가 필요해 보일 때만 말을 걸어요"
        }
        switch center.rest {
        case .away: return "자리를 비운 것 같아서 쉬는 중"
        case .locked: return "화면이 잠겨 있어서 쉬는 중"
        case .secret: return "비밀번호를 입력하는 중이라 안 봐요"
        case .privateWindow: return "시크릿 창이 떠 있어서 안 봐요"
        case .hidden(let name): return "\(name)은(는) 안 보는 앱이라 쉬는 중"
        case .limit: return "오늘 한도(\(DayLimit.title(center.dayLimit)))를 다 써서 내일까지 쉬어요"
        case .noKey: return "Claude API 키가 없어요"
        case .notAllowed: return "화면 기록 권한이 없어서 볼 수 없어요"
        case .trouble(let words, let until): return "\(words) (\(AssistantMemory.clock(until))에 다시 해 봐요)"
        case nil:
            if center.isLooking { return center.style == .live ? "달라진 화면을 Claude에게 보여 주는 중…" : "화면 보는 중…" }
            if center.style == .live { return center.lastLook.map { "실시간으로 지켜보는 중 · 마지막으로 보여 준 때 \(AssistantMemory.clock($0))" } ?? "실시간으로 지켜보는 중" }
            return center.lastLook.map { "조용히 지켜보는 중 · 마지막으로 본 때 \(AssistantMemory.clock($0))" } ?? "조용히 지켜보는 중"
        }
    }

    /// ATFM went away while it was operating the Mac: said once, and nothing is picked up again by itself.
    private func leftoverCard(_ at: Date) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "hand.raised").font(.system(size: 17)).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("대신 조작하던 중에 ATFM이 꺼졌어요").font(.system(size: 12, weight: .semibold))
                Text("\(at.formatted(date: .omitted, time: .shortened))에 하던 일은 거기서 멈췄고, 이어서 하지 않아요. 어디까지 됐는지 화면에서 확인해 주세요.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button("알겠어요") { withAnimation(.snappy(duration: 0.2)) { center.dismissLeftover() } }.controlSize(.small)
        }
        .padding(12)
        .card()
    }

    private var handsCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "cursorarrow.rays").font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.accent)
                Text("대신 조작").font(.system(size: 12.5, weight: .semibold))
                Spacer(minLength: 8)
                Toggle("꼼꼼하게", isOn: $carefulHands).toggleStyle(.switch).controlSize(.mini).font(.system(size: 11))
            }
            Text(carefulHands
                 ? "누르기 전에 화면이 그대로인지 확인하고, 동작마다 결과 화면을 다시 봐요. 부탁하고 허락을 눌러야 시작하고, 마우스나 키보드를 건드리면 바로 멈추며 누르고 있던 것도 놓아요."
                 : "예전 방식이에요. 화면 확인을 Claude가 따로 요청할 때만 해요. 마우스나 키보드를 건드리면 멈추는 것은 같아요.")
                .font(.system(size: 10.5)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .card()
    }

    private var shortcutCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HotkeyRow(action: .assistantHelp, hotkeys: hotkeys)
            if !center.watchArchived { HotkeyRow(action: .assistantWatch, hotkeys: hotkeys) }
            if let message = hotkeys.message { Text(message).font(.system(size: 11)).foregroundStyle(.red).padding(.horizontal, 14).padding(.bottom, 6) }
            if !trusted {
                VStack(alignment: .leading, spacing: 3) {
                    Text("fn 없이 F키만으로 쓰려면 손쉬운 사용 권한이 필요해요. 지금은 fn을 함께 눌러 주세요.")
                        .font(.system(size: 11)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    linkButton("설정 열기") { if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") { NSWorkspace.shared.open(url) } }
                }
                .padding(.horizontal, 14).padding(.bottom, 8)
            }
        }
        .padding(.vertical, 4)
        .card()
    }

    // MARK: Notes

    private var notesCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text("오늘의 감시 노트").font(.system(size: 13, weight: .semibold))
                Spacer()
                if let today = center.memory.today, !today.notes.isEmpty {
                    linkButton("파일 열기") { NSWorkspace.shared.open(center.memory.url(day: today.day)) }
                }
            }
            if let today = center.memory.today, !today.notes.isEmpty {
                Text(today.title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.accent)
                if !today.summary.isEmpty { Text(today.summary).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                let shown = showAllNotes ? today.notes : Array(today.notes.suffix(4))
                ForEach(shown.reversed()) { note in noteRow(note) }
                if today.notes.count > 4 { linkButton(showAllNotes ? "접기" : "전부 보기 (\(today.notes.count))") { withAnimation(.snappy(duration: 0.2)) { showAllNotes.toggle() } } }
            } else {
                Text("아직 적은 것이 없어요. 감시를 켜면 본 것을 시간과 함께 적어 둬요.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            let past = center.memory.catalog.filter { $0.day != center.memory.today?.day }.prefix(5)
            if !past.isEmpty {
                Divider().opacity(0.5)
                ForEach(Array(past)) { day in
                    Button { NSWorkspace.shared.open(center.memory.url(day: day.day)) } label: {
                        HStack(spacing: 6) {
                            Text(AssistantMemory.longDay(day.day).dropFirst(5)).monospacedDigit().foregroundStyle(.secondary)
                            Text(day.title).lineLimit(1)
                            Spacer(minLength: 4)
                            Text("\(day.notes)").foregroundStyle(.tertiary)
                        }
                        .font(.system(size: 11)).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .card()
    }

    private func noteRow(_ note: WatchNote) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(AssistantMemory.clock(note.from)).font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    if note.isHelp { Image(systemName: "sparkle").font(.system(size: 9)).foregroundStyle(Theme.accent) }
                    Text(note.title).font(.system(size: 12, weight: .medium)).lineLimit(2)
                }
                if !note.detail.isEmpty { Text(note.detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(showAllNotes ? 8 : 2) }
            }
        }
    }

    // MARK: Learning

    private var learningCard: some View {
        let policy = center.policy
        let lessons = policy.lessons(appName: center.appName)
        return VStack(alignment: .leading, spacing: 8) {
            Text("언제 도울지 배운 것").font(.system(size: 13, weight: .semibold))
            HStack(spacing: 14) {
                count("응", policy.yes, Theme.accent)
                count("아니", policy.no, .secondary)
                count("무응답", policy.missed, Color.secondary.opacity(0.6))
                Spacer()
            }
            if !lessons.welcome.isEmpty { lesson("hand.thumbsup", "반기는 때", lessons.welcome) }
            if !lessons.unwelcome.isEmpty { lesson("hand.thumbsdown", "싫어하는 때", lessons.unwelcome) }
            Text("Claude가 먼저 말을 걸었을 때의 대답에서만 배워요. 직접 부른 도움과 무응답은 세지 않아요.")
                .font(.system(size: 10.5)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .card()
    }

    private func count(_ title: String, _ value: Int, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Text("\(value)").font(.system(size: 16, weight: .semibold, design: .rounded)).monospacedDigit().foregroundStyle(color)
            Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
        }
    }

    private func lesson(_ symbol: String, _ title: String, _ lines: [String]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: symbol).font(.system(size: 10)).foregroundStyle(.secondary)
            (Text("\(title): ").foregroundColor(.secondary) + Text(lines.joined(separator: ", "))).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Memory

    private var memoryCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("나에 대한 기억").font(.system(size: 13, weight: .semibold))
                Spacer()
                if center.isTidying {
                    ProgressView().controlSize(.mini)
                    Text("정리하는 중").font(.system(size: 11)).foregroundStyle(.secondary)
                } else if center.hasKey, center.memory.today?.notes.isEmpty == false {
                    linkButton("지금 정리") { center.tidyNow() }
                }
            }
            ForEach(MemoryFile.allCases) { file in
                let lines = (memory[file] ?? "").split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                Button { open(file) } label: {
                    HStack(spacing: 6) {
                        Text(file.title).font(.system(size: 12, weight: .medium)).frame(width: 84, alignment: .leading)
                        Text(lines.first.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "- ")) } ?? "아직 없음")
                            .font(.system(size: 11)).foregroundStyle(lines.isEmpty ? .tertiary : .secondary).lineLimit(1)
                        Spacer(minLength: 4)
                        if lines.count > 1 { Text("\(lines.count)").font(.system(size: 11)).foregroundStyle(.tertiary) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(lines.isEmpty)
            }
            if let problem = center.tidyProblem { Text(problem).font(.system(size: 11)).foregroundStyle(.orange) }
            Text("하루치 노트를 모아 여기에 정리해요. 눌러서 열고 직접 고쳐도 돼요.").font(.system(size: 10.5)).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .card()
        .confirmationDialog("감시 노트와 기억, 학습한 것을 모두 지울까요?", isPresented: $confirmForget) {
            Button("휴지통으로 옮기기", role: .destructive) { center.forgetEverything(); readMemory() }
        } message: { Text("기억 폴더가 휴지통으로 가요. 비우기 전에는 되돌릴 수 있어요. 직접 알려 준 것은 그대로 남아요.") }
    }

    private func open(_ file: MemoryFile) { NSWorkspace.shared.open(center.memory.url(file)) }

    // MARK: What the user tells about themselves

    /// The box at the bottom of the tab: type, Enter, and it is in.
    private var composer: some View {
        let empty = telling.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let kind = tellAs ?? ToldKind.guess(telling)
        return HStack(alignment: .center, spacing: 8) {
            Image(systemName: "person.crop.circle.badge.plus").font(.system(size: 15))
                .foregroundStyle(empty ? Color.secondary : Theme.accent)
            TextField("나에 대해 알려 주기 · 이름, 오늘 있던 일…", text: $telling, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 13)).lineLimit(1...4)
                .focused($tellFocused)
                .onSubmit(tell)
            if !empty {
                Button { tellAs = kind == .always ? .today : .always } label: { toldTag(kind == .always ? "늘" : "오늘", strong: kind == .always) }
                    .buttonStyle(.plain)
                    .help(kind == .always ? "늘 기억할 것으로 들어가요. 누르면 오늘 있었던 일로" : "오늘 있었던 일로 들어가요. 누르면 늘 기억할 것으로")
            }
            Button(action: tell) {
                Image(systemName: "arrow.up.circle.fill").font(.system(size: 19))
                    .foregroundStyle(empty ? Color.secondary.opacity(0.5) : Theme.accent)
            }
            .buttonStyle(.plain).disabled(empty)
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .card()
    }

    private func tell() {
        let words = telling.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        let added = withAnimation(.snappy(duration: 0.25)) { center.memory.tell(words, kind: tellAs) }
        telling = ""
        tellAs = nil
        tellFocused = true
        freshlyTold = Set(added.map(\.id))
        toldJump += 1
        let marked = freshlyTold
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) {
            if freshlyTold == marked { withAnimation(.easeOut(duration: 0.6)) { freshlyTold = [] } }
        }
    }

    private func toldTag(_ title: String, strong: Bool) -> some View {
        Text(title).font(.system(size: 10, weight: .semibold)).monospacedDigit()
            .foregroundStyle(strong ? Theme.accent : Color.secondary)
            .padding(.horizontal, 6).padding(.vertical, 2).frame(minWidth: 30)
            .background(Capsule().fill(strong ? Theme.accent.opacity(0.14) : Theme.chipFill(scheme)))
            .contentShape(Capsule())
    }

    /// What was told so far: what always holds, then today's. Older days stay behind "전부 보기".
    private var toldCard: some View {
        let all = center.memory.told, todayKey = AssistantMemory.key(Date())
        let always = all.filter { $0.day == nil }, today = all.filter { $0.day == todayKey }, older = all.filter { $0.day != nil && $0.day != todayKey }
        let folded = always.count > 8 || !older.isEmpty
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("내가 알려 준 것").font(.system(size: 13, weight: .semibold))
                if !all.isEmpty { Text("\(all.count)").font(.system(size: 11)).monospacedDigit().foregroundStyle(.tertiary) }
                Spacer()
                if !all.isEmpty { linkButton("파일 열기") { NSWorkspace.shared.open(center.memory.toldFile) } }
            }
            if all.isEmpty {
                Text("이름, 다니는 곳, 좋아하는 것, 오늘 있었던 일처럼 Claude가 알아 두면 좋은 걸 아래 칸에 적고 Enter를 눌러 주세요.")
                    .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(showAllTold ? always : Array(always.suffix(8))) { toldRow($0, todayKey) }
                    ForEach(today) { toldRow($0, todayKey) }
                    if showAllTold { ForEach(older) { toldRow($0, todayKey) } }
                }
                if folded { linkButton(showAllTold ? "접기" : "전부 보기 (\(all.count))") { withAnimation(.snappy(duration: 0.2)) { showAllTold.toggle() } } }
            }
            if center.memory.toldOverflow > 0 {
                Text("늘 알아 둘 것이 너무 길어서 뒤쪽 \(center.memory.toldOverflow)자쯤은 전해지지 않아요. 조금 줄여 주세요.")
                    .font(.system(size: 11)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            Text("여기 적은 것은 Claude가 화면을 보거나 도울 때마다 함께 읽어요(Anthropic으로 전송). 비밀번호 같은 건 적지 마세요. 꼬리표를 누르면 늘 ↔ 오늘이 바뀌어요.")
                .font(.system(size: 10.5)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .card()
    }

    private func toldRow(_ line: ToldLine, _ todayKey: String) -> some View {
        let turn = line.day == nil ? "오늘 있었던 일로 바꾸기" : "늘 기억할 것으로 바꾸기"
        return HStack(alignment: .firstTextBaseline, spacing: 7) {
            Button { withAnimation(.snappy(duration: 0.2)) { _ = center.memory.retag(line) } } label: {
                toldTag(line.day == nil ? "늘" : line.day == todayKey ? "오늘" : String((line.day ?? "").dropFirst(5)), strong: line.day == nil)
            }
            .buttonStyle(.plain).help(turn)
            Text(line.text).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button { withAnimation(.snappy(duration: 0.2)) { center.memory.untell(line) } } label: {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(.tertiary).frame(width: 16, height: 16).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("지우기")
        }
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.accent.opacity(freshlyTold.contains(line.id) ? 0.13 : 0)))
        .padding(.horizontal, -6)
        .contextMenu {
            Button("고치기") { telling = line.text; tellAs = line.day == nil ? .always : .today; center.memory.untell(line); tellFocused = true }
            Button(turn) { _ = center.memory.retag(line) }
            Divider()
            Button("지우기", role: .destructive) { center.memory.untell(line) }
        }
        .transition(.opacity)
    }

    // MARK: Money

    private var moneyCard: some View {
        let today = center.spentToday
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("사용한 비용 (어림)").font(.system(size: 13, weight: .semibold))
                Spacer()
                Text(String(format: "이번 달 $%.2f", center.spentThisMonth)).font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
            }
            if center.dayLimit > 0 { UsageBar(fraction: today.watching / center.dayLimit, color: Theme.accent, height: 6) }
            Text(String(format: "오늘 지켜보기 $%.2f (%d번 보여 줌) · 돕기 $%.2f", today.watching, today.looks, today.helping)).font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
            if !center.watchArchived {
            HStack {
                Text("지켜보기 한도").font(.system(size: 12))
                Spacer()
                Picker("", selection: $center.dayLimit) { ForEach(DayLimit.choices, id: \.self) { Text(DayLimit.title($0)).tag($0) } }
                    .labelsHidden().fixedSize().controlSize(.small)
            }
            Text("한도에 닿으면 감시만 쉬고, 직접 부르는 도움은 계속 돼요. 실시간으로 볼 때는 한도의 절반을 쓰면 보여 주는 간격이 2배, 80%를 쓰면 4배로 늘어나요.")
                .font(.system(size: 10.5)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .card()
    }

    // MARK: Apps not to look at

    private var hiddenCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("안 보는 앱").font(.system(size: 13, weight: .semibold))
                Spacer()
                Menu("추가") {
                    ForEach(openApps) { app in Button(app.name) { center.hide(app) } }
                }
                .menuStyle(.button).controlSize(.small).fixedSize()
            }
            Text("이 앱이 앞에 있으면 보지 않고, 뒤에 있어도 화면과 소리에서 빼요. 암호 앱은 항상 빠지고, 시크릿 창이 화면에 떠 있는 동안은 아예 보지 않아요.")
                .font(.system(size: 10.5)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
            FlowRow(spacing: 6) {
                ForEach(center.hiddenApps) { app in
                    HStack(spacing: 4) {
                        Text(app.name).font(.system(size: 11))
                        Button { center.unhide(app.id) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary) }.buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(Capsule().fill(Theme.chipFill(scheme)))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .card()
    }

    /// Running apps that are not on the list yet.
    private var openApps: [AssistantCenter.HiddenApp] {
        guard !AssistantCenter.scratch else { return [] }
        let hidden = center.hiddenIDs
        return NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
            .compactMap { app in app.bundleIdentifier.map { AssistantCenter.HiddenApp(id: $0, name: app.localizedName ?? $0) } }
            .filter { !hidden.contains($0.id) && $0.id != Bundle.main.bundleIdentifier }
            .sorted { $0.name < $1.name }
    }

    private func linkButton(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.accent)
    }
}

/// Chips that wrap onto the next line.
struct FlowRow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 300
        let spots = place(subviews, width: width)
        return CGSize(width: width, height: spots.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, point) in zip(subviews, place(subviews, width: bounds.width).points) {
            view.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }

    private func place(_ subviews: Subviews, width: CGFloat) -> (points: [CGPoint], height: CGFloat) {
        var points: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += row + spacing; row = 0 }
            points.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            row = max(row, size.height)
        }
        return (points, y + row)
    }
}
