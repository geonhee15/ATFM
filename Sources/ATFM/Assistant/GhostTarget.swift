import AppKit
import ApplicationServices
import ScreenCaptureKit

/// Why a window cannot be worked in right now.
enum GhostObstacle: Equatable {
    case quit, closed, minimized, hidden, covered, elsewhere, otherWindow

    var words: String {
        switch self {
        case .quit: return "그 앱이 꺼져서 더 못 했어"
        case .closed: return "네가 그 창을 닫아서 더 못 했어"
        case .minimized: return "네가 그 창을 접어 둬서 더 못 했어"
        case .hidden: return "네가 그 앱을 숨겨서 더 못 했어"
        case .covered: return "네가 그 창을 다른 창으로 덮어서 더 못 했어"
        case .elsewhere: return "그 창이 지금 화면에 없어서 더 못 했어"
        case .otherWindow: return "네가 그 앱의 다른 창을 쓰고 있어서 더 못 했어"
        }
    }

    /// Gone for good: nothing to wait for.
    var isFinal: Bool { self == .quit || self == .closed }
}

/// One window of another app, worked in from outside: without the pointer, without the user's keyboard, and
/// without bringing the app forward.
@MainActor
protocol GhostTarget: AnyObject {
    var pid: pid_t { get }
    var windowID: CGWindowID { get }
    var bundleID: String { get }
    var name: String { get }
    /// Where the window is now, in global points from the top left. Nil once it is gone.
    var frame: CGRect? { get }
    /// Why it cannot be worked in any more, if it cannot.
    func obstacle() -> GhostObstacle?
    /// A password is being typed in it.
    var isTypingSecret: Bool { get }
    /// It is the window the user's own keyboard goes to right now.
    var hasUserFocus: Bool { get }
    /// In front of everything, for work with the real pointer.
    func comeForward()
    /// Picks an item of the app's menu bar by its titles, e.g. ["File", "New Tab"].
    func menu(_ path: [String]) -> String?
    /// These say why not, when they could not do it.
    func press(at point: CGPoint, clicks: Int, right: Bool) -> String?
    func scroll(at point: CGPoint, down: Double, right: Double) -> String?
    func key(code: CGKeyCode, down: Bool, flags: CGEventFlags) -> String?
    func text(_ units: [UniChar], down: Bool) -> String?
    /// The window alone — also the parts other windows cover.
    func image(pixelsPerPoint: CGFloat) async -> CGImage?
}

/// A real window, reached through the accessibility interface (pressing, focusing, scrolling), through keys sent
/// to its app alone, and through a picture of that window alone. Public interfaces only.
///
/// What this cannot do: drag, hover, and press what an app does not describe to assistive software (a canvas,
/// a game, some custom controls). It says so instead of pretending.
@MainActor
final class AXTarget: GhostTarget {
    let pid: pid_t
    let windowID: CGWindowID
    let bundleID: String
    let name: String
    /// Rides on the keys sent, so that whoever watches the user's hands knows them as not the user's.
    var stamp: Int64 = 0

    private let app: AXUIElement
    private let window: AXUIElement
    private let source = CGEventSource(stateID: .privateState)
    private var shareable: SCWindow?
    private var blocked: GhostObstacle?
    private var known: (at: Date, frame: CGRect?)?

