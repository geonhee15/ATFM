import SwiftUI

/// A popover-like sheet of glass with round corners that follows its frame while it animates.
struct CardGlass: NSViewRepresentable {
    var radius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        view.maskImage = Self.mask(radius)
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}

    private static func mask(_ radius: CGFloat) -> NSImage {
        let side = radius * 2 + 2
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

/// Moves the window it is in when dragged.
struct WindowGrip: NSViewRepresentable {
    final class Grip: NSView {
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
    func makeNSView(context: Context) -> Grip { Grip() }
    func updateNSView(_ view: Grip, context: Context) {}
}

struct AssistantCardRoot: View {
    let state: AssistantCardState
    let center: AssistantCenter
    let actions: AssistantCardController

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.clear
            if let session = state.session {
                AssistantCardView(session: session, center: center, actions: actions, tallest: state.tallest)
                    .scaleEffect(state.isShown ? 1 : 0.86, anchor: .topTrailing)
                    .offset(y: state.isShown ? 0 : -14)
                    .opacity(state.isShown ? 1 : 0)
                    .id(ObjectIdentifier(session))
            }
        }
        .padding(AssistantCardController.margin)
    }
}

/// The card: "도와줄게" → "지금 상황 보니까 ___ 같은데 맞아?" → the conversation.
struct AssistantCardView: View {
    @Bindable var session: AssistantSession
    let center: AssistantCenter
    let actions: AssistantCardController
    let tallest: CGFloat
    @FocusState private var typing: Bool
    @State private var talkHeight: CGFloat = 0
    @State private var dropTargeted = false
    @State private var copied: String?
    @Environment(\.colorScheme) private var scheme

    private static let spring = Animation.spring(response: 0.42, dampingFraction: 0.82)
    private let radius: CGFloat = 18

    private var width: CGFloat { Self.width(session.stage) }

    private static func width(_ stage: AssistantSession.Stage) -> CGFloat {
        switch stage {
        case .looking: return 226
        case .offer: return 262
        case .guess: return 340
        case .talk: return AssistantCardController.width
        }
    }

