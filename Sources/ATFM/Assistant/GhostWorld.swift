import AppKit

/// Finds the window the assistant's own cursor is to work in.
@MainActor
protocol GhostFinder: AnyObject {
    /// The window on top at a point, from a front-to-back list of what is on screen.
    func target(at point: CGPoint, in windows: [HandsWindow]) -> GhostTarget?
    /// The window an app has in front of its others.
    func target(pid: pid_t) -> GhostTarget?
    /// The window in front of everything.
    func front() -> GhostTarget?
}

@MainActor
final class RealGhostFinder: GhostFinder {
    func target(at point: CGPoint, in windows: [HandsWindow]) -> GhostTarget? {
        // Only an ordinary window: not the menu bar, the Dock or a menu.
        guard let top = HandsWindow.top(at: point, in: windows), top.layer == 0 else { return nil }
        return stamped(AXTarget(pid: top.owner, windowID: CGWindowID(top.id), frame: top.frame))
    }

    func target(pid: pid_t) -> GhostTarget? { stamped(AXTarget.main(of: pid)) }

    func front() -> GhostTarget? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        return target(pid: app.processIdentifier)
    }

    private func stamped(_ target: AXTarget?) -> AXTarget? {
        target?.stamp = TouchWatch.stamp
        return target
    }
}

/// The Mac as the assistant's own cursor meets it: one window of one app, worked in from outside. The pointer
/// stays where the user has it, the keyboard stays theirs, the app is not brought forward — so the user can go
/// on with something else, and nothing they do with their hands ends the work.
///
/// Until the first action it is the real Mac (the model was shown the real screen). The first action picks the
/// window: the one at the spot it points at, or the one of the app that was just opened. From then on the
/// pictures show that window alone, in its place on an otherwise blank screen, so coordinates stay what they were.
///
/// What cannot be done this way (dragging, a click with ⌘ or ⇧ held, a spot the app does not describe to
/// assistive software) is refused in words the model can act on; `useScreen` turns this into the real Mac for
/// the rest of the turn.
@MainActor
final class GhostWorld: HandsWorld {
    let base: HandsWorld
    let finder: GhostFinder
    private(set) var target: GhostTarget?
    /// The real mouse and keyboard were asked for: from then on this is the Mac itself.
    private(set) var usesScreen = false
    private(set) var pointer: CGPoint?
    private var trouble: String?
    private var downAt: (point: CGPoint, at: Date)?
    private var dragged = false
    private var checked: (at: Date, found: GhostObstacle?)?
    /// The user's touches up to here were looked at; `theirs` is the last one that went into the window itself.
    private var weighed = Date.distantPast
    private var theirs = Date.distantPast
    /// Why the hands keep away from an app (by bundle identifier), if they do.
    var refusal: (String) -> String? = { _ in nil }
    /// Where the drawn cursor goes and whether it just pressed; nil when there is nothing to show.
    var onCursor: (@MainActor (CGPoint?, Bool) -> Void)?
    var trace: ((String) -> Void)?

    init(base: HandsWorld, finder: GhostFinder) {
        self.base = base
        self.finder = finder
    }

    /// Whether the own cursor has a window to work in.
    var isBound: Bool { !usesScreen && target != nil }

    // MARK: Choosing the window

    /// The app that was just opened: its front window is where the work goes on. False when it has none yet.
    @discardableResult
    func bind(pid: pid_t) -> Bool {
        guard !usesScreen, let found = finder.target(pid: pid), refusal(found.bundleID) == nil else { return false }
        adopt(found, at: nil)
        return true
    }

    private func bind(for input: HandsInput) {
        let found: GhostTarget?
        switch input {
        case .mouse(_, let at, _, _, _): found = finder.target(at: at, in: base.windows())
        case .scroll: found = finder.target(at: base.mouse, in: base.windows())
        case .key, .text: found = finder.front()
        }
        guard let found else {
            trouble = "전용 커서가 일할 창을 거기서 찾지 못함 (창이 아닌 자리이거나, 그 앱이 밖에서 다루는 것을 받지 않음). 창 안의 자리를 누르거나 open으로 앱을 열고, 그래도 안 되면 use_real_mouse를 부를 것."
            return
        }
        if let why = refusal(found.bundleID) {
            trouble = why
            return
        }
        var at: CGPoint?
        if case .mouse(_, let point, _, _, _) = input { at = point }
        adopt(found, at: at)
    }

    private func adopt(_ found: GhostTarget, at point: CGPoint?) {
        target = found
        checked = nil
        // What the user did before the work came to this window is not a touch of it.
        weighed = base.lastTouch
        theirs = .distantPast
        let frame = found.frame
        pointer = point ?? frame.map { CGPoint(x: $0.midX, y: $0.midY) }
        trace?("ghost: working in one window (\(Int(frame?.width ?? 0)) × \(Int(frame?.height ?? 0)))")
        showCursor(pressed: false)
    }

    /// From here on the real pointer and the real keyboard, as if this were the Mac itself.
    func useScreen() {
        usesScreen = true
        trouble = nil
        onCursor?(nil, false)
        trace?("ghost: the real mouse from here on")
    }

