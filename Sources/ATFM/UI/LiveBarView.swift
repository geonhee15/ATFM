import SwiftUI

/// What the bar's window tells its view.
@MainActor
@Observable
final class LiveBarState {
    var isShown = false
    var tallest: CGFloat = 420
}

/// How large the bar is drawn right now.
private struct LiveBarSize: PreferenceKey {
    static let defaultValue = CGSize.zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { value = nextValue() }
}

/// What the bar's window holds: the bar, hanging from the top in the middle, at the size it wants to be. It
/// tells the window that size, and the window makes itself no larger than that.
struct LiveBarRoot: View {
    let state: LiveBarState
    let talk: LiveTalk
    let actions: LiveBarController

    var body: some View {
        LiveBarView(talk: talk, actions: actions, tallest: state.tallest)
            .fixedSize()
            .background(GeometryReader { proxy in Color.clear.preference(key: LiveBarSize.self, value: proxy.size) })
            .onPreferenceChange(LiveBarSize.self) { size in
                MainActor.assumeIsolated { actions.viewSized(size) }
            }
            .scaleEffect(state.isShown ? 1 : 0.9, anchor: .top)
            .offset(y: state.isShown ? 0 : -10)
            .opacity(state.isShown ? 1 : 0)
            .padding(LiveBarController.margin)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// The live bar. Asleep it is a small pill; awake, a capsule that shows what it hears and what it is doing,
/// with what Claude says on a card below it.
struct LiveBarView: View {
    @Bindable var talk: LiveTalk
    let actions: LiveBarController
    let tallest: CGFloat
    @FocusState private var typing: Bool
    @State private var copied: String?
    @Environment(\.colorScheme) private var scheme

    private static let spring = Animation.spring(response: 0.42, dampingFraction: 0.82)
    static let width: CGFloat = 440

    var body: some View {
        VStack(spacing: 8) {
            if talk.isAwake {
                bar.transition(.scale(scale: 0.8, anchor: .top).combined(with: .opacity))
                if showsCard { card.transition(.scale(scale: 0.94, anchor: .top).combined(with: .opacity)) }
            } else {
                pill.transition(.scale(scale: 0.8, anchor: .top).combined(with: .opacity))
            }
        }
        .animation(Self.spring, value: talk.isAwake)
        .animation(Self.spring, value: showsCard)
        .animation(Self.spring, value: talk.question)
        .onHover { talk.hover($0) }
        .onChange(of: talk.focusRequests) { typing = true }
        .onChange(of: typing) { _, now in if !now { talk.endTyping() } }
    }

    private var border: Color { Color.primary.opacity(scheme == .dark ? 0.16 : 0.09) }
    private var wash: Double { scheme == .dark ? 0.35 : 0.45 }

    private func shadow(_ radius: CGFloat) -> some View {
        // The shadow only, cut out under the shape: it must not darken the glass.
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(.black)
            .shadow(color: .black.opacity(scheme == .dark ? 0.5 : 0.24), radius: 10, y: 4)
            .mask {
                Rectangle().padding(-LiveBarController.margin)
                    .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).blendMode(.destinationOut))
                    .compositingGroup()
            }
            .allowsHitTesting(false)
    }

    // MARK: Asleep

