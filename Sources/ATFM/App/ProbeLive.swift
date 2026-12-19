import AppKit
import AVFoundation

/// ATFM_PROBE_ASSISTANT=live: the live bar — whose turn it is to talk, the few words answered on the Mac, tool
/// calls handed over while an answer streams in, and whole turns against a made-up Mac and a model that answers
/// from a script. No microphone, no screen, no keys, no network; nothing is posted or drawn.
extension Probe {
    @MainActor
    static func probeAssistantLive() {
        guard AssistantCenter.scratch, let folder = ProcessInfo.processInfo.environment["ATFM_DEBUG_DATA_DIR"] else {
            return print("live probe: needs ATFM_DEBUG_DATA_DIR (it must not touch the real settings or a real microphone)")
        }
        var passed = 0, failed = 0
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            if ok { passed += 1 } else { failed += 1 }
            print("  \(ok ? "ok  " : "FAIL") \(name)\(ok ? "" : "  — \(detail())")")
        }

        // MARK: What Swift cannot catch

        print("live probe: Objective-C 예외")
        do {
            var ran = false
            let through = ObjC.survives { ran = true }
            check("예외 없이 끝난 일은 그대로 끝남", through && ran)
            let none = NSArray()
            check("Objective-C 예외를 잡음 (앱이 꺼지지 않음)", !ObjC.survives { _ = none.object(at: 3) })
            // The call that ended the app: a tap that AVFAudio refuses. On a mixer of its own that is never started —
            // no microphone, no sound.
            let engine = AVAudioEngine(), mixer = AVAudioMixerNode()
            engine.attach(mixer)
            if let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1) {
                let first = ObjC.survives { mixer.installTap(onBus: 0, bufferSize: 1024, format: format) { _, _ in } }
                let second = ObjC.survives { mixer.installTap(onBus: 0, bufferSize: 1024, format: format) { _, _ in } }
                mixer.removeTap(onBus: 0)
                check("AVFAudio가 거절한 탭도 잡음", first && !second, "\(first) \(second)")
            }
        }

        // MARK: Whose turn it is

        print("live probe: 말의 시작과 끝")
        func feed(_ turns: inout VoiceTurns, _ decibels: Float, for seconds: Double) -> [VoiceTurns.Command] {
            var out: [VoiceTurns.Command] = []
            var left = seconds
            while left > 0.0001 {
                out += turns.level(decibels, seconds: min(0.02, left))
                left -= 0.02
            }
            return out
        }
        do {
            var turns = VoiceTurns()
            check("조용한 방에서는 아무 일도 없음", feed(&turns, -62, for: 3).isEmpty && turns.isIdle)
            check("딸깍 소리(0.04초)는 말이 아님", feed(&turns, -15, for: 0.04).isEmpty && feed(&turns, -62, for: 0.5).isEmpty)
            let began = feed(&turns, -22, for: 0.5)
            check("말이 0.09초 넘게 이어지면 시작", began == [.begin] && turns.isFeeding, "\(began)")
            check("쓰는 중인 글이 바로 나옴", turns.heard("사파리 열어", final: false) == [.draft("사파리 열어")])
            check("숨 고르는 쉼(0.5초)에는 안 끝남", feed(&turns, -62, for: 0.5).isEmpty)
            _ = feed(&turns, -22, for: 0.4)
            let ended = feed(&turns, -62, for: 0.9)
            check("0.85초 조용하면 끝내기", ended == [.finalize], "\(ended)")
            check("마지막 글이 오면 그것으로 바꿈", turns.heard("사파리 열어 줘", final: true) == [.draft("사파리 열어 줘")])
            let said = feed(&turns, -62, for: 0.3)
            check("글이 더 안 오면 한 마디로 넘김", said == [.say("사파리 열어 줘")] && turns.isIdle, "\(said)")
            check("끝난 뒤에 온 글은 버림", turns.heard("뒤늦은 말", final: true).isEmpty)
        }
        do {
            var turns = VoiceTurns()
            _ = feed(&turns, -62, for: 1)
            _ = feed(&turns, -20, for: 0.3)
            let out = feed(&turns, -62, for: 2.6)
            check("소리만 나고 글이 없으면 버림 (기침, 문 소리)", out == [.finalize, .drop], "\(out)")
        }
        do {
            var turns = VoiceTurns()
            _ = feed(&turns, -62, for: 1)
            _ = feed(&turns, -20, for: 0.4)
            _ = turns.heard("메모에", final: false)
            let closing = feed(&turns, -62, for: 0.9)
            let again = feed(&turns, -20, for: 0.4)
            check("끝내려는데 말을 이으면 같은 마디", closing == [.finalize] && again.isEmpty && turns.isFeeding, "\(closing) \(again)")
            _ = turns.heard("메모에", final: true)
            _ = turns.heard("적어 줘", final: false)
            let out = feed(&turns, -62, for: 0.9) + turns.heard("적어 줘", final: true) + feed(&turns, -62, for: 0.3)
            check("확정된 글과 쓰는 중인 글을 이어 붙임", out.last == .say("메모에 적어 줘"), "\(out)")
        }
        do {
            var noisy = VoiceTurns()
            _ = feed(&noisy, -38, for: 6)
            check("시끄러운 방에서는 기준이 올라감", noisy.threshold > -31 && noisy.threshold < -27, "\(noisy.threshold)")
            check("그 방에서 작은 소리는 말이 아님", feed(&noisy, -33, for: 0.6).isEmpty)
            check("큰 소리는 말", feed(&noisy, -18, for: 0.3) == [.begin])
            var fan = VoiceTurns()
            _ = feed(&fan, -62, for: 1)
            let hum = feed(&fan, -36, for: 6)
            check("글이 안 되는 소리가 이어지면 방의 소음으로 치고 스스로 끝냄", hum == [.begin, .finalize, .drop] && fan.isIdle && fan.threshold > -32, "\(hum) \(fan.threshold)")
            var long = VoiceTurns()
            _ = feed(&long, -62, for: 1)
            let start = feed(&long, -20, for: 0.3)
            _ = long.heard("계속 말하는 중", final: false)
            let out = feed(&long, -20, for: 45.5)
            check("45초를 넘기면 거기서 끊음 (한 번만)", start == [.begin] && out == [.finalize], "\(start) \(out)")
            let next = feed(&long, -20, for: 1)
            check("끊은 데까지를 넘기고, 이어지는 말은 새 마디", next == [.say("계속 말하는 중"), .begin], "\(next)")
            var quick = VoiceTurns(settings: { var s = VoiceTurns.Settings(); s.endPause = VoicePatience.short.seconds; return s }())
            _ = feed(&quick, -62, for: 1)
            _ = feed(&quick, -20, for: 0.3)
            check("\"짧게\"는 0.6초 쉼에 끝냄", feed(&quick, -62, for: 0.6) == [.finalize])
            var reset = VoiceTurns()
            _ = feed(&reset, -62, for: 1)
            _ = feed(&reset, -20, for: 0.3)
            reset.reset()
            check("마이크를 뺏기면 하던 마디를 잊음", reset.isIdle && reset.heard("남은 말", final: true).isEmpty)
        }

        print("live probe: 맥에서 바로 알아듣는 말")
        check("멈춰 · 그만 해 줘. · Stop!", VoiceWords.isStop("멈춰") && VoiceWords.isStop("그만 해 줘.") && VoiceWords.isStop("Stop!"))
        check("\"유튜브 멈춰 줘\"는 부탁이지 멈춤이 아님", !VoiceWords.isStop("유튜브 멈춰 줘") && !VoiceWords.isStop("그만하면 됐어 이제 저장해"))
        check("응 · 네 · 그래 / 아니 · 안 돼", VoiceWords.verdict("응") == .yes && VoiceWords.verdict("네.") == .yes && VoiceWords.verdict("그래") == .yes
              && VoiceWords.verdict("아니") == .no && VoiceWords.verdict("안 돼") == .no)
        check("긴 말은 대답이 아니라 새 부탁", VoiceWords.verdict("응 근데 제목은 바꿔서 보내 줘") == .other && VoiceWords.verdict("") == .other)
        check("이름을 부른 말", VoiceWords.calls("클로드, 이거 닫아 줘") && VoiceWords.calls("Hey Claude") && VoiceWords.calls("끌로드 야") && !VoiceWords.calls("오늘 강의는 여기까지입니다"))

        // MARK: Calls out of the stream

        print("live probe: 답이 오는 중에 넘겨받는 동작")
        do {
            func line(_ object: [String: Any]) -> String { "data: " + String(data: try! JSONSerialization.data(withJSONObject: object), encoding: .utf8)! }
            var stream = AssistantStream()
            var handed: [(at: Int, call: AssistantMessage.ToolCall)] = [], texts = 0
            let lines: [[String: Any]] = [
                ["type": "message_start", "message": ["model": "claude-sonnet-5-5", "usage": ["input_tokens": 10]]],
                ["type": "content_block_start", "index": 0, "content_block": ["type": "tool_use", "id": "a", "name": "left_click", "toolset_name": "computer", "input": [:] as [String: Any]]],
                ["type": "content_block_delta", "index": 0, "delta": ["type": "input_json_delta", "partial_json": "{\"coordinate\": [40"]],
                ["type": "content_block_delta", "index": 0, "delta": ["type": "input_json_delta", "partial_json": "0, 300]}"]],
                ["type": "content_block_stop", "index": 0],
                ["type": "content_block_start", "index": 1, "content_block": ["type": "server_tool_use", "id": "s", "name": "web_search", "input": [:] as [String: Any]]],
                ["type": "content_block_delta", "index": 1, "delta": ["type": "input_json_delta", "partial_json": "{\"query\": \"x\"}"]],
                ["type": "content_block_stop", "index": 1],
                ["type": "content_block_start", "index": 2, "content_block": ["type": "tool_use", "id": "b", "name": "type", "toolset_name": "computer", "input": [:] as [String: Any]]],
                ["type": "content_block_delta", "index": 2, "delta": ["type": "input_json_delta", "partial_json": "{\"text\": \"안녕\"}"]],
                ["type": "content_block_stop", "index": 2],
                ["type": "content_block_start", "index": 3, "content_block": ["type": "tool_use", "id": "c", "name": "key", "toolset_name": "computer", "input": [:] as [String: Any]]],
                ["type": "content_block_delta", "index": 3, "delta": ["type": "input_json_delta", "partial_json": "{\"text\": "]],
                ["type": "content_block_stop", "index": 3],
                ["type": "content_block_start", "index": 4, "content_block": ["type": "text", "text": ""]],
                ["type": "content_block_delta", "index": 4, "delta": ["type": "text_delta", "text": "다 했어"]],
                ["type": "content_block_stop", "index": 4],
                ["type": "message_delta", "delta": ["stop_reason": "tool_use"], "usage": ["output_tokens": 30]],
                ["type": "message_stop"],
            ]
            for (index, object) in lines.enumerated() {
                guard let event = stream.consume(line: line(object)) else { continue }
                if case .text = event { texts += 1 }
                if let call = stream.finishedCall(event) { handed.append((index, call)) }
                if stream.finishedCall(event) != nil { handed.append((-1, AssistantMessage.ToolCall(id: "twice", name: "", toolset: nil, input: [:], broken: false))) }
            }
            check("블록이 끝나는 줄에서 바로, 순서대로, 한 번씩", handed.map(\.call.id) == ["a", "b", "c"] && handed.map(\.at) == [4, 10, 13], "\(handed.map { "\($0.call.id)@\($0.at)" })")
            check("서버가 직접 돌리는 도구는 넘기지 않음", !handed.contains { $0.call.id == "s" })
            check("인자가 그대로 옴", (handed.first?.call.input["coordinate"] as? [Int]) == [400, 300] && handed.first?.call.toolset == "computer")
            check("깨진 인자는 깨졌다고 표시", handed.last?.call.broken == true && handed.dropLast().allSatisfy { !$0.call.broken })
            check("글은 그대로 흐름", texts == 1 && stream.message.text == "다 했어")
        }

        // MARK: Whole turns

        func use(_ id: String, _ name: String, _ input: [String: Any] = [:]) -> [String: Any] {
            ["type": "tool_use", "id": id, "name": name, "toolset_name": "computer", "input": input]
        }
        func tool(_ id: String, _ name: String, _ input: [String: Any] = [:]) -> [String: Any] { ["type": "tool_use", "id": id, "name": name, "input": input] }
        func words(_ text: String) -> [String: Any] { ["type": "text", "text": text] }
        func turn(_ blocks: [String: Any]...) -> AssistantMessage { AssistantMessage(content: blocks, stopReason: "tool_use") }
        func done(_ text: String = "다 했어") -> AssistantMessage { AssistantMessage(content: [["type": "text", "text": text]], stopReason: "end_turn") }

        /// What a scripted model saw and when.
        @MainActor final class Log {
            var calls: [AssistantAPI.Call] = []
            /// How many inputs had gone out to the Mac when each call of an answer was handed over, and when the answer ended.
            var postedAtCall: [Int] = []
            var postedAtEnd: [Int] = []
            /// The bar does not own its center.
            var center: AssistantCenter?
        }
        /// A bar on a made-up Mac. The model answers from `script`: `think` seconds to the first block, `gap` before each
        /// further one; `whole` answers arrive in one piece. `fail[n]` breaks request n after handing over that many calls.
        func bar(_ world: FakeWorld, _ script: [AssistantMessage], think: Double = 0, gap: Double = 0, whole: Bool = false,
                 fail: [Int: Int] = [:], name: String = "t", during: @escaping (Int, LiveTalk) async -> Void = { _, _ in }) -> (LiveTalk, Log) {
            let center = AssistantCenter(directory: URL(fileURLWithPath: folder).appendingPathComponent("live-probe-\(name)"))
            center.key = { "not-a-key" }
            let talk = LiveTalk(center: center, world: world, quick: true)
            let log = Log()
            log.center = center
            talk.handsOptions = AssistantHands.Options()
            talk.isPlaying = { false }
            let board = ScreenMarks()
            board.draws = false
            talk.board = board
            var asked = 0, answered = 0
            talk.ask = { call, onEvent, onCall in
                log.calls.append(call)
                asked += 1
                let number = asked
                Task { @MainActor in await during(number, talk) }
                let message = answered < script.count ? script[answered] : done()
                answered += 1
                if think > 0 { try await Task.sleep(nanoseconds: UInt64(think * 1_000_000_000)) }
                if fail[number] == 0 { throw URLError(.networkConnectionLost) }
                var handedOver = 0
                for block in message.content {
                    if block["type"] as? String == "text" { onEvent(.text(block["text"] as? String ?? "")) }
                    guard block["type"] as? String == "tool_use", let id = block["id"] as? String, let call = message.toolCalls.first(where: { $0.id == id }) else { continue }
                    if let after = fail[number], handedOver >= after {
                        try await Task.sleep(nanoseconds: 150_000_000)          // what was handed over gets carried out first
                        throw URLError(.networkConnectionLost)
                    }
                    if handedOver > 0, gap > 0 { try await Task.sleep(nanoseconds: UInt64(gap * 1_000_000_000)) }
                    if !whole {
                        log.postedAtCall.append(world.posted.count)
                        onCall(call)
                    }
                    handedOver += 1
                }
                log.postedAtEnd.append(world.posted.count)
                return message
            }
            return (talk, log)
        }
        func wait(_ seconds: Double = 6, until: @escaping () -> Bool) async {
            let end = Date().addingTimeInterval(seconds)
            while !until(), Date() < end { try? await Task.sleep(nanoseconds: 10_000_000) }
        }
        func settled(_ talk: LiveTalk, _ seconds: Double = 6) async { await wait(seconds) { !talk.isBusy } }
        func opening(_ call: AssistantAPI.Call) -> String {
            ((call.messages.first?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        }
        func results(_ call: AssistantAPI.Call) -> [[String: Any]] { call.messages.last?["content"] as? [[String: Any]] ?? [] }
        func inner(_ result: [String: Any]) -> [[String: Any]] { result["content"] as? [[String: Any]] ?? [] }
        func said(_ result: [String: Any]) -> String { (result["content"] as? String) ?? inner(result).compactMap { $0["text"] as? String }.joined(separator: " ") }
        func hasImage(_ blocks: [[String: Any]]) -> Bool { blocks.contains { $0["type"] as? String == "image" } }

        var finished = false
        Task { @MainActor in
            defer { finished = true }

            print("live probe: 말 한마디 → 답")
            do {
                let world = FakeWorld()
                let (talk, log) = bar(world, [done("세 시 십 분이야.")], name: "answer")
                check("처음에는 자고 있음", talk.phase == .asleep && !talk.isBusy)
                talk.take("지금 몇 시야?", spoken: true)
                check("말이 오면 저절로 깸", talk.isAwake && talk.phase == .thinking && talk.mic == .on)
                await settled(talk)
                check("답이 바에 뜸", talk.reply == "세 시 십 분이야." && talk.phase == .idle && talk.note == nil, "\(talk.reply) \(talk.phase)")
                let first = log.calls.first
                let content = first?.messages.first?["content"] as? [[String: Any]] ?? []
                check("요청 한 번에 말과 화면 사진이 함께", log.calls.count == 1 && content.count == 2 && hasImage(content) && opening(first!).contains("지금 몇 시야?") && world.looks == 1,
                      "\(log.calls.count) requests, \(content.count) blocks, \(world.looks) looks")
                check("말로 한 것이라고 알려 줌", opening(first!).contains("말로 한 것") && !opening(first!).contains("다른 소리가 나는 중"))
                check("기본은 Sonnet · 생각 없이 바로 · 낮은 effort", first?.model == .sonnet && first?.effort == "low" && first?.thinking?["type"] as? String == "between_tools" && first?.fallback == false)
                check("도구: computer 묶음 + confirm · point_at_screen · hand_over", first?.tools.contains { $0["type"] as? String == "computer_toolset_20260801" } == true
                      && ["confirm", "point_at_screen", "hand_over", "remember"].allSatisfy { name in first?.tools.contains { $0["name"] as? String == name } == true })
                check("아무것도 누르지 않음", world.posted.isEmpty && talk.stats.actions == 0)
                talk.draft = "  이건 글로 쓴 거야  "
                talk.send()
                await settled(talk)
                check("글로 쓴 것은 그렇게 전하고, 앞의 대화를 덧붙임", log.calls.count == 2 && opening(log.calls[1]).contains("바에 쓴 것") && opening(log.calls[1]).contains("이건 글로 쓴 거야")
                      && opening(log.calls[1]).contains("조금 전의 대화") && opening(log.calls[1]).contains("세 시 십 분이야."), opening(log.calls.last!))
                talk.isPlaying = { true }
                talk.take("이건 영상 소리일 수도", spoken: true)
                await settled(talk)
                check("맥에서 소리가 나는 중에 들은 말은 표시", opening(log.calls.last!).contains("다른 소리가 나는 중"))
                talk.sleep()
                check("재우면 다 꺼짐", talk.phase == .asleep && talk.mic == .off && talk.reply.isEmpty)
            }
            do {
                for (speed, model, thinking, fallback) in [(LiveSpeed.fastest, AssistantModel.haiku, "disabled" as String?, true), (.deep, .opus, nil, true)] {
                    let (talk, log) = bar(FakeWorld(), [done()], name: "speed-\(speed.rawValue)")
                    talk.speed = speed
                    talk.take("안녕", spoken: false)
                    await settled(talk)
                    let call = log.calls.first
                    check("\(speed.title): \(model.title)", call?.model == model && call?.thinking?["type"] as? String == thinking && call?.fallback == fallback
                          && call?.tools.contains { $0["name"] as? String == "web_search" } == (model != .haiku)
                          && call?.tools.contains { $0["name"] as? String == "hand_over" } == (speed != .deep), "\(String(describing: call?.model)) \(String(describing: call?.thinking))")
                }
            }

            print("live probe: 대신 조작")
            do {
                let world = FakeWorld()
                let (talk, log) = bar(world, [turn(use("a", "left_click", ["coordinate": [400, 300]]), use("b", "type", ["text": "안녕"]), use("c", "key", ["text": "Return"])),
                                              done("메모에 적어 놨어.")], name: "act")
                talk.take("메모에 안녕이라고 적어 줘", spoken: true)
                await settled(talk)
                check("한 답의 동작 셋을 순서대로", world.words.prefix(5) == ["move 400,300", "down 400,300", "up 400,300", "type 2 units", "type up"] && world.words.count == 7, world.words.joined(separator: " | "))
                let back = log.calls.count > 1 ? results(log.calls[1]) : []
                check("결과 셋, 묶음 이름 붙음", back.count == 3 && back.allSatisfy { $0["toolset_name"] as? String == "computer" && $0["is_error"] == nil }, "\(back.count)")
                check("멈춘 화면 사진은 마지막 결과에만", back.count == 3 && !hasImage(inner(back[0])) && !hasImage(inner(back[1])) && hasImage(inner(back[2])))
                check("요청 2번, 사진 2장 (말할 때 + 끝난 뒤)", log.calls.count == 2 && world.looks == 2, "\(log.calls.count) requests, \(world.looks) looks")
                check("끝나면 한 문장, 바는 다시 기다림", talk.reply == "메모에 적어 놨어." && talk.phase == .idle && talk.stats.actions == 3)
                talk.take("하나 더", spoken: true)
                await settled(talk)
                check("다음 말에 한 일이 따라감", opening(log.calls.last!).contains("[한 일: 클릭 1번, 글자 입력 1번, 키 누르기 1번]"), opening(log.calls.last!))
            }
            do {
                let world = FakeWorld()
                let (talk, log) = bar(world, [turn(use("a", "left_click", ["coordinate": [400, 300]]), use("b", "left_click", ["coordinate": [500, 300]]),
                                                   use("c", "left_click", ["coordinate": [600, 300]])), done()], think: 0.2, gap: 0.3, name: "stream")
                talk.take("셋 눌러 줘", spoken: true)
                await settled(talk)
                check("답이 다 오기 전에 앞 동작부터 실행", log.postedAtCall == [0, 3, 6] && log.postedAtEnd.first == 6 && world.downs == 3, "\(log.postedAtCall) \(log.postedAtEnd)")
                let first = talk.stats.firstAction ?? 9
                check("첫 클릭은 첫 블록이 오자마자 (0.2초 뒤)", first > 0.15 && first < 0.5, String(format: "%.3f s", first))
                let streamed = first
                let (old, _) = bar(FakeWorld(), [turn(use("a", "left_click", ["coordinate": [400, 300]]), use("b", "left_click", ["coordinate": [500, 300]]),
                                                      use("c", "left_click", ["coordinate": [600, 300]])), done()], think: 0.2, gap: 0.3, whole: true, name: "whole")
                old.take("셋 눌러 줘", spoken: true)
                await settled(old)
                let whole = old.stats.firstAction ?? 0
                check("한꺼번에 온 답도 순서대로 실행", old.stats.actions == 3 && whole > 0.7, String(format: "%.3f s", whole))
                print(String(format: "       (가짜 모델: 첫 블록 0.2초, 블록마다 0.3초) 첫 클릭까지 — 오는 대로 실행 %.2f초 · 답이 끝난 뒤 실행 %.2f초", streamed, whole))
            }
            do {
                let world = FakeWorld()
                let (talk, log) = bar(world, [turn(use("a", "key", ["text": "hyper+nothing"]), use("b", "left_click", ["coordinate": [400, 300]])), done("그 키는 못 눌렀어.")], name: "failstop")
                talk.take("눌러 줘", spoken: true)
                await settled(talk)
                let back = log.calls.count > 1 ? results(log.calls[1]) : []
                check("실패한 동작 뒤는 실행 안 함", world.posted.isEmpty && back.count == 2 && back[0]["is_error"] as? Bool == true && said(back[1]).hasPrefix("Not executed"), world.words.joined(separator: "|"))
                check("실패해도 대화는 이어짐", talk.reply == "그 키는 못 눌렀어.")
            }
            do {
                let world = FakeWorld()
                let (talk, log) = bar(world, [turn(use("a", "left_click", ["coordinate": [400, 300]])), turn(use("b", "left_click", ["coordinate": [400, 300]])), done()], name: "changed") { number, _ in
                    if number == 1 { world.list = [HandsWindow(id: 9, owner: 3, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), layer: 0)] }
                }
                talk.take("눌러 줘", spoken: true)
                await settled(talk)
                let back = log.calls.count > 1 ? results(log.calls[1]) : []
                check("본 뒤로 화면이 달라졌으면 누르지 않고 새 사진을 돌려줌", back.first?["is_error"] as? Bool == true && hasImage(inner(back.first ?? [:])) && world.downs == 1, "\(world.words)")
            }

            print("live probe: 사용자가 먼저")
            do {
                let world = FakeWorld()
                let (talk, log) = bar(world, [turn(use("a", "left_mouse_down")), done()], think: 0.6, name: "touch") { number, _ in
                    guard number == 2 else { return }
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    world.lastTouch = Date()
                }
                talk.take("끌어 줘", spoken: true)
                let began = Date()
                await settled(talk)
                check("모델이 생각하는 중에 손대면 멈추고, 누른 것을 놓음", world.downs == 1 && world.ups == 1 && talk.note == "네가 직접 하길래 멈췄어" && talk.phase == .idle, "\(world.words) \(String(describing: talk.note))")
                check("그 요청을 기다리지 않음", Date().timeIntervalSince(began) < 1.08 && log.calls.count == 2, String(format: "%.2f s", Date().timeIntervalSince(began)))
                let before = world.posted.count
                try? await Task.sleep(nanoseconds: 300_000_000)
                check("멈춘 뒤에는 아무것도 더 나가지 않음", world.posted.count == before)
            }
            do {
                let world = FakeWorld()
                let (talk, log) = bar(world, [done("첫 번째 답"), done("메모를 열었어.")], think: 0.6, name: "interrupt")
                talk.take("사파리 열어 줘", spoken: true)
                try? await Task.sleep(nanoseconds: 150_000_000)
                talk.take("아니 그거 말고 메모 열어 줘", spoken: true)
                await settled(talk)
                check("새 말이 오면 하던 것은 끊고 새 말을 따름", talk.reply == "메모를 열었어." && log.calls.count == 2 && talk.said == "아니 그거 말고 메모 열어 줘", "\(talk.reply) · \(log.calls.count)")
                check("끊긴 일이 무엇이었는지 알려 줌", opening(log.calls[1]).contains("끼어들어 끊겼음") && opening(log.calls[1]).contains("사파리 열어 줘"), opening(log.calls.last!))
            }
            do {
                let world = FakeWorld()
                let (talk, log) = bar(world, [turn(use("a", "left_mouse_down")), done("끝")], think: 0.5, name: "stopword")
                talk.take("끌어 줘", spoken: true)
                await wait { world.downs == 1 }
                talk.heardFromMicrophone(.draft("멈춰"))
                await settled(talk, 1)
                check("\"멈춰\"는 말이 끝나기를 기다리지 않고 바로", !talk.isBusy && world.ups == 1 && talk.note == "멈췄어" && talk.reply.isEmpty, "\(talk.phase) \(world.words) \(String(describing: talk.note))")
                let asked = log.calls.count
                talk.heardFromMicrophone(.said("멈춰"))
                try? await Task.sleep(nanoseconds: 100_000_000)
                check("멈춘 뒤의 \"멈춰\"는 모델에게 가지 않음", log.calls.count == asked && !talk.isBusy, "\(log.calls.count)")
                talk.sleep()
                talk.heardFromMicrophone(.said("자는 동안의 말"))
                check("자는 동안에는 들은 것이 있어도 안 받음", talk.phase == .asleep && log.calls.count == asked)
            }
            do {
                let world = FakeWorld()
                let (talk, _) = bar(world, [turn(use("a", "left_mouse_down")), done()], think: 0.5, name: "sleep")
                talk.take("끌어 줘", spoken: true)
                await wait { world.downs == 1 }
                talk.sleep()
                try? await Task.sleep(nanoseconds: 200_000_000)
                check("일하는 중에 재워도 누른 것을 놓고, 다시 깨지 않음", world.ups == 1 && talk.phase == .asleep && !talk.isBusy && talk.mic == .off, "\(world.ups) \(talk.phase)")
            }

            print("live probe: 되돌릴 수 없는 일은 먼저 물음")
            do {
                let world = FakeWorld()
                let (talk, log) = bar(world, [turn(tool("q", "confirm", ["action": "이 메일을 김하늘에게 보낼게"])), turn(use("a", "left_click", ["coordinate": [400, 300]])), done("보냈어.")], name: "yes")
                talk.take("이 메일 하늘이한테 보내 줘", spoken: true)
                await wait { talk.phase == .asking }
                check("보내기 전에 묻고 기다림", talk.question == "이 메일을 김하늘에게 보낼게" && world.posted.isEmpty && log.calls.count == 1, "\(String(describing: talk.question))")
                talk.take("응", spoken: true)
                await settled(talk)
                check("\"응\"이라고 말하면 이어서 함", world.downs == 1 && talk.reply == "보냈어." && talk.question == nil && log.calls.count == 3
                      && said(results(log.calls[1]).first ?? [:]).contains("허락함"), "\(world.words) \(talk.reply)")
            }
            do {
                let world = FakeWorld()
                let (talk, log) = bar(world, [turn(tool("q", "confirm", ["action": "파일 3개를 지울게"])), done("안 지웠어.")], name: "no")
                talk.take("이거 지워 줘", spoken: true)
                await wait { talk.phase == .asking }
                talk.settle(false)
                await settled(talk)
                check("\"아니\"면 하지 않음", world.posted.isEmpty && talk.reply == "안 지웠어." && said(results(log.calls.last!).first ?? [:]).contains("허락하지 않음"))
                let (other, otherLog) = bar(FakeWorld(), [turn(tool("q", "confirm", ["action": "주문할게"])), done("새 답")], name: "otherwords")
                other.take("이거 주문해 줘", spoken: true)
                await wait { other.phase == .asking }
                other.take("아 잠깐 수량을 두 개로 바꿔 줘", spoken: true)
                await settled(other)
                check("물음에 다른 말을 하면 그 일은 접고 새 말을 따름", otherLog.calls.count == 2 && opening(otherLog.calls[1]).contains("수량을 두 개로") && other.question == nil && other.reply == "새 답",
                      "\(otherLog.calls.count) \(other.reply)")
            }
            do {
                let world = FakeWorld()
                let (talk, _) = bar(world, [turn(use("a", "left_click", ["coordinate": [400, 300]])), done("눌렀어.")], name: "asksfirst")
                talk.asksFirst = true
                talk.take("눌러 줘", spoken: true)
                await wait { talk.phase == .asking }
                check("\"처음 누르기 전에 물어보기\"를 켜면 먼저 물음", talk.question == "대신 조작해도 돼?" && world.posted.isEmpty)
                talk.settle(true)
                await settled(talk)
                check("허락하면 누름", world.downs == 1 && talk.reply == "눌렀어.")
            }

            print("live probe: 맥에서 소리가 나는 동안")
            do {
                let world = FakeWorld()
                let (talk, log) = bar(world, [done("강의에서 방금 한 말은…"), turn(use("a", "left_mouse_down")), done("끝")], think: 0.4, name: "loud")
                talk.wake()
                talk.isPlaying = { true }
                talk.heardFromMicrophone(.said("오늘 강의는 여기까지입니다"))
                try? await Task.sleep(nanoseconds: 80_000_000)
                check("영상 속의 말은 이름을 안 부르면 넘기지 않음", log.calls.isEmpty && !talk.isBusy)
                talk.heardFromMicrophone(.said("클로드 방금 뭐라고 했어?"))
                await settled(talk)
                check("이름을 부르면 받음", log.calls.count == 1 && opening(log.calls[0]).contains("다른 소리가 나는 중") && talk.reply.hasPrefix("강의에서"))
                talk.heardFromMicrophone(.said("클로드 이거 끌어 줘"))
                await wait { world.downs == 1 }
                talk.heardFromMicrophone(.said("그리고 다음 장에서는 다른 것을 봅니다"))
                try? await Task.sleep(nanoseconds: 80_000_000)
                check("일하는 중에 영상이 말해도 끊기지 않음", talk.isBusy && world.ups == 0 && talk.said == "클로드 이거 끌어 줘")
                talk.heardFromMicrophone(.said("그만"))
                await settled(talk, 1)
                check("그래도 \"그만\"은 들음", !talk.isBusy && world.ups == 1 && talk.note == "멈췄어")
                talk.loudMode = .all
                talk.heardFromMicrophone(.said("다 듣기로 바꾸면 이것도 받음"))
                await settled(talk)
                check("\"다 듣기\"면 가리지 않음", opening(log.calls.last!).contains("다 듣기로 바꾸면"))
            }

            print("live probe: 나에게 한 말이 아닐 때 · 넘기기")
            do {
                let world = FakeWorld()
                let (talk, log) = bar(world, [done("∅"), done("응, 듣고 있어.")], name: "silent")
                talk.take("그래서 내일 몇 시에 만나", spoken: true)
                await settled(talk)
                check("∅이면 바에 아무것도 안 뜸", talk.reply.isEmpty && talk.said.isEmpty && talk.note == nil && talk.phase == .idle, "'\(talk.reply)' '\(talk.said)'")
                talk.take("클로드 듣고 있어?", spoken: true)
                await settled(talk)
                check("그 말은 다음 대화에 남기지 않음", !opening(log.calls.last!).contains("내일 몇 시에") && talk.reply == "응, 듣고 있어.")
            }
            do {
                let (talk, log) = bar(FakeWorld(), [done("∅"), done("∅"), done("∅"), done("불렀어?")], name: "strangers")
                talk.wake()
                for words in ["그래서 어제 그 영화 봤어?", "아니 아직 못 봤어", "주말에 같이 보자"] {
                    talk.heardFromMicrophone(.said(words))
                    await settled(talk)
                }
                check("나에게 한 말이 아닌 것이 세 번 이어지면 이름을 부를 때만 들음", talk.nameOnly && log.calls.count == 3 && talk.note?.contains("클로드") == true && talk.reply.isEmpty,
                      "\(talk.nameOnly) \(log.calls.count) \(String(describing: talk.note))")
                talk.heardFromMicrophone(.said("오늘 저녁 뭐 먹지"))
                try? await Task.sleep(nanoseconds: 60_000_000)
                check("그 뒤로 방에서 오가는 말은 요청이 되지 않음", log.calls.count == 3 && !talk.isBusy)
                talk.heardFromMicrophone(.said("클로드, 지금 몇 시야?"))
                await settled(talk)
                check("이름을 부르면 받고, 다시 다 들음", log.calls.count == 4 && !talk.nameOnly && talk.reply == "불렀어?", "\(log.calls.count) \(talk.reply)")
                talk.heardFromMicrophone(.said("그럼 이건?"))
                await settled(talk)
                check("이어서 한 말은 이름 없이도 받음", log.calls.count == 5)
            }
            do {
                let world = FakeWorld()
                let (talk, log) = bar(world, [turn(tool("h", "hand_over", ["to": "sonnet", "reason": "여러 단계"])), done("깊게 생각한 답")], name: "handover")
                talk.speed = .fastest
                talk.take("이 표에서 뭐가 잘못됐는지 봐 줘", spoken: true)
                await settled(talk)
                check("빠른 모델이 어려운 일은 윗 모델에 넘김", log.calls.count == 2 && log.calls[0].model == .haiku && log.calls[1].model == .sonnet
                      && log.calls[1].thinking?["type"] as? String == "between_tools" && talk.reply == "깊게 생각한 답" && talk.takenOverBy == nil,
                      "\(log.calls.map { $0.model.word })")
                let (deep, deepLog) = bar(FakeWorld(), [turn(tool("h", "hand_over", ["to": "fable", "reason": "x"])), done()], name: "handover-bad")
                deep.take("넘겨 봐", spoken: true)
                await settled(deep)
                check("정해진 모델 밖으로는 넘기지 않음", deepLog.calls.count == 2 && deepLog.calls[1].model == .sonnet && results(deepLog.calls[1]).first?["is_error"] as? Bool == true)
            }
            do {
                let world = FakeWorld()
                let (talk, log) = bar(world, [turn(tool("p", "point_at_screen", ["marks": [["x": 400, "y": 300, "label": "여기를 눌러"]]])), done("표시해 놨어.")], name: "point")
                talk.take("어디 눌러야 해?", spoken: true)
                await settled(talk)
                check("가리키기만 할 때는 누르지 않고 화면에 표시", world.posted.isEmpty && talk.board.marks.count == 1 && said(results(log.calls.last!).first ?? [:]).contains("1개 표시함") && talk.reply == "표시해 놨어.",
                      "\(talk.board.marks.count) \(said(results(log.calls.last!).first ?? [:]))")
            }

            print("live probe: 끊긴 연결")
            do {
                let world = FakeWorld()
                let (talk, log) = bar(world, [turn(use("a", "left_click", ["coordinate": [400, 300]]), use("b", "left_click", ["coordinate": [500, 300]])), done("나머지도 했어.")], fail: [1: 1], name: "broken")
                talk.take("둘 눌러 줘", spoken: true)
                await settled(talk)
                let again = log.calls.count > 1 ? (log.calls[1].messages.last?["content"] as? [[String: Any]] ?? []) : []
                check("동작이 나간 뒤 끊긴 답은 그대로 다시 보내지 않음", world.downs == 1 && log.calls.count == 2 && log.calls[1].messages.count == 1, "\(world.downs) downs, \(log.calls.count) requests")
                check("무엇이 이미 실행됐는지와 지금 화면을 알려 줌", again.contains { ($0["text"] as? String ?? "").contains("이미 실행됐습니다") } && again.filter { $0["type"] as? String == "image" }.count == 2
                      && talk.reply == "나머지도 했어.", "\(again.compactMap { $0["text"] as? String }.last ?? "")")
            }
            do {
                let world = FakeWorld()
                let (talk, log) = bar(world, [done("버려질 답"), done("다시 해서 됐어.")], fail: [1: 0], name: "retry")
                talk.take("안녕", spoken: true)
                await settled(talk)
                check("아무것도 하기 전에 끊기면 한 번만 다시", log.calls.count == 2 && talk.reply == "다시 해서 됐어." && world.posted.isEmpty, "\(log.calls.count) \(talk.reply)")
                let (dead, deadLog) = bar(FakeWorld(), [done(), done(), done()], fail: [1: 0, 2: 0], name: "dead")
                dead.take("안녕", spoken: true)
                await settled(dead)
                check("두 번 끊기면 그만두고 말해 줌", deadLog.calls.count == 2 && dead.reply.isEmpty && dead.note != nil && dead.phase == .idle, "\(deadLog.calls.count) \(String(describing: dead.note))")
            }

            print("live probe: 손대지 않는 곳")
            do {
                let world = FakeWorld()
                world.frontApp = "com.apple.systempreferences"
                let (talk, log) = bar(world, [turn(use("a", "left_click", ["coordinate": [400, 300]])), done("여기는 네가 직접 해 줘.")], name: "guarded")
                talk.take("이 스위치 켜 줘", spoken: true)
                await settled(talk)
                let content = log.calls.first?.messages.first?["content"] as? [[String: Any]] ?? []
                check("시스템 설정은 보기만 하고 누르지 않음", world.posted.isEmpty && hasImage(content) && results(log.calls.last!).first?["is_error"] as? Bool == true && talk.reply == "여기는 네가 직접 해 줘.")
                let hidden = FakeWorld()
                hidden.frontApp = "com.apple.Passwords"
                let (other, otherLog) = bar(hidden, [done("그 앱은 안 봐.")], name: "hidden")
                other.take("이 비밀번호 뭐야", spoken: true)
                await settled(other)
                let seen = otherLog.calls.first?.messages.first?["content"] as? [[String: Any]] ?? []
                check("비밀번호 앱이 앞에 있으면 사진도 보내지 않음", !hasImage(seen) && hidden.looks == 0 && opening(otherLog.calls[0]).contains("보지 않았습니다"))
                let secret = FakeWorld()
                secret.isTypingSecret = true
                let (third, thirdLog) = bar(secret, [turn(use("a", "type", ["text": "x"])), done()], name: "secret")
                third.take("여기 입력해 줘", spoken: true)
                await settled(third)
                check("비밀번호 칸이 열려 있으면 보지도 누르지도 않음", secret.looks == 0 && secret.posted.isEmpty && !hasImage(thirdLog.calls.first?.messages.first?["content"] as? [[String: Any]] ?? []))
                let locked = FakeWorld()
                locked.isLocked = true
                let (fourth, fourthLog) = bar(locked, [done()], name: "locked")
                fourth.take("안녕", spoken: true)
                await settled(fourth)
                check("화면이 잠겨 있으면 요청도 보내지 않음", fourthLog.calls.isEmpty && fourth.note?.contains("잠겨") == true)
                let blind = FakeWorld()
                blind.blind = true
                let (fifth, fifthLog) = bar(blind, [turn(use("a", "left_click", ["coordinate": [1, 1]])), done("화면이 안 보여.")], name: "blind")
                fifth.take("이거 눌러 줘", spoken: true)
                await settled(fifth)
                check("화면 기록 권한이 없으면 말로만 답하고 누르지 않음", blind.posted.isEmpty && opening(fifthLog.calls[0]).contains("화면 기록 권한") && fifth.reply == "화면이 안 보여.")
            }
            do {
                let (talk, log) = bar(FakeWorld(), [done()], name: "nokey")
                log.center?.key = { "" }
                talk.take("안녕", spoken: true)
                await settled(talk, 1)
                check("API 키가 없으면 요청하지 않고 알려 줌", log.calls.isEmpty && talk.note?.contains("API 키") == true)
                let world = FakeWorld()
                let endless = (0..<40).map { turn(use("k\($0)", "key", ["text": "Down"])) }
                let (loop, loopLog) = bar(world, endless, name: "endless")
                loop.take("끝없이 내려 줘", spoken: true)
                await settled(loop, 20)
                check("끝없이 이어지는 일은 16번에서 멈춤", loopLog.calls.count == LiveTalk.mostRounds && loop.note == "너무 오래 걸려서 멈췄어" && !loop.isBusy, "\(loopLog.calls.count) \(String(describing: loop.note))")
            }

            print("live probe: 조작 속도")
            do {
                var waited: [AssistantHands.Pace: Double] = [:]
                for pace in AssistantHands.Pace.allCases {
                    let world = FakeWorld()
                    let hands = AssistantHands(world: world, options: .init(), quick: true)
                    hands.pace = pace
                    do {
                        try await hands.hold()
                        _ = try await hands.see()
                        var failed = false
                        let call = AssistantMessage.ToolCall(id: "a", name: "left_click", toolset: "computer", input: ["coordinate": [400, 300]], broken: false)
                        _ = try await hands.result(for: call, first: true, failed: &failed)
                        _ = try await hands.aftermath(of: 1)
                    } catch { check("\(pace.title) 실행", false, "\(error)") }
                    hands.release()
                    waited[pace] = hands.stats.waited
                    check("\(pace.title): 놓은 뒤 지켜보기도 끝", !hands.isHolding && world.downs == 1)
                }
                let slow = waited[.deliberate] ?? 0, mid = waited[.balanced] ?? 0, fast = waited[.fast] ?? 0
                check("클릭 한 번의 기다림: 천천히 > 보통 > 빠르게", slow > mid && mid > fast && fast < slow * 0.6, String(format: "%.3f / %.3f / %.3f", slow, mid, fast))
                print(String(format: "       클릭 한 번과 화면 확인에 일부러 기다리는 시간 — 천천히 %.2f초 · 보통 %.2f초 · 빠르게 %.2f초", slow, mid, fast))
            }

            print("live probe: \(passed) passed, \(failed) failed")
        }
        let until = Date().addingTimeInterval(120)
        while !finished, Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        if !finished { print("live probe: timed out") }
    }
}
