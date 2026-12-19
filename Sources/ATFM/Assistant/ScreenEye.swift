import AppKit
import Carbon
import ScreenCaptureKit

/// What is in front right now.
struct ScreenScene: Equatable {
    var appName = ""
    var bundleID = ""
    var windowTitle = ""
    /// A private browser window is somewhere on screen, behind the front window perhaps.
    var privateBehind = false

    /// Browsers say so in the title of a private window. Those are not looked at unasked — also when one is only
    /// showing behind another window: a feed that never stops would have it in the picture all the same.
    var isPrivateWindow: Bool { privateBehind || Self.isPrivate(windowTitle) }

    static func isPrivate(_ title: String) -> Bool {
        let title = title.lowercased()
        return ["incognito", "시크릿 모드", "(시크릿)", "private browsing", "개인정보 보호 브라우징", "사생활 보호", "inprivate"].contains { title.contains($0) }
    }
}

/// One picture of a display, already as small as it will be sent.
struct ScreenPicture {
    var jpeg: Data
    var width: Int
    var height: Int
    /// The display in global points, top left origin (what mouse events use).
    var bounds: CGRect
    /// A tiny grey version, to tell whether anything changed.
    var print: [UInt8]
    /// The display it shows (0 for a made-up screen).
    var display: CGDirectDisplayID = 0

    var block: [String: Any] { Self.imageBlock(jpeg, "image/jpeg") }

    /// From a pixel of this picture to the point on the screen it shows (global, top left origin) — whatever the
    /// display's place among the others and however much the picture was shrunk. Nil outside the picture.
    func point(x: Double, y: Double) -> CGPoint? {
        guard width > 0, height > 0, x >= 0, y >= 0, x <= Double(width), y <= Double(height) else { return nil }
        return CGPoint(x: min(bounds.maxX - 1, bounds.minX + x * bounds.width / Double(width)),
                       y: min(bounds.maxY - 1, bounds.minY + y * bounds.height / Double(height)))
    }

    /// And back: where a point of the screen is in this picture.
    func pixel(of point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x - bounds.minX) * CGFloat(width) / max(1, bounds.width), y: (point.y - bounds.minY) * CGFloat(height) / max(1, bounds.height))
    }

    static func imageBlock(_ data: Data, _ type: String) -> [String: Any] {
        ["type": "image", "source": ["type": "base64", "media_type": type, "data": data.base64EncodedString()] as [String: Any]]
    }
}

enum ScreenEyeError: Error {
    /// Screen Recording is not allowed.
    case notAllowed
    case noDisplay
    case failed
}

/// Takes the pictures. ATFM's own windows are never in them, nor are the windows of apps the user left out.
@MainActor
enum ScreenEye {
    /// Password managers: always left out.
    nonisolated static let alwaysHidden: Set<String> = [
        "com.apple.Passwords", "com.apple.keychainaccess", "com.1password.1password", "com.agilebits.onepassword7",
        "com.bitwarden.desktop", "com.dashlane.dashlanephonefinal", "com.lastpass.LastPass", "org.keepassxc.keepassxc",
    ]
    /// Messengers hold other people's words: left out until the user says otherwise.
    static let hiddenAtFirst: [(id: String, name: String)] = [
        ("com.kakao.KakaoTalkMac", "카카오톡"), ("com.apple.MobileSMS", "메시지"), ("com.hnc.Discord", "Discord"),
        ("ru.keepcoder.Telegram", "Telegram"), ("net.whatsapp.WhatsApp", "WhatsApp"), ("jp.naver.line.mac", "LINE"),
    ]

    private static let environment = ProcessInfo.processInfo.environment
    private static let scratch = environment["ATFM_DEBUG_DATA_DIR"] != nil

    static func scene() -> ScreenScene {
        if scratch, let pretendScene { return pretendScene }
        if scratch {            // never the user's real app and window in a debug run
            let parts = (environment["ATFM_DEBUG_ASSISTANT_SCENE"] ?? "Xcode|com.apple.dt.Xcode|NotchTitle.swift — ATFM").split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            return ScreenScene(appName: parts[0], bundleID: parts.count > 1 ? parts[1] : "", windowTitle: parts.count > 2 ? parts[2] : "")
        }
        guard let app = NSWorkspace.shared.frontmostApplication else { return ScreenScene() }
        var scene = ScreenScene(appName: app.localizedName ?? "", bundleID: app.bundleIdentifier ?? "")
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let front = windows.first { ($0[kCGWindowOwnerPID as String] as? pid_t) == app.processIdentifier && ($0[kCGWindowLayer as String] as? Int ?? 0) == 0 }
        scene.windowTitle = String((front?[kCGWindowName as String] as? String ?? "").prefix(160))
        scene.privateBehind = windows.contains { ($0[kCGWindowLayer as String] as? Int ?? 0) == 0 && ScreenScene.isPrivate($0[kCGWindowName as String] as? String ?? "") }
        return scene
    }

