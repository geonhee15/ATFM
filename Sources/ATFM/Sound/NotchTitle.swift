import AppKit
import Observation
import SwiftUI

/// When a song is worth announcing — plain values, so the rules can be probed.
struct NotchTitlePlan {
    struct Song: Equatable {
        var title: String
        var artist: String
        var isPlaying: Bool
    }

    enum Step: Equatable {
        /// Nothing new.
        case nothing
        /// Another song, taken note of without showing it (the one that was already on when ATFM started).
        case remember
        /// Another song has started: show it.
        case show
    }

    /// The song last shown or taken note of.
    private(set) var key: String?

    static func key(_ song: Song) -> String { song.title + "\u{1}" + song.artist }

    /// A song counts once, when it is first heard playing: pausing and going on, a gap with nothing playing and
    /// the same song coming back are not news. A song skipped to while paused is announced when it starts.
    mutating func next(song: Song?, armed: Bool) -> Step {
        guard let song, !song.title.isEmpty, song.isPlaying else { return .nothing }
        let key = Self.key(song)
        guard key != self.key else { return .nothing }
        self.key = key
        return armed ? .show : .remember
    }

    /// Takes note of what is on without announcing it (the switch was just turned on).
    mutating func remember(_ song: Song?) {
        guard let song, !song.title.isEmpty else { return }
        key = Self.key(song)
    }
}

/// What the strip beside the notch shows. The view reads it; the model moves it.
@MainActor
@Observable
final class NotchTitleStage {
    var title = ""
    var artist = ""
    var cover: NSImage?
    /// The artist's colour: the one there is most of on the cover, when there is a cover.
    var accent: Color?
    var notch = CGSize(width: 185, height: 32)
    /// How wide each side is when open — the same on both, so that the strip stays centred on the notch.
    var side: CGFloat = 0
    var open = false

    static let titleFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    static let artistFont = NSFont.systemFont(ofSize: 12, weight: .medium)
    static let coverSize: CGFloat = 20
    /// The longest a title / an artist is shown before it is cut with "…".
    static let titleLimit: CGFloat = 190
    static let artistLimit: CGFloat = 170
    /// The most one side can take: what the window leaves room for.
    static let wing: CGFloat = 10 + coverSize + 7 + titleLimit + 10

    /// How wide both sides have to be for a title and an artist: what the fuller one needs. The cover and the title
    /// go to the left of the notch and the artist to the right; without an artist the cover is alone on the left and
    /// the title takes the right, so that neither side is an empty black bar.
    static func side(title: String, artist: String) -> CGFloat {
        func width(_ text: String, _ font: NSFont, _ limit: CGFloat) -> CGFloat {
            min(limit, ceil(NSAttributedString(string: text, attributes: [.font: font]).size().width) + 1)
        }
        let title = width(title, titleFont, titleLimit)
        if artist.isEmpty { return 10 + title + 12 }
        return max(10 + coverSize + 7 + title + 10, 10 + width(artist, artistFont, artistLimit) + 12)
    }

    func set(title: String, artist: String, cover: NSImage?) {
        self.title = title
        self.artist = artist
        setCover(cover)
        side = Self.side(title: title, artist: artist)
    }

    func setCover(_ image: NSImage?) {
        guard image !== cover else { return }
        cover = image
        accent = image.flatMap { ArtworkColor.dominant(of: $0) }.map { Color(.sRGB, red: $0.r, green: $0.g, blue: $0.b) }
    }
}

/// The strip itself: the notch seems to grow sideways, equally far on both sides — black, as tall as the housing,
/// with the cover and the title at its left end and the artist at its right end.
struct NotchTitleView: View {
    var stage: NotchTitleStage

