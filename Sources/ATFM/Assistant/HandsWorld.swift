import AppKit

/// A window as the window server lists it: enough to tell whether what is under a point is still what it was.
struct HandsWindow: Equatable {
    var id: Int
    var owner: pid_t
    /// Global points, top left origin.
    var frame: CGRect
    var layer: Int

    /// The one on top at a point, in a list that goes from front to back.
    static func top(at point: CGPoint, in windows: [HandsWindow]) -> HandsWindow? {
        windows.first { $0.frame.contains(point) }
    }

    /// The same window in the same place (a point or two of drift is a shadow or a rounding, not a move).
    static func same(_ a: HandsWindow?, _ b: HandsWindow?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return a.id == b.id && abs(a.frame.minX - b.frame.minX) <= 2 && abs(a.frame.minY - b.frame.minY) <= 2
            && abs(a.frame.width - b.frame.width) <= 2 && abs(a.frame.height - b.frame.height) <= 2
    }
}

struct HandsDisplay: Equatable {
    var id: CGDirectDisplayID
    /// Global points, top left origin: the main display starts at 0,0 and the others lie around it.
    var bounds: CGRect
}

/// What the hands put into the Mac.
enum HandsInput: Equatable {
    enum Motion: String { case move, down, up, drag }
    /// `button`: 0 left, 1 right, 2 middle.
    case mouse(Motion, at: CGPoint, button: Int, clicks: Int, flags: UInt64)
    case key(code: UInt16, down: Bool, flags: UInt64)
    /// Characters that ride on the event itself, whatever the keyboard layout.
    case text(units: [UInt16], down: Bool)
    case scroll(vertical: Int32, horizontal: Int32, flags: UInt64)

    /// For the trace: what happens, never what is typed.
    var words: String {
        switch self {
        case .mouse(let motion, let at, let button, _, _):
            return "\(button == 1 ? "right " : button == 2 ? "other " : "")\(motion.rawValue) \(Int(at.x)),\(Int(at.y))"
        case .key(let code, let down, let flags): return "key \(code) \(down ? "down" : "up") flags \(flags)"
        case .text(let units, let down): return down ? "type \(units.count) units" : "type up"
        case .scroll(let vertical, let horizontal, _): return "scroll \(vertical),\(horizontal)"
        }
    }
}

/// Everything the hands and the marks on the screen deal with outside themselves: where the user's own hands
/// are, what is in front, what the screen looks like, and the way input gets into the Mac. The app uses the
/// real Mac (`SystemWorld`); the checks use a made-up one, so that nothing they do reaches a real screen.
@MainActor
protocol HandsWorld: AnyObject {
    /// When a hand last touched the keyboard, mouse or trackpad.
    var lastTouch: Date { get }
    /// What that touch was, where the world can tell.
    var touchKind: TouchKind? { get }
    /// `lastTouch` never moves for what was posted here: the world knows its own input from the user's.
    var tellsOwnInput: Bool { get }
    /// The user's hands are watched from here on (or no longer). Counted: every `true` needs its `false`.
    func watchTouches(_ on: Bool)
    var isLocked: Bool { get }
    /// A password field has the keyboard.
    var isTypingSecret: Bool { get }
    /// The bundle identifier of the app in front.
    var frontApp: String { get }
    var mouse: CGPoint { get }
    /// The main display first.
    var displays: [HandsDisplay] { get }
    /// Other apps' windows on screen, front to back.
    func windows() -> [HandsWindow]
    /// A spot on one of ATFM's own windows that takes clicks.
    func isOwn(_ point: CGPoint) -> Bool
    func look(display: CGDirectDisplayID?, width: CGFloat, hiding: Set<String>) async throws -> ScreenPicture
    /// One part of the screen (global points), as sharp as the display has it.
    func zoom(_ region: CGRect, display: CGDirectDisplayID?, hiding: Set<String>) async throws -> ScreenPicture
    /// The tiny grey version of what a display shows right now, to tell whether it has come to rest.
    func glance(display: CGDirectDisplayID?, hiding: Set<String>) async -> [UInt8]?
    func post(_ input: HandsInput)
    /// Why the window the work is in cannot be seen or reached right now — for a world that works in one window.
    var obstacle: GhostObstacle? { get }
    /// Why what was just posted could not be done. Asked once: the next call says nil.
    func takeTrouble() -> String?
    /// How what was just posted was done, where the model should know. Asked once.
    func takeNote() -> String?
    /// What the pictures show, where that is not simply the screen.
    var pictureNote: String? { get }
    /// What was just posted is known to have been done as asked — pressed through what the app says of itself —
    /// rather than sent and hoped for. Asked once.
    func takeSure() -> Bool
    /// This world presses things by their names, and looks after the menu a right click opens.
    var goesByName: Bool { get }
    /// A right click that is looked after until it is known what came of it (see `GhostTarget.contextMenu`).
    func contextMenu(at point: CGPoint, pick path: [String]) async -> GhostMenu
    /// What can be pressed by its name in the window the work is in (before the first action: the one in front),
    /// and that window's name. Empty where that cannot be told, or must not be.
    func elements(limit: Int, hiding: Set<String>) async -> (window: String, all: [GhostElement])
    func press(named name: String, kind: String?, near: CGPoint?, wait: Double) async -> GhostNamed
}

