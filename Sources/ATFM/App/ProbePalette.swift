import AppKit

/// ATFM_PROBE_PALETTE=1: the command palette's parts that decide things — how typing is matched, what a line asks
/// for, what comes first — on made-up things. No window, no keys, and nothing is done: what would be done is only
/// written down.
extension Probe {
    @MainActor
    static func probePalette() {
        var passed = 0, failed = 0
        // What the installed app has saved may well be there: the probe only must not change it.
        let realUsage = UserDefaults.standard.data(forKey: "paletteUsage")
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            if ok { passed += 1 } else { failed += 1 }
            print("  \(ok ? "✓" : "✗") \(name)\(ok ? "" : " — " + detail())")
        }

        // Made-up state and things kept.
        let now = Date()
        var world = PaletteWorld()
        world.backlightAvailable = true
        world.muted = false
        func clip(_ id: Int64, _ text: String, _ app: String, _ ago: TimeInterval) -> ClipItem {
            ClipItem(id: id, createdAt: now.addingTimeInterval(-ago), kind: .text, text: text, app: SourceApp(name: app, bundleID: nil, path: nil),
                     byteCount: text.utf8.count, imageWidth: 0, imageHeight: 0, hash: "h\(id)")
        }
        world.clips = [
            clip(5, "https://example.com/atfm/release-notes", "Safari", 40),
            clip(4, "회의록 초안: 다음 주 화요일까지 발표 자료 정리", "메모", 600),
            clip(3, "let palette = CommandPalette()", "Xcode", 3_600),
            clip(2, "서울특별시 가나구 다라로 123", "지도", 7_200),
            clip(1, "회의실 예약 번호 A-2417", "Mail", 90_000),
        ]
        func todo(_ text: String, done: Bool = false, someday: Bool = false) -> ChecklistItem {
            ChecklistItem(id: UUID(), text: text, isDone: done, createdAt: now, doneAt: done ? now : nil, isSomeday: someday)
        }
        world.todos = [todo("발표 자료 초안 쓰기"), todo("우유 사기"), todo("회의 안건 정리해서 보내기"), todo("기타 줄 갈기", someday: true)]
        var first = QuickNote(), second = QuickNote()
        first.text = "독서 기록\n이번 달에 읽은 책 정리\n회의 때 추천받은 책도 적기"
        second.text = "여행 준비물\n충전기, 여권, 우산"
        world.notes = [first, second]

        var done: [PaletteAction] = []
        let palette = CommandPalette(remembers: false)
        palette.perform = { done.append($0) }
        palette.debugOpen(with: world)
        func top(_ text: String) -> PaletteItem? {
            palette.query = text
            return palette.results.first
        }
        func titles(_ count: Int = 4) -> String { palette.results.prefix(count).map(\.title).joined(separator: " | ") }

