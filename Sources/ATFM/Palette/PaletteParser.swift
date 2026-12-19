import Foundation

/// What a line typed into the palette asks for by itself: a countdown ("타이머 25분"), a sum ("12*3"), or a few
/// words for somewhere ("할 일 우유 사기"). Reading only — nothing here does anything.
enum PaletteParser {
    // MARK: A length of time

    private static let timerWords = ["타이머", "카운트다운", "countdown", "timer"]
    private static let fillerWords = ["맞춰 줘", "맞춰줘", "맞춰", "시작", "동안", "후", "뒤", "start", "set"]
    private static let unitSeconds: [(String, Double)] = [
        ("시간", 3600), ("hours", 3600), ("hour", 3600), ("hrs", 3600), ("hr", 3600), ("h", 3600),
        ("분", 60), ("minutes", 60), ("minute", 60), ("mins", 60), ("min", 60), ("m", 60),
        ("초", 1), ("seconds", 1), ("second", 1), ("secs", 1), ("sec", 1), ("s", 1),
    ]

    /// "타이머 25분", "25분", "1시간 30분", "1시간 반", "90초", "10m", "1h 30m", "timer 5" (minutes), "타이머 1:30".
    /// Without the word for a timer a unit is needed, so a bare number is never taken for one.
    static func duration(_ raw: String) -> TimeInterval? {
        var text = " " + raw.lowercased() + " "
        var asked = false
        for word in timerWords where text.contains(word) {
            text = text.replacingOccurrences(of: word, with: " ")
            asked = true
        }
        for word in fillerWords { text = text.replacingOccurrences(of: " " + word + " ", with: " ") }
        for word in ["시작", "동안"] { text = text.replacingOccurrences(of: word + " ", with: " ") }
        let characters = Array(text)
        var index = 0
        var total = 0.0
        var pieces = 0
        var lastUnit = 0.0
        var bare: Double?
        func skipSpaces() { while index < characters.count, characters[index] == " " { index += 1 } }
        skipSpaces()
        while index < characters.count {
            if characters[index] == "반", lastUnit >= 60 {                 // "1시간 반", "2분 반"
                total += lastUnit / 2
                lastUnit = 0
                index += 1
                skipSpaces()
                continue
            }
            guard characters[index].isASCII, characters[index].isNumber || characters[index] == "." else { return nil }
            var number = ""
            while index < characters.count, characters[index].isASCII, characters[index].isNumber || characters[index] == "." || characters[index] == ":" {
                number.append(characters[index])
                index += 1
            }
            if number.contains(":") {                                       // 1:30 → a minute and a half, 1:30:00 → an hour and a half
                guard asked, pieces == 0 else { return nil }
                let parts = number.split(separator: ":", omittingEmptySubsequences: false).map { Double($0) }
                guard parts.count == 2 || parts.count == 3, !parts.contains(nil) else { return nil }
                for part in parts { total = total * 60 + (part ?? 0) }
                pieces += 1
                lastUnit = 0
                skipSpaces()
                continue
            }
            guard let value = Double(number), bare == nil else { return nil }
            skipSpaces()
            var unit: Double?
            for (name, seconds) in unitSeconds {
                let letters = Array(name)
                guard index + letters.count <= characters.count, Array(characters[index..<(index + letters.count)]) == letters else { continue }
                let after = index + letters.count
                // A unit ends where it ends: "m" is not the start of "mb".
                if after < characters.count, characters[after].isLetter, characters[after] != "반", name.unicodeScalars.allSatisfy(\.isASCII) { continue }
                unit = seconds
                index = after
                break
            }
            if let unit {
                total += value * unit
                lastUnit = unit
            } else {
                bare = value
                lastUnit = 0
            }
            pieces += 1
            skipSpaces()
        }
        if let bare {
            guard asked, pieces == 1 else { return nil }
            total = bare * 60
        }
        guard pieces > 0, total >= 1, total <= 99 * 3600 else { return nil }
        return total.rounded()
    }

    /// "25분", "1시간 30분", "1분 30초".
    static func words(for seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        let hours = total / 3600, minutes = (total % 3600) / 60, rest = total % 60
        var parts: [String] = []
        if hours > 0 { parts.append("\(hours)시간") }
        if minutes > 0 { parts.append("\(minutes)분") }
        if rest > 0 || parts.isEmpty { parts.append("\(rest)초") }
        return parts.joined(separator: " ")
    }

    // MARK: A sum

    private static let operators = Set("+-*/^%×÷−!()√")

    /// "12*3" → ("12*3", "36"). A lone number, a date, a phone number and a word are not sums; "= …" always is.
    static func calculation(_ raw: String, degrees: Bool = true) -> (expression: String, result: String)? {
        var text = raw.trimmingCharacters(in: .whitespaces)
        let forced = text.hasPrefix("=")
        if forced { text = String(text.dropFirst()).trimmingCharacters(in: .whitespaces) }
        guard !text.isEmpty, text.count <= 120 else { return nil }
        if !forced {
            guard text.count >= 2, text.contains(where: { $0.isASCII && $0.isNumber }) else { return nil }
            guard text.contains(where: { operators.contains($0) || ($0.isASCII && $0.isLetter) }) else { return nil }
            // 2026-12-19, 010-1234-5678: numbers joined by dashes are far more often a date or a number to call.
            if text.allSatisfy({ ($0.isASCII && $0.isNumber) || $0 == "-" }), text.filter({ $0 == "-" }).count >= 2 { return nil }
        }
        var engine = CalcEngine(degrees: degrees)
        guard let value = try? engine.evaluate(text) else { return nil }
        let result = CalcEngine.format(value)
        guard forced || result != text else { return nil }
        return (text, result)
    }

    // MARK: Words for somewhere

    enum Errand: Equatable {
        case todo(String, someday: Bool)
        case note(String)
        case tell(String)
        case lookUp(String)
        case translate(String)
        case ask(String)
    }

    private static let errands: [(prefixes: [String], make: (String) -> Errand)] = [
        (["할 일", "할일", "todo", "투두", "체크", "+"], { .todo($0, someday: false) }),
        (["언젠가", "someday"], { .todo($0, someday: true) }),
        (["메모", "노트", "note"], { .note($0) }),
        (["기억해", "기억", "알려", "remember"], { .tell($0) }),
        (["사전", "뜻", "define", "dict"], { .lookUp($0) }),
        (["번역", "translate"], { .translate($0) }),
        (["질문", "ai", "ask", "gemini", "제미나이"], { .ask($0) }),
    ]

    /// "할 일 우유 사기" → .todo("우유 사기"). The word alone, with nothing after it, is not an errand yet.
    static func errand(_ raw: String) -> Errand? {
        let text = raw.trimmingCharacters(in: .whitespaces)
        let lowered = text.lowercased()
        for (prefixes, make) in errands {
            for prefix in prefixes where lowered.hasPrefix(prefix + " ") {
                let rest = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                if !rest.isEmpty { return make(rest) }
            }
        }
        return nil
    }
}
