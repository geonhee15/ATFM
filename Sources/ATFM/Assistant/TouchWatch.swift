import AppKit

/// What the user's hand did that counts as taking the Mac back.
enum TouchKind: String, Equatable {
    case key, click, scroll, move

    /// Why the hands stopped, in the bar's own words.
    var words: String {
        switch self {
        case .key: return "네가 키보드를 눌러서 멈췄어"
        case .click: return "네가 마우스를 눌러서 멈췄어"
        case .scroll: return "네가 스크롤해서 멈췄어"
        case .move: return "네가 마우스를 움직여서 멈췄어"
        }
    }
}

/// Tells a hand on the Mac from everything else that passes through its input: what ATFM posts itself, a palm
/// resting on the trackpad, a mouse that shivers by a pixel, a scroll that is still coasting.
///
/// It has no clock and no I/O of its own — it is given the events and their times, so the same events always
/// give the same answer.
struct TouchSense {
    struct Event: Equatable {
        enum Sort: Equatable { case keyDown, mouseDown, scroll, move }
        var sort: Sort
        /// Seconds on any clock that only goes forward.
        var at: Double
        /// ATFM posted it itself.
        var own = false
        var dx = 0.0, dy = 0.0
        /// A scroll that goes on by itself after the fingers have left.
        var coasting = false
    }

    /// How far the pointer has to end up from where it was, and within how long, to be a hand that moved it.
    var travel = 10.0
    var within = 0.6
    /// A scroll has to add up to this much within the same time.
    var scroll = 6.0

    private var moves: [(at: Double, dx: Double, dy: Double)] = []
    private var scrolls: [(at: Double, amount: Double)] = []

    /// The kind of touch this event completes, if it does.
    mutating func take(_ event: Event) -> TouchKind? {
        guard !event.own else { return nil }
        switch event.sort {
        case .keyDown:
            return .key
        case .mouseDown:
            return .click
        case .scroll:
            guard !event.coasting else { return nil }
            scrolls.removeAll { event.at - $0.at > within }
            scrolls.append((event.at, abs(event.dx) + abs(event.dy)))
            guard scrolls.reduce(0, { $0 + $1.amount }) >= scroll else { return nil }
            scrolls = []
            return .scroll
        case .move:
            moves.removeAll { event.at - $0.at > within }
            moves.append((event.at, event.dx, event.dy))
            // Where it ended up, not how far it wandered: a shiver adds up to nothing.
            let x = moves.reduce(0) { $0 + $1.dx }, y = moves.reduce(0) { $0 + $1.dy }
            guard (x * x + y * y).squareRoot() >= travel else { return nil }
            moves = []
            return .move
        }
    }

    mutating func reset() {
        moves = []
        scrolls = []
    }
}

/// Watches the Mac's input while the assistant's hands are at work, and remembers when the user's own hand last
/// did something that means "mine again": a key, a click, a scroll, the pointer moved on purpose.
///
/// What ATFM posts itself carries a stamp (and its process id) and is never taken for the user. Nothing about
/// an event is kept but its kind and its time.
@MainActor
final class TouchWatch {
    static let shared = TouchWatch()
    /// Rides on every event ATFM posts, so that it is known as its own wherever it comes back.
    nonisolated static let stamp: Int64 = 0x4154_464D

    private(set) var last: (at: Date, kind: TouchKind)?
    private var sense = TouchSense()
    private var monitor: Any?
    private var users = 0
    private let me = Int64(ProcessInfo.processInfo.processIdentifier)

    var isRunning: Bool { monitor != nil }
    var lastTouch: Date { last?.at ?? .distantPast }

    /// Counted: whoever started it stops it, and it runs until the last one has.
    func start() {
        users += 1
        guard monitor == nil else { return }
        sense.reset()
        last = nil
        let kinds: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel,
                                            .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        monitor = NSEvent.addGlobalMonitorForEvents(matching: kinds) { [weak self] event in
            MainActor.assumeIsolated { self?.saw(event) }
        }
    }

    func stop() {
        users = max(0, users - 1)
        guard users == 0, let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
    }

    private func saw(_ event: NSEvent) {
        var own = false
        if let raw = event.cgEvent {
            own = raw.getIntegerValueField(.eventSourceUserData) == Self.stamp || raw.getIntegerValueField(.eventSourceUnixProcessID) == me
        }
        var sort = TouchSense.Event.Sort.move
        var dx = 0.0, dy = 0.0, coasting = false
        switch event.type {
        case .keyDown:
            sort = .keyDown
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            sort = .mouseDown
        case .scrollWheel:
            sort = .scroll
            dx = Double(event.scrollingDeltaX)
            dy = Double(event.scrollingDeltaY)
            // One notch of a wheel is a hand for sure; a trackpad counts in points.
            if !event.hasPreciseScrollingDeltas {
                dx *= 10
                dy *= 10
            }
            coasting = event.momentumPhase != []
        default:
            dx = Double(event.deltaX)
            dy = Double(event.deltaY)
        }
        if let kind = sense.take(TouchSense.Event(sort: sort, at: event.timestamp, own: own, dx: dx, dy: dy, coasting: coasting)) {
            last = (Date(), kind)
        }
    }
}
