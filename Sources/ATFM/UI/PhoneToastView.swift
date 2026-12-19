import SwiftUI

/// The stack of cards, newest nearest the corner.
struct PhoneToastStack: View {
    let center: PhoneCenter
    let state: PhoneToastState

    var body: some View {
        let corner = center.corner
        let toasts = corner.isTop ? center.toasts : center.toasts.reversed()
        VStack(alignment: corner.isRight ? .trailing : .leading, spacing: 10) {
            if !corner.isTop { Spacer(minLength: 0) }
            ForEach(toasts) { toast in
                PhoneToastCard(toast: toast, center: center)
                    .transition(.asymmetric(insertion: .move(edge: corner.isRight ? .trailing : .leading).combined(with: .opacity),
                                            removal: .opacity.combined(with: .scale(scale: 0.94))))
            }
            if corner.isTop { Spacer(minLength: 0) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: Alignment(horizontal: corner.isRight ? .trailing : .leading, vertical: corner.isTop ? .top : .bottom))
        .padding(PhoneToastController.margin)
        .animation(.spring(response: 0.4, dampingFraction: 0.82), value: center.toasts)
    }
}

/// The picture that came with a notification, or the first letter of the app's name on a color of its own.
struct PhoneAppIcon: View {
    let center: PhoneCenter
    let notice: PhoneNotice
    var size: CGFloat = 30

    var body: some View {
        let _ = center.iconCount            // drawn again when a picture arrives
        if let hash = notice.iconHash, let image = center.icons[hash] {
            Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                .fill(Self.color(notice.app).gradient)
                .frame(width: size, height: size)
                .overlay(Text(String(notice.app.prefix(1))).font(.system(size: size * 0.48, weight: .semibold, design: .rounded)).foregroundStyle(.white))
        }
    }

    /// The same app, the same color, every time.
    static func color(_ app: String) -> Color {
        let sum = app.unicodeScalars.reduce(UInt32(7)) { ($0 &* 31) &+ $1.value }
        return Color(hue: Double(sum % 360) / 360, saturation: 0.55, brightness: 0.78)
    }
}

/// What a card stands on: clear Liquid Glass on macOS 26, the material it always had before that.
struct PhoneToastBacking: View {
    @State private var settings = GlassSettings.shared

