import AppKit
import Observation
import QuartzCore
import SwiftUI

/// What the line around the notch stands for at one moment — plain values, so the rules can be probed.
struct NotchProgressShowing: Equatable {
    enum Kind: Equatable { case timer, lesson, breakTime, lunch }
    var kind: Kind
    var title: String
    /// The stretch of time the full line stands for.
    var start: Date
    var end: Date
    /// A paused countdown: the share that is left, standing still.
    var frozen: Double? = nil

    /// The share of the time that is left: 1 at the start, 0 at the end.
    func remaining(at now: Date) -> Double {
        if let frozen { return min(1, max(0, frozen)) }
        let total = end.timeIntervalSince(start)
        guard total > 0 else { return 0 }
        return min(1, max(0, end.timeIntervalSince(now) / total))
    }

    /// Seconds until the line is one pixel shorter at each end, for an outline `length` points long — never
    /// more often than twice a second (a one-minute timer), never more than 30 s apart.
    func step(length: CGFloat, pixels: CGFloat) -> TimeInterval {
        let total = end.timeIntervalSince(start)
        guard frozen == nil, total > 0, length > 0, pixels > 0 else { return 30 }
        return min(30, max(0.5, 2 * total / Double(length * pixels)))
    }
}

/// Which of the things with an end gets the line.
enum NotchProgressPlan {
    /// The countdown timer as it stands at the moment of the look.
    struct Countdown: Equatable {
        /// Running: seconds left.
        var remaining: TimeInterval? = nil
        /// Paused: seconds left.
        var paused: TimeInterval? = nil
        /// What it was set to.
        var duration: TimeInterval
    }

    struct Pick: Equatable {
        var showing: NotchProgressShowing?
        /// When to look again although nothing was heard: what is shown ends, or the next lesson begins.
        var nextLook: Date?
    }

    private static func kind(of segment: SchoolTimeline.Segment) -> NotchProgressShowing.Kind? {
        switch segment.kind {
        case .lesson: return .lesson
        case .breakTime: return .breakTime
        case .lunch: return .lunch
        case .free, .beforeSchool, .tail, .plain: return nil
        }
    }

    /// A running countdown comes first (the user just set it), then the lesson, break or lunch that is on,
    /// then a paused countdown. `countdown` and `segments` are nil / empty when that source is switched off.
    static func pick(now: Date, countdown: Countdown?, segments: [SchoolTimeline.Segment]) -> Pick {
        let upcoming = segments.filter { kind(of: $0) != nil && $0.start > now }.map(\.start).min()
        if let countdown, let left = countdown.remaining, left > 0, countdown.duration > 0 {
            let end = now.addingTimeInterval(left)
            return Pick(showing: NotchProgressShowing(kind: .timer, title: "타이머", start: end.addingTimeInterval(-countdown.duration), end: end), nextLook: end)
        }
        if let segment = segments.first(where: { kind(of: $0) != nil && $0.start <= now && now < $0.end }), let kind = kind(of: segment) {
            return Pick(showing: NotchProgressShowing(kind: kind, title: segment.title, start: segment.start, end: segment.end), nextLook: segment.end)
        }
        if let countdown, let left = countdown.paused, left > 0, countdown.duration > 0 {
            return Pick(showing: NotchProgressShowing(kind: .timer, title: "타이머", start: now, end: now, frozen: left / countdown.duration), nextLook: upcoming)
        }
        return Pick(showing: nil, nextLook: upcoming)
    }
}

