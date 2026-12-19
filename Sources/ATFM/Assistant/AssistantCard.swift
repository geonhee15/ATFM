import AppKit
import Observation
import SwiftUI

/// What the card's window tells its view: whether the card is there, and how tall it may grow.
@MainActor
@Observable
final class AssistantCardState {
    fileprivate(set) var session: AssistantSession?
    fileprivate(set) var isShown = false
    fileprivate(set) var tallest: CGFloat = 600
    fileprivate(set) var dropTargeted = false
}

/// The little card at the top right where the assistant speaks. The window is a clear sheet as large as the
/// card can get; the card itself is drawn — and springs from size to size — inside it, so nothing has to be
/// resized while it moves. Clicks outside the card fall through the clear part to whatever is below.
///
/// It never takes the keyboard by itself when Claude speaks up unasked: only after "응", or after ⌘F1.
@MainActor
final class AssistantCardController {
    static let width: CGFloat = 400
    static let margin: CGFloat = 34          // room for the shadow and the little overshoot of the spring

    let state = AssistantCardState()
    private let center: AssistantCenter
    private var panel: BubblePanel?
    private var banner: NSPanel?
    private let bannerText = AssistantBannerText()
    private var keyMonitor: Any?
    private var closing: DispatchWorkItem?
    private var selector: RegionSelector?
    private var inControl = false

    var appearance: NSAppearance? {
        didSet { panel?.appearance = appearance; banner?.appearance = appearance }
    }

    init(center: AssistantCenter) {
        self.center = center
        center.cardChanged = { [weak self] in self?.update() }
        center.bannerChanged = { [weak self] on, text in self?.showBanner(on, text) }
    }

    // MARK: The card