    var body: some View {
        HStack(spacing: 0) {
            side(.leading) {
                HStack(spacing: 7) {
                    cover
                    if !stage.artist.isEmpty { title }
                }
                .padding(.leading, 10)
                .padding(.trailing, 10)
            }
            .frame(width: NotchTitleStage.wing, alignment: .trailing)
            Color.black.frame(width: stage.notch.width)
            side(.trailing) {
                Group {
                    if stage.artist.isEmpty {
                        title
                    } else {
                        Text(stage.artist)
                            .font(Font(NotchTitleStage.artistFont as CTFont))
                            .foregroundStyle(stage.accent ?? Color.white.opacity(0.7))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .padding(.leading, 10)
                .padding(.trailing, 12)
            }
            .frame(width: NotchTitleStage.wing, alignment: .leading)
        }
        .frame(height: stage.notch.height)
    }

    private var title: some View {
        Text(stage.title)
            .font(Font(NotchTitleStage.titleFont as CTFont))
            .foregroundStyle(.white)
            .lineLimit(1)
            .truncationMode(.tail)
    }

    /// One side: what it says sits at its outer end (room to spare is next to the notch, where it reads as a wider
    /// notch), laid out at full width and held against the notch, so that what opens is a window onto it.
    private func side<Content: View>(_ edge: HorizontalEdge, @ViewBuilder content: () -> Content) -> some View {
        let toNotch: Alignment = edge == .leading ? .trailing : .leading
        let outward: Alignment = edge == .leading ? .leading : .trailing
        return content()
            .frame(width: stage.side, height: stage.notch.height, alignment: outward)
            .frame(width: stage.open ? stage.side : 0, height: stage.notch.height, alignment: toNotch)
            .background(Color.black)
            .clipShape(UnevenRoundedRectangle(cornerRadii: RectangleCornerRadii(bottomLeading: edge == .leading ? 11 : 0, bottomTrailing: edge == .trailing ? 11 : 0)))
    }

    @ViewBuilder private var cover: some View {
        let size = NotchTitleStage.coverSize
        if let image = stage.cover {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fill)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                .fill(Color.white.opacity(0.14))
                .frame(width: size, height: size)
                .overlay(Image(systemName: "music.note").font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.white.opacity(0.75)))
        }
    }
}

/// "노치 곡 제목": when another song starts, the notch grows sideways for a moment and shows its cover, title
/// and artist. It follows whatever the mini player follows (`NowPlayingMonitor`).
///
/// What runs when: nothing but one observation on the track while it is switched on — no timer, no window.
/// A new song puts up one small window for about three seconds and takes it away again. If the visualizer is
/// moving, it is told to go out and back with the strip (`NotchVisualizer.stretch`).
@MainActor
@Observable
final class NotchTitle {
    private(set) var isEnabled: Bool
    private(set) var hasNotch = false
    private(set) var isShowing = false

    @ObservationIgnored private weak var nowPlaying: NowPlayingMonitor?
    @ObservationIgnored private weak var notch: NotchVisualizer?
    /// false: a test run without a made-up track — it never looks at what is really playing.
    @ObservationIgnored private let follows: Bool
    @ObservationIgnored private let persists: Bool
    @ObservationIgnored private var plan = NotchTitlePlan()
    /// The song the strip is showing right now (a late cover belongs to it, not to the one about to be announced).
    @ObservationIgnored private var shownKey: String?
    @ObservationIgnored private var armedAt = Date.distantFuture
    @ObservationIgnored private var started = false
    @ObservationIgnored private var displayAsleep = false
    @ObservationIgnored private var watching = false
    @ObservationIgnored private var settle: DispatchWorkItem?
    @ObservationIgnored private var closing: DispatchWorkItem?
    @ObservationIgnored private var leaving: DispatchWorkItem?
    @ObservationIgnored private var window: NotchOverlayWindow?
    @ObservationIgnored let stage = NotchTitleStage()
    /// A run that only takes a picture of the popup never puts anything at the notch.
    @ObservationIgnored private let headless = ProcessInfo.processInfo.environment["ATFM_SNAPSHOT"] != nil || CommandLine.arguments.contains("--probe")
    /// Debug: every decision, in counts (never a title).
    @ObservationIgnored var trace: ((String) -> Void)?
    @ObservationIgnored private(set) var debugShown = 0

    /// A song change arrives in pieces (the title, then the cover): wait this long for them.
    static let settleTime: TimeInterval = 0.6
    /// The motion itself is in `NotchStretch.Move`: the visualizer's bars go the same way.
    static let openTime: TimeInterval = 0.42
    static let changeTime: TimeInterval = 0.25
    static let holdTime: TimeInterval = 2.2
    static let closeTime: TimeInterval = 0.28
    private static let key = "notchTitleEnabled"

    /// `enabled` nil = the saved switch; a fixed value is never saved (test runs).
    init(nowPlaying: NowPlayingMonitor?, notch: NotchVisualizer?, follows: Bool = true, enabled: Bool? = nil) {
        self.nowPlaying = nowPlaying
        self.notch = notch
        self.follows = follows
        persists = enabled == nil && !SoundPanel.simulated
        isEnabled = enabled ?? UserDefaults.standard.bool(forKey: Self.key)
        hasNotch = NotchGeometry.current() != nil
    }

