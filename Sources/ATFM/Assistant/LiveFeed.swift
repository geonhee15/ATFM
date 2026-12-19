import AVFAudio
import CoreMedia
import ScreenCaptureKit
import VideoToolbox

/// One frame of the feed: what it looks like in grey cells, and the picture itself for whoever asks.
struct FeedFrame: @unchecked Sendable {
    var print: FeedPrint
    var at: Date
    var width: Int
    var height: Int
    /// The display in global points, from the top left (what mouse events use).
    var bounds: CGRect
    /// The whole picture. Made when asked for: most frames are only ever looked at as their print.
    var image: @Sendable () -> CGImage?
}

extension FeedPrint {
    /// Straight from a BGRA frame: sixteen points a cell, no drawing.
    init?(buffer: CVPixelBuffer) {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer), stride = CVPixelBufferGetBytesPerRow(buffer)
        guard let base = CVPixelBufferGetBaseAddress(buffer), width >= Self.columns * 4, height >= Self.rows * 4 else { return nil }
        let pixels = base.assumingMemoryBound(to: UInt8.self)
        let taps = 4, across = Self.columns * taps, down = Self.rows * taps
        var cells = [UInt8](repeating: 0, count: Self.columns * Self.rows)
        for row in 0..<Self.rows {
            for column in 0..<Self.columns {
                var sum = 0
                for a in 0..<taps {
                    let y = min(height - 1, ((row * taps + a) * 2 + 1) * height / (down * 2))
                    let line = pixels + y * stride
                    for b in 0..<taps {
                        let x = min(width - 1, ((column * taps + b) * 2 + 1) * width / (across * 2))
                        let pixel = line + x * 4
                        sum += Int(pixel[2]) * 77 + Int(pixel[1]) * 150 + Int(pixel[0]) * 29
                    }
                }
                cells[row * Self.columns + column] = UInt8(min(255, (sum / (taps * taps)) >> 8))       // a shift binds tighter than a division
            }
        }
        self.init(cells: cells)
    }
}

