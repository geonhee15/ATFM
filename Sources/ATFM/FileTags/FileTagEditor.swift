import AppKit
import Observation
import SwiftUI

/// One sitting at the editor: the files it is for, what they had, and what is being typed.
@MainActor
@Observable
final class FileTagEditSession {
    enum Focus { case tags, note }

    let urls: [URL]
    let before: MarkContent
    var content: MarkContent
    var tagDraft = ""
    let focus: Focus
    /// Whether any of the files had something already: only then is there something to take away.
    let hadMark: Bool
    /// Goes up when the field asked for should take the keyboard again.
    private(set) var focusRequests = 0

    init(urls: [URL], before: MarkContent, hadMark: Bool, focus: Focus) {
        self.urls = urls
        self.before = before
        content = before
        self.hadMark = hadMark
        self.focus = focus
    }

    var title: String {
        urls.count == 1 ? urls[0].lastPathComponent : "\(urls[0].lastPathComponent) 외 \(urls.count - 1)개"
    }

    var place: String {
        if urls.count > 1 { return "\(urls.count)개에 한꺼번에 · 바꾼 것만 모두에게 적용돼요" }
        return (urls[0].deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
    }

    var changed: Bool { settled != before }

    /// What would be saved: what is in the fields, with a tag still being typed counted in.
    var settled: MarkContent {
        var result = content
        for tag in Self.split(tagDraft) where !result.tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) { result.tags.append(tag) }
        return result
    }

    /// "과제, 급함 #수학" → three tags.
    static func split(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0 == "，" || $0 == "\n" || $0 == "#" }).map { FileTagStore.tidy(String($0)) }.filter { !$0.isEmpty }
    }

    /// Enter in the tag field, or a comma typed: what was typed becomes tags.
    func commitDraft() {
        let tags = Self.split(tagDraft)
        tagDraft = ""
        for tag in tags where !content.tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) { content.tags.append(tag) }
    }

    func add(tag: String) {
        guard !content.tags.contains(tag) else { return }
        content.tags.append(tag)
    }

    func remove(tag: String) {
        content.tags.removeAll { $0 == tag }
    }

    func refocus() { focusRequests += 1 }
}

/// The editor's window: a small card by the pointer that takes the keyboard without bringing ATFM forward,
/// so Finder stays where it was. Enter saves, Esc leaves it be.
@MainActor
final class FileTagEditorController {
    static let width: CGFloat = 348

    let store: FileTagStore
    private(set) var session: FileTagEditSession?
    private var panel: BubblePanel?
    private var hosting: NSHostingView<FileTagEditorView>?
    /// The card's height as it last said it was: the next opening starts from it.
    private var height: CGFloat = 470
    /// Told what happened, in a few words, for the HUD.
    var onDone: ((String, String) -> Void)?

    var appearance: NSAppearance? {
        didSet { panel?.appearance = appearance }
    }

    init(store: FileTagStore) {
        self.store = store
    }

    var isOpen: Bool { session != nil }

    func open(_ urls: [URL], focus: FileTagEditSession.Focus = .tags) {
        var seen: Set<String> = []
        let files = urls.filter { $0.isFileURL && seen.insert(FileTagStore.key($0)).inserted }
        guard !files.isEmpty else { return }
        let before = store.content(of: files)
        let hadMark = files.contains { store.peek(FileTagStore.key($0)) != nil }
        let session = FileTagEditSession(urls: files, before: before, hadMark: hadMark, focus: focus)
        self.session = session
        let panel = self.panel ?? makePanel()
        let view = FileTagEditorView(session: session, store: store,
                                     save: { [weak self] in self?.save() }, cancel: { [weak self] in self?.close() }, clear: { [weak self] in self?.clear() },
                                     resized: { [weak self] in self?.fit($0) })
        if let hosting { hosting.rootView = view } else {
            let hosting = NSHostingView(rootView: view)
            hosting.sizingOptions = []
            panel.contentView = hosting
            self.hosting = hosting
        }
        place(panel)
        if FileTagStore.scratch {                       // a debug run stays off the screen and never takes the keyboard
            panel.orderFrontRegardless()
        } else {
            panel.makeKeyAndOrderFront(nil)
            session.refocus()
        }
    }

    func close() {
        session = nil
        panel?.orderOut(nil)                            // whatever had the keyboard before has it again
    }

    func save() {
        guard let session else { return }
        let after = session.settled
        store.apply(after, from: session.before, to: session.urls)
        let count = session.urls.count
        let cleared = count == 1 && after.isBlank
        close()
        if cleared { onDone?("표시를 지웠어요", "tag.slash") } else { onDone?(count == 1 ? "저장했어요 · 파일에 마우스를 올리면 보여요" : "\(count)개에 저장했어요", "tag") }
    }

    /// Takes everything away from these files.
    func clear() {
        guard let session else { return }
        for url in session.urls {
            if let mark = store.find(at: url) { store.remove(mark.id) }
        }
        close()
        onDone?("표시를 지웠어요", "tag.slash")
    }

    // MARK: Window

    private func makePanel() -> BubblePanel {
        let panel = BubblePanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 420), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.animationBehavior = .utilityWindow
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.appearance = appearance
        panel.onCancel = { [weak self] in self?.close() }
        self.panel = panel
        return panel
    }

    /// By the pointer, a little down and to the right of it, wholly on the screen it is on.
    private func place(_ panel: NSPanel) {
        let size = NSSize(width: Self.width, height: height)
        if FileTagStore.scratch {
            panel.setFrame(NSRect(origin: NSPoint(x: -20_000, y: -20_000), size: size), display: true)
            return
        }
        let mouse = NSEvent.mouseLocation
        let screen = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        var x = mouse.x + 16, y = mouse.y - 12 - size.height
        if x + size.width > screen.maxX - 8 { x = mouse.x - 16 - size.width }
        x = min(max(x, screen.minX + 8), screen.maxX - size.width - 8)
        y = min(max(y, screen.minY + 8), screen.maxY - size.height - 8)
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
    }

    /// The card grew or shrank (a tag wrapped onto a new line): the window follows, its top edge where it was.
    private func fit(_ wanted: CGFloat) {
        guard let panel, session != nil, wanted > 60 else { return }
        height = ceil(wanted)
        guard abs(height - panel.frame.height) > 0.5 else { return }
        var frame = NSRect(x: panel.frame.minX, y: panel.frame.maxY - height, width: Self.width, height: height)
        if !FileTagStore.scratch, let screen = panel.screen?.visibleFrame, frame.minY < screen.minY + 8 { frame.origin.y = screen.minY + 8 }
        panel.setFrame(frame, display: true)
        panel.invalidateShadow()
    }

    // MARK: For pictures

    func debugSnapshot(to path: String) {
        guard FileTagStore.scratch, let view = panel?.contentView else { return }
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
