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

/// What came of pressing something through the accessibility interface.
enum GhostPress: Equatable {
    case done
    /// Not to be done at all (a password field, a window that is the user's), and why.
    case refused(String)
    /// Done as far as that interface goes (the field has the keyboard, the pane is the one in use); a mouse
    /// signal at the very spot adds what it cannot: where the caret goes, what a drawing does with a click.
    case partly
    /// Nothing there that it can press — a drawing, a map, a control of the app's own making. Mouse signals may.
    case nothing(String)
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
    func press(at point: CGPoint, clicks: Int, right: Bool) -> GhostPress
    /// The work may go to this spot: it is in the window, or in something the app opened over it since (a
    /// menu, a sheet, a dialog) — not in a window of the app that the user already had.
    func reaches(_ point: CGPoint) -> Bool
    /// That window of the app is part of the work (the one itself, or something it opened since).
    func holds(_ id: Int) -> Bool
    /// A mouse signal sent to the app alone: the pointer on screen stays where the user has it. For what
    /// `press` cannot do — dragging, a click with ⌘ or ⇧ held, the middle button, a spot on a drawing.
    func mouse(_ motion: HandsInput.Motion, at point: CGPoint, button: Int, clicks: Int, flags: CGEventFlags) -> String?
    /// What the app opened over the window since the work came to it, back to front, each in its place.
    func extras(pixelsPerPoint: CGFloat) async -> [(image: CGImage, frame: CGRect)]
    /// How the last thing was done, where the model should know (asked once).
    func takeNote() -> String?
    /// The turn is over: nothing stays held, and the app is no longer told that it is the one in front.
    func leave()
    /// These say why not, when they could not do it.
    func scroll(at point: CGPoint, down: Double, right: Double) -> String?
    func key(code: CGKeyCode, down: Bool, flags: CGEventFlags) -> String?
    func text(_ units: [UniChar], down: Bool) -> String?
    /// The window alone — also the parts other windows cover.
    func image(pixelsPerPoint: CGFloat) async -> CGImage?
}

extension GhostTarget {
    func reaches(_ point: CGPoint) -> Bool { frame?.contains(point) ?? false }
    func holds(_ id: Int) -> Bool { id == Int(windowID) }
    func mouse(_ motion: HandsInput.Motion, at point: CGPoint, button: Int, clicks: Int, flags: CGEventFlags) -> String? { "이 앱에는 마우스 신호를 보낼 수 없음" }
    func extras(pixelsPerPoint: CGFloat) async -> [(image: CGImage, frame: CGRect)] { [] }
    func takeNote() -> String? { nil }
    func leave() {}
}

