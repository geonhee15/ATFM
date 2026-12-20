import Foundation

/// Something done again and again at a pace, by the Mac itself: "2초마다 다음 쇼츠로 넘겨 줘".
///
/// The model is asked once — what to do in a round, and how often — and from then on no model is: every round
/// is carried out here, on time, for as long as it is wanted. A model that tries to keep such a pace itself
/// cannot: each of its rounds is a request, and what it sends in one answer runs as fast as it arrives.
///
/// What ends it is what ends any work of the hands (the user's own touch, a window that was covered or closed,
/// a password field), "멈춰", a number of rounds, or half an hour. Its pace is changed by a word, without a
/// model: "더 빨리", "3초로", "잠깐", "계속".
struct LiveRoutine {
    /// One step of a round, in the computer tool's own words.
    struct Step {
        var name: String
        var input: [String: Any]

        /// "key Down", "scroll down 3", "left_click", "wait 1초": for the model and the notes.
        var words: String {
            switch name {
            case "key": return "key \(input["text"] as? String ?? "")"
            case "scroll": return "scroll \(input["scroll_direction"] as? String ?? "down") \((input["scroll_amount"] as? NSNumber)?.intValue ?? 3)"
            case "wait": return "wait \(LiveRoutine.number((input["duration"] as? NSNumber)?.doubleValue ?? 1))초"
            default: return name
            }
        }
    }

    var label: String
    var steps: [Step]
    /// Seconds from the start of one round to the start of the next.
    var every: Double
    /// How many rounds; nil until it is stopped.
    var times: Int?

    static let fastest = 0.3, slowest = 600.0
    /// It does not go on for ever on its own.
    static let longest: TimeInterval = 30 * 60
    /// What a round may consist of. Typing is not repeated (the same words again and again are a flood), and
    /// neither is anything held or dragged.
    static let allowed: Set<String> = ["key", "scroll", "left_click", "wait"]

    /// "2초마다", "0.5초마다", "1분마다".
    static func cadence(_ seconds: Double) -> String {
        if seconds >= 60, seconds.truncatingRemainder(dividingBy: 60) == 0 { return "\(Int(seconds / 60))분마다" }
        return "\(number(seconds))초마다"
    }

    static func number(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
    }

    var cadence: String { Self.cadence(every) }