    private static let textRoles: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole, "AXSearchField"]
    private static let rowRoles: Set<String> = [kAXRowRole, kAXCellRole, "AXOutlineRow"]
    private static let areaRoles: Set<String> = ["AXWebArea", kAXScrollAreaRole, kAXWindowRole]

    /// The window of `pid` that sits at `frame` (as the window list has it).
    init?(pid: pid_t, windowID: CGWindowID, frame: CGRect) {
        guard let running = NSRunningApplication(processIdentifier: pid) else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.8)
        // Apps that keep their accessibility tree asleep until somebody asks (Chromium, Electron).
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        guard let windows: [AXUIElement] = Self.value(app, kAXWindowsAttribute) else { return nil }
        guard let window = windows.first(where: { window in
            guard let box = Self.frame(of: window) else { return false }
            return abs(box.minX - frame.minX) < 3 && abs(box.minY - frame.minY) < 3 && abs(box.width - frame.width) < 3 && abs(box.height - frame.height) < 3
        }) else { return nil }
        self.pid = pid
        self.windowID = windowID
        self.app = app
        self.window = window
        bundleID = running.bundleIdentifier ?? ""
        name = running.localizedName ?? ""
    }

    /// The window an app has in front of its others.
    static func main(of pid: pid_t) -> AXTarget? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.8)
        let windows: [AXUIElement] = value(app, kAXWindowsAttribute) ?? []
        guard let window = element(app, kAXFocusedWindowAttribute) ?? element(app, kAXMainWindowAttribute) ?? windows.first, let box = frame(of: window) else { return nil }
        for entry in listed() where entry.pid == pid && entry.layer == 0 {
            if abs(entry.frame.minX - box.minX) < 3, abs(entry.frame.minY - box.minY) < 3, abs(entry.frame.width - box.width) < 3, abs(entry.frame.height - box.height) < 3 {
                return AXTarget(pid: pid, windowID: entry.id, frame: entry.frame)
            }
        }
        return nil
    }

    // MARK: Where it is, and whether it can still be worked in

    var frame: CGRect? {
        if let known, Date().timeIntervalSince(known.at) < 0.05 { return known.frame }
        let now = Self.frame(of: window)
        known = (Date(), now)
        return now
    }

    func obstacle() -> GhostObstacle? {
        guard let running = NSRunningApplication(processIdentifier: pid), !running.isTerminated else { return .quit }
        known = nil
        guard let frame else { return .closed }
        if running.isHidden { return .hidden }
        if let minimized: Bool = Self.value(window, kAXMinimizedAttribute), minimized { return .minimized }
        if let blocked {
            // The user was in another window of the app: over once they have left it, or come to this one.
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid, let focused = Self.element(app, kAXFocusedWindowAttribute), !CFEqual(focused, window) { return blocked }
            self.blocked = nil
        }
        let all = Self.listed()
        guard let index = all.firstIndex(where: { $0.id == windowID }) else { return .elsewhere }
        let me = ProcessInfo.processInfo.processIdentifier
        // What lies over it: ordinary windows of any app but this one (a bar, a cursor and marks drawn over it are not the user's).
        let above = all[..<index].filter { $0.layer == 0 && $0.pid != me && $0.alpha > 0.05 }.map(\.frame)
        return Self.visibleShare(of: frame, under: above) < Self.leastVisible ? .covered : nil
    }

    /// A window less visible than this is taken as covered.
    nonisolated static let leastVisible = 0.15

    /// How much of `frame` no window in `above` lies over, 0…1.
    nonisolated static func visibleShare(of frame: CGRect, under above: [CGRect]) -> Double {
        guard frame.width > 0, frame.height > 0 else { return 0 }
        let near = above.filter { $0.intersects(frame) }
        guard !near.isEmpty else { return 1 }
        let columns = 16, rows = 12
        var free = 0
        for row in 0..<rows {
            for column in 0..<columns {
                let point = CGPoint(x: frame.minX + (CGFloat(column) + 0.5) * frame.width / CGFloat(columns), y: frame.minY + (CGFloat(row) + 0.5) * frame.height / CGFloat(rows))
                if !near.contains(where: { $0.contains(point) }) { free += 1 }
            }
        }
        return Double(free) / Double(columns * rows)
    }

    var isTypingSecret: Bool {
        guard let focused = Self.element(app, kAXFocusedUIElementAttribute) else { return false }
        let subrole: String = Self.value(focused, kAXSubroleAttribute) ?? ""
        return subrole == (kAXSecureTextFieldSubrole as String)
    }

    var hasUserFocus: Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid, let focused = Self.element(app, kAXFocusedWindowAttribute) else { return false }
        return CFEqual(focused, window)
    }

    func comeForward() {
        AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        NSRunningApplication(processIdentifier: pid)?.activate()
    }

    // MARK: The menu bar

    func menu(_ path: [String]) -> String? {
        guard !path.isEmpty, var level = Self.element(app, kAXMenuBarAttribute) else { return "그 앱의 메뉴를 읽지 못함" }
        // A menu acts on the window its app has in front: that has to be this one.
        if let why = aim() { return why }
        for (index, wanted) in path.enumerated() {
            var items: [AXUIElement] = Self.value(level, kAXChildrenAttribute) ?? []
            // Between an item and the items under it sits the menu itself.
            if items.count == 1, (Self.value(items[0], kAXRoleAttribute) ?? "") == (kAXMenuRole as String) { items = Self.value(items[0], kAXChildrenAttribute) ?? [] }
            let titles = items.map { (Self.value($0, kAXTitleAttribute) ?? "") as String }
            guard let found = Self.match(wanted, in: titles) else {
                return "메뉴에 \"\(wanted)\"이(가) 없음. 거기 있는 것: \(titles.filter { !$0.isEmpty }.prefix(40).joined(separator: ", "))"
            }
            level = items[found]
            if index == path.count - 1 {
                if let enabled: Bool = Self.value(level, kAXEnabledAttribute), !enabled { return "\"\(titles[found])\"은(는) 지금 고를 수 없음 (꺼져 있음)" }
                return perform(level, kAXPressAction)
            }
        }
        return nil
    }

    /// The title that is meant: the same but for case, spaces and a trailing "…", else the one that starts with it.
    nonisolated static func match(_ wanted: String, in titles: [String]) -> Int? {
        func plain(_ text: String) -> String {
            text.lowercased().replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "").filter { !$0.isWhitespace }
        }
        let key = plain(wanted)
        guard !key.isEmpty else { return nil }
        return titles.firstIndex { plain($0) == key } ?? titles.firstIndex { plain($0).hasPrefix(key) }
    }

    // MARK: Pressing

    func press(at point: CGPoint, clicks: Int, right: Bool) -> String? {
        var found: AXUIElement?
        let error = AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &found)
        guard error == .success, var element = found else { return "그 자리에서 누를 것을 찾지 못함" }
        if let owner = Self.element(element, kAXWindowAttribute), !CFEqual(owner, window) { return "그 자리에는 그 앱의 다른 창이 있음" }
        var seen: [String] = []
        for _ in 0..<8 {
            let role: String = Self.value(element, kAXRoleAttribute) ?? ""
            let subrole: String = Self.value(element, kAXSubroleAttribute) ?? ""
            seen.append(role)
            let can = Self.actions(element)
            if right {
                if can.contains(kAXShowMenuAction as String) { return perform(element, kAXShowMenuAction) }
            } else if Self.textRoles.contains(role) || subrole == "AXSearchField" {
                if subrole == (kAXSecureTextFieldSubrole as String) { return "비밀번호 칸이라 누르지 않음" }
                guard Self.set(element, kAXFocusedAttribute, kCFBooleanTrue) else { return "그 글 칸에 들어가지 못함" }
                if clicks >= 2 { selectAll(element) }
                return nil
            } else if clicks >= 2, can.contains("AXOpen") {
                return perform(element, "AXOpen")
            } else if can.contains(kAXPressAction as String) {
                // The second and third click of a double or triple click: the first one already pressed it.
                return clicks >= 2 ? nil : perform(element, kAXPressAction)
            } else if Self.rowRoles.contains(role) {
                if Self.set(element, kAXSelectedAttribute, kCFBooleanTrue) { return nil }
            } else if Self.areaRoles.contains(role) {
                // An empty spot of a page or a pane: being in it is all that a click there does.
                if role != (kAXWindowRole as String), Self.set(element, kAXFocusedAttribute, kCFBooleanTrue) { return nil }
                break
            }
            guard let parent = Self.element(element, kAXParentAttribute) else { break }
            element = parent
        }
        return "그 자리에는 뒤에서 누를 수 있는 것이 없음 (그 자리의 것: \(seen.prefix(3).joined(separator: " < ")))"
    }

    private func perform(_ element: AXUIElement, _ action: String) -> String? {
        let error = AXUIElementPerformAction(element, action as CFString)
        // What opens something (a menu, a sheet) may not answer in time though it was carried out.
        return error == .success || error == .cannotComplete ? nil : "누르지 못함 (\(error.rawValue))"
    }

    private func selectAll(_ element: AXUIElement) {
        guard let count: Int = Self.value(element, kAXNumberOfCharactersAttribute) else { return }
        var range = CFRange(location: 0, length: count)
        guard let value = AXValueCreate(.cfRange, &range) else { return }
        AXUIElementSetAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, value)
    }

    // MARK: Scrolling

    func scroll(at point: CGPoint, down: Double, right: Double) -> String? {
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &found) == .success, var element = found else { return "그 자리에서 스크롤할 것을 찾지 못함" }
        var area: AXUIElement?
        for _ in 0..<12 {
            if Self.element(element, kAXVerticalScrollBarAttribute) != nil || Self.element(element, kAXHorizontalScrollBarAttribute) != nil {
                area = element
                break
            }
            guard let parent = Self.element(element, kAXParentAttribute) else { break }
            element = parent
        }
        var moved = false
        if let area, let box = Self.frame(of: area) {
            // How long what scrolls is: the tallest and widest of what the area holds.
            let contents: [AXUIElement] = Self.value(area, kAXContentsAttribute) ?? Self.value(area, kAXChildrenAttribute) ?? []
            let sizes = contents.compactMap { Self.frame(of: $0)?.size }
            func slide(_ bar: String, by amount: Double, seen: CGFloat, whole: CGFloat?) {
                guard amount != 0, let scroller = Self.element(area, bar) else { return }
                let value: Double? = Self.value(scroller, kAXValueAttribute)
                let beyond = Double(max(0, (whole ?? 0) - seen))
                if beyond > 1, let value, Self.set(scroller, kAXValueAttribute, min(1, max(0, value + amount / beyond)) as CFNumber) {
                    moved = true
                    return
                }
                // How long it is cannot be told: by the page, as a click beside the scroller's knob does.
                let wanted = amount > 0 ? "AXIncrementPage" : "AXDecrementPage"
                let parts: [AXUIElement] = Self.value(scroller, kAXChildrenAttribute) ?? []
                if let part = parts.first(where: { (Self.value($0, kAXSubroleAttribute) ?? "") == wanted }) {
                    let pages = min(10, max(1, Int((abs(amount) / Double(max(1, seen) * 0.9)).rounded())))
                    for _ in 0..<pages { AXUIElementPerformAction(part, kAXPressAction as CFString) }
                    moved = true
                    return
                }
                // Not even that: taken as five screenfuls long.
                if let value, Self.set(scroller, kAXValueAttribute, min(1, max(0, value + amount / (Double(max(1, seen)) * 4))) as CFNumber) { moved = true }
            }
            slide(kAXVerticalScrollBarAttribute, by: down, seen: box.height, whole: sizes.map(\.height).max())
            slide(kAXHorizontalScrollBarAttribute, by: right, seen: box.width, whole: sizes.map(\.width).max())
        }
        if moved { return nil }
        // No scroll bar to move (a web page): Page Down, Page Up or the arrow keys, into whatever is at that spot.
        guard down != 0 else { return "가로로는 뒤에서 스크롤하지 못함" }
        if let why = aim() { return why }
        let page = Double(frame?.height ?? 600) * 0.8
        let pages = Int((abs(down) / page).rounded(.down)), lines = Int(((abs(down) - Double(pages) * page) / 40).rounded())
        for _ in 0..<min(pages, 20) { tap(down > 0 ? 121 : 116) }
        for _ in 0..<min(lines, 20) { tap(down > 0 ? 125 : 126) }
        return nil
    }

    // MARK: Keys

    func key(code: CGKeyCode, down: Bool, flags: CGEventFlags) -> String? {
        if down, let why = aim() { return why }
        send(code, down: down, flags: flags, units: nil)
        return nil
    }

    func text(_ units: [UniChar], down: Bool) -> String? {
        if down, let why = aim() { return why }
        send(0, down: down, flags: [], units: units)
        return nil
    }

    private func tap(_ code: CGKeyCode) {
        send(code, down: true, flags: [], units: nil)
        send(code, down: false, flags: [], units: nil)
    }

    private func send(_ code: CGKeyCode, down: Bool, flags: CGEventFlags, units: [UniChar]?) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return }
        event.flags = flags
        if let units { event.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units) }
        event.setIntegerValueField(.eventSourceUserData, value: stamp)
        event.postToPid(pid)
    }

    /// Keys go to the window an app holds as its front one: that has to be this one. While the user is in
    /// another window of the app it is theirs, and the keys are not sent.
    private func aim() -> String? {
        guard let focused = Self.element(app, kAXFocusedWindowAttribute) else { return nil }
        if CFEqual(focused, window) { return nil }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
            blocked = .otherWindow
            return GhostObstacle.otherWindow.words
        }
        _ = Self.set(window, kAXMainAttribute, kCFBooleanTrue)
        return nil
    }

    // MARK: Seeing

    func image(pixelsPerPoint: CGFloat) async -> CGImage? {
        guard let frame else { return nil }
        if shareable == nil {
            let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            shareable = content?.windows.first { $0.windowID == windowID }
        }
        guard let shareable else { return nil }
        let configuration = SCStreamConfiguration()
        configuration.width = max(8, Int((frame.width * pixelsPerPoint).rounded()))
        configuration.height = max(8, Int((frame.height * pixelsPerPoint).rounded()))
        configuration.scalesToFit = true
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        do {
            return try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: shareable), configuration: configuration)
        } catch {
            self.shareable = nil
            return nil
        }
    }

    // MARK: The accessibility interface, in small pieces

    struct Listed {
        var id: CGWindowID
        var pid: pid_t
        var frame: CGRect
        var layer: Int
        var alpha: Double
    }

    /// The windows on screen, front to back — numbers only.
    nonisolated static func listed() -> [Listed] {
        let entries = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return entries.compactMap { entry in
            guard let id = entry[kCGWindowNumber as String] as? CGWindowID, let pid = entry[kCGWindowOwnerPID as String] as? pid_t,
                  let box = entry[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: box) else { return nil }
            return Listed(id: id, pid: pid, frame: frame, layer: entry[kCGWindowLayer as String] as? Int ?? 0, alpha: entry[kCGWindowAlpha as String] as? Double ?? 1)
        }
    }

    private static func value<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    private static func element(_ element: AXUIElement, _ name: String) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success, let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        var position: CFTypeRef?, size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success,
              let position, let size, CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero, extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &point), AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: point, size: extent)
    }

    private static func actions(_ element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success else { return [] }
        return names as? [String] ?? []
    }

    @discardableResult
    private static func set(_ element: AXUIElement, _ name: String, _ value: CFTypeRef) -> Bool {
        AXUIElementSetAttributeValue(element, name as CFString, value) == .success
    }
}
