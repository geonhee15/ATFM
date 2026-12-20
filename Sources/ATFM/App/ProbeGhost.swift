import AppKit
import ApplicationServices

/// ATFM_PROBE_ASSISTANT=ghost: the own cursor's real code (`AXTarget`) against a real app in the background — a
/// second copy of this program that the probe starts itself, with windows far beyond every display that are never
/// brought to the front. Whatever is pressed, typed and sent goes to that process alone: the user's pointer,
/// keyboard and front app stay as they are. No picture is taken.
///
/// Two things do show, and are kept as short as they can be. A program started from a shell whose own app is in
/// front may come to the front just by starting: the host hands the front straight back to the app that had it,
/// and nothing is tried until it is back there (if it does not come back, the probe says so and tries nothing).
/// And the menus of the right-click checks are real menus, which macOS puts on a display even for a window
/// that is on none: each is open for a fraction of a second, and they are tried only while the user's hands
/// have been still for two seconds (otherwise that part is skipped, and says so).
///
/// It needs the accessibility permission the shell that runs it already has. It asks for nothing: where the
/// permission is missing it says so and does nothing.
extension Probe {
    @MainActor
    static func probeAssistantGhost() {
        guard AssistantCenter.scratch else { return print("ghost probe: needs ATFM_DEBUG_DATA_DIR") }
        guard AXIsProcessTrusted() else { return print("ghost probe: skipped — no accessibility permission here (it is never asked for)") }
        guard let binary = Bundle.main.executableURL else { return print("ghost probe: cannot find itself") }
        /// A locked screen or a sleeping display: the window server lists no window of the session then, and
        /// the app in front is the lock screen. Nothing can be told of the own cursor in that state.
        func dark() -> Bool {
            let session = CGSessionCopyCurrentDictionary() as? [String: Any]
            return (session?["CGSSessionScreenIsLocked"] as? Bool) == true || CGDisplayIsAsleep(CGMainDisplayID()) != 0
        }
        guard !dark() else { return print("ghost probe: skipped — the screen is locked or the display is asleep (nothing was tried)") }
        var passed = 0, failed = 0, undecided = 0
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            // What fails while the screen is dark says nothing either way: it is neither passed nor failed.
            if !ok, dark() {
                undecided += 1
                return print("  ---- \(name)  — not decided: the screen locked or the display slept during the run")
            }
            if ok { passed += 1 } else { failed += 1 }
            print("  \(ok ? "ok  " : "FAIL") \(name)\(ok ? "" : "  — \(detail())")")
        }

