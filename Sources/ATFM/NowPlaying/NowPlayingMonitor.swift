import AppKit
import Observation

struct NowPlayingTrack: Equatable {
    var title: String
    var artist: String
    var album: String
    var duration: Double
    var elapsed: Double
    var rate: Double
    var timestamp: Date?
    var isPlaying: Bool
    var pid: pid_t
    var sourceBundleID: String?
    var sourceName: String?
    var hasArtwork: Bool

    static let browserBundleIDs: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.canary", "com.apple.Safari", "com.apple.SafariTechnologyPreview",
        "org.mozilla.firefox", "com.microsoft.edgemac", "company.thebrowser.Browser", "com.brave.Browser",
        "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "org.chromium.Chromium",
    ]

    var isSpotifyApp: Bool { sourceBundleID == "com.spotify.client" }
    var isBrowser: Bool {
        guard let id = sourceBundleID else { return false }
        return Self.browserBundleIDs.contains(id) || id.lowercased().contains("chrome") || id.lowercased().contains("browser")
    }

    /// Elapsed seconds extrapolated from the last MediaRemote timestamp.
    func currentElapsed(at now: Date) -> Double {
        guard isPlaying, let timestamp else { return elapsed }
        let value = elapsed + now.timeIntervalSince(timestamp) * max(rate, 0)
        return duration > 0 ? min(duration, value) : value
    }
}

/// Streams Now Playing state from the perl-hosted MediaRemote bridge and sends transport commands back.
@MainActor
@Observable
final class NowPlayingMonitor {
    private(set) var track: NowPlayingTrack?
    private(set) var artwork: NSImage?
    private(set) var isBridgeRunning = false
    private(set) var lastError: String?
    /// Ticks once a second so progress bars can animate without new bridge messages.
    private(set) var now = Date()

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var stdin: FileHandle?
    @ObservationIgnored private var buffer = Data()
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var startedAt: Date?
    @ObservationIgnored private var restartAttempts = 0
    @ObservationIgnored private var stopping = false

    func start() {
        guard process == nil else { return }
        stopping = false
        let env = ProcessInfo.processInfo.environment
        // A test run on scratch data has no business with what is really playing: without a made-up track it gets none.
        let sample = env["ATFM_DEBUG_NOWPLAYING_SAMPLE"] ?? (env["ATFM_DEBUG_DATA_DIR"] != nil ? "none" : nil)
        if sample == "none" {
            // measurements of something else: no track at all, whatever is really playing (and no bridge process)
        } else if let sample, sample == "1" || sample == "paused" {
            injectSample(playing: sample == "1")      // screenshots: a made-up track instead of whatever is really playing
        } else {
            launchBridge()
        }
        updateTicker()
    }

    /// Views that draw the progress line / synced lyrics register here; the half-second clock only
    /// ticks while at least one of them is on screen (a hidden mini player used to re-render twice a second).
    @ObservationIgnored private var clockUsers: Set<String> = []

    func setClock(_ needed: Bool, for user: String) {
        if needed { clockUsers.insert(user) } else { clockUsers.remove(user) }
        updateTicker()
    }

