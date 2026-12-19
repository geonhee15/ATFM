import AppKit
import Carbon
import SwiftUI

/// The palette's window: a clear sheet with the card drawn in it, a fifth of the way down the screen the mouse
/// is on. It takes the keyboard without bringing ATFM forward, and gives it back the moment it goes — by Esc, by
/// a click anywhere else, by the shortcut again, or because something was chosen.
@MainActor
final class PalettePanelController {
    static let width: CGFloat = 640
    static let margin: CGFloat = 44          // room for the shadow
    static let rowHeight: CGFloat = 46
    static let visibleRows = 8
    static let tallest: CGFloat = 58 + 1 + CGFloat(visibleRows) * rowHeight + 34 + 30

    let palette: CommandPalette
    private var panel: BubblePanel?
    private var keyMonitor: Any?
    private var clickMonitor: Any?
    private var resignObserver: NSObjectProtocol?

    var appearance: NSAppearance? {
        didSet { panel?.appearance = appearance }
    }

    init(palette: CommandPalette) {
        self.palette = palette
        palette.dismiss = { [weak self] in self?.hide() }
    }

    func toggle() {
        if palette.isOpen { palette.close() } else { show() }
    }

    func show() {
        let panel = self.panel ?? makePanel()
        place(panel)
        palette.open()
        guard !CommandPalette.scratch else {            // a debug run stays off the screen and never takes the keyboard
            panel.orderFrontRegardless()
            return
        }
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }
        watch(true)
        DispatchQueue.main.async { [weak self] in self?.focusField() }
    }

    private func hide() {
        watch(false)
        panel?.orderOut(nil)                            // whatever had the keyboard before has it again
    }

    private func place(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]
        let visible = screen.visibleFrame
        let size = NSSize(width: Self.width + Self.margin * 2, height: Self.tallest + Self.margin * 2)
        let top = visible.maxY - max(60, (visible.height - Self.tallest) * 0.3) + Self.margin
        panel.setFrame(NSRect(x: visible.midX - size.width / 2, y: top - size.height, width: size.width, height: size.height), display: false)
        if CommandPalette.scratch { panel.setFrameOrigin(NSPoint(x: -20_000, y: -20_000)) }
    }

    private func makePanel() -> BubblePanel {
        let panel = BubblePanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: Self.tallest),
                                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .popUpMenu                        // above the bubble and the cards
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false                         // drawn with the card
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        panel.appearance = appearance
        panel.onCancel = { [weak self] in self?.palette.close() }
        let hosting = PaletteHostingView(rootView: PaletteView(palette: palette))
        hosting.sizingOptions = []
        panel.contentView = hosting
        self.panel = panel
        return panel
    }

    // MARK: Keys and clicks

    private func watch(_ on: Bool) {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        keyMonitor = nil
        clickMonitor = nil
        resignObserver = nil
        guard on, let panel else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.palette.isOpen, event.window === self.panel else { return event }
            return self.handle(keyCode: event.keyCode, flags: event.modifierFlags) ? nil : event
        }
        // A click in another app: the palette has had its turn.
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.palette.close() } }
        }
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.palette.close() }
        }
    }

    /// ↑ ↓ (and ⌃P ⌃N, ⇥ ⇧⇥) move through the rows; everything else is the field's. Enter is the field's too, so
    /// a syllable still being put together is finished first. Returns whether the key was used up.
    @discardableResult
    func handle(keyCode: UInt16, flags: NSEvent.ModifierFlags) -> Bool {
        let mods = flags.intersection([.command, .control, .option, .shift])
        switch (keyCode, mods) {
        case (125, []), (45, [.control]), (48, []):
            guard !composingElsewhere else { return false }
            palette.move(1)
        case (126, []), (35, [.control]), (48, [.shift]):
            guard !composingElsewhere else { return false }
            palette.move(-1)
        case (121, []): palette.move(Self.visibleRows - 1)
        case (116, []): palette.move(-(Self.visibleRows - 1))
        default: return false
        }
        return true
    }

    /// Letters still being chosen in an input method that uses the arrows for it (Japanese, Chinese). Hangul does
    /// not: there the arrows are ours even in the middle of a syllable.
    private var composingElsewhere: Bool {
        guard let editor = panel?.firstResponder as? NSTextView, editor.hasMarkedText() else { return false }
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return false }
        let id = Unmanaged<CFString>.fromOpaque(pointer).takeUnretainedValue() as String
        return !id.contains("Korean")
    }

    private func focusField() {
        guard let panel, let content = panel.contentView else { return }
        func field(in view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            for sub in view.subviews { if let found = field(in: sub) { return found } }
            return nil
        }
        if let field = field(in: content), panel.firstResponder !== field.currentEditor() { panel.makeFirstResponder(field) }
    }

    // MARK: For pictures

    func debugSnapshot(to path: String) {
        guard CommandPalette.scratch, let view = panel?.contentView else { return }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}

/// The first click on the palette already counts, although another app is in front.
private final class PaletteHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