    /// The app's instance. Anywhere but the installed app it stays off unless ATFM_DEBUG_NOTCH_TITLE says "on" —
    /// and even then it follows only the made-up track of ATFM_DEBUG_NOWPLAYING_SAMPLE, never what is really playing.
    static func make(nowPlaying: NowPlayingMonitor, notch: NotchVisualizer) -> NotchTitle {
        let env = ProcessInfo.processInfo.environment
        let installed = Bundle.main.bundleURL.deletingLastPathComponent().lastPathComponent == "Applications"
        guard let debug = env["ATFM_DEBUG_NOTCH_TITLE"] else {
            let real = installed && !SoundPanel.simulated
            return NotchTitle(nowPlaying: nowPlaying, notch: notch, follows: real, enabled: real ? nil : false)
        }
        return NotchTitle(nowPlaying: nowPlaying, notch: notch, follows: env["ATFM_DEBUG_NOWPLAYING_SAMPLE"] != nil,
                          enabled: !debug.split(separator: ",").contains("off"))
    }

    // MARK: Settings

    func setEnabled(_ on: Bool) {
        guard on != isEnabled else { return }
        isEnabled = on
        if persists { UserDefaults.standard.set(on, forKey: Self.key) }
        if on {
            // What is on right now is not news: the next song is.
            plan.remember(currentSong())
            armedAt = Date()
            look()
        } else {
            settle?.cancel()
            dismiss(animated: false)
        }
    }

    // MARK: Life cycle

