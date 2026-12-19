import AppKit
import Observation
import SwiftUI

/// The window of the live bar, at the top of the screen in the middle.
///
/// The window is only ever as large as what is drawn in it (plus a rim for the shadow): a clear window takes
/// every click inside its frame, so a large clear sheet around the bar would swallow the clicks meant for
/// whatever lies under it — a permission dialog, a tab, a toolbar. It also stays below the system's dialogs.
///
/// It takes the keyboard only while the user is typing into it, and gives it back afterwards. While Claude has
/// the mouse, the window lets clicks through: the bar is left out of the pictures Claude sees, so it may
/// well want to press something that lies under it — and whoever reaches for the stop button has stopped the
/// work already by moving the mouse.
@MainActor
final class LiveBarController {
    static let margin: CGFloat = 16          // room for the shadow and the spring

    let state = LiveBarState()
    private let talk: LiveTalk
    private var panel: BubblePanel?
    private var wasAwake = false
    private var hiding: DispatchWorkItem?
    /// What the bar measures now, and what the window is sized for (it grows at once and shrinks a little later,
    /// so that what is leaving can fade out first).
    private var content = CGSize(width: 150, height: 30)
    private var shown = CGSize(width: 150, height: 30)
    private var shrinking: DispatchWorkItem?
    /// Where the bar hangs from: the middle of its top edge, in screen points.
    private var top = NSPoint.zero
    /// The size the bar's view wants to be drawn at, rim included.
    private var ideal: (() -> NSSize)?
    /// Which way the size came in, for the checks.
    private var sizedBy = (view: 0, ideal: 0, asked: 0)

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
        watchSize()
    }

    /// Follows what changes how large the bar is drawn. The view reports its size too (see `LiveBarRoot`), but the
    /// window does not wait to be told: it asks.
    private func watchSize() {
        withObservationTracking {
            _ = talk.phase
            _ = talk.isTyping
            _ = talk.said
            _ = talk.reply
            _ = talk.question
            _ = talk.note
            _ = talk.mic
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.measureSoon()
                    self?.watchSize()
                }
            }
        }
    }

    private func measureSoon() {
        measure()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in MainActor.assumeIsolated { self?.measure() } }
    }

    /// Asks the bar how large it wants to be drawn, and sizes the window for that.
    private func measure() {
        guard let wish = ideal?(), wish.width > Self.margin * 2 + 1, wish.height > Self.margin * 2 + 1, wish.width < 4000, wish.height < 4000 else { return }
        sizedBy.asked += 1
        contentSized(CGSize(width: wish.width - Self.margin * 2, height: wish.height - Self.margin * 2))
    }

    /// The view measured itself.
    func viewSized(_ size: CGSize) {
        sizedBy.view += 1
        contentSized(size)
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
        let through = talk.phase == .working
        if panel.ignoresMouseEvents != through { panel.ignoresMouseEvents = through }
        if !panel.isVisible { panel.orderFrontRegardless() }
        measureSoon()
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
        top = NSPoint(x: visible.midX, y: visible.maxY - 6)
        fit()
    }

    private func contentSized(_ size: CGSize) {
        guard size.width > 1, size.height > 1 else { return }
        content = size
        shrinking?.cancel()
        shrinking = nil
        let grown = CGSize(width: max(shown.width, size.width), height: max(shown.height, size.height))
        if grown != shown {
            shown = grown
            fit()
        }
        guard shown != content else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.shrinking = nil
            self.shown = self.content
            self.fit()
        }
        shrinking = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// The window around what is drawn, hanging from `top`.
    private func fit() {
        guard let panel else { return }
        let size = NSSize(width: ceil(shown.width) + Self.margin * 2, height: ceil(shown.height) + Self.margin * 2)
        let origin = AssistantCenter.scratch ? NSPoint(x: -20_000, y: -20_000)          // a debug run stays off the user's screen
            : NSPoint(x: (top.x - size.width / 2).rounded(), y: (top.y + Self.margin - size.height).rounded())
        let frame = NSRect(origin: origin, size: size)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    /// The window's frame and the bar's own size, for the checks.
    var debugGeometry: (window: NSRect, content: CGSize, level: Int, through: Bool)? {
        panel.map { ($0.frame, content, $0.level.rawValue, $0.ignoresMouseEvents) }
    }

    private func makePanel() -> BubblePanel {
        let panel = BubblePanel(contentRect: NSRect(x: 0, y: 0, width: 150 + Self.margin * 2, height: 30 + Self.margin * 2),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        // Above the apps' windows and panels, below alerts and the system's permission dialogs: those must always be reachable.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.modalPanel.rawValue - 1)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false                 // drawn with the bar: the system's would lag behind the spring
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.appearance = appearance
        panel.onCancel = { [weak self] in self?.escape() }
        let hosting = LiveHostingView(rootView: LiveBarRoot(state: state, talk: talk, actions: self))
        // The view says how large it wants to be and the window decides (`measure`): the wish itself must not push the window around.
        hosting.sizingOptions = [.intrinsicContentSize]
        for axis in [NSLayoutConstraint.Orientation.horizontal, .vertical] {
            hosting.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: axis)
            hosting.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: axis)
        }
        hosting.onIdeal = { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated {
                self?.sizedBy.ideal += 1
                self?.measure()
            } }
        }
        ideal = { [weak hosting] in hosting?.intrinsicContentSize ?? .zero }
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
        func log(_ when: String) {
            guard let geometry = debugGeometry else { return }
            NSLog("ATFM live bar (%@): window %.0f × %.0f for a bar of %.0f × %.0f, level %d, clicks through %d, sized by view %d · wish changed %d · asked %d", when,
                  geometry.window.width, geometry.window.height, geometry.content.width, geometry.content.height, geometry.level, geometry.through ? 1 : 0,
                  sizedBy.view, sizedBy.ideal, sizedBy.asked)
        }
        log("as it was")
        // The window shrinks half a second after the bar does; a picture does not wait for that.
        measure()
        shrinking?.cancel()
        shrinking = nil
        shown = content
        fit()
        view.layoutSubtreeIfNeeded()
        log("for the picture")
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}

/// The first click on the bar already counts, although another app is in front.
private final class LiveHostingView<Content: View>: NSHostingView<Content> {
    /// The size the view wants to be drawn at has changed.
    var onIdeal: (() -> Void)?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func invalidateIntrinsicContentSize() {
        super.invalidateIntrinsicContentSize()
        onIdeal?()
    }
}