/// A real window, worked in three ways, none of which moves the pointer or uses the user's keyboard:
/// - the accessibility interface, for what an app describes to assistive software (buttons, links, fields,
///   rows, scroll bars, menus) — it works whether or not the app takes input while it is in the background;
/// - mouse signals sent to the app's process alone, for everything else (dragging, a click with a modifier
///   held, the middle button, a spot on a drawing or a map, hovering, the wheel);
/// - keys sent to the app's process alone.
/// What it sees is the window alone, with what the app opened over it since (menus, sheets, dialogs).
///
/// The mouse signals are made with public calls, and addressed with two things Apple does not document: the
/// event field that names the window (51), and `CGEventSetWindowLocation`, which says where in that window the
/// event is. Without them the app drops the event; if a later macOS takes them away, the signals stop arriving
/// and what is left is the accessibility interface — nothing crashes. Whether an app acts on signals that
/// arrive while it is in the background is up to the app: AppKit apps do; others may not, and the picture
/// taken afterwards is what tells.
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
    private let mouseSource = CGEventSource(stateID: .hidSystemState)
    private var shareable: SCWindow?
    private var blocked: GhostObstacle?
    private var known: (at: Date, frame: CGRect?)?
    /// The app's other windows when the work came to this one: the user's own, left out of everything.
    private let others: Set<CGWindowID>
    private var listing: (at: Date, own: [Listed])?
    /// The window a button went down in: where the drag and the release go too, wherever they end.
    private var held: (window: Listed, button: Int, at: CGPoint)?
    /// The app was told that it is the active one (see `engage`), and when its window was last made the key one.
    private var toldActive = false
    private var pressedAt = Date.distantPast
    private var engaged: (window: CGWindowID, at: Date)?
    private var clickNumber = Int64(Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 100_000)) * 10
    private var said: String?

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
        others = Set(Self.listed(all: true).filter { $0.pid == pid && $0.id != windowID }.map(\.id))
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

    func press(at point: CGPoint, clicks: Int, right: Bool) -> GhostPress {
        guard var element = element(at: point) else { return .nothing("그 자리에서 누를 것을 찾지 못함") }
        // Something of the app's lies there that is not the window and not what it opened since: a window the user had.
        if let owner = Self.element(element, kAXWindowAttribute), !CFEqual(owner, window), spot(point)?.id == windowID { return .refused("그 자리에는 그 앱의 다른 창이 있음") }
        func outcome(_ why: String?) -> GhostPress { why.map { .refused($0) } ?? .done }
        var seen: [String] = []
        for _ in 0..<8 {
            let role: String = Self.value(element, kAXRoleAttribute) ?? ""
            let subrole: String = Self.value(element, kAXSubroleAttribute) ?? ""
            seen.append(role)
            let can = Self.actions(element)
            if right {
                if can.contains(kAXShowMenuAction as String) { return outcome(perform(element, kAXShowMenuAction)) }
            } else if Self.textRoles.contains(role) || subrole == "AXSearchField" {
                if subrole == (kAXSecureTextFieldSubrole as String) { return .refused("비밀번호 칸이라 누르지 않음") }
                guard Self.set(element, kAXFocusedAttribute, kCFBooleanTrue) else { return .nothing("그 글 칸에 들어가지 못함") }
                // In a long text the spot matters (where the caret goes, which word a double click takes): a
                // mouse signal says that. A one-line field is simply entered, and a double click takes all of it.
                if role == (kAXTextAreaRole as String) { return .partly }
                if clicks >= 2 { selectAll(element) }
                return .done
            } else if clicks >= 2, can.contains("AXOpen") {
                return outcome(perform(element, "AXOpen"))
            } else if can.contains(kAXPressAction as String) {
                // The second and third click of a double or triple click: the first one already pressed it.
                return clicks >= 2 ? .done : outcome(perform(element, kAXPressAction))
            } else if Self.rowRoles.contains(role) {
                // A double click on a row that cannot be opened by name is left to the mouse signals.
                if clicks >= 2 { break }
                if Self.set(element, kAXSelectedAttribute, kCFBooleanTrue) { return .done }
            } else if Self.areaRoles.contains(role) {
                // An empty spot of a page or a pane — or a drawing in it that says nothing about itself: the
                // pane is entered, and the click itself is left to a mouse signal.
                if role != (kAXWindowRole as String), Self.set(element, kAXFocusedAttribute, kCFBooleanTrue) { return .partly }
                break
            }
            guard let parent = Self.element(element, kAXParentAttribute) else { break }
            element = parent
        }
        return .nothing("그 자리에는 뒤에서 누를 수 있는 것이 없음 (그 자리의 것: \(seen.prefix(3).joined(separator: " < ")))")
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
        guard var element = element(at: point) else { return "그 자리에서 스크롤할 것을 찾지 못함" }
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
        // No scroll bar to move (a web page, a drawing): the wheel, as a signal to the app alone.
        if wheel(at: point, down: down, right: right) {
            said = "스크롤 막대가 없어서 바퀴 신호로 보냄. 사진이 그대로면 key로 Page_Down · Page_Up을 쓸 것"
            return nil
        }
        // Not even that: Page Down, Page Up or the arrow keys, into whatever is at that spot.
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
        let bare = flags.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty
        // A key that writes something carries what it writes: otherwise the keyboard layout in use decides, and
        // with a Korean one a "b" arrives as "ㅠ". A shortcut is found by its key, and carries nothing.
        send(code, down: down, flags: flags, units: bare ? Self.written(code, shift: flags.contains(.maskShift)) : nil)
        return nil
    }

    /// What a key writes on a US keyboard.
    nonisolated static func written(_ code: CGKeyCode, shift: Bool) -> [UniChar]? {
        guard let pair = keys[code] else { return nil }
        return Array((shift ? pair.1 : pair.0).utf16)
    }

    nonisolated private static let keys: [CGKeyCode: (String, String)] = [
        0: ("a", "A"), 1: ("s", "S"), 2: ("d", "D"), 3: ("f", "F"), 4: ("h", "H"), 5: ("g", "G"), 6: ("z", "Z"), 7: ("x", "X"), 8: ("c", "C"), 9: ("v", "V"),
        11: ("b", "B"), 12: ("q", "Q"), 13: ("w", "W"), 14: ("e", "E"), 15: ("r", "R"), 16: ("y", "Y"), 17: ("t", "T"), 18: ("1", "!"), 19: ("2", "@"),
        20: ("3", "#"), 21: ("4", "$"), 22: ("6", "^"), 23: ("5", "%"), 24: ("=", "+"), 25: ("9", "("), 26: ("7", "&"), 27: ("-", "_"), 28: ("8", "*"),
        29: ("0", ")"), 30: ("]", "}"), 31: ("o", "O"), 32: ("u", "U"), 33: ("[", "{"), 34: ("i", "I"), 35: ("p", "P"), 37: ("l", "L"), 38: ("j", "J"),
        39: ("'", "\""), 40: ("k", "K"), 41: (";", ":"), 42: ("\\", "|"), 43: (",", "<"), 44: ("/", "?"), 45: ("n", "N"), 46: ("m", "M"), 47: (".", ">"),
        49: (" ", " "), 50: ("`", "~"),
    ]

    /// Characters, as keys that carry them, to the app alone. (Putting the text in through the accessibility
    /// interface where the keys seemed not to arrive was tried and taken out: an app in the background tells of
    /// its new text late — a browser's page by a tenth of a second and more — and the text then went in twice.
    /// Whether it arrived is for the next picture to show, as with the mouse signals.)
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

    // MARK: Mouse signals

    private typealias SetWindowLocation = @convention(c) (CGEvent, CGPoint) -> Void
    /// Says where in its window an event is. Not in the headers; looked up by name, and done without if it is gone.
    private static let setWindowLocation: SetWindowLocation? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSetWindowLocation") else { return nil }
        return unsafeBitCast(symbol, to: SetWindowLocation.self)
    }()
    /// The field that names the window an event is for. Not in the headers either.
    private static let windowField = CGEventField(rawValue: 51)

    /// The window and what the app opened over it since, front to back.
    private func own() -> [Listed] {
        if let listing, Date().timeIntervalSince(listing.at) < 0.05 { return listing.own }
        let found = Self.listed().filter { $0.pid == pid && ($0.id == windowID || !others.contains($0.id)) && $0.layer >= 0 && $0.alpha > 0.05 && $0.frame.width >= 8 && $0.frame.height >= 8 }
        listing = (Date(), found)
        return found
    }

    /// Which of them shows at a spot.
    private func spot(_ point: CGPoint) -> Listed? { own().first { $0.frame.contains(point) } }

    /// What the app has at a point. The app is asked first. Where it has no answer — it has none for a window
    /// that is on no display, and may have none for a spot it does not take for its own — the answer is found by
    /// going down from the window that holds the point, through whatever of its contents holds it.
    private func element(at point: CGPoint) -> AXUIElement? {
        var found: AXUIElement?
        let error = AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &found)
        if error == .success, let found { return found }
        // An app that does not answer at all is not asked a hundred more things.
        guard error != .cannotComplete, let hit = spot(point) else { return nil }
        var top: AXUIElement? = hit.id == windowID ? window : nil
        if top == nil {
            let windows: [AXUIElement] = Self.value(app, kAXWindowsAttribute) ?? []
            top = windows.first { candidate in
                guard let frame = Self.frame(of: candidate) else { return false }
                return abs(frame.minX - hit.frame.minX) < 3 && abs(frame.minY - hit.frame.minY) < 3 && abs(frame.width - hit.frame.width) < 3 && abs(frame.height - hit.frame.height) < 3
            }
        }
        guard var element = top else { return nil }
        for _ in 0..<40 {
            let children: [AXUIElement] = Self.value(element, kAXChildrenAttribute) ?? []
            // What comes last is drawn last, and lies on top.
            let next = children.suffix(600).last { child in
                guard let frame = Self.frame(of: child) else { return false }
                return frame.width > 0 && frame.height > 0 && frame.contains(point)
            }
            guard let next else { break }
            element = next
        }
        return element
    }

    func reaches(_ point: CGPoint) -> Bool { spot(point) != nil }

    func holds(_ id: Int) -> Bool { own().contains { Int($0.id) == id } }

    func takeNote() -> String? {
        defer { said = nil }
        return said
    }

    @discardableResult
    private func signal(_ type: CGEventType, at point: CGPoint, in hit: Listed, button: Int, clicks: Int, flags: CGEventFlags) -> Bool {
        guard let place = Self.setWindowLocation, let field = Self.windowField,
              let event = CGEvent(mouseEventSource: mouseSource, mouseType: type, mouseCursorPosition: point, mouseButton: CGMouseButton(rawValue: UInt32(button)) ?? .left) else { return false }
        event.flags = flags
        event.setIntegerValueField(.mouseEventNumber, value: clickNumber)
        event.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
        event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button))
        if type == .leftMouseDown || type == .rightMouseDown || type == .otherMouseDown || type == .leftMouseDragged || type == .rightMouseDragged || type == .otherMouseDragged {
            event.setDoubleValueField(.mouseEventPressure, value: 1)
        }
        event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(pid))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(hit.id))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(hit.id))
        event.setIntegerValueField(field, value: Int64(hit.id))
        // From the top left corner of the window's frame, downwards.
        place(event, CGPoint(x: point.x - hit.frame.minX, y: point.y - hit.frame.minY))
        event.setIntegerValueField(.eventSourceUserData, value: stamp)
        event.postToPid(pid)
        return true
    }

    /// The app is told that it has become the active one, or no longer is — it alone: nothing changes on screen.
    private func tell(active: Bool) {
        NSEvent.otherEvent(with: .appKitDefined, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: Int(windowID),
                           context: nil, subtype: active ? 1 : 2, data1: 0, data2: 0)?.cgEvent?.postToPid(pid)
    }

    /// Before a button goes down by signal. An app in the background takes a click on most of its views only in
    /// its key window, and only while it believes itself active. Both are said to it alone: nothing comes to the
    /// front on screen, and the user's keyboard stays with the app they are in. (Tried on macOS 26.3 against
    /// AppKit views that refuse a window's first click: without this the click is dropped, with it it lands.)
    private func engage(_ hit: Listed) -> String? {
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid {
            // Really in front, so really active — and its key window is the user's unless it is this one.
            if hit.id == windowID, let focused = Self.element(app, kAXFocusedWindowAttribute), !CFEqual(focused, window) {
                blocked = .otherWindow
                return GhostObstacle.otherWindow.words
            }
            toldActive = false
            return nil
        }
        // Once for a window, and again when it has been a while: the user may have been in the app meanwhile.
        if let engaged, engaged.window == hit.id, Date().timeIntervalSince(engaged.at) <= 2 { return nil }
        engaged = (hit.id, Date())
        tell(active: true)
        toldActive = true
        usleep(6_000)
        // A menu takes its clicks as they come, and a click beside it would close it: only ordinary windows
        // (the one the work is in, a sheet, a dialog) are made the key one first.
        guard hit.layer == 0 else { return nil }
        // A click one point outside the window's corner: it reaches no view, and makes the window the key one.
        let corner = CGPoint(x: hit.frame.minX - 1, y: hit.frame.minY - 1)
        clickNumber += 1
        signal(.leftMouseDown, at: corner, in: hit, button: 0, clicks: 1, flags: [])
        usleep(2_000)
        signal(.leftMouseUp, at: corner, in: hit, button: 0, clicks: 1, flags: [])
        usleep(24_000)
        return nil
    }

    func mouse(_ motion: HandsInput.Motion, at point: CGPoint, button: Int, clicks: Int, flags: CGEventFlags) -> String? {
        let kinds: (down: CGEventType, up: CGEventType, drag: CGEventType) = button == 1 ? (.rightMouseDown, .rightMouseUp, .rightMouseDragged)
            : button == 0 ? (.leftMouseDown, .leftMouseUp, .leftMouseDragged) : (.otherMouseDown, .otherMouseUp, .otherMouseDragged)
        let cannot = "마우스 신호를 만들지 못함 (이 macOS에서는 뒤에서 보내는 길이 막힘)"
        switch motion {
        case .move:
            // Hovering: for what an app shows under the pointer. Many apps look at the real pointer instead.
            if let hit = spot(point) { signal(.mouseMoved, at: point, in: hit, button: 0, clicks: 0, flags: flags) }
        case .down:
            guard let hit = spot(point) else { return "그 자리에는 이 앱의 창이 없음" }
            if let why = engage(hit) { return why }
            clickNumber += 1
            guard signal(kinds.down, at: point, in: hit, button: button, clicks: clicks, flags: flags) else { return cannot }
            held = (hit, button, point)
            pressedAt = Date()
        case .drag:
            guard let held else { return "버튼이 눌려 있지 않음" }
            guard signal(kinds.drag, at: point, in: held.window, button: button, clicks: clicks, flags: flags) else { return cannot }
            self.held?.at = point
        case .up:
            guard let held else { return nil }
            self.held = nil
            // A button that comes up in the same instant it went down is no click to some apps.
            let since = Date().timeIntervalSince(pressedAt)
            if since < 0.012 { usleep(UInt32((0.012 - since) * 1_000_000)) }
            guard signal(kinds.up, at: point, in: held.window, button: button, clicks: clicks, flags: flags) else { return cannot }
        }
        return nil
    }

    private func wheel(at point: CGPoint, down: Double, right: Double) -> Bool {
        guard let hit = spot(point), let place = Self.setWindowLocation, let field = Self.windowField,
              let event = CGEvent(scrollWheelEvent2Source: mouseSource, units: .pixel, wheelCount: 2, wheel1: Int32(-down), wheel2: Int32(-right), wheel3: 0) else { return false }
        event.location = point
        event.flags = []
        event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(pid))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(hit.id))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(hit.id))
        event.setIntegerValueField(field, value: Int64(hit.id))
        place(event, CGPoint(x: point.x - hit.frame.minX, y: point.y - hit.frame.minY))
        event.setIntegerValueField(.eventSourceUserData, value: stamp)
        event.postToPid(pid)
        return true
    }

    func leave() {
        // A button that is still down by signal comes up where it was last: no app is left in the middle of a drag.
        if let held {
            let up: CGEventType = held.button == 1 ? .rightMouseUp : held.button == 0 ? .leftMouseUp : .otherMouseUp
            signal(up, at: held.at, in: held.window, button: held.button, clicks: 1, flags: [])
        }
        held = nil
        // What it was told is taken back — unless the user has really brought it to the front meanwhile.
        if toldActive, NSWorkspace.shared.frontmostApplication?.processIdentifier != pid { tell(active: false) }
        toldActive = false
        engaged = nil
        said = nil
    }

    // MARK: Seeing

    func extras(pixelsPerPoint: CGFloat) async -> [(image: CGImage, frame: CGRect)] {
        let more = own().filter { $0.id != windowID }
        guard !more.isEmpty, let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) else { return [] }
        var out: [(image: CGImage, frame: CGRect)] = []
        for entry in more.prefix(6).reversed() {
            guard let found = content.windows.first(where: { $0.windowID == entry.id }),
                  let image = try? await Self.capture(found, size: entry.frame.size, pixelsPerPoint: pixelsPerPoint) else { continue }
            out.append((image, entry.frame))
        }
        return out
    }

    private static func capture(_ window: SCWindow, size: CGSize, pixelsPerPoint: CGFloat) async throws -> CGImage {
        let configuration = SCStreamConfiguration()
        configuration.width = max(8, Int((size.width * pixelsPerPoint).rounded()))
        configuration.height = max(8, Int((size.height * pixelsPerPoint).rounded()))
        configuration.scalesToFit = true
        configuration.showsCursor = false
        configuration.ignoreShadowsSingleWindow = true
        return try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: window), configuration: configuration)
    }

    func image(pixelsPerPoint: CGFloat) async -> CGImage? {
        guard let frame else { return nil }
        if shareable == nil {
            let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            shareable = content?.windows.first { $0.windowID == windowID }
        }
        guard let shareable else { return nil }
        do {
            return try await Self.capture(shareable, size: frame.size, pixelsPerPoint: pixelsPerPoint)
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

    /// The windows on screen, front to back — numbers only. `all`: also the ones put away or on another desktop.
    nonisolated static func listed(all: Bool = false) -> [Listed] {
        let entries = CGWindowListCopyWindowInfo(all ? [.optionAll, .excludeDesktopElements] : [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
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
