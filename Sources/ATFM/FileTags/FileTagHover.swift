import AppKit
import Observation
import SwiftUI

/// Where the little card goes: beside the file, never on its name.
enum FileTagPlacement {
    static let gap: CGFloat = 10

    /// All rectangles in AppKit screen coordinates (origin bottom left). `item` is the row or the icon, `name` the
    /// name's own letters in a list (the icon itself in a grid), `mouse` the pointer.
    static func origin(size: CGSize, item: CGRect, name: CGRect, isRow: Bool, mouse: CGPoint, screen: CGRect) -> CGPoint {
        var x: CGFloat, y: CGFloat
        if isRow {
            // A list: right after the name's last letter — or after the pointer, when that is further right — level with the row.
            x = max(name.maxX + gap, mouse.x + 18)
            y = item.midY - size.height / 2
            if x + size.width > screen.maxX - 6 {
                // No room on the right: under the row instead, which covers the next names but never this one.
                x = max(screen.minX + 6, min(name.minX, screen.maxX - size.width - 6))
                y = item.minY - size.height - 4
                if y < screen.minY + 6 { y = item.maxY + 4 }
            }
        } else {
            // An icon: its name is the label below it, and wider than it. So the card never reaches below the
            // icon's lower edge — a tall one grows upwards — and stands a little off to the side.
            let clear = max(gap, min(30, item.width * 0.4))
            x = item.maxX + clear
            if x + size.width > screen.maxX - 6 { x = item.minX - clear - size.width }
            y = size.height < item.height ? item.midY - size.height / 2 : item.minY
        }
        x = min(max(x, screen.minX + 6), screen.maxX - size.width - 6)
        y = min(max(y, screen.minY + 6), screen.maxY - size.height - 6)
        return CGPoint(x: x, y: y)
    }

    /// From the Accessibility API's coordinates (down from the top of the main display) to AppKit's.
    static func flipped(_ rect: CGRect, top: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
    }
}

/// Watches the pointer and, when it rests on a file in Finder that has a mark, shows the mark beside it.
/// Nothing runs while no file has a mark, and nothing is asked of Finder while the pointer moves: only once it
/// has been still for a moment.
@MainActor
@Observable
final class FileTagHover {
    private static let enabledKey = "fileTagHover"
    private static let delayKey = "fileTagHoverDelay"

