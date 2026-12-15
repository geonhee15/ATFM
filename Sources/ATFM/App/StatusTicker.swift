import AppKit
import QuartzCore

/// How a line that carried ✓ and ✗ ended.
enum TickerAnswer: String {
    case approve, reject
    /// The words were clicked instead: "show me where this came from".
    case opened
    /// Nobody clicked anything while it was up.
    case timedOut
    /// Something else took the menu bar over (the bubble, a timer read-out).
    case cancelled
}

/// The two things a question in the menu bar can be answered with.
enum TickerMark { case approve, reject }

/// Turns the menu-bar star into a line of text — with a small picture in front — and back ("⏱ 12분 후 수학").
///
/// Cheap by construction: nothing is installed in the status button while idle; a display link runs only
/// while something moves — the half second the item changes width (capped at 60 fps), then at 30 fps for
/// the second and a half the little picture plays, redrawing just its own square — the rest of the five
/// seconds is a still picture, and a turn is skipped outright when the menu bar cannot be seen.
@MainActor
final class StatusTicker: NSObject {
    private enum Stage { case idle, opening, holding, closing }

    fileprivate let statusItem: NSStatusItem
    private let overlay = TickerOverlayView()
    private var stage: Stage = .idle
    private var link: CADisplayLink?
    private var holdTimer: Timer?
    private var savedImage: NSImage?
    private var baseWidth: CGFloat = 0
    private var wideWidth: CGFloat = 0
    private var stageStart: CFTimeInterval = 0
    private var stageDuration: CFTimeInterval = 0
    private var hold: TimeInterval = 5
    private var completion: (() -> Void)?
    private var showStart: CFTimeInterval = 0
    /// The picture plays its animation this time (not under Reduce Motion or Low Power Mode).
    private var animatesIcon = false
    /// A line with ✓ and ✗ on it waits for this.
    private var answer: ((TickerAnswer) -> Void)?
    private var outcome: TickerAnswer = .timedOut
    private var chose = false
    /// How far a line too long for its room has to slide to show its end.
    private var scrollDistance: CGFloat = 0
    private var holdStart: CFTimeInterval = 0
    private var iconRested = true
    /// Debug: called with the stage name as the animation moves along.
    var trace: ((String) -> Void)?
    /// Debug: how many frames the display link has asked for since the last `show`.
    fileprivate var frameCount = 0

    static let font = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
    fileprivate static let inset: CGFloat = 8
    /// Between the picture and the text.
    fileprivate static let iconGap: CGFloat = 5
    /// The picture starts moving once it has faded in far enough to be seen.
    private static let iconDelay: CFTimeInterval = 0.3
    fileprivate static let maxTextWidth: CGFloat = 260
    /// The widest the words of a question get; a longer line slides along behind that window.
    fileprivate static let askTextWidth: CGFloat = 300

    init(statusItem: NSStatusItem) {
        self.statusItem = statusItem
    }

    var isShowing: Bool { stage != .idle }

    /// The star is there to be replaced and somebody can see it.
    var canShow: Bool {
        guard stage == .idle, let button = statusItem.button, let window = button.window else { return false }
        guard window.occlusionState.contains(.visible), !button.isHighlighted, button.title.isEmpty, button.image != nil else { return false }
        return !Self.screenIsLocked
    }