    private var pill: some View {
        Button { talk.wake() } label: {
            HStack(spacing: 7) {
                LiveOrb(phase: .asleep, level: 0, size: 18)
                Text("Claude").font(.system(size: 11.5, weight: .semibold))
                Text("⌘F1").font(.system(size: 10, weight: .medium, design: .rounded)).foregroundStyle(.tertiary)
            }
            .padding(.leading, 7)
            .padding(.trailing, 11)
            .frame(height: 30)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .background(CardGlass(radius: 15, wash: wash))
        .background(shadow(15))
        .overlay(Capsule().strokeBorder(border, lineWidth: 1).allowsHitTesting(false))
        .help("눌러서 깨우기 — 깨어 있는 동안에만 듣고 화면을 봐요")
        .contextMenu {
            Button("깨우기") { talk.wake() }
            Button("평소에는 숨기기") { talk.stays = false }
            Divider()
            Button("라이브 설정 열기") { actions.openSettings?() }
        }
    }

    // MARK: Awake

    private var bar: some View {
        HStack(spacing: 9) {
            LiveOrb(phase: talk.phase, level: talk.level, size: 26)
            middle
            if talk.isBusy || talk.isRepeating {
                round("stop.fill", tint: .red, help: talk.isBusy ? "멈추기 (마우스나 키보드를 건드려도 멈춰요)" : "되풀이 멈추기 (\"멈춰\"라고 말해도 돼요)") { talk.stop() }
            }
            micButton
            round("xmark", tint: .secondary, help: "재우기 (⌘F1) — 마이크와 화면 보기를 끔") { talk.sleep() }
        }
        .padding(.leading, 9)
        .padding(.trailing, 10)
        .frame(width: Self.width, height: 44)
        .background(CardGlass(radius: 22, wash: wash))
        .background(shadow(22))
        .overlay(Capsule().strokeBorder(atWork ? Theme.accent.opacity(0.75) : border, lineWidth: atWork ? 1.5 : 1).allowsHitTesting(false))
    }

    /// The hands are at work, or the Mac is repeating something by itself.
    private var atWork: Bool { talk.phase == .working || (talk.isRepeating && !talk.routinePaused) }

    /// The one line is about what is being repeated.
    private var showsRoutine: Bool { talk.isRepeating && talk.phase == .idle }

    @ViewBuilder
    private var middle: some View {
        if talk.isTyping {
            TextField("무엇을 도와줄까?", text: $talk.draft)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($typing)
                .onSubmit { talk.send() }
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Button { talk.startTyping() } label: {
                HStack(spacing: 6) {
                    if showsRoutine {
                        Image(systemName: talk.routinePaused ? "pause.fill" : "repeat")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                    }
                    Text(line.text)
                        .font(.system(size: 12.5, weight: line.strong ? .medium : .regular))
                        .foregroundStyle(line.strong ? .primary : .secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                    if talk.phase == .thinking || talk.phase == .working { ProgressView().controlSize(.mini) }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("눌러서 글로 쓰기")
        }
    }

    /// The one line in the capsule: what is heard, or what is going on.
    private var line: (text: String, strong: Bool) {
        // Spoken to in the middle of a turn: it shows that it hears.
        if talk.isBusy, talk.hearingOver { return (talk.heard.isEmpty ? "듣는 중…" : talk.heard, true) }
        switch talk.phase {
        case .asleep: return ("", false)
        case .hearing: return talk.heard.isEmpty ? ("듣는 중…", false) : (talk.heard, true)
        case .thinking:
            if let model = talk.takenOverBy { return ("\(model.title)가 생각하는 중", false) }
            return (talk.activity.isEmpty ? "생각하는 중" : talk.activity, false)
        case .working: return (talk.activity.isEmpty ? "대신 하는 중" : talk.activity, true)
        case .asking: return ("대답을 기다리는 중 — 응 / 아니", false)
        case .idle:
            // What the Mac repeats by itself, and how often it has: said over it, a word changes its pace.
            if let routine = talk.routineLine { return (routine, true) }
            switch talk.mic {
            case .on:
                if talk.nameOnly { return ("\"클로드\"라고 부르거나, 눌러서 써 줘", false) }
                return (talk.loudNow ? "맥에서 소리가 나는 중 — \"클로드\"라고 불러 줘" : "말하거나, 눌러서 써 줘", false)
            case .starting: return ("마이크를 켜는 중…", false)
            case .paused: return ("지금은 듣지 않는 중 — 눌러서 써 줘", false)
            default: return ("눌러서 써 줘", false)
            }
        }
    }

    private var micButton: some View {
        let on = talk.mic == .on || talk.mic == .starting
        let trouble: Bool = { if case .needs = talk.mic { return true }; if case .failed = talk.mic { return true }; return false }()
        return round(talk.listens ? (trouble ? "mic.badge.xmark" : "mic.fill") : "mic.slash.fill",
                     tint: trouble ? .orange : on ? Theme.accent : .secondary,
                     help: talk.listens ? "듣기 끄기 (글로만)" : "듣기 켜기") { talk.toggleListening() }
    }

    private func round(_ symbol: String, tint: Color, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 26, height: 26)
                .background(Circle().fill(Color.primary.opacity(scheme == .dark ? 0.12 : 0.07)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    // MARK: The card below

    private var micNotice: (words: String, button: String?)? {
        switch talk.mic {
        case .needs(.microphone): return ("마이크 권한이 없어서 말은 못 들어요. 시스템 설정 → 개인정보 보호 및 보안 → 마이크에서 ATFM을 켜 주세요.", "설정 열기")
        case .needs(.model): return ("이 언어의 받아쓰기 모델이 맥에 없어요. ATFM Assistant 탭에서 받을 수 있어요.", "탭 열기")
        case .needs(.newerMac): return ("말로 하기는 macOS 26부터 돼요. 글로는 쓸 수 있어요.", nil)
        case .needs(.language): return ("이 맥은 이 언어를 받아 적지 못해요. ATFM Assistant 탭에서 언어를 바꿔 보세요.", "탭 열기")
        case .failed(let words): return (words, nil)
        case .paused(let words): return talk.phase == .idle && !talk.hasCard ? (words, nil) : nil
        default: return nil
        }
    }

    private var showsCard: Bool { talk.isAwake && (talk.hasCard || micNotice != nil || (talk.isBusy && !talk.said.isEmpty)) }

    private var card: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !talk.said.isEmpty {
                Text("“\(talk.said)”")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            if !talk.reply.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(Array(AnswerPart.split(talk.reply).enumerated()), id: \.offset) { _, part in
                            switch part {
                            case .words(let text):
                                Text(MarkdownLite.render(text))
                                    .font(.system(size: 13))
                                    .lineSpacing(3)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            case .code(let code): codeBlock(code)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: max(120, tallest - 150))
                .fixedSize(horizontal: false, vertical: true)
            }
            if let question = talk.question {
                VStack(alignment: .leading, spacing: 8) {
                    Text(question)
                        .font(.system(size: 13, weight: .medium))
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button { talk.settle(true) } label: { answerLabel("응", filled: true) }.buttonStyle(.plain)
                        Button { talk.settle(false) } label: { answerLabel("아니", filled: false) }.buttonStyle(.plain)
                        Text("말로 답해도 돼").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                    }
                }
            }
            if let note = talk.note {
                Label(note, systemImage: "info.circle")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let notice = micNotice {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Label(notice.words, systemImage: "mic.slash")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if let button = notice.button {
                        Button(button) {
                            if case .needs(.microphone) = talk.mic { actions.openMicrophoneSettings() } else { actions.openSettings?() }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: Self.width, alignment: .leading)
        .background(CardGlass(radius: 16, wash: wash))
        .background(shadow(16))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(border, lineWidth: 1).allowsHitTesting(false))
        .overlay(alignment: .topTrailing) {
            if !talk.isBusy, talk.hasCard {
                Button { talk.dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 8.5, weight: .bold)).foregroundStyle(.tertiary).frame(width: 20, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(4)
                .help("닫기")
            }
        }
    }

    private func answerLabel(_ text: String, filled: Bool) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(filled ? Color.white : Color.primary)
            .padding(.horizontal, 16)
            .frame(height: 26)
            .background(Capsule().fill(filled ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Color.primary.opacity(scheme == .dark ? 0.14 : 0.08))))
            .contentShape(Capsule())
    }

    private func codeBlock(_ code: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled).fixedSize()
            }
            Button {
                actions.copy?(code)
                copied = code
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { if copied == code { copied = nil } }
            } label: {
                Image(systemName: copied == code ? "checkmark" : "doc.on.doc").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("복사")
        }
        .padding(9)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.chipFill(scheme)))
    }
}

/// The bar's face: still while it waits, breathing with the voice while it listens, turning while it works.
struct LiveOrb: View {
    var phase: LiveTalk.Phase
    var level: Float
    var size: CGFloat = 26
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var symbol: String {
        switch phase {
        case .asleep: return "moon.fill"
        case .idle, .hearing: return "waveform"
        case .thinking: return "sparkle"
        case .working: return "cursorarrow.motionlines"
        case .asking: return "questionmark"
        }
    }

    var body: some View {
        ZStack {
            // The ring that follows the voice.
            Circle()
                .fill(Theme.accent.opacity(phase == .hearing ? 0.28 : 0.14))
                .scaleEffect(phase == .hearing || phase == .idle ? 1 + CGFloat(min(1, level)) * 0.5 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: level)
            Circle()
                .fill(phase == .asleep
                      ? AnyShapeStyle(Color.primary.opacity(0.22))
                      : AnyShapeStyle(LinearGradient(colors: [Theme.accent, Theme.accent.opacity(0.62)], startPoint: .topLeading, endPoint: .bottomTrailing)))
                .padding(size * 0.1)
            Image(systemName: symbol)
                .font(.system(size: size * 0.4, weight: .bold))
                .foregroundStyle(.white)
                .symbolEffect(.pulse, options: .repeating, isActive: !reduceMotion && (phase == .thinking || phase == .working))
                .symbolEffect(.variableColor.iterative, options: .repeating, isActive: !reduceMotion && phase == .hearing)
                .contentTransition(.symbolEffect(.replace))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
