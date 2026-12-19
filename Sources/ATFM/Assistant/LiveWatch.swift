import AppKit
import Observation

/// What is shown to Claude at one moment: a few pictures, each with a line that says what it is.
struct FeedClip {
    struct Part {
        var label: String
        var jpeg: Data
        var width: Int
        var height: Int

        /// What a picture of this size costs to send: one token for every 28 × 28 pixels.
        var tokens: Int { ((width + 27) / 28) * ((height + 27) / 28) }
    }

    var parts: [Part] = []
    var shape = FeedMind.Shape.same

    /// A line before every picture, as the API's guide asks for when there are several.
    var blocks: [[String: Any]] {
        parts.flatMap { [["type": "text", "text": $0.label] as [String: Any], ScreenPicture.imageBlock($0.jpeg, "image/jpeg")] }
    }

    var tokens: Int { parts.reduce(0) { $0 + $1.tokens } }
}

/// The live side of watching: the feed that never stops, the thing that decides what of it is worth showing
/// (`FeedMind`), the ear, and the making of the pictures that go to Claude. `AssistantCenter` decides when.
@MainActor
@Observable
final class LiveWatch {
    /// The width of the small picture of the whole screen.
    nonisolated static let smallWidth = 720
    nonisolated static let quality = 0.72
    /// The transcriber is left alone on made-up data: a test must not be what makes the system ask for anything.
    private static let canWrite = !AssistantCenter.scratch

    // For the tab. Set only when they change: the feed must not redraw the tab twice a second.
    private(set) var isRunning = false
    /// "말소리 · 음악", nil while it is quiet.
    private(set) var hearingNow: String?
    private(set) var lastWords: [EarTimeline.Line] = []
    private(set) var speech = SpeechState.off
    /// Why the ear is not listening right now.
    private(set) var earPaused: String?

    @ObservationIgnored var mind = FeedMind()
    @ObservationIgnored private(set) var timeline = EarTimeline()
    @ObservationIgnored private(set) var latest: FeedFrame?
    @ObservationIgnored private(set) var frameCount = 0
    /// A frame arrived.
    @ObservationIgnored var onFrame: (() -> Void)?
    /// The feed ended by itself. `byUser`: from the system's screen-sharing menu.
    @ObservationIgnored var onStop: ((_ byUser: Bool) -> Void)?

    @ObservationIgnored private let feed = LiveFeed()
    @ObservationIgnored private let ear = AssistantEar()
    @ObservationIgnored private var thumbs: [Int: FeedClip.Part] = [:]
    @ObservationIgnored private var gated = false
    @ObservationIgnored private var listening = false
    @ObservationIgnored private var writes = false
    @ObservationIgnored private var language = EarLanguage.standard
    @ObservationIgnored private var run = 0

    init() {
        feed.onFrame = { [weak self] frame in DispatchQueue.main.async { MainActor.assumeIsolated { self?.took(frame) } } }
        feed.onAudio = { [ear] buffer in ear.take(buffer) }
        feed.onStop = { [weak self] byUser in DispatchQueue.main.async { MainActor.assumeIsolated { self?.ended(byUser) } } }
        ear.onEvent = { [weak self] event in DispatchQueue.main.async { MainActor.assumeIsolated { self?.heard(event) } } }
    }

    var displayID: CGDirectDisplayID { feed.displayID }

    // MARK: On and off

    /// Starts the feed. Throws `ScreenEyeError.notAllowed` without the Screen Recording permission. Runs on made-up
    /// data never start a real one: their frames and sounds are put in by hand (`took`, `heard`).
    func start(hidden: Set<String>, video: Bool, listens: Bool, writes: Bool, language: EarLanguage) async throws {
        run += 1
        let mine = run
        listening = listens
        self.writes = writes
        self.language = language
        ear.configure(writes: listens && writes && Self.canWrite, language: language, hidden: hidden)
        if !AssistantCenter.scratch {
            try await feed.start(LiveFeed.Setup(hidden: hidden, video: video, audio: listens))
            guard mine == run else { return await feed.stop() }
            feed.setGate(gated)
        }
        isRunning = true
    }

    func stop() {
        run += 1
        guard isRunning || feed.isRunning else { return }
        isRunning = false
        Task { [feed] in await feed.stop() }
        ear.reset()
        forget()
        timeline.clear()
        publishHearing(at: Date())
        if speech != .off { speech = .off }
        if earPaused != nil { earPaused = nil }
    }