        print("command palette — typing")
        for typed in ["ㅋ", "크", "클", "클ㄹ", "클리", "클립", "클립ㅂ", "클립보", "클립보드"] {
            check("\"\(typed)\" → 클립보드", top(typed)?.id == "tab.clipboard", titles())
        }
        for typed in ["ㅌ", "타", "탕", "타이", "타임", "타이머"] {
            check("\"\(typed)\" → 타이머", top(typed)?.id == "tab.timers", titles())
        }
        check("ㅋㄹㅂㄷ (first consonants) → 클립보드", top("ㅋㄹㅂㄷ")?.id == "tab.clipboard", titles())
        check("ㅊㅌㅍㄹ → 채팅 프라이버시", top("ㅊㅌㅍㄹ")?.action == .openTab(.privacy), titles())
        check("ㅊㅌ ㅍㄹㅇㅂㅅ with a space → 채팅 프라이버시", top("ㅊㅌ ㅍㄹㅇㅂㅅ")?.action == .openTab(.privacy), titles())
        check("ㅎㅁ ㅈㄱ → 화면 잠금", top("ㅎㅁ ㅈㄱ")?.action == .lockScreen, titles())
        check("ㅂ alone finds the ㅂ that starts 보, not the one under 립",
              PaletteMatch.place(PaletteKey("ㅂ"), in: PaletteKey("클립")) == 0 && PaletteMatch.place(PaletteKey("ㅂ"), in: PaletteKey("클립보드")) == 55)
        check("다크 is not read as ㄷㅋ: nothing about 자동 클릭 comes up", { palette.query = "다크"; return !palette.results.contains { $0.id == "tab.autoclick" || $0.id == "act.autoclick" } }(), titles(6))
        check("clip → 클립보드 by its other name", top("clip")?.id == "tab.clipboard", titles())
        check("CLIP in capitals too", top("CLIP")?.id == "tab.clipboard", titles())
        check("todo → 체크리스트", top("todo")?.id == "tab.checklist", titles())
        check("clp (letters in order) → 클립보드", top("clp")?.id == "tab.clipboard", titles())
        check("잠자기 → 절전 방지 (tab first, then the switch)", { palette.query = "잠자기"; let ids = palette.results.prefix(2).map(\.id); return ids == ["tab.awake", "act.awake"] }(), titles())
        check("색상 → 화면 색상 추출", top("색상")?.action == .pickColor, titles())
        check("다크 → ATFM 모양: 다크", top("다크")?.action == .appearance(.dark), titles())
        check("타이머 시작 (two words) → the action", top("타이머 시작")?.action == .timerStart, titles())
        check("next → 다음 곡", top("next")?.action == .nextTrack, titles())
        check("zzzqq finds nothing but the four places to put it", { palette.query = "zzzqq"; return palette.results.map(\.id) == ["more.todo", "more.note", "more.dict", "more.translate"] }(), titles(6))
        check("one letter that finds nothing leaves the list empty", { palette.query = "ㅙ"; return palette.results.isEmpty }(), titles())

        print("command palette — a length of time")
        let lengths: [(String, Double?)] = [
            ("타이머 25분", 1500), ("25분", 1500), ("25분 타이머", 1500), ("타이머 5", 300), ("timer 5", 300), ("1시간 30분", 5400), ("1시간 반", 5400), ("1.5시간", 5400),
            ("90초", 90), ("10m", 600), ("1h 30m", 5400), ("1h30m", 5400), ("2 min 30 sec", 150), ("타이머 1:30", 90), ("타이머 1:30:00", 5400), ("5분 후", 300), ("타이머 10분 시작", 600),
            ("25", nil), ("타이머", nil), ("타이머 시작", nil), ("25분 회의", nil), ("10mb", nil), ("1:30", nil), ("3시", nil), ("타이머 0", nil), ("타이머 200시간", nil), ("분", nil),
        ]
        for (text, expected) in lengths {
            let got = PaletteParser.duration(text)
            check("\"\(text)\" → \(expected.map { "\(Int($0))초" } ?? "not a length")", got == expected, "got \(got.map { "\($0)" } ?? "nil")")
        }
        check("words for 5400 s are 1시간 30분", PaletteParser.words(for: 5400) == "1시간 30분", PaletteParser.words(for: 5400))
        check("타이머 25분: one row for it, on top, though 타이머 25분 is a command too", {
            palette.query = "타이머 25분"
            return palette.results.first?.action == .startTimer(1500) && palette.results.filter { $0.action == .startTimer(1500) }.count == 1
        }(), titles())
        check("40분 → 40분 타이머 시작", top("40분")?.title == "40분 타이머 시작", titles())

        print("command palette — a sum")
        let sums: [(String, String?)] = [("12*3", "36"), ("2^10", "1,024"), ("sqrt(16)+1", "5"), ("(3+4)×2", "14"), ("= 7", "7"), ("100/8", "12.5"),
                                         ("25", nil), ("e", nil), ("hello", nil), ("2026-12-19", nil), ("010-1234-5678", nil), ("10m", nil), ("타이머 5", nil)]
        for (text, expected) in sums {
            let got = PaletteParser.calculation(text)?.result
            check("\"\(text)\" → \(expected ?? "not a sum")", got == expected, "got \(got ?? "nil")")
        }
        check("12*3: the answer is the first row and Enter copies it", top("12*3")?.action == .copyText("36"), titles())
        check("2^10 is shown as 1,024 and copied as 1024", top("2^10")?.title == "= 1,024" && top("2^10")?.action == .copyText("1024"), titles())

