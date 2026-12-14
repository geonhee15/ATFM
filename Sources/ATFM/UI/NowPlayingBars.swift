import AppKit
import QuartzCore
import SwiftUI

/// Tiny five-bar "now playing" visualizer. While playing, the bars follow the real band levels once the
/// audio tap has heard something (`audio`), and sway on phase-shifted sines until then; paused, they settle low.
///
/// The bars are five Core Animation layers that a small view moves on a timer of its own. As SwiftUI views
/// fed from observable state they cost far more than they showed: every step re-ran the mini player's body,
/// its layout and the hosting view's display pass — 16–19 % of a core while music played (8–11 % swaying),
/// against about 3 % (1.8 %) this way. Sizes, colours and timings are those of the views this replaces.
struct NowPlayingBars: NSViewRepresentable {
    let isPlaying: Bool
    /// Where the real band levels are read from; nil → the decorative sway.
    var audio: AudioLevelMonitor? = nil
    var color: Color = Theme.accent

    func makeNSView(context: Context) -> NowPlayingBarsView { NowPlayingBarsView() }

    func updateNSView(_ view: NowPlayingBarsView, context: Context) {
        view.update(isPlaying: isPlaying, audio: audio, color: NSColor(color))
    }
}

final class NowPlayingBarsView: NSView {
    private enum Motion { case still, sway, live }

    private static let count = 5
    private static let barWidth: CGFloat = 2
    private static let spacing: CGFloat = 1.5
    private static let lowest: CGFloat = 3
    private static let travel: CGFloat = 9
    private static let frequencies: [Double] = [3.3, 4.7, 2.9, 4.1, 3.7]
    private static let phases: [Double] = [0.0, 1.3, 2.1, 0.7, 2.8]
    private static let glide: CFTimeInterval = 0.06
    private static let heightKey = "height"
    private static let riseKey = "rise"
    private static let fadeKey = "fade"
    private static let linear = CAMediaTimingFunction(name: .linear)
    private static let easeOut = CAMediaTimingFunction(name: .easeOut)

    private let group = CALayer()
    private let bars: [CALayer] = (0..<NowPlayingBarsView.count).map { _ in CALayer() }
    private var motion = Motion.still
    private var configured = false
    /// The motion has just changed: its first step puts the bars where they belong at once.
    private var arriving = false
    private weak var audio: AudioLevelMonitor?
    private var color = NSColor.controlAccentColor
    private var levels = [Float](repeating: 0, count: NowPlayingBarsView.count)
    private var timer: Timer?
    /// The glide each bar is on (a step of the real levels): where it set off and when. The next step starts
    /// from where the bar is drawn at that moment, which this gives without asking the render tree.
    private var glideFrom = [CGFloat](repeating: 0, count: NowPlayingBarsView.count)
    private var glideStart = [CFTimeInterval](repeating: 0, count: NowPlayingBarsView.count)