/// "노치 진행선": while a lesson, a break or the countdown timer is running, a thin line around the camera
/// housing shows how much of it is left — the whole outline at the start, shrinking toward the middle of
/// the lower edge. It keeps out of the visualizer's way: while the bars move, the line is hidden.
///
/// What runs when:
/// - switched off, no notch, the display asleep → nothing (no timer, no window);
/// - on, nothing to show → at most one one-shot timer for the start of the next lesson;
/// - on, showing → one one-shot timer per pixel the line loses (every 12.5 s for a 50-minute lesson), each
///   of which sets two numbers on a layer. Nothing is drawn in this process.
@MainActor
@Observable
final class NotchProgress {
    private(set) var isEnabled: Bool
    private(set) var showsSchool: Bool
    private(set) var showsTimer: Bool
    /// What the line stands for right now (nil: nothing to show).
    private(set) var showing: NotchProgressShowing?
    private(set) var hasNotch = false
    private(set) var isPreviewing = false
    /// The line is there but hidden while the visualizer's bars move.
    private(set) var hiddenBySound = false

    /// The school clock and today's timeline; the countdown as it stands.
    @ObservationIgnored private let day: () -> (now: Date, segments: [SchoolTimeline.Segment])
    @ObservationIgnored private let countdown: () -> NotchProgressPlan.Countdown?
    @ObservationIgnored private weak var notch: NotchVisualizer?
    @ObservationIgnored private let persists: Bool
    @ObservationIgnored private var window: NotchOverlayWindow?
    @ObservationIgnored private var view: NotchProgressView?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var displayAsleep = false
    @ObservationIgnored private var watching = false
    /// Which observation is the current one: a source switched on or off starts a new one, and the old one is ignored.
    @ObservationIgnored private var watchID = 0
    @ObservationIgnored private var previewEnd: DispatchWorkItem?
    @ObservationIgnored private var fullScreen: Bool?
    /// A run that only takes a picture of the popup never puts a line at the notch.
    @ObservationIgnored private let headless = ProcessInfo.processInfo.environment["ATFM_SNAPSHOT"] != nil || CommandLine.arguments.contains("--probe")
    /// Debug: how long the last look decided to wait (nil: no timer).
    @ObservationIgnored private(set) var debugWait: TimeInterval?
    /// Debug: every decision, in numbers (never a lesson's name).
    @ObservationIgnored var trace: ((String) -> Void)?
    @ObservationIgnored private(set) var debugSteps = 0

    static let previewLength: CFTimeInterval = 5

    private enum Key {
        static let enabled = "notchProgressEnabled"
        static let school = "notchProgressSchool"
        static let timer = "notchProgressTimer"
    }

    /// `enabled` nil = the saved switch; a fixed value is never saved (test runs).
    init(notch: NotchVisualizer?, day: @escaping () -> (now: Date, segments: [SchoolTimeline.Segment]),
         countdown: @escaping () -> NotchProgressPlan.Countdown?, enabled: Bool? = nil) {
        self.notch = notch
        self.day = day
        self.countdown = countdown
        persists = enabled == nil && !SoundPanel.simulated
        let defaults = UserDefaults.standard
        isEnabled = enabled ?? defaults.bool(forKey: Key.enabled)
        showsSchool = enabled != nil ? true : defaults.object(forKey: Key.school) as? Bool ?? true
        showsTimer = enabled != nil ? true : defaults.object(forKey: Key.timer) as? Bool ?? true
        hasNotch = NotchGeometry.current() != nil
    }

