import CoreGraphics
import Foundation

/// A frame of the live feed boiled down to 64 × 40 grey cells: enough to say how much of the screen changed
/// and where, and cheap enough to make for every frame.
struct FeedPrint: Equatable {
    static let columns = 64
    static let rows = 40
    /// The menu bar (clock, tickers) does not count as a change.
    static let skippedRows = 2
    /// A cell has changed when its grey moved by more than this (a blinking cursor stays under it).
    static let step = 12

    /// Row after row, the top row first.
    var cells: [UInt8]

    init(cells: [UInt8]) {
        self.cells = cells.count == Self.columns * Self.rows ? cells : [UInt8](repeating: 0, count: Self.columns * Self.rows)
    }

    init(image: CGImage) {
        var cells = [UInt8](repeating: 0, count: Self.columns * Self.rows)
        cells.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: Self.columns, height: Self.rows, bitsPerComponent: 8, bytesPerRow: Self.columns,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: Self.columns, height: Self.rows))
        }
        self.cells = cells
    }

    func change(from old: FeedPrint) -> FeedChange {
        var count = 0, left = Self.columns, right = -1, top = Self.rows, bottom = -1
        for row in Self.skippedRows..<Self.rows {
            let start = row * Self.columns
            for column in 0..<Self.columns where abs(Int(cells[start + column]) - Int(old.cells[start + column])) > Self.step {
                count += 1
                if column < left { left = column }
                if column > right { right = column }
                if row < top { top = row }
                if row > bottom { bottom = row }
            }
        }
        guard count > 0 else { return .none }
        let box = CGRect(x: Double(left) / Double(Self.columns), y: Double(top) / Double(Self.rows),
                         width: Double(right - left + 1) / Double(Self.columns), height: Double(bottom - top + 1) / Double(Self.rows))
        return FeedChange(cells: count, share: Double(count) / Double(Self.columns * (Self.rows - Self.skippedRows)), box: box)
    }
}

struct FeedChange: Equatable {
    var cells = 0
    /// The share of the counted cells that differ, 0…1.
    var share = 0.0
    /// Around everything that differs, in 0…1 of the frame, from the top left.
    var box: CGRect?

    static let none = FeedChange()
}

/// Turns the stream of frames into moments worth showing to Claude. The feed runs all the time and costs
/// nothing to watch; showing costs money, so this decides when, and how little is enough:
///
/// - nothing is shown while the screen is what Claude saw last,
/// - a change is shown once it has settled (or after a while, when it never does),
/// - a screen in steady motion — a film, a game — is shown at a slow pace,
/// - a change in one corner is shown as that corner in full sharpness plus a small picture of the whole
///   (`patch`), the way a video only stores what moved; a whole sharp picture (`full`) comes with a new scene
///   and every minute and a half,
/// - scenes that came and went in between are kept as small pictures.
///
/// Pure, so made-up minutes can be run through it.
struct FeedMind: Equatable {
    /// Between two frames: the screen is moving (five cells and more — the pointer alone, or a letter typed, is not).
    static let stir = 0.002
    /// Between two frames: this much at once is a film or a scroll, not somebody typing (fifteen cells).
    static let flow = 0.006
    /// Against what Claude saw last: worth showing (ten cells: a short line of text, a small dialog).
    static let worth = 0.004
    /// A little change (four cells: a badge, a word), shown once a minute has gone by.
    static let drip = 0.0015
    static let dripAfter: TimeInterval = 60
    /// A change that will not settle is shown after this long all the same.
    static let patience: TimeInterval = 8
    /// A new scene.
    static let cut = 0.35
    /// Still for this long: the change has settled.
    static let settle: TimeInterval = 1.2
    /// Flowing without a break for this long is a film, not work …
    static let steadyAfter: TimeInterval = 20
    /// … and is shown no more often than this.
    static let steadyGap: TimeInterval = 30
    /// A whole sharp picture at least this often.
    static let fullEvery: TimeInterval = 90
    /// A changed corner larger than this share of the screen is shown as the whole screen.
    static let patchArea = 0.35
    /// A frame this different from the last kept one is a scene of its own.
    static let sceneStep = 0.12
    static let keepGap: TimeInterval = 0.7
    static let mostKept = 6