        print("command palette — words for somewhere")
        check("할 일 우유 사기 → the checklist", top("할 일 우유 사기")?.action == .addTodo("우유 사기", someday: false), titles())
        check("todo buy milk", top("todo buy milk")?.action == .addTodo("buy milk", someday: false), titles())
        check("언젠가 기타 배우기 → someday", top("언젠가 기타 배우기")?.action == .addTodo("기타 배우기", someday: true), titles())
        check("메모 내일 우산 → a note", top("메모 내일 우산")?.action == .newNote("내일 우산"), titles())
        check("기억 내 이름은 김하늘 → told to the assistant", top("기억 내 이름은 김하늘")?.action == .tell("내 이름은 김하늘"), titles())
        check("사전 apple", top("사전 apple")?.action == .lookUp("apple"), titles())
        check("번역 좋은 아침", top("번역 좋은 아침")?.action == .translate("좋은 아침"), titles())
        check("ai 오늘 날씨 → the chat's field, not sent", top("ai 오늘 날씨")?.action == .askAI("오늘 날씨"), titles())
        check("할 일 alone is still the tab", top("할 일")?.id == "tab.checklist", titles())
        check("메모 alone is still the tab", top("메모")?.id == "tab.notes", titles())

        print("command palette — things kept")
        check("우유 → the thing to do", top("우유")?.action == .toggleTodo(world.todos[1].id), titles())
        check("ㅇㅇ ㅅㄱ → the thing to do by first consonants", top("ㅇㅇ ㅅㄱ")?.action == .toggleTodo(world.todos[1].id), titles())
        check("여권 → the note it is in, with the line it is on", { palette.query = "여권"; return palette.results.first?.action == .openNote(second.id) && palette.results.first?.subtitle == "충전기, 여권, 우산" }(), titles())
        check("example.com → the copied link", top("example.com")?.action == .copyClip(5), titles())
        check("예약 번호 → the copied line", top("예약 번호")?.action == .copyClip(1), titles())
        check("회의: to do, then the note, then copied — newest copy first", {
            palette.query = "회의"
            let kinds = palette.results.prefix(4).map(\.kind)
            let clips = palette.results.filter { $0.kind == .clip }.map(\.action)
            return kinds == [.todo, .note, .clip, .clip] && clips == [.copyClip(4), .copyClip(1)]
        }(), palette.results.prefix(6).map { "\($0.kind.rawValue):\($0.title)" }.joined(separator: " | "))
        check("발표: a command would come before what is kept; here the thing to do leads", top("발표")?.kind == .todo, titles())
        check("타이머 never brings up a copied text", { palette.query = "타이머"; return !palette.results.contains { $0.kind == .clip } }(), titles(8))
        check("one key does not go through everything copied", { palette.query = "l"; return !palette.results.contains { $0.kind == .clip } }(), titles(8))

        print("command palette — state")
        check("절전 방지 is offered as 켜기 while it is off", { palette.query = "절전"; return palette.results.contains { $0.title == "절전 방지 켜기" && $0.action == .keepAwake(true) } }(), titles())
        check("메뉴 막대 배터리 is not offered without a battery", { palette.query = "배터리"; return !palette.results.contains { if case .batteryBar = $0.action { return true } else { return false } } }(), titles())
        var busy = world
        busy.awake = true
        busy.batteryBarOn = true
        busy.timerRunning = true
        busy.watching = true
        busy.muted = true
        busy.appearance = .dark
        palette.debugOpen(with: busy)
        check("메뉴 막대 배터리 is offered as 숨기기 while it shows", { palette.query = "배터리 퍼센트"; return palette.results.contains { $0.action == .batteryBar(false) } }(), titles())
        check("…and as 끄기 while it is on", { palette.query = "절전"; return palette.results.contains { $0.title == "절전 방지 끄기" && $0.action == .keepAwake(false) } }(), titles())
        check("a running timer offers 일시 정지, 1분 더 and 지우기, not 시작", {
            palette.query = "타이머"
            let actions = palette.results.map(\.action)
            return actions.contains(.timerPause) && actions.contains(.timerAddMinute) && actions.contains(.timerReset) && !actions.contains(.timerStart)
        }(), titles(8))
        check("…and a new one says it replaces it", top("타이머 3분")?.subtitle == "지금 타이머를 지우고 새로 시작", palette.results.first?.subtitle ?? "nil")
        check("상시 감시 끄기 while it watches", { palette.query = "상시"; return palette.results.contains { $0.action == .assistantWatch(false) } }(), titles())
        check("음소거 풀기 while muted", top("음소거")?.action == .mute(false), titles())
        check("the look in use is not offered again", { palette.query = "모양"; return !palette.results.contains { $0.action == .appearance(.dark) } && palette.results.contains { $0.action == .appearance(.light) } }(), titles())
        var plain = world
        plain.backlightAvailable = false
        plain.muted = nil
        palette.debugOpen(with: plain)
        check("no keyboard light, no mute: neither is offered", { palette.query = "백라이트"; let a = palette.results.contains { $0.kind == .action }; palette.query = "음소거"; return !a && !palette.results.contains { $0.kind == .action } }(), titles())

