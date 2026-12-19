import AppKit
import SwiftUI
import Observation

/// 설정 → "유리 재질": how see-through ATFM's floating surfaces are on macOS 26.
enum GlassLevel: String, CaseIterable, Identifiable {
    case clear, normal, strong, off

    var id: String { rawValue }

    var title: String {
        switch self {
        case .clear: return "맑게"
        case .normal: return "보통"
        case .strong: return "진하게"
        case .off: return "끄기"
        }
    }
}

/// Whether ATFM's surfaces are Liquid Glass right now, which kind, and how much of a veil keeps their text readable.
///
/// "보통" and "진하게" are the frosted kind (`.regular`): what is behind comes through as soft colour, never as
/// sharp detail, so a page of text or a bright picture behind a card does not fight with what is written on
/// it. "맑게" is the clear kind (`.clear`), which shows what is behind almost unchanged. On either, a layer of
/// the surface's own tone (dark in dark mode, light in light mode) lies between the glass and the content.
/// "투명도 줄이기" turns the glass off altogether (the material from before macOS 26 comes back, which the
/// system then draws solid), and "대비 증가" thickens the veil.
@MainActor
@Observable
final class GlassSettings {
    static let shared = GlassSettings()
    static let key = "glassLevel"
    static let lookKey = "glassLook"
    static let isAvailable: Bool = {
        if #available(macOS 26.0, *) { return true }
        return false
    }()

    var level: GlassLevel {
        didSet {
            guard level != oldValue else { return }
            UserDefaults.standard.set(level.rawValue, forKey: Self.key)
            tell()
        }
    }
    private(set) var reducesTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    private(set) var increasesContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    /// Pictures drawn without the window server (the offscreen snapshots, runs on made-up data) cannot show
    /// glass, so they get the old material; ATFM_DEBUG_GLASS=1 asks for the glass anyway.
    @ObservationIgnored private let flat: Bool
    @ObservationIgnored private var listeners: [() -> Void] = []

    private init() {
        let env = ProcessInfo.processInfo.environment
        // The levels changed what they mean (4.47.50: "보통" became the frosted kind, and every veil thicker). A
        // level picked among the old looks is not a choice among the new ones, so it starts again from "보통" —
        // once, and never from a run on made-up data.
        if env["ATFM_DEBUG_DATA_DIR"] == nil, UserDefaults.standard.integer(forKey: Self.lookKey) < 2 {
            UserDefaults.standard.set(2, forKey: Self.lookKey)
            UserDefaults.standard.removeObject(forKey: Self.key)
        }
        level = GlassLevel(rawValue: UserDefaults.standard.string(forKey: Self.key) ?? "") ?? .normal
        if let forced = env["ATFM_DEBUG_GLASS"] {
            flat = forced == "0"
            if let wanted = GlassLevel(rawValue: forced) { level = wanted }
        } else {
            flat = env["ATFM_SNAPSHOT_OFFSCREEN"] == "1" || env["ATFM_DEBUG_DATA_DIR"] != nil
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.reducesTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
                self.increasesContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
                self.tell()
            }
        }
    }

    var isGlass: Bool { Self.isAvailable && level != .off && !reducesTransparency && !flat }

    /// Everything but "맑게" is the frosted kind of Liquid Glass.
    var frosts: Bool { level != .clear || increasesContrast }

    /// How much of the veil covers the glass: enough that small text stays readable on the opposite tone
    /// behind it (white text over a white page, black text over a dark picture). Clear glass needs the most:
    /// nothing else stands between the text and what is behind.
    func veilAmount(dark: Bool) -> Double { Self.veilAmount(level, dark: dark, contrast: increasesContrast) }

    nonisolated static func veilAmount(_ level: GlassLevel, dark: Bool, contrast: Bool) -> Double {
        let amount: Double
        switch level {
        case .clear: amount = dark ? 0.58 : 0.60
        case .normal, .off: amount = dark ? 0.30 : 0.34
        case .strong: amount = dark ? 0.56 : 0.60
        }
        return min(0.86, amount + (contrast ? 0.22 : 0))
    }

    func veil(dark: Bool) -> Color {
        (dark ? Color.black : Color.white).opacity(veilAmount(dark: dark))
    }

    /// For the AppKit containers, which do not take part in SwiftUI's observation.
    func onChange(_ run: @escaping () -> Void) { listeners.append(run) }
    private func tell() { for run in listeners { run() } }
}