    private func updateTicker() {
        if clockUsers.isEmpty || stopping {
            ticker?.invalidate()
            ticker = nil
        } else if ticker == nil {
            now = Date()
            let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.now = Date() }
            }
            RunLoop.main.add(t, forMode: .common)
            ticker = t
        }
    }

    func stop() {
        stopping = true
        ticker?.invalidate()
        ticker = nil
        if let process, process.isRunning {
            try? stdin?.close()
            process.terminate()
        }
        process = nil
        isBridgeRunning = false
    }

    // MARK: Commands

    func send(_ command: String) {
        guard let stdin, let data = (command + "\n").data(using: .utf8) else { return }
        try? stdin.write(contentsOf: data)
    }

    func togglePlayPause() { send("toggle") }
    func next() { send("next") }
    func previous() { send("prev") }
    func seek(to seconds: Double) { send("seek \(Int(seconds))") }

    // MARK: Bridge process

    static var bridgeResources: (script: URL, dylib: URL)? {
        guard let resources = Bundle.main.resourceURL else { return nil }
        let script = resources.appendingPathComponent("mediaremote.pl")
        let dylib = resources.appendingPathComponent("ATFMMediaRemote.dylib")
        guard FileManager.default.fileExists(atPath: script.path), FileManager.default.fileExists(atPath: dylib.path) else { return nil }
        return (script, dylib)
    }

    private func launchBridge() {
        guard let resources = Self.bridgeResources else {
            lastError = "브리지 파일(mediaremote.pl / ATFMMediaRemote.dylib)을 찾지 못했어요"
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = [resources.script.path, resources.dylib.path]
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.consume(data) }
            }
        }
        process.terminationHandler = { [weak self] finished in
            output.fileHandleForReading.readabilityHandler = nil
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.bridgeExited(status: finished.terminationStatus) }
            }
        }
        do {
            try process.run()
            self.process = process
            stdin = input.fileHandleForWriting
            startedAt = Date()
            isBridgeRunning = true
            lastError = nil
        } catch {
            lastError = "브리지를 시작하지 못했어요: \(error.localizedDescription)"
        }
    }

    private func bridgeExited(status: Int32) {
        isBridgeRunning = false
        process = nil
        stdin = nil
        track = nil
        artwork = nil
        guard !stopping else { return }
        // Always come back: the bridge can die when the player app quits mid-update (browser closed…).
        // Backoff 2 · 4 · 8 · 15 · 30 s, reset after a healthy half minute, never give up.
        if let startedAt, Date().timeIntervalSince(startedAt) > 30 { restartAttempts = 0 }
        restartAttempts += 1
        let delays: [Double] = [2, 4, 8, 15, 30]
        let delay = delays[min(restartAttempts - 1, delays.count - 1)]
        lastError = restartAttempts >= 3 ? "브리지가 종료돼서 \(Int(delay))초 뒤 다시 시작해요 (\(restartAttempts)회, status \(status))" : nil
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.stopping, self.process == nil else { return }
                self.launchBridge()
            }
        }
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            guard !line.isEmpty,
                  let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            handle(object)
        }
    }

    /// Debug (ATFM_DEBUG_COVER_SWAP): the made-up track gets another cover, as when the next song starts.
    func debugSwapSampleCover() {
        guard ProcessInfo.processInfo.environment["ATFM_DEBUG_NOWPLAYING_SAMPLE"] != nil else { return }
        artwork = NSImage(size: NSSize(width: 300, height: 300), flipped: false) { rect in
            NSColor(srgbRed: 0.05, green: 0.22, blue: 0.16, alpha: 1).setFill()
            rect.fill()
            NSColor(srgbRed: 0.20, green: 0.80, blue: 0.45, alpha: 1).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 50, dy: 50)).fill()
            return true
        }
    }

    /// Debug (ATFM_DEBUG_NOTCH_TITLE "next<seconds>"): the made-up track gives way to another made-up song — first
    /// the title, and the cover a moment later, the way a real change arrives in pieces.
    func debugNextSampleTrack(coverAfter: TimeInterval = 0.3) {
        guard ProcessInfo.processInfo.environment["ATFM_DEBUG_NOWPLAYING_SAMPLE"] != nil, var next = track else { return }
        next.title = "Paper Lanterns (Live at the Harbor)"
        next.artist = "The Quiet Arcade"
        next.album = "Harbor Sessions"
        next.elapsed = 0
        next.timestamp = Date()
        next.isPlaying = true
        next.rate = 1
        track = next
        DispatchQueue.main.asyncAfter(deadline: .now() + coverAfter) { [weak self] in
            MainActor.assumeIsolated { self?.debugSwapSampleCover() }
        }
    }

    /// Fake track + generated artwork for README screenshots (ATFM_DEBUG_NOWPLAYING_SAMPLE=1, or "paused").
    private func injectSample(playing: Bool) {
        let asBrowser = ProcessInfo.processInfo.environment["ATFM_DEBUG_PLAYLIST_SAMPLE"] == "1"
        let bundleID = asBrowser ? "com.google.Chrome" : "com.spotify.client"
        let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
        track = NowPlayingTrack(title: asBrowser ? "🎧 겨울 감성 팝송 플레이리스트" : "Midnight Drive",
                                artist: asBrowser ? "ATFM Playlist" : "Neon Skyline", album: asBrowser ? "" : "City Lights",
                                duration: asBrowser ? 1560 : 214, elapsed: 73, rate: playing ? 1 : 0, timestamp: Date(), isPlaying: playing,
                                pid: app?.processIdentifier ?? 0,
                                sourceBundleID: app?.bundleIdentifier ?? bundleID,
                                sourceName: app?.localizedName ?? (asBrowser ? "Google Chrome" : "Spotify"), hasArtwork: true)
        let size = NSSize(width: 300, height: 300)
        artwork = NSImage(size: size, flipped: false) { rect in
            let gradient = NSGradient(colors: [NSColor(srgbRed: 0.16, green: 0.20, blue: 0.55, alpha: 1),
                                               NSColor(srgbRed: 0.85, green: 0.35, blue: 0.55, alpha: 1),
                                               NSColor(srgbRed: 0.98, green: 0.70, blue: 0.35, alpha: 1)])
            gradient?.draw(in: rect, angle: 60)
            NSColor.white.withAlphaComponent(0.85).setFill()
            NSBezierPath(ovalIn: NSRect(x: 190, y: 40, width: 70, height: 70)).fill()
            NSColor.white.withAlphaComponent(0.25).setFill()
            NSBezierPath(rect: NSRect(x: 0, y: 0, width: rect.width, height: 90)).fill()
            return true
        }
        isBridgeRunning = true
        now = Date()
    }

    private func handle(_ object: [String: Any]) {
        if let error = object["error"] as? String {
            lastError = error
            return
        }
        if object["empty"] as? Bool == true {
            track = nil
            artwork = nil
            return
        }
        let pid = pid_t((object["pid"] as? Int) ?? 0)
        let app = pid > 0 ? NSRunningApplication(processIdentifier: pid) : nil
        let timestamp = (object["timestamp"] as? Double).map { Date(timeIntervalSince1970: $0) }
        let title = object["title"] as? String ?? ""
        let artist = object["artist"] as? String ?? ""
        guard !title.isEmpty || !artist.isEmpty else {
            track = nil
            artwork = nil
            return
        }
        let updated = NowPlayingTrack(
            title: title,
            artist: artist,
            album: object["album"] as? String ?? "",
            duration: object["duration"] as? Double ?? 0,
            elapsed: object["elapsed"] as? Double ?? 0,
            rate: object["rate"] as? Double ?? 0,
            timestamp: timestamp,
            isPlaying: object["playing"] as? Bool ?? false,
            pid: pid,
            sourceBundleID: app?.bundleIdentifier,
            sourceName: app?.localizedName,
            hasArtwork: object["hasArtwork"] as? Bool ?? false
        )
        if let base64 = object["artwork"] as? String, let data = Data(base64Encoded: base64), let image = NSImage(data: data) {
            artwork = image
        } else if updated.hasArtwork == false {
            artwork = nil
        }
        if updated != track { track = updated }
        now = Date()
    }
}