    /// The app's instance. Anywhere but the installed app it stays off — so a test run never reads the school
    /// calendar and never puts a window at the notch — unless ATFM_DEBUG_NOTCH_PROGRESS asks for it:
    /// "on" / "off", plus "timer90" (a made-up countdown of 90 s that started at launch; "paused" holds it at
    /// two thirds), joined with commas. Lessons then come from the made-up day only (ATFM_DEBUG_SCHOOL_SAMPLE=1).
    static func make(notch: NotchVisualizer, school: SchoolTicker, timers: TimerCenter) -> NotchProgress {
        let env = ProcessInfo.processInfo.environment
        let installed = Bundle.main.bundleURL.deletingLastPathComponent().lastPathComponent == "Applications"
        guard let debug = env["ATFM_DEBUG_NOTCH_PROGRESS"] else {
            let real = installed && !SoundPanel.simulated
            return NotchProgress(notch: notch,
                                 day: { [weak school] in
                                     guard let school else { return (Date(), []) }
                                     let today = school.schoolDay()
                                     return (today.now, today.timeline.segments)
                                 },
                                 countdown: { [weak timers] in
                                     guard let timers else { return nil }
                                     // Read all three, so that a change to any of them is heard.
                                     let ends = timers.endsAt, paused = timers.pausedRemaining, duration = timers.duration
                                     return NotchProgressPlan.Countdown(remaining: ends.map { max(0, $0.timeIntervalSinceNow) }, paused: paused, duration: duration)
                                 },
                                 enabled: real ? nil : false)
        }
        let words = debug.split(separator: ",").map(String.init)
        let sample = env["ATFM_DEBUG_SCHOOL_SAMPLE"] == "1"
        let launched = Date()
        let length = words.compactMap { $0.hasPrefix("timer") ? Double($0.dropFirst(5)) : nil }.first
        let paused = words.contains("paused")
        return NotchProgress(notch: notch,
                             day: { [weak school] in
                                 guard sample, let school else { return (Date(), []) }
                                 let today = school.schoolDay()
                                 return (today.now, today.timeline.segments)
                             },
                             countdown: {
                                 guard let length else { return nil }
                                 if paused { return NotchProgressPlan.Countdown(paused: length * 2 / 3, duration: length) }
                                 return NotchProgressPlan.Countdown(remaining: max(0, length - Date().timeIntervalSince(launched)), duration: length)
                             },
                             enabled: !words.contains("off"))
    }

    // MARK: Settings

    func setEnabled(_ on: Bool) {
        guard on != isEnabled else { return }
        isEnabled = on
        store(on, Key.enabled)
        sync(why: "switch")
    }

    func setShowsSchool(_ on: Bool) {
        guard on != showsSchool else { return }
        showsSchool = on
        store(on, Key.school)
        rewatch()
        sync(why: "sources")
    }

    func setShowsTimer(_ on: Bool) {
        guard on != showsTimer else { return }
        showsTimer = on
        store(on, Key.timer)
        rewatch()
        sync(why: "sources")
    }

    private func store(_ value: Bool, _ key: String) {
        guard persists else { return }
        UserDefaults.standard.set(value, forKey: key)
    }

    // MARK: Life cycle

