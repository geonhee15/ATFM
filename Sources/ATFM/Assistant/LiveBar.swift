import AppKit
import Observation
import SwiftUI

/// The window of the live bar: a clear sheet at the top of the screen, in the middle, with the bar drawn
/// inside it. Clicks beside the bar fall through the clear part to whatever is below.
///
/// It takes the keyboard only while the user is typing into it, and gives it back afterwards. While Claude has
/// the mouse, the whole sheet lets clicks through: the bar is left out of the pictures Claude sees, so it may
/// well want to press something that lies under it — and whoever reaches for the stop button has stopped the
/// work already by moving the mouse.
@MainActor
final class LiveBarController {
    static let margin: CGFloat = 30          // room for the shadow and the spring

    let state = LiveBarState()
    private let talk: LiveTalk
    private var panel: BubblePanel?
    private var wasAwake = false
    private var hiding: DispatchWorkItem?

    var appearance: NSAppearance? { didSet { panel?.appearance = appearance } }
    /// Opens the ATFM Assistant tab.
    var openSettings: (() -> Void)?
    var copy: ((String) -> Void)?

    init(talk: LiveTalk) {
        self.talk = talk
        talk.changed = { [weak self] in self?.update() }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self, let panel = self.panel, panel.isVisible { self.place(panel) } }
        }
    }

    func start() {
        update()
        watch()
    }

    /// Follows what the bar's window depends on.
    private func watch() {
        withObservationTracking {
            _ = talk.phase
            _ = talk.stays
            _ = talk.isTyping
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.update()
                    self?.watch()
                }
            }
        }
    }

    private func update() {
        guard talk.isOnScreen else {
            guard state.isShown || panel?.isVisible == true else { return }
            withAnimation(.easeIn(duration: 0.18)) { state.isShown = false }
            let work = DispatchWorkItem { [weak self] in
                self?.panel?.orderOut(nil)
                self?.hiding = nil
            }
            hiding = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
            wasAwake = false
            return
        }
        hiding?.cancel()
        hiding = nil
        let panel = self.panel ?? makePanel()
        // It goes to the screen the user is on when it wakes, and stays there.
        if !panel.isVisible || (talk.isAwake && !wasAwake) { place(panel) }
        wasAwake = talk.isAwake
        panel.ignoresMouseEvents = talk.phase == .working
        if !panel.isVisible { panel.orderFrontRegardless() }
        if !state.isShown {
            // The first frame is drawn with the bar tucked away; then it springs out.
            DispatchQueue.main.async { [state] in
                withAnimation(.spring(response: 0.46, dampingFraction: 0.76)) { state.isShown = true }
            }
        }
        if talk.isTyping, talk.phase != .working { takeKeyboard() } else { returnKeyboard() }
    }

    private func takeKeyboard() {
        guard !AssistantCenter.scratch else { return }          // a debug run never takes the keyboard from the user
        if panel?.isKeyWindow == false { panel?.makeKey() }
    }

    private func returnKeyboard() {
        guard let panel, panel.isKeyWindow else { return }
        panel.orderOut(nil)                     // the window that had the keyboard before gets it back
        panel.orderFrontRegardless()
    }

    private func place(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]
        let visible = screen.visibleFrame
        state.tallest = min(460, visible.height - 60)
        let size = NSSize(width: LiveBarView.width + Self.margin * 2, height: state.tallest + Self.margin * 2)
        panel.setFrame(NSRect(x: visible.midX - size.width / 2, y: visible.maxY - size.height + Self.margin - 6, width: size.width, height: size.height), display: false)
        if AssistantCenter.scratch { panel.setFrameOrigin(NSPoint(x: -20_000, y: -20_000)) }        // a debug run stays off the user's screen
    }

    private func makePanel() -> BubblePanel {
        let panel = BubblePanel(contentRect: NSRect(x: 0, y: 0, width: 500, height: 480),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false                 // drawn with the bar: the system's would lag behind the spring
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.appearance = appearance
        panel.onCancel = { [weak self] in self?.escape() }
        let hosting = LiveHostingView(rootView: LiveBarRoot(state: state, talk: talk, actions: self))
        hosting.sizingOptions = []
        panel.contentView = hosting
        self.panel = panel
        return panel
    }

    /// Esc while the bar has the keyboard: what is running stops; otherwise the keyboard goes back.
    private func escape() {
        if talk.isBusy { talk.stop() } else { talk.endTyping() }
    }

    func openMicrophoneSettings() {
        guard !AssistantCenter.scratch, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: Debug

    /// The bar as drawn, without showing it: the window is laid out beyond every display.
    func debugSnapshot(to path: String) {
        guard AssistantCenter.scratch, let view = panel?.contentView else { return }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}

/// The first click on the bar already counts, although another app is in front.
private final class LiveHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