// MARK: - SwiftUI

private struct OnGlassKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True inside a surface that is Liquid Glass right now: cards there get a backing of their own.
    var onGlass: Bool {
        get { self[OnGlassKey.self] }
        set { self[OnGlassKey.self] = newValue }
    }
}

/// Liquid Glass in a shape, with the veil on it; nothing on systems without it.
struct GlassFill<S: Shape>: View {
    var shape: S
    /// Extra tone for one surface (a theme's tint), drawn with the veil.
    var tint: Color?
    @State private var settings = GlassSettings.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if #available(macOS 26.0, *) {
            ZStack {
                shape.fill(settings.veil(dark: scheme == .dark))
                if let tint { shape.fill(tint) }
            }
            .glassEffect(settings.frosts ? .regular : .clear, in: shape)
            .background(GlassKeeper())
        }
    }
}

/// Liquid Glass is only glass in a window that looks active; in any other it turns into a flat fog. For a
/// menu bar app that is nearly always: its bubble, mini player, HUD and cards float over whichever app is in
/// front. The glass asks its window whether it looks active — the windows ATFM puts glass in answer yes.
///
/// The questions are methods AppKit does not document. If a later macOS drops them, nothing here does
/// anything and the glass is foggy in the background again, as before.
@MainActor
enum GlassActive {
    private static var flag = 0
    private static var installed = false
    /// ATFM_DEBUG_GLASS_QUESTION picks other ones for the test rig ("none": leave the windows alone).
    /// All five are needed together, and the window has to know before its glass first appears (or be nudged
    /// to ask again, which `keep` does): each one alone, or told late without the nudge, left the glass foggy.
    static let questions = ["_hasActiveAppearance", "hasKeyAppearance", "_hasKeyAppearance", "hasMainAppearance", "_hasMainAppearance"]

    /// From now on this window's glass stays glass, whichever app is in front.
    static func keep(_ window: NSWindow) {
        guard GlassSettings.isAvailable, !questions.isEmpty else { return }
        install()
        guard objc_getAssociatedObject(window, &flag) == nil else { return }
        objc_setAssociatedObject(window, &flag, true, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        // What already stands in the window decided before this was known: have it ask again, the way AppKit
        // does when a window becomes or stops being the key one.
        let frame = window.contentView?.superview ?? window.contentView
        let again = NSSelectorFromString("_windowChangedKeyState")
        if let frame, frame.responds(to: again) { frame.perform(again) }
        window.contentView?.needsDisplay = true
    }

    private static func install() {
        guard !installed else { return }
        installed = true
        typealias Answer = @convention(c) (AnyObject, Selector) -> Bool
        for question in questions {
            let selector = NSSelectorFromString(question)
            guard let method = class_getInstanceMethod(NSWindow.self, selector),
                  String(cString: method_getTypeEncoding(method) ?? UnsafePointer(strdup(""))).hasPrefix("B") else { continue }
            let original = method_getImplementation(method)
            let answer: @convention(block) (AnyObject) -> Bool = { window in
                if objc_getAssociatedObject(window, &flag) != nil { return true }
                return unsafeBitCast(original, to: Answer.self)(window, selector)
            }
            method_setImplementation(method, imp_implementationWithBlock(answer))
        }
    }
}

/// Sits behind a glass surface and tells `GlassActive` which window it ended up in.
struct GlassKeeper: NSViewRepresentable {
    final class Spot: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { GlassActive.keep(window) }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Spot { Spot() }
    func updateNSView(_ view: Spot, context: Context) {}
}

/// The popover material with round corners, as on every macOS before 26 (it follows its frame while that animates).
struct CardMaterial: NSViewRepresentable {
    var radius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        view.maskImage = Self.mask(radius)
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}