    private func ended(_ byUser: Bool) {
        guard isRunning else { return }
        isRunning = false
        ear.reset()
        forget()
        onStop?(byUser)
    }

    private func forget() {
        latest = nil
        thumbs = [:]
    }

    /// While on, nothing is taken in: a password is being typed, a private window is up, an app that is not to
    /// be looked at is in front. What was seen just before is dropped too.
    func setGate(_ on: Bool, at now: Date = Date()) {
        guard on != gated else { return }
        gated = on
        feed.setGate(on)
        if on {
            forget()
            mind.blank(at: now)
        }
    }

    /// The apps to leave out changed, one of them was just opened, or the pointer went to another display.
    /// Nothing is taken in until the new filter is in place.
    func refilter(hidden: Set<String>) {
        ear.configure(writes: listening && writes && Self.canWrite, language: language, hidden: hidden)
        guard isRunning, !AssistantCenter.scratch else { return }
        feed.setGate(true)
        Task { [feed] in
            await feed.refilter(hidden: hidden)
            feed.setGate(self.gated)
        }
    }

    func setEar(writes: Bool, language: EarLanguage, hidden: Set<String>) {
        self.writes = writes
        self.language = language
        ear.configure(writes: listening && writes && Self.canWrite, language: language, hidden: hidden)
    }

    /// For pictures of the tab on made-up data.
    func debugSpeech(_ state: SpeechState, paused: String? = nil) {
        guard AssistantCenter.scratch else { return }
        speech = state
        earPaused = paused
    }

    func installLanguage() { ear.installLanguage() }

    // MARK: Frames

    func took(_ frame: FeedFrame) {
        guard !gated, isRunning else { return }
        frameCount += 1
        latest = frame
        if let id = mind.saw(frame.print, at: frame.at) {
            let at = frame.at
            Task.detached(priority: .utility) { [weak self] in
                guard let image = frame.image(), let part = Self.small(image, label: "그사이 지나간 화면 · \(EarTimeline.second(at))") else { return }
                await self?.keep(part, id)
            }
        }
        onFrame?()
    }

    private func keep(_ part: FeedClip.Part, _ id: Int) {
        guard mind.kept.contains(where: { $0.id == id }) else { return }
        thumbs[id] = part
        let alive = Set(mind.kept.map(\.id))
        thumbs = thumbs.filter { alive.contains($0.key) }
    }

    /// What a plan is made of, taken at the moment it was made: by the time the pictures are drawn the feed has moved on.
    struct Shot: @unchecked Sendable {
        var frame: FeedFrame?
        var earlier: [FeedClip.Part]
        var shape: FeedMind.Shape
    }

    func shot(_ plan: FeedMind.Plan) -> Shot {
        Shot(frame: latest, earlier: plan.earlier.compactMap { thumbs[$0] }, shape: plan.shape)
    }

    /// The pictures of a shot.
    nonisolated static func clip(_ shot: Shot) async -> FeedClip {
        guard let frame = shot.frame else { return FeedClip() }
        let made = await Task.detached(priority: .userInitiated) { render(frame, shape: shot.shape) }.value
        return FeedClip(parts: shot.earlier + made, shape: shot.shape)
    }

    /// A whole sharp picture of a frame: what a conversation starts from when Claude speaks up.
    nonisolated static func picture(of frame: FeedFrame) async -> ScreenPicture? {
        await Task.detached(priority: .userInitiated) { () -> ScreenPicture? in
            guard let image = frame.image(), let jpeg = ScreenEye.encode(image, quality: quality) else { return nil }
            return ScreenPicture(jpeg: jpeg, width: image.width, height: image.height, bounds: frame.bounds, print: ScreenEye.print(of: image))
        }.value
    }