    /// Called once at launch. Nothing happens here unless the line is switched on.
    func start() {
        guard !started else { return }
        started = true
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync(why: "screens") }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.displayAsleep = true; self?.sync(why: "display asleep") }
        }
        workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.displayAsleep = false; self?.sync(why: "display awake") }
        }
        sync(why: "launch")
    }

    /// Quitting.
    func shutdown() {
        timer?.invalidate()
        timer = nil
        previewEnd?.cancel()
        window?.orderOut(nil)
    }

    /// One observation at a time on everything the line depends on: the school day, the countdown, the
    /// visualizer's colour and whether its bars are moving.
    private func watch() {
        guard !watching else { return }
        watching = true
        let id = watchID
        withObservationTracking {
            if showsSchool { _ = day() }
            if showsTimer { _ = countdown() }
            if let notch { _ = (notch.paint, notch.rainbow, notch.isMoving, notch.showsInFullScreen) }
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.watchID == id else { return }
                self.watching = false
                self.sync(why: "something changed")
            }
        }
    }

    /// What is watched depends on which sources are on: the next look starts a new observation.
    private func rewatch() {
        watchID += 1
        watching = false
    }

    // MARK: The decision

    /// Looks at the clock, the school day and the countdown, and brings the line in line. Safe to call at any
    /// time, any number of times.
    func sync(why: String = "") {
        timer?.invalidate()
        timer = nil
        debugWait = nil
        let found = NotchGeometry.current()
        if hasNotch != (found != nil) { hasNotch = found != nil }
        guard started, isEnabled, let geometry = found?.geometry, !displayAsleep else {
            if showing != nil { showing = nil }
            if hiddenBySound { hiddenBySound = false }
            endPreview(resync: false)
            window?.orderOut(nil)
            trace?("\(why): off (enabled \(isEnabled ? 1 : 0) · notch \(found != nil ? 1 : 0) · asleep \(displayAsleep ? 1 : 0))")
            return
        }
        watch()
        place(geometry)
        guard !isPreviewing else { return }       // the preview has the line until it ends
        let moment = day()
        let pick = NotchProgressPlan.pick(now: moment.now, countdown: showsTimer ? countdown() : nil, segments: showsSchool ? moment.segments : [])
        if showing != pick.showing { showing = pick.showing }
        let moving = notch?.isMoving == true
        if hiddenBySound != (moving && pick.showing != nil) { hiddenBySound = moving && pick.showing != nil }
        guard let showing = pick.showing else {
            view?.setShown(false, animated: true)
            hideWhenFaded()
            schedule(pick.nextLook.map { $0.timeIntervalSince(moment.now) })
            trace?("\(why): nothing to show · next look \(pick.nextLook.map { String(format: "in %.0f s", $0.timeIntervalSince(moment.now)) } ?? "never")")
            return
        }
        let fraction = showing.remaining(at: moment.now)
        show()
        view?.set(fraction: CGFloat(fraction), dim: showing.frozen != nil)
        view?.setShown(!moving, animated: true)
        debugSteps += 1
        // The next pixel — or, while the bars hide the line, only the moment what is shown ends.
        var wait: TimeInterval? = pick.nextLook.map { max(0.05, $0.timeIntervalSince(moment.now) + 0.02) }
        if showing.frozen == nil, !moving {
            let step = showing.step(length: geometry.outlineLength, pixels: window?.backingScaleFactor ?? 2)
            wait = min(wait ?? step, step)
        }
        schedule(wait)
        trace?(String(format: "%@: %@ %.4f left%@%@ · next look %@", why, "\(showing.kind)", fraction, showing.frozen != nil ? " (paused)" : "",
                      moving ? " · hidden while the bars move" : "", wait.map { String(format: "in %.2f s", $0) } ?? "never"))
    }

    private func schedule(_ wait: TimeInterval?) {
        debugWait = wait.map { max(0.05, $0) }
        guard let wait else { return }
        let delay = max(0.05, wait)
        let next = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync(why: "timer") }
        }
        next.tolerance = min(2, delay * 0.2)
        RunLoop.main.add(next, forMode: .common)
        timer = next
    }

    // MARK: Window

    private func show() {
        guard !headless else { return }
        if window == nil {
            let window = NotchOverlayWindow()
            let view = NotchProgressView(frame: .zero)
            window.contentView = view
            self.window = window
            self.view = view
            if let geometry = NotchGeometry.current()?.geometry { place(geometry) }
        }
        if window?.isVisible != true { window?.orderFrontRegardless() }
    }

    /// The window frame and the outline follow the notch (a display was added, removed or rescaled), and the colour the visualizer's.
    private func place(_ geometry: NotchGeometry) {
        guard let window, let view else { return }
        let margin = NotchProgressView.margin
        let frame = NSRect(x: geometry.rect.minX - margin, y: geometry.rect.minY - margin,
                           width: geometry.rect.width + margin * 2, height: geometry.rect.height + margin)
        if window.frame != frame { window.setFrame(frame, display: false) }
        let inside = NSRect(origin: .zero, size: frame.size)
        if view.frame != inside { view.frame = inside }
        let wanted = notch?.showsInFullScreen ?? false
        if fullScreen != wanted {
            fullScreen = wanted
            window.setFullScreen(wanted)
        }
        let paint = notch?.paint ?? NotchVisualizer.swatches[0].color
        view.configure(geometry: geometry, origin: CGPoint(x: margin, y: margin),
                       color: CGColor(srgbRed: paint.r, green: paint.g, blue: paint.b, alpha: 1), rainbow: notch?.rainbow ?? false)
    }

    /// Nothing to show: the window goes once the line has faded.
    private func hideWhenFaded() {
        guard let window, window.isVisible else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + NotchProgressView.fade + 0.05) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.showing == nil, !self.isPreviewing else { return }
                self.window?.orderOut(nil)
            }
        }
    }

    // MARK: Preview

    /// Five seconds of the line running out, so that its place and colour can be judged without waiting for a lesson.
    func preview() {
        guard let geometry = NotchGeometry.current()?.geometry else { return }
        timer?.invalidate()
        timer = nil
        previewEnd?.cancel()
        if !isPreviewing { isPreviewing = true }
        show()
        place(geometry)
        view?.setShown(true, animated: false)
        view?.run(from: 1, to: 0, over: Self.previewLength)
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.endPreview(resync: true) } }
        previewEnd = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.previewLength + 0.3, execute: work)
    }

    private func endPreview(resync: Bool) {
        guard isPreviewing else { return }
        isPreviewing = false
        previewEnd?.cancel()
        previewEnd = nil
        view?.endRun()
        if resync { sync(why: "preview over") }
    }

    // MARK: Debug

    /// Debug: the line as the window server shows it (own-window capture, no screen recording permission; blank
    /// while the screen is locked) — or, with ATFM_SNAPSHOT_OFFSCREEN=1, the same shapes painted without it.
    func debugCapture(to path: String) {
        guard let view, let window else { NSLog("ATFM notch progress: no window to capture"); return }
        NSLog("ATFM notch progress: window %@ level %d visible %d · %@", NSStringFromRect(window.frame), window.level.rawValue, window.isVisible ? 1 : 0, view.debugState())
        let rep: NSBitmapImageRep?
        if ProcessInfo.processInfo.environment["ATFM_SNAPSHOT_OFFSCREEN"] == "1" {
            rep = view.picture()
        } else {
            rep = CGWindowListCreateImage(.null, .optionIncludingWindow, CGWindowID(window.windowNumber), [.boundsIgnoreFraming, .bestResolution])
                .map { NSBitmapImageRep(cgImage: $0) }
        }
        guard let rep, let data = rep.representation(using: .png, properties: [:]) else { NSLog("ATFM notch progress: capture failed"); return }
        try? data.write(to: URL(fileURLWithPath: path))
        NSLog("ATFM notch progress: still %d × %d px written", rep.pixelsWide, rep.pixelsHigh)
    }
}

