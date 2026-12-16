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

/// Shows the visualizer around the notch: bars standing on its outline, or one soft wave hugging it.
/// Everything starts a few points inside the notch, where the display has no pixels, so the base of each
/// bar is hidden under the housing whether the system's measure of it is exact or a point off.
///
/// What is on screen is Core Animation layers that are moved once a frame: a bar is two round-ended layers
/// that only change length, the wave three shape layers that are handed new paths. Nothing is painted in
/// this process while it runs. As a view that redrew itself sixty times a second the same picture cost
/// about 15 % of a core for the wave and 12 % for the bars — nearly all of it Core Graphics filling the
/// view's 16-bit-per-channel backing store again on every commit — against about 3 % and 4 % this way
/// (made-up music through the real analyzer, release build; see the README).
final class NotchOverlayView: NSView {
    enum Look { case bars, wave }

    /// How far into the notch the drawing starts.
    static let inset: CGFloat = 3
    /// The longest bar, at size 1.
    static let reach: CGFloat = 20
    /// Room around the notch that the window needs for the largest size.
    static let margin: CGFloat = 44
    /// How far the notch can be pulled out on each side (the title of a new song): the window leaves room for it.
    static let widest: CGFloat = NotchTitleStage.wing
    private static let spacing: CGFloat = 5
    /// A bar is two round-ended strokes: a wide faint one under a narrow solid one reads as a glow.
    private static let barCoats: [(width: CGFloat, alpha: CGFloat)] = [(8, 0.24), (3, 1)]
    /// The wave is the outline pushed out by each value, as one smooth shape: a larger faint copy (the glow)
    /// under the body — and along the body's outer edge a thin bright rim, which keeps the shape crisp
    /// against a light menu bar.
    private static let waveCoats: [(stretch: CGFloat, extra: CGFloat, alpha: CGFloat)] = [(1.4, 3, 0.22), (1, 0, 0.9)]
    private static let rimWidth: CGFloat = 1.5

    private var samples: [NotchGeometry.Sample] = []
    private var values: [CGFloat] = []
    private var geometry: NotchGeometry?
    private var origin = CGPoint.zero
    /// The distance between two bars, which stays the same when the notch is pulled out: there are more of them then.
    private var pitch: CGFloat = NotchOverlayView.spacing
    /// How far the outline the bars stand on is pulled out on each side right now, and how it gets there.
    private(set) var pulled: CGFloat = 0
    var stretch = NotchStretch()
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

    /// Everything that is shown; hidden while there is nothing to show.
    private let stage = CALayer()
    /// Bars: for each coat, as many layers as there are samples when the notch is pulled out all the way. The
    /// middle one belongs to the middle sample; the ones at both ends that are not needed are hidden.
    private var bars: [[CALayer]] = []
    /// Wave: the glow, the body and the rim.
    private let shapes = (0..<3).map { _ in CAShapeLayer() }
    /// Rainbow wave: the gradient, seen through each of the three shapes.
    private let sheets = (0..<3).map { _ in CALayer() }

    /// Asked on every frame for the spectrum to show (0…1, bass first), with the time since the last frame.
    var spectrum: ((CFTimeInterval) -> [Float])?
    /// The bars have sunk back into the notch and stayed there for a moment.
    var settled: (() -> Void)?

    override var isOpaque: Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer = CALayer()               // a layer of our own: the view never draws, so it has no backing store
        wantsLayer = true
        stage.isHidden = true
        layer?.addSublayer(stage)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// `origin` is the notch's lower-left corner in this view.
    func configure(geometry: NotchGeometry, origin: CGPoint, look: Look, color: CGColor, rainbow: Bool, scale: CGFloat) {
        let count = max(9, Int(geometry.outlineLength / Self.spacing) | 1)      // odd: one bar in the very middle
        pitch = geometry.outlineLength / CGFloat(count - 1)
        self.geometry = geometry
        self.origin = origin
        pulled = min(Self.widest, stretch.width(at: CACurrentMediaTime()))
        follow()
        self.look = look
        self.color = color
        self.rainbow = rainbow
        self.scale = scale
        build()
        show()
    }

