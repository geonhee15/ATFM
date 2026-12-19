import AppKit
import SwiftUI
import Observation

enum MiniPlayerCorner: String, CaseIterable, Identifiable {
    case bottomRight, bottomLeft, topRight, topLeft
    var id: String { rawValue }
    var title: String {
        switch self {
        case .bottomRight: return "오른쪽 아래"
        case .bottomLeft: return "왼쪽 아래"
        case .topRight: return "오른쪽 위"
        case .topLeft: return "왼쪽 위"
        }
    }
}

enum MiniPlayerSourceFilter: String, CaseIterable, Identifiable {
    case spotify, spotifyAndBrowsers, all
    var id: String { rawValue }
    var title: String {
        switch self {
        case .spotify: return "Spotify 앱만"
        case .spotifyAndBrowsers: return "Spotify 앱 + 브라우저"
        case .all: return "모든 앱"
        }
    }
}

/// Owns the always-on-top mini player panel and decides when it should be on screen.
@MainActor
@Observable
final class MiniPlayerController {
    static let size = NSSize(width: 330, height: 92)
    static let lyricsHeight: CGFloat = 236
    static let playlistHeight: CGFloat = 300
    private static let margin: CGFloat = 16

    private(set) var isEnabled: Bool
    private(set) var sourceFilter: MiniPlayerSourceFilter
    private(set) var showWhenPaused: Bool
    private(set) var corner: MiniPlayerCorner
    private(set) var isVisible = false
    private(set) var isLyricsExpanded: Bool
    private(set) var liveVisualizer: Bool
    private(set) var isPlaylistExpanded = false
    let audio = AudioLevelMonitor()
    /// The visualizer around the notch listens through the same tap as the player's own bars.
    @ObservationIgnored lazy var notch = NotchVisualizer(audio: audio, nowPlaying: monitor)
    let playlist = PlaylistAnalyzer()
    /// Core Audio HAL is only touched once the volume slider is actually shown (mini player or 사운드 tab).
    @ObservationIgnored lazy var systemVolume = SystemVolume()
    /// Shows a short notice at the top of the screen (wired to the tools HUD by AppDelegate).
    @ObservationIgnored var notify: ((String, String) -> Void)?
    var currentSize: NSSize {
        var height = Self.size.height
        if isLyricsExpanded { height += Self.lyricsHeight }
        if isPlaylistExpanded { height += Self.playlistHeight }
        return NSSize(width: Self.size.width, height: height)
    }

    let monitor: NowPlayingMonitor
    let lyrics: LyricsController
    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private var container: MiniPlayerContainerView?
    @ObservationIgnored private var customOrigin: CGPoint?
    @ObservationIgnored private var programmaticMove = false
    @ObservationIgnored private var appearance: NSAppearance?
    @ObservationIgnored private var tint: NSColor?
    /// ATFM_DEBUG_MINI_LOG=1: says in the log when the clock and the tap are switched on and off.
    @ObservationIgnored private let debugLog = ProcessInfo.processInfo.environment["ATFM_DEBUG_MINI_LOG"] == "1"
    @ObservationIgnored private var lastActivity: (inView: Bool, tap: Bool)?
    @ObservationIgnored private var debugMoved = false

    private enum Key {
        static let enabled = "miniPlayerEnabled"
        static let source = "miniPlayerSource"
        static let paused = "miniPlayerShowWhenPaused"
        static let corner = "miniPlayerCorner"
        static let origin = "miniPlayerOrigin"
        static let lyrics = "miniPlayerLyricsExpanded"
        static let live = "miniPlayerLiveVisualizer"
    }

    init(monitor: NowPlayingMonitor) {
        self.monitor = monitor
        lyrics = LyricsController(monitor: monitor)
        let defaults = UserDefaults.standard
        isLyricsExpanded = defaults.bool(forKey: Key.lyrics)
        liveVisualizer = UserDefaults.standard.object(forKey: Key.live) as? Bool ?? true
        isEnabled = (defaults.object(forKey: Key.enabled) as? Bool) ?? true
        sourceFilter = MiniPlayerSourceFilter(rawValue: defaults.string(forKey: Key.source) ?? "") ?? .spotifyAndBrowsers
        showWhenPaused = (defaults.object(forKey: Key.paused) as? Bool) ?? true
        corner = MiniPlayerCorner(rawValue: defaults.string(forKey: Key.corner) ?? "") ?? .bottomRight
        if let stored = defaults.array(forKey: Key.origin) as? [Double], stored.count == 2 {
            customOrigin = CGPoint(x: stored[0], y: stored[1])
        }
        lyrics.autoFetch = isLyricsExpanded
        observe()
    }

