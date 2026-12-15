import Foundation

extension Probe {
    /// Part of ATFM_PROBE_IDEAS: "키우기" on made-up input — how an answer becomes the three lines of a plan, what
    /// would be asked (of nobody), old archives still loading, and sending to a stand-in checklist. The centre is
    /// only looked at on scratch data (ATFM_DEBUG_DATA_DIR + ATFM_DEBUG_IDEAS_SAMPLE=1): never the real archive or key.
    @MainActor static func probeIdeaGrowth() {
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print("    \(ok ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : " — \(detail)")")
            if !ok { failures += 1 }
        }
        let a = "⌘C로 복사한 색상 코드가 쌓이는 메뉴 막대 목록", b = "클립보드를 지켜보다 정규식으로 색상 코드만 저장", c = "색상 코드 정규식을 예시 다섯 개로 시험"

        print("ideas probe: 키우기 — 답을 세 줄로")
        check("그대로 온 세 줄", IdeaPlan.lines(from: "\(a)\n\(b)\n\(c)") == [a, b, c])
        check("번호가 붙은 세 줄", IdeaPlan.lines(from: "1. \(a)\n2) \(b)\n(3) \(c).") == [a, b, c])
        check("머리말이 붙은 세 줄", IdeaPlan.lines(from: "만들 것: \(a)\n방법 — \(b)\n첫걸음：\(c)") == [a, b, c])
        check("마크다운 글머리표 · 굵은 글씨", IdeaPlan.lines(from: "- **\(a)**\n- \(b)\n* `\(c)`") == [a, b, c])
        check("제목 줄과 빈 줄이 섞임", IdeaPlan.lines(from: "세 줄 계획:\n\n\(a)\n\n\(b)\n\(c)\n") == [a, b, c])
        check("다섯 줄이 오면 앞의 세 줄", IdeaPlan.lines(from: "\(a)\n\(b)\n\(c)\n덧붙임 하나\n덧붙임 둘") == [a, b, c])
        check("한 문단으로 온 세 문장", IdeaPlan.lines(from: "\(a). \(b). \(c).") == [a, b, c])
        check("두 줄만 오면 두 줄", IdeaPlan.lines(from: "\(a)\n\(b)") == [a, b])
        check("빈 답 · 기호뿐인 답", IdeaPlan.lines(from: "").isEmpty && IdeaPlan.lines(from: " \n---\n***\n").isEmpty)
        let numbers = IdeaPlan.lines(from: "30분 타이머가 달린 한 화면짜리 앱\n2.5배속으로 다시 듣는 버튼 하나\n10:30에 울리는 알림 하나 만들어 보기")
        check("숫자로 시작하는 내용은 지우지 않음", numbers == ["30분 타이머가 달린 한 화면짜리 앱", "2.5배속으로 다시 듣는 버튼 하나", "10:30에 울리는 알림 하나 만들어 보기"], numbers.joined(separator: " / "))
        let long = IdeaPlan.lines(from: String(repeating: "아주 긴 줄 ", count: 40))
        check("너무 긴 줄은 \(IdeaPlan.longest)자에서 …", long.count == 1 && long[0].count == IdeaPlan.longest && long[0].hasSuffix("…"), "\(long.first?.count ?? 0)자")
        check("말줄임표는 남기고 마침표만 지움", IdeaPlan.lines(from: "아직 모르는 것...\n끝.\n셋") == ["아직 모르는 것...", "끝", "셋"])

        print("ideas probe: 키우기 — 요청")
        var factory = IdeaFactory(name: "코딩", keywords: "맥 앱, 자동화", createdAt: Date(), model: ClaudeModel.sonnet.rawValue, depth: .low)
        for number in 1...12 {
            factory.ideas.append(Idea(number: number, text: "아이디어 \(number)번", createdAt: Date(), verdict: number == 5 ? .rejected : number == 6 ? .pending : .approved))
        }
        let target = factory.ideas[9]                                        // #10
        let message = IdeaPlan.user(for: target, in: factory)
        let others = message.split(separator: "\n").filter { $0.hasPrefix("- ") }
        check("아이디어와 주제가 들어감", message.contains("계획을 세울 아이디어 (#10): 아이디어 10번") && message.contains("주제 키워드: 맥 앱, 자동화"))
        check("함께 보내는 것은 승인한 다른 아이디어 최근 \(IdeaPlan.keepOthers)개", others.count == IdeaPlan.keepOthers && !others.contains("- 아이디어 10번")
              && !others.contains("- 아이디어 5번") && !others.contains("- 아이디어 6번") && others.last == "- 아이디어 12번", others.joined(separator: " "))
        var alone = IdeaFactory(name: "혼자", keywords: "하나", createdAt: Date())
        alone.ideas = [Idea(number: 1, text: "하나뿐인 아이디어", createdAt: Date(), verdict: .approved)]
        check("다른 승인이 없으면 그 부분은 없음", !IdeaPlan.user(for: alone.ideas[0], in: alone).contains("함께 승인된"))
        let request = ClaudeAPI.Request(apiKey: "probe-key", model: factory.model, effort: factory.depth.rawValue, system: IdeaPlan.system, user: message,
                                        fallbacks: factory.claudeModel.takesFallbacks, maxTokens: IdeaPlan.maxTokens)
        let body = ClaudeAPI.body(request)
        let idea = ClaudeAPI.body(ClaudeAPI.Request(apiKey: "probe-key", model: factory.model, effort: "medium", system: "s", user: "u", fallbacks: false))
        check("공장의 모델 · 깊이로, 토큰 한도는 \(IdeaPlan.maxTokens)", body["model"] as? String == "claude-sonnet-5-5" && (body["output_config"] as? [String: String])?["effort"] == "low"
              && body["max_tokens"] as? Int == IdeaPlan.maxTokens && body["fallbacks"] as? String == "default" && (body["thinking"] as? [String: String])?["type"] == "adaptive")
        check("아이디어 요청의 한도는 그대로 \(ClaudeAPI.maxTokens)", idea["max_tokens"] as? Int == ClaudeAPI.maxTokens && idea["fallbacks"] == nil)
        check("지시문에 세 줄의 역할이 다 있음", IdeaPlan.labels.allSatisfy { IdeaPlan.system.contains($0) }, "\(IdeaPlan.system.count)자")