    var body: some View {
        if settings.isGlass {
            GlassFill(shape: RoundedRectangle(cornerRadius: 16, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.regularMaterial)
        }
    }
}

struct PhoneToastCard: View {
    let toast: PhoneToast
    let center: PhoneCenter
    @State private var hovered = false
    @State private var answering = false
    @State private var answer = ""
    @FocusState private var typing: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        content
            .padding(12)
            .frame(width: PhoneToastController.width, alignment: .leading)
            .background(PhoneToastBacking())
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.cardStroke(scheme), lineWidth: 1).allowsHitTesting(false))
            .modifier(CardShadow(radius: 16, color: .black.opacity(scheme == .dark ? 0.45 : 0.18), blur: 14, y: 6))
            .overlay(alignment: .topTrailing) {
                if hovered, canClose {
                    Button { center.dropToast(toast.id) } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary)
                            .frame(width: 20, height: 20).background(Circle().fill(Theme.chipFill(scheme)))
                    }
                    .buttonStyle(.plain).padding(8).help("카드 닫기")
                }
            }
            .onHover { hovered = $0 }
    }

    private var canClose: Bool {
        if case .pairing = toast.kind { return false }
        return true
    }

    @ViewBuilder private var content: some View {
        switch toast.kind {
        case .notice(let id):
            if let notice = center.book.notice(id) { noticeCard(notice) }
        case .call:
            if let call = center.calls.current { callCard(call) }
        case .pairing(let id):
            if let device = center.devices.first(where: { $0.id == id }) { pairingCard(device) }
        case .word(let symbol, let title, let text):
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: symbol).font(.system(size: 18, weight: .medium)).foregroundStyle(Theme.accent).frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: .semibold))
                    Text(text).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
        }
    }

    // MARK: A notification

    private func noticeCard(_ notice: PhoneNotice) -> some View {
        let hides = center.cardsHideText
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                PhoneAppIcon(center: center, notice: notice)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(notice.app).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                        Text("· 폰").font(.system(size: 11)).foregroundStyle(.tertiary)
                    }
                    if hides {
                        Text("새 알림").font(.system(size: 13, weight: .semibold))
                    } else {
                        if !notice.title.isEmpty { Text(notice.title).font(.system(size: 13, weight: .semibold)).lineLimit(1) }
                        if !notice.text.isEmpty { Text(notice.text).font(.system(size: 12)).foregroundStyle(.primary.opacity(0.85)).lineLimit(3).fixedSize(horizontal: false, vertical: true) }
                    }
                }
                Spacer(minLength: 12)
            }
            if answering {
                HStack(spacing: 6) {
                    TextField("답장", text: $answer, axis: .vertical)
                        .textFieldStyle(.plain).font(.system(size: 12)).lineLimit(1...3)
                        .focused($typing)
                        .onSubmit { send(notice) }
                    Button { send(notice) } label: {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 18))
                            .foregroundStyle(answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? Color.secondary.opacity(0.5) : Theme.accent)
                    }
                    .buttonStyle(.plain).disabled(answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Theme.chipFill(scheme)))
            } else if !hides, hovered || toast.until == nil {
                HStack(spacing: 6) {
                    if notice.canReply {
                        chip("답장", "arrowshape.turn.up.left") {
                            answering = true
                            center.hold(toast.id, true)
                            DispatchQueue.main.async { typing = true }
                        }
                    }
                    if notice.isClearable || notice.isLocal { chip("폰에서도 지우기", "trash") { center.dismiss(notice.id) } }
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func send(_ notice: PhoneNotice) {
        guard !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        center.reply(notice.id, answer)
        answer = ""
        answering = false
    }

    private func chip(_ title: String, _ symbol: String, strong: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.system(size: 11, weight: .medium)).labelStyle(.titleAndIcon)
                .foregroundStyle(strong ? Color.white : Color.primary)
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(Capsule().fill(strong ? Theme.accent : Theme.chipFill(scheme)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: A call

    private func callCard(_ call: PhoneCall) -> some View {
        let hides = center.cardsHideText
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 11) {
                PhoneCallFace(call: call, size: 40, hides: hides)
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.title(call.state)).font(.system(size: 11, weight: .medium)).foregroundStyle(call.state == .missed ? Color.orange : Color.secondary)
                    Text(hides ? "전화" : call.who).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    if !hides, let detail = call.detail { Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer(minLength: 12)
            }
            if call.state == .ringing {
                HStack(spacing: 6) {
                    if center.ringerMuted {
                        Label("벨소리를 껐어요", systemImage: "bell.slash.fill").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    } else {
                        chip("벨소리 끄기", "bell.slash", strong: true) { center.muteRinger() }
                    }
                    Spacer(minLength: 0)
                    Text("받는 건 폰에서").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                }
            }
        }
    }

    static func title(_ state: PhoneCall.State) -> String {
        switch state {
        case .ringing: return "전화가 오고 있어요"
        case .talking: return "통화 중"
        case .missed: return "부재중 전화"
        }
    }

    // MARK: A phone asks to pair

    private func pairingCard(_ device: PhoneDevice) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "smartphone").font(.system(size: 20, weight: .medium)).foregroundStyle(Theme.accent).frame(width: 30, height: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text("폰이 연결을 요청했어요").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    Text(device.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            if case .asking(let code) = device.pairing, !code.isEmpty {
                HStack(spacing: 8) {
                    Text(code).font(.system(size: 20, weight: .semibold, design: .monospaced)).tracking(2).textSelection(.enabled)
                    Text("폰에 보이는 코드와 같을 때만 수락하세요").font(.system(size: 10.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack(spacing: 6) {
                Spacer(minLength: 0)
                chip("거절", "xmark") { center.reject(device.id) }
                chip("수락", "checkmark", strong: true) { center.accept(device.id) }
            }
        }
    }
}

/// The caller's picture from the phone's contacts, or a handset.
struct PhoneCallFace: View {
    let call: PhoneCall
    var size: CGFloat = 40
    var hides = false

    var body: some View {
        if !hides, let data = call.photo, let image = NSImage(data: data) {
            Image(nsImage: image).resizable().scaledToFill().frame(width: size, height: size).clipShape(Circle())
        } else {
            Circle().fill((call.state == .missed ? Color.orange : Color.green).gradient).frame(width: size, height: size)
                .overlay(Image(systemName: call.state == .missed ? "phone.down.fill" : "phone.fill").font(.system(size: size * 0.42, weight: .semibold)).foregroundStyle(.white))
        }
    }
}