    struct Kept: Equatable {
        var id: Int
        var print: FeedPrint
        var at: Date
    }

    enum Shape: Equatable {
        /// The whole screen, sharp.
        case full
        /// The whole screen small, and this part of it (0…1, from the top left) sharp.
        case patch(CGRect)
        /// Nothing new to show.
        case same
    }

    struct Plan: Equatable {
        var shape: Shape
        /// Scenes that came and went since the last time, oldest first (ids from `saw`).
        var earlier: [Int] = []
        var change = FeedChange.none
        var steady = false
    }

    private(set) var latest: FeedPrint?
    private(set) var latestAt: Date?
    /// What Claude saw last.
    private(set) var sent: FeedPrint?
    private(set) var lastGlance: Date?
    private(set) var lastFull: Date?
    private(set) var lastMotion: Date?
    private(set) var lastFlow: Date?
    /// When the unbroken run of flowing that is going on began.
    private(set) var flowSince: Date?
    private(set) var kept: [Kept] = []
    /// When the screen first moved after Claude was last shown it.
    private(set) var pendingSince: Date?
    private var serial = 0

    /// Watching begins: the first picture is shown after a few seconds, not at once.
    mutating func begin(at now: Date, gap: TimeInterval) {
        self = FeedMind()
        lastGlance = now.addingTimeInterval(5 - gap)
    }

    /// Everything seen so far is dropped (the screen had to be left alone for a while); the next picture is a whole one.
    mutating func blank(at now: Date) {
        let glance = lastGlance
        self = FeedMind()
        lastGlance = glance
        _ = now
    }

    /// A frame arrived. Returns an id when its picture is worth keeping as a scene of its own.
    mutating func saw(_ print: FeedPrint, at now: Date) -> Int? {
        defer { latest = print; latestAt = now }
        guard let before = latest else { return nil }
        let step = print.change(from: before)
        if step.share >= Self.flow {
            if lastFlow.map({ now.timeIntervalSince($0) > Self.settle * 1.5 }) ?? true { flowSince = now }
            lastFlow = now
        }
        if step.share >= Self.stir {
            lastMotion = now
            if pendingSince == nil { pendingSince = now }
        }
        let against = kept.last?.print ?? sent
        guard let against, print.change(from: against).share >= Self.sceneStep,
              kept.last.map({ now.timeIntervalSince($0.at) >= Self.keepGap }) ?? true else { return nil }
        serial += 1
        kept.append(Kept(id: serial, print: print, at: now))
        if kept.count > Self.mostKept { kept.removeFirst() }
        return serial
    }

    func isSteady(at now: Date) -> Bool {
        guard let lastFlow, let flowSince, now.timeIntervalSince(lastFlow) <= Self.settle * 1.5 else { return false }
        return now.timeIntervalSince(flowSince) >= Self.steadyAfter
    }

    /// Whether the screen moved within the last seconds.
    func moved(within seconds: TimeInterval, at now: Date) -> Bool {
        lastMotion.map { now.timeIntervalSince($0) <= seconds } ?? false
    }

    /// How the screen differs from what Claude saw last.
    var pending: FeedChange {
        guard let latest else { return .none }
        guard let sent else { return FeedChange(cells: FeedPrint.columns * FeedPrint.rows, share: 1, box: CGRect(x: 0, y: 0, width: 1, height: 1)) }
        return latest.change(from: sent)
    }

    /// The least time between two pictures right now.
    func wait(gap: TimeInterval, at now: Date) -> TimeInterval { isSteady(at: now) ? max(gap * 3, Self.steadyGap) : gap }

