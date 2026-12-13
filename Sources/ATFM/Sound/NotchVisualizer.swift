import AppKit
import CoreAudio
import Observation

/// "노치 비주얼라이저": while sound is playing, a visualizer in the chosen colour moves around the camera
/// housing at the top of the display. It shares the mini player's audio tap (`AudioLevelMonitor`).
///
/// What runs when:
/// - switched off, no notch, or the display asleep → nothing at all (no timer, no listener, no window);
/// - on, nothing playing → one slow timer and one listener that notice when an app starts playing;
/// - on, an app is playing but silent → the tap, and five looks a second at the spectrum;
/// - on, sound → the tap and one redraw of a 270 × 75 pt view per frame.
@MainActor
@Observable
final class NotchVisualizer {
    enum Style: String, CaseIterable, Identifiable {
        case bars, wave
        var id: String { rawValue }
        var title: String { self == .bars ? "막대" : "물결" }
    }

    private(set) var isEnabled: Bool
    private(set) var style: Style
    private(set) var color: RGBA
    private(set) var rainbow: Bool
    private(set) var size: Double                    // 0.6 … 1.6
    private(set) var showsInFullScreen: Bool
    /// A display with a notch is connected.
    private(set) var hasNotch = false
    /// An app is playing, so the tap is running for the visualizer.
    private(set) var isListening = false
    /// Sound has actually arrived through the tap.
    private(set) var heardSound = false
    /// Listening for a while and not one sample came: macOS is not handing the audio over (permission).
    private(set) var starved = false
    private(set) var isPreviewing = false

    @ObservationIgnored let audio: AudioLevelMonitor
    @ObservationIgnored private var window: NotchOverlayWindow?
    @ObservationIgnored private var overlay: NotchOverlayView?
    @ObservationIgnored private var geometry: NotchGeometry?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var displayAsleep = false
    @ObservationIgnored private var policyTimer: Timer?
    @ObservationIgnored private var idleTimer: Timer?
    @ObservationIgnored private var listeningSince: Date?
    @ObservationIgnored private var spectrum = [Float](repeating: 0, count: BandAnalyzer.spectrumCount)
    @ObservationIgnored private var previewTime: CFTimeInterval = 0
    @ObservationIgnored private var watching = false
    @ObservationIgnored private var defaultListener: AudioObjectPropertyListenerBlock?
    @ObservationIgnored private var runningListener: AudioObjectPropertyListenerBlock?
    @ObservationIgnored private var watchedDevice = AudioObjectID(kAudioObjectUnknown)
    @ObservationIgnored private let debugLog = ProcessInfo.processInfo.environment["ATFM_DEBUG_NOTCH_PREVIEW"] != nil
    @ObservationIgnored private var debugFrames = 0
    @ObservationIgnored private var debugStart: TimeInterval = 0
    @ObservationIgnored private var debugCPU: Double = 0