    /// Back to the own cursor (the real mouse could not be had).
    func useWindow() {
        usesScreen = false
        weighed = base.lastTouch
        theirs = .distantPast
        showCursor(pressed: false)
    }

    /// The window the work is in comes to the front, for the real pointer.
    func bringForward() { target?.comeForward() }

    func menu(_ path: [String]) -> String? {
        guard isBound, let target else { return "전용 커서가 일하는 창이 아직 없음. 먼저 open으로 앱을 열거나 그 창 안을 한 번 누를 것" }
        if let why = target.menu(path) { return why }
        return nil
    }

    /// The turn is over: the next one starts from the real screen again.
    func reset() {
        target = nil
        pointer = nil
        usesScreen = false
        trouble = nil
        downAt = nil
        dragged = false
        checked = nil
        onCursor?(nil, false)
    }

    /// The cursor is drawn only where the window it works in is what shows at that spot.
    private func showCursor(pressed: Bool) {
        guard !usesScreen, let pointer, onTarget(pointer) else {
            onCursor?(nil, false)
            return
        }
        onCursor?(pointer, pressed)
    }

    /// The window the work is in is what shows at that spot of the real screen.
    private func onTarget(_ point: CGPoint) -> Bool {
        guard let target, let top = HandsWindow.top(at: point, in: base.windows()) else { return false }
        return top.id == Int(target.windowID)
    }

    // MARK: What the hands ask

    var lastTouch: Date {
        let touch = base.lastTouch
        // With the real mouse every touch counts. Which of them mean "stop" is the hands' to say: they take the
        // real mouse only once the user's own hands are still (`retake`), and count from then.
        if usesScreen { return touch }
        guard let target else { return .distantPast }
        if touch > weighed {
            weighed = touch
            // The user's own key or click in the very window the work is in: that is taking over. Whatever they
            // do anywhere else is theirs to do, and moving the pointer across the window is nothing.
            switch base.touchKind {
            case .key? where target.hasUserFocus: theirs = touch
            case .click? where onTarget(base.mouse): theirs = touch
            default: break
            }
        }
        return theirs
    }
    var touchKind: TouchKind? { base.touchKind }
    var tellsOwnInput: Bool { usesScreen ? base.tellsOwnInput : true }
    func watchTouches(_ on: Bool) { base.watchTouches(on) }
    var isLocked: Bool { base.isLocked }
    var isTypingSecret: Bool { isBound ? target?.isTypingSecret ?? false : base.isTypingSecret }
    var frontApp: String { isBound ? target?.bundleID ?? "" : base.frontApp }
    var mouse: CGPoint { isBound ? pointer ?? base.mouse : base.mouse }
    var displays: [HandsDisplay] { base.displays }

    func windows() -> [HandsWindow] {
        guard isBound, let target else { return base.windows() }
        guard let frame = target.frame else { return [] }
        return [HandsWindow(id: Int(target.windowID), owner: target.pid, frame: frame, layer: 0)]
    }

    func isOwn(_ point: CGPoint) -> Bool { isBound ? false : base.isOwn(point) }

    var obstacle: GhostObstacle? {
        guard isBound, let target else { return nil }
        if let checked, Date().timeIntervalSince(checked.at) < 0.05 { return checked.found }
        let found = target.obstacle()
        checked = (Date(), found)
        showCursor(pressed: false)
        return found
    }

    func takeTrouble() -> String? {
        defer { trouble = nil }
        return trouble
    }

    var pictureNote: String? {
        guard isBound, let target else { return nil }
        return "This picture shows only the window your own cursor works in (\(target.name)); the rest of the screen is left blank on purpose. Coordinates refer to this picture."
    }

    // MARK: Seeing

    func look(display: CGDirectDisplayID?, width: CGFloat, hiding: Set<String>) async throws -> ScreenPicture {
        guard isBound, let target else { return try await base.look(display: display, width: width, hiding: hiding) }
        guard !hiding.contains(target.bundleID) else { throw ScreenEyeError.notAllowed }
        return try await picture(of: target, width: width)
    }

    func zoom(_ region: CGRect, display: CGDirectDisplayID?, hiding: Set<String>) async throws -> ScreenPicture {
        guard isBound, let target else { return try await base.zoom(region, display: display, hiding: hiding) }
        guard !hiding.contains(target.bundleID), let frame = target.frame else { throw ScreenEyeError.failed }
        let part = region.intersection(frame)
        guard !part.isNull, part.width >= 4, part.height >= 4 else { throw ScreenEyeError.failed }
        let scale = min(2, 1568 / part.width)
        guard let window = await target.image(pixelsPerPoint: scale) else { throw ScreenEyeError.failed }
        // As large as it really came, whatever was asked for.
        let k = CGFloat(window.width) / frame.width
        let box = CGRect(x: (part.minX - frame.minX) * k, y: (part.minY - frame.minY) * k, width: part.width * k, height: part.height * k).integral
        guard let cut = window.cropping(to: box), let jpeg = ScreenEye.encode(cut) else { throw ScreenEyeError.failed }
        return ScreenPicture(jpeg: jpeg, width: cut.width, height: cut.height, bounds: part, print: ScreenEye.print(of: cut), display: screen(of: frame)?.id ?? 0)
    }