    /// Whether there is something to show now. `gap`: the least time between two pictures.
    func due(at now: Date, gap: TimeInterval) -> Bool {
        guard latest != nil else { return false }
        let since = lastGlance.map { now.timeIntervalSince($0) } ?? .infinity
        let wait = wait(gap: gap, at: now)
        guard since >= wait else { return false }
        let change = pending.share
        guard change >= Self.worth || (change >= Self.drip && since >= Self.dripAfter) else { return false }
        // Shown once it has come to rest — or, when it will not, a while after it began to move.
        if lastMotion.map({ now.timeIntervalSince($0) >= Self.settle }) ?? true { return true }
        return pendingSince.map { now.timeIntervalSince($0) >= min(max(gap, 4), Self.patience) } ?? true
    }

    /// What to show. `whole`: a sharp picture of everything is wanted whatever changed (the user went still, or asked).
    func plan(at now: Date, whole: Bool = false) -> Plan {
        guard let latest else { return Plan(shape: .same) }
        let steady = isSteady(at: now)
        guard let sent else { return Plan(shape: .full, change: pending, steady: steady) }
        let change = latest.change(from: sent)
        let earlier = kept.filter { $0.print.change(from: sent).share >= Self.sceneStep && $0.print.change(from: latest).share >= Self.sceneStep }
            .suffix(2).map(\.id)
        var plan = Plan(shape: .full, earlier: earlier, change: change, steady: steady)
        let fullDue = lastFull.map { now.timeIntervalSince($0) >= Self.fullEvery } ?? true
        if whole || fullDue || change.share >= Self.cut { return plan }
        guard let box = change.box, change.share >= Self.drip else {
            plan.shape = .same
            return plan
        }
        let padded = Self.pad(box)
        if padded.width * padded.height <= Self.patchArea { plan.shape = .patch(padded) }
        return plan
    }

    /// A cell and a half of room on every side, and never a sliver.
    static func pad(_ box: CGRect) -> CGRect {
        let dx = 1.5 / Double(FeedPrint.columns), dy = 1.5 / Double(FeedPrint.rows)
        var rect = box.insetBy(dx: -dx, dy: -dy)
        if rect.width < 0.2 { rect = rect.insetBy(dx: -(0.2 - rect.width) / 2, dy: 0) }
        if rect.height < 0.14 { rect = rect.insetBy(dx: 0, dy: -(0.14 - rect.height) / 2) }
        if rect.minX < 0 { rect.origin.x = 0 }
        if rect.minY < 0 { rect.origin.y = 0 }
        if rect.maxX > 1 { rect.origin.x = max(0, 1 - rect.width) }
        if rect.maxY > 1 { rect.origin.y = max(0, 1 - rect.height) }
        return rect.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    /// Claude has been shown the latest frame.
    mutating func glanced(at now: Date, shape: Shape) {
        sent = latest
        lastGlance = now
        if shape == .full { lastFull = now }
        kept = []
        pendingSince = nil
    }
}

/// How often the watcher may show the screen: the pace the user picked, slowed down as the day's money runs out
/// so the last third of it lasts.
enum FeedPace: Int, CaseIterable, Identifiable {
    case five = 5, ten = 10, twenty = 20, thirty = 30

    static let standard = FeedPace.ten
    var id: Int { rawValue }
    var title: String { "\(rawValue)초" }

    /// `used`: the share of the day's limit that is spent, 0…1.
    static func gap(_ pace: FeedPace, used: Double) -> TimeInterval {
        TimeInterval(pace.rawValue) * (used >= 0.8 ? 4 : used >= 0.5 ? 2 : 1)
    }
}

/// How the screen is watched.
enum WatchStyle: String, CaseIterable, Identifiable {
    /// A feed that never stops; Claude is shown what changed.
    case live
    /// One picture every few minutes.
    case photo

    var id: String { rawValue }
    var title: String { self == .live ? "실시간" : "가끔 한 장" }
}