    var isEnabled: Bool {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            refresh()
        }
    }
    /// How long the pointer rests before the card comes.
    var delay: Double {
        didSet { UserDefaults.standard.set(delay, forKey: Self.delayKey) }
    }
    private(set) var trusted = FinderLens.isTrusted
    private(set) var isWatching = false

    @ObservationIgnored private let store: FileTagStore
    @ObservationIgnored private let card = FileTagCardWindow()
    @ObservationIgnored private var monitors: [Any] = []
    @ObservationIgnored private var armed = false
    @ObservationIgnored private var lastMove = Date.distantPast
    @ObservationIgnored private var generation = 0
    /// The file the card is up for, and the part of the screen the pointer may stay in.
    @ObservationIgnored private var shown: (path: String, zone: CGRect)?
    @ObservationIgnored private let queue = DispatchQueue(label: "atfm.filetag.hover", qos: .userInitiated)
    @ObservationIgnored var trace: ((String) -> Void)?

    var appearance: NSAppearance? {
        didSet { card.appearance = appearance }
    }

    init(store: FileTagStore) {
        self.store = store
        let defaults = UserDefaults.standard
        isEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
        let stored = defaults.double(forKey: Self.delayKey)
        delay = stored > 0 ? min(max(stored, 0.15), 1.5) : 0.4
    }

    /// Starts or stops watching, by what is needed now: the switch, the permission, and at least one mark.
    func refresh() {
        trusted = FinderLens.isTrusted
        let wanted = isEnabled && trusted && !store.marks.isEmpty && !FileTagStore.scratch
        if wanted, !isWatching { start() } else if !wanted, isWatching { stop() }
        if !wanted { hide() }
    }

    private func start() {
        isWatching = true
        let moved = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved) { [weak self] _ in
            MainActor.assumeIsolated { self?.pointerMoved() }
        }
        // A click, a drag or a scroll: whatever was under the pointer may not be there any more. Look again once it is quiet.
        let acted = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel, .leftMouseDragged]) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.hide()
                self?.rest()
            }
        }
        monitors = [moved, acted].compactMap { $0 }
        trace?("watching")
    }

    private func stop() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        isWatching = false
        armed = false
        generation += 1
        trace?("stopped")
    }

    func shutdown() {
        stop()
        hide()
    }

    private func pointerMoved() {
        if let shown {
            // Still on the same file: nothing to ask, the card stays where it is.
            if shown.zone.contains(NSEvent.mouseLocation) { return }
            hide()
        }
        rest()
    }

    /// Something moved: wait for it to be still for `delay`, then look.
    private func rest() {
        lastMove = Date()
        guard !armed else { return }
        armed = true
        arm(after: delay)
    }

    /// One timer for a whole stretch of moving: when it fires too early it is set again for what is left.
    private func arm(after wait: Double) {
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isWatching else { return }
                let still = Date().timeIntervalSince(self.lastMove)
                if still < self.delay - 0.02 { return self.arm(after: self.delay - still) }
                self.armed = false
                self.look()
            }
        }
    }

    private func look() {
        guard NSEvent.pressedMouseButtons == 0 else { return }
        let point = NSEvent.mouseLocation
        // On the bubble, the editor or another of ATFM's own windows: whatever Finder has beneath is not what is pointed at.
        if NSApp.windows.contains(where: { $0.isVisible && !$0.ignoresMouseEvents && $0.frame.contains(point) }) { return hide() }
        generation += 1
        let turn = generation
        queue.async { [weak self] in
            let item = FinderLens.item(at: point)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == turn, self.isWatching else { return }
                    self.answer(item, at: point)
                }
            }
        }
    }

    private func answer(_ item: FinderLens.Item?, at point: CGPoint) {
        guard let item, let mark = store.find(at: item.url), let top = NSScreen.screens.first?.frame.height else { return hide() }
        let frame = FileTagPlacement.flipped(item.frame, top: top), name = FileTagPlacement.flipped(item.name, top: top)
        let screen = (NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        card.show(mark, colors: colors(for: mark)) { size in
            FileTagPlacement.origin(size: size, item: frame, name: name, isRow: item.isRow, mouse: point, screen: screen)
        }
        // The pointer may wander over the file — and in a grid over the label under its icon — and the card stays.
        let zone = item.isRow ? frame.insetBy(dx: 0, dy: -1) : frame.insetBy(dx: -24, dy: -4).offsetBy(dx: 0, dy: -20).union(frame.insetBy(dx: -4, dy: -4))
        shown = (mark.path, zone)
        trace?("shown")
    }

    private func colors(for mark: FileMark) -> [String: TagColor] {
        var map: [String: TagColor] = [:]
        for tag in mark.tags { map[tag] = store.color(of: tag) }
        return map
    }

    func hide() {
        guard shown != nil else { return }
        shown = nil
        card.hide()
    }

    /// A mark changed while its card is up: the card says the new thing, or goes.
    func marksChanged() {
        refresh()
        guard let shown else { return }
        if let mark = store.peek(shown.path) { card.update(mark, colors: colors(for: mark)) } else { hide() }
    }

    // MARK: For pictures and checks

    /// The card for a made-up mark, drawn into a file. Never on the screen.
    func debugSnapshot(_ mark: FileMark, colors: [String: TagColor], to path: String) {
        card.debugSnapshot(mark, colors: colors, to: path)
    }
}

/// The card's window: small, never in the way of a click, gone the moment the pointer leaves the file.
@MainActor
final class FileTagCardWindow {
    private var panel: NSPanel?
    private var hosting: NSHostingView<FileTagCardView>?
    private var place: ((CGSize) -> CGPoint)?
    private var generation = 0

    var appearance: NSAppearance? {
        didSet { panel?.appearance = appearance }
    }

    func show(_ mark: FileMark, colors: [String: TagColor], at place: @escaping (CGSize) -> CGPoint) {
        let panel = self.panel ?? makePanel()
        self.place = place
        generation += 1
        hosting?.rootView = FileTagCardView(mark: mark, colors: colors)
        layout()
        if !panel.isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.12
            panel.animator().alphaValue = 1
        }
    }

    func update(_ mark: FileMark, colors: [String: TagColor]) {
        guard panel?.isVisible == true else { return }
        hosting?.rootView = FileTagCardView(mark: mark, colors: colors)
        layout()
    }

    private func layout() {
        guard let panel, let hosting, let place else { return }
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        panel.setFrame(NSRect(origin: place(size), size: size), display: true)
        panel.invalidateShadow()
    }

    func hide() {
        guard let panel, panel.isVisible else { return }
        generation += 1
        let turn = generation
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.08
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.generation == turn else { return }
                self.panel?.orderOut(nil)
            }
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 220, height: 60), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        GlassActive.keep(panel)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true                 // a click meant for the file under it gets there
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        panel.appearance = appearance
        let hosting = NSHostingView(rootView: FileTagCardView(mark: FileMark(path: "/"), colors: [:]))
        panel.contentView = hosting
        self.hosting = hosting
        self.panel = panel
        return panel
    }

    func debugSnapshot(_ mark: FileMark, colors: [String: TagColor], to path: String) {
        guard FileTagStore.scratch else { return }
        let view = NSHostingView(rootView: FileTagCardView(mark: mark, colors: colors, plain: true).padding(14))
        view.appearance = appearance
        view.frame = NSRect(origin: .zero, size: view.fittingSize)
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