    var body: some View {
        content
            .frame(width: width, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .background(Color(nsColor: .windowBackgroundColor).opacity(scheme == .dark ? 0.35 : 0.45), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .background(CardGlass(radius: radius))
            .background {
                // The shadow only, cut out under the card: it must not darken the glass.
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(.black)
                    .shadow(color: .black.opacity(scheme == .dark ? 0.55 : 0.28), radius: 15, y: 6)
                    .mask {
                        Rectangle().padding(-AssistantCardController.margin)
                            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).blendMode(.destinationOut))
                            .compositingGroup()
                    }
            }
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(dropTargeted ? Theme.accent : Color.primary.opacity(scheme == .dark ? 0.16 : 0.09), lineWidth: dropTargeted ? 2 : 1)
                    .allowsHitTesting(false)
            }
            .onDrop(of: ["public.file-url", "public.image", "public.url"], isTargeted: $dropTargeted) { actions.dropped($0) }
            .onHover { center.offerHovered($0) }
            // Placed here, inside what is animated: the right top corner stays put and the card grows away from it.
            .frame(width: AssistantCardController.width, alignment: .topTrailing)
            .animation(Self.spring, value: session.stage)
            .animation(Self.spring, value: session.wantsWords)
            .animation(Self.spring, value: session.attachments.count)
            .animation(Self.spring, value: session.permission?.id)
            .animation(.easeOut(duration: 0.18), value: talkHeight)
            .onChange(of: session.focusRequests, initial: true) { if session.stage == .guess || session.stage == .talk { typing = true } }
    }

    /// One container for all steps, so the glass around it stays and springs to the new size while only what is
    /// written on it changes. Each step keeps its own width: its lines must not wrap anew on every frame.
    private var content: some View {
        ZStack(alignment: .topLeading) {
            switch session.stage {
            case .looking: looking.frame(width: Self.width(.looking)).transition(Self.swap)
            case .offer: offer.frame(width: Self.width(.offer)).transition(Self.swap)
            case .guess: guess.frame(width: Self.width(.guess)).transition(Self.swap)
            case .talk: talk.frame(width: Self.width(.talk)).transition(Self.swap)
            }
        }
    }

    private static let swap = AnyTransition.asymmetric(insertion: .opacity.combined(with: .offset(y: 8)).animation(.easeOut(duration: 0.28).delay(0.08)),
                                                       removal: .opacity.animation(.easeOut(duration: 0.1)))

    // MARK: Steps

    private var looking: some View {
        HStack(spacing: 10) {
            AssistantMark(active: true)
            Text("화면 보는 중…").font(.system(size: 14, weight: .semibold))
            Spacer(minLength: 0)
            closeButton
        }
        .padding(14)
    }

    private var offer: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                AssistantMark(active: true)
                Text("도와줄게").font(.system(size: 16, weight: .bold))
                Spacer(minLength: 0)
            }
            HStack(spacing: 8) {
                answerButton("응", filled: true) { session.acceptOffer() }
                answerButton("아니", filled: false) { session.declineOffer() }
            }
        }
        .padding(14)
    }

    private var guess: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .top, spacing: 10) {
                AssistantMark(active: false)
                Group {
                    if session.wantsWords {
                        Text(session.situation.isEmpty ? "무슨 일이야? 편하게 말해 줘." : "아, 아니구나. 그럼 어떤 상황이야?")
                    } else {
                        Text("지금 상황 보니까 ") + Text(session.situation).bold().foregroundColor(Theme.accent) + Text(" 같은데 맞아?")
                    }
                }
                .font(.system(size: 14, weight: .medium))
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 3)
                Spacer(minLength: 0)
                closeButton
            }
            if let blind = session.blind { blindRow(blind) }
            if let problem = session.problem { problemRow(problem, retry: nil) }
            inputBox(placeholder: session.wantsWords ? "지금 상황을 적어 줘" : "더 설명할 게 있으면 여기에")
            if !session.wantsWords {
                HStack(spacing: 8) {
                    answerButton("응", filled: true) { session.guessIsRight() }
                    answerButton("아니", filled: false) { session.guessIsWrong() }
                }
            }
        }
        .padding(14)
    }

    private var talk: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                AssistantMark(active: session.busy, size: 22)
                Text("ATFM Assistant").font(.system(size: 12, weight: .semibold))
                Text(session.model.title)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Theme.accent.opacity(0.14)))
                    .contentTransition(.opacity)
                Spacer(minLength: 0)
                if session.dollars >= 0.001 {
                    Text(String(format: "약 $%.3f", session.dollars))
                        .font(.system(size: 10)).monospacedDigit().foregroundStyle(.tertiary)
                }
                closeButton
            }
            .background(WindowGrip())
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 8)

            ScrollViewReader { scroller in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(session.bubbles) { bubble in bubbleRow(bubble) }
                        if !session.activity.isEmpty { activityRow }
                        if let permission = session.permission { permissionCard(permission) }
                        if let problem = session.problem { problemRow(problem) { session.retry() } }
                        if !session.busy, session.problem == nil, session.bubbles.last?.role == .assistant { quickReplies }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 2)
                    .background(GeometryReader { geo in
                        Color.clear.onChange(of: geo.size.height, initial: true) { talkHeight = geo.size.height }
                    })
                }
                .scrollIndicators(.automatic)
                .frame(height: min(max(60, talkHeight), tallest - 150))
                .onChange(of: session.bubbles.last?.text) { scroller.scrollTo("end", anchor: .bottom) }
                .onChange(of: session.bubbles.count) { withAnimation(.easeOut(duration: 0.2)) { scroller.scrollTo("end", anchor: .bottom) } }
                .onChange(of: session.activity) { scroller.scrollTo("end", anchor: .bottom) }
                .onChange(of: session.permission?.id) { scroller.scrollTo("end", anchor: .bottom) }
                .onChange(of: session.busy) { scroller.scrollTo("end", anchor: .bottom) }
            }
            inputBox(placeholder: "더 물어보거나, 해 본 결과를 알려 줘")
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 12)
        }
    }

    // MARK: The conversation

    @ViewBuilder
    private func bubbleRow(_ bubble: AssistantSession.Bubble) -> some View {
        switch bubble.role {
        case .note:
            Text(bubble.text)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .multilineTextAlignment(.center)
        case .user:
            HStack {
                Spacer(minLength: 44)
                VStack(alignment: .trailing, spacing: 5) {
                    ForEach(bubble.pieces) { piece in
                        HStack(spacing: 5) {
                            if let image = piece.thumbnail {
                                Image(nsImage: image).resizable().scaledToFill().frame(width: 34, height: 24).clipShape(RoundedRectangle(cornerRadius: 4))
                            } else {
                                Image(systemName: piece.icon)
                            }
                            Text(piece.name).lineLimit(1).truncationMode(.middle)
                        }
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    }
                    Text(bubble.text.isEmpty && bubble.pieces.isEmpty ? "그건 아니야" : bubble.text)
                        .font(.system(size: 13))
                        .textSelection(.enabled)
                        .opacity(bubble.text.isEmpty && !bubble.pieces.isEmpty ? 0 : 1)
                        .frame(height: bubble.text.isEmpty && !bubble.pieces.isEmpty ? 0 : nil)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.accent.opacity(scheme == .dark ? 0.30 : 0.18)))
            }
        case .assistant:
            VStack(alignment: .leading, spacing: 7) {
                ForEach(Array(AnswerPart.split(bubble.text).enumerated()), id: \.offset) { _, part in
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
                if !bubble.sources.isEmpty {
                    Text(MarkdownLite.sourcesLine(bubble.sources, accent: Theme.accent))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func codeBlock(_ code: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                Text(code).font(.system(size: 11.5, design: .monospaced)).textSelection(.enabled).fixedSize()
            }
            Button {
                actions.copy(code)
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

    private var activityRow: some View {
        HStack(spacing: 7) {
            ProgressView().controlSize(.mini)
            Text(session.activity).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private var quickReplies: some View {
        HStack(spacing: 6) {
            chip("해결됐어", "checkmark") { center.end(session, solved: true) }
            chip("해 봤는데 안 돼", "arrow.counterclockwise") { session.say("말한 대로 해 봤는데 안 돼. 지금 화면을 다시 보고 알려 줘.") }
            chip("다른 방법", "arrow.triangle.branch") { session.say("다른 방법은 없어?") }
            Spacer(minLength: 0)
        }
        .padding(.top, 2)
    }

    private func permissionCard(_ permission: AssistantSession.Permission) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("내가 대신 마우스와 키보드를 움직일까?", systemImage: "cursorarrow.rays").font(.system(size: 12, weight: .semibold))
            Text(permission.plan).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("하는 동안 마우스나 키보드를 건드리면 바로 멈춰. 결제, 보내기, 지우기, 비밀번호 입력은 하지 않아.")
                .font(.system(size: 11)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                answerButton("허락", filled: true) { session.settlePermission(true) }
                answerButton("아니", filled: false) { session.settlePermission(false) }
            }
        }
        .padding(11)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.accent.opacity(0.10)))
    }

    private func problemRow(_ text: String, retry: (() -> Void)?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let retry { Button("다시 시도", action: retry).buttonStyle(.plain).foregroundStyle(Theme.accent) }
        }
        .font(.system(size: 12))
    }

    private func blindRow(_ blind: AssistantSession.Blind) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Image(systemName: "eye.slash")
            switch blind {
            case .notAllowed: Text("화면 기록 권한이 없어서 화면은 못 봤어.")
            case .secret: Text("비밀번호 입력칸이 열려 있어서 화면은 안 봤어.")
            case .failed: Text("화면을 찍지 못했어.")
            }
            Spacer(minLength: 0)
            if blind == .notAllowed {
                Button("설정 열기") { if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") { NSWorkspace.shared.open(url) } }
                    .buttonStyle(.plain).foregroundStyle(Theme.accent)
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
    }

    // MARK: Typing

    private func inputBox(placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if !session.attachments.isEmpty || session.loadingAttachments > 0 { attachmentRow }
            if let problem = session.attachmentProblem { Text(problem).font(.system(size: 11)).foregroundStyle(.orange) }
            let links = session.links
            if !links.isEmpty {
                HStack(spacing: 6) {
                    ForEach(links, id: \.self) { host in
                        Label(host, systemImage: "link").font(.system(size: 10.5)).foregroundStyle(Theme.accent).lineLimit(1)
                    }
                }
            }
            HStack(alignment: .bottom, spacing: 8) {
                Menu {
                    Button { actions.chooseFiles() } label: { Label("이미지 · 영상 · 파일…", systemImage: "paperclip") }
                    Button { actions.captureRegion() } label: { Label("화면 일부 찍기", systemImage: "rectangle.dashed") }
                    Button { actions.pasteAnything() } label: { Label("클립보드에서 붙여넣기 (링크 · 이미지)", systemImage: "doc.on.clipboard") }
                } label: {
                    Image(systemName: "plus.circle").font(.system(size: 17)).foregroundStyle(.secondary)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help("첨부하기 — 여기로 끌어다 놓아도 돼요")
                TextField(placeholder, text: $session.draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .lineLimit(1...5)
                    .focused($typing)
                    .onSubmit { if session.hasWords { session.send() } else if session.stage == .guess, !session.wantsWords { session.guessIsRight() } }
                    .padding(.bottom, 1)
                if session.busy {
                    Button { session.stopAnswer() } label: { Image(systemName: "stop.circle.fill").font(.system(size: 19)).foregroundStyle(.red) }
                        .buttonStyle(.plain).help("멈추기 (Esc)")
                } else if session.hasWords || session.stage == .talk || session.wantsWords {
                    Button { session.send() } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 19)).foregroundStyle(session.canSend ? Theme.accent : Color.secondary)
                    }
                    .buttonStyle(.plain).disabled(!session.canSend).help("보내기 (Return)")
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.chipFill(scheme)))
    }

    private var attachmentRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(session.attachments) { attachment in
                    HStack(spacing: 5) {
                        if let image = attachment.thumbnail {
                            Image(nsImage: image).resizable().scaledToFill().frame(width: 30, height: 22).clipShape(RoundedRectangle(cornerRadius: 4))
                        } else {
                            Image(systemName: attachment.icon).foregroundStyle(.secondary)
                        }
                        Text(attachment.name).lineLimit(1).truncationMode(.middle).frame(maxWidth: 110)
                        Button { session.detach(attachment.id) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary) }
                            .buttonStyle(.plain)
                    }
                    .font(.system(size: 11))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.chipFill(scheme)))
                }
                if session.loadingAttachments > 0 { ProgressView().controlSize(.small) }
            }
        }
    }

    // MARK: Pieces

    private var closeButton: some View {
        Button { center.end(session) } label: {
            Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(.secondary)
                .frame(width: 20, height: 20)
                .background(Circle().fill(Theme.chipFill(scheme)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("닫기")
    }

    private func answerButton(_ title: String, filled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(filled ? Color.white : Color.primary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(filled ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.chipFill(scheme))))
                .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(PressableStyle())
    }

    private func chip(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.system(size: 11, weight: .medium))
                .labelStyle(.titleAndIcon)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Capsule().fill(Theme.chipFill(scheme)))
                .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
    }
}

private struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// The assistant's face: a spark in a soft disc that breathes while it is at work.
struct AssistantMark: View {
    var active: Bool
    var size: CGFloat = 28

    var body: some View {
        ZStack {
            Circle().fill(LinearGradient(colors: [Theme.accent, Theme.accent.opacity(0.62)], startPoint: .topLeading, endPoint: .bottomTrailing))
            Image(systemName: "sparkle")
                .font(.system(size: size * 0.5, weight: .bold))
                .foregroundStyle(.white)
                .symbolEffect(.pulse, options: .repeating, isActive: active)
        }
        .frame(width: size, height: size)
    }
}

/// An answer in pieces: running text, and code set apart with ``` fences.
enum AnswerPart: Equatable {
    case words(String), code(String)

    static func split(_ text: String) -> [AnswerPart] {
        var parts: [AnswerPart] = [], lines: [Substring] = [], inCode = false
        func close() {
            let body = lines.joined(separator: "\n").trimmingCharacters(in: inCode ? .newlines : .whitespacesAndNewlines)
            if !body.isEmpty { parts.append(inCode ? .code(body) : .words(body)) }
            lines = []
        }
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                close()
                inCode.toggle()
            } else {
                lines.append(line)
            }
        }
        close()
        return parts
    }
}

struct AssistantBannerView: View {
    let state: AssistantBannerText

    var body: some View {
        HStack(spacing: 9) {
            AssistantMark(active: true, size: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text("Claude가 대신 하는 중 · \(state.text)").font(.system(size: 12, weight: .semibold)).lineLimit(1)
                Text("마우스나 키보드를 건드리면 바로 멈춰요").font(.system(size: 10.5)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(CardGlass(radius: 15))
        .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(Theme.accent.opacity(0.5), lineWidth: 1))
        .offset(y: state.isShown ? 0 : -24)
        .opacity(state.isShown ? 1 : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }
}
