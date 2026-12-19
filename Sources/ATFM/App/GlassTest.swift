import AppKit
import SwiftUI

/// ATFM_DEBUG_GLASS_TEST=<png> (with ATFM_DEBUG_GLASS=1): the only way to look at Liquid Glass without looking at
/// the screen. For about a second a made-up backdrop (a white band, stripes with a few words, a black band)
/// sits in the bottom left corner with samples of the glass on it; a picture is taken of those two windows and
/// of nothing else, and both go away. Neither window takes the mouse or the keyboard.
@MainActor
enum GlassTest {
    private static let size = NSSize(width: 1040, height: 320)
    private static var windows: [NSWindow] = []

    static func run(to path: String, done: @escaping () -> Void) {
        guard let screen = NSScreen.main else { return done() }
        // The backdrop reaches well past the glass on every side, so that nothing the glass bends or blurs
        // into view can come from the real screen.
        let margin: CGFloat = 70
        let frame = NSRect(x: screen.visibleFrame.minX + 16 + margin, y: screen.visibleFrame.minY + 16 + margin, width: size.width, height: size.height)

        func panel(opaque: Bool, level: NSWindow.Level) -> NSPanel {
            let panel = NSPanel(contentRect: opaque ? frame.insetBy(dx: -margin, dy: -margin) : frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            panel.isOpaque = opaque
            panel.backgroundColor = opaque ? .white : .clear
            panel.hasShadow = false
            panel.ignoresMouseEvents = true
            panel.level = level
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            return panel
        }
        let backdrop = panel(opaque: true, level: .floating)
        backdrop.contentView = BackdropPattern(frame: NSRect(origin: .zero, size: backdrop.frame.size))
        let glass = panel(opaque: false, level: NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1))
        // Left: surfaces as ATFM makes them (their window is told to keep its glass). Right: the same glass in a
        // window left alone — what every floating panel looked like while another app was in front.
        let wide = NSSize(width: size.width - 150, height: size.height)
        glass.setFrame(NSRect(origin: frame.origin, size: wide), display: false)
        let hosting = NSHostingView(rootView: Samples())
        hosting.sizingOptions = []
        hosting.frame = NSRect(origin: .zero, size: wide)
        glass.contentView = hosting
        let forced = panel(opaque: false, level: glass.level)
        forced.setFrame(NSRect(x: frame.minX + wide.width, y: frame.minY, width: 150, height: size.height), display: false)
        let second = NSHostingView(rootView: Untouched())
        second.sizingOptions = []
        second.frame = NSRect(origin: .zero, size: NSSize(width: 150, height: size.height))
        forced.contentView = second
        windows = [backdrop, glass, forced]
        backdrop.orderFrontRegardless()
        glass.orderFrontRegardless()
        forced.orderFrontRegardless()
        NSLog("ATFM glass test: app active=%d, question=%@", NSApp.isActive ? 1 : 0, GlassActive.questions.joined(separator: ","))

        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            MainActor.assumeIsolated {
                write([forced, glass, backdrop], to: path)
                for window in windows { window.orderOut(nil) }
                windows = []
                done()
            }
        }
    }

    /// A picture of one of ATFM's own windows as it really looks on glass: the made-up backdrop goes right
    /// behind it (and well past its edges) for about a second, and only those two windows are drawn.
    static func picture(of window: NSWindow, to path: String, done: (() -> Void)? = nil) {
        let margin: CGFloat = 70
        let backdrop = NSPanel(contentRect: window.frame.insetBy(dx: -margin, dy: -margin), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        backdrop.isOpaque = true
        backdrop.backgroundColor = .white
        backdrop.hasShadow = false
        backdrop.ignoresMouseEvents = true
        backdrop.level = window.level
        backdrop.hidesOnDeactivate = false
        backdrop.isReleasedWhenClosed = false
        backdrop.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        backdrop.contentView = BackdropPattern(frame: NSRect(origin: .zero, size: backdrop.frame.size))
        backdrop.order(.below, relativeTo: window.windowNumber)
        windows.append(backdrop)
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
            MainActor.assumeIsolated {
                write([window, backdrop], to: path)
                backdrop.orderOut(nil)
                windows.removeAll { $0 === backdrop }
                done?()
            }
        }
    }

    /// ATFM_SNAPSHOT_GLASS_ALL=<폴더>: one such picture of every ATFM window that is on a display right now
    /// (the mini player, a HUD, the phone cards …), one after the other. The log names kinds and sizes only.
    static func pictureAll(to folder: String, done: @escaping () -> Void) {
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let screens = NSScreen.screens.map(\.frame)
        var queue = NSApp.windows.filter { window in
            window.isVisible && window.frame.width > 8 && window.frame.height > 8 && window.alphaValue > 0.5
                && !windows.contains { $0 === window }
                && !String(describing: type(of: window)).contains("StatusBar")
                && screens.contains { $0.intersects(window.frame) }
        }
        queue.sort { $0.level.rawValue > $1.level.rawValue }        // a HUD is gone soonest
        var index = 0
        func next() {
            guard !queue.isEmpty else { return done() }
            let window = queue.removeFirst()
            index += 1
            NSLog("ATFM glass test: window %d — %@ %dx%d", index, String(describing: type(of: window)), Int(window.frame.width), Int(window.frame.height))
            picture(of: window, to: "\(folder)/\(index).png") { next() }
        }
        next()
    }

    /// Draws these windows (front to back) and nothing else into a picture.
    private static func write(_ stack: [NSWindow], to path: String) {
        let ids = stack.map { CGWindowID($0.windowNumber) }
        let slots = UnsafeMutablePointer<UnsafeRawPointer?>.allocate(capacity: ids.count)
        defer { slots.deallocate() }
        for (index, id) in ids.enumerated() { slots[index] = UnsafeRawPointer(bitPattern: UInt(id)) }
        if let list = CFArrayCreate(kCFAllocatorDefault, slots, ids.count, nil),
           let image = CGImage(windowListFromArrayScreenBounds: .null, windowArray: list, imageOption: [.boundsIgnoreFraming, .bestResolution]) {
            let rep = NSBitmapImageRep(cgImage: image)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            NSLog("ATFM glass test: picture %dx%d", image.width, image.height)
        } else {
            NSLog("ATFM glass test: no picture")
        }
    }

    /// Nothing from the user's screen: bands and words drawn here.
    private final class BackdropPattern: NSView {
        override func draw(_ dirtyRect: NSRect) {
            let third = bounds.height / 3
            NSColor.white.setFill()
            NSRect(x: 0, y: third * 2, width: bounds.width, height: third).fill()
            NSColor.black.setFill()
            NSRect(x: 0, y: 0, width: bounds.width, height: third).fill()
            let colors: [NSColor] = [.systemRed, .systemYellow, .systemGreen, .systemTeal, .systemBlue, .systemPurple, .systemPink, .systemOrange]
            let stripe: CGFloat = 20
            var x: CGFloat = 0, index = 0
            while x < bounds.width {
                colors[index % colors.count].setFill()
                NSRect(x: x, y: third, width: stripe, height: third).fill()
                x += stripe
                index += 1
            }
            let words = "배경 글자 Backdrop 0123456789 — 유리 뒤에서 어떻게 보이는지   " as NSString
            for (row, color) in [(NSColor.black, 2), (NSColor.white, 1), (NSColor.white, 0)].map({ ($0.1, $0.0) }) {
                for line in 0..<3 {
                    let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: color]
                    let text = String(repeating: words as String, count: 3) as NSString
                    text.draw(at: NSPoint(x: 6 - CGFloat(line) * 30, y: CGFloat(row) * third + 14 + CGFloat(line) * 30), withAttributes: attributes)
                }
            }
        }
    }

    /// What the levels of 설정 → "유리 재질" look like, dark and light, plus two candidates.
    private struct Samples: View {
        var body: some View {
            HStack(spacing: 6) {
                if #available(macOS 26.0, *) {
                    ForEach([true, false], id: \.self) { dark in
                        ForEach(GlassLevel.allCases.filter { $0 != .off }) { level in
                            let amount = GlassSettings.veilAmount(level, dark: dark, contrast: false)
                            Tile(name: "\(level.title) \(Int(amount * 100))", amount: amount, frosts: level != .clear, dark: dark)
                        }
                    }
                    ForEach(GlassTest.extras, id: \.self) { extra in
                        Tile(name: "\(extra.frosts ? "흐림" : "clear") \(Int(extra.amount * 100))", amount: extra.amount, frosts: extra.frosts, dark: extra.dark)
                    }
                } else {
                    Text("macOS 26 이전: 유리 없음")
                }
            }
            .padding(6)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private struct Untouched: View {
        var body: some View {
            if #available(macOS 26.0, *) {
                Tile(name: "그대로 둔 창", amount: GlassSettings.veilAmount(.normal, dark: true, contrast: false), frosts: false, dark: true, kept: false).padding(6)
            }
        }
    }

    struct Extra: Hashable {
        var amount: Double, frosts: Bool, dark: Bool
    }

    /// ATFM_DEBUG_GLASS_EXTRA="c62d,f30d,c60l": more tiles to compare (c clear / f frosted, veil percent, d dark / l light).
    static let extras: [Extra] = (ProcessInfo.processInfo.environment["ATFM_DEBUG_GLASS_EXTRA"] ?? "").split(separator: ",").compactMap { word in
        guard word.count >= 3, let amount = Double(word.dropFirst().dropLast()) else { return nil }
        return Extra(amount: amount / 100, frosts: word.first == "f", dark: word.last == "d")
    }

    @available(macOS 26.0, *)
    private struct Tile: View {
        var name: String
        var amount: Double
        var frosts: Bool
        var dark: Bool
        var kept = true

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
            VStack(spacing: 0) {
                ForEach(0..<3, id: \.self) { _ in
                    VStack(spacing: 3) {
                        Text(name).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.primary)
                        Text("가나다 Abc 123").font(.system(size: 11)).foregroundStyle(.primary)
                        Text("흐린 글자").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                let fill = shape.fill((dark ? Color.black : Color.white).opacity(amount)).glassEffect(frosts ? .regular : .clear, in: shape)
                if kept { fill.background(GlassKeeper()) } else { fill }
            }
            .environment(\.colorScheme, dark ? .dark : .light)
        }
    }

    private struct AppKitGlass: NSViewRepresentable {
        func makeNSView(context: Context) -> NSView {
            if #available(macOS 26.0, *) {
                let view = NSGlassEffectView()
                view.style = .clear
                view.cornerRadius = 16
                return view
            }
            return NSView()
        }

        func updateNSView(_ view: NSView, context: Context) {}
    }
}