    // MARK: Settings

    func setEnabled(_ on: Bool) {
        isEnabled = on
        UserDefaults.standard.set(on, forKey: Key.enabled)
        update()
    }

    /// The ✕ on the player: hide until re-enabled from the ATFM bubble.
    func dismissByUser() { setEnabled(false) }

    func setSourceFilter(_ filter: MiniPlayerSourceFilter) {
        sourceFilter = filter
        UserDefaults.standard.set(filter.rawValue, forKey: Key.source)
        update()
    }

    func setShowWhenPaused(_ on: Bool) {
        showWhenPaused = on
        UserDefaults.standard.set(on, forKey: Key.paused)
        update()
    }

    func setCorner(_ value: MiniPlayerCorner) {
        corner = value
        customOrigin = nil
        UserDefaults.standard.set(value.rawValue, forKey: Key.corner)
        UserDefaults.standard.removeObject(forKey: Key.origin)
        reposition()
    }

    /// Debug: capture the floating panel into a PNG (own-window capture, no screen-recording permission).
    func writeSnapshot(to path: String) {
        guard let panel, isVisible else { NSLog("ATFM: mini player not visible, no snapshot"); return }
        // ATFM_SNAPSHOT_OFFSCREEN=1: draw the view tree itself (the window server returns a blank image while
        // the screen is locked). The backdrop comes out flat; layout, text and the bars are as they stand.
        if ProcessInfo.processInfo.environment["ATFM_SNAPSHOT_OFFSCREEN"] == "1", let view = panel.contentView,
           let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            if let data = rep.representation(using: .png, properties: [:]) {
                try? data.write(to: URL(fileURLWithPath: path))
                NSLog("ATFM: mini player offscreen snapshot written to %@", path)
            }
            return
        }
        let windowID = CGWindowID(panel.windowNumber)
        guard let image = CGWindowListCreateImage(.null, .optionIncludingWindow, windowID, [.boundsIgnoreFraming, .bestResolution]) else { return }
        if let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
            try? data.write(to: URL(fileURLWithPath: path))
            NSLog("ATFM: mini player snapshot written to %@", path)
        }
    }

    /// Debug (ATFM_DEBUG_MINI_AWAY): the panel is put where no display is, or back. What the window server
    /// says about it then is what it says about a covered window, a sleeping display and the lock screen.
    /// Where the panel belongs is not saved again in such a run.
    func debugSetAway(_ away: Bool) {
        guard let panel, isVisible else { return }
        debugMoved = true
        if away { panel.setFrameOrigin(CGPoint(x: -20000, y: -20000)) } else { reposition() }
        if debugLog { NSLog("ATFM mini: moved %@", away ? "away" : "back") }
    }

    func apply(appearance: NSAppearance?) {
        self.appearance = appearance
        panel?.appearance = appearance
    }

    func apply(tint: NSColor?) {
        self.tint = tint
        container?.tintColor = tint
    }

    /// Opens/closes the lyrics box. The window grows away from the nearest screen edge so it stays on screen.
    func setLyricsExpanded(_ expanded: Bool) {
        guard expanded != isLyricsExpanded else { return }
        if expanded, isPlaylistExpanded { isPlaylistExpanded = false }
        isLyricsExpanded = expanded
        UserDefaults.standard.set(expanded, forKey: Key.lyrics)
        lyrics.autoFetch = expanded
        resizePanel(bounce: false)
    }

    /// Opens/closes the YouTube playlist box with a little bounce ("퉁").
    func setPlaylistExpanded(_ expanded: Bool) {
        guard expanded != isPlaylistExpanded else { return }
        if expanded, isLyricsExpanded {
            isLyricsExpanded = false
            UserDefaults.standard.set(false, forKey: Key.lyrics)
            lyrics.autoFetch = false
        }
        isPlaylistExpanded = expanded
        resizePanel(bounce: expanded)
    }

    /// Analyze the current YouTube video (or just toggle the box when it's already done).
    func togglePlaylist() {
        guard let track = monitor.track else { return }
        switch playlist.state {
        case .ready:
            setPlaylistExpanded(!isPlaylistExpanded)
        case .idle, .failed:
            playlist.analyze(track: track)
            observePlaylist()
        default:
            break
        }
    }

    private func observePlaylist() {
        withObservationTracking {
            _ = playlist.state
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                switch self.playlist.state {
                case .ready:
                    self.setPlaylistExpanded(true)
                case .failed(let message):
                    self.notify?("플레이리스트 분석 실패", message)
                default:
                    if self.playlist.isBusy { self.observePlaylist() }
                }
            }
        }
    }

    private func resizePanel(bounce: Bool) {
        guard let panel, isVisible else { return }
        let old = panel.frame
        let newSize = currentSize
        let screen = NSScreen.main?.visibleFrame ?? old
        let anchorTop = old.midY > screen.midY   // upper half: keep the top edge, grow downward
        var origin = old.origin
        if anchorTop { origin.y = old.maxY - newSize.height }
        origin.y = max(screen.minY, min(origin.y, screen.maxY - newSize.height))
        let target = NSRect(origin: origin, size: newSize)
        programmaticMove = true
        if bounce {
            // Overshoot by 14 pt in the growth direction, then settle.
            let overshoot = anchorTop ? NSRect(x: origin.x, y: origin.y - 14, width: newSize.width, height: newSize.height + 14)
                                      : NSRect(x: origin.x, y: origin.y, width: newSize.width, height: newSize.height + 14)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.26
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(overshoot, display: true)
            } completionHandler: {
                MainActor.assumeIsolated {
                    NSAnimationContext.runAnimationGroup { ctx in
                        ctx.duration = 0.18
                        ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                        panel.animator().setFrame(target, display: true)
                    } completionHandler: { [weak self] in
                        MainActor.assumeIsolated { self?.programmaticMove = false }
                    }
                }
            }
        } else {
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().setFrame(target, display: true)
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated { self?.programmaticMove = false }
            }
        }
    }

    // MARK: Visibility

    private func observe() {
        withObservationTracking {
            _ = monitor.track
            _ = monitor.artwork
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.update()
                self?.observe()
            }
        }
    }

    func sourceAllowed(_ track: NowPlayingTrack) -> Bool {
        switch sourceFilter {
        case .spotify: return track.isSpotifyApp
        case .spotifyAndBrowsers: return track.isSpotifyApp || track.isBrowser
        case .all: return true
        }
    }

    func update() {
        let shouldShow: Bool
        if isEnabled, let track = monitor.track, sourceAllowed(track), track.isPlaying || showWhenPaused {
            shouldShow = true
        } else {
            shouldShow = false
        }
        if shouldShow { show() } else { hide() }
        syncActivity()
        // A different video/song → the analysed playlist no longer applies.
        if let analysedTitle = playlist.forTrackTitle, analysedTitle != (monitor.track?.title ?? "") {
            playlist.clear()
            if isPlaylistExpanded { setPlaylistExpanded(false) }
        }
    }

    func setLiveVisualizer(_ on: Bool) {
        liveVisualizer = on
        UserDefaults.standard.set(on, forKey: Key.live)
        syncActivity()
    }

    /// What is only worth doing while somebody can see the player — it is shown, and not covered, on a
    /// sleeping display or behind the lock screen: the half-second clock of the progress line and the lyrics,
    /// and the audio tap. The tap also needs something to be playing, and never runs in a debug run with
    /// sample data or a snapshot (those must not listen to what the Mac is playing; with
    /// ATFM_DEBUG_VISUALIZER_SAMPLE the analyzer is fed made-up music instead, and no tap is made either).
    private func syncActivity() {
        let inView = isVisible && (panel?.occlusionState.contains(.visible) ?? false)
        monitor.setClock(inView, for: "mini")
        let tap = liveVisualizer && inView && (monitor.track?.isPlaying ?? false)
            && (!SoundPanel.simulated || AudioLevelMonitor.sampleSignal)
        audio.setWanted(tap, for: AudioLevelMonitor.miniClient)
        if debugLog, lastActivity?.inView != inView || lastActivity?.tap != tap {
            NSLog("ATFM mini: shown %d · in view %d · clock %d · tap wanted %d", isVisible ? 1 : 0, inView ? 1 : 0, inView ? 1 : 0, tap ? 1 : 0)
        }
        lastActivity = (inView, tap)
    }

    private func show() {
        let panel = ensurePanel()
        guard !isVisible else { return }
        reposition()
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        isVisible = true
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            panel.animator().alphaValue = 1
        }
    }

    private func hide() {
        guard isVisible, let panel else { return }
        isVisible = false
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isVisible else { return }
                self.panel?.orderOut(nil)
            }
        }
    }

    private func ensurePanel() -> NSPanel {
        if let panel { return panel }
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: currentSize),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        GlassActive.keep(panel)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.isExcludedFromWindowsMenu = true
        panel.appearance = appearance

        let container = MiniPlayerContainerView(frame: NSRect(origin: .zero, size: currentSize))
        let hosting = NSHostingView(rootView: AnyView(MiniPlayerView(monitor: monitor, controller: self).onGlassSurface()))
        hosting.sizingOptions = []
        container.install(hosting: hosting)
        container.tintColor = tint
        panel.contentView = container
        self.container = container

        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.panelDidMove() }
        }
        // Covered, display asleep, screen locked — and back.
        NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncActivity() }
        }
        self.panel = panel
        return panel
    }

    private func panelDidMove() {
        guard !programmaticMove, !debugMoved, let panel else { return }
        customOrigin = panel.frame.origin
        UserDefaults.standard.set([panel.frame.origin.x, panel.frame.origin.y], forKey: Key.origin)
    }

    private func reposition() {
        guard let panel else { return }
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }
        let size = currentSize
        var origin: CGPoint
        if let customOrigin, visible.insetBy(dx: -size.width + 40, dy: -size.height + 40).contains(customOrigin) {
            origin = customOrigin
        } else {
            let x = corner == .bottomRight || corner == .topRight ? visible.maxX - size.width - Self.margin : visible.minX + Self.margin
            let y = corner == .bottomRight || corner == .bottomLeft ? visible.minY + Self.margin : visible.maxY - size.height - Self.margin
            origin = CGPoint(x: x, y: y)
        }
        origin.y = max(visible.minY, min(origin.y, visible.maxY - size.height))
        programmaticMove = true
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        programmaticMove = false
    }
}