    func glance(display: CGDirectDisplayID?, hiding: Set<String>) async -> [UInt8]? {
        guard isBound, let target else { return await base.glance(display: display, hiding: hiding) }
        return try? await picture(of: target, width: 240).print
    }

    /// The display most of the window is on.
    private func screen(of frame: CGRect) -> HandsDisplay? {
        let all = displays
        func shared(_ display: HandsDisplay) -> CGFloat {
            let part = display.bounds.intersection(frame)
            return part.isNull ? 0 : part.width * part.height
        }
        return all.max { shared($0) < shared($1) }
    }

    /// The window alone, in its place on a blank screen of the size a picture of the display would have.
    private func picture(of target: GhostTarget, width: CGFloat) async throws -> ScreenPicture {
        guard let frame = target.frame, let screen = screen(of: frame) else { throw ScreenEyeError.failed }
        let bounds = screen.bounds
        let size = ScreenEye.fit(CGSize(width: bounds.width * 2, height: bounds.height * 2), width: width)
        guard let window = await target.image(pixelsPerPoint: CGFloat(size.width) / bounds.width),
              let image = Self.compose(window, at: frame, on: bounds, size: size), let jpeg = ScreenEye.encode(image) else { throw ScreenEyeError.failed }
        return ScreenPicture(jpeg: jpeg, width: image.width, height: image.height, bounds: bounds, print: ScreenEye.print(of: image), display: screen.id)
    }

    nonisolated static func compose(_ window: CGImage, at frame: CGRect, on bounds: CGRect, size: (width: Int, height: Int)) -> CGImage? {
        guard bounds.width > 0, let context = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(red: 0.17, green: 0.17, blue: 0.18, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
        let k = CGFloat(size.width) / bounds.width
        context.interpolationQuality = .high
        context.draw(window, in: CGRect(x: (frame.minX - bounds.minX) * k, y: CGFloat(size.height) - (frame.maxY - bounds.minY) * k, width: frame.width * k, height: frame.height * k))
        return context.makeImage()
    }

    // MARK: Acting

    func post(_ input: HandsInput) {
        guard !usesScreen else { return base.post(input) }
        if target == nil { bind(for: input) }
        guard let target else { return }                // `bind` left the reason behind
        switch input {
        case .mouse(let motion, let at, let button, let clicks, let flags):
            let inside = target.frame?.contains(at) ?? false
            switch motion {
            case .move:
                guard inside else { return }
                pointer = at
                showCursor(pressed: false)
            case .down:
                downAt = (at, Date())
                dragged = false
            case .drag:
                dragged = true
                fail("끌기는 전용 커서로 못 함")
            case .up:
                defer {
                    downAt = nil
                    dragged = false
                }
                guard let downAt, !dragged else { return }
                // Held down and let go much later: that was to be a drag, not a click.
                guard Date().timeIntervalSince(downAt.at) < 1, hypot(downAt.point.x - at.x, downAt.point.y - at.y) <= 4 else { return }
                guard inside else { return fail("그 자리는 지금 일하는 창(\(target.name)) 밖임") }
                guard button != 2 else { return fail("가운데 버튼은 전용 커서로 못 누름") }
                guard CGEventFlags(rawValue: flags).intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl]).isEmpty else {
                    return fail("⌘ · ⇧ · ⌥ · ⌃를 누른 채 누르기는 전용 커서로 못 함")
                }
                pointer = at
                showCursor(pressed: true)
                if let why = target.press(at: at, clicks: clicks, right: button == 1) { fail(why) }
            }
        case .key(let code, let down, let flags):
            if down, target.isTypingSecret { return fail("비밀번호 칸이 열려 있어서 키를 보내지 않음") }
            if let why = target.key(code: code, down: down, flags: CGEventFlags(rawValue: flags)), down { fail(why) }
        case .text(let units, let down):
            if down, target.isTypingSecret { return fail("비밀번호 칸이 열려 있어서 글자를 보내지 않음") }
            if let why = target.text(units, down: down), down { fail(why) }
        case .scroll(let vertical, let horizontal, _):
            guard let at = pointer ?? target.frame.map({ CGPoint(x: $0.midX, y: $0.midY) }) else { return fail("스크롤할 자리를 모름") }
            if let why = target.scroll(at: at, down: Double(-vertical), right: Double(-horizontal)) { fail(why) }
        }
    }

    private func fail(_ why: String) {
        trace?("ghost: could not (\(why.count) characters of why)")
        trouble = "전용 커서로는 못 함: \(why). 같은 것을 되풀이하지 말고 다른 방법(키보드 단축키, 메뉴, 다른 버튼, open으로 주소 열기)을 쓰거나, 꼭 필요하면 use_real_mouse를 부를 것."
    }
}