/// The screen and what is playing, without a break, through ScreenCaptureKit. The system only hands over a frame
/// when the screen changed, so a screen that stands still costs nothing. ATFM's own windows and sound are not
/// in it, nor are the windows and the sound of the apps the user left out.
///
/// Nothing here is kept: frames and sound go to whoever listens (`onFrame`, `onAudio`) and are gone.
final class LiveFeed: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    struct Setup: Equatable {
        var hidden: Set<String>
        /// The width frames are scaled to.
        var width: CGFloat = 1440
        var framesPerSecond = 2
        /// Off: only the sound is wanted; frames are as small and rare as they can be and are thrown away.
        var video = true
        var audio = true
    }

    /// The rate sound arrives at, one channel: what both the classifier and the transcriber work in.
    static let sampleRate = 16_000

    /// Set before `start`, never after.
    var onFrame: (@Sendable (FeedFrame) -> Void)?
    var onAudio: (@Sendable (AVAudioPCMBuffer) -> Void)?
    /// The stream ended by itself. `byUser`: stopped from the system's screen-sharing menu.
    var onStop: (@Sendable (_ byUser: Bool) -> Void)?

    private let videoQueue = DispatchQueue(label: "com.geonhee.atfm.feed.video", qos: .utility)
    private let audioQueue = DispatchQueue(label: "com.geonhee.atfm.feed.audio", qos: .utility)
    private let lock = NSLock()
    private var stream: SCStream?
    private var setup = Setup(hidden: [])
    private var gated = false
    private var bounds = CGRect.zero
    private var display: CGDirectDisplayID = 0

    private struct Held: @unchecked Sendable { let buffer: CVPixelBuffer }

    var displayID: CGDirectDisplayID { lock.withLock { display } }
    var isRunning: Bool { lock.withLock { stream != nil } }

    /// While on, frames and sound are dropped the moment they arrive.
    func setGate(_ on: Bool) { lock.withLock { gated = on } }

    /// The display the pointer is on.
    static func displayUnderPointer() -> CGDirectDisplayID {
        let pointer = CGEvent(source: nil)?.location ?? .zero
        var found: CGDirectDisplayID = 0, count: UInt32 = 0
        return CGGetDisplaysWithPoint(pointer, 1, &found, &count) == .success && count > 0 ? found : CGMainDisplayID()
    }

    private static func parts(_ setup: Setup) async throws -> (SCContentFilter, SCStreamConfiguration, CGDirectDisplayID, CGRect) {
        let content: SCShareableContent
        do { content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) } catch { throw ScreenEyeError.notAllowed }
        let wanted = displayUnderPointer()
        guard let display = content.displays.first(where: { $0.displayID == wanted }) ?? content.displays.first else { throw ScreenEyeError.noDisplay }
        let me = ProcessInfo.processInfo.processIdentifier
        let out = setup.hidden.union(ScreenEye.alwaysHidden)
        let filter = SCContentFilter(display: display, excludingApplications: content.applications.filter { $0.processID == me || out.contains($0.bundleIdentifier) },
                                     exceptingWindows: [])
        let bounds = CGDisplayBounds(display.displayID)
        let configuration = SCStreamConfiguration()
        if setup.video {
            let scale = CGFloat(filter.pointPixelScale)
            let size = ScreenEye.fit(CGSize(width: bounds.width * scale, height: bounds.height * scale), width: setup.width)
            configuration.width = size.width
            configuration.height = size.height
            configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, setup.framesPerSecond)))
        } else {
            configuration.width = FeedPrint.columns * 4
            configuration.height = FeedPrint.rows * 4
            configuration.minimumFrameInterval = CMTime(value: 5, timescale: 1)
        }
        configuration.scalesToFit = true
        configuration.showsCursor = true
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.queueDepth = 6                // one frame is held on to as "the latest" for as long as the screen stands still
        configuration.capturesAudio = setup.audio
        configuration.excludesCurrentProcessAudio = true
        configuration.sampleRate = sampleRate
        configuration.channelCount = 1
        return (filter, configuration, display.displayID, bounds)
    }

    /// Throws `ScreenEyeError.notAllowed` when Screen Recording is not allowed.
    func start(_ setup: Setup) async throws {
        await stop()
        let (filter, configuration, display, bounds) = try await Self.parts(setup)
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: videoQueue)
            if setup.audio { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue) }
            try await stream.startCapture()
        } catch {
            throw ScreenEyeError.failed
        }
        lock.withLock {
            self.stream = stream
            self.setup = setup
            self.display = display
            self.bounds = bounds
        }
    }

    /// The apps to leave out changed, one of them was opened, or the pointer went to another display.
    func refilter(hidden: Set<String>) async {
        let (stream, old) = lock.withLock { (self.stream, self.setup) }
        guard let stream else { return }
        var setup = old
        setup.hidden = hidden
        guard let (filter, configuration, display, bounds) = try? await Self.parts(setup) else { return }
        try? await stream.updateContentFilter(filter)
        if display != displayID { try? await stream.updateConfiguration(configuration) }
        lock.withLock {
            self.setup = setup
            self.display = display
            self.bounds = bounds
        }
    }

    func stop() async {
        let stream = lock.withLock { () -> SCStream? in
            let stream = self.stream
            self.stream = nil
            return stream
        }
        guard let stream else { return }
        try? await stream.stopCapture()
    }

    // MARK: From the system

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        let (gated, setup, bounds) = lock.withLock { (self.gated, self.setup, self.bounds) }
        guard sample.isValid, !gated else { return }
        switch type {
        case .screen:
            guard setup.video, let onFrame,
                  let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
                  let raw = attachments.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
                  let buffer = sample.imageBuffer, let print = FeedPrint(buffer: buffer) else { return }
            let held = Held(buffer: buffer)
            onFrame(FeedFrame(print: print, at: Date(), width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer), bounds: bounds) {
                var image: CGImage?
                VTCreateCGImageFromCVPixelBuffer(held.buffer, options: nil, imageOut: &image)
                return image
            })
        case .audio:
            guard let onAudio, let buffer = Self.sound(sample) else { return }
            onAudio(buffer)
        default:
            break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let mine = lock.withLock { () -> Bool in
            guard self.stream === stream else { return false }
            self.stream = nil
            return true
        }
        guard mine else { return }
        onStop?((error as NSError).code == SCStreamError.Code.userStopped.rawValue)
    }

    /// The sound of a sample as a buffer the audio frameworks take.
    static func sound(_ sample: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let description = sample.formatDescription, var layout = description.audioStreamBasicDescription,
              let format = AVAudioFormat(streamDescription: &layout) else { return nil }
        let frames = AVAudioFrameCount(sample.numSamples)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList) == noErr else { return nil }
        return buffer
    }
}
