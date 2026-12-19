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

    var block: [String: Any] { Self.imageBlock(jpeg, "image/jpeg") }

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

    static var pretendIdle: TimeInterval = environment["ATFM_DEBUG_ASSISTANT_IDLE"].flatMap(Double.init) ?? 2
    static var pretendScene: ScreenScene?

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

    /// A picture of the display the mouse is on.
    static func look(width: CGFloat, hiding hidden: Set<String>) async throws -> ScreenPicture {
        if scratch { return try sample(width: width) }
        guard isAllowed else { throw ScreenEyeError.notAllowed }
        let content: SCShareableContent
        do { content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true) } catch { throw ScreenEyeError.notAllowed }
        let mouse = CGEvent(source: nil)?.location ?? .zero
        guard let display = content.displays.first(where: { CGDisplayBounds($0.displayID).contains(mouse) }) ?? content.displays.first else { throw ScreenEyeError.noDisplay }
        let me = ProcessInfo.processInfo.processIdentifier
        let out = hidden.union(alwaysHidden)
        let filter = SCContentFilter(display: display, excludingApplications: content.applications.filter { $0.processID == me || out.contains($0.bundleIdentifier) },
                                     exceptingWindows: [])
        let bounds = CGDisplayBounds(display.displayID)
        let scale = CGFloat(filter.pointPixelScale)
        let size = fit(CGSize(width: bounds.width * scale, height: bounds.height * scale), width: width)
        let configuration = SCStreamConfiguration()
        configuration.width = size.width
        configuration.height = size.height
        configuration.scalesToFit = true
        configuration.showsCursor = true
        let image: CGImage
        do { image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) } catch { throw ScreenEyeError.failed }
        return try picture(image, bounds: bounds)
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
    private static func sample(width: CGFloat) throws -> ScreenPicture {
        if environment["ATFM_DEBUG_ASSISTANT_SCREEN"] == "denied" { throw ScreenEyeError.notAllowed }
        let bounds = CGRect(x: 0, y: 0, width: 1512, height: 982)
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