    private static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    }

    static let previewLength: CFTimeInterval = 4
    static let sizeRange: ClosedRange<Double> = 0.6...1.6

    static let swatches: [(name: String, color: RGBA)] = [
        ("하늘", RGBA(r: 0.30, g: 0.72, b: 1.00)), ("파랑", RGBA(r: 0.24, g: 0.49, b: 0.95)), ("보라", RGBA(r: 0.66, g: 0.45, b: 0.98)),
        ("분홍", RGBA(r: 1.00, g: 0.42, b: 0.70)), ("빨강", RGBA(r: 1.00, g: 0.30, b: 0.28)), ("주황", RGBA(r: 1.00, g: 0.62, b: 0.20)),
        ("노랑", RGBA(r: 1.00, g: 0.86, b: 0.25)), ("초록", RGBA(r: 0.30, g: 0.88, b: 0.50)), ("흰색", RGBA(r: 1.00, g: 1.00, b: 1.00)),
    ]

    private enum Key {
        static let enabled = "notchVisualizerEnabled"
        static let style = "notchVisualizerStyle"
        static let color = "notchVisualizerColor"
        static let rainbow = "notchVisualizerRainbow"
        static let size = "notchVisualizerSize"
        static let fullScreen = "notchVisualizerFullScreen"
    }

    init(audio: AudioLevelMonitor) {
        self.audio = audio
        let defaults = UserDefaults.standard
        isEnabled = defaults.bool(forKey: Key.enabled)
        style = Style(rawValue: defaults.string(forKey: Key.style) ?? "") ?? .bars
        if let stored = defaults.array(forKey: Key.color) as? [Double], stored.count == 3 {
            color = RGBA(r: min(1, max(0, stored[0])), g: min(1, max(0, stored[1])), b: min(1, max(0, stored[2])))
        } else {
            color = Self.swatches[0].color
        }
        rainbow = defaults.bool(forKey: Key.rainbow)
        let storedSize = defaults.object(forKey: Key.size) as? Double ?? 1
        size = min(Self.sizeRange.upperBound, max(Self.sizeRange.lowerBound, storedSize))
        showsInFullScreen = defaults.bool(forKey: Key.fullScreen)
        hasNotch = NotchGeometry.current() != nil
        // ATFM_DEBUG_NOTCH=on|off: the card as it looks switched on (debug runs never start the tap).
        if let debug = ProcessInfo.processInfo.environment["ATFM_DEBUG_NOTCH"] {
            isEnabled = debug != "off"
            if debug == "rainbow" { rainbow = true }
            if debug == "wave" { style = .wave }
        }
    }

    // MARK: Settings

    func setEnabled(_ on: Bool) {
        guard on != isEnabled else { return }
        isEnabled = on
        store(on, Key.enabled)
        sync()
    }

    func setStyle(_ value: Style) {
        style = value
        store(value.rawValue, Key.style)
        applyLook()
    }

    func setColor(_ value: RGBA) {
        color = RGBA(r: value.r, g: value.g, b: value.b)
        rainbow = false
        store([color.r, color.g, color.b], Key.color)
        store(false, Key.rainbow)
        applyLook()
    }

    func setRainbow() {
        rainbow = true
        store(true, Key.rainbow)
        applyLook()
    }

    func setSize(_ value: Double) {
        size = min(Self.sizeRange.upperBound, max(Self.sizeRange.lowerBound, value))
        store(size, Key.size)
        applyLook()
    }

    func setShowsInFullScreen(_ on: Bool) {
        showsInFullScreen = on
        store(on, Key.fullScreen)
        window?.setFullScreen(on)
    }

    private func store(_ value: Any, _ key: String) {
        guard !SoundPanel.simulated else { return }
        UserDefaults.standard.set(value, forKey: key)
    }

    // MARK: Life cycle

    /// Called once at launch. Nothing happens here unless the visualizer is switched on.
    func start() {
        guard !started else { return }
        started = true
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync() }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        workspace.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.displayAsleep = true; self?.sync() }
        }
        workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.displayAsleep = false; self?.sync() }
        }
        sync()
    }

    /// Quitting.
    func shutdown() {
        endPreview()
        setListening(false)
        stopWatching()
        policyTimer?.invalidate()
        policyTimer = nil
        window?.orderOut(nil)
    }

    /// Brings everything in line with the switch, the displays and whether the screen is on.
    private func sync() {
        let found = NotchGeometry.current()
        if hasNotch != (found != nil) { hasNotch = found != nil }
        geometry = found?.geometry
        let active = started && isEnabled && found != nil && !displayAsleep && !SoundPanel.simulated
        if active {
            startWatching()
            evaluate()
        } else {
            stopWatching()
            policyTimer?.invalidate()
            policyTimer = nil
            setListening(false)
        }
        if window != nil { place() }
    }

    // MARK: When to listen

    /// Is any other app playing? The tap is only worth running while one is.
    private func evaluate() {
        guard started, isEnabled, geometry != nil, !displayAsleep, !SoundPanel.simulated else { return }
        setListening(AudioProcesses.someoneElseIsPlaying())
        schedulePolicy()
    }

    /// A slow look at the list of playing apps: the way to notice that everything stopped, and the fallback
    /// for a start the device listener did not report.
    private func schedulePolicy() {
        let interval: TimeInterval = isListening ? 3 : 5
        if let timer = policyTimer, timer.isValid, timer.timeInterval == interval { return }
        policyTimer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.evaluate() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        policyTimer = timer
    }

    private func setListening(_ on: Bool) {
        guard on != isListening else { return }
        isListening = on
        audio.setWanted(on, for: AudioLevelMonitor.notchClient)
        if on {
            listeningSince = Date()
            if heardSound { heardSound = false }
            if starved { starved = false }
            showOverlay()
            if overlay?.isAnimating != true { watchForSound() }
        } else {
            listeningSince = nil
            if starved { starved = false }
            idleTimer?.invalidate()
            idleTimer = nil
            if !isPreviewing {
                overlay?.stop()
                overlay?.clear()
                window?.orderOut(nil)
            }
        }
    }

    /// The tap is running but nothing moves: look at the spectrum five times a second until something does.
    private func watchForSound() {
        guard idleTimer == nil else { return }
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.idleLook() }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        idleTimer = timer
    }

    private func idleLook() {
        guard isListening else { return }
        note(heard: audio.readSpectrum(into: &spectrum))
        if (spectrum.max() ?? 0) > BandAnalyzer.silenceLevel + 0.03 {
            idleTimer?.invalidate()
            idleTimer = nil
            overlay?.start()
        }
    }

    private func note(heard: Bool) {
        if heard {
            if !heardSound { heardSound = true }
            if starved { starved = false }
        } else if !starved, let since = listeningSince, Date().timeIntervalSince(since) > 4 {
            starved = true
        }
    }

    // MARK: Core Audio notifications

    private func startWatching() {
        guard !watching else { return }
        watching = true
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.outputDeviceChanged() } }
        }
        if AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, block) == noErr {
            defaultListener = block
        }
        watchDevice()
    }

    /// "Somebody started (or stopped) using the output device" arrives at once; the slow timer would take seconds.
    private func watchDevice() {
        unwatchDevice()
        guard let output = AudioProcesses.defaultOutputDevice() else { return }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.evaluate() }
                // The device reports running a moment before the app that started it is listed as playing.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { MainActor.assumeIsolated { self?.evaluate() } }
            }
        }
        if AudioObjectAddPropertyListenerBlock(output.id, &address, DispatchQueue.main, block) == noErr {
            runningListener = block
            watchedDevice = output.id
        }
    }

    private func unwatchDevice() {
        guard let block = runningListener, watchedDevice != kAudioObjectUnknown else { return }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectRemovePropertyListenerBlock(watchedDevice, &address, DispatchQueue.main, block)
        runningListener = nil
        watchedDevice = kAudioObjectUnknown
    }

    private func stopWatching() {
        guard watching else { return }
        watching = false
        unwatchDevice()
        if let block = defaultListener {
            var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                     mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, block)
            defaultListener = nil
        }
    }

    private func outputDeviceChanged() {
        guard watching else { return }
        watchDevice()
        audio.restartIfRunning()       // the tap was tied to the old device
        evaluate()
    }

    // MARK: Overlay

    private func showOverlay() {
        guard geometry != nil else { return }
        if window == nil {
            let window = NotchOverlayWindow()
            let view = NotchOverlayView(frame: .zero)
            view.spectrum = { [weak self] dt in self?.frame(dt) ?? [] }
            view.settled = { [weak self] in self?.rested() }
            window.contentView = view
            window.setFullScreen(showsInFullScreen)
            self.window = window
            overlay = view
        }
        place()
        window?.orderFrontRegardless()
    }

    /// The window frame and the drawing follow the notch (a display was added, removed or rescaled).
    private func place() {
        guard let geometry, let window, let overlay else { window?.orderOut(nil); return }
        let margin = NotchOverlayView.margin
        let frame = NSRect(x: geometry.rect.minX - margin, y: geometry.rect.minY - margin,
                           width: geometry.rect.width + margin * 2, height: geometry.rect.height + margin)
        if window.frame != frame { window.setFrame(frame, display: false) }
        overlay.frame = NSRect(origin: .zero, size: frame.size)
        applyLook()
    }

    private func applyLook() {
        guard let geometry, let overlay else { return }
        overlay.configure(geometry: geometry, origin: CGPoint(x: NotchOverlayView.margin, y: NotchOverlayView.margin),
                          look: style == .bars ? .bars : .wave,
                          color: CGColor(srgbRed: color.r, green: color.g, blue: color.b, alpha: 1),
                          rainbow: rainbow, scale: size)
    }

    /// What the view shows on this frame.
    private func frame(_ dt: CFTimeInterval) -> [Float] {
        if debugLog { debugFrames += 1 }
        if isPreviewing {
            previewTime += dt
            if previewTime >= Self.previewLength { endPreview() }
            return Self.demoSpectrum(at: previewTime)
        }
        guard isListening else { return [] }
        note(heard: audio.readSpectrum(into: &spectrum))
        return spectrum
    }

    /// The bars are back inside the notch: stop redrawing, and wait for the next sound the cheap way.
    private func rested() {
        guard !isPreviewing else { return }
        overlay?.stop()
        if debugFrames > 0 {
            NSLog("ATFM notch: rested after %d frames in %.2f s · process CPU %.0f ms · listening %d", debugFrames,
                  ProcessInfo.processInfo.systemUptime - debugStart, (Self.cpuSeconds() - debugCPU) * 1000, isListening ? 1 : 0)
            debugFrames = 0
            // The same length of time with nothing drawn, for comparison.
            let idleCPU = Self.cpuSeconds()
            DispatchQueue.main.asyncAfter(deadline: .now() + 4.6) {
                NSLog("ATFM notch: idle 4.60 s afterwards · process CPU %.0f ms", (Self.cpuSeconds() - idleCPU) * 1000)
            }
        }
        if isListening {
            watchForSound()
        } else {
            window?.orderOut(nil)
        }
    }

    // MARK: Preview

    /// Four seconds of made-up music, so that colour, shape and size can be judged without playing anything.
    func preview() {
        guard geometry != nil || NotchGeometry.current() != nil else { return }
        if geometry == nil { geometry = NotchGeometry.current()?.geometry }
        previewTime = 0
        if debugLog { debugStart = ProcessInfo.processInfo.systemUptime; debugCPU = Self.cpuSeconds() }
        if !isPreviewing { isPreviewing = true }
        idleTimer?.invalidate()
        idleTimer = nil
        showOverlay()
        overlay?.start()
    }

    private func endPreview() {
        guard isPreviewing else { return }
        isPreviewing = false          // the view keeps running until the bars have sunk back (`rested`)
    }

    /// Debug (ATFM_DEBUG_NOTCH_PREVIEW=<file.png>): the live overlay view as it is drawn right now, and where its window is.
    func debugCapture(to path: String) {
        guard let overlay, let window else { NSLog("ATFM notch: no overlay to capture"); return }
        NSLog("ATFM notch: window %@ level %d visible %d · animating %d · frames so far %d", NSStringFromRect(window.frame), window.level.rawValue,
              window.isVisible ? 1 : 0, overlay.isAnimating ? 1 : 0, debugFrames)
        guard let rep = overlay.bitmapImageRepForCachingDisplay(in: overlay.bounds) else { return }
        overlay.cacheDisplay(in: overlay.bounds, to: rep)
        if let data = rep.representation(using: .png, properties: [:]) { try? data.write(to: URL(fileURLWithPath: path)) }
    }

    /// A beat in the bass, a slower swell in the middle and a shimmer on top; fades out at the end.
    /// In the analyzer's units: about −8 dBFS at the loudest, 30 dB less at the quietest.
    static func demoSpectrum(at time: CFTimeInterval) -> [Float] {
        let count = BandAnalyzer.spectrumCount
        let fade = Float(min(1, max(0, (previewLength - time) / 0.5)))
        let beat = Float(pow(max(0, sin(time * .pi * 2 * 1.9)), 6))
        return (0..<count).map { band in
            let x = Float(band) / Float(count - 1)
            let bass = beat * max(0, 1 - x * 2.6)
            let middle = Float(0.5 + 0.5 * sin(time * 2.6 + Double(band) * 0.55)) * max(0, 1 - abs(x - 0.5) * 2.2) * 0.75
            let shimmer = Float(0.5 + 0.5 * sin(time * 9.5 + Double(band) * 1.9)) * max(0, x - 0.45) * 0.9
            let shape = min(1, max(0, 0.1 + bass * 0.9 + middle * 0.7 + shimmer))
            return (0.46 + 0.42 * shape) * fade
        }
    }
}
