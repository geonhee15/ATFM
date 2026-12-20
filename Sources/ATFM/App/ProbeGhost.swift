import AppKit
import ApplicationServices

/// ATFM_PROBE_ASSISTANT=ghost: the own cursor's real code (`AXTarget`) against a real app in the background — a
/// second copy of this program that the probe starts itself, with windows far beyond every display that are never
/// brought to the front. Whatever is pressed, typed and sent goes to that process alone: the user's pointer,
/// keyboard and front app stay as they are, and nothing shows on any display. No picture is taken.
///
/// It needs the accessibility permission the shell that runs it already has. It asks for nothing: where the
/// permission is missing it says so and does nothing.
extension Probe {
    @MainActor
    static func probeAssistantGhost() {
        guard AssistantCenter.scratch else { return print("ghost probe: needs ATFM_DEBUG_DATA_DIR") }
        guard AXIsProcessTrusted() else { return print("ghost probe: skipped — no accessibility permission here (it is never asked for)") }
        guard let binary = Bundle.main.executableURL else { return print("ghost probe: cannot find itself") }
        var passed = 0, failed = 0
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            if ok { passed += 1 } else { failed += 1 }
            print("  \(ok ? "ok  " : "FAIL") \(name)\(ok ? "" : "  — \(detail())")")
        }