/// The line itself: the notch's outline, a point outside it, as a faint track with the part that is left on
/// top. Two gradient layers seen through two stroked shapes; shortening the line is two numbers on one of them.
final class NotchProgressView: NSView {
    /// Room around the notch that the window needs.
    static let margin: CGFloat = 8
    static let lineWidth: CGFloat = 4
    /// The middle of the stroke lies this far outside the outline, so a point of it reaches under the housing
    /// whether the system's measure of the notch is exact or a point off.
    static let offset: CGFloat = 1
    static let trackAlpha: Float = 0.22
    static let pausedAlpha: Float = 0.45
    static let fade: CFTimeInterval = 0.35

    private let stage = CALayer()
    private let track = CAGradientLayer(), line = CAGradientLayer()
    private let trackShape = CAShapeLayer(), lineShape = CAShapeLayer()
    private var outline: CGPath?
    private var span: ClosedRange<CGFloat> = 0...1
    private var color = CGColor(red: 0.30, green: 0.72, blue: 1, alpha: 1)
    private var rainbow = false
    private(set) var fraction: CGFloat = 1
    private var dim = false
    private var shown = false

    override var isOpaque: Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer = CALayer()               // a layer of our own: the view never draws, so it has no backing store
        wantsLayer = true
        stage.opacity = 0
        layer?.addSublayer(stage)
        for (sheet, shape, alpha) in [(track, trackShape, Self.trackAlpha), (line, lineShape, Float(1))] {
            shape.fillColor = nil
            shape.strokeColor = CGColor(gray: 0, alpha: 1)
            shape.lineWidth = Self.lineWidth
            shape.lineCap = .round
            shape.lineJoin = .round
            sheet.opacity = alpha
            sheet.mask = shape
            stage.addSublayer(sheet)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The outline of a notch whose lower-left corner is at `origin`, pushed out by `offset`: down the left
    /// side, around the lower corners, up the right side. Symmetric, so its middle is the middle of the lower edge.
    static func outline(of geometry: NotchGeometry, origin: CGPoint, offset d: CGFloat) -> CGPath {
        let w = geometry.rect.width, h = geometry.rect.height, r = geometry.cornerRadius
        let path = CGMutablePath()
        path.move(to: CGPoint(x: origin.x - d, y: origin.y + h))
        path.addLine(to: CGPoint(x: origin.x - d, y: origin.y + r))
        path.addArc(center: CGPoint(x: origin.x + r, y: origin.y + r), radius: r + d, startAngle: .pi, endAngle: .pi * 1.5, clockwise: false)
        path.addLine(to: CGPoint(x: origin.x + w - r, y: origin.y - d))
        path.addArc(center: CGPoint(x: origin.x + w - r, y: origin.y + r), radius: r + d, startAngle: .pi * 1.5, endAngle: .pi * 2, clockwise: false)
        path.addLine(to: CGPoint(x: origin.x + w + d, y: origin.y + h))
        return path
    }

    /// The part of the line that shows for a share that is left: it shrinks from both ends toward the middle.
    static func stroke(for fraction: CGFloat) -> (start: CGFloat, end: CGFloat) {
        let left = min(1, max(0, fraction))
        return ((1 - left) / 2, (1 + left) / 2)
    }

    private func paints() -> [CGColor] {
        guard rainbow else { return [color, color] }
        return stride(from: 0.0, through: 1.0, by: 0.125).map { NSColor(hue: min(0.86, $0) * 0.92, saturation: 0.82, brightness: 1, alpha: 1).cgColor }
    }

    /// `origin` is the notch's lower-left corner in this view. A colour that is only different fades over.
    func configure(geometry: NotchGeometry, origin: CGPoint, color: CGColor, rainbow: Bool) {
        let path = Self.outline(of: geometry, origin: origin, offset: Self.offset)
        let sameShape = outline == path && stage.frame == bounds
        let sameLook = self.color == color && self.rainbow == rainbow
        guard !sameShape || !sameLook else { return }
        outline = path
        self.color = color
        self.rainbow = rainbow
        span = origin.x...(origin.x + geometry.rect.width)
        CATransaction.begin()
        if sameShape { CATransaction.setAnimationDuration(0.7) } else { CATransaction.setDisableActions(true) }
        stage.frame = bounds
        let pixels = window?.backingScaleFactor ?? 2
        for (sheet, shape) in [(track, trackShape), (line, lineShape)] {
            sheet.frame = bounds
            sheet.contentsScale = pixels
            sheet.colors = paints()
            sheet.startPoint = CGPoint(x: bounds.width > 0 ? span.lowerBound / bounds.width : 0, y: 0.5)
            sheet.endPoint = CGPoint(x: bounds.width > 0 ? span.upperBound / bounds.width : 1, y: 0.5)
            shape.frame = bounds
            shape.contentsScale = pixels
            shape.path = path
        }
        CATransaction.commit()
        apply(animated: false)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let pixels = window?.backingScaleFactor ?? 2
        for layer in [track, line, trackShape, lineShape] as [CALayer] { layer.contentsScale = pixels }
    }

    /// How much is left, and whether it is standing still (a paused countdown is fainter).
    func set(fraction: CGFloat, dim: Bool) {
        let next = min(1, max(0, fraction))
        // A jump (another lesson, a timer set again) glides; the pixel-sized steps of a running clock just happen.
        let jump = abs(next - self.fraction) > 0.02 && shown
        self.fraction = next
        self.dim = dim
        apply(animated: jump)
    }

    private func apply(animated: Bool) {
        let ends = Self.stroke(for: fraction)
        CATransaction.begin()
        if animated { CATransaction.setAnimationDuration(0.45) } else { CATransaction.setDisableActions(true) }
        lineShape.strokeStart = ends.start
        lineShape.strokeEnd = ends.end
        line.isHidden = fraction <= 0.0005
        line.opacity = dim ? Self.pausedAlpha : 1
        CATransaction.commit()
    }

    /// Fades the whole line in or out (the bars are moving, or there is nothing to show).
    func setShown(_ on: Bool, animated: Bool) {
        guard on != shown else { return }
        shown = on
        CATransaction.begin()
        if animated { CATransaction.setAnimationDuration(Self.fade) } else { CATransaction.setDisableActions(true) }
        stage.opacity = on ? 1 : 0
        CATransaction.commit()
    }

    /// The preview: the line running from one share to another, moved by the render server.
    func run(from: CGFloat, to: CGFloat, over duration: CFTimeInterval) {
        let a = Self.stroke(for: from), b = Self.stroke(for: to)
        fraction = min(1, max(0, to))
        dim = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        line.isHidden = false
        line.opacity = 1
        lineShape.strokeStart = b.start
        lineShape.strokeEnd = b.end
        for (key, from, to) in [("strokeStart", a.start, b.start), ("strokeEnd", a.end, b.end)] {
            let animation = CABasicAnimation(keyPath: key)
            animation.fromValue = from
            animation.toValue = to
            animation.duration = duration
            animation.timingFunction = CAMediaTimingFunction(name: .linear)
            lineShape.add(animation, forKey: "run." + key)
        }
        CATransaction.commit()
    }

    func endRun() {
        lineShape.removeAnimation(forKey: "run.strokeStart")
        lineShape.removeAnimation(forKey: "run.strokeEnd")
        apply(animated: false)
    }

    func debugState() -> String {
        let shape = lineShape.presentation() ?? lineShape
        return String(format: "shown %d · stage opacity %.2f · stroke %.4f…%.4f · line opacity %.2f hidden %d", shown ? 1 : 0,
                      (stage.presentation() ?? stage).opacity, shape.strokeStart, shape.strokeEnd, line.opacity, line.isHidden ? 1 : 0)
    }

    // MARK: Without a window

    /// The same picture painted with Core Graphics — the same outline, the same two ends — for looking at it
    /// where there is no window server to ask (the probe's sheet, a capture behind the lock screen).
    func draw(in context: CGContext) {
        guard let outline, shown || stage.opacity > 0 else { return }
        func paint(_ path: CGPath, alpha: CGFloat) {
            context.saveGState()
            context.addPath(path.copy(strokingWithWidth: Self.lineWidth, lineCap: .round, lineJoin: .round, miterLimit: 2))
            context.clip()
            if rainbow, let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: paints().map { $0.copy(alpha: alpha)! } as CFArray, locations: nil) {
                context.drawLinearGradient(gradient, start: CGPoint(x: span.lowerBound, y: 0), end: CGPoint(x: span.upperBound, y: 0),
                                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            } else {
                context.setFillColor(color.copy(alpha: alpha) ?? color)
                context.fill(bounds)
            }
            context.restoreGState()
        }
        paint(outline, alpha: CGFloat(Self.trackAlpha))
        guard fraction > 0.0005 else { return }
        let ends = Self.stroke(for: fraction)
        paint(Path(outline).trimmedPath(from: ends.start, to: ends.end).cgPath, alpha: dim ? CGFloat(Self.pausedAlpha) : 1)
    }

    /// `draw(in:)` as a bitmap of the view.
    func picture(pixels: CGFloat = 2) -> NSBitmapImageRep? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * pixels), pixelsHigh: Int(bounds.height * pixels), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = bounds.size
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        draw(in: context.cgContext)
        return rep
    }
}
