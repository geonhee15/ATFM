import AppKit
import SwiftUI

/// A Mac that is made up: what is in front, where the windows are, what the screen looks like — and a list of
/// what was "posted" to it instead of a real mouse and keyboard.
@MainActor
final class FakeWorld: HandsWorld {
    var lastTouch = Date.distantPast
    var isLocked = false
    var isTypingSecret = false
    var frontApp = "com.example.notes"
    var mouse = CGPoint(x: 10, y: 10)
    var displays = [HandsDisplay(id: 1, bounds: CGRect(x: 0, y: 0, width: 1440, height: 900))]
    var list = [HandsWindow(id: 7, owner: 2, frame: CGRect(x: 100, y: 100, width: 900, height: 600), layer: 0)]
    var own: CGRect?
    var blind = false
    /// What the screen shows: flat grey, or something different at every glance.
    var tone: UInt8 = 100
    var moving = false
    var patch: (cells: Range<Int>, tone: UInt8)?
    var posted: [HandsInput] = []
    var looks = 0, glances = 0
    /// What the screen showed at each picture taken.
    var lookTones: [UInt8] = []
    var zoomed: [CGRect] = []
    var onPost: ((HandsInput) -> Void)?
    /// A world that knows its own input from the user's, what the last touch was, and how often it was asked to watch.
    var tells = false
    var kind: TouchKind?
    var watching = 0
    var tellsOwnInput: Bool { tells }
    var touchKind: TouchKind? { kind }
    func watchTouches(_ on: Bool) { watching += on ? 1 : -1 }

    func windows() -> [HandsWindow] { list }
    func isOwn(_ point: CGPoint) -> Bool { own?.contains(point) ?? false }

    private func print() -> [UInt8] {
        if moving { tone = tone == 100 ? 180 : 100 }
        var cells = [UInt8](repeating: tone, count: 48 * 30)
        if let patch { for index in patch.cells { cells[index] = patch.tone } }
        return cells
    }

    private func bounds(_ display: CGDirectDisplayID?) -> (CGDirectDisplayID, CGRect) {
        let found = displays.first { $0.id == display } ?? displays[0]
        return (found.id, found.bounds)
    }

    func look(display: CGDirectDisplayID?, width: CGFloat, hiding: Set<String>) async throws -> ScreenPicture {
        if blind { throw ScreenEyeError.notAllowed }
        looks += 1
        lookTones.append(tone)
        let (id, box) = bounds(display)
        return ScreenPicture(jpeg: Data([0xFF, 0xD8, 0xFF, 0xD9]), width: Int(width), height: Int(width * box.height / box.width), bounds: box, print: print(), display: id)
    }

    func zoom(_ region: CGRect, display: CGDirectDisplayID?, hiding: Set<String>) async throws -> ScreenPicture {
        zoomed.append(region)
        return ScreenPicture(jpeg: Data([0xFF, 0xD8, 0xFF, 0xD9]), width: 1568, height: 600, bounds: region, print: print(), display: bounds(display).0)
    }

    func glance(display: CGDirectDisplayID?, hiding: Set<String>) async -> [UInt8]? {
        glances += 1
        return blind ? nil : print()
    }

    func post(_ input: HandsInput) {
        posted.append(input)
        onPost?(input)
    }

    var words: [String] { posted.map(\.words) }
    var downs: Int { posted.filter { if case .mouse(.down, _, 0, _, _) = $0 { return true } else { return false } }.count }
    var ups: Int { posted.filter { if case .mouse(.up, _, 0, _, _) = $0 { return true } else { return false } }.count }
}