        // The app the cursor works in: this program again, as the window host.
        let host = Process(), pipe = Pipe()
        host.executableURL = binary
        host.arguments = ["--probe"]
        var environment = ProcessInfo.processInfo.environment
        environment["ATFM_PROBE_ASSISTANT"] = "ghost-window"
        host.environment = environment
        host.standardOutput = pipe
        host.standardError = FileHandle.nullDevice
        let said = GhostProbeLines()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            guard let text = String(data: handle.availableData, encoding: .utf8), !text.isEmpty else { return }
            said.add(text)
        }
        do { try host.run() } catch { return print("ghost probe: the window host did not start (\(error.localizedDescription))") }
        defer {
            pipe.fileHandleForReading.readabilityHandler = nil
            if host.isRunning { host.terminate() }
        }
        func heard() -> [String] { said.all }
        func pause(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        /// The host's lines since `mark`, once one of them starts with `prefix` (or the time is up).
        func after(_ mark: Int, until prefix: String? = nil, _ seconds: Double = 1.5) -> [String] {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                let now = Array(heard().dropFirst(mark))
                if let prefix, now.contains(where: { $0.hasPrefix(prefix) }) {
                    pause(0.12)                                     // what follows it at once
                    return Array(heard().dropFirst(mark))
                }
                pause(0.02)
            }
            return Array(heard().dropFirst(mark))
        }
        func fields(_ line: String) -> [String: String] {
            var out: [String: String] = [:]
            for part in line.split(separator: " ") {
                let pair = part.split(separator: "=", maxSplits: 1)
                if pair.count == 2 { out[String(pair[0])] = String(pair[1]) }
            }
            return out
        }
        func numbers(_ text: String?) -> [CGFloat] { (text ?? "").split(separator: ",").compactMap { Double($0).map { CGFloat($0) } } }
        func point(_ text: String?) -> CGPoint? {
            let n = numbers(text)
            return n.count == 2 ? CGPoint(x: n[0], y: n[1]) : nil
        }
        func rect(_ text: String?) -> CGRect? {
            let n = numbers(text)
            return n.count == 4 ? CGRect(x: n[0], y: n[1], width: n[2], height: n[3]) : nil
        }

        guard let ready = after(0, until: "ready", 8).first(where: { $0.hasPrefix("ready") }) else {
            return print("ghost probe: the window host said nothing (\(heard().prefix(3)))")
        }
        let at = fields(ready)
        guard let number = at["window"].flatMap({ UInt32($0) }), let frame = rect(at["frame"]), let pad = point(at["pad"]), let button = point(at["button"]), let field = point(at["field"]),
              let scroller = point(at["scroll"]), let opener = point(at["opener"]), let other = rect(at["other"]) else {
            return print("ghost probe: the window host's first line could not be read")
        }
        let displays = NSScreen.screens.map(\.frame)
        let primary = displays.first?.height ?? 0
        // Cocoa's frame of the window, to be sure it is on no display.
        let cocoa = CGRect(x: frame.minX, y: primary - frame.maxY, width: frame.width, height: frame.height)
        guard !displays.contains(where: { $0.intersects(cocoa) }) else { return print("ghost probe: the test window would be on a display — nothing tried") }
        let frontBefore = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let pid = host.processIdentifier
        func spot(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: pad.x + x, y: pad.y + y) }

        print("ghost probe: 뒤에 있는 실제 앱의 창 (화면 밖, 한 번도 앞에 나온 적 없음)")
        guard let target = AXTarget(pid: pid, windowID: number, frame: frame) else {
            check("손쉬운 사용으로 그 창을 찾음", false, "AXTarget could not be made")
            return print("ghost probe: \(passed) passed, \(failed) failed")
        }
        check("손쉬운 사용으로 그 창을 찾음", true)
        let seen = target.frame
        check("창의 자리와 크기를 읽음", seen.map { abs($0.minX - frame.minX) < 2 && abs($0.minY - frame.minY) < 2 && abs($0.width - frame.width) < 2 } ?? false, "\(String(describing: seen)) / \(frame)")
        check("그 창 안의 자리는 닿고, 창 밖 · 일을 시작할 때 이미 있던 그 앱의 다른 창은 닿지 않음",
              target.reaches(spot(100, 60)) && !target.reaches(CGPoint(x: frame.maxX + 40, y: frame.midY)) && !target.reaches(CGPoint(x: other.midX, y: other.midY)) && target.holds(Int(number)))

        print("ghost probe: 설명이 있는 것은 손쉬운 사용으로")
        var mark = heard().count
        let pressed = target.press(at: button, clicks: 1, right: false)
        var got = after(mark, until: "pressed")
        check("버튼을 그 설명으로 누름 (앱은 뒤에 있는 그대로)", pressed == .done && got.contains("pressed save") && !got.contains("app active"), "\(pressed) · \(got)")

        print("ghost probe: 글자와 키 (앱에게 앞에 있다고 말하기 전)")
        mark = heard().count
        let entered = target.press(at: field, clicks: 1, right: false)
        pause(0.15)
        let hello = Array("hello 안녕".utf16)
        let typed = target.text(hello, down: true)
        _ = target.text(hello, down: false)
        got = after(mark, until: "field hello 안녕")
        let arrivedCold = got.contains("field hello 안녕")
        check("글 칸에 들어가고, 글자(한글 포함)가 그 칸에 들어감", entered == .done && typed == nil && arrivedCold, "\(entered) · \(String(describing: typed)) · \(got)")
        mark = heard().count
        _ = target.key(code: 11, down: true, flags: [])
        _ = target.key(code: 11, down: false, flags: [])
        got = after(mark, until: "field")
        check("글자 키 b는 자판이 한글이어도 b로 들어감", got.contains("field hello 안녕b"), "\(got)")
        mark = heard().count
        _ = target.key(code: 36, down: true, flags: [])
        _ = target.key(code: 36, down: false, flags: [])
        got = after(mark, until: "entered")
        check("Return이 그 칸에 감", got.contains("entered hello 안녕b"), "\(got)")
        check("여기까지 그 앱은 자기가 뒤에 있는 줄 앎 (알린 적 없음)", !heard().contains("app active"))

        print("ghost probe: 설명이 없는 것은 마우스 신호로")
        let bare = target.press(at: spot(100, 60), clicks: 1, right: false)
        check("그림 같은 자리는 손쉬운 사용으로 누를 것이 없다고 함", bare != .done, "\(bare)")
        mark = heard().count
        var why = target.mouse(.down, at: spot(100, 60), button: 0, clicks: 1, flags: [])
        _ = target.mouse(.up, at: spot(100, 60), button: 0, clicks: 1, flags: [])
        got = after(mark, until: "pad up")
        check("누르기 신호가 그 자리(창 안 좌표)에 닿음 — 첫 클릭을 버리는 뷰인데도", why == nil && got.contains("pad down 100,60") && got.contains("pad up 100,60"), "\(String(describing: why)) · \(got)")
        check("…그 앱에게만 앞에 있다고 알렸고, 진짜로 앞에 나오지는 않음", heard().contains("app active") && NSWorkspace.shared.frontmostApplication?.processIdentifier != pid)
        mark = heard().count
        _ = target.mouse(.down, at: spot(120, 80), button: 0, clicks: 1, flags: [.maskCommand, .maskShift])
        _ = target.mouse(.up, at: spot(120, 80), button: 0, clicks: 1, flags: [.maskCommand, .maskShift])
        got = after(mark, until: "pad up")
        check("⌘⇧ 누른 채 누르기", got.contains("pad down 120,80 cmd shift"), "\(got)")
        mark = heard().count
        _ = target.mouse(.down, at: spot(60, 40), button: 2, clicks: 1, flags: [])
        _ = target.mouse(.up, at: spot(60, 40), button: 2, clicks: 1, flags: [])
        _ = target.mouse(.down, at: spot(70, 50), button: 1, clicks: 1, flags: [])
        _ = target.mouse(.up, at: spot(70, 50), button: 1, clicks: 1, flags: [])
        got = after(mark, until: "pad right-up")
        check("가운데 버튼 · 오른쪽 버튼", got.contains("pad other-down 60,40") && got.contains("pad other-up 60,40") && got.contains("pad right-down 70,50") && got.contains("pad right-up 70,50"), "\(got)")
        mark = heard().count
        _ = target.mouse(.down, at: spot(100, 60), button: 0, clicks: 1, flags: [])
        _ = target.mouse(.up, at: spot(100, 60), button: 0, clicks: 1, flags: [])
        pause(0.05)
        _ = target.mouse(.down, at: spot(100, 60), button: 0, clicks: 2, flags: [])
        _ = target.mouse(.up, at: spot(100, 60), button: 0, clicks: 2, flags: [])
        got = after(mark, until: "pad up 100,60 x2")
        check("두 번 누르기", got.contains("pad down 100,60 x2"), "\(got)")
        mark = heard().count
        why = target.mouse(.down, at: spot(100, 60), button: 0, clicks: 1, flags: [])
        for step in 1...3 {
            pause(0.02)
            _ = target.mouse(.drag, at: spot(100 + CGFloat(step) * 40, 60 + CGFloat(step) * 20), button: 0, clicks: 1, flags: [])
        }
        pause(0.02)
        _ = target.mouse(.up, at: spot(220, 120), button: 0, clicks: 1, flags: [])
        got = after(mark, until: "pad up")
        check("끌기: 누른 자리에서 시작해 지나간 자리마다 닿고, 끝 자리에서 놓음", why == nil && got.contains("pad down 100,60") && got.contains("pad drag 140,80") && got.contains("pad drag 180,100")
              && got.contains("pad drag 220,120") && got.contains("pad up 220,120"), "\(got)")
        mark = heard().count
        _ = target.mouse(.move, at: spot(150, 90), button: 0, clicks: 0, flags: [])
        got = after(mark, until: "pad moved", 0.8)
        print("       가리키기(올려 두기) 신호: \(got.contains("pad moved 150,90") ? "닿음" : "닿지 않음 — 이 뷰는 진짜 포인터를 봄")")

        print("ghost probe: 글자와 키 (앞에 있다고 알린 뒤)")
        mark = heard().count
        _ = target.press(at: field, clicks: 2, right: false)             // a double click takes all of it
        pause(0.15)
        let again = Array("둘째".utf16)
        _ = target.text(again, down: true)
        _ = target.text(again, down: false)
        got = after(mark, until: "field 둘째")
        check("두 번 눌러 다 고른 뒤 치면 바뀌어 들어감", got.contains("field 둘째"), "\(got)")
        mark = heard().count
        _ = target.key(code: 17, down: true, flags: .maskCommand)
        _ = target.key(code: 17, down: false, flags: .maskCommand)
        got = after(mark, until: "shortcut")
        check("단축키(⌘T)가 그 앱에 감", got.contains("shortcut 17 cmd"), "\(got)")

        print("ghost probe: 스크롤")
        mark = heard().count
        let slid = target.scroll(at: scroller, down: 120, right: 0)
        got = after(mark, until: "scrolled")
        let moved = got.compactMap { $0.hasPrefix("scrolled ") ? Int($0.dropFirst(9)) : nil }.last ?? 0
        check("스크롤 막대가 있는 곳은 그 막대로 내림", slid == nil && moved > 40, "\(String(describing: slid)) · \(got)")
        _ = target.takeNote()
        mark = heard().count
        let wheeled = target.scroll(at: spot(100, 60), down: 120, right: 0)
        got = after(mark, until: "pad wheel")
        check("막대가 없는 곳은 바퀴 신호로, 그렇게 했다고 남김", wheeled == nil && got.contains("pad wheel down") && (target.takeNote() ?? "").contains("바퀴"), "\(String(describing: wheeled)) · \(got)")

        print("ghost probe: 그 앱이 일하는 중에 연 창")
        mark = heard().count
        let opened = target.press(at: opener, clicks: 1, right: false)
        got = after(mark, until: "sheet", 3)
        let sheet = got.first { $0.hasPrefix("sheet") }.map(fields) ?? [:]
        if let sheetFrame = rect(sheet["frame"]), let sheetPad = point(sheet["pad"]), let sheetNumber = sheet["window"].flatMap({ Int($0) }) {
            pause(0.1)
            check("새로 연 창은 일하는 창의 것으로 침", opened == .done && target.reaches(CGPoint(x: sheetFrame.midX, y: sheetFrame.midY)) && target.holds(sheetNumber))
            mark = heard().count
            _ = target.mouse(.down, at: CGPoint(x: sheetPad.x + 30, y: sheetPad.y + 20), button: 0, clicks: 1, flags: [])
            _ = target.mouse(.up, at: CGPoint(x: sheetPad.x + 30, y: sheetPad.y + 20), button: 0, clicks: 1, flags: [])
            got = after(mark, until: "sheet-pad up")
            check("…그 창 안의 누르기도 그 창에 닿음", got.contains("sheet-pad down 30,20") && got.contains("sheet-pad up 30,20"), "\(got)")
        } else {
            check("새로 연 창은 일하는 창의 것으로 침", false, "\(opened) · \(got)")
        }

        print("ghost probe: 일이 끝날 때")
        mark = heard().count
        _ = target.mouse(.down, at: spot(100, 60), button: 0, clicks: 1, flags: [])
        _ = after(mark, until: "pad down")
        target.leave()
        got = after(mark, until: "app inactive", 2)
        check("누르고 있던 버튼을 놓고, 앞에 있다고 한 말을 거둠", got.contains("pad up 100,60") && got.contains("app inactive"), "\(got)")
        check("그동안 진짜로 앞에 있는 앱은 바뀌지 않았고, 시험 창은 어느 화면에도 없었음",
              NSWorkspace.shared.frontmostApplication?.processIdentifier == frontBefore && !heard().contains("on a display"))
        print("       글자가 앞에 있다고 알리기 전에도 들어갔나: \(arrivedCold ? "예" : "아니오")")
        print("ghost probe: \(passed) passed, \(failed) failed")
    }

    /// ATFM_PROBE_ASSISTANT=ghost-window: the app that `probeAssistantGhost` works in. Windows far beyond every
    /// display, never activated; says on its standard output what reaches it. Goes away by itself.
    @MainActor
    static func ghostProbeWindow() {
        guard AssistantCenter.scratch else { return }
        setvbuf(stdout, nil, _IOLBF, 0)
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let host = GhostProbeHost()
        host.open()
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { exit(0) }
        withExtendedLifetime(host) { app.run() }
    }
}

