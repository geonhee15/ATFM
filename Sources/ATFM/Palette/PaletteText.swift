import Foundation

/// Text the way it is typed. A Hangul syllable becomes the keys that make it (클 → ㅋㅡㄹ), so a word is found
/// while its last syllable is still being put together — "ㅋ", "크", "클", "클ㄹ", "클리" and "클립" all lead to
/// 클립보드 — and a run of first consonants alone finds it too (ㅋㄹㅂㄷ).
struct PaletteKey {
    /// The keys, in order. Runs of blank space are one space.
    let units: [UInt32]
    /// For each key: 0 inside a letter, 1 where a letter starts, 2 where a word starts.
    let marks: [UInt8]
    /// One key per letter and no spaces: a syllable's first consonant, anything else as it is.
    let initials: [UInt32]
    /// For each of those: 2 where a word starts, 1 otherwise.
    let initialMarks: [UInt8]

    private static let leads: [UInt32] = "ㄱㄲㄴㄷㄸㄹㅁㅂㅃㅅㅆㅇㅈㅉㅊㅋㅌㅍㅎ".unicodeScalars.map(\.value)
    private static let vowels: [[UInt32]] = ["ㅏ", "ㅐ", "ㅑ", "ㅒ", "ㅓ", "ㅔ", "ㅕ", "ㅖ", "ㅗ", "ㅗㅏ", "ㅗㅐ", "ㅗㅣ", "ㅛ", "ㅜ", "ㅜㅓ", "ㅜㅔ", "ㅜㅣ", "ㅠ", "ㅡ", "ㅡㅣ", "ㅣ"]
        .map { $0.unicodeScalars.map(\.value) }
    private static let tails: [[UInt32]] = ["", "ㄱ", "ㄲ", "ㄱㅅ", "ㄴ", "ㄴㅈ", "ㄴㅎ", "ㄷ", "ㄹ", "ㄹㄱ", "ㄹㅁ", "ㄹㅂ", "ㄹㅅ", "ㄹㅌ", "ㄹㅍ", "ㄹㅎ", "ㅁ", "ㅂ", "ㅂㅅ", "ㅅ", "ㅆ", "ㅇ", "ㅈ", "ㅊ", "ㅋ", "ㅌ", "ㅍ", "ㅎ"]
        .map { $0.unicodeScalars.map(\.value) }
    /// Keys that arrive as one letter but are typed as two.
    private static let doubles: [UInt32: [UInt32]] = {
        let pairs: [(String, String)] = [("ㄳ", "ㄱㅅ"), ("ㄵ", "ㄴㅈ"), ("ㄶ", "ㄴㅎ"), ("ㄺ", "ㄹㄱ"), ("ㄻ", "ㄹㅁ"), ("ㄼ", "ㄹㅂ"), ("ㄽ", "ㄹㅅ"), ("ㄾ", "ㄹㅌ"), ("ㄿ", "ㄹㅍ"), ("ㅀ", "ㄹㅎ"), ("ㅄ", "ㅂㅅ"),
                                         ("ㅘ", "ㅗㅏ"), ("ㅙ", "ㅗㅐ"), ("ㅚ", "ㅗㅣ"), ("ㅝ", "ㅜㅓ"), ("ㅞ", "ㅜㅔ"), ("ㅟ", "ㅜㅣ"), ("ㅢ", "ㅡㅣ")]
        var map: [UInt32: [UInt32]] = [:]
        for (one, two) in pairs { map[one.unicodeScalars.first!.value] = two.unicodeScalars.map(\.value) }
        return map
    }()
    /// What ends a word besides blank space.
    private static let breaks: Set<UInt32> = Set("·-_/.,:;()[]{}<>\"'|+=~!?@#&".unicodeScalars.map(\.value))

    init(_ text: String, limit: Int = 400) {
        var units: [UInt32] = [], marks: [UInt8] = [], initials: [UInt32] = [], initialMarks: [UInt8] = []
        units.reserveCapacity(min(text.utf16.count, limit) * 2)
        var atWord = true
        var taken = 0
        for scalar in text.lowercased().unicodeScalars {
            if taken >= limit { break }
            taken += 1
            let value = scalar.value
            if scalar.properties.isWhitespace {
                if units.last != 0x20, !units.isEmpty { units.append(0x20); marks.append(0) }
                atWord = true
                continue
            }
            let mark: UInt8 = atWord ? 2 : 1
            if value >= 0xAC00, value <= 0xD7A3 {
                let index = Int(value - 0xAC00)
                let lead = Self.leads[index / 588]
                units.append(lead); marks.append(mark)
                for key in Self.vowels[(index % 588) / 28] { units.append(key); marks.append(0) }
                for key in Self.tails[index % 28] { units.append(key); marks.append(0) }
                initials.append(lead); initialMarks.append(mark)
            } else if let two = Self.doubles[value] {
                units.append(two[0]); marks.append(mark)
                units.append(two[1]); marks.append(0)
                initials.append(two[0]); initialMarks.append(mark)
                initials.append(two[1]); initialMarks.append(1)
            } else {
                units.append(value); marks.append(mark)
                initials.append(value); initialMarks.append(mark)
            }
            atWord = Self.breaks.contains(value)
        }
        if units.last == 0x20 { units.removeLast(); marks.removeLast() }
        self.units = units
        self.marks = marks
        self.initials = initials
        self.initialMarks = initialMarks
    }

    var isEmpty: Bool { units.isEmpty }