    private func update() {
        if let session = center.session {
            closing?.cancel()
            closing = nil
            let panel = self.panel ?? makePanel()
            let isNew = state.session !== session
            if isNew {
                place(panel)
                state.session = session
            }
            if !inControl { panel.orderFrontRegardless() }
            if !state.isShown {
                // The first frame is drawn with the card tucked away; then it springs out.
                DispatchQueue.main.async { [state] in
                    withAnimation(.spring(response: 0.46, dampingFraction: 0.74)) { state.isShown = true }
                }
            }
            if session.stage == .guess || session.stage == .talk { takeKeyboard() }
            watchKeys(true)
        } else {
            guard state.isShown || state.session != nil else { return }
            watchKeys(false)
            withAnimation(.easeIn(duration: 0.2)) { state.isShown = false }
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.state.session = nil
                self.panel?.orderOut(nil)
                self.closing = nil
            }
            closing = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.26, execute: work)
        }
    }

    private func takeKeyboard() {
        guard !AssistantCenter.scratch else { return }          // a debug run never takes the keyboard from the user
        if panel?.isKeyWindow == false { panel?.makeKey() }
    }

    private func place(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]
        let visible = screen.visibleFrame
        state.tallest = min(620, visible.height - 40)
        let size = NSSize(width: Self.width + Self.margin * 2, height: state.tallest + Self.margin * 2)
        panel.setFrame(NSRect(x: visible.maxX - size.width + Self.margin - 14, y: visible.maxY - size.height + Self.margin - 12,
                              width: size.width, height: size.height), display: false)
        if AssistantCenter.scratch { panel.setFrameOrigin(NSPoint(x: -20_000, y: -20_000)) }        // a debug run stays off the user's screen
    }

    private func makePanel() -> BubblePanel {
        let panel = BubblePanel(contentRect: NSRect(x: 0, y: 0, width: 400, height: 600),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false                 // drawn with the card: the system's would lag behind the spring
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.appearance = appearance
        panel.onCancel = { [weak self] in self?.escape() }
        let hosting = CardHostingView(rootView: AssistantCardRoot(state: state, center: center, actions: self))
        hosting.sizingOptions = []
        panel.contentView = hosting
        self.panel = panel
        return panel
    }

    /// Esc: an offer or a question goes away, a running answer stops, and a conversation just gives the keyboard back.
    private func escape() {
        guard let session = center.session else { return }
        switch session.stage {
        case .offer: session.declineOffer()
        case .looking, .guess: center.end(session)
        case .talk: if session.busy { session.stopAnswer() } else { returnKeyboard() }
        }
    }

    private func returnKeyboard() {
        guard let panel, panel.isKeyWindow else { return }
        panel.orderOut(nil)                     // the window that had the keyboard before gets it back
        panel.orderFrontRegardless()
    }

    /// ⌘V with a picture or files on the clipboard attaches them; text is left to the field.
    private func watchKeys(_ on: Bool) {
        if !on {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
            return
        }
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.panel, event.window === panel, event.keyCode == 9,
                  event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock) == .command else { return event }
            return self.pasteAttachment() ? nil : event
        }
    }

    // MARK: What the card's buttons need from AppKit

    @discardableResult
    func pasteAttachment() -> Bool {
        guard let session = center.session else { return false }
        let found = AssistantAttachment.onPasteboard()
        if !found.files.isEmpty { session.attach(files: found.files); return true }
        if let picture = found.picture { session.attach(picture: picture, name: "붙여넣은 이미지"); return true }
        return false
    }

    /// From the menu: whatever is on the clipboard, a copied link included.
    func pasteAnything() {
        guard let session = center.session, !pasteAttachment() else { return }
        guard let text = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            session.complain("클립보드가 비어 있어.")
            return
        }
        session.draft += (session.draft.isEmpty || session.draft.hasSuffix(" ") ? "" : " ") + String(text.prefix(20_000))
    }

    func chooseFiles() {
        guard let session = center.session else { return }
        let open = NSOpenPanel()
        open.allowsMultipleSelection = true
        open.canChooseDirectories = false
        open.message = "보여 줄 이미지, 영상, PDF나 글 파일을 골라 줘"
        open.level = .popUpMenu
        let previous = NSWorkspace.shared.frontmostApplication
        NSApp.activate(ignoringOtherApps: true)
        if open.runModal() == .OK { session.attach(files: open.urls) }
        if let previous, previous.processIdentifier != ProcessInfo.processInfo.processIdentifier { previous.activate() }
        takeKeyboard()
    }

    /// Drag a rectangle over the part of the screen that matters.
    func captureRegion() {
        guard let session = center.session, selector == nil, !AssistantCenter.scratch else { return }
        guard ScreenEye.isAllowed else { session.complain("화면 기록 권한이 없어서 찍을 수 없어."); return }
        panel?.orderOut(nil)
        let selector = RegionSelector()
        self.selector = selector
        selector.begin { [weak self] selection in
            // Runs while the overlay is still up, so what lies below it can be taken.
            if let selection, let image = ScreenTools.capture(rect: selection.rect, belowWindow: selection.windowID) {
                session.attach(picture: image, name: "화면 일부")
            }
            DispatchQueue.main.async {
                self?.selector = nil
                self?.panel?.orderFrontRegardless()
                self?.takeKeyboard()
            }
        }
    }

    func dropped(_ providers: [NSItemProvider]) -> Bool {
        guard let session = center.session, session.stage == .guess || session.stage == .talk else { return false }
        var taken = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier("public.file-url") {
                taken = true
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in session.attach(files: [url]) }
                }
            } else if provider.canLoadObject(ofClass: NSImage.self) {
                taken = true
                _ = provider.loadObject(ofClass: NSImage.self) { image, _ in
                    guard let picture = (image as? NSImage)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
                    Task { @MainActor in session.attach(picture: picture, name: "끌어온 이미지") }
                }
            } else if provider.canLoadObject(ofClass: URL.self) {
                taken = true
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in session.draft += (session.draft.isEmpty ? "" : " ") + url.absoluteString }
                }
            }
        }
        return taken
    }

    func copy(_ text: String) { copyToPasteboard?(text) }
    var copyToPasteboard: ((String) -> Void)?

    // MARK: While Claude has the mouse

    /// The card gets out of the way — it would catch Claude's own clicks — and a line at the top of the screen
    /// says what is going on and how to stop it.
    private func showBanner(_ on: Bool, _ text: String) {
        bannerText.text = text
        guard on != inControl else { return }
        inControl = on
        if on {
            panel?.orderOut(nil)
            guard !AssistantCenter.scratch else { return }
            let banner = self.banner ?? makeBanner()
            let screen = panel?.screen ?? NSScreen.main ?? NSScreen.screens[0]
            let size = NSSize(width: 460, height: 76)
            banner.setFrame(NSRect(x: screen.visibleFrame.midX - size.width / 2, y: screen.visibleFrame.maxY - size.height, width: size.width, height: size.height), display: false)
            banner.orderFrontRegardless()
            withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { bannerText.isShown = true }
        } else {
            withAnimation(.easeIn(duration: 0.18)) { bannerText.isShown = false }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { [weak self] in
                guard let self, !self.inControl else { return }
                self.banner?.orderOut(nil)
            }
            if center.session != nil { panel?.orderFrontRegardless() }
        }
    }

    private func makeBanner() -> NSPanel {
        let banner = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 76), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        GlassActive.keep(banner)
        banner.level = .screenSaver
        banner.isOpaque = false
        banner.backgroundColor = .clear
        banner.hasShadow = false
        banner.ignoresMouseEvents = true
        banner.hidesOnDeactivate = false
        banner.isReleasedWhenClosed = false
        banner.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        banner.appearance = appearance
        let hosting = NSHostingView(rootView: AssistantBannerView(state: bannerText))
        hosting.sizingOptions = []
        banner.contentView = hosting
        self.banner = banner
        return banner
    }

    // MARK: Debug

    /// The card as drawn, without showing it: the window is laid out beyond every display.
    func debugSnapshot(to path: String) {
        guard AssistantCenter.scratch, let view = panel?.contentView else { return }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    /// Puts the made-up card where it would be for a moment, asks what a click would land on, and takes it away.
    func debugHitTestOnScreen(_ done: @escaping (String) -> Void) {
        guard AssistantCenter.scratch, let panel else { return }
        let visible = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        panel.setFrameOrigin(NSPoint(x: visible.maxX - panel.frame.width + Self.margin - 14, y: visible.maxY - panel.frame.height + Self.margin - 12))
        panel.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self else { return }
            done(self.debugHitTest())
            self.panel?.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        }
    }

    /// What a click would land on: the card, and the clear part beside it. Asked of the window server; nothing is clicked.
    func debugHitTest() -> String {
        guard let panel else { return "no panel" }
        let frame = panel.frame
        func hits(_ point: NSPoint) -> Bool { NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0) == panel.windowNumber }
        let card = hits(NSPoint(x: frame.maxX - Self.margin - 60, y: frame.maxY - Self.margin - 24))
        let clear = hits(NSPoint(x: frame.minX + 60, y: frame.minY + 60))
        return "card \(card ? "hit" : "missed") · clear part \(clear ? "hit" : "passed through")"
    }
}

/// The first click on the card already counts, although another app is in front.
private final class CardHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

@MainActor
@Observable
final class AssistantBannerText {
    var text = ""
    var isShown = false
}