    nonisolated static func render(_ frame: FeedFrame, shape: FeedMind.Shape) -> [FeedClip.Part] {
        guard let image = frame.image() else { return [] }
        let time = EarTimeline.second(frame.at)
        switch shape {
        case .full:
            guard let jpeg = ScreenEye.encode(image, quality: quality) else { return [] }
            return [FeedClip.Part(label: "전체 화면 · \(time)", jpeg: jpeg, width: image.width, height: image.height)]
        case .same:
            return small(image, label: "전체 화면 (작게, 지난번에 본 그대로) · \(time)").map { [$0] } ?? []
        case .patch(let box):
            let rect = CGRect(x: box.minX * Double(image.width), y: box.minY * Double(image.height), width: box.width * Double(image.width), height: box.height * Double(image.height)).integral
                .intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
            guard let whole = small(image, label: "전체 화면 (작게) · \(time)"), let cut = image.cropping(to: rect), let jpeg = ScreenEye.encode(cut, quality: quality) else {
                return render(frame, shape: .full)
            }
            func percent(_ value: Double) -> Int { Int((value * 100).rounded()) }
            let place = "가로 \(percent(box.minX))~\(percent(box.maxX))%, 세로 \(percent(box.minY))~\(percent(box.maxY))% 자리"
            return [whole, FeedClip.Part(label: "바뀐 부분 · 화면의 \(place)", jpeg: jpeg, width: cut.width, height: cut.height)]
        }
    }

    nonisolated static func small(_ image: CGImage, label: String) -> FeedClip.Part? {
        let width = min(smallWidth, image.width), height = max(1, image.height * width / max(1, image.width))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let made = context.makeImage(), let jpeg = ScreenEye.encode(made, quality: 0.6) else { return nil }
        return FeedClip.Part(label: label, jpeg: jpeg, width: width, height: height)
    }

    // MARK: Sound

    func heard(_ event: AssistantEar.Event, at now: Date = Date()) {
        guard isRunning else { return }
        switch event {
        case .kinds(let kinds): timeline.heard(kinds: kinds, at: now)
        case .said(let text): timeline.said(text, at: now)
        case .speech(let state): if state != speech { speech = state }
        case .paused(let reason): if reason != earPaused { earPaused = reason }
        }
        publishHearing(at: now)
    }

    /// The headline goes quiet by itself a few seconds after the last sound.
    func publishHearing(at now: Date) {
        let headline = timeline.headline(at: now)
        if headline != hearingNow { hearingNow = headline }
        let words = Array(timeline.lines.suffix(2))
        if words != lastWords { lastWords = words }
    }

    /// What was heard in the last seconds, for Claude. Nil when nothing was.
    func report(seconds: TimeInterval, now: Date = Date(), limit: Int = 1200) -> String? {
        timeline.report(since: now.addingTimeInterval(-seconds), now: now, limit: limit)
    }
}

/// Made-up screens for runs on scratch data: a dark editor ("code"), a light page ("web"), each with as many
/// lines as asked for, and "error" — the editor with a red banner. `code:3` and `code:4` differ by one line.
enum FeedSample {
    static func frame(_ name: String, at now: Date = Date()) -> FeedFrame? {
        guard let image = image(name) else { return nil }
        return FeedFrame(print: FeedPrint(image: image), at: now, width: image.width, height: image.height, bounds: CGRect(x: 0, y: 0, width: 1512, height: 982)) { image }
    }

    static func image(_ name: String, width: Int = 1440, height: Int = 936) -> CGImage? {
        let parts = name.split(separator: ":").map(String.init), kind = parts.first ?? "code", count = parts.count > 1 ? Int(parts[1]) ?? 6 : 6
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let full = CGRect(x: 0, y: 0, width: width, height: height)
        // Drawn from the top: flip once.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        func fill(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ rect: CGRect) {
            context.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1))
            context.fill(rect)
        }
        let light = kind == "web"
        if light { fill(0.97, 0.97, 0.95, full) } else { fill(0.12, 0.13, 0.16, full) }
        fill(light ? 0.86 : 0.2, light ? 0.86 : 0.21, light ? 0.84 : 0.25, CGRect(x: 0, y: 0, width: width, height: 44))                    // the menu bar and a toolbar
        if light { fill(0.2, 0.4, 0.85, CGRect(x: 120, y: 90, width: 520, height: 34)) }
        for row in 0..<max(0, count) {
            let y = CGFloat(light ? 170 : 110) + CGFloat(row) * 30
            guard y < CGFloat(height) - 40 else { break }
            let shade: CGFloat = light ? 0.25 : 0.72
            fill(shade, shade + 0.03, shade + 0.08, CGRect(x: light ? 120 : 70, y: y, width: CGFloat(260 + (row * 137) % 560), height: 12))
        }
        if kind == "error" { fill(0.86, 0.26, 0.24, CGRect(x: 70, y: CGFloat(height) - 150, width: CGFloat(width) * 0.55, height: 56)) }
        return context.makeImage()
    }
}