/// What the window host has said so far, line by line; filled from the pipe's own queue.
private final class GhostProbeLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = [], rest = ""
    func add(_ text: String) {
        lock.lock()
        rest += text
        var parts = rest.components(separatedBy: "\n")
        rest = parts.removeLast()
        lines += parts
        lock.unlock()
    }
    var all: [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }
}

/// A view that says nothing about itself to the accessibility interface, and refuses a window's first click.
private final class GhostProbePad: NSView {
    var name = "pad"
    override var acceptsFirstResponder: Bool { true }
    private func note(_ what: String, _ event: NSEvent) {
        let at = convert(event.locationInWindow, from: nil)
        let flags = event.modifierFlags
        print("\(name) \(what) \(Int(at.x.rounded())),\(Int((bounds.height - at.y).rounded()))" + (flags.contains(.command) ? " cmd" : "") + (flags.contains(.shift) ? " shift" : "")
              + (event.clickCount > 1 ? " x\(event.clickCount)" : ""))
    }
    override func mouseDown(with event: NSEvent) { note("down", event) }
    override func mouseUp(with event: NSEvent) { note("up", event) }
    override func mouseDragged(with event: NSEvent) { note("drag", event) }
    override func rightMouseDown(with event: NSEvent) { note("right-down", event) }
    override func rightMouseUp(with event: NSEvent) { note("right-up", event) }
    override func otherMouseDown(with event: NSEvent) { note("other-down", event) }
    override func otherMouseUp(with event: NSEvent) { note("other-up", event) }
    override func mouseMoved(with event: NSEvent) { note("moved", event) }
    override func scrollWheel(with event: NSEvent) { print("\(name) wheel \(event.scrollingDeltaY < 0 ? "down" : "up")") }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command) else { return false }
        print("shortcut \(event.keyCode) cmd")
        return true
    }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
    }
}

