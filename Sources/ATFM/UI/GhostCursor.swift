import SwiftUI

/// What the drawn cursor shows.
@MainActor
@Observable
final class GhostCursorModel {
    /// Counts up with every press, so that each one sets off its own ripple.
    var presses = 0
}

/// The assistant's own cursor, drawn over the window it works in: an arrow with its name, and a ripple when it
/// presses. Only a picture — it takes no clicks and is never in what the assistant itself sees.
struct GhostCursorView: View {
    let model: GhostCursorModel
    /// The ring has spread and faded: how it rests between presses.
    @State private var spent = true

    static let size = CGSize(width: 96, height: 46)
    /// Where the arrow's tip is, from the top left.
    static let tip = CGPoint(x: 12, y: 10)
    private static let tint = Color(red: 0.85, green: 0.47, blue: 0.34)

    var body: some View {
        ZStack(alignment: .topLeading) {
            Circle()
                .stroke(Self.tint.opacity(spent ? 0 : 0.9), lineWidth: 2)
                .frame(width: 22, height: 22)
                .scaleEffect(spent ? 1.9 : 0.4)
                .offset(x: Self.tip.x - 11, y: Self.tip.y - 11)
            Arrow()
                .fill(Self.tint)
                .overlay(Arrow().stroke(.white, style: StrokeStyle(lineWidth: 1.4, lineJoin: .round)))
                .frame(width: 15, height: 20)
                .offset(x: Self.tip.x, y: Self.tip.y)
                .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
            Text("Claude")
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Capsule().fill(Self.tint))
                .overlay(Capsule().strokeBorder(.white.opacity(0.85), lineWidth: 0.8))
                .offset(x: Self.tip.x + 13, y: Self.tip.y + 16)
                .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
        }
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .onChange(of: model.presses) {
            spent = false
            withAnimation(.easeOut(duration: 0.45)) { spent = true }
        }
        .accessibilityHidden(true)
    }

    /// The usual pointer arrow, tip at the top left.
    private struct Arrow: Shape {
        func path(in rect: CGRect) -> Path {
            var path = Path()
            let w = rect.width, h = rect.height
            path.move(to: CGPoint(x: 0, y: 0))
            path.addLine(to: CGPoint(x: 0, y: h * 0.82))
            path.addLine(to: CGPoint(x: w * 0.30, y: h * 0.64))
            path.addLine(to: CGPoint(x: w * 0.52, y: h))
            path.addLine(to: CGPoint(x: w * 0.72, y: h * 0.92))
            path.addLine(to: CGPoint(x: w * 0.50, y: h * 0.58))
            path.addLine(to: CGPoint(x: w * 0.92, y: h * 0.58))
            path.closeSubpath()
            return path
        }
    }
}

/// The window the drawn cursor lives in.
@MainActor
final class GhostCursor {
    static let shared = GhostCursor()
    private var panel: NSPanel?
    private let model = GhostCursorModel()

    /// `point` in global points from the top left of the main display; nil takes the cursor away.
    func show(at point: CGPoint?, pressed: Bool) {
        guard let point, let main = NSScreen.screens.first else {
            panel?.orderOut(nil)
            return
        }
        let panel = self.panel ?? make()
        self.panel = panel
        let size = GhostCursorView.size, tip = GhostCursorView.tip
        let origin = NSPoint(x: point.x - tip.x, y: main.frame.maxY - point.y - (size.height - tip.y))
        if panel.isVisible {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrameOrigin(origin)
            }
        } else {
            panel.setFrameOrigin(origin)
            panel.orderFrontRegardless()
        }
        if pressed { model.presses += 1 }
    }

    private func make() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: GhostCursorView.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.contentView = NSHostingView(rootView: GhostCursorView(model: model))
        return panel
    }
}
