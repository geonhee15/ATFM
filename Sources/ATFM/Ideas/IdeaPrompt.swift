import Foundation

/// What a factory tells the model, and how the answer is tidied and checked against the archive.
enum IdeaPrompt {
    /// The standing instructions. The same for every factory and every request.
    static let system = """
    당신은 "아이디어 공장"입니다. 사용자가 던진 주제 키워드를 바탕으로 아이디어를 한 번에 딱 하나씩 만들어 냅니다. 만든 아이디어는 맥의 메뉴 막대 한 줄에 뜨고, 사용자는 그것을 승인하거나 거절합니다. 공장은 몇 시간에서 며칠씩 돌아가므로, 같은 주제로 수백 번 불려도 매번 새로운 것을 내야 합니다.

    출력
    - 아이디어 하나만, 한 줄로 냅니다. 머리말, 설명, 번호, 따옴표, 마크다운, 줄바꿈을 붙이지 않습니다.
    - 길이는 한 단어에서 한 문장까지입니다. 짧을수록 좋습니다(되도록 공백 포함 30자 안팎). 다만 그 한 줄만 읽고도 무엇인지 떠올릴 수 있을 만큼은 구체적이어야 합니다.
    - 주제 키워드에 쓰인 언어로 씁니다.

    새로움
    - "지금까지 나온 아이디어"에 있는 것과 같은 아이디어, 표현만 바꾼 것, 같은 발상의 변형(대상 · 플랫폼 · 수식어만 바꾼 것)은 내지 않습니다.
    - 목록이 한쪽으로 몰려 있으면 아직 아무도 건드리지 않은 쪽을 찾습니다. 요청마다 주어지는 "이번 관점"은 그 방향을 잡는 실마리입니다. 억지로 끼워 맞출 필요는 없습니다.
    - 누구나 가장 먼저 떠올릴 뻔한 것은 피합니다.

    취향
    - ✓는 사용자가 승인한 아이디어, ✗는 거절한 아이디어, ·는 아직 평가하지 않은 아이디어입니다.
    - 승인된 것들에 공통된 결(분야, 규모, 분위기, 실용적인지 엉뚱한지)을 읽어 그쪽으로 더 기울이고, 거절된 것들의 결은 피합니다.
    - 승인된 아이디어를 조금 바꿔 다시 내는 것은 중복입니다. 취향은 방향이지 베낄 원본이 아닙니다.
    - 표시가 아직 거의 없으면 넓게 탐색합니다.

    답하기 전에 충분히 생각합니다. 후보를 여럿 떠올리고, 목록과 겹치는 것을 지우고, 사용자의 취향에 가장 맞으면서 가장 새로운 하나를 고릅니다.
    """

    /// Lenses handed out in turn, so that successive requests do not start from the same place.
    static let angles = [
        "누군가 매일 겪는 사소한 불편 하나를 없애기",
        "서로 상관없어 보이는 두 가지를 섞기",
        "지금 당연한 방식을 정반대로 뒤집기",
        "아주 좁은 특정 사용자 한 명만을 위해 만들기",
        "기능을 하나만 남기고 극단적으로 단순하게",
        "손으로 반복하는 일을 자동으로",
        "재미와 놀이를 넣기",
        "십 년 뒤에는 당연해져 있을 것",
        "돈이나 시간을 눈에 띄게 아껴 주기",
        "초보자가 처음 부딪히는 벽을 낮추기",
        "혼자 하던 일을 여럿이 함께 하게 만들기",
        "보이지 않던 것을 눈에 보이게 만들기",
        "손에 잡히는 물건이나 오래된 습관을 옮겨 오기",
        "시간 · 크기 · 예산에 일부러 빡빡한 제약을 걸기",
        "이미 있는 도구가 놓치고 있는 빈틈 메우기",
        "전혀 다른 분야의 방식을 빌려 오기",
        "하지 않게 해 주는 것 — 무언가를 줄이거나 없애기",
        "실패하거나 틀렸을 때를 위한 것",
    ]

    /// How much of a long archive goes into a request. Whatever is left out is still caught by `twin(of:in:)`.
    static let keepApproved = 120
    static let keepRejected = 80
    static let keepPending = 100

    /// The archive as the model sees it: "#12 ✓ …" lines in order, and how many older ones were left out.
    static func history(_ ideas: [Idea]) -> (lines: [String], omitted: Int) {
        func latest(_ verdict: IdeaVerdict, _ limit: Int) -> [Idea] { Array(ideas.filter { $0.verdict == verdict }.suffix(limit)) }
        let kept = (latest(.approved, keepApproved) + latest(.rejected, keepRejected) + latest(.pending, keepPending)).sorted { $0.number < $1.number }
        return (kept.map { "#\($0.number) \($0.verdict.mark) \($0.text)" }, ideas.count - kept.count)
    }

