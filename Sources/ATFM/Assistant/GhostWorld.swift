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
/// pictures show that window and what its app opens over it (menus, sheets, dialogs), in their place on an
/// otherwise blank screen, so coordinates stay what they were.
///
/// What the app describes to assistive software is pressed through that interface. Everything else — dragging,
/// a click with ⌘ or ⇧ held, the middle button, a spot on a drawing — goes as mouse signals to the app alone
/// (`GhostTarget.mouse`). Where an app does not act on those while it is in the background, the picture shows
/// that nothing happened, and `useScreen` turns this into the real Mac for the rest of the turn.
@MainActor
final class GhostWorld: HandsWorld {
    let base: HandsWorld
    let finder: GhostFinder
    private(set) var target: GhostTarget?
    /// The real mouse and keyboard were asked for: from then on this is the Mac itself.
    private(set) var usesScreen = false
    private(set) var pointer: CGPoint?
    private var trouble: String?
    private var note: String?
    /// What was just done is known to have been done (see `HandsWorld.takeSure`).
    private var sure = false
    /// The window in front as it was when its names were last told, before any action chose one: a press by one
    /// of those names goes there.
    private var peeked: GhostTarget?
    /// The button is down as far as the hands know. Nothing has gone to the app yet (`sent`) until it is known
    /// whether this is a click — which may be pressed by name — or the start of a drag.
    private var down: (point: CGPoint, at: Date, button: Int, clicks: Int, flags: UInt64, sent: Bool)?
    private var checked: (at: Date, found: GhostObstacle?)?
    /// The user's touches up to here were looked at; `theirs` is the last one that went into the window itself.
    private var weighed = Date.distantPast
    private var theirs = Date.distantPast
    /// Why the hands keep away from an app (by bundle identifier), if they do.
    var refusal: (String) -> String? = { _ in nil }
    /// Where the drawn cursor goes and whether it just pressed; nil when there is nothing to show.
    var onCursor: (@MainActor (CGPoint?, Bool) -> Void)?
    /// The user's keys are going somewhere of ATFM's own right now (the bar's text field), not to the window.
    var keysElsewhere: () -> Bool = { false }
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

