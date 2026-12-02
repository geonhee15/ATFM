import AppKit
import QuartzCore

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
        guard canShow, let button = statusItem.button, !text.isEmpty else { return false }
        let bounds = button.bounds
        guard bounds.width > 4, bounds.height > 4 else { return false }

        // The star exactly as the menu bar draws it right now, and the colour it is drawn in: the text
        // borrows that colour, so it matches the other menu-bar items in any appearance.
        let (sprite, ink) = Self.capture(button)
        let line = NSAttributedString(string: text, attributes: [.font: Self.font, .foregroundColor: ink])
        let textWidth = min(ceil(line.size().width), Self.maxTextWidth)

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        baseWidth = bounds.width
        wideWidth = max(baseWidth, Self.lead(icon) + textWidth + Self.inset * 2)
        self.hold = hold
        self.completion = completion
        frameCount = 0
        showStart = CACurrentMediaTime()
        animatesIcon = icon != nil && !reduceMotion && !ProcessInfo.processInfo.isLowPowerModeEnabled

        overlay.configure(star: sprite, line: line, icon: icon, ink: ink, baseWidth: baseWidth, textWidth: textWidth,
                          inset: Self.inset, lead: Self.lead(icon), reduceMotion: reduceMotion)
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
            // Only the little picture is still moving: redraw its square and nothing else.
            let time = iconTime(now)
            overlay.iconTime = time
            overlay.setNeedsDisplay(overlay.iconRect)
            if time >= TickerIcon.duration { stopLink() }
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
        // The width is settled. The link stays only while the picture is still playing, and at half the rate.
        if animatesIcon, iconTime(CACurrentMediaTime()) < TickerIcon.duration {
            link?.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 30, preferred: 30)
        } else {
            stopLink()
        }
        let timer = Timer(timeInterval: hold, repeats: false) { [weak self] _ in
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
        done?()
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
    /// Seconds into the picture's own animation.
    var iconTime: CFTimeInterval = TickerIcon.duration
    /// 0 = only the star, 1 = only the text.
    var progress: CGFloat = 0
    /// How far above this view's own middle the star and the text sit (see `StatusTicker.show`).
    var lift: CGFloat = 0

    func configure(star: NSImage, line: NSAttributedString, icon: TickerIcon?, ink: NSColor, baseWidth: CGFloat, textWidth: CGFloat,
                   inset: CGFloat, lead: CGFloat, reduceMotion: Bool) {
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

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let p = max(0, min(1, progress))

        // Text: fades in over the second half while settling the last few points into place.
        let textAlpha = Self.smooth(0.25, 0.85, p)
        if textAlpha > 0.01 {
            let font = (line.length > 0 ? line.attribute(.font, at: 0, effectiveRange: nil) as? NSFont : nil) ?? StatusTicker.font
            let slide = reduceMotion ? 0 : (1 - Self.smooth(0.1, 1, p)) * 12
            // Without a line-fragment origin the rect's origin is the baseline itself, whatever fonts the line falls back to.
            let baseline = ((bounds.height / 2 + lift - font.capHeight / 2 + Self.textNudge) * pixel).rounded() / pixel
            context.saveGState()
            context.clip(to: NSRect(x: 0, y: 0, width: min(bounds.width, inset + lead + textWidth + inset), height: bounds.height))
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
            line.draw(with: NSRect(x: inset + lead + slide, y: baseline, width: 0, height: 0), options: [])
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