    /// The request for a factory's next idea. `avoid`: the answer just given turned out to repeat an older idea.
    static func user(for factory: IdeaFactory, avoid: (text: String, number: Int)? = nil) -> String {
        let (lines, omitted) = history(factory.ideas)
        var parts = ["주제 키워드: \(factory.keywords)", "공장 이름: \(factory.name)", ""]
        if lines.isEmpty {
            parts.append("지금까지 나온 아이디어: 아직 없음")
        } else {
            let approved = factory.count(.approved), rejected = factory.count(.rejected)
            parts.append("지금까지 나온 아이디어 (\(factory.ideas.count)개 · 승인 \(approved) · 거절 \(rejected)):")
            if omitted > 0 { parts.append("(오래된 \(omitted)개는 줄였습니다. 그것들과도 겹치지 않아야 합니다.)") }
            parts.append(contentsOf: lines)
        }
        parts.append("")
        parts.append("이번 관점: \(angles[(factory.nextNumber - 1 + Int(factory.id.uuid.0)) % angles.count])")
        if let avoid {
            parts.append("방금 낸 답 \"\(avoid.text)\"은(는) #\(avoid.number) 아이디어와 겹칩니다. 전혀 다른 방향에서 다시 찾아 주세요.")
        }
        parts.append("")
        parts.append("#\(factory.nextNumber) 아이디어를 한 줄로 내 주세요.")
        return parts.joined(separator: "\n")
    }

    // MARK: Tidying the answer

    static let longest = 140

    /// One clean line out of whatever came back: no numbering, quotes or markdown, and no second line.
    static func clean(_ raw: String) -> String {
        var line = raw.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        for _ in 0..<3 {
            let before = line
            line = line.replacingOccurrences(of: #"^(#?\d+\s*[\.\):：]?\s+|[-•*]\s+|아이디어\s*[:：]\s*|idea\s*[:：]\s*)"#, with: "",
                                             options: [.regularExpression, .caseInsensitive])
            line = line.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`*_“”‘’「」『』«» \t"))
            // The full stop goes too (a menu bar line reads better without), and may have hidden a closing quote.
            if line.hasSuffix("."), !line.hasSuffix("..") { line.removeLast() }
            if line == before { break }
        }
        line = line.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        if line.count > longest {
            // More than a sentence came back: keep the first one.
            if let end = line.prefix(longest).lastIndex(where: { ".!?。".contains($0) }), line.distance(from: line.startIndex, to: end) > 8 {
                line = String(line[...end])
            } else {
                line = String(line.prefix(longest - 1)) + "…"
            }
        }
        if line.hasSuffix("."), !line.hasSuffix("..") { line.removeLast() }
        return key(line).isEmpty ? "" : line            // punctuation alone is not an idea
    }

    // MARK: Telling repeats apart

    /// Letters and digits only, lower-cased: "맥 유틸리티!" and "맥유틸리티" are the same idea.
    static func key(_ text: String) -> String {
        String(String.UnicodeScalarView(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
    }

    /// 0…1: how much of two ideas' wording is shared (Dice's coefficient over pairs of neighbouring characters).
    static func similarity(_ a: String, _ b: String) -> Double {
        let left = Array(key(a)), right = Array(key(b))
        if left == right { return left.isEmpty ? 0 : 1 }
        guard left.count >= 2, right.count >= 2 else { return 0 }
        func pairs(_ characters: [Character]) -> [String: Int] {
            var counts: [String: Int] = [:]
            for index in 0..<(characters.count - 1) { counts[String(characters[index...index + 1]), default: 0] += 1 }
            return counts
        }
        let first = pairs(left), second = pairs(right)
        let shared = first.reduce(0) { $0 + min($1.value, second[$1.key] ?? 0) }
        return 2 * Double(shared) / Double(left.count - 1 + right.count - 1)
    }

    static let sameAbove = 0.82

    /// The archived idea this one repeats, if any: the same letters, or nearly the same wording.
    static func twin(of text: String, in ideas: [Idea]) -> Idea? {
        let mine = key(text)
        guard !mine.isEmpty else { return nil }
        return ideas.first { key($0.text) == mine } ?? (mine.count < 4 ? nil : ideas.first { similarity($0.text, text) >= sameAbove })
    }
}