extension Probe {
    /// ATFM_PROBE_ASSISTANT=windows: how the real window list looks to the hands — numbers only (layers, sizes,
    /// counts), no names, no titles, nothing of what the windows show.
    @MainActor
    static func probeAssistantWindows() {
        guard !AssistantHands.dry else { return print("windows probe: made-up data — nothing to list") }
        let world = SystemWorld.shared
        let screens = world.displays.map(\.bounds)
        let listed = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        var layers: [Int: (count: Int, veils: Int)] = [:]
        for entry in listed {
            guard let box = entry[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: box) else { continue }
            let layer = entry[kCGWindowLayer as String] as? Int ?? 0
            let veil = SystemWorld.isVeil(HandsWindow(id: 0, owner: 0, frame: frame, layer: layer), screens: screens)
            layers[layer, default: (0, 0)].count += 1
            if veil { layers[layer, default: (0, 0)].veils += 1 }
        }
        print("windows probe: \(screens.count) display(s), \(listed.count) windows listed")
        for (layer, found) in layers.sorted(by: { $0.key < $1.key }) { print("  layer \(layer): \(found.count) window(s), \(found.veils) left out as a veil") }
        let kept = world.windows()
        var tops: [Int: Int] = [:], none = 0
        for screen in screens {
            for row in 1..<8 { for column in 1..<8 {
                let point = CGPoint(x: screen.minX + screen.width * CGFloat(column) / 8, y: screen.minY + screen.height * CGFloat(row) / 8)
                if let top = HandsWindow.top(at: point, in: kept) { tops[top.layer, default: 0] += 1 } else { none += 1 }
            } }
        }
        print("  kept \(kept.count); on a 7 × 7 grid of spots per display the window on top is: " + tops.sorted(by: { $0.key < $1.key }).map { "layer \($0.key) at \($0.value)" }.joined(separator: ", ") + ", nothing at \(none)")
        let began = Date()
        for _ in 0..<20 { _ = world.windows() }
        print(String(format: "  one listing %.2f ms", Date().timeIntervalSince(began) * 50))
    }

    /// ATFM_PROBE_ASSISTANT=marks:<file.png> — what the marks look like, over a made-up screen (left) and a dark
    /// page (right). Drawn into a file, never on the screen.
    @MainActor
    static func probeAssistantMarks(to path: String) {
        guard AssistantHands.dry else { return print("marks probe: needs ATFM_DEBUG_DATA_DIR (a made-up screen)") }
        var finished = false
        Task { @MainActor in
            defer { finished = true }
            let bounds = CGRect(x: 0, y: 0, width: 1512, height: 982)
            guard let backdrop = try? await ScreenEye.look(width: 1512, hiding: []), let image = NSImage(data: backdrop.jpeg) else { return print("marks probe: no backdrop") }
            let world = FakeWorld()
            world.list = []
            let board = ScreenMarks()
            board.draws = false
            board.show([ScreenMark(target: CGRect(x: 300, y: 300, width: 150, height: 36), label: "여기를 눌러", number: 1),
                        ScreenMark(target: CGRect(x: 520, y: 12, width: 0, height: 0), label: "이 메뉴를 열어", number: 2),
                        ScreenMark(target: CGRect(x: 1100, y: 480, width: 220, height: 120), label: "이 부분을 봐", number: 3),
                        ScreenMark(target: CGRect(x: 1480, y: 950, width: 0, height: 0), label: "마지막으로 여기", number: 4)], world: world, hiding: [])
            let sheet = ZStack(alignment: .topLeading) {
                Image(nsImage: image).resizable().frame(width: bounds.width, height: bounds.height)
                Rectangle().fill(Color(white: 0.09)).frame(width: bounds.width / 2, height: bounds.height).offset(x: bounds.width / 2)
                MarksCanvas(model: board, bounds: bounds)
            }
            .frame(width: bounds.width, height: bounds.height)
            let renderer = ImageRenderer(content: sheet)
            renderer.scale = 1
            let drawn = renderer.cgImage
            board.clear("done")
            guard let cg = drawn, let data = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) else { return print("marks probe: no picture") }
            do { try data.write(to: URL(fileURLWithPath: path)); print("marks probe: wrote \(cg.width) × \(cg.height)") } catch { print("marks probe: \(error)") }
        }
        let until = Date().addingTimeInterval(20)
        while !finished, Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }
}

