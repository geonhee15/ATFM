import AppKit
import QuartzCore

/// The transparent window that sits over the top of the display, around the notch. It never takes the mouse
/// or the keyboard, and it is not held below the menu bar the way ordinary windows are.
final class NotchOverlayWindow: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .statusBar                      // over the menu bar, under menus and pop-ups
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        isExcludedFromWindowsMenu = true
        setFullScreen(false)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    /// Whether it also shows above apps in full screen (where the row beside the notch is black).
    func setFullScreen(_ shows: Bool) {
        var behavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        if shows { behavior.insert(.fullScreenAuxiliary) }
        collectionBehavior = behavior
    }
}

/// Draws the visualizer around the notch: bars standing on its outline, or one soft wave hugging it.
/// Everything starts a few points inside the notch, where the display has no pixels, so the base of each
/// bar is hidden under the housing whether the system's measure of it is exact or a point off.
final class NotchOverlayView: NSView {
    enum Look { case bars, wave }

    /// How far into the notch the drawing starts.
    static let inset: CGFloat = 3
    /// The longest bar, at size 1.
    static let reach: CGFloat = 20
    /// Room around the notch that the window needs for the largest size.
    static let margin: CGFloat = 44
    private static let spacing: CGFloat = 5

    private var samples: [NotchGeometry.Sample] = []
    private var values: [CGFloat] = []
    private var look: Look = .bars
    private var color = CGColor(red: 0.24, green: 0.49, blue: 0.95, alpha: 1)
    private var rainbow = false
    private var scale: CGFloat = 1
    private var span: ClosedRange<CGFloat> = 0...1          // the notch's x range, for the rainbow
    /// The recent loudest band. The bars show the 30 dB below it, so quiet music moves as much as loud music;
    /// it comes down 3.5 dB a second, and never below −38 dBFS (a noise floor is not music).
    private var ceiling = NotchOverlayView.lowestCeiling
    private static let lowestCeiling: CGFloat = 0.45
    private static let window: CGFloat = 30 / CGFloat(BandAnalyzer.spectrumRangeDB)
    private var tallest: CGFloat = 0
    private var quiet: CFTimeInterval = 0
    private var link: CADisplayLink?
    private var lastTime: CFTimeInterval = 0

    /// Asked on every frame for the spectrum to show (0…1, bass first), with the time since the last frame.
    var spectrum: ((CFTimeInterval) -> [Float])?
    /// The bars have sunk back into the notch and stayed there for a moment.
    var settled: (() -> Void)?

    override var isOpaque: Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// `origin` is the notch's lower-left corner in this view.
    func configure(geometry: NotchGeometry, origin: CGPoint, look: Look, color: CGColor, rainbow: Bool, scale: CGFloat) {
        let count = max(9, Int(geometry.outlineLength / Self.spacing) | 1)      // odd: one bar in the very middle
        samples = geometry.samples(count: count, origin: origin)
        if values.count != samples.count { values = [CGFloat](repeating: 0, count: samples.count) }
        span = origin.x...(origin.x + geometry.rect.width)
        self.look = look
        self.color = color
        self.rainbow = rainbow
        self.scale = scale
        needsDisplay = true
    }

    // MARK: Animation

    var isAnimating: Bool { link != nil }