    /// Two or more consonants typed on their own (ㅋㄹㅂㄷ) and nothing else: asked for by first consonants.
    /// A whole syllable has a vowel in it, so 다크 is not ㄷㅋ.
    var isInitialsOnly: Bool {
        initials.count >= 2 && units.allSatisfy { $0 == 0x20 || ($0 >= 0x3131 && $0 <= 0x314E) }
    }

    /// Plain letters and digits only: a looser search is worth trying.
    var isPlain: Bool {
        units.count >= 3 && units.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) }
    }

    /// The words of it, each on its own.
    var words: [ArraySlice<UInt32>] {
        units.split(separator: 0x20, omittingEmptySubsequences: true)
    }
}

/// What was typed, taken apart once.
struct PaletteQuery {
    let text: String
    let key: PaletteKey
    let words: [ArraySlice<UInt32>]

    init(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        self.text = trimmed
        key = PaletteKey(trimmed, limit: 120)
        words = key.words
    }

    var isEmpty: Bool { key.isEmpty }
}

enum PaletteMatch {
    /// How well `needle` sits in `hay`: 0 when it is not there, 120 when it is all of it, about 100 at its start,
    /// about 80 at the start of a word, 55 at the start of any other letter. It never starts inside a letter, so
    /// "ㅂ" does not find the ㅂ under 립.
    static func place<Needle: RandomAccessCollection>(_ needle: Needle, in hay: [UInt32], marks: [UInt8]) -> Int where Needle.Element == UInt32, Needle.Index == Int {
        let count = needle.count
        guard count > 0, count <= hay.count else { return 0 }
        let start = needle.startIndex
        let first = needle[start]
        var best = 0
        var index = 0
        let last = hay.count - count
        while index <= last {
            if marks[index] != 0, hay[index] == first {
                var matched = 1
                while matched < count, hay[index + matched] == needle[start + matched] { matched += 1 }
                if matched == count {
                    let rest = hay.count - count
                    let found: Int
                    // A longer name is a little further from what was typed, but only a little: two names that
                    // start the same and differ by a letter or two stay level, and the order they are listed in decides.
                    if index == 0 { found = rest == 0 ? 120 : 100 - min(15, rest / 6) }
                    else if marks[index] == 2 { found = 80 - min(10, rest / 6) }
                    else { found = 55 }
                    if found > best { best = found }
                    if index == 0 { break }
                }
            }
            index += 1
        }
        return best
    }

    /// The same, in a text.
    static func place(_ query: PaletteKey, in text: PaletteKey) -> Int {
        place(query.units, in: text.units, marks: text.marks)
    }

    /// By first consonants: ㅋㄹㅂㄷ in 클립보드.
    static func initials(_ query: PaletteKey, in text: PaletteKey) -> Int {
        guard query.isInitialsOnly else { return 0 }
        return place(query.initials, in: text.initials, marks: text.initialMarks) * 3 / 4
    }

    /// The letters in order with others between them, starting at a word: "clp" in clipboard. Plain letters only.
    static func loose(_ query: PaletteKey, in text: PaletteKey) -> Int {
        guard query.isPlain else { return 0 }
        let needle = query.units, hay = text.units
        var index = 0
        while index < hay.count {
            if text.marks[index] == 2, hay[index] == needle[0] {
                var at = index + 1, matched = 1
                while at < hay.count, matched < needle.count, at - index < needle.count * 3 {
                    if hay[at] == needle[matched] { matched += 1 }
                    at += 1
                }
                if matched == needle.count { return 30 }
            }
            index += 1
        }
        return 0
    }

    /// What a hit on another name is worth beside the same hit on the name itself.
    private static let other = 60

    /// A name and its other names against what was typed: as one phrase first, then word by word, then by first
    /// consonants, then loosely. The name itself counts for more than its other names, so 색상 finds
    /// 화면 색상 추출 before the tab that only has the word among its other names.
    static func score(_ query: PaletteQuery, title: PaletteKey, keywords: [PaletteKey], loosely: Bool = true) -> Int {
        guard !query.isEmpty else { return 0 }
        var best = place(query.key, in: title)
        for keyword in keywords { best = max(best, place(query.key, in: keyword) * other / 100) }
        if best > 0 { return best }
        if query.words.count > 1 {
            var sum = 0
            var all = true
            for word in query.words {
                var found = place(word, in: title.units, marks: title.marks)
                for keyword in keywords { found = max(found, place(word, in: keyword.units, marks: keyword.marks) * other / 100) }
                if found == 0 { all = false; break }
                sum += found
            }
            if all { return max(1, sum / query.words.count * 8 / 10) }
        }
        best = initials(query.key, in: title)
        for keyword in keywords { best = max(best, initials(query.key, in: keyword) * 8 / 10) }
        if best > 0 { return best }
        guard loosely else { return 0 }
        best = loose(query.key, in: title)
        for keyword in keywords { best = max(best, loose(query.key, in: keyword) * 8 / 10) }
        return best
    }

    /// Something kept — a copied text, a note, a thing to do: the phrase, or every word of it somewhere.
    /// How long the text is does not count: 100 at its start, 80 at the start of a word, 55 at any other letter.
    static func score(_ query: PaletteQuery, content: PaletteKey) -> Int {
        guard !query.isEmpty else { return 0 }
        func flat(_ found: Int) -> Int { found >= 85 ? 100 : found >= 70 ? 80 : found }
        let whole = flat(place(query.key, in: content))
        if whole > 0 || query.words.count < 2 { return whole }
        var sum = 0
        for word in query.words {
            let found = flat(place(word, in: content.units, marks: content.marks))
            if found == 0 { return 0 }
            sum += found
        }
        return max(1, sum / query.words.count * 7 / 10)
    }
}