    /// The window in front, as it is now: where a routine goes on that no action has given a window yet.
    @discardableResult
    func bindFront() -> Bool {
        guard !usesScreen, target == nil, let found = finder.front(), refusal(found.bundleID) == nil else { return false }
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
        peeked = nil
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
        target?.leave()
        down = nil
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
        target?.leave()
        target = nil
        pointer = nil
        usesScreen = false
        trouble = nil
        note = nil
        sure = false
        peeked = nil
        down = nil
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

    /// The window the work is in (or what its app opened over it) is what shows at that spot of the real screen.
    private func onTarget(_ point: CGPoint) -> Bool {
        guard let target, let top = HandsWindow.top(at: point, in: base.windows()) else { return false }
        return target.holds(top.id)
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
            // (What they type into the bar itself, and a click on the bar, are words for the bar: the window
            // under it has not been touched.)
            switch base.touchKind {
            case .key? where target.hasUserFocus && !keysElsewhere(): theirs = touch
            case .click? where onTarget(base.mouse) && !base.isOwn(base.mouse): theirs = touch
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

    func takeNote() -> String? {
        defer { note = nil }
        guard !usesScreen else { return nil }
        return [note, target?.takeNote()].compactMap { $0 }.first
    }

    func takeSure() -> Bool {
        defer { sure = false }
        return sure
    }

    var goesByName: Bool { !usesScreen }

    var pictureNote: String? {
        guard isBound, let target else { return nil }
        return "This picture shows only the window your own cursor works in (\(target.name)) and what that app opened over it (a menu, a sheet, a dialog); the rest of the screen is left blank on purpose. Coordinates refer to this picture."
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
        let scale = CGFloat(size.width) / bounds.width
        guard let window = await target.image(pixelsPerPoint: scale) else { throw ScreenEyeError.failed }
        let over = await target.extras(pixelsPerPoint: scale)
        guard let image = Self.compose(window, at: frame, on: bounds, size: size, over: over), let jpeg = ScreenEye.encode(image) else { throw ScreenEyeError.failed }
        return ScreenPicture(jpeg: jpeg, width: image.width, height: image.height, bounds: bounds, print: ScreenEye.print(of: image), display: screen.id)
    }

    nonisolated static func compose(_ window: CGImage, at frame: CGRect, on bounds: CGRect, size: (width: Int, height: Int), over: [(image: CGImage, frame: CGRect)] = []) -> CGImage? {
        guard bounds.width > 0, let context = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                                        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(red: 0.17, green: 0.17, blue: 0.18, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
        let k = CGFloat(size.width) / bounds.width
        context.interpolationQuality = .high
        for (image, frame) in [(image: window, frame: frame)] + over {
            context.draw(image, in: CGRect(x: (frame.minX - bounds.minX) * k, y: CGFloat(size.height) - (frame.maxY - bounds.minY) * k, width: frame.width * k, height: frame.height * k))
        }
        return context.makeImage()
    }

    // MARK: Acting

    func post(_ input: HandsInput) {
        guard !usesScreen else { return base.post(input) }
        if target == nil { bind(for: input) }
        guard let target else { return }                // `bind` left the reason behind
        switch input {
        case .mouse(let motion, let at, let button, let clicks, let flags):
            let held = CGEventFlags(rawValue: flags)
            let outside = "그 자리는 지금 일하는 창(\(target.name)) 밖임. 다른 앱의 창에서 일하려면 open으로 그 앱을 열 것"
            switch motion {
            case .move:
                guard target.reaches(at) else { return }
                pointer = at
                showCursor(pressed: false)
                _ = target.mouse(.move, at: at, button: 0, clicks: 0, flags: held)
            case .down:
                sure = false
                down = (at, Date(), button, clicks, flags, false)
            case .drag:
                guard var press = down else { return }
                if !press.sent {
                    // Only now is it known to be a drag: the button goes down where it was pressed.
                    guard target.reaches(press.point) else {
                        down = nil
                        return fail(outside)
                    }
                    if let why = target.mouse(.down, at: press.point, button: press.button, clicks: press.clicks, flags: CGEventFlags(rawValue: press.flags)) {
                        down = nil
                        return fail(why)
                    }
                    press.sent = true
                    down = press
                    note = "끌기를 마우스 신호로 보냄. 사진이 그대로면 이 앱은 뒤에서 끌기를 받지 않는 것"
                }
                pointer = at
                showCursor(pressed: true)
                if let why = target.mouse(.drag, at: at, button: press.button, clicks: press.clicks, flags: held) {
                    down = nil
                    fail(why)
                }
            case .up:
                defer { down = nil }
                guard let press = down else { return }
                if press.sent {
                    pointer = at
                    showCursor(pressed: false)
                    if let why = target.mouse(.up, at: at, button: press.button, clicks: press.clicks, flags: held) { fail(why) }
                    return
                }
                guard target.reaches(at) else { return fail(outside) }
                pointer = at
                showCursor(pressed: true)
                let plain = button != 2 && held.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl]).isEmpty
                    && Date().timeIntervalSince(press.at) < 1 && hypot(press.point.x - at.x, press.point.y - at.y) <= 4
                var partly = false
                if plain {
                    // What the app describes of itself is pressed by that description: it works in any app, in
                    // front or not.
                    switch target.press(at: at, clicks: clicks, right: button == 1) {
                    case .done:
                        sure = true
                        return
                    case .refused(let why): return fail(why)
                    case .partly: partly = true
                    case .nothing: break
                    }
                }
                // Everything else — a modifier held, the middle button, a spot on a drawing, a press that was
                // held or moved — goes to the app as mouse signals.
                let why = target.mouse(.down, at: press.point, button: button, clicks: clicks, flags: held) ?? target.mouse(.up, at: at, button: button, clicks: clicks, flags: held)
                if let why, !partly { return fail(why) }
                if why == nil, !partly { note = "그 자리를 마우스 신호로 누름. 사진이 그대로면 이 앱은 뒤에서 누르기를 받지 않는 것" }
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

    // MARK: By name

    /// A right click, seen through: its menu is left open and its items are told, or — with a path — the item is
    /// picked and the menu is gone again before anything the user does elsewhere can close it.
    func contextMenu(at point: CGPoint, pick path: [String]) async -> GhostMenu {
        guard !usesScreen else { return .refused("지금은 진짜 마우스를 쓰는 중이라 화면에서 right_click으로 열고 보이는 항목을 누를 것") }
        if target == nil { bind(for: .mouse(.down, at: point, button: 1, clicks: 1, flags: 0)) }
        guard let target else { return .refused(takeTrouble() ?? "전용 커서가 일할 창을 거기서 찾지 못함") }
        guard target.reaches(point) else { return .refused("그 자리는 지금 일하는 창(\(target.name)) 밖임. 다른 앱의 창에서 일하려면 open으로 그 앱을 열 것") }
        pointer = point
        showCursor(pressed: true)
        let came = await target.contextMenu(at: point, pick: path)
        showCursor(pressed: false)
        if case .picked = came { sure = true }
        trace?("ghost: a right click, looked after")
        return came
    }

    func elements(limit: Int, hiding: Set<String>) async -> (window: String, all: [GhostElement]) {
        guard !usesScreen else { return ("", []) }
        var from = target
        if from == nil {
            // Before the first action: the window in front, which is where a press by name goes.
            peeked = finder.front()
            from = peeked
        }
        guard let from, refusal(from.bundleID) == nil, !hiding.contains(from.bundleID), !from.isTypingSecret, from.obstacle() == nil else { return ("", []) }
        return (from.name, await from.elements(limit: limit))
    }

    func press(named name: String, kind: String?, near: CGPoint?, wait: Double) async -> GhostNamed {
        guard !usesScreen else { return .refused("지금은 진짜 마우스를 쓰는 중이라 화면에서 left_click으로 누를 것") }
        if target == nil {
            guard let found = peeked ?? finder.front() else { return .refused("전용 커서가 일할 창을 찾지 못함. 창 안의 자리를 한 번 누르거나 open으로 앱을 열 것") }
            if let why = refusal(found.bundleID) { return .refused(why) }
            adopt(found, at: nil)
        }
        guard let target else { return .refused("전용 커서가 일할 창을 찾지 못함") }
        let came = await target.press(named: name, kind: kind, near: near, wait: wait)
        switch came {
        case .done(_, let at):
            sure = true
            pointer = at
            showCursor(pressed: true)
        case .signalled(_, let at):
            pointer = at
            showCursor(pressed: true)
        case .refused, .missing: break
        }
        return came
    }

    private func fail(_ why: String) {
        trace?("ghost: could not (\(why.count) characters of why)")
        trouble = "전용 커서로는 못 함: \(why). 같은 것을 되풀이하지 말고 다른 방법(키보드 단축키, 메뉴, 다른 버튼, open으로 주소 열기)을 쓰거나, 꼭 필요하면 use_real_mouse를 부를 것."
    }
}