        print("ideas probe: 키우기 — 보관")
        let old = #"{"id":"6F0C1F5E-5B0B-4E0B-9C59-0A8B6C1D2E3F","number":3,"text":"예전 아이디어","createdAt":"2026-12-01T10:00:00Z","verdict":"approved","thinkSeconds":21.5}"#
        let decoder = JSONDecoder(), encoder = JSONEncoder()
        decoder.dateDecodingStrategy = .iso8601
        encoder.dateEncodingStrategy = .iso8601
        let loaded = try? decoder.decode(Idea.self, from: Data(old.utf8))
        check("예전에 저장한 아이디어(계획 없음)가 그대로 읽힘", loaded?.number == 3 && loaded?.verdict == .approved && loaded?.plan == nil && loaded?.sentAt == nil)
        var grown = loaded ?? Idea(number: 3, text: "예전 아이디어", createdAt: Date())
        grown.plan = [a, b, c]
        grown.sentAt = Date(timeIntervalSince1970: 1_800_000_000)
        let again = (try? encoder.encode(grown)).flatMap { try? decoder.decode(Idea.self, from: $0) }
        check("계획 · 보낸 때가 저장했다 읽어도 같음", again == grown)
        check("첫걸음은 세 줄이 다 있을 때의 셋째 줄", grown.firstStep == c && Idea(number: 1, text: "t", createdAt: Date(), plan: [a, b]).firstStep == nil)
        check("복사하는 글", IdeaPlan.text(for: grown) == "예전 아이디어\n만들 것: \(a)\n방법: \(b)\n첫걸음: \(c)" && IdeaPlan.text(for: Idea(number: 1, text: "t", createdAt: Date())) == "t")

        print("ideas probe: 키우기 — 체크리스트로 (가짜 체크리스트)")
        if IdeaFactoryCenter.scratch, let directory = ProcessInfo.processInfo.environment["ATFM_DEBUG_DATA_DIR"] {
            let center = IdeaFactoryCenter(directory: URL(fileURLWithPath: directory, isDirectory: true))
            var sent: [(text: String, someday: Bool)] = []
            center.addToChecklist = { sent.append(($0, $1)) }
            if let first = center.factories.first, let planned = first.ideas.first(where: { $0.firstStep != nil && $0.verdict == .approved }),
               let plain = first.ideas.first(where: { $0.verdict == .approved && $0.plan == nil && $0.sentAt == nil }),
               let rejected = first.ideas.first(where: { $0.verdict == .rejected }) {
                center.sendToChecklist(plain.id, in: first.id)
                check("승인한 아이디어 → \"언젠가\"로 한 줄", sent.count == 1 && sent[0].text == plain.text && sent[0].someday
                      && center.factory(first.id)?.ideas.first { $0.id == plain.id }?.sentAt != nil)
                center.sendFirstStep(planned.id, in: first.id)
                check("계획의 셋째 줄 → 오늘 할 일로 한 줄", sent.count == 2 && sent[1].text == planned.plan?.last && !sent[1].someday
                      && center.factory(first.id)?.ideas.first { $0.id == planned.id }?.stepSentAt != nil)
                center.sendFirstStep(plain.id, in: first.id)
                center.sendToChecklist(rejected.id, in: first.id)
                check("계획이 없는 아이디어의 첫걸음 · 거절한 아이디어는 보내지 않음", sent.count == 2)
                center.requestPlan(for: plain.id, in: first.id)
                check("가짜 서버가 없는 테스트 실행은 계획을 요청하지 않음", !center.canPlan && center.planning.isEmpty && center.factory(first.id)?.usage.requests == first.usage.requests)
                center.clearPlan(for: planned.id, in: first.id)
                let cleared = center.factory(first.id)?.ideas.first { $0.id == planned.id }
                check("계획 지우기: 계획과 첫걸음 표시가 함께 사라짐", cleared?.plan == nil && cleared?.stepSentAt == nil && cleared?.verdict == .approved)
            } else {
                check("예시 공장(ATFM_DEBUG_IDEAS_SAMPLE=1)이 있어야 함", false)
            }
        } else {
            print("    SKIP ATFM_DEBUG_DATA_DIR이 없어서 건너뜀 (실제 보관함과 키는 읽지 않음)")
        }
        print(failures == 0 ? "ideas probe: 키우기 PASS" : "ideas probe: 키우기 FAIL (\(failures))")
    }
}
