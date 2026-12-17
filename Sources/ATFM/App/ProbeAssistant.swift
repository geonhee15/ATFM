import AppKit

/// ATFM_PROBE_ASSISTANT=1: the assistant's parts that decide things — when to look, when to speak up, what is
/// kept — run through made-up days and answers. No screen, no keys, no network.
extension Probe {
    /// ATFM_PROBE_ASSISTANT=eye: one real picture of the screen, in memory only and only when that is allowed
    /// already — its size, how long it took, and whether there is anything on it. Nothing is shown, saved or sent.
    @MainActor
    static func probeAssistantEye() {
        print("assistant eye: preflight \(CGPreflightScreenCaptureAccess()), scratch \(AssistantCenter.scratch)")
        guard CGPreflightScreenCaptureAccess(), !AssistantCenter.scratch else { return print("assistant eye: not allowed here — nothing tried") }
        var done = false
        Task { @MainActor in
            defer { done = true }
            for width in [1440, 1680] {
                let began = Date()
                do {
                    let picture = try await ScreenEye.look(width: CGFloat(width), hiding: Set(ScreenEye.hiddenAtFirst.map(\.id)))
                    let levels = Set(picture.print).count
                    print(String(format: "assistant eye: %d × %d, %d KB, %.0f ms, %d grey levels, display %.0f × %.0f", picture.width, picture.height, picture.jpeg.count / 1024,
                                 Date().timeIntervalSince(began) * 1000, levels, picture.bounds.width, picture.bounds.height))
                } catch { print("assistant eye: \(error)") }
            }
            // The same screen through the older way to take one, to compare: numbers only.
            if let picture = try? await ScreenEye.look(width: 1440, hiding: []), let main = NSScreen.screens.first, let other = ScreenTools.capture(rect: main.frame, belowWindow: nil) {
                let windows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []).filter { ($0[kCGWindowLayer as String] as? Int ?? 0) == 0 }.count
                let print = ScreenEye.print(of: other)
                Swift.print(String(format: "assistant eye: against the older capture %.3f differs; grey levels %d and %d, mean %d and %d; %d ordinary windows on screen", ScreenEye.difference(picture.print, print),
                                   Set(picture.print).count, Set(print).count, picture.print.reduce(0) { $0 + Int($1) } / picture.print.count, print.reduce(0) { $0 + Int($1) } / print.count, windows))
            }
            let began = Date()
            for _ in 0..<20 { _ = ScreenEye.scene(); _ = ScreenEye.idle; _ = ScreenEye.isTypingSecret }
            print(String(format: "assistant eye: one beat %.2f ms", Date().timeIntervalSince(began) * 50))
        }
        let until = Date().addingTimeInterval(15)
        while !done, Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
    }

    @MainActor
    static func probeAssistant() {
        var failed = 0, passed = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            if ok { passed += 1 } else { failed += 1 }
            print("  \(ok ? "✓" : "✗") \(name)\(detail.isEmpty ? "" : " — \(detail)")")
        }
        let start = Date(timeIntervalSince1970: 1_797_500_000)

        print("assistant probe: 언제 볼까")
        do {
            /// Ten-second beats over some minutes; `idle` says how long the hands have been still at a moment.
            func day(_ minutes: Double, pace: LookPace = .three, switches: [Double] = [], idle: (Double) -> Double) -> [(Double, LookTrigger)] {
                var sense = WatchSense(), looks: [(Double, LookTrigger)] = []
                sense.pace = pace.seconds
                sense.begin(at: start)
                var pending = switches
                for second in stride(from: 10.0, through: minutes * 60, by: 10) {
                    let now = start.addingTimeInterval(second)
                    while let next = pending.first, next <= second { sense.switchedApp(at: start.addingTimeInterval(next)); pending.removeFirst() }
                    if let why = sense.reason(at: now, idle: idle(second)) {
                        sense.looked(why, at: now, idle: idle(second))
                        looks.append((second, why))
                    }
                }
                return looks
            }
            let busy = day(30) { _ in 2 }
            check("손을 쉬지 않으면 3분마다", busy.map(\.1).allSatisfy { $0 == .routine } && busy.count == 10 && busy[0].0 == 20, "\(busy.count)번, 처음 \(busy[0].0)초")
            check("간격 1분 · 10분", day(30, pace: .minute) { _ in 2 }.count == 30 && day(30, pace: .ten) { _ in 2 }.count == 3)
            let pause = day(10) { $0 < 100 ? 2 : $0 < 270 ? $0 - 100 : 2 }
            check("멈춘 지 40초쯤에 한 번, 같은 멈춤은 두 번 안 봄", pause.filter { $0.1 == .stall }.count == 1, pause.map { "\(Int($0.0)):\($0.1.rawValue)" }.joined(separator: " "))
            let twice = day(12) { s in s < 100 ? 2 : s < 160 ? s - 100 : s < 400 ? 2 : s < 460 ? s - 400 : 2 }
            check("두 번 멈추면 두 번 봄", twice.filter { $0.1 == .stall }.count == 2)
            check("자리를 비우면 안 봄", day(60) { $0 < 60 ? 2 : $0 - 60 }.allSatisfy { $0.0 < 60 + WatchSense.awayAfter })
            let hop = day(10, switches: (0..<10).map { 90 + Double($0) * 5 }) { _ in 1 }
            check("앱을 오가면 한 번", hop.filter { $0.1 == .thrash }.count == 1, hop.map { "\(Int($0.0)):\($0.1.rawValue)" }.joined(separator: " "))
            let gaps = day(120, pace: .minute, switches: (0..<400).map { Double($0) * 9 }) { s in s.truncatingRemainder(dividingBy: 130) }
            check("어떤 경우에도 1분에 한 번 넘게 안 봄", zip(gaps, gaps.dropFirst()).allSatisfy { $1.0 - $0.0 >= WatchSense.leastGap }, "\(gaps.count)번 / 2시간")
        }

        print("assistant probe: 응 / 아니로 배우기")
        do {
            func signal(_ kind: HelpKind, _ app: String, _ trigger: LookTrigger = .stall, _ sure: Double = 0.7) -> HelpSignal {
                HelpSignal(kind: kind, trigger: trigger, app: app, appName: app, confidence: sure)
            }
            var policy = HelpPolicy()
            check("아무것도 모를 때는 확실해 보일 때만", policy.offers(signal(.error, "a"), dice: 0.9) && !policy.offers(signal(.error, "a", .stall, 0.5), dice: 0.9))
            let before = policy
            policy.learn(signal(.error, "a"), .none)
            check("무응답으로는 배우지 않음", policy.weights == before.weights && policy.bias == before.bias && policy.missed == 1)
            let fresh = policy.chance(signal(.searching, "safari"))
            for _ in 0..<3 { policy.learn(signal(.searching, "safari"), .no) }
            let afterNo = policy.chance(signal(.searching, "safari")), elsewhere = policy.chance(signal(.error, "xcode", .routine))
            check("아니 3번이면 그 순간에는 조용해짐", afterNo < 0.3, String(format: "%.2f → %.2f", fresh, afterNo))
            check("다른 순간은 덜 영향받음", elsewhere > afterNo + 0.2, String(format: "%.2f", elsewhere))
            for _ in 0..<6 { policy.learn(signal(.error, "xcode"), .yes) }
            let hesitant = policy.chance(signal(.error, "xcode", .stall, 0.45))
            check("응이 쌓이면 덜 확실해도 말을 걺", hesitant > 0.5, String(format: "%.2f", hesitant))
            for _ in 0..<8 { policy.learn(signal(.searching, "safari"), .yes) }
            check("마음이 바뀌면 따라 바뀜", policy.chance(signal(.searching, "safari")) > 0.5, String(format: "%.2f", policy.chance(signal(.searching, "safari"))))
            for _ in 0..<500 { policy.learn(signal(.writing, "pages"), .no) }
            check("값이 한없이 커지지 않음", policy.weights.values.allSatisfy { abs($0) <= HelpPolicy.furthest } && abs(policy.bias) <= HelpPolicy.furthest)
            var quiet = HelpPolicy(), pauses: [Int] = []
            for _ in 0..<5 { quiet.learn(signal(.error, "a"), .no); pauses.append(Int(quiet.pause / 60)) }
            quiet.learn(signal(.error, "a"), .yes)
            check("아니가 이어지면 쉬는 시간이 길어지고, 응이면 돌아옴", pauses == [15, 30, 60, 120, 120] && quiet.pause == 300, "\(pauses)분")
            // A made-up person who wants help with errors and never while searching; Claude is equally sure each time.
            var learner = HelpPolicy(), dice = SystemRandomNumberGenerator(), late = (good: 0, bad: 0)
            for round in 0..<200 {
                let wants = round % 2 == 0, now = signal(wants ? .error : .searching, wants ? "xcode" : "safari")
                guard learner.offers(now, dice: Double.random(in: 0..<1, using: &dice)) else { continue }
                learner.learn(now, wants ? .yes : .no)
                if round >= 100 { if wants { late.good += 1 } else { late.bad += 1 } }
            }
            check("200번 뒤: 반기는 때는 다 걸고, 싫은 때는 거의 안 걺", late.good == 50 && late.bad <= 10, "\(late.good)/50 · \(late.bad)/50")
        }

        print("assistant probe: 기억")
        do {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("atfm-probe-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let memory = AssistantMemory(directory: folder)
            let now = Date()
            memory.note(title: "첫 일", detail: "ClipboardStore를 고침", app: "Xcode", dayTitle: "클립보드 손보는 날", at: now)
            memory.note(title: "", detail: "", app: "Xcode", dayTitle: "", at: now.addingTimeInterval(300))
            check("새로운 것이 없으면 시간만 늘어남", memory.today?.notes.count == 1 && memory.today?.notes[0].until == now.addingTimeInterval(300))
            memory.note(title: "둘째 일", detail: "물리 숙제 3번", app: "미리보기", dayTitle: "클립보드와 물리", at: now.addingTimeInterval(600))
            let page = (try? String(contentsOf: memory.url(day: AssistantMemory.key(now)), encoding: .utf8)) ?? ""
            check("하루 파일: 날짜와 제목, 시각, 내용", page.hasPrefix("# \(AssistantMemory.longDay(AssistantMemory.key(now))) · 클립보드와 물리") && page.contains("### \(AssistantMemory.clock(now))") && page.contains("물리 숙제 3번"))
            memory.add("Swift를 씀", to: .howIWork); memory.add("- Swift를 씀", to: .howIWork)
            check("같은 사실은 한 번만", memory.read(.howIWork) == "- Swift를 씀")
            memory.write((0..<60).map { "- 사실 \($0) 번째로 알게 된 것" }.joined(separator: "\n"), to: .solved)
            check("거의 다 지운 다시 쓰기는 받지 않음", !memory.accept("- 하나", for: .solved) && !memory.accept("", for: .solved) && memory.read(.solved).contains("사실 59"))
            try? "# 나에 대해\n\n- 손으로 고침\n".write(to: memory.url(.aboutMe), atomically: true, encoding: .utf8)
            check("손으로 고친 파일을 읽음", memory.read(.aboutMe) == "- 손으로 고침" && memory.prompt(whileLooking: true).contains("손으로 고침"))
            check("찾기", memory.search("물리 숙제").contains("둘째 일") && memory.search("없는낱말") == "찾은 것이 없음")
            let again = AssistantMemory(directory: folder)
            check("다시 켜도 그대로", again.today?.notes.count == 2 && again.catalog == memory.catalog)
            let mode = (try? FileManager.default.attributesOfItem(atPath: memory.folder.path)[.posixPermissions] as? Int) ?? 0
            check("폴더는 나만 열 수 있음", mode == 0o700, String(mode, radix: 8))
            check("메인 파일이 모두를 가리킴", ((try? String(contentsOf: memory.mainFile, encoding: .utf8)) ?? "").contains("days/\(AssistantMemory.key(now)).md"))
        }

        print("assistant probe: 읽기와 손")
        do {
            check("빈칸 다듬기", ScreenLook.blank("\"문서를 읽는 중인 것 같은데 맞아?\"") == "문서를 읽는 중인 것" && ScreenLook.blank("빌드가 안 되는 것 같아.") == "빌드가 안 되는 것", "\(ScreenLook.blank("빌드가 안 되는 것 같아."))")
            check("엉뚱한 JSON은 버림", ScreenLook(json: "아니요") == nil && ScreenLook(json: "{\"confidence\": 400}")?.confidence == 1)
            check("글과 코드 나누기", AnswerPart.split("하나\n```swift\nlet a = 1\n```\n둘") == [.words("하나"), .code("let a = 1"), .words("둘")] && AnswerPart.split("```\n열린 코드") == [.code("열린 코드")])
            func combo(_ text: String) -> String { (try? AssistantHands.combination(text)).map { "\($0.0):\($0.1.rawValue)" } ?? "x" }
            check("단축키 이름", combo("super+shift+4") == "21:\(CGEventFlags([.maskCommand, .maskShift]).rawValue)" && combo("Return") == "36:0" && combo("ctrl+Tab") == "48:\(CGEventFlags.maskControl.rawValue)" && combo("super+plus") == "24:\(CGEventFlags([.maskCommand, .maskShift]).rawValue)" && combo("hyper+q") == "x" && combo("Page_Down") == "121:0")
            let display = CGSize(width: 3456, height: 2234)
            let sizes = [1440, 1680, 2560].map { ScreenEye.fit(display, width: CGFloat($0)) }
            check("사진 크기가 한도 안", sizes.allSatisfy { ($0.width + 27) / 28 * (($0.height + 27) / 28) <= 4784 && max($0.width, $0.height) <= 2576 }, sizes.map { "\($0.width)×\($0.height)" }.joined(separator: " "))
            let a = [UInt8](repeating: 100, count: 48 * 30)
            var clock = a, window = a
            for index in 0..<48 { clock[index] = 200 }
            for index in 480..<960 { window[index] = 160 }
            check("메뉴 막대 시계만 바뀌면 같은 화면", ScreenEye.difference(a, clock) == 0 && ScreenEye.difference(a, window) > 0.3)
            check("시크릿 창 알아보기", ScreenScene(windowTitle: "새 시크릿 탭 - Chrome(시크릿)").isPrivateWindow && ScreenScene(windowTitle: "Start — 개인정보 보호 브라우징").isPrivateWindow && !ScreenScene(windowTitle: "숙제").isPrivateWindow)
        }

        print("assistant probe: F키가 미디어 키로 올 때")
        do {
            let keys = MediaKeyShortcuts()
            var got: [String] = []
            keys.onKey = { got.append($0.display); return true }
            // Set without refreshing the tap: this probe must not listen to the real keyboard.
            func press(_ key: Int, _ flags: NSEvent.ModifierFlags, up: Bool = false, repeats: Bool = false) -> Bool {
                keys.handle(data: key << 16 | (up ? 0x0B00 : 0x0A00) | (repeats ? 1 : 0), flags: flags)
            }
            keys.debugSet([KeyCombo(keyCode: 122, flags: .command), KeyCombo(keyCode: 101, flags: .command)])
            let first = [press(3, .command), press(3, .command, repeats: true), press(3, .command, up: true)]
            check("⌘ + 밝기 내리기 = ⌘F1, 누름과 뗌을 모두 가로챔", first == [true, true, true] && got == ["⌘F1"])
            check("⌘ + 다음 곡 = ⌘F9", press(17, .command) && press(17, [], up: true) && got == ["⌘F1", "⌘F9"])
            check("그냥 밝기 · 다음 곡은 건드리지 않음", !press(3, []) && !press(3, [], up: true) && !press(17, []) && !press(2, .command) && !press(3, [.command, .shift]) && got.count == 2)
            check("듣고 있지 않음", !keys.isListening)
        }
        print("assistant probe: \(passed) passed, \(failed) failed")
    }
}