    static var screenIsLocked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (session["CGSSessionScreenIsLocked"] as? Bool) == true
    }

    /// Star → text, a pause, text → star. Returns false (and does nothing) when it cannot show right now.
    @discardableResult
    func show(_ text: String, icon: TickerIcon? = nil, hold: TimeInterval = 5, completion: @escaping () -> Void) -> Bool {
        present(text, icon: icon, hold: hold, asks: false, completion: completion)
    }

    /// The same swap with ✓ and ✗ at the end of the line. It stays for `hold` seconds, or — with nil — until
    /// one of the two is clicked. If this returns true, `answer` is called exactly once.
    @discardableResult
    func ask(_ text: String, icon: TickerIcon? = nil, hold: TimeInterval?, answer: @escaping (TickerAnswer) -> Void) -> Bool {
        guard present(text, icon: icon, hold: hold ?? .infinity, asks: true, completion: {}) else { return false }
        self.answer = answer
        return true
    }

    /// A question is up and has not been answered or taken down yet.
    var isAsking: Bool { answer != nil && stage != .idle }

    /// A click on the status button while a question is up, in the button's coordinates. True when the click
    /// was used up: it chose ✓ or ✗, or it came while the answered line was on its way out.
    func click(at point: NSPoint) -> Bool {
        guard isAsking else { return false }
        if chose || stage == .closing { return true }
        guard let mark = overlay.mark(at: point) else { return false }
        chose = true
        outcome = mark == .approve ? .approve : .reject
        holdTimer?.invalidate()
        holdTimer = nil
        if stage == .opening {              // answered before the line had finished arriving
            apply(progress: 1, width: 1)
            stage = .holding
        }
        stopLink()
        overlay.iconTime = TickerIcon.duration
        overlay.chosen = mark
        overlay.needsDisplay = true
        // The filled mark stays for a moment, then the line leaves.
        let timer = Timer(timeInterval: 0.45, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.stage == .holding else { return }
                self.begin(.closing, duration: self.overlay.reduceMotion ? 0.25 : 0.45)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        holdTimer = timer
        return true
    }

    /// Debug: a click in the middle of one of the marks, through the same path a real one takes.
    func debugClick(_ mark: TickerMark) -> Bool {
        let rect = overlay.markRect(mark)
        return click(at: NSPoint(x: rect.midX, y: rect.midY))
    }

    /// The click landed on the words of the question, not on a mark.
    func openedByClick() {
        guard isAsking, !chose else { return }
        chose = true
        outcome = .opened
    }

    /// How wide the words of a question may be. The item grows to the left and has to stop short of the
    /// notch (of the middle of a display without one), or the whole item drops out of the menu bar.
    private static func room(for button: NSStatusBarButton, lead: CGFloat) -> CGFloat {
        guard let window = button.window, let screen = window.screen else { return askTextWidth }
        let limit = screen.auxiliaryTopRightArea?.minX ?? (screen.frame.minX + screen.frame.width * 0.45)
        let free = window.frame.maxX - limit - 12 - lead - TickerOverlayView.actionsWidth - inset * 2
        return max(110, min(askTextWidth, free))
    }

    private static let scrollWait: CFTimeInterval = 1.6
    private static let scrollSpeed: CGFloat = 34            // points a second
    private static let scrollRest: CFTimeInterval = 2.2
    private static let scrollBack: CFTimeInterval = 0.6

    /// Seconds one pass of a long line takes: wait, slide to the end, wait, come back.
    private var scrollLength: CFTimeInterval {
        scrollDistance > 0 ? Self.scrollWait + Double(scrollDistance / Self.scrollSpeed) + Self.scrollRest + Self.scrollBack : 0
    }

    /// Where a long line is, `time` seconds into the hold.
    private func scroll(at time: CFTimeInterval) -> (offset: CGFloat, done: Bool) {
        guard scrollDistance > 0 else { return (0, true) }
        let travel = Double(scrollDistance / Self.scrollSpeed)
        if time < Self.scrollWait { return (0, false) }
        if time < Self.scrollWait + travel { return (scrollDistance * CGFloat((time - Self.scrollWait) / travel), false) }
        if time < Self.scrollWait + travel + Self.scrollRest { return (scrollDistance, false) }
        let t = (time - Self.scrollWait - travel - Self.scrollRest) / Self.scrollBack
        if t < 1 { return (scrollDistance * (1 - Self.easeInOutCubic(CGFloat(t))), false) }
        return (0, true)
    }

    private func present(_ text: String, icon: TickerIcon?, hold: TimeInterval, asks: Bool, completion: @escaping () -> Void) -> Bool {
        guard canShow, let button = statusItem.button, !text.isEmpty else { return false }
        answer = nil
        outcome = .timedOut
        chose = false
        let bounds = button.bounds
        guard bounds.width > 4, bounds.height > 4 else { return false }

        // The star exactly as the menu bar draws it right now, and the colour it is drawn in: the text
        // borrows that colour, so it matches the other menu-bar items in any appearance.
        let (sprite, ink) = Self.capture(button)
        let line = NSAttributedString(string: text, attributes: [.font: Self.font, .foregroundColor: ink])
        let fullWidth = ceil(line.size().width)
        let textWidth = min(fullWidth, asks ? Self.room(for: button, lead: Self.lead(icon)) : Self.maxTextWidth)
        scrollDistance = asks ? max(0, fullWidth - textWidth) : 0

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        baseWidth = bounds.width
        wideWidth = max(baseWidth, Self.lead(icon) + textWidth + (asks ? TickerOverlayView.actionsWidth : 0) + Self.inset * 2)
        self.hold = hold
        self.completion = completion
        frameCount = 0
        showStart = CACurrentMediaTime()
        animatesIcon = icon != nil && !reduceMotion && !ProcessInfo.processInfo.isLowPowerModeEnabled

        overlay.configure(star: sprite, line: line, icon: icon, ink: ink, baseWidth: baseWidth, textWidth: textWidth,
                          inset: Self.inset, lead: Self.lead(icon), reduceMotion: reduceMotion, asks: asks)
        overlay.progress = 0
        overlay.iconTime = animatesIcon ? 0 : TickerIcon.duration
        savedImage = button.image
        // A number instead of "square", so the width can be animated. AppKit lays a fixed-length button out
        // differently (shorter, and not quite on the same centre line), so the drawing is lifted by however far
        // the middle moved: the star must not jump when the swap begins or ends.
        let middle = button.convert(bounds, to: nil).midY
        statusItem.length = baseWidth
        button.image = nil
        button.superview?.layoutSubtreeIfNeeded()
        overlay.lift = middle - button.convert(button.bounds, to: nil).midY
        overlay.frame = button.bounds
        overlay.autoresizingMask = [.width, .height]
        button.addSubview(overlay)
        overlay.needsDisplay = true

        begin(.opening, duration: overlay.reduceMotion ? 0.25 : 0.55)
        return true
    }

    /// The room the picture takes in front of the text.
    fileprivate static func lead(_ icon: TickerIcon?) -> CGFloat { icon == nil ? 0 : TickerIcon.size + iconGap }

    /// Puts the star back at once (the user clicked, or a timer wants the menu bar).
    func cancel() {
        guard stage != .idle else { return }
        if answer != nil, !chose { outcome = .cancelled }
        finish()
    }

    // MARK: Animation

    private func begin(_ next: Stage, duration: CFTimeInterval) {
        stage = next
        stageStart = CACurrentMediaTime()
        stageDuration = duration
        trace?(next == .opening ? "opening" : "closing")
        stopLink()
        guard let button = statusItem.button else { return finish() }
        let link = button.displayLink(target: self, selector: #selector(step(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = CACurrentMediaTime()
        let t = min(1, max(0, now - stageStart) / max(0.01, stageDuration))
        frameCount += 1
        switch stage {
        case .opening:
            overlay.iconTime = iconTime(now)
            apply(progress: CGFloat(t), width: Self.easeOutQuart(CGFloat(t)))
            if t >= 1 { opened() }
        case .holding:
            // Only the little picture — and a line too long for its room — still move: redraw just those patches.
            var moving = false
            if !iconRested {
                let time = iconTime(now)
                overlay.iconTime = time
                overlay.setNeedsDisplay(overlay.iconRect)
                if time >= TickerIcon.duration { iconRested = true } else { moving = true }
            }
            if scrollDistance > 0 {
                let (offset, done) = scroll(at: now - holdStart)
                if offset != overlay.textScroll {
                    overlay.textScroll = offset
                    overlay.setNeedsDisplay(overlay.textRect)
                }
                if !done { moving = true }
            }
            if !moving { stopLink() }
        case .closing:
            overlay.iconTime = TickerIcon.duration
            apply(progress: CGFloat(1 - t), width: 1 - Self.easeInOutCubic(CGFloat(t)))
            if t >= 1 { finish() }
        case .idle:
            stopLink()
        }
    }

    /// Seconds into the picture's animation (its resting pose when it does not play).
    private func iconTime(_ now: CFTimeInterval) -> CFTimeInterval {
        animatesIcon ? min(TickerIcon.duration, max(0, now - showStart - Self.iconDelay)) : TickerIcon.duration
    }

    /// `progress` drives what is drawn (0 = star, 1 = text); `width` how far the item has opened.
    private func apply(progress: CGFloat, width: CGFloat) {
        statusItem.length = baseWidth + (wideWidth - baseWidth) * width
        overlay.progress = progress
        overlay.needsDisplay = true
    }

    private func opened() {
        stage = .holding
        trace?("holding")
        // The width is settled. The link stays only while the picture is still playing or a long line has
        // yet to slide past, and at half the rate.
        holdStart = CACurrentMediaTime()
        iconRested = !(animatesIcon && iconTime(holdStart) < TickerIcon.duration)
        if !iconRested || scrollDistance > 0 {
            link?.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
        } else {
            stopLink()
        }
        guard hold.isFinite else { return }             // a question that waits for its answer
        let timer = Timer(timeInterval: max(hold, scrollLength + (scrollDistance > 0 ? 3 : 0)), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.stage == .holding else { return }
                self.begin(.closing, duration: self.overlay.reduceMotion ? 0.25 : 0.45)
            }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        holdTimer = timer
    }

    private func finish() {
        stopLink()
        holdTimer?.invalidate()
        holdTimer = nil
        stage = .idle
        overlay.removeFromSuperview()
        if let button = statusItem.button {
            if button.image == nil { button.image = savedImage }
            // Someone else (the timer read-out) may have taken the item over meanwhile: leave their layout alone.
            if button.title.isEmpty { statusItem.length = NSStatusItem.squareLength }
        }
        savedImage = nil
        trace?("idle")
        let done = completion
        completion = nil
        let reply = answer
        answer = nil
        done?()
        reply?(outcome)
    }

    private func stopLink() {
        link?.invalidate()
        link = nil
    }

    static func easeOutQuart(_ t: CGFloat) -> CGFloat { 1 - pow(1 - t, 4) }
    static func easeInOutCubic(_ t: CGFloat) -> CGFloat { t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2 }

    // MARK: Borrowing the menu bar's look

    /// A picture of the button as it is drawn now, and the colour of its most solid pixel.
    static func capture(_ button: NSStatusBarButton) -> (NSImage, NSColor) {
        let bounds = button.bounds
        let dark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        var ink: NSColor = dark ? .white : .black
        let image = NSImage(size: bounds.size)
        if let rep = button.bitmapImageRepForCachingDisplay(in: bounds) {
            button.cacheDisplay(in: bounds, to: rep)
            image.addRepresentation(rep)
            var strongest: CGFloat = 0.3
            for y in 0..<rep.pixelsHigh {
                for x in 0..<rep.pixelsWide {
                    guard let colour = rep.colorAt(x: x, y: y), colour.alphaComponent > strongest,
                          let rgb = colour.usingColorSpace(.sRGB) else { continue }
                    strongest = rgb.alphaComponent
                    ink = rgb
                }
            }
            if strongest > 0.3 { return (image, ink) }
        }
        // Nothing usable came back: draw the symbol ourselves in the appearance's colour.
        let fallback = NSImage(size: bounds.size, flipped: false) { rect in
            guard let symbol = button.image else { return true }
            let size = symbol.size
            let target = NSRect(x: (rect.width - size.width) / 2, y: (rect.height - size.height) / 2, width: size.width, height: size.height)
            symbol.draw(in: target)
            ink.set()
            target.fill(using: .sourceIn)
            return true
        }
        return (fallback, ink)
    }
}

/// Draws one frame of the swap: the star spinning away to nothing while the text slides in behind it.
/// All of it is plain drawing driven by `progress`, so a frame can be rendered anywhere (also offscreen).
final class TickerOverlayView: NSView {
    private var star: NSImage?
    private var line = NSAttributedString()
    private var icon: TickerIcon?
    private var ink: NSColor = .labelColor
    private var baseWidth: CGFloat = 22
    private var textWidth: CGFloat = 0
    private var inset: CGFloat = 8
    /// Room in front of the text for the picture and its gap.
    private var lead: CGFloat = 0
    private(set) var reduceMotion = false
    /// ✓ and ✗ follow the words.
    private var asks = false
    /// The mark that was clicked: it fills in before the line leaves.
    var chosen: TickerMark?
    /// How far a line longer than its room has slid to the left.
    var textScroll: CGFloat = 0
    /// The words of a question, laid out once: a sliding line is drawn thirty times a second.
    private var typeset: CTLine?
    /// Seconds into the picture's own animation.
    var iconTime: CFTimeInterval = TickerIcon.duration
    /// 0 = only the star, 1 = only the text.
    var progress: CGFloat = 0
    /// How far above this view's own middle the star and the text sit (see `StatusTicker.show`).
    var lift: CGFloat = 0

    func configure(star: NSImage, line: NSAttributedString, icon: TickerIcon?, ink: NSColor, baseWidth: CGFloat, textWidth: CGFloat,
                   inset: CGFloat, lead: CGFloat, reduceMotion: Bool, asks: Bool = false) {
        self.asks = asks
        chosen = nil
        textScroll = 0
        typeset = nil
        if asks, line.length > 0 {
            let font = line.attribute(.font, at: 0, effectiveRange: nil) as? NSFont ?? StatusTicker.font
            let plain = NSAttributedString(string: line.string, attributes: [
                .font: font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
            ])
            typeset = CTLineCreateWithAttributedString(plain)
        }
        self.star = star
        self.line = line
        self.icon = icon
        self.ink = ink
        self.baseWidth = baseWidth
        self.textWidth = textWidth
        self.inset = inset
        self.lead = lead
        self.reduceMotion = reduceMotion
    }

    private var pixel: CGFloat { max(1, window?.backingScaleFactor ?? 2) }

    /// Where the picture sits once the text has settled, on whole pixels.
    private var iconOrigin: CGPoint {
        let middle = bounds.height / 2 + lift + Self.textNudge
        return CGPoint(x: inset, y: ((middle - TickerIcon.size / 2) * pixel).rounded() / pixel)
    }

    /// The patch to redraw while only the picture moves (a little generous: the bell swings past its square).
    var iconRect: NSRect {
        NSRect(origin: iconOrigin, size: NSSize(width: TickerIcon.size, height: TickerIcon.size)).insetBy(dx: -3, dy: -2)
    }

    static let markSize: CGFloat = 18
    static let markGap: CGFloat = 7
    /// Between the words and ✓.
    static let markLead: CGFloat = 10
    /// The room ✓ and ✗ take after the words.
    static var actionsWidth: CGFloat { markLead + markSize * 2 + markGap }

    /// The window the words show through.
    var textRect: NSRect { NSRect(x: inset + lead, y: 0, width: textWidth, height: bounds.height) }

    func markRect(_ mark: TickerMark) -> NSRect {
        let x = inset + lead + textWidth + Self.markLead + (mark == .reject ? Self.markSize + Self.markGap : 0)
        let middle = bounds.height / 2 + lift
        return NSRect(x: x, y: ((middle - Self.markSize / 2) * pixel).rounded() / pixel, width: Self.markSize, height: Self.markSize)
    }

    /// The mark a click lands on (x in this view's coordinates; the whole height of the menu bar counts).
    func mark(at point: NSPoint) -> TickerMark? {
        guard asks else { return nil }
        for mark in [TickerMark.approve, .reject] {
            let rect = markRect(mark)
            if point.x >= rect.minX - Self.markGap / 2, point.x <= rect.maxX + Self.markGap / 2 { return mark }
        }
        return nil
    }

    /// ✓ and ✗ in rings; the one that was clicked turns solid with its mark cut out of it.
    private func drawMarks(in context: CGContext, shift: CGFloat) {
        for mark in [TickerMark.approve, .reject] {
            let rect = markRect(mark).offsetBy(dx: shift, dy: 0)
            let centre = CGPoint(x: rect.midX, y: rect.midY)
            let unit = rect.width / 18
            func spot(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: centre.x + x * unit, y: centre.y + y * unit) }
            context.saveGState()
            if chosen == mark {
                context.setFillColor(ink.cgColor)
                context.fillEllipse(in: rect)
                context.setBlendMode(.clear)
            } else {
                if chosen != nil { context.setAlpha(0.3) }
                context.setStrokeColor(ink.withAlphaComponent(0.4).cgColor)
                context.setLineWidth(1)
                context.strokeEllipse(in: rect.insetBy(dx: 0.5, dy: 0.5))
            }
            context.setStrokeColor(ink.cgColor)
            context.setLineWidth(1.6)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            switch mark {
            case .approve:
                context.move(to: spot(-3.9, -0.1))
                context.addLine(to: spot(-1.3, -2.9))
                context.addLine(to: spot(3.9, 3.1))
            case .reject:
                context.move(to: spot(-3, -3))
                context.addLine(to: spot(3, 3))
                context.move(to: spot(-3, 3))
                context.addLine(to: spot(3, -3))
            }
            context.strokePath()
            context.restoreGState()
        }
    }

    override var isOpaque: Bool { false }
    // Clicks belong to the status button underneath.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Where the cap-height middle of the text sits relative to the star's middle (points, up is positive).
    /// Half a point down is where AppKit puts a status-item title in the same font (measured with ATFM_DEBUG_TICKER_DEMO).
    static let textNudge: CGFloat = -0.5

    private static func smooth(_ from: CGFloat, _ to: CGFloat, _ value: CGFloat) -> CGFloat {
        let t = max(0, min(1, (value - from) / (to - from)))
        return t * t * (3 - 2 * t)
    }

    /// The words of a question at their slid position, through their window.
    private func drawWords(in context: CGContext, baseline: CGFloat, shift: CGFloat) {
        context.saveGState()
        context.clip(to: textRect.offsetBy(dx: shift, dy: 0))
        if let typeset {
            context.setFillColor(ink.cgColor)
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: inset + lead + shift - textScroll, y: baseline)
            CTLineDraw(typeset, context)
        } else {
            line.draw(with: NSRect(x: inset + lead + shift - textScroll, y: baseline, width: 0, height: 0), options: [])
        }
        context.restoreGState()
    }

    private var baseline: CGFloat {
        let font = (line.length > 0 ? line.attribute(.font, at: 0, effectiveRange: nil) as? NSFont : nil) ?? StatusTicker.font
        // Without a line-fragment origin the rect's origin is the baseline itself, whatever fonts the line falls back to.
        return ((bounds.height / 2 + lift - font.capHeight / 2 + Self.textNudge) * pixel).rounded() / pixel
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let p = max(0, min(1, progress))
        if asks, p >= 1, textRect.insetBy(dx: -0.5, dy: -0.5).contains(dirtyRect) {
            // Only the words are sliding: the picture and the marks stay as they are.
            return drawWords(in: context, baseline: baseline, shift: 0)
        }

        // Text: fades in over the second half while settling the last few points into place.
        let textAlpha = Self.smooth(0.25, 0.85, p)
        if textAlpha > 0.01 {
            let slide = reduceMotion ? 0 : (1 - Self.smooth(0.1, 1, p)) * 12
            let baseline = self.baseline
            context.saveGState()
            context.clip(to: NSRect(x: 0, y: 0, width: min(bounds.width, inset + lead + textWidth + (asks ? Self.actionsWidth : 0) + inset), height: bounds.height))
            context.setAlpha(textAlpha)
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            if let icon {
                // The picture arrives with the text, growing the last bit into place.
                let origin = iconOrigin
                let grow = reduceMotion ? 1 : 0.7 + 0.3 * Self.smooth(0.25, 0.9, p)
                let half = TickerIcon.size / 2
                context.saveGState()
                context.translateBy(x: origin.x + slide + half, y: origin.y + half)
                context.scaleBy(x: grow, y: grow)
                icon.draw(in: context, origin: CGPoint(x: -half, y: -half), color: ink.cgColor, time: iconTime)
                context.restoreGState()
            }
            if asks {
                // The words show through a window of their own, so a long line can slide along behind it.
                drawWords(in: context, baseline: baseline, shift: slide)
                drawMarks(in: context, shift: slide)
            } else {
                line.draw(with: NSRect(x: inset + lead + slide, y: baseline, width: 0, height: 0), options: [])
            }
            context.endTransparencyLayer()
            context.restoreGState()
        }

        // Star: gone by the halfway mark — shrinking and turning a quarter as it fades.
        let starAlpha = 1 - Self.smooth(0, 0.5, p)
        if starAlpha > 0.01, let star {
            let gone = Self.smooth(0, 0.6, p)
            let scale = reduceMotion ? 1 : 1 - 0.45 * gone
            let centre = NSPoint(x: baseWidth / 2, y: bounds.height / 2 + lift)
            let size = star.size
            context.saveGState()
            context.translateBy(x: centre.x, y: centre.y)
            if !reduceMotion { context.rotate(by: -.pi / 2 * gone) }
            context.scaleBy(x: scale, y: scale)
            star.draw(in: NSRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height),
                      from: .zero, operation: .sourceOver, fraction: starAlpha)
            context.restoreGState()
        }
    }
}