/// Rounded backdrop for the mini player (same technique as the bubble: clear glass on macOS 26, the material before).
final class MiniPlayerContainerView: NSView {
    private let effect = NSVisualEffectView()
    private var glass: GlassLayerView?
    private let tintView = PassthroughView()
    private let tintMask = CAShapeLayer()
    private let radius: CGFloat = 16
    private var hosting: NSView?
    var tintColor: NSColor? {
        didSet {
            tintView.layer?.backgroundColor = tintColor?.cgColor
            tintView.isHidden = tintColor == nil
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        addSubview(effect)
        tintView.wantsLayer = true
        tintView.layer?.mask = tintMask
        tintView.isHidden = true
        addSubview(tintView)
        GlassSettings.shared.onChange { [weak self] in self?.syncGlass() }
        syncGlass()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func syncGlass() {
        let wanted = GlassSettings.shared.isGlass
        if wanted, glass == nil {
            let view = GlassLayerView(outline: .rounded(radius))
            addSubview(view, positioned: .below, relativeTo: tintView)
            glass = view
        }
        glass?.isHidden = !wanted
        effect.isHidden = wanted
        needsLayout = true
        window?.invalidateShadow()
    }

    func install(hosting: NSView) {
        hosting.wantsLayer = true
        hosting.layer?.cornerRadius = radius
        hosting.layer?.cornerCurve = .continuous
        hosting.layer?.masksToBounds = true
        addSubview(hosting)
        self.hosting = hosting
        needsLayout = true
    }

    override func layout() {
        super.layout()
        effect.frame = bounds
        glass?.frame = bounds
        tintView.frame = bounds
        tintMask.frame = bounds
        tintMask.path = CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil)
        hosting?.frame = bounds
        let r = radius
        effect.maskImage = NSImage(size: bounds.size, flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
            return true
        }
    }
}