        // The app the cursor works in: this program again, as the window host.
        let frontBefore = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let host = Process(), pipe = Pipe()
        host.executableURL = binary
        host.arguments = ["--probe"]
        var environment = ProcessInfo.processInfo.environment
        environment["ATFM_PROBE_ASSISTANT"] = "ghost-window"
        // Whom to hand the front back to, should starting bring the host forward.
        if let frontBefore { environment["ATFM_PROBE_FRONT"] = "\(frontBefore)" }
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
              let scroller = point(at["scroll"]), let opener = point(at["opener"]), let other = rect(at["other"]), let menuPad = point(at["menupad"]) else {
            return print("ghost probe: the window host's first line could not be read")
        }
        let displays = NSScreen.screens.map(\.frame)
        let primary = displays.first?.height ?? 0
        // Cocoa's frame of the window, to be sure it is on no display.
        let cocoa = CGRect(x: frame.minX, y: primary - frame.maxY, width: frame.width, height: frame.height)
        guard !displays.contains(where: { $0.intersects(cocoa) }) else { return print("ghost probe: the test window would be on a display — nothing tried") }
        let pid = host.processIdentifier
        func spot(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: pad.x + x, y: pad.y + y) }
        // Nothing is tried while the host is in front: it must be worked in from behind, and the user must have
        // their own app back.
        let back = Date().addingTimeInterval(3)
        while NSWorkspace.shared.frontmostApplication?.processIdentifier == pid, Date() < back { pause(0.05) }
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier != pid else {
            return print("ghost probe: skipped — the test app came to the front by starting and did not go back (nothing was tried)")
        }
        pause(0.2)
        // What the host said while it was starting (it may have been in front for a moment) is not part of the test.
        let base = heard().count
        func since() -> [String] { Array(heard().dropFirst(base)) }
        let tracing = ProcessInfo.processInfo.environment["ATFM_PROBE_TRACE"] != nil
        let began = Date()
        /// With ATFM_PROBE_TRACE: where the test app's own windows are and whether it is in front. Nothing of any other app.
        func state(_ label: String) {
            guard tracing else { return }
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let mine = AXTarget.listed().filter { $0.pid == pid }.map { "#\($0.id) L\($0.layer) \(Int($0.frame.minX)),\(Int($0.frame.minY)) \(Int($0.frame.width))x\(Int($0.frame.height))" }
            let every = AXTarget.listed(all: true).filter { $0.pid == pid }.count
            print(String(format: "  [trace %.2f] %@: host in front=%@ front as before=%@ listed=%d of %d %@", Date().timeIntervalSince(began), label, front == pid ? "yes" : "no",
                         front == frontBefore ? "yes" : "no", mine.count, every, mine.joined(separator: " | ")))
        }
        /// Runs something of the own cursor's that waits (a menu to appear, a button to be there).
        func run<T>(_ seconds: Double = 8, _ work: @escaping @MainActor () async -> T) -> T? {
            var out: T?
            let task = Task { @MainActor in out = await work() }
            let end = Date().addingTimeInterval(seconds)
            while out == nil, Date() < end { pause(0.01) }
            if out == nil { task.cancel() }
            return out
        }

        print("ghost probe: 뒤에 있는 실제 앱의 창 (화면 밖, 한 번도 앞에 나온 적 없음)")
        guard let target = AXTarget(pid: pid, windowID: number, frame: frame) else {
            check("손쉬운 사용으로 그 창을 찾음", false, "AXTarget could not be made")
            return print("ghost probe: \(passed) passed, \(failed) failed" + (undecided > 0 ? ", \(undecided) not decided (screen locked)" : ""))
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
        check("여기까지 그 앱은 자기가 뒤에 있는 줄 앎 (알린 적 없음)", !since().contains("app active"))

        print("ghost probe: 설명이 없는 것은 마우스 신호로")
        let bare = target.press(at: spot(100, 60), clicks: 1, right: false)
        check("그림 같은 자리는 손쉬운 사용으로 누를 것이 없다고 함", bare != .done, "\(bare)")
        mark = heard().count
        var why = target.mouse(.down, at: spot(100, 60), button: 0, clicks: 1, flags: [])
        _ = target.mouse(.up, at: spot(100, 60), button: 0, clicks: 1, flags: [])
        got = after(mark, until: "pad up")
        check("누르기 신호가 그 자리(창 안 좌표)에 닿음 — 첫 클릭을 버리는 뷰인데도", why == nil && got.contains("pad down 100,60") && got.contains("pad up 100,60"), "\(String(describing: why)) · \(got)")
        check("…그 앱에게만 앞에 있다고 알렸고, 진짜로 앞에 나오지는 않음", since().contains("app active") && NSWorkspace.shared.frontmostApplication?.processIdentifier != pid)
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

        print("ghost probe: 이름으로 누르기")
        let things = run { await target.elements(limit: 60) } ?? []
        let saveThing = things.first { $0.kind == "버튼" && $0.name == "저장" }
        check("그 창에서 누를 수 있는 것을 이름 · 종류 · 자리와 함께 읽음", saveThing.map { $0.frame.contains(button) && $0.enabled } == true && things.contains { $0.kind == "버튼" && $0.name == "더 보기" }
              && things.contains { $0.kind == "글 칸" && $0.name == "이름" } && !things.contains { $0.name.isEmpty }, "\(things.map { "\($0.kind) \($0.name)" })")
        mark = heard().count
        let byName = run { await target.press(named: "저장", kind: nil, near: nil, wait: 0) }
        got = after(mark, until: "pressed")
        var namedDone = false
        if case .done(let what, let at)? = byName { namedDone = what.contains("저장") && abs(at.x - button.x) < 3 && abs(at.y - button.y) < 3 }
        check("이름으로 버튼을 누름", namedDone && got.contains("pressed save"), "\(String(describing: byName)) · \(got)")
        mark = heard().count
        let intoField = run { await target.press(named: "이름", kind: "글 칸", near: nil, wait: 0) }
        pause(0.15)
        let third = Array(" 셋".utf16)
        _ = target.text(third, down: true)
        _ = target.text(third, down: false)
        got = after(mark, until: "field")
        var fieldDone = false
        if case .done? = intoField { fieldDone = true }
        check("이름으로 글 칸에 들어가고, 이어서 친 글자가 그 칸에 들어감", fieldDone && got.contains { $0.hasPrefix("field ") && $0.hasSuffix(" 셋") }, "\(String(describing: intoField)) · \(got)")
        mark = heard().count
        let noSuch = run { await target.press(named: "없는 버튼", kind: nil, near: nil, wait: 0.3) }
        var toldWhatIsThere = false
        if case .missing(let among)? = noSuch { toldWhatIsThere = among.contains("버튼 \"저장\"") }
        check("없는 이름이면 아무것도 누르지 않고 거기 있는 것을 알림", toldWhatIsThere && !after(mark, until: nil, 0.2).contains { $0.hasPrefix("pressed") }, "\(String(describing: noSuch))")

        print("ghost probe: 오른쪽 클릭 메뉴 (진짜 메뉴: 화면에 잠깐 뜸)")
        // A real menu shows on a display: only while the user's hands are still.
        func idle() -> Double {
            let kinds: [CGEventType] = [.keyDown, .leftMouseDown, .rightMouseDown, .mouseMoved, .scrollWheel, .leftMouseDragged]
            return kinds.map { CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) }.min() ?? 0
        }
        let calm = Date().addingTimeInterval(25)
        while idle() < 2, Date() < calm { pause(0.2) }
        var menusTried = false
        if dark() {
            print("       건너뜀: 화면이 잠겼거나 디스플레이가 꺼짐")
        } else if idle() < 2 {
            print("       건너뜀: 손이 2초 동안 쉬는 때를 25초 안에 찾지 못함 (메뉴가 화면에 뜨므로 일하는 중에는 하지 않음)")
        } else {
            menusTried = true
            state("before menus")
            let frontAtMenus = NSWorkspace.shared.frontmostApplication?.processIdentifier
            mark = heard().count
            let one = run { await target.contextMenu(at: button, pick: ["복사"]) }
            got = after(mark, until: "picked")
            state("after one")
            check("열고 이름으로 고르는 것까지 한 번에 (설명이 있는 것: 메뉴를 보여 달라고 함)", one == .picked("복사") && got.contains("menu open") && got.contains("menu closed") && got.contains("picked 복사")
                  && !got.contains { $0.contains("right-down") }, "\(String(describing: one)) · \(got)")
            mark = heard().count
            let listed = run { await target.contextMenu(at: button, pick: []) }
            let open = after(mark, until: "menu open", 1)
            let deep = run { await target.contextMenu(at: button, pick: ["공유", "메시지"]) }
            got = after(mark, until: "picked")
            state("after deep")
            check("고르지 않고 열면 항목의 이름이 옴: 하위 메뉴 · 꺼진 것의 표시와 함께, 구분선 없이", listed == .opened(["복사", "이름 바꾸기…", "공유 ▸", "(꺼짐) 지우기"]) && open.contains("menu open"),
                  "\(String(describing: listed)) · \(open)")
            check("열려 있는 메뉴에서 하위 메뉴의 항목을 이름으로 고름 (메뉴를 다시 열지 않음)", deep == .picked("공유 → 메시지") && got.contains("picked 메시지") && got.filter { $0 == "menu open" }.count == 1,
                  "\(String(describing: deep)) · \(got)")
            mark = heard().count
            let wrong = run { await target.contextMenu(at: button, pick: ["없는 것"]) }
            got = after(mark, until: "menu closed")
            var toldItems = false
            if case .missing(_, let among)? = wrong { toldItems = among.contains("복사") && among.contains("공유 ▸") }
            state("after wrong")
            check("없는 이름이면 고르지 않고 메뉴를 닫은 뒤 거기 있던 이름을 알림", toldItems && got.contains("menu closed") && !got.contains { $0.hasPrefix("picked") }, "\(String(describing: wrong)) · \(got)")
            mark = heard().count
            let off = run { await target.contextMenu(at: button, pick: ["지우기"]) }
            let under = run { await target.contextMenu(at: button, pick: ["공유"]) }
            got = after(mark, until: nil, 0.5)
            state("after off")
            check("꺼진 항목 · 하위 메뉴만 가리킨 것은 고르지 않고 닫음", off == .off("지우기") && under == .deeper("공유", among: ["메일", "메시지"]) && !got.contains { $0.hasPrefix("picked") }
                  && got.filter { $0 == "menu open" }.count == got.filter { $0 == "menu closed" }.count, "\(String(describing: off)) · \(String(describing: under)) · \(got)")
            mark = heard().count
            let signalled = run { await target.contextMenu(at: menuPad, pick: ["복사"]) }
            got = after(mark, until: "picked")
            state("after signalled")
            check("설명이 없는 자리는 오른쪽 클릭 신호로 열고, 고르는 것은 똑같이 이름으로", signalled == .picked("복사") && got.contains { $0.hasPrefix("menu-pad right-down") } && got.contains("picked 복사"),
                  "\(String(describing: signalled)) · \(got)")
            mark = heard().count
            let none = run { await target.contextMenu(at: spot(100, 60), pick: []) }
            got = after(mark, until: "pad right-up", 1)
            state("after none")
            check("메뉴가 없는 자리에서는 오른쪽 클릭만 가고, 메뉴가 안 떴다고 알림", none == .unseen && got.contains("pad right-down 100,60") && !got.contains("menu open"), "\(String(describing: none)) · \(got)")
            mark = heard().count
            _ = run { await target.contextMenu(at: button, pick: []) }
            _ = after(mark, until: "menu open", 1)
            let beside = target.press(at: opener, clicks: 1, right: false)
            got = after(mark, until: "sheet", 2)
            state("after beside")
            check("메뉴가 열린 채 다른 것을 누르면 메뉴부터 닫고 누름", beside == .done && got.contains("menu closed") && got.contains { $0.hasPrefix("sheet") }, "\(beside) · \(got)")
            // What a pick opens is pressed by its name as soon as it is there: no look in between.
            mark = heard().count
            let renamed = run { await target.contextMenu(at: button, pick: ["이름 바꾸기"]) }
            let confirmed = run { await target.press(named: "확인", kind: nil, near: nil, wait: 2.5) }
            got = after(mark, until: "pressed confirm")
            var confirmDone = false
            if case .done? = confirmed { confirmDone = true }
            state("after renamed")
            check("고른 항목이 여는 것(0.5초 뒤에 뜨는 버튼)을 기다렸다가 이름으로 누름", renamed == .picked("이름 바꾸기…") && confirmDone && got.contains("pressed confirm"), "\(String(describing: renamed)) · \(String(describing: confirmed)) · \(got)")
            pause(0.3)
            check("그동안 앞에 있는 앱은 그대로이고, 열린 채 남은 메뉴가 없음", NSWorkspace.shared.frontmostApplication?.processIdentifier == frontAtMenus
                  && heard().filter { $0 == "menu open" }.count == heard().filter { $0 == "menu closed" }.count,
                  "\(heard().filter { $0 == "menu open" }.count) / \(heard().filter { $0 == "menu closed" }.count)")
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
        if !menusTried { print("       오른쪽 클릭 메뉴는 이번에 돌리지 않았음") }
        if tracing {
            print("  [trace] what the test app said, with when it arrived:")
            for (line, at) in said.timed { print(String(format: "    %.2f %@", at.timeIntervalSince(began), line)) }
        }
        print("ghost probe: \(passed) passed, \(failed) failed" + (undecided > 0 ? ", \(undecided) not decided (screen locked)" : ""))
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
        // Started from a shell whose own app is in front, this may come to the front just by starting: the
        // front goes straight back to the app that had it.
        if let front = ProcessInfo.processInfo.environment["ATFM_PROBE_FRONT"].flatMap({ pid_t($0) }) {
            for delay in [0.03, 0.1, 0.2, 0.4, 0.8] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier else { return }
                    NSRunningApplication(processIdentifier: front)?.activate()
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 90) { exit(0) }
        withExtendedLifetime(host) { app.run() }
    }
}

