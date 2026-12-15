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
    /// How wide each side is when open.
    var left: CGFloat = 0
    var right: CGFloat = 0
    var open = false

    static let titleFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    static let artistFont = NSFont.systemFont(ofSize: 12, weight: .medium)
    static let coverSize: CGFloat = 20
    /// The longest a title / an artist is shown before it is cut with "…".
    static let titleLimit: CGFloat = 190
    static let artistLimit: CGFloat = 170
    /// The most one side can take: what the window leaves room for.
    static let wing: CGFloat = 10 + coverSize + 7 + titleLimit + 10

    /// The two sides for a title and an artist: the cover and the title to the left of the notch, the artist to
    /// the right. Without an artist the right side is only a rounded end.
    static func widths(title: String, artist: String) -> (left: CGFloat, right: CGFloat) {
        func width(_ text: String, _ font: NSFont, _ limit: CGFloat) -> CGFloat {
            min(limit, ceil(NSAttributedString(string: text, attributes: [.font: font]).size().width) + 1)
        }
        let left = 10 + coverSize + 7 + width(title, titleFont, titleLimit) + 10
        let right = artist.isEmpty ? 14 : 10 + width(artist, artistFont, artistLimit) + 12
        return (left, right)
    }

    func set(title: String, artist: String, cover: NSImage?) {
        self.title = title
        self.artist = artist
        setCover(cover)
        (left, right) = Self.widths(title: title, artist: artist)
    }

    func setCover(_ image: NSImage?) {
        guard image !== cover else { return }
        cover = image
        accent = image.flatMap { ArtworkColor.dominant(of: $0) }.map { Color(.sRGB, red: $0.r, green: $0.g, blue: $0.b) }
    }
}

/// The strip itself: the notch seems to grow sideways — black, as tall as the housing, with the cover and the
/// title on its left and the artist on its right.
struct NotchTitleView: View {
    var stage: NotchTitleStage

    var body: some View {
        HStack(spacing: 0) {
            side(width: stage.left, edge: .leading) {
                HStack(spacing: 7) {
                    cover
                    Text(stage.title)
                        .font(Font(NotchTitleStage.titleFont as CTFont))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.leading, 10)
                .padding(.trailing, 10)
            }
            .frame(width: NotchTitleStage.wing, alignment: .trailing)
            Color.black.frame(width: stage.notch.width)
            side(width: stage.right, edge: .trailing) {
                Text(stage.artist)
                    .font(Font(NotchTitleStage.artistFont as CTFont))
                    .foregroundStyle(stage.accent ?? Color.white.opacity(0.7))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.leading, 10)
                    .padding(.trailing, 12)
            }
            .frame(width: NotchTitleStage.wing, alignment: .leading)
        }
        .frame(height: stage.notch.height)
    }

    /// One side: laid out at its full width and held against the notch, so that what opens is a window onto it —
    /// the part next to the notch shows first.
    private func side<Content: View>(width: CGFloat, edge: HorizontalEdge, @ViewBuilder content: () -> Content) -> some View {
        let toNotch: Alignment = edge == .leading ? .trailing : .leading
        return content()
            .frame(width: width, height: stage.notch.height, alignment: toNotch)
            .frame(width: stage.open ? width : 0, height: stage.notch.height, alignment: toNotch)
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
/// A new song puts up one small window for about three seconds and takes it away again.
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
    static let openTime: TimeInterval = 0.42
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
            withAnimation(still ? nil : .easeInOut(duration: 0.25)) { stage.set(title: title, artist: artist, cover: cover) }
        } else {
            stage.set(title: title, artist: artist, cover: cover)
        }
        trace?(String(format: "show #%d: title %d chars · artist %d chars · cover %d → sides %.0f + %.0f pt%@", debugShown, title.count, artist.count,
                      cover != nil ? 1 : 0, stage.left, stage.right, wasOpen ? " (was open)" : ""))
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
            DispatchQueue.main.async { [stage] in
                MainActor.assumeIsolated {
                    withAnimation(still ? nil : .spring(response: Self.openTime, dampingFraction: 0.84)) { stage.open = true }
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
        withAnimation(still ? nil : .easeIn(duration: Self.closeTime)) { stage.open = false }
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
        NSLog("ATFM notch title: window %@ level %d visible %d · open %d · sides %.0f + %.0f", NSStringFromRect(window.frame), window.level.rawValue,
              window.isVisible ? 1 : 0, stage.open ? 1 : 0, stage.left, stage.right)
        guard let image = CGWindowListCreateImage(.null, .optionIncludingWindow, CGWindowID(window.windowNumber), [.boundsIgnoreFraming, .bestResolution]),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { NSLog("ATFM notch title: capture failed"); return }
        try? data.write(to: URL(fileURLWithPath: path))
        NSLog("ATFM notch title: still %d × %d px written", image.width, image.height)
    }
}
