import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
final class PhoneToastState {
    fileprivate(set) var tallest: CGFloat = 560
}

/// The cards in the corner of the screen: a notification that just arrived, a call, a phone that asks to pair.
/// The window is a clear sheet as large as the stack can get; clicks beside the cards fall through it.
/// It never takes the keyboard by itself — only when somebody clicks into the answer field of a card.
@MainActor
final class PhoneToastController {
    static let width: CGFloat = 340
    static let margin: CGFloat = 30         // room for the shadows

    let state = PhoneToastState()
    private let center: PhoneCenter
    private var panel: BubblePanel?
    private var closing: DispatchWorkItem?
    private var corner: PhoneCorner?

    var appearance: NSAppearance? {
        didSet { panel?.appearance = appearance }
    }

    init(center: PhoneCenter) {
        self.center = center
        center.toastsChanged = { [weak self] in self?.update() }
        // Somebody pressed "답장": only now does a card take the keyboard (never in a debug run).
        center.keyboardWanted = { [weak self] in
            guard !PhoneCenter.scratch, let panel = self?.panel, panel.isVisible, !panel.isKeyWindow else { return }
            panel.makeKey()
        }
    }

    private func update() {
        if center.toasts.isEmpty {
            guard let panel, panel.isVisible, closing == nil else { return }
            let work = DispatchWorkItem { [weak self] in
                self?.panel?.orderOut(nil)
                self?.closing = nil
            }
            closing = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)       // the last card has to fade first
            return
        }
        closing?.cancel()
        closing = nil
        let panel = self.panel ?? makePanel()
        if !panel.isVisible || corner != center.corner { place(panel) }
        panel.orderFrontRegardless()
    }

    private func place(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]
        let visible = screen.visibleFrame
        let corner = center.corner
        self.corner = corner
        state.tallest = min(600, visible.height - 60)
        let size = NSSize(width: Self.width + Self.margin * 2, height: state.tallest + Self.margin * 2)
        let x = corner.isRight ? visible.maxX - size.width + Self.margin - 14 : visible.minX - Self.margin + 14
        // At the top the assistant's own card and the system's banners come first: the stack starts below the menu bar's row of them.
        let y = corner.isTop ? visible.maxY - size.height + Self.margin - 12 : visible.minY - Self.margin + 14
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: false)
        if PhoneCenter.scratch { panel.setFrameOrigin(NSPoint(x: -20_000, y: -20_000)) }        // a debug run stays off the user's screen
    }

    private func makePanel() -> BubblePanel {
        let panel = BubblePanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 600),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false                 // drawn with the cards
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true     // a click on a button does not take the keyboard; a click into a field does
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.appearance = appearance
        panel.onCancel = { [weak self] in self?.escape() }
        let hosting = PhoneToastHostingView(rootView: PhoneToastStack(center: center, state: state))
        hosting.sizingOptions = []
        panel.contentView = hosting
        self.panel = panel
        return panel
    }

    /// Esc while typing an answer: the newest card that is not a call goes away, and the keyboard goes back.
    private func escape() {
        if let toast = center.toasts.first(where: { $0.id != "call" }) { center.dropToast(toast.id) }
        guard let panel, panel.isKeyWindow else { return }
        panel.orderOut(nil)
        if !center.toasts.isEmpty { panel.orderFrontRegardless() }
    }

    /// The cards as drawn, without showing them: the window is laid out beyond every display.
    func debugSnapshot(to path: String) {
        guard PhoneCenter.scratch, let view = panel?.contentView else { return }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}

private final class PhoneToastHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