    /// Whether Screen Recording is allowed; asking never brings up the system's prompt.
    static var isAllowed: Bool {
        scratch ? environment["ATFM_DEBUG_ASSISTANT_SCREEN"] != "denied" : CGPreflightScreenCaptureAccess() || ScreenTools.canReadOtherWindowNames()
    }

    /// A password field has the keyboard.
    static var isTypingSecret: Bool { !scratch && IsSecureEventInputEnabled() }

    static var pretendIdle: TimeInterval = environment["ATFM_DEBUG_ASSISTANT_IDLE"].flatMap(Double.init) ?? 2 {
        didSet { pretendTouch = Date().addingTimeInterval(-pretendIdle) }
    }
    /// When the made-up hand last touched anything: the moment `pretendIdle` was set, less its value.
    private(set) static var pretendTouch = Date.distantPast
    static var pretendScene: ScreenScene?

    /// When a hand last touched the keyboard, mouse or trackpad.
    static var lastTouch: Date { scratch ? pretendTouch : Date().addingTimeInterval(-idle) }

    /// Seconds since a hand last touched the keyboard, mouse or trackpad.
    static var idle: TimeInterval {
        if scratch { return pretendIdle }
        guard let any = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: any)
    }

    /// The size a picture is sent at: no wider than asked, and within what the models take without shrinking it
    /// themselves (2576 px and 4784 tiles of 28 × 28), so coordinates in an answer match the picture.
    nonisolated static func fit(_ size: CGSize, width limit: CGFloat) -> (width: Int, height: Int) {
        guard size.width > 0, size.height > 0 else { return (1, 1) }
        var width = min(size.width, limit)
        func tiles(_ width: CGFloat) -> CGFloat { (width / 28).rounded(.up) * (width * size.height / size.width / 28).rounded(.up) }
        while width > 28, max(width, width * size.height / size.width) > 2548 || tiles(width) > 4700 { width -= 28 }
        return (max(1, Int(width.rounded())), max(1, Int((width * size.height / size.width).rounded())))
    }

    /// What can be captured, as the system listed it a moment ago: several pictures in one second (waiting for
    /// the screen to come to rest) ask once.
    private static var listed: (at: Date, content: SCShareableContent)?

    /// A picture of one display — the one asked for, or the one the mouse is on — or of one part of it
    /// (`region`, in global points), which then comes as sharp as the display has it.
    static func look(width: CGFloat, hiding hidden: Set<String>, display wanted: CGDirectDisplayID? = nil, region: CGRect? = nil) async throws -> ScreenPicture {
        if scratch { return try sample(width: width, region: region) }
        guard isAllowed else { throw ScreenEyeError.notAllowed }
        let content: SCShareableContent
        if let listed, Date().timeIntervalSince(listed.at) < 1 {
            content = listed.content
        } else {
            do { content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) } catch { throw ScreenEyeError.notAllowed }
            listed = (Date(), content)
        }
        let mouse = CGEvent(source: nil)?.location ?? .zero
        guard let display = content.displays.first(where: { $0.displayID == wanted })
                ?? content.displays.first(where: { CGDisplayBounds($0.displayID).contains(mouse) }) ?? content.displays.first else { throw ScreenEyeError.noDisplay }
        let me = ProcessInfo.processInfo.processIdentifier
        let out = hidden.union(alwaysHidden)
        let filter = SCContentFilter(display: display, excludingApplications: content.applications.filter { $0.processID == me || out.contains($0.bundleIdentifier) },
                                     exceptingWindows: [])
        let bounds = CGDisplayBounds(display.displayID)
        let part = region.map { $0.intersection(bounds) }
        if let part, part.isNull || part.width < 4 || part.height < 4 { throw ScreenEyeError.failed }
        let shown = part ?? bounds
        let scale = CGFloat(filter.pointPixelScale)
        let size = fit(CGSize(width: shown.width * scale, height: shown.height * scale), width: width)
        let configuration = SCStreamConfiguration()
        if let part { configuration.sourceRect = CGRect(x: part.minX - bounds.minX, y: part.minY - bounds.minY, width: part.width, height: part.height) }
        configuration.width = size.width
        configuration.height = size.height
        configuration.scalesToFit = true
        configuration.showsCursor = true
        let image: CGImage
        do { image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) } catch { throw ScreenEyeError.failed }
        var taken = try picture(image, bounds: shown)
        taken.display = display.displayID
        return taken
    }

    /// The share of the picture around one spot that differs clearly, 0…1: 7 × 5 cells of the tiny version,
    /// about a seventh of the screen each way. `x` and `y` are shares of the picture's width and height.
    nonisolated static func difference(_ a: [UInt8], _ b: [UInt8], aroundX x: Double, y: Double) -> Double {
        guard a.count == b.count, a.count == printSize.width * printSize.height else { return 1 }
        let column = min(printSize.width - 1, max(0, Int(x * Double(printSize.width)))), row = min(printSize.height - 1, max(0, Int(y * Double(printSize.height))))
        var cells = 0, changed = 0
        for r in max(0, row - 2)...min(printSize.height - 1, row + 2) {
            for c in max(0, column - 3)...min(printSize.width - 1, column + 3) {
                cells += 1
                if abs(Int(a[r * printSize.width + c]) - Int(b[r * printSize.width + c])) > 24 { changed += 1 }
            }
        }
        return cells == 0 ? 0 : Double(changed) / Double(cells)
    }

    /// Off the main thread: compressing a screenful takes a moment.
    nonisolated static func encode(_ image: CGImage, quality: Double = 0.72) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: quality])
    }

    private static func picture(_ image: CGImage, bounds: CGRect) throws -> ScreenPicture {
        guard let jpeg = encode(image) else { throw ScreenEyeError.failed }
        return ScreenPicture(jpeg: jpeg, width: image.width, height: image.height, bounds: bounds, print: print(of: image))
    }

    // MARK: Has anything changed?

    nonisolated private static let printSize = (width: 48, height: 30)

    nonisolated static func print(of image: CGImage) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: printSize.width * printSize.height)
        pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: printSize.width, height: printSize.height, bitsPerComponent: 8,
                                          bytesPerRow: printSize.width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: printSize.width, height: printSize.height))
        }
        return pixels
    }

    /// The share of the picture that differs noticeably, 0…1. The menu bar (clock, tickers) does not count.
    nonisolated static func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, a.count > printSize.width * 2 else { return 1 }
        let skip = printSize.width * 2
        var changed = 0
        for index in skip..<a.count where abs(Int(a[index]) - Int(b[index])) > 10 { changed += 1 }
        return Double(changed) / Double(a.count - skip)
    }

    // MARK: A made-up screen

    /// Debug runs see ATFM_DEBUG_ASSISTANT_SCREEN=<png>, or a drawn stand-in — never the real screen.
    private static func sample(width: CGFloat, region: CGRect? = nil) throws -> ScreenPicture {
        if environment["ATFM_DEBUG_ASSISTANT_SCREEN"] == "denied" { throw ScreenEyeError.notAllowed }
        let bounds = CGRect(x: 0, y: 0, width: 1512, height: 982)
        if let region {             // a part of the made-up screen: the whole of it at twice the size, cut out
            let part = region.intersection(bounds)
            guard !part.isNull, part.width >= 4, part.height >= 4 else { throw ScreenEyeError.failed }
            let whole = try sample(width: 2548)
            guard let source = NSBitmapImageRep(data: whole.jpeg)?.cgImage else { throw ScreenEyeError.failed }
            let k = CGFloat(whole.width) / bounds.width
            guard let cut = source.cropping(to: CGRect(x: part.minX * k, y: part.minY * k, width: part.width * k, height: part.height * k).integral) else { throw ScreenEyeError.failed }
            return try picture(cut, bounds: part)
        }
        let size = fit(bounds.size, width: width)
        guard let context = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw ScreenEyeError.failed }
        let full = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        if let path = environment["ATFM_DEBUG_ASSISTANT_SCREEN"], let image = NSImage(contentsOfFile: path)?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            context.draw(image, in: full)
        } else {
            context.setFillColor(CGColor(srgbRed: 0.12, green: 0.13, blue: 0.16, alpha: 1))
            context.fill(full)
            context.setFillColor(CGColor(srgbRed: 0.85, green: 0.30, blue: 0.28, alpha: 1))
            context.fill(CGRect(x: 60, y: 80, width: full.width * 0.6, height: 26))
            context.setFillColor(CGColor(srgbRed: 0.6, green: 0.65, blue: 0.75, alpha: 1))
            for row in 0..<14 { context.fill(CGRect(x: 60, y: 160 + CGFloat(row) * 34, width: CGFloat(220 + (row * 97) % 420), height: 10)) }
        }
        guard let image = context.makeImage() else { throw ScreenEyeError.failed }
        return try picture(image, bounds: bounds)
    }
}