/// ATFM_PROBE_ASSISTANT=hands: operating the Mac and pointing at the screen, against a made-up Mac and a model
/// that answers from a script. No screen, no keys, no network; nothing is posted or drawn.
extension Probe {
    @MainActor
    static func probeAssistantHands() {
        var passed = 0, failed = 0
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            if ok { passed += 1 } else { failed += 1 }
            print("  \(ok ? "ok  " : "FAIL") \(name)\(ok ? "" : "  — \(detail())")")
        }
        func use(_ id: String, _ name: String, _ input: [String: Any] = [:]) -> [String: Any] {
            ["type": "tool_use", "id": id, "name": name, "toolset_name": "computer", "input": input]
        }
        func turn(_ blocks: [String: Any]...) -> AssistantMessage { AssistantMessage(content: blocks, stopReason: "tool_use") }
        func done(_ text: String = "다 했어") -> AssistantMessage { AssistantMessage(content: [["type": "text", "text": text]], stopReason: "end_turn") }
        /// A run: the model answers from `script`, waiting `think` seconds each time; `during` runs while it thinks (by request number).
        func run(_ world: FakeWorld, _ script: [AssistantMessage], options: AssistantHands.Options = .init(), think: Double = 0,
                 fail: [Int: Error] = [:], during: @escaping (Int, AssistantHands) async -> Void = { _, _ in }) async -> (Result<String, Error>, AssistantHands, [AssistantAPI.Call]) {
            let hands = AssistantHands(world: world, options: options, quick: true)
            var calls: [AssistantAPI.Call] = [], asked = 0, answered = 0
            hands.ask = { call in
                calls.append(call)
                asked += 1
                let number = asked
                Task { @MainActor in await during(number, hands) }
                if think > 0 { try await Task.sleep(nanoseconds: UInt64(think * 1_000_000_000)) }
                if let error = fail[number] { throw error }
                defer { answered += 1 }
                return answered < script.count ? script[answered] : done()
            }
            do { return (.success(try await hands.run(task: "시험", apiKey: "not-a-key", model: .sonnet)), hands, calls) } catch { return (.failure(error), hands, calls) }
        }
        func stop(_ result: Result<String, Error>) -> AssistantHands.Stop? { if case .failure(let error) = result { return error as? AssistantHands.Stop } else { return nil } }
        func lastResults(_ call: AssistantAPI.Call) -> [[String: Any]] { call.messages.last?["content"] as? [[String: Any]] ?? [] }
        func inner(_ result: [String: Any]) -> [[String: Any]] { result["content"] as? [[String: Any]] ?? [] }
        func words(_ result: [String: Any]) -> String {
            (result["content"] as? String) ?? inner(result).compactMap { $0["text"] as? String }.joined(separator: " ")
        }
        func hasImage(_ result: [String: Any]) -> Bool { inner(result).contains { $0["type"] as? String == "image" } }