private final class GhostProbeWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

private final class GhostProbeLongView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
private final class GhostProbeHost: NSObject, NSTextFieldDelegate {
    private var windows: [NSWindow] = []
    private let field = NSTextField(frame: NSRect(x: 140, y: 112, width: 200, height: 24))
    private var primary: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    private func make(x: CGFloat, size: NSSize, title: String) -> GhostProbeWindow? {
        let window = GhostProbeWindow(contentRect: NSRect(x: x, y: -30000, width: size.width, height: size.height), styleMask: [.titled], backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        window.acceptsMouseMovedEvents = true
        window.setFrameOrigin(NSPoint(x: x, y: -30000))
        guard !NSScreen.screens.contains(where: { $0.frame.intersects(window.frame) }) else { return nil }
        return window
    }

    /// Shown without coming to the front; taken away again if it ends up on a display after all.
    private func show(_ window: NSWindow) -> Bool {
        window.orderBack(nil)
        if NSScreen.screens.contains(where: { $0.frame.intersects(window.frame) }) {
            window.orderOut(nil)
            print("on a display")
            return false
        }
        windows.append(window)
        return true
    }

    /// A point of a view, as the screen's coordinates that events and the accessibility interface use (from the top left).
    private func global(_ view: NSView, _ local: NSPoint) -> CGPoint {
        guard let window = view.window else { return .zero }
        let onScreen = window.convertPoint(toScreen: view.convert(local, to: nil))
        return CGPoint(x: onScreen.x, y: primary - onScreen.y)
    }
    private func middle(_ view: NSView) -> CGPoint { global(view, NSPoint(x: view.bounds.midX, y: view.bounds.midY)) }
    private func topLeft(_ view: NSView) -> CGPoint { global(view, NSPoint(x: 0, y: view.isFlipped ? 0 : view.bounds.height)) }
    private func words(_ point: CGPoint) -> String { "\(Int(point.x.rounded())),\(Int(point.y.rounded()))" }
    private func words(_ window: NSWindow) -> String {
        let frame = window.frame
        return "\(Int(frame.minX)),\(Int(primary - frame.maxY)),\(Int(frame.width)),\(Int(frame.height))"
    }

    func open() {
        // A window of the app's that is there before the work begins: not the cursor's.
        guard let other = make(x: -29000, size: NSSize(width: 300, height: 200), title: "다른 창"), show(other),
              let window = make(x: -30000, size: NSSize(width: 480, height: 360), title: "시험 창"), let content = window.contentView else { exit(1) }
        let pad = GhostProbePad(frame: NSRect(x: 0, y: 160, width: 480, height: 200))
        let save = NSButton(title: "저장", target: self, action: #selector(saved))
        save.frame = NSRect(x: 20, y: 110, width: 100, height: 32)
        let more = NSButton(title: "더 보기", target: self, action: #selector(openSheet))
        more.frame = NSRect(x: 360, y: 110, width: 100, height: 32)
        field.delegate = self
        field.target = self
        field.action = #selector(enteredText)
        let scroll = NSScrollView(frame: NSRect(x: 20, y: 10, width: 300, height: 90))
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .legacy
        scroll.documentView = GhostProbeLongView(frame: NSRect(x: 0, y: 0, width: 280, height: 900))
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scroll.contentView, queue: .main) { [weak scroll] _ in
            MainActor.assumeIsolated { print("scrolled \(Int(scroll?.contentView.bounds.origin.y ?? 0))") }
        }
        for view in [pad, save, more, field, scroll] as [NSView] { content.addSubview(view) }
        guard show(window) else { exit(1) }
        window.makeFirstResponder(pad)
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in print("app active") }
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in print("app inactive") }
        print("ready window=\(window.windowNumber) frame=\(words(window)) pad=\(words(topLeft(pad))) button=\(words(middle(save))) field=\(words(middle(field))) scroll=\(words(middle(scroll)))"
              + " opener=\(words(middle(more))) other=\(words(other))")
    }

    @objc private func saved() { print("pressed save") }

    @objc private func enteredText() { print("entered \(field.stringValue)") }

    func controlTextDidChange(_ notification: Notification) { print("field \(field.stringValue)") }

    @objc private func openSheet() {
        guard let sheet = make(x: -29400, size: NSSize(width: 240, height: 160), title: "연 창"), let content = sheet.contentView else { return }
        let pad = GhostProbePad(frame: content.bounds)
        pad.name = "sheet-pad"
        content.addSubview(pad)
        guard show(sheet) else { return }
        print("sheet window=\(sheet.windowNumber) frame=\(words(sheet)) pad=\(words(topLeft(pad)))")
    }
}