    /// Puts the samples on the outline as it is now. Each bar keeps its value; one that comes in at an end starts
    /// with the value of the one that was there.
    private func follow() {
        guard let geometry else { return }
        let outline = geometry.widened(by: pulled)
        let corner = CGPoint(x: origin.x - pulled, y: origin.y)
        samples = outline.samples(pitch: pitch, origin: corner)
        span = corner.x...(corner.x + outline.rect.width)
        let more = (samples.count - values.count) / 2
        if values.isEmpty || (samples.count - values.count) % 2 != 0 {
            values = [CGFloat](repeating: 0, count: samples.count)
        } else if more > 0 {
            values = [CGFloat](repeating: values[0], count: more) + values + [CGFloat](repeating: values[values.count - 1], count: more)
        } else if more < 0 {
            values = Array(values[(-more)..<(values.count + more)])
        }
    }

    /// The outline is pulled out to `width` on each side; the layers are moved along with it.
    func pull(to width: CGFloat) {
        let width = min(Self.widest, max(0, width))
        guard width != pulled, geometry != nil else { return }
        pulled = width
        follow()
        arrange()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        guard !samples.isEmpty else { return }
        build()
        show()
    }

    /// Another colour and nothing else (the cover of the next song): the layers that are there fade over to
    /// it, while `show()` goes on moving them. The render server does the fading; nothing is rebuilt.
    func recolor(_ color: CGColor, over duration: CFTimeInterval = 0.7) {
        self.color = color
        guard !rainbow, !samples.isEmpty else { return }
        let fades = duration > 0 && !stage.isHidden
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        func fade<Layer: CALayer>(_ layer: Layer, _ path: ReferenceWritableKeyPath<Layer, CGColor?>, _ key: String, to paint: CGColor?) {
            if fades {
                let animation = CABasicAnimation(keyPath: key)
                animation.fromValue = (layer.presentation() ?? layer)[keyPath: path]
                animation.toValue = paint
                animation.duration = duration
                animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                layer.add(animation, forKey: key)
            }
            layer[keyPath: path] = paint
        }
        switch look {
        case .bars:
            for (coat, layers) in zip(Self.barCoats, bars) {
                let paint = color.copy(alpha: coat.alpha)
                for bar in layers { fade(bar, \.backgroundColor, "backgroundColor", to: paint) }
            }
        case .wave:
            for (index, shape) in shapes.enumerated() {
                if index < Self.waveCoats.count {
                    fade(shape, \.fillColor, "fillColor", to: color.copy(alpha: Self.waveCoats[index].alpha))
                } else {
                    fade(shape, \.strokeColor, "strokeColor", to: color)
                }
            }
        }
    }

    /// Debug: the colour on screen right now (half-way through a fade it lies between the two), as #RRGGBB.
    func debugShownColor() -> String {
        let shown: CGColor?
        switch look {
        case .bars: shown = bars.last.flatMap { $0[$0.count / 2] }.flatMap { ($0.presentation() ?? $0).backgroundColor }
        case .wave: shown = (shapes[1].presentation() ?? shapes[1]).fillColor
        }
        guard let parts = shown?.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components, parts.count >= 3 else { return "nothing" }
        return String(format: "#%02X%02X%02X", Int((parts[0] * 255).rounded()), Int((parts[1] * 255).rounded()), Int((parts[2] * 255).rounded()))
    }

    /// Debug: how many bars are showing, and how far the outermost feet are from the middle of the notch.
    func debugShownBars() -> (bars: Int, left: CGFloat, right: CGFloat) {
        let feet = (bars.last ?? []).filter { !$0.isHidden }.map(\.position.x)
        let middle = origin.x + (geometry?.rect.width ?? 0) / 2
        return (feet.count, (feet.min() ?? middle) - middle, (feet.max() ?? middle) - middle)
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
        show()
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = link.targetTimestamp
        let dt = lastTime == 0 ? 1.0 / 60 : min(1.0 / 15, max(1.0 / 240, now - lastTime))
        lastTime = now
        pull(to: stretch.width(at: now))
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
        show()
    }

    // MARK: Shapes

    private var isBlank: Bool { samples.isEmpty || tallest <= 0.004 }

    private func tint(at x: CGFloat) -> CGColor {
        guard rainbow else { return color }
        let t = (x - span.lowerBound) / max(1, span.upperBound - span.lowerBound)
        return NSColor(hue: min(0.86, max(0, t)) * 0.92, saturation: 0.82, brightness: 1, alpha: 1).cgColor
    }