extension HandsWorld {
    var touchKind: TouchKind? { nil }
    var tellsOwnInput: Bool { false }
    func watchTouches(_ on: Bool) {}
    var obstacle: GhostObstacle? { nil }
    func takeTrouble() -> String? { nil }
    func takeNote() -> String? { nil }
    var pictureNote: String? { nil }
    func takeSure() -> Bool { false }
    var goesByName: Bool { false }
    func contextMenu(at point: CGPoint, pick path: [String]) async -> GhostMenu { .refused("여기서는 쓸 수 없음") }
    func elements(limit: Int, hiding: Set<String>) async -> (window: String, all: [GhostElement]) { ("", []) }
    func press(named name: String, kind: String?, near: CGPoint?, wait: Double) async -> GhostNamed { .refused("여기서는 쓸 수 없음") }
}

/// The real Mac — or, in a run on made-up data, the made-up screen `ScreenEye` draws: such a run goes
/// through every motion and posts nothing.
@MainActor
final class SystemWorld: HandsWorld {
    static let shared = SystemWorld()
    private static let scratch = ProcessInfo.processInfo.environment["ATFM_DEBUG_DATA_DIR"] != nil

    private let source = CGEventSource(stateID: .privateState)
    private var pretendMouse = CGPoint(x: 400, y: 300)

    /// While the hands work, a touch is what `TouchWatch` takes for one (a key, a click, a scroll, the pointer
    /// moved on purpose) — not any event at all: the hands' own input, a palm on the trackpad and a mouse that
    /// shivers by a pixel used to end the work.
    var lastTouch: Date { !Self.scratch && TouchWatch.shared.isRunning ? TouchWatch.shared.lastTouch : ScreenEye.lastTouch }
    var touchKind: TouchKind? { Self.scratch ? nil : TouchWatch.shared.last?.kind }
    var tellsOwnInput: Bool { !Self.scratch }
    func watchTouches(_ on: Bool) {
        guard !Self.scratch else { return }
        if on { TouchWatch.shared.start() } else { TouchWatch.shared.stop() }
    }
    var isLocked: Bool { !Self.scratch && StatusTicker.screenIsLocked }
    var isTypingSecret: Bool { ScreenEye.isTypingSecret }

    var frontApp: String {
        Self.scratch ? ScreenEye.scene().bundleID : NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
    }

    var mouse: CGPoint { Self.scratch ? pretendMouse : CGEvent(source: nil)?.location ?? .zero }