    override init(frame: NSRect) {
        super.init(frame: frame)
        layer = CALayer()
        wantsLayer = true
        // Nothing here moves unless told to: every change is either immediate or an animation added by hand.
        let still: [String: CAAction] = ["bounds": NSNull(), "position": NSNull(), "opacity": NSNull(), "backgroundColor": NSNull()]
        group.actions = still
        group.opacity = 0.45
        layer?.addSublayer(group)
        for bar in bars {
            bar.actions = still
            bar.anchorPoint = .zero
            bar.cornerRadius = 1
            bar.cornerCurve = .continuous
            bar.bounds = CGRect(x: 0, y: 0, width: Self.barWidth, height: Self.lowest)
            group.addSublayer(bar)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    deinit { timer?.invalidate() }

    override var isFlipped: Bool { false }      // bars stand on the bottom edge

    override func layout() {
        super.layout()
        place()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        place()
    }

    private func place() {
        group.frame = bounds
        // Centred, like the stack of bars this replaces (16 pt of bars in a 15 pt frame: half a point over on each side).
        let width = CGFloat(Self.count) * Self.barWidth + CGFloat(Self.count - 1) * Self.spacing
        let left = (bounds.width - width) / 2
        for (index, bar) in bars.enumerated() {
            bar.position = CGPoint(x: left + CGFloat(index) * (Self.barWidth + Self.spacing), y: 0)
        }
    }

    // MARK: State

    func update(isPlaying: Bool, audio: AudioLevelMonitor?, color: NSColor) {
        self.audio = audio
        self.color = color
        tint()
        let next: Motion = !isPlaying ? .still : audio != nil ? .live : .sway
        guard next != motion || !configured else { return }
        // Pausing and resuming the sway eases over a quarter of a second; real levels start and stop at once.
        let eased = configured && motion != .live && next != .live
        configured = true
        motion = next
        arriving = true
        fade(to: next == .still ? 0.45 : 0.9, duration: eased ? 0.25 : 0)
        let now = CACurrentMediaTime()
        let from = bars.indices.map { shown($0, now: now) }
        for bar in bars { bar.removeAnimation(forKey: Self.riseKey) }
        if next == .still {
            for index in bars.indices {
                if eased { settle(index, from: from[index]) } else { set(index, to: Self.lowest) }
            }
        }
        schedule()
        guard timer != nil else { return }
        step()
        if eased, next == .sway {
            for index in bars.indices { rise(index, from: from[index]) }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(occlusionChanged(_:)),
                                                   name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        schedule()
    }

    @objc private func occlusionChanged(_ notification: Notification) { schedule() }

    /// Light or dark, or another accent colour picked in System Settings.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        tint()
    }

    /// Layers take a fixed colour, so the (dynamic) one is looked up again whenever what it depends on changes.
    private func tint() {
        var resolved: CGColor?
        effectiveAppearance.performAsCurrentDrawingAppearance { resolved = color.cgColor }
        guard let resolved, bars[0].backgroundColor != resolved else { return }
        for bar in bars { bar.backgroundColor = resolved }
    }

    // MARK: Clock

    /// 30 steps a second for real levels, 24 for the sway — and none while paused, or while nobody can see
    /// the window (covered, on a sleeping display, behind the lock screen): the bars then simply stay put.
    private func schedule() {
        let inView = window?.occlusionState.contains(.visible) ?? false
        let interval: TimeInterval? = !inView ? nil : motion == .live ? 1.0 / 30 : motion == .sway ? 1.0 / 24 : nil
        if let timer, timer.isValid, timer.timeInterval == interval { return }
        timer?.invalidate()
        timer = nil
        guard let interval else { return }
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.step() }
        }
        timer.tolerance = 0.002
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func step() {
        switch motion {
        case .still:
            break
        case .sway:
            let time = Date().timeIntervalSinceReferenceDate
            for index in bars.indices {
                let f = Self.frequencies[index], p = Self.phases[index]
                let wave = 0.5 + 0.5 * sin(time * f + p) * 0.7 + 0.3 * sin(time * f * 1.9 + p * 2) * 0.5
                set(index, to: Self.lowest + CGFloat(max(0, min(1, wave))) * Self.travel)
            }
        case .live:
            guard let audio else { return }
            _ = audio.readLevels(into: &levels)
            let now = CACurrentMediaTime()
            for index in bars.indices {
                let height = Self.lowest + CGFloat(max(0, min(1, levels[index]))) * Self.travel
                if arriving { set(index, to: height) } else { glide(index, to: height, now: now) }
            }
        }
        arriving = false
    }

    // MARK: Layers

    /// Heights land on whole pixels, as SwiftUI's layout put them.
    private func snapped(_ height: CGFloat) -> CGFloat {
        let scale = window?.backingScaleFactor ?? 2
        return (height * scale).rounded() / scale
    }

    /// Where the bar is drawn right now, part-way through whatever is moving it.
    private func shown(_ index: Int, now: CFTimeInterval) -> CGFloat {
        let bar = bars[index]
        if glideStart[index] > 0 {
            let progress = (now - glideStart[index]) / Self.glide
            if progress < 1 { return glideFrom[index] + (bar.bounds.height - glideFrom[index]) * CGFloat(max(0, progress)) }
            glideStart[index] = 0
            return bar.bounds.height
        }
        if bar.animationKeys()?.isEmpty == false { return bar.presentation()?.bounds.height ?? bar.bounds.height }
        return bar.bounds.height
    }

    /// At once (an eased start of the sway, if one is under way, carries on over it).
    private func set(_ index: Int, to height: CGFloat) {
        let bar = bars[index], target = snapped(height)
        if glideStart[index] > 0 || bar.animation(forKey: Self.heightKey) != nil {
            bar.removeAnimation(forKey: Self.heightKey)
            glideStart[index] = 0
        }
        if bar.bounds.height != target { bar.bounds.size.height = target }
    }

    /// In 60 ms, from where the bar is now. The render server draws the frames in between: nothing runs here.
    private func glide(_ index: Int, to height: CGFloat, now: CFTimeInterval) {
        let bar = bars[index], target = snapped(height)
        guard bar.bounds.height != target else { return }       // already there, or already on its way
        let from = shown(index, now: now)
        animate(bar, from: from, to: target, duration: Self.glide, timing: Self.linear)
        glideFrom[index] = from
        glideStart[index] = now
    }

    /// Down to the resting height over a quarter of a second.
    private func settle(_ index: Int, from: CGFloat) {
        let bar = bars[index]
        glideStart[index] = 0
        guard from != Self.lowest else { return set(index, to: Self.lowest) }
        animate(bar, from: from, to: Self.lowest, duration: 0.25, timing: Self.easeOut)
    }

    /// The sway starts from where the bar stood: what it is short of the sway melts away over a quarter of a
    /// second, on top of the steps (which is how the SwiftUI animation this replaces behaved).
    private func rise(_ index: Int, from: CGFloat) {
        let bar = bars[index], short = from - bar.bounds.height
        guard short != 0 else { return }
        let animation = CABasicAnimation(keyPath: "bounds.size.height")
        animation.fromValue = short
        animation.toValue = 0
        animation.isAdditive = true
        animation.duration = 0.25
        animation.timingFunction = Self.easeOut
        bar.add(animation, forKey: Self.riseKey)
    }

    private func animate(_ bar: CALayer, from: CGFloat, to: CGFloat, duration: CFTimeInterval, timing: CAMediaTimingFunction) {
        let animation = CABasicAnimation(keyPath: "bounds.size.height")
        animation.fromValue = from
        animation.duration = duration
        animation.timingFunction = timing
        bar.bounds.size.height = to
        bar.add(animation, forKey: Self.heightKey)
    }

    private func fade(to opacity: Float, duration: CFTimeInterval) {
        if duration == 0 { group.removeAnimation(forKey: Self.fadeKey) }       // at once also ends a fade under way
        guard group.opacity != opacity else { return }
        if duration > 0 {
            let animation = CABasicAnimation(keyPath: "opacity")
            animation.fromValue = group.presentation()?.opacity ?? group.opacity
            animation.duration = duration
            animation.timingFunction = Self.easeOut
            group.add(animation, forKey: Self.fadeKey)
        }
        group.opacity = opacity
    }
}