    private static func mask(_ radius: CGFloat) -> NSImage {
        let side = radius * 2 + 2
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

/// What a floating card stands on: Liquid Glass on macOS 26, the popover material before that (and
/// with "투명도 줄이기", or with the glass turned off in 설정). `wash` is the layer of window colour some
/// cards had over the material; on glass the veil takes its place.
struct CardGlass: View {
    var radius: CGFloat
    var wash: Double = 0
    @State private var settings = GlassSettings.shared

    var body: some View {
        if settings.isGlass {
            GlassFill(shape: RoundedRectangle(cornerRadius: radius, style: .continuous))
        } else {
            ZStack {
                CardMaterial(radius: radius)
                if wash > 0 {
                    RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color(nsColor: .windowBackgroundColor).opacity(wash))
                }
            }
        }
    }
}

/// A card's drop shadow. On glass it is cut out under the card itself, so that it cannot darken what shows
/// through; on the old material it is the plain shadow the card always had.
struct CardShadow: ViewModifier {
    var radius: CGFloat
    var color: Color
    var blur: CGFloat
    var y: CGFloat
    @State private var settings = GlassSettings.shared

    func body(content: Content) -> some View {
        if settings.isGlass {
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
            content.background {
                shape.fill(.black)
                    .shadow(color: color, radius: blur, y: y)
                    .mask {
                        Rectangle().padding(-(blur * 2 + abs(y) + 8))
                            .overlay(shape.blendMode(.destinationOut))
                            .compositingGroup()
                    }
                    .allowsHitTesting(false)
            }
        } else {
            content.shadow(color: color, radius: blur, y: y)
        }
    }
}

/// Marks everything inside as standing on glass (or not), following the setting as it changes.
struct OnGlass: ViewModifier {
    @State private var settings = GlassSettings.shared

    func body(content: Content) -> some View {
        content.environment(\.onGlass, settings.isGlass)
    }
}

extension View {
    func onGlassSurface() -> some View { modifier(OnGlass()) }
}

// MARK: - AppKit

/// The speech bubble's outline as a SwiftUI shape (the same path the AppKit side masks and strokes with).
struct BubbleOutline: Shape {
    var arrowX: CGFloat

    func path(in rect: CGRect) -> Path {
        // AppKit's path has its origin at the bottom left; SwiftUI draws from the top left.
        var flip = CGAffineTransform(translationX: 0, y: rect.minY + rect.maxY).scaledBy(x: 1, y: -1)
        let outline = BubbleShape.path(in: rect, arrowX: arrowX).cgPath
        return Path(outline.copy(using: &flip) ?? outline)
    }
}

/// The glass for a surface that AppKit lays out (the bubble, the mini player, the HUD): a hosting view
/// that fills its parent and draws `GlassFill` in the surface's outline. It never takes the mouse.
@MainActor
final class GlassLayerView: NSView {
    enum Outline: Equatable {
        case rounded(CGFloat)
        case bubble(arrowX: CGFloat)
    }

    @Observable
    final class Model {
        var outline: Outline
        var tint: NSColor?
        init(outline: Outline) { self.outline = outline }
    }

    private struct Body: View {
        var model: Model

        var body: some View {
            let tint = model.tint.map { Color(nsColor: $0) }
            switch model.outline {
            case .rounded(let radius):
                GlassFill(shape: RoundedRectangle(cornerRadius: radius, style: .continuous), tint: tint)
            case .bubble(let arrowX):
                GlassFill(shape: BubbleOutline(arrowX: arrowX), tint: tint)
            }
        }
    }

    private let model: Model
    private let hosting: NSHostingView<Body>

    var outline: Outline {
        get { model.outline }
        set { if model.outline != newValue { model.outline = newValue } }
    }
    var tint: NSColor? {
        get { model.tint }
        set { model.tint = newValue }
    }

    init(outline: Outline) {
        model = Model(outline: outline)
        hosting = NSHostingView(rootView: Body(model: model))
        super.init(frame: .zero)
        hosting.sizingOptions = []
        addSubview(hosting)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        hosting.frame = bounds
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