        print("command palette — choosing")
        palette.debugOpen(with: world)
        check("nothing typed: every tab and action is listed, tabs first", palette.results.count > 50 && palette.results.first?.id == "tab.clipboard" && palette.recentCount == 0, "\(palette.results.count) rows")
        palette.query = "타이머"
        palette.move(1)
        let second2 = palette.selected?.id
        palette.move(-1)
        check("↓ then ↑ comes back to the first row", palette.selection == 0 && second2 != palette.results.first?.id)
        palette.move(-1)
        check("↑ from the first row goes round to the last", palette.selection == palette.results.count - 1)
        palette.query = "잠금"
        palette.run()
        check("Enter does the chosen thing once and closes", done == [.lockScreen] && !palette.isOpen, "\(done)")
        palette.debugOpen(with: world)
        check("opened again: the line is empty and what was used is on top", palette.query.isEmpty && palette.recentCount == 1 && palette.results.first?.action == .lockScreen, titles())
        // "ㅅ" finds 시스템, 설정, 사운드 … in their order; using 사운드 a few times moves it up.
        let before = { () -> Int in palette.query = "사"; return palette.results.firstIndex { $0.id == "tab.sound" } ?? -1 }()
        for _ in 0..<3 {
            palette.query = "사운드"
            palette.run()
            palette.debugOpen(with: world)
        }
        let after = { () -> Int in palette.query = "사"; return palette.results.firstIndex { $0.id == "tab.sound" } ?? -1 }()
        check("a tab used three times moves up for the same typing (\(before) → \(after))", before > 0 && after == 0, titles())
        palette.query = "우유"
        palette.run()
        palette.debugOpen(with: world)
        check("things kept are not counted as used", palette.recentCount == 2, "\(palette.recentCount)")
        palette.forgetUsage()
        check("forgetting what was used", palette.recentCount == 0 && !palette.hasUsage)
        check("nothing was written to the real settings", UserDefaults.standard.data(forKey: "paletteUsage") == realUsage || !CommandPalette.scratch)

        print("command palette — speed")
        var big = world
        let words = ["회의", "발표", "자료", "링크", "주소", "예약", "초안", "정리", "release", "notes", "palette", "example"]
        var many: [ClipItem] = []
        for index in 0..<1500 {
            var parts: [String] = []
            for step in 0..<24 {
                let word: String = words[(index * 7 + step * 5) % words.count]
                parts.append(word + String(index % 97))
            }
            many.append(clip(Int64(index + 10), parts.joined(separator: " "), "메모", Double(index) * 30))
        }
        big.clips = many
        palette.debugOpen(with: big)
        var began = Date()
        palette.query = "회"
        palette.query = "회의"
        let firstMs = Date().timeIntervalSince(began) * 1000
        began = Date()
        for typed in ["회의ㅈ", "회의자", "회의잘", "회의자료", "release", "release notes", "ㅎㅇ", "12*3", "타이머 25분", "zzzz"] { palette.query = typed }
        let eachMs = Date().timeIntervalSince(began) * 1000 / 10
        print(String(format: "  1500 copied texts: the first two keys %.1f ms (reading them all once), then %.2f ms a key", firstMs, eachMs))
        check("fast enough to type against", firstMs < 400 && eachMs < 40, String(format: "%.1f / %.2f ms", firstMs, eachMs))
        palette.query = "회의"
        check("at most six copied texts are shown, the best of the newest", palette.results.filter { $0.kind == .clip }.count == 6)

        print("command palette: \(passed) passed, \(failed) failed")
    }
}