    /// Called once at launch. The song that is already on is taken note of, not announced.
    func start(armedAfter delay: TimeInterval = 5) {
        guard !started else { return }
        started = true
        armedAt = Date().addingTimeInterval(delay)
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.displayAsleep = true; self?.dismiss(animated: false) }
        }
        workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.displayAsleep = false }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let has = NotchGeometry.current() != nil
                if self.hasNotch != has { self.hasNotch = has }
                if !has { self.dismiss(animated: false) }
            }
        }
        look()
    }

    /// Quitting.
    func shutdown() {
        settle?.cancel()
        closing?.cancel()
        leaving?.cancel()
        window?.orderOut(nil)
    }

    private func currentSong() -> NotchTitlePlan.Song? {
        guard follows, let track = nowPlaying?.track else { return nil }
        return NotchTitlePlan.Song(title: track.title, artist: track.artist, isPlaying: track.isPlaying)
    }

    /// One observation at a time on the track and its cover — only while the switch is on.
    private func watch() {
        guard !watching, isEnabled, follows, let nowPlaying else { return }
        watching = true
        withObservationTracking {
            _ = nowPlaying.track
            _ = nowPlaying.artwork
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.watching = false
                self?.look()
            }
        }
    }

    /// Something about what is playing changed (or may have).
    private func look() {
        guard started, isEnabled, follows else { return }
        watch()
        let song = currentSong()
        switch plan.next(song: song, armed: Date() >= armedAt) {
        case .show:
            trace?("another song: wait \(Self.settleTime) s for its cover")
            settle?.cancel()
            let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.announce() } }
            settle = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleTime, execute: work)
        case .remember:
            trace?("a song is already on: noted, not shown")
        case .nothing:
            // The cover of the song on show came late.
            if isShowing, let song, shownKey == NotchTitlePlan.key(song), nowPlaying?.artwork !== stage.cover {
                stage.setCover(nowPlaying?.artwork)
                trace?("the cover arrived while showing")
            }
        }
    }

    private func announce() {
        guard isEnabled, let track = nowPlaying?.track, track.isPlaying, !track.title.isEmpty else { trace?("gone before it was shown"); return }
        present(title: track.title, artist: track.artist, cover: nowPlaying?.artwork)
    }

    // MARK: Showing

    /// Opens the strip (or, if it is open, changes what it says and keeps it open for the full time again).
    private func present(title: String, artist: String, cover: NSImage?) {
        guard !displayAsleep, let geometry = NotchGeometry.current()?.geometry else { trace?("no notch to show it at"); return }
        if !hasNotch { hasNotch = true }
        debugShown += 1
        shownKey = NotchTitlePlan.key(NotchTitlePlan.Song(title: title, artist: artist, isPlaying: true))
        closing?.cancel()
        leaving?.cancel()
        stage.notch = geometry.rect.size
        let wasOpen = stage.open
        let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if wasOpen {
            let move: NotchStretch.Move = still ? .jump : .change
            withAnimation(move.animation) { stage.set(title: title, artist: artist, cover: cover) }
            if !headless { notch?.stretch(to: stage.side, move) }
        } else {
            stage.set(title: title, artist: artist, cover: cover)
        }
        trace?(String(format: "show #%d: title %d chars · artist %d chars · cover %d → %.0f pt on each side%@", debugShown, title.count, artist.count,
                      cover != nil ? 1 : 0, stage.side, wasOpen ? " (was open)" : ""))
        if !isShowing { isShowing = true }
        if !headless {
            if window == nil {
                let panel = NotchOverlayWindow()
                panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)      // over the visualizer and the line
                let host = NSHostingView(rootView: NotchTitleView(stage: stage))
                panel.contentView = host
                window = panel
            }
            let wing = NotchTitleStage.wing
            let frame = NSRect(x: geometry.rect.minX - wing, y: geometry.rect.minY, width: geometry.rect.width + wing * 2, height: geometry.rect.height)
            if window?.frame != frame { window?.setFrame(frame, display: false) }
            window?.setFullScreen(notch?.showsInFullScreen ?? false)
            window?.orderFrontRegardless()
        }
        if !wasOpen {
            // On the next turn of the run loop, so that the closed strip is on screen first and has somewhere to open from.
            let move: NotchStretch.Move = still ? .jump : .open
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.isShowing else { return }       // taken away again in between
                    withAnimation(move.animation) { self.stage.open = true }
                    if !self.headless { self.notch?.stretch(to: self.stage.side, move) }
                }
            }
        }
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.dismiss(animated: true) } }
        closing = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.openTime + Self.holdTime, execute: work)
    }

    private func dismiss(animated: Bool) {
        closing?.cancel()
        leaving?.cancel()
        guard isShowing || stage.open else { return }
        let still = !animated || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let move: NotchStretch.Move = still ? .jump : .close
        withAnimation(move.animation) { stage.open = false }
        if !headless { notch?.stretch(to: 0, move) }
        let finish = { [weak self] in
            guard let self else { return }
            self.window?.orderOut(nil)
            if self.isShowing { self.isShowing = false }
            self.trace?("closed")
        }
        if still {
            finish()
        } else {
            let work = DispatchWorkItem { MainActor.assumeIsolated { finish() } }
            leaving = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.closeTime + 0.05, execute: work)
        }
    }

    // MARK: Preview

    /// Shows the strip once: with the song that is on, or a made-up one when nothing is.
    func preview() {
        guard NotchGeometry.current() != nil else { return }
        if follows, let track = nowPlaying?.track, !track.title.isEmpty {
            present(title: track.title, artist: track.artist, cover: nowPlaying?.artwork)
        } else {
            present(title: "곡 제목", artist: "가수", cover: nil)
        }
    }

    // MARK: Debug

    /// Debug: the strip as the window server shows it (own-window capture, no screen recording permission; blank
    /// while the screen is locked).
    func debugCapture(to path: String) {
        guard let window else { NSLog("ATFM notch title: no window to capture"); return }
        NSLog("ATFM notch title: window %@ level %d visible %d · open %d · %.0f pt on each side · visualizer pulled out %.1f pt", NSStringFromRect(window.frame), window.level.rawValue,
              window.isVisible ? 1 : 0, stage.open ? 1 : 0, stage.side, notch?.debugPulled ?? 0)
        // Our own windows only, front to back: the strip, then the visualizer's bars.
        let numbers = [window.isVisible ? window.windowNumber : nil, notch?.debugWindowNumber].compactMap { $0 }
        var pointers = numbers.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        guard let list = CFArrayCreate(nil, &pointers, pointers.count, nil),
              let image = CGImage(windowListFromArrayScreenBounds: .null, windowArray: list, imageOption: [.boundsIgnoreFraming, .bestResolution]),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { NSLog("ATFM notch title: capture failed"); return }
        try? data.write(to: URL(fileURLWithPath: path))
        NSLog("ATFM notch title: still %d × %d px written", image.width, image.height)
    }
}