    /// How far a bar reaches beyond the outline, or nil while it is too short to show.
    private func barLength(_ index: Int) -> CGFloat? {
        values[index] > 0.01 ? values[index] * Self.reach * scale : nil
    }

    /// The outline pushed out by each value: the closed shape, and its outer edge alone.
    private func waveShape(stretch: CGFloat, extra: CGFloat) -> (fill: CGPath, edge: CGPath) {
        let outer = samples.enumerated().map { index, sample -> CGPoint in
            let length = values[index] * Self.reach * scale * stretch + (values[index] > 0.01 ? extra : 0)
            return CGPoint(x: sample.point.x + sample.normal.dx * length, y: sample.point.y + sample.normal.dy * length)
        }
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
        for sample in samples.reversed() {                   // and back along a line a little inside the notch
            fill.addLine(to: CGPoint(x: sample.point.x - sample.normal.dx * Self.inset, y: sample.point.y - sample.normal.dy * Self.inset))
        }
        fill.closeSubpath()
        return (fill, edge)
    }

    /// The rainbow from one side of the notch to the other.
    private func rainbowGradient(alpha: CGFloat) -> CGGradient? {
        let colors = stride(from: 0.0, through: 1.0, by: 0.125).map { tint(at: span.lowerBound + CGFloat($0) * (span.upperBound - span.lowerBound)).copy(alpha: alpha)! }
        return CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors as CFArray, locations: nil)
    }

    private func drawRainbow(_ gradient: CGGradient, in context: CGContext) {
        context.drawLinearGradient(gradient, start: CGPoint(x: span.lowerBound, y: 0), end: CGPoint(x: span.upperBound, y: 0),
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    // MARK: Layers

    /// The layers for this look, colour and size; `show()` then only moves them.
    private func build() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let pixels = window?.backingScaleFactor ?? 2
        stage.frame = bounds
        stage.sublayers = nil
        for sheet in sheets { sheet.mask = nil }
        bars = []
        switch look {
        case .bars:
            // A round-ended stroke from `inset` inside the outline to the bar's length outside it is a layer
            // with half its width as corner radius, standing on its end along the normal (`arrange`). Only its
            // height changes, unless the notch is being pulled out.
            let length = geometry?.widened(by: Self.widest).outlineLength ?? 0
            let most = max(samples.count, 2 * NotchGeometry.pointsPerSide(length: length, pitch: pitch) + 1)
            bars = Self.barCoats.map { coat in
                (0..<most).map { _ in
                    let bar = CALayer()
                    bar.anchorPoint = CGPoint(x: 0.5, y: 0)
                    bar.cornerRadius = coat.width / 2
                    bar.backgroundColor = color.copy(alpha: coat.alpha)
                    bar.isHidden = true
                    stage.addSublayer(bar)
                    return bar
                }
            }
        case .wave:
            // One colour: the shapes are filled with it. Rainbow: the gradient (`arrange`) shows through them.
            for (index, shape) in shapes.enumerated() {
                let alpha = index < Self.waveCoats.count ? Self.waveCoats[index].alpha : 1
                let paint = rainbow ? CGColor(gray: 0, alpha: 1) : color.copy(alpha: alpha)
                shape.frame = bounds
                shape.contentsScale = pixels
                if index < Self.waveCoats.count {
                    shape.fillColor = paint
                    shape.strokeColor = nil
                } else {
                    shape.fillColor = nil
                    shape.strokeColor = paint
                    shape.lineWidth = Self.rimWidth
                    shape.lineCap = .round
                    shape.lineJoin = .round
                }
                if rainbow {
                    let sheet = sheets[index]
                    sheet.frame = bounds
                    sheet.opacity = Float(alpha)
                    sheet.mask = shape
                    stage.addSublayer(sheet)
                } else {
                    stage.addSublayer(shape)
                }
            }
        }
        arrange()
    }

    /// The layer that belongs to the first sample: the samples sit in the middle of the layers there are.
    private var firstBar: Int { max(0, ((bars.first?.count ?? 0) - samples.count) / 2) }

    /// What depends on where the outline is: the foot and the direction of each bar, and the rainbow's ends.
    private func arrange() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        switch look {
        case .bars:
            let first = firstBar
            for (coat, layers) in zip(Self.barCoats, bars) {
                let back = Self.inset + coat.width / 2
                for (index, bar) in layers.enumerated() {
                    guard samples.indices.contains(index - first) else {
                        if !bar.isHidden { bar.isHidden = true }
                        continue
                    }
                    let sample = samples[index - first]
                    bar.position = CGPoint(x: sample.point.x - sample.normal.dx * back, y: sample.point.y - sample.normal.dy * back)
                    bar.setAffineTransform(CGAffineTransform(rotationAngle: atan2(sample.normal.dy, sample.normal.dx) - .pi / 2))
                    if rainbow { bar.backgroundColor = tint(at: sample.point.x).copy(alpha: coat.alpha) }
                }
            }
        case .wave:
            guard rainbow else { return }
            let picture = rainbowPicture(pixels: window?.backingScaleFactor ?? 2)
            for sheet in sheets { sheet.contents = picture }
        }
    }

    /// The rainbow across the view, one pixel tall (every row is the same).
    private func rainbowPicture(pixels: CGFloat) -> CGImage? {
        guard bounds.width > 0, let gradient = rainbowGradient(alpha: 1), let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: Int((bounds.width * pixels).rounded()), height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x: pixels, y: 1)
        drawRainbow(gradient, in: context)
        return context.makeImage()
    }

    /// Brings the layers in line with `values`.
    private func show() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if stage.isHidden != isBlank { stage.isHidden = isBlank }
        guard !isBlank else { return }
        switch look {
        case .bars:
            let first = firstBar
            for (coat, layers) in zip(Self.barCoats, bars) {
                for index in samples.indices where layers.indices.contains(index + first) {
                    let bar = layers[index + first]
                    let length = barLength(index)
                    if bar.isHidden != (length == nil) { bar.isHidden = length == nil }
                    if let length { bar.bounds = CGRect(x: 0, y: 0, width: coat.width, height: Self.inset + length + coat.width) }
                }
            }
        case .wave:
            for (index, coat) in Self.waveCoats.enumerated() {
                let shape = waveShape(stretch: coat.stretch, extra: coat.extra)
                shapes[index].path = shape.fill
                if index == Self.waveCoats.count - 1 { shapes[index + 1].path = shape.edge }
            }
        }
    }

    // MARK: Without a window

    /// The same picture painted with Core Graphics, for looking at it where there is no window server to
    /// ask: the probe's sheet, a capture behind the lock screen. It is made from the same numbers and shapes
    /// as the layers, and it is how the view drew itself before it had layers.
    func draw(in context: CGContext) {
        guard !isBlank else { return }
        switch look {
        case .bars: drawBars(in: context)
        case .wave: drawWave(in: context)
        }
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

    private func drawBars(in context: CGContext) {
        context.setLineCap(.round)
        for coat in Self.barCoats {
            context.setLineWidth(coat.width)
            for (index, sample) in samples.enumerated() {
                guard let length = barLength(index) else { continue }
                let from = CGPoint(x: sample.point.x - sample.normal.dx * Self.inset, y: sample.point.y - sample.normal.dy * Self.inset)
                let to = CGPoint(x: sample.point.x + sample.normal.dx * length, y: sample.point.y + sample.normal.dy * length)
                context.setStrokeColor(tint(at: sample.point.x).copy(alpha: coat.alpha) ?? color)
                context.move(to: from)
                context.addLine(to: to)
                context.strokePath()
            }
        }
    }

    private func drawWave(in context: CGContext) {
        func paint(_ path: CGPath, alpha: CGFloat) {
            context.saveGState()
            context.addPath(path)
            context.clip()
            if rainbow, let gradient = rainbowGradient(alpha: alpha) {
                drawRainbow(gradient, in: context)
            } else {
                context.setFillColor(color.copy(alpha: alpha) ?? color)
                context.fill(bounds)
            }
            context.restoreGState()
        }
        var edge: CGPath?
        for coat in Self.waveCoats {
            let shape = waveShape(stretch: coat.stretch, extra: coat.extra)
            paint(shape.fill, alpha: coat.alpha)
            edge = shape.edge
        }
        if let edge { paint(edge.copy(strokingWithWidth: Self.rimWidth, lineCap: .round, lineJoin: .round, miterLimit: 2), alpha: 1) }
    }
}