    func start() {
        guard link == nil, window != nil else { return }
        let link = displayLink(target: self, selector: #selector(step(_:)))
        let rate: Float = ProcessInfo.processInfo.isLowPowerModeEnabled ? 30 : 60
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: rate, preferred: rate)
        link.add(to: .main, forMode: .common)
        self.link = link
        lastTime = 0
        quiet = 0
        ceiling = Self.lowestCeiling
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    /// Nothing on screen (and nothing left to fade).
    func clear() {
        for index in values.indices { values[index] = 0 }
        tallest = 0
        needsDisplay = true
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = link.targetTimestamp
        let dt = lastTime == 0 ? 1.0 / 60 : min(1.0 / 15, max(1.0 / 240, now - lastTime))
        lastTime = now
        advance(spectrum: spectrum?(dt) ?? [], dt: dt)
        if tallest < 0.012 {
            quiet += dt
            if quiet > 0.5 {
                clear()
                settled?()
            }
        } else {
            quiet = 0
        }
    }

    /// One frame: the spectrum (bass first) laid out from the middle of the lower edge outwards and upwards,
    /// each bar chasing its band — up quickly, down slowly.
    func advance(spectrum: [Float], dt: CFTimeInterval) {
        guard !samples.isEmpty else { return }
        let top = CGFloat(spectrum.max() ?? 0)
        ceiling = max(Self.lowestCeiling, top, ceiling - CGFloat(dt) * 0.05)
        let bottom = max(ceiling - Self.window, CGFloat(BandAnalyzer.silenceLevel))
        let rise = CGFloat(1 - exp(-dt / 0.028))
        let fall = CGFloat(1 - exp(-dt / 0.13))
        var highest: CGFloat = 0
        for index in samples.indices {
            var target: CGFloat = 0
            if spectrum.count > 1 {
                let position = pow(samples[index].spread, 0.85) * CGFloat(spectrum.count - 1)
                let low = min(spectrum.count - 1, Int(position))
                let high = min(spectrum.count - 1, low + 1)
                let mix = position - CGFloat(low)
                let level = CGFloat(spectrum[low]) * (1 - mix) + CGFloat(spectrum[high]) * mix
                target = min(1, max(0, (level - bottom) / Self.window))
            }
            let current = values[index]
            let next = current + (target - current) * (target > current ? rise : fall)
            values[index] = next < 0.002 ? 0 : next
            highest = max(highest, values[index])
        }
        tallest = highest
        needsDisplay = true
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, !samples.isEmpty, tallest > 0.004 else { return }
        switch look {
        case .bars: drawBars(in: context)
        case .wave: drawWave(in: context)
        }
    }

    private func tint(at x: CGFloat) -> CGColor {
        guard rainbow else { return color }
        let t = (x - span.lowerBound) / max(1, span.upperBound - span.lowerBound)
        return NSColor(hue: min(0.86, max(0, t)) * 0.92, saturation: 0.82, brightness: 1, alpha: 1).cgColor
    }

    private func drawBars(in context: CGContext) {
        context.setLineCap(.round)
        // A wide faint stroke under a narrow solid one reads as a glow, at the price of one more stroke.
        for pass in [(width: CGFloat(8), alpha: CGFloat(0.24)), (width: CGFloat(3), alpha: CGFloat(1))] {
            context.setLineWidth(pass.width)
            for (index, sample) in samples.enumerated() where values[index] > 0.01 {
                let length = values[index] * Self.reach * scale
                let from = CGPoint(x: sample.point.x - sample.normal.dx * Self.inset, y: sample.point.y - sample.normal.dy * Self.inset)
                let to = CGPoint(x: sample.point.x + sample.normal.dx * length, y: sample.point.y + sample.normal.dy * length)
                context.setStrokeColor(tint(at: sample.point.x).copy(alpha: pass.alpha) ?? color)
                context.move(to: from)
                context.addLine(to: to)
                context.strokePath()
            }
        }
    }

    private func drawWave(in context: CGContext) {
        // The same outline pushed out by each value, as one smooth shape; a larger faint copy is the glow.
        func shape(stretch: CGFloat, extra: CGFloat) -> (fill: CGPath, edge: CGPath) {
            let outer = samples.enumerated().map { index, sample -> CGPoint in
                let length = values[index] * Self.reach * scale * stretch + (values[index] > 0.01 ? extra : 0)
                return CGPoint(x: sample.point.x + sample.normal.dx * length, y: sample.point.y + sample.normal.dy * length)
            }
            let inner = samples.map { CGPoint(x: $0.point.x - $0.normal.dx * Self.inset, y: $0.point.y - $0.normal.dy * Self.inset) }
            let edge = CGMutablePath()
            edge.move(to: outer[0])
            for index in 0..<(outer.count - 1) {                 // Catmull-Rom through the outer points
                let p0 = outer[max(0, index - 1)], p1 = outer[index], p2 = outer[index + 1], p3 = outer[min(outer.count - 1, index + 2)]
                edge.addCurve(to: p2,
                              control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
                              control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6))
            }
            let fill = CGMutablePath()
            fill.addPath(edge)
            for point in inner.reversed() { fill.addLine(to: point) }
            fill.closeSubpath()
            return (fill, edge)
        }
        func paint(_ path: CGPath, alpha: CGFloat) {
            context.saveGState()
            context.addPath(path)
            context.clip()
            if rainbow, let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                                  colors: stride(from: 0.0, through: 1.0, by: 0.125).map { tint(at: span.lowerBound + CGFloat($0) * (span.upperBound - span.lowerBound)).copy(alpha: alpha)! } as CFArray,
                                                  locations: nil) {
                context.drawLinearGradient(gradient, start: CGPoint(x: span.lowerBound, y: 0), end: CGPoint(x: span.upperBound, y: 0),
                                           options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            } else {
                context.setFillColor(color.copy(alpha: alpha) ?? color)
                context.fill(bounds)
            }
            context.restoreGState()
        }
        paint(shape(stretch: 1.4, extra: 3).fill, alpha: 0.22)
        let body = shape(stretch: 1, extra: 0)
        paint(body.fill, alpha: 0.9)
        // A thin bright rim keeps the shape crisp against a light menu bar.
        context.saveGState()
        context.addPath(body.edge.copy(strokingWithWidth: 1.5, lineCap: .round, lineJoin: .round, miterLimit: 2))
        context.clip()
        if rainbow {
            paint(CGPath(rect: bounds, transform: nil), alpha: 1)
        } else {
            context.setFillColor(color)
            context.fill(bounds)
        }
        context.restoreGState()
    }
}