// MARK: - Debug

extension StatusTicker {
    /// ATFM_DEBUG_TICKER_DEMO="12분 후 수학": runs the swap once. With a directory it also keeps pictures:
    /// `frames.png` (the drawing at six points of the animation, rendered offscreen) and `live-*.png`
    /// (the real status button while it runs, drawn into a bitmap — no screen capture involved).
    func debugDemo(_ text: String, icon: TickerIcon? = nil, directory: String?) {
        guard let button = statusItem.button else { return NSLog("ATFM ticker: no status button") }
        let dark = button.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        NSLog("ATFM ticker: button %.1f×%.1f dark=%d visible=%d locked=%d canShow=%d", button.bounds.width, button.bounds.height,
              dark ? 1 : 0, button.window?.occlusionState.contains(.visible) == true ? 1 : 0, Self.screenIsLocked ? 1 : 0, canShow ? 1 : 0)
        let folder = directory.map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let folder {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            Self.writeFrames(button: button, text: text, icon: icon, to: folder.appendingPathComponent("frames.png"))
            // …and the same line behind every picture, to look them all over at menu-bar size.
            for other in TickerIcon.allCases where other != icon {
                Self.writeFrames(button: button, text: text, icon: other, to: folder.appendingPathComponent("frames-\(other.rawValue).png"))
            }
        }
        let began = CACurrentMediaTime()
        var frames = 0
        trace = { stage in
            let button = self.statusItem.button
            NSLog("ATFM ticker: %@ at %.2fs length %.1f frames %d · button %@ in window %@ · overlay %@ · window %@ · thickness %.1f",
                  stage, CACurrentMediaTime() - began, self.statusItem.length, self.frameCount,
                  NSStringFromRect(button?.frame ?? .zero), NSStringFromRect(button.map { $0.convert($0.bounds, to: nil) } ?? .zero),
                  NSStringFromRect(self.overlay.frame), NSStringFromRect(button?.window?.frame ?? .zero), NSStatusBar.system.thickness)
        }
        trace?("before")
        NSLog("ATFM ticker: star ink %@", inkSpan())
        let shown = show(text, icon: icon, hold: 2.4) {
            NSLog("ATFM ticker: done after %.2fs, %d frames drawn, %d live pictures", CACurrentMediaTime() - began, self.frameCount, frames)
            NSLog("ATFM ticker: star ink afterwards %@", self.inkSpan())
            // What AppKit itself does with the same words as a status-item title, to line the drawing up with it.
            guard let button = self.statusItem.button else { return }
            let image = button.image
            button.image = nil
            button.attributedTitle = NSAttributedString(string: text, attributes: [.font: Self.font])
            button.imagePosition = .noImage
            self.statusItem.length = NSStatusItem.variableLength
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                MainActor.assumeIsolated {
                    NSLog("ATFM ticker: native title ink %@ · button %@", self.inkSpan(), NSStringFromRect(button.convert(button.bounds, to: nil)))
                    if let folder, let rep = button.bitmapImageRepForCachingDisplay(in: button.bounds) {
                        button.cacheDisplay(in: button.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("native-title.png"))
                    }
                    button.attributedTitle = NSAttributedString(string: "")
                    button.imagePosition = .imageOnly
                    button.image = image
                    self.statusItem.length = NSStatusItem.squareLength
                }
            }
        }
        NSLog("ATFM ticker: show returned %d", shown ? 1 : 0)
        guard shown, let folder else { return }
        NSLog("ATFM ticker: star ink at the start %@ lift %.2f", inkSpan(), overlay.lift)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { MainActor.assumeIsolated { NSLog("ATFM ticker: text ink %@", self.inkSpan()) } }
        for delay in [0.05, 0.15, 0.3, 0.6, 0.9, 1.2, 1.5, 2.2, 3.1, 3.25] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                MainActor.assumeIsolated {
                    guard let button = self.statusItem.button, button.bounds.width > 1,
                          let rep = button.bitmapImageRepForCachingDisplay(in: button.bounds) else { return }
                    button.cacheDisplay(in: button.bounds, to: rep)
                    if let data = rep.representation(using: .png, properties: [:]) {
                        try? data.write(to: folder.appendingPathComponent(String(format: "live-%04d.png", Int(delay * 1000))))
                        frames += 1
                    }
                }
            }
        }
    }

    /// Debug: a question drawn off screen at its moments — arriving, waiting, slid along (a long line), ✓ chosen, ✗ chosen.
    static func writeAskFrames(button: NSStatusBarButton, text: String, icon: TickerIcon? = .bulb, to url: URL) {
        let (sprite, ink) = capture(button)
        let line = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: ink])
        let fullWidth = ceil(line.size().width)
        let textWidth = min(fullWidth, room(for: button, lead: lead(icon)))
        let overflow = max(0, fullWidth - textWidth)
        let base = button.bounds.width, height = button.bounds.height
        let wide = max(base, lead(icon) + textWidth + TickerOverlayView.actionsWidth + inset * 2)
        // (how far the swap is, seconds into the picture, how far the words have slid, the mark that was clicked)
        var steps: [(CGFloat, CFTimeInterval, CGFloat, TickerMark?)] = [(0, 0, 0, nil), (0.4, 0, 0, nil), (0.7, 0.1, 0, nil), (1, 0.3, 0, nil), (1, 0.8, 0, nil), (1, TickerIcon.duration, 0, nil)]
        if overflow > 0 { steps += [(1, TickerIcon.duration, overflow / 2, nil), (1, TickerIcon.duration, overflow, nil)] }
        steps += [(1, TickerIcon.duration, 0, .approve), (1, TickerIcon.duration, 0, .reject), (0.5, TickerIcon.duration, 0, .approve)]
        let scale = 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(wide + 16) * scale, pixelsHigh: Int(height + 6) * steps.count * scale,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = { () -> NSGraphicsContext? in
                  rep.size = NSSize(width: wide + 16, height: (height + 6) * CGFloat(steps.count))
                  return NSGraphicsContext(bitmapImageRep: rep)
              }() else { return }
        let bright = (ink.usingColorSpace(.sRGB)?.brightnessComponent ?? 0) > 0.5
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        (bright ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.9, alpha: 1)).setFill()
        NSRect(origin: .zero, size: rep.size).fill()
        let overlay = TickerOverlayView()
        overlay.configure(star: sprite, line: line, icon: icon, ink: ink, baseWidth: base, textWidth: textWidth, inset: inset,
                          lead: lead(icon), reduceMotion: false, asks: true)
        for (row, (step, time, slid, chosen)) in steps.enumerated() {
            let width = base + (wide - base) * easeOutQuart(step)
            overlay.frame = NSRect(x: 0, y: 0, width: width, height: height)
            overlay.progress = step
            overlay.iconTime = time
            overlay.textScroll = slid
            overlay.chosen = chosen
            let transform = NSAffineTransform()
            transform.translateX(by: 8 + wide - width, yBy: CGFloat(steps.count - 1 - row) * (height + 6) + 3)
            NSGraphicsContext.saveGraphicsState()
            transform.concat()
            overlay.draw(overlay.bounds)
            NSGraphicsContext.restoreGraphicsState()
        }
        NSGraphicsContext.restoreGraphicsState()
        if let data = rep.representation(using: .png, properties: [:]) { try? data.write(to: url) }
        let approve = overlay.markRect(.approve), reject = overlay.markRect(.reject)
        NSLog("ATFM ticker: ask text %.1f of %.1f (slides %.1f) wide %.1f · ✓ x %.1f…%.1f · ✗ x %.1f…%.1f · hits: words %@ ✓ %@ gap %@ ✗ %@ → %@",
              textWidth, fullWidth, overflow, wide, approve.minX, approve.maxX, reject.minX, reject.maxX,
              String(describing: overlay.mark(at: NSPoint(x: inset + 20, y: 5))), String(describing: overlay.mark(at: NSPoint(x: approve.midX, y: 5))),
              String(describing: overlay.mark(at: NSPoint(x: (approve.maxX + reject.minX) / 2 - 0.1, y: 5))), String(describing: overlay.mark(at: NSPoint(x: reject.midX, y: 5))), url.path)
    }

    /// Debug: where the solid pixels of the button are, top and bottom, in window points ("top 24.5 bottom 9.0 middle 16.75").
    fileprivate func inkSpan() -> String {
        guard let button = statusItem.button, button.bounds.width > 1, let rep = button.bitmapImageRepForCachingDisplay(in: button.bounds) else { return "-" }
        button.cacheDisplay(in: button.bounds, to: rep)
        var top = Int.max, bottom = -1, left = Int.max, right = -1
        for y in 0..<rep.pixelsHigh {
            for x in 0..<rep.pixelsWide where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.5 {
                top = min(top, y); bottom = max(bottom, y); left = min(left, x); right = max(right, x)
            }
        }
        guard bottom >= 0 else { return "nothing drawn" }
        let scale = CGFloat(rep.pixelsHigh) / button.bounds.height
        let frame = button.convert(button.bounds, to: nil)
        let high = frame.maxY - CGFloat(top) / scale, low = frame.maxY - CGFloat(bottom + 1) / scale
        return String(format: "top %.2f bottom %.2f middle %.2f · x %.1f–%.1f", high, low, (high + low) / 2,
                      frame.minX + CGFloat(left) / scale, frame.minX + CGFloat(right + 1) / scale)
    }

    /// Six moments of the swap and four of the picture's own animation, stacked and right-aligned the way the menu
    /// bar grows, on a backdrop that suits the ink.
    static func writeFrames(button: NSStatusBarButton, text: String, icon: TickerIcon? = nil, to url: URL) {
        let (sprite, ink) = capture(button)
        let line = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: ink])
        let textWidth = min(ceil(line.size().width), maxTextWidth)
        let base = button.bounds.width, height = button.bounds.height
        let wide = max(base, lead(icon) + textWidth + inset * 2)
        // (how far the swap is, seconds into the picture's animation)
        var steps: [(CGFloat, CFTimeInterval)] = [(0, 0), (0.2, 0), (0.4, 0), (0.6, 0.05), (0.8, 0.15), (1, 0.25)]
        if icon != nil { steps += [(1, 0.5), (1, 0.8), (1, 1.1), (1, TickerIcon.duration)] }
        let scale = 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(wide + 16) * scale, pixelsHigh: Int(height + 6) * steps.count * scale,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = { () -> NSGraphicsContext? in
                  rep.size = NSSize(width: wide + 16, height: (height + 6) * CGFloat(steps.count))
                  return NSGraphicsContext(bitmapImageRep: rep)
              }() else { return }
        let bright = (ink.usingColorSpace(.sRGB)?.brightnessComponent ?? 0) > 0.5
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        (bright ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.9, alpha: 1)).setFill()
        NSRect(origin: .zero, size: rep.size).fill()
        let overlay = TickerOverlayView()
        overlay.configure(star: sprite, line: line, icon: icon, ink: ink, baseWidth: base, textWidth: textWidth, inset: inset,
                          lead: lead(icon), reduceMotion: false)
        for (row, (step, time)) in steps.enumerated() {
            let width = base + (wide - base) * easeOutQuart(step)
            overlay.frame = NSRect(x: 0, y: 0, width: width, height: height)
            overlay.progress = step
            overlay.iconTime = time
            let transform = NSAffineTransform()
            transform.translateX(by: 8 + wide - width, yBy: CGFloat(steps.count - 1 - row) * (height + 6) + 3)
            NSGraphicsContext.saveGraphicsState()
            transform.concat()
            overlay.draw(overlay.bounds)
            NSGraphicsContext.restoreGraphicsState()
        }
        NSGraphicsContext.restoreGraphicsState()
        if let data = rep.representation(using: .png, properties: [:]) { try? data.write(to: url) }
        NSLog("ATFM ticker: ink %@ text %.1f wide %.1f → %@", ink.description, textWidth, wide, url.path)
    }
}