/// What the window host has said so far, line by line; filled from the pipe's own queue.
private final class GhostProbeLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = [], rest = "", times: [Date] = []
    func add(_ text: String) {
        lock.lock()
        rest += text
        var parts = rest.components(separatedBy: "\n")
        rest = parts.removeLast()
        lines += parts
        times += parts.map { _ in Date() }
        lock.unlock()
    }
    var timed: [(String, Date)] {
        lock.lock()
        defer { lock.unlock() }
        return Array(zip(lines, times))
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
    override func rightMouseDown(with event: NSEvent) {
        note("right-down", event)
        // A view with a menu of its own shows it, as any view does.
        if menu != nil { super.rightMouseDown(with: event) }
    }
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
private final class GhostProbeHost: NSObject, NSTextFieldDelegate, NSMenuDelegate {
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
        // A menu that opens on a right click: on a button that tells of itself, and on a view that does not.
        field.placeholderString = "이름"
        save.menu = contextMenu()
        let menuPad = GhostProbePad(frame: NSRect(x: 340, y: 56, width: 120, height: 40))
        menuPad.name = "menu-pad"
        menuPad.menu = contextMenu()
        late.frame = NSRect(x: 340, y: 14, width: 120, height: 32)
        late.target = self
        late.action = #selector(confirmed)
        late.isHidden = true
        for view in [pad, save, more, field, scroll, menuPad, late] as [NSView] { content.addSubview(view) }
        guard show(window) else { exit(1) }
        window.makeFirstResponder(pad)
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            print("app active")
            MainActor.assumeIsolated { self?.trace("active") }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            print("app inactive")
            MainActor.assumeIsolated { self?.trace("inactive") }
        }
        print("ready window=\(window.windowNumber) frame=\(words(window)) pad=\(words(topLeft(pad))) button=\(words(middle(save))) field=\(words(middle(field))) scroll=\(words(middle(scroll)))"
              + " opener=\(words(middle(more))) other=\(words(other)) menupad=\(words(middle(menuPad)))")
    }

    /// What a pick of "이름 바꾸기…" brings up half a second later.
    private let late = NSButton(title: "확인", target: nil, action: nil)

    private func contextMenu() -> NSMenu {
        func item(_ title: String) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: #selector(picked(_:)), keyEquivalent: "")
            item.target = self
            return item
        }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        menu.addItem(item("복사"))
        menu.addItem(item("이름 바꾸기…"))
        let share = NSMenuItem(title: "공유", action: nil, keyEquivalent: "")
        let under = NSMenu()
        under.autoenablesItems = false
        under.addItem(item("메일"))
        under.addItem(item("메시지"))
        share.submenu = under
        menu.addItem(share)
        menu.addItem(.separator())
        let delete = item("지우기")
        delete.isEnabled = false
        menu.addItem(delete)
        return menu
    }

    @objc private func picked(_ item: NSMenuItem) {
        print("picked \(item.title)")
        guard item.title.hasPrefix("이름 바꾸기") else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.late.isHidden = false }
    }

    @objc private func confirmed() { print("pressed confirm") }

    private func trace(_ label: String) {
        guard ProcessInfo.processInfo.environment["ATFM_PROBE_TRACE"] != nil, let window = windows.last(where: { $0.title == "시험 창" }) else { return }
        print("state \(label) frame=\(words(window)) visible=\(window.isVisible) key=\(window.isKeyWindow) active=\(NSApp.isActive) onscreen=\(window.occlusionState.contains(.visible)) windows=\(NSApp.windows.count)")
    }

    func menuWillOpen(_ menu: NSMenu) {
        print("menu open")
        trace("menu-open")
        // No menu stays on the user's screen, whatever becomes of the test.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { menu.cancelTracking() }
    }

    func menuDidClose(_ menu: NSMenu) {
        print("menu closed")
        trace("menu-closed")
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
