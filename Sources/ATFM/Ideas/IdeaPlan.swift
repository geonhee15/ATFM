import Foundation

/// "키우기": what Claude is asked when an approved idea is to be grown into a plan of three lines, and how the
/// answer is tidied. The three lines have fixed roles, in this order.
enum IdeaPlan {
    /// What each of the three lines is, as the archive labels them.
    static let labels = ["만들 것", "방법", "첫걸음"]

    /// A plan is three short lines after a little thinking: less room than an idea gets, so that one click
    /// cannot cost much.
    static let maxTokens = 8000

    static let system = """
    당신은 "아이디어 공장"의 설계 담당입니다. 사용자가 승인한 아이디어 하나를 받아, 그것을 실제로 만들기 시작할 수 있게 해 주는 계획을 정확히 세 줄로 씁니다. 세 줄은 작은 카드에 그대로 표시되고, 셋째 줄은 사용자의 오늘 할 일 목록으로 보내질 수 있습니다.

    세 줄의 역할 (반드시 이 순서)
    1. 만들 것 — 가장 작은 첫 버전. 무엇이 되면 "만들었다"고 할 수 있는지.
    2. 방법 — 그 첫 버전을 만드는 데 가장 중요한 재료나 길(도구, 기술, 핵심 단계).
    3. 첫걸음 — 오늘 30분 안에 끝낼 수 있는 첫 행동 하나. 이 줄만 따로 읽어도 무엇을 하라는지 알 수 있어야 합니다.

    출력
    - 정확히 세 줄만 냅니다. 줄마다 한 문장입니다.
    - 번호, 머리말("만들 것:" 같은 것), 마크다운, 빈 줄, 앞뒤에 덧붙이는 말을 쓰지 않습니다.
    - 줄마다 되도록 공백 포함 60자 안쪽으로 씁니다.
    - 아이디어에 쓰인 언어로 씁니다.

    내용
    - 이 아이디어가 아니면 쓸 수 없는 말을 씁니다. "기획한다", "자료를 조사한다"처럼 어디에나 맞는 말은 쓰지 않습니다.
    - 혼자서, 큰돈 없이 시작할 수 있는 크기로 잡습니다.
    - 주제 키워드와 함께 승인된 다른 아이디어는 사용자가 어떤 사람이고 무엇을 만들 수 있는지 짐작하는 데만 씁니다. 다른 아이디어를 이 계획에 섞지 않습니다.
    """

    /// How many of the other approved ideas go along, as a hint of who is asking.
    static let keepOthers = 8

    static func user(for idea: Idea, in factory: IdeaFactory) -> String {
        var parts = ["주제 키워드: \(factory.keywords)", "공장 이름: \(factory.name)", "",
                     "계획을 세울 아이디어 (#\(idea.number)): \(idea.text)"]
        let others = factory.ideas.filter { $0.verdict == .approved && $0.id != idea.id }.suffix(keepOthers)
        if !others.isEmpty {
            parts.append("")
            parts.append("함께 승인된 다른 아이디어 (참고만):")
            parts.append(contentsOf: others.map { "- \($0.text)" })
        }
        parts.append("")
        parts.append("이 아이디어의 세 줄 계획을 써 주세요.")
        return parts.joined(separator: "\n")
    }

    // MARK: Tidying the answer

    static let longest = 120

    /// One line of a plan without what was asked not to be there: numbering, a bullet, a label, markdown.
    static func clean(_ raw: String) -> String {
        var line = raw.trimmingCharacters(in: .whitespaces)
        for _ in 0..<3 {
            let before = line
            line = line.replacingOccurrences(
                of: #"^(#{1,6}\s+|\(?\d+\s*[\.\):：](?!\d)\s*|[-•*·]\s+|(만들\s*것|방법|첫\s*걸음|첫째(\s*줄)?|둘째(\s*줄)?|셋째(\s*줄)?|step\s*\d+)\s*(—|–|-|:|：)\s*)"#,
                with: "", options: [.regularExpression, .caseInsensitive])
            line = line.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`*_“”‘’「」『』«» \t"))
            if line == before { break }
        }
        line = line.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        if line.hasSuffix("."), !line.hasSuffix("..") { line.removeLast() }
        if line.count > longest { line = String(line.prefix(longest - 1)) + "…" }
        return IdeaPrompt.key(line).isEmpty ? "" : line
    }

    /// The plan out of whatever came back: at most three lines, in order. Fewer when the answer had fewer.
    static func lines(from raw: String) -> [String] {
        var rows = raw.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        // A heading before the plan ("세 줄 계획:") is not one of its lines.
        if rows.count > 3 { rows.removeAll { $0.hasSuffix(":") || $0.hasSuffix("：") } }
        var lines = rows.map(clean).filter { !$0.isEmpty }
        if lines.count == 1, let only = rows.first {
            // Everything came as one paragraph: its sentences are the lines.
            let sentences = only.replacingOccurrences(of: #"(?<=[.!?。])\s+"#, with: "\n", options: .regularExpression)
                .split(separator: "\n").map { clean(String($0)) }.filter { !$0.isEmpty }
            if sentences.count >= 2 { lines = sentences }
        }
        return Array(lines.prefix(3))
    }

    /// A plan as text for the pasteboard: the idea, then its lines with their labels.
    static func text(for idea: Idea) -> String {
        guard let plan = idea.plan, !plan.isEmpty else { return idea.text }
        let labelled = plan.count == labels.count
        return ([idea.text] + plan.enumerated().map { labelled ? "\(labels[$0.offset]): \($0.element)" : "- \($0.element)" }).joined(separator: "\n")
    }
}