    var displays: [HandsDisplay] {
        if Self.scratch { return [HandsDisplay(id: 0, bounds: CGRect(x: 0, y: 0, width: 1512, height: 982))] }
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return [] }
        let main = CGMainDisplayID()
        return ids.prefix(Int(count)).map { HandsDisplay(id: $0, bounds: CGDisplayBounds($0)) }
            .sorted { ($0.id == main ? 0 : 1, $0.bounds.minX, $0.bounds.minY) < ($1.id == main ? 0 : 1, $1.bounds.minX, $1.bounds.minY) }
    }

    func windows() -> [HandsWindow] {
        if Self.scratch {           // one window, the made-up front app's: it changes when that app does
            let scene = ScreenEye.scene()
            return [HandsWindow(id: abs(scene.bundleID.hashValue % 100_000) + 1, owner: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), layer: 0)]
        }
        let me = ProcessInfo.processInfo.processIdentifier
        let listed = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let screens = displays.map(\.bounds)
        return listed.compactMap { entry in
            guard let id = entry[kCGWindowNumber as String] as? Int, let owner = entry[kCGWindowOwnerPID as String] as? pid_t, owner != me,
                  (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let box = entry[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: box), frame.width > 1, frame.height > 1 else { return nil }
            let window = HandsWindow(id: id, owner: owner, frame: frame, layer: entry[kCGWindowLayer as String] as? Int ?? 0)
            return Self.isVeil(window, screens: screens) ? nil : window
        }
    }

    /// A see-through sheet the system (or a helper app) keeps over a whole display, above the ordinary windows:
    /// it is always "on top" and never what a spot on the screen shows, so it does not count as a window there.
    nonisolated static func isVeil(_ window: HandsWindow, screens: [CGRect]) -> Bool {
        guard window.layer != 0 else { return false }
        if window.layer < 0 { return true }
        return screens.contains { screen in
            let shared = screen.intersection(window.frame)
            return !shared.isNull && shared.width * shared.height >= screen.width * screen.height * 0.9
        }
    }

    func isOwn(_ point: CGPoint) -> Bool {
        guard !Self.scratch, let main = NSScreen.screens.first else { return false }
        let number = NSWindow.windowNumber(at: NSPoint(x: point.x, y: main.frame.maxY - point.y), belowWindowWithWindowNumber: 0)
        return NSApp.windows.contains { $0.windowNumber == number && !$0.ignoresMouseEvents }
    }

    func look(display: CGDirectDisplayID?, width: CGFloat, hiding: Set<String>) async throws -> ScreenPicture {
        try await ScreenEye.look(width: width, hiding: hiding, display: display)
    }

    func zoom(_ region: CGRect, display: CGDirectDisplayID?, hiding: Set<String>) async throws -> ScreenPicture {
        try await ScreenEye.look(width: 1568, hiding: hiding, display: display, region: region)
    }

    func glance(display: CGDirectDisplayID?, hiding: Set<String>) async -> [UInt8]? {
        try? await ScreenEye.look(width: 240, hiding: hiding, display: display).print
    }

    func post(_ input: HandsInput) {
        if case .mouse(_, let at, _, _, _) = input { pretendMouse = at }
        guard !Self.scratch else { return }
        let event: CGEvent?
        switch input {
        case .mouse(let motion, let at, let button, let clicks, let flags):
            let type: CGEventType
            switch (motion, button) {
            case (.move, _): type = .mouseMoved
            case (.drag, 0): type = .leftMouseDragged
            case (.drag, 1): type = .rightMouseDragged
            case (.drag, _): type = .otherMouseDragged
            case (.down, 0): type = .leftMouseDown
            case (.down, 1): type = .rightMouseDown
            case (.down, _): type = .otherMouseDown
            case (.up, 0): type = .leftMouseUp
            case (.up, 1): type = .rightMouseUp
            case (.up, _): type = .otherMouseUp
            }
            event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: at, mouseButton: button == 1 ? .right : button == 2 ? .center : .left)
            event?.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
            event?.flags = CGEventFlags(rawValue: flags)
        case .key(let code, let down, let flags):
            event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            event?.flags = CGEventFlags(rawValue: flags)
        case .text(let units, let down):
            event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
            event?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: units)
            event?.flags = []
        case .scroll(let vertical, let horizontal, let flags):
            event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: vertical, wheel2: horizontal, wheel3: 0)
            event?.flags = CGEventFlags(rawValue: flags)
        }
        // Marked as ATFM's own, so that the watch over the user's hands does not take it for theirs.
        event?.setIntegerValueField(.eventSourceUserData, value: TouchWatch.stamp)
        event?.post(tap: .cgSessionEventTap)
    }
}