        var finished = false
        Task { @MainActor in
            defer { finished = true }

            print("hands probe: 순서와 결과")
            do {
                let world = FakeWorld()
                let (result, hands, calls) = await run(world, [turn(use("a", "left_click", ["coordinate": [400, 300]]), use("b", "type", ["text": "안녕"]))])
                check("끝까지 감", (try? result.get()) == "다 했어", "\(result)")
                check("순서대로: 이동 → 누름 → 뗌 → 글자", world.words == ["move 400,300", "down 400,300", "up 400,300", "type 2 units", "type up"], world.words.joined(separator: " | "))
                let back = calls.count > 1 ? lastResults(calls[1]) : []
                check("결과 둘, 묶음 이름 붙음", back.count == 2 && back.allSatisfy { $0["toolset_name"] as? String == "computer" && $0["is_error"] == nil })
                check("마지막 결과에만 뒤 화면 사진", back.count == 2 && !hasImage(back[0]) && hasImage(back[1]))
                check("요청 2번, 사진 2장 (처음 + 뒤)", hands.stats.requests == 2 && world.looks == 2 && hands.stats.observed == 1, "\(hands.stats) looks \(world.looks)")
                check("한 일 요약", hands.summary == "클릭 1번, 글자 입력 1번", hands.summary)
            }
            do {
                let world = FakeWorld()
                let (result, _, calls) = await run(world, [turn(use("a", "key", ["text": "hyper+nothing"]), use("b", "left_click", ["coordinate": [400, 300]]))])
                let back = calls.count > 1 ? lastResults(calls[1]) : []
                check("실패한 동작 뒤는 실행 안 함", world.posted.isEmpty && back.count == 2 && back[0]["is_error"] as? Bool == true && words(back[1]).hasPrefix("Not executed"), world.words.joined(separator: "|"))
                check("실패해도 대화는 이어짐", (try? result.get()) != nil)
                let plain = FakeWorld()
                let (_, old, older) = await run(plain, [turn(use("a", "left_click", ["coordinate": [400, 300]])), turn(use("b", "zoom", ["region": [0, 0, 100, 100]]))], options: .plain)
                let first = older.count > 1 ? lastResults(older[1]) : [], second = older.count > 2 ? lastResults(older[2]) : []
                check("예전 방식: 사진을 덧붙이지 않고 zoom도 없음", first.count == 1 && !hasImage(first[0]) && second.first?["is_error"] as? Bool == true && old.stats.observed == 0 && plain.looks == 1)
            }

            print("hands probe: 좌표 · 디스플레이 · 확대")
            do {
                let world = FakeWorld()
                world.displays = [HandsDisplay(id: 1, bounds: CGRect(x: 0, y: 0, width: 1440, height: 900)), HandsDisplay(id: 2, bounds: CGRect(x: -2880, y: -300, width: 2880, height: 1800))]
                world.list = []
                let (_, _, calls) = await run(world, [turn(use("a", "switch_display", ["display": 2])), turn(use("b", "left_click", ["coordinate": [720, 450]])),
                                                       turn(use("c", "zoom", ["region": [0, 0, 720, 450]])), turn(use("d", "left_click", ["coordinate": [5000, 10]]))])
                check("둘째 디스플레이(왼쪽 위, 두 배 크기)의 가운데를 누름", world.words.contains("down -1440,600"), world.words.joined(separator: " | "))
                check("확대할 부분이 그 디스플레이의 왼쪽 위 사분면", world.zoomed == [CGRect(x: -2880, y: -300, width: 1440, height: 900)], "\(world.zoomed)")
                check("사진 밖 좌표는 거절", calls.count > 4 && lastResults(calls[4]).first?["is_error"] as? Bool == true && world.downs == 1)
                check("디스플레이가 둘이면 도구에 switch_display", calls.first?.tools.contains { $0["name"] as? String == "switch_display" } == true
                      && AssistantPrompt.handsTools(zoom: true, displays: 1).count == 1)
                let picture = ScreenPicture(jpeg: Data(), width: 1440, height: 900, bounds: CGRect(x: -2880, y: -300, width: 2880, height: 1800), print: [])
                let there = picture.point(x: 100, y: 50) ?? .zero, again = picture.pixel(of: there)
                check("사진 픽셀 ↔ 화면 점 왕복", there == CGPoint(x: -2680, y: -200) && again == CGPoint(x: 100, y: 50) && picture.point(x: -1, y: 0) == nil && picture.point(x: 1441, y: 0) == nil, "\(there) \(again)")
            }

            print("hands probe: 사용자가 먼저")
            do {
                let world = FakeWorld()
                var touchedAt = Date.distantFuture
                let began = Date()
                let (result, hands, _) = await run(world, [turn(use("a", "left_click", ["coordinate": [400, 300]]))], think: 3) { number, _ in
                    guard number == 1 else { return }
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    touchedAt = Date()
                    world.lastTouch = Date()
                }
                let took = Date().timeIntervalSince(touchedAt)
                check("모델이 생각하는 중에 손대면 바로 멈춤", stop(result) == .touched && took < 0.25, String(format: "%.3f s, %@", took, "\(result)"))
                check("그 답은 실행하지 않음", world.posted.isEmpty && hands.stats.requests == 0 && Date().timeIntervalSince(began) < 1.5)
            }
            do {
                let world = FakeWorld()
                let (result, hands, _) = await run(world, [turn(use("a", "left_mouse_down")), done()], think: 0.6) { number, _ in
                    guard number == 2 else { return }
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    world.lastTouch = Date()
                }
                check("누른 채로 멈추면 놓음", stop(result) == .touched && world.downs == 1 && world.ups == 1 && world.words.last?.hasPrefix("up") == true, world.words.joined(separator: " | "))
                let before = world.posted.count
                hands.releaseAll("again")
                hands.releaseAll("again")
                check("놓기는 여러 번 불러도 한 번", world.posted.count == before)
            }
            do {
                let world = FakeWorld()
                let (result, _, _) = await run(world, [turn(use("a", "hold_key", ["text": "shift", "duration": 5]))]) { number, hands in
                    guard number == 1 else { return }
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    hands.stop()
                }
                let keys = world.words.filter { $0.hasPrefix("key") }
                check("밖에서 멈추면 누르고 있던 키도 놓음", keys.count == 2 && keys.last?.contains("up") == true && stop(result) == nil, world.words.joined(separator: " | "))
                let drag = FakeWorld()
                _ = await run(drag, [turn(use("a", "mouse_move", ["coordinate": [200, 200]]), use("b", "left_mouse_down"), use("c", "mouse_move", ["coordinate": [500, 200]]), use("d", "left_mouse_up"))])
                check("누른 채 옮기면 끌기", drag.words == ["move 200,200", "down 200,200", "drag 500,200", "up 500,200"], drag.words.joined(separator: " | "))
            }
            do {
                let cases: [(String, (FakeWorld) -> Void, AssistantHands.Stop)] = [
                    ("비밀번호 칸", { $0.isTypingSecret = true }, .secret), ("시스템 설정이 앞에", { $0.frontApp = "com.apple.systempreferences" }, .secret),
                    ("화면 잠금", { $0.isLocked = true }, .touched)]
                for (name, set, want) in cases {
                    let world = FakeWorld()
                    let (result, _, _) = await run(world, [turn(use("a", "left_click", ["coordinate": [400, 300]]))], think: 0.8) { number, _ in
                        if number == 1 { set(world) }
                    }
                    check("\(name) → 멈추고 아무것도 안 누름", stop(result) == want && world.posted.isEmpty, "\(result)")
                }
                let world = FakeWorld()
                let (result, _, _) = await run(world, [turn(use("a", "left_click", ["coordinate": [400, 300]]))], think: 0.2) { number, _ in
                    if number == 1 { world.blind = true }
                }
                check("화면 기록 권한이 꺼지면 멈춤", stop(result) == .blind, "\(result)")
                let mine = FakeWorld()
                mine.own = CGRect(x: 380, y: 280, width: 60, height: 60)
                let (_, _, calls) = await run(mine, [turn(use("a", "left_click", ["coordinate": [400, 300]]))])
                check("ATFM 자신의 창은 누르지 않음", mine.posted.isEmpty && calls.count > 1 && lastResults(calls[1]).first?["is_error"] as? Bool == true)
            }

            print("hands probe: 화면이 달라졌을 때")
            do {
                let world = FakeWorld()
                let (result, hands, calls) = await run(world, [turn(use("a", "left_click", ["coordinate": [400, 300]])), turn(use("b", "left_click", ["coordinate": [400, 300]]))], think: 0.15) { number, _ in
                    if number == 1 { world.frontApp = "com.example.browser" }
                }
                let back = calls.count > 1 ? lastResults(calls[1]) : []
                check("앞의 앱이 바뀌면 누르지 않고 새 사진", back.first?["is_error"] as? Bool == true && hasImage(back[0]) && words(back[0]).contains("no longer what you last saw") && hands.stats.changed == 1, words(back.first ?? [:]))
                check("새 사진을 본 뒤의 클릭은 나감", world.downs == 1 && (try? result.get()) != nil, world.words.joined(separator: " | "))
            }
            do {
                let world = FakeWorld()
                let (_, hands, _) = await run(world, [turn(use("a", "left_click", ["coordinate": [400, 300]]))], think: 0.15) { number, _ in
                    if number == 1 { world.list[0].frame = world.list[0].frame.offsetBy(dx: 240, dy: 0) }
                }
                check("그 자리의 창이 움직였으면 누르지 않음", world.posted.isEmpty && hands.stats.changed == 1)
                let covered = FakeWorld()
                let (_, other, _) = await run(covered, [turn(use("a", "left_click", ["coordinate": [400, 300]]))], think: 0.15) { number, _ in
                    if number == 1 { covered.list.insert(HandsWindow(id: 99, owner: 3, frame: CGRect(x: 300, y: 200, width: 400, height: 300), layer: 0), at: 0) }
                }
                check("다른 창이 덮었으면 누르지 않음", covered.posted.isEmpty && other.stats.changed == 1)
                let far = FakeWorld()
                let (_, third, _) = await run(far, [turn(use("a", "left_click", ["coordinate": [400, 300]]))], think: 0.15) { number, _ in
                    if number == 1 { far.list.append(HandsWindow(id: 98, owner: 3, frame: CGRect(x: 1100, y: 700, width: 200, height: 100), layer: 0)) }
                }
                check("다른 곳에 생긴 창은 상관없음", far.downs == 1 && third.stats.changed == 0)
            }
            do {
                let world = FakeWorld()
                // Rows 8–12, columns 10–16 of the tiny picture: around the spot (400, 300) of 1440 × 900.
                let cells = (8...12).flatMap { row in (10...16).map { row * 48 + $0 } }
                let (_, hands, _) = await run(world, [turn(use("a", "left_click", ["coordinate": [400, 300]])), turn(use("b", "left_click", ["coordinate": [400, 300]]))], think: 0.15) { number, _ in
                    if number == 1 { world.patch = (cells.min()!..<cells.max()! + 1, 220) }
                }
                check("그 자리의 그림이 달라졌으면 한 번 되묻고, 두 번째는 누름", hands.stats.changed == 1 && world.downs == 1, "changed \(hands.stats.changed) downs \(world.downs)")
                let restless = FakeWorld()
                var flips = 0
                let (result, _, _) = await run(restless, Array(repeating: turn(use("a", "left_click", ["coordinate": [400, 300]])), count: 6), think: 0.1) { _, _ in
                    flips += 1
                    restless.frontApp = "com.example.app\(flips)"
                }
                check("세 번 내리 달라지면 그만둠 (끝없이 다시 하지 않음)", stop(result) == .unsteady && restless.posted.isEmpty, "\(result)")
                let typing = FakeWorld()
                var units = 0
                typing.onPost = { input in
                    if case .text(_, true) = input { units += 1; if units == 2 { typing.frontApp = "com.example.popup" } }
                }
                let (_, typist, calls) = await run(typing, [turn(use("a", "type", ["text": String(repeating: "가나다라마바사아자차카타파하", count: 6)]))])
                check("치는 중에 다른 앱이 키보드를 가져가면 거기서 멈춤", units == 2 && typist.stats.changed == 1 && calls.count > 1 && words(lastResults(calls[1]).first ?? [:]).contains("Stopped typing"), "units \(units)")
            }

            print("hands probe: 연결이 끊길 때")
            do {
                let lost = URLError(.networkConnectionLost)
                let world = FakeWorld()
                let (result, hands, _) = await run(world, [turn(use("a", "left_click", ["coordinate": [400, 300]]))], fail: [1: lost])
                check("한 번 끊기면 다시 시도해서 이어 감", (try? result.get()) != nil && hands.stats.retries == 1 && world.downs == 1, "\(result) \(hands.stats)")
                let dead = FakeWorld()
                let (never, tired, calls) = await run(dead, [], fail: [1: lost, 2: lost, 3: lost, 4: lost])
                var gaveUp = false
                if case .failure(let error) = never { gaveUp = error is URLError }
                check("계속 끊기면 두 번만 더 해 보고 그만둠", gaveUp && tired.stats.retries == 2 && calls.count == 3, "\(never) calls \(calls.count)")
                check("다시 해 볼 만한 오류만 다시", AssistantHands.isPassing(ClaudeError.http(status: 529, type: "overloaded_error", message: "", retryAfter: nil))
                      && !AssistantHands.isPassing(ClaudeError.http(status: 400, type: "invalid_request_error", message: "", retryAfter: nil)) && !AssistantHands.isPassing(ClaudeError.refusal(category: nil)))
                check("꼼꼼한 지시문은 예전 것과 다르고, 하지 않는 것은 같음", AssistantPrompt.handsSystem(careful: true) != AssistantPrompt.handsSystem(careful: false)
                      && AssistantPrompt.handsSystem(careful: true).contains("zoom") && AssistantPrompt.handsSystem(careful: true).contains("결제, 주문, 송금, 구독")
                      && AssistantPrompt.handsSystem(careful: false).contains(AssistantPrompt.handsPlainLook))
            }

            print("hands probe: 화면에 표시하기")
            do {
                let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
                let size = MarkLayout.labelSize("여기를 눌러", numbered: false)
                let middle = MarkLayout.place(target: CGRect(x: 700, y: 400, width: 80, height: 30), labelSize: size, in: screen, avoiding: [])
                let top = MarkLayout.place(target: CGRect(x: 700, y: 4, width: 80, height: 22), labelSize: size, in: screen, avoiding: [])
                let corner = MarkLayout.place(target: CGRect(x: 1425, y: 890, width: 0, height: 0), labelSize: size, in: screen, avoiding: [])
                check("라벨은 위에, 자리가 없으면 아래에", middle.side == .above && top.side == .below, "\(middle.side) \(top.side)")
                check("라벨이 대상을 가리지 않고 화면 안", [middle, top, corner].allSatisfy { !$0.label.intersects($0.ring) && screen.contains($0.label) }, "\(corner)")
                let edge = MarkLayout.place(target: CGRect(x: 520, y: 12, width: 0, height: 0), labelSize: size, in: screen, avoiding: [])
                check("화면 가장자리의 동그라미도 통째로 화면 안, 대상은 그 안", [top, corner, edge].allSatisfy { screen.contains($0.ring) } && edge.ring.contains(CGPoint(x: 520, y: 12))
                      && corner.ring.contains(CGPoint(x: 1425, y: 890)), "\(edge.ring) \(corner.ring)")
                let words = ("그다음 여기" as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12.5, weight: .semibold)]).width
                check("라벨 폭은 글자 + 양 끝 여백 + 번호 자리보다 넉넉 (글자가 잘리지 않음)", MarkLayout.labelSize("그다음 여기", numbered: true).width >= words + 22 + 22 + 4
                      && MarkLayout.labelSize("그다음 여기", numbered: false).width >= words + 22 + 4)
                check("크기 없는 점도 손가락만 한 동그라미", MarkLayout.ring(for: CGRect(x: 100, y: 100, width: 0, height: 0)) == CGRect(x: 83, y: 83, width: 34, height: 34))
                let pair = [ScreenMark(target: CGRect(x: 600, y: 400, width: 60, height: 24), label: "먼저 이걸", number: 1), ScreenMark(target: CGRect(x: 640, y: 440, width: 60, height: 24), label: "그다음 이걸", number: 2)]
                let placed = MarkLayout.place(pair, in: screen)
                let a = placed[pair[0].id], b = placed[pair[1].id]
                check("둘이 붙어 있어도 서로의 대상과 라벨을 안 가림", a != nil && b != nil && !a!.label.intersects(b!.label) && !a!.label.intersects(b!.ring) && !b!.label.intersects(a!.ring), "\(String(describing: a)) \(String(describing: b))")
                let whole = MarkLayout.place(target: screen, labelSize: size, in: screen, avoiding: [])
                check("화면 전체를 가리킬 때는 안쪽 위에", whole.side == .over && screen.contains(whole.label))
            }
            do {
                let home = HandsWindow(id: 7, owner: 2, frame: CGRect(x: 100, y: 100, width: 900, height: 600), layer: 0)
                let mark = ScreenMark(target: CGRect(x: 380, y: 290, width: 40, height: 20), label: "여기", number: 1, window: home)
                var moved = home
                moved.frame = home.frame.offsetBy(dx: 50, dy: -20)
                var bigger = home
                bigger.frame.size.width += 120
                let cover = HandsWindow(id: 9, owner: 3, frame: CGRect(x: 300, y: 200, width: 300, height: 300), layer: 0)
                check("창이 그대로면 둠", MarkFate.of(mark, windows: [home]) == .keep)
                check("창이 움직이면 따라감", MarkFate.of(mark, windows: [moved]) == .move(dx: 50, dy: -20))
                check("창이 닫히면 지움", MarkFate.of(mark, windows: []) == .drop("window gone"))
                check("다른 창에 가려지면 지움", MarkFate.of(mark, windows: [cover, home]) == .drop("covered"))
                check("창 크기가 바뀌면 지움", MarkFate.of(mark, windows: [bigger]) == .drop("window resized"))
                check("45초가 지나면 지움", MarkFate.of(mark, windows: [home], now: Date().addingTimeInterval(46)) == .drop("old"))
                var desk = mark
                desk.window = nil
                check("바탕화면의 표시는 무언가 덮으면 지움", MarkFate.of(desk, windows: []) == .keep && MarkFate.of(desk, windows: [home]) == .drop("covered"))
            }
            do {
                let world = FakeWorld()
                let board = ScreenMarks()
                board.draws = false
                @MainActor func marks() -> [ScreenMark] {
                    [ScreenMark(target: CGRect(x: 380, y: 290, width: 40, height: 20), label: "하나", number: 1, window: world.list[0]),
                     ScreenMark(target: CGRect(x: 1300, y: 800, width: 0, height: 0), label: "둘", number: 2, window: nil)]
                }
                board.show(marks(), world: world, hiding: [])
                world.list[0].frame = world.list[0].frame.offsetBy(dx: 30, dy: 10)
                await board.tick(glance: false)
                check("표시가 창을 따라 움직임", board.marks.count == 2 && board.marks[0].target.origin == CGPoint(x: 410, y: 300), "\(board.marks.map(\.target))")
                world.list = []
                await board.tick(glance: false)
                check("창이 닫히면 그 표시만 지움", board.marks.map(\.label) == ["둘"])
                world.list = [HandsWindow(id: 7, owner: 2, frame: CGRect(x: 100, y: 100, width: 900, height: 600), layer: 0)]
                board.show(Array(marks().dropLast()), world: world, hiding: [])
                check("새로 표시하면 앞의 것은 지움", board.marks.map(\.label) == ["하나"])
                board.show(marks(), world: world, hiding: [])
                await board.tick(glance: true)                                  // the first glance is what it looked like when drawn
                world.patch = ((8 * 48 + 8)..<(13 * 48 + 20), 230)
                await board.tick(glance: true)
                check("그 자리의 그림이 바뀌면(스크롤) 지움", board.marks.map(\.label) == ["둘"], "\(board.marks.map(\.label))")
                board.show(marks(), world: world, hiding: [])
                board.clicked(CGPoint(x: 400, y: 300))
                try? await Task.sleep(nanoseconds: 500_000_000)
                check("사용자가 그곳을 누르면 지움", board.marks.map(\.label) == ["둘"])
                world.isTypingSecret = true
                await board.tick(glance: false)
                check("비밀번호 칸이 열리면 모두 지움", board.marks.isEmpty)
                world.isTypingSecret = false
                board.show(marks(), world: world, hiding: [])
                board.clear("closed")
                check("대화가 닫히면 모두 지움", board.marks.isEmpty)
            }
            print("hands probe: \(passed) passed, \(failed) failed")
        }
        let until = Date().addingTimeInterval(60)
        while !finished, Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        if !finished { print("hands probe: did not finish") }
    }
}