    /// Reads the model's `repeat` call; where it cannot be run, why not (for the model).
    @MainActor
    static func read(_ input: [String: Any]) -> (routine: LiveRoutine?, why: String?) {
        guard let list = input["actions"] as? [[String: Any]], !list.isEmpty else { return (nil, "actions가 비어 있음: 한 번에 할 동작을 1개에서 4개까지 넣을 것") }
        guard list.count <= 4 else { return (nil, "한 번에 할 동작은 4개까지임") }
        var steps: [Step] = []
        for item in list {
            guard let name = item["action"] as? String, allowed.contains(name) else {
                return (nil, "되풀이할 수 있는 동작은 key · scroll · left_click · wait뿐임 (글자 입력, 끌기, 다른 버튼은 되풀이하지 않음)")
            }
            var fields = item
            fields["action"] = nil
            switch name {
            case "key":
                guard let text = fields["text"] as? String, (try? AssistantHands.combination(text)) != nil else { return (nil, "key에는 누를 키가 text로 있어야 함 (예: Down, space, super+r)") }
            case "scroll":
                guard ["up", "down", "left", "right"].contains(fields["scroll_direction"] as? String ?? "") else { return (nil, "scroll에는 scroll_direction(up · down · left · right)이 있어야 함") }
            case "left_click":
                guard let at = fields["coordinate"] as? [Any], at.count == 2 else { return (nil, "left_click에는 coordinate([x, y])가 있어야 함") }
            default:
                break
            }
            steps.append(Step(name: name, input: fields))
        }
        guard steps.contains(where: { $0.name != "wait" }) else { return (nil, "기다리기만 하는 되풀이는 없음: 누르거나 넘기는 동작이 하나는 있어야 함") }
        guard let every = (input["every"] as? NSNumber)?.doubleValue, every > 0 else { return (nil, "every(몇 초마다)가 있어야 함") }
        let times = (input["times"] as? NSNumber)?.intValue
        if let times, times < 1 { return (nil, "times는 1 이상이거나 생략(멈추라고 할 때까지)") }
        // The pace is shown next to the label, and changes: a label that names one itself would go stale.
        var label = (input["label"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let own = label.range(of: #"^[0-9]+(\.[0-9]+)?\s*(초|분)\s*(마다|에\s*한\s*번씩?|간격으로|간격)?\s*"#, options: .regularExpression) { label.removeSubrange(own) }
        label = String(label.prefix(40))
        return (LiveRoutine(label: label, steps: steps, every: min(slowest, max(fastest, every)), times: times.map { min($0, 10_000) }), nil)
    }

    /// The line the bar shows for it: "2초마다 다음 쇼츠 · 7번".
    func line(rounds: Int, paused: Bool) -> String {
        let what = label.isEmpty ? "\(cadence) 되풀이" : "\(cadence) \(label)"
        return what + (rounds > 0 ? " · \(rounds)번" : "") + (paused ? " · 잠깐 멈춤" : "")
    }

    // MARK: Words that change it, understood on the Mac itself

    enum Change: Equatable {
        case faster, slower
        case every(Double)
        case pause, resume
    }

    private static let fasters: Set<String> = ["더빨리", "빨리", "더빠르게", "빠르게", "좀더빨리", "속도올려", "속도높여", "faster", "speedup"]
    private static let slowers: Set<String> = ["더천천히", "천천히", "더느리게", "느리게", "좀더천천히", "속도줄여", "속도낮춰", "slower", "slowdown"]
    private static let pauses: Set<String> = ["잠깐", "잠깐만", "잠시만", "잠깐멈춰", "잠시멈춰", "잠깐서", "잠깐기다려", "일시정지", "pause", "holdon", "wait"]
    private static let resumes: Set<String> = ["계속", "계속해", "계속가", "다시", "다시해", "다시가", "이어서", "이어서해", "다시시작", "resume", "continue", "goon"]
    /// What may stand around "3초" without making it anything other than a new pace.
    private static let around = ["간격으로", "에한번씩", "에한번", "한번씩", "마다로", "간격", "마다", "으로", "바꿔", "해줘", "주세요", "줄래", "내려", "넘겨", "씩", "로", "에", "해", "줘", "더", "좀", "every", "seconds", "second"]
    private static let numerals: [String: Double] = ["반": 0.5, "일": 1, "이": 2, "삼": 3, "사": 4, "오": 5, "육": 6, "칠": 7, "팔": 8, "구": 9, "십": 10, "한": 1, "두": 2, "세": 3, "네": 4]

    /// What these words ask of a routine that is running, when they are nothing but that.
    static func change(_ text: String) -> Change? {
        guard text.count <= 30 else { return nil }
        let bare = LiveReflex.bare(text)
        if fasters.contains(bare) { return .faster }
        if slowers.contains(bare) { return .slower }
        if pauses.contains(bare) { return .pause }
        if resumes.contains(bare) { return .resume }
        return pace(text).map { .every($0) }
    }

    /// "3초로", "2초마다", "1.5초 간격으로 해 줘", "오 초": the seconds, when the rest says nothing else.
    static func pace(_ text: String) -> Double? {
        var rest = text.lowercased().filter { !$0.isWhitespace && !"!?,~".contains($0) }
        for name in ["클로드야", "클로드", "끌로드", "claude"] where rest.hasPrefix(name) { rest.removeFirst(name.count) }
        while rest.hasSuffix(".") { rest.removeLast() }
        guard let mark = rest.firstIndex(of: "초") else { return nil }
        let before = rest[rest.startIndex..<mark]
        // The number right before "초": digits (with a point), or one of the small numerals.
        var digits = ""
        var start = before.endIndex
        while start > before.startIndex {
            let previous = before.index(before: start)
            guard before[previous].isNumber && before[previous].isASCII || before[previous] == "." else { break }
            digits.insert(before[previous], at: digits.startIndex)
            start = previous
        }
        var seconds = Double(digits)
        if seconds == nil, let last = before.last, let value = numerals[String(last)] {
            seconds = value
            start = before.index(before: before.endIndex)
        }
        guard let seconds, seconds > 0, seconds <= slowest else { return nil }
        // Whatever else was said is only what goes with a pace.
        var others = String(before[before.startIndex..<start]) + String(rest[rest.index(after: mark)...])
        var changed = true
        while changed, !others.isEmpty {
            changed = false
            for word in around where others.hasPrefix(word) {
                others.removeFirst(word.count)
                changed = true
                break
            }
        }
        return others.isEmpty ? max(fastest, seconds) : nil
    }

    /// The pace after "더 빨리" / "더 천천히": half, or twice.
    func paced(_ change: Change) -> Double {
        switch change {
        case .faster: return max(Self.fastest, (every / 2 * 10).rounded() / 10)
        case .slower: return min(Self.slowest, every * 2)
        case .every(let seconds): return min(Self.slowest, max(Self.fastest, seconds))
        case .pause, .resume: return every
        }
    }
}
