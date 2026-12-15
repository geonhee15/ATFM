import Foundation

/// Something with a time on today's school timeline: a school-calendar event or an ATFM entry.
struct SchoolBlock: Equatable {
    enum Kind: Equatable { case lesson, lunch, breakTime }

    /// The name the menu bar uses ("I&S").
    var title: String
    /// The name as the calendar has it ("Individuals and Societies 8 Block 2 - MS").
    var source: String
    var start: Date
    /// nil = only a start time (an ATFM entry without an end): announced beforehand, never "in progress".
    var end: Date?
    var kind: Kind
    /// The room, when the calendar gives a short one ("B204").
    var place: String?
    /// From the school calendar rather than one of the user's own ATFM entries ("학원 17:00"): only these are lessons to keep quiet in.
    var fromSchoolCalendar: Bool

    init(title: String, start: Date, end: Date?, kind: Kind? = nil, place: String? = nil, source: String? = nil, fromSchoolCalendar: Bool = true) {
        self.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.source = (source ?? title).trimmingCharacters(in: .whitespacesAndNewlines)
        self.start = start
        self.end = end
        self.kind = kind ?? Self.kind(forTitle: source ?? title)
        self.place = place
        self.fromSchoolCalendar = fromSchoolCalendar
    }

    /// A made-up block-schedule day, named the way a school calendar names lessons (snapshots and probes).
    static func sampleDay(_ day: Date, calendar: Calendar = .current, name: (String) -> String = SchoolNames.short) -> [SchoolBlock] {
        let rows: [(String, Int, Int, String)] = [
            ("Individuals and Societies 8 Block 2 - MS", 8 * 60 + 30, 9 * 60 + 35, "B204"),
            ("Science 8 Block 4 - MS", 10 * 60, 11 * 60 + 10, "B310"),
            ("English Language & Literature 8 Block 1 - MS", 12 * 60, 13 * 60 + 10, "B118"),
            ("Physical & Health Education 8 Block 3 - MS", 13 * 60 + 30, 14 * 60 + 40, "GYM"),
            ("Grade 8 Study Hall Community Time", 14 * 60 + 45, 15 * 60 + 35, "B207"),
        ]
        let dayStart = calendar.startOfDay(for: day)
        return rows.compactMap { row in
            guard let start = calendar.date(bySettingHour: row.1 / 60, minute: row.1 % 60, second: 0, of: dayStart),
                  let end = calendar.date(bySettingHour: row.2 / 60, minute: row.2 % 60, second: 0, of: dayStart) else { return nil }
            return SchoolBlock(title: name(row.0), start: start, end: end, place: row.3, source: row.0)
        }
    }

    /// Lunch and breaks are recognised by name; everything else counts as a lesson (class, club, meeting…).
    static func kind(forTitle title: String) -> Kind {
        let text = title.lowercased()
        if ["점심", "급식", "lunch"].contains(where: text.contains) { return .lunch }
        if ["쉬는", "휴식", "break", "recess"].contains(where: text.contains) { return .breakTime }
        return .lesson
    }
}

struct SchoolDayConfig: Equatable {
    enum Language: String, CaseIterable, Identifiable {
        case korean, english
        var id: String { rawValue }
        var title: String { self == .korean ? "한국어" : "English" }
    }

    /// How often the menu bar speaks up. The last five minutes before something changes always get extra turns.
    enum Frequency: String, CaseIterable, Identifiable {
        case often, normal, rarely
        var id: String { rawValue }
        var title: String {
            switch self {
            case .often: return "자주"
            case .normal: return "보통"
            case .rarely: return "가끔"
            }
        }
        /// Minutes between turns while nothing is about to change.
        var baseMinutes: Int {
            switch self {
            case .often: return 1
            case .normal: return 5
            case .rarely: return 10
            }
        }
        /// Minutes before a change that get a turn of their own (0 = the moment itself).
        var urgentOffsets: [Int] {
            switch self {
            case .often: return [5, 4, 3, 2, 1, 0]
            case .normal: return [5, 3, 1, 0]
            case .rarely: return [5, 0]
            }
        }
        /// One step quieter (Low Power Mode).
        var calmer: Frequency { self == .often ? .normal : .rarely }
    }

    /// Minutes from midnight.
    var schoolStart = 8 * 60
    var schoolEnd = 15 * 60 + 35
    /// The menu bar stays quiet after this, whatever is on the calendar.
    var windowEnd = 18 * 60
    var language: Language = .korean
    var frequency: Frequency = .normal
}

/// One thing the menu bar can say, and the picture that goes in front of it.
struct SchoolLine: Equatable {
    var text: String
    var icon: TickerIcon
}

/// One school day cut into stretches that do not overlap — lessons, the breaks and lunch between them,
/// the wait before the first one and after the last — plus what the menu bar says at any moment and
/// when it should say something next. Plain values only: no clock, no AppKit, so it can be probed.
struct SchoolTimeline {
    struct Segment: Equatable {
        enum Kind: Equatable {
            case lesson, lunch, breakTime
            /// A gap too long to be a break and not at lunch time.
            case free
            /// From the start of the day's window to the first block.
            case beforeSchool
            /// After the last block, until school is out.
            case tail
            /// The whole school day when nothing is known about it.
            case plain
        }
        var kind: Kind
        var title: String
        var start: Date
        var end: Date
        /// A real block (a calendar event) rather than a gap worked out from the blocks around it.
        var isBlock: Bool
        var place: String? = nil
        /// A block the school calendar holds (not one of the user's own entries).
        var fromSchoolCalendar = true
    }

    let segments: [Segment]
    /// Start-only events: counted down to, never "in progress".
    let points: [SchoolBlock]
    let windowStart: Date
    let windowEnd: Date
    let schoolEnd: Date
    let config: SchoolDayConfig

    // MARK: Building the day

    init(day: Date, blocks: [SchoolBlock], config: SchoolDayConfig, isSchoolDay: Bool = true, calendar: Calendar = .current) {
        let dayStart = calendar.startOfDay(for: day)
        func at(_ minutes: Int) -> Date {
            calendar.date(bySettingHour: max(0, min(23, minutes / 60)), minute: max(0, min(59, minutes % 60)), second: 0, of: dayStart)
                ?? dayStart.addingTimeInterval(TimeInterval(minutes * 60))
        }
        self.config = config
        let windowStart = at(config.schoolStart)
        let schoolEnd = max(at(config.schoolEnd), windowStart)
        let windowEnd = max(at(config.windowEnd), schoolEnd)
        self.windowStart = windowStart
        self.schoolEnd = schoolEnd
        self.windowEnd = windowEnd
        guard isSchoolDay else { segments = []; points = []; return }

        // 1. Keep what touches the window. A block needs a real length; anything else is a point in time.
        var ranged: [SchoolBlock] = []
        var marks: [SchoolBlock] = []
        var seen = Set<String>()
        func key(_ block: SchoolBlock) -> String { "\(block.title.lowercased())@\(Int(block.start.timeIntervalSince1970 / 60))" }
        let sorted = blocks.filter { !$0.title.isEmpty }.sorted { ($0.end == nil ? 1 : 0, $0.start) < ($1.end == nil ? 1 : 0, $1.start) }
        let schoolKeys = Set(blocks.filter(\.fromSchoolCalendar).map(key))
        for var block in sorted {
            // The same lesson can come from two places (two calendars, or a calendar and an ATFM entry): once is enough,
            // and it stays a school lesson whichever copy is kept.
            guard seen.insert(key(block)).inserted else { continue }
            block.fromSchoolCalendar = schoolKeys.contains(key(block))
            if let end = block.end, end.timeIntervalSince(block.start) >= 60 {
                guard end > windowStart, block.start < windowEnd, end.timeIntervalSince(block.start) <= 6 * 3600 else { continue }
                ranged.append(block)
            } else {
                guard block.start >= windowStart, block.start < windowEnd else { continue }
                marks.append(block)
            }
        }
        points = marks.sorted { $0.start < $1.start }

        // 2. Flatten overlaps: between two neighbouring boundaries the block that started last wins
        //    (a club meeting inside a long study period takes over, then the period resumes).
        let bounds = Set(ranged.flatMap { [$0.start, $0.end ?? $0.start] }).sorted()
        var pieces: [(block: Int, start: Date, end: Date)] = []
        for (from, to) in zip(bounds, bounds.dropFirst()) {
            let active = ranged.indices.filter { ranged[$0].start <= from && (ranged[$0].end ?? from) > from }
            func length(_ index: Int) -> TimeInterval { (ranged[index].end ?? ranged[index].start).timeIntervalSince(ranged[index].start) }
            guard let winner = active.max(by: { (ranged[$0].start, -length($0)) < (ranged[$1].start, -length($1)) }) else { continue }
            if let last = pieces.last, last.block == winner, last.end == from {
                pieces[pieces.count - 1].end = to
            } else {
                pieces.append((winner, from, to))
            }
        }

        // 3. Blocks, with the gaps between them. Under two minutes is no gap at all (back-to-back lessons).
        func gapKind(_ start: Date, _ end: Date) -> Segment.Kind { end.timeIntervalSince(start) > 30 * 60 ? .free : .breakTime }
        var out: [Segment] = []
        for piece in pieces {
            let block = ranged[piece.block]
            let kind: Segment.Kind = block.kind == .lunch ? .lunch : block.kind == .breakTime ? .breakTime : .lesson
            if let last = out.last {
                if piece.start.timeIntervalSince(last.end) < 120 {
                    out[out.count - 1].end = piece.start
                } else {
                    out.append(Segment(kind: gapKind(last.end, piece.start), title: "", start: last.end, end: piece.start, isBlock: false))
                }
            }
            out.append(Segment(kind: kind, title: block.title, start: piece.start, end: piece.end, isBlock: true, place: block.place,
                               fromSchoolCalendar: block.fromSchoolCalendar))
        }

        // 4. Lunch: unless a block says so itself, the gap of half an hour or more that sits best around noon.
        if !out.contains(where: { $0.isBlock && $0.kind == .lunch }) {
            let noonFrom = at(11 * 60 + 30), noonTo = at(13 * 60 + 30)
            var best: (index: Int, overlap: TimeInterval)?
            for (index, segment) in out.enumerated() where !segment.isBlock && segment.end.timeIntervalSince(segment.start) >= 30 * 60 {
                let overlap = min(segment.end, noonTo).timeIntervalSince(max(segment.start, noonFrom))
                if overlap >= 20 * 60, overlap > (best?.overlap ?? 0) { best = (index, overlap) }
            }
            if let best { out[best.index].kind = .lunch }
        }

        // 5. The edges of the day.
        let knowsSchoolHours = out.contains { $0.isBlock && $0.start < schoolEnd && $0.end > windowStart }
        if knowsSchoolHours {
            if let first = out.first, first.start.timeIntervalSince(windowStart) >= 60 {
                out.insert(Segment(kind: .beforeSchool, title: "", start: windowStart, end: first.start, isBlock: false), at: 0)
            }
            if let last = out.last, schoolEnd.timeIntervalSince(last.end) >= 120 {
                out.append(Segment(kind: .tail, title: "", start: last.end, end: schoolEnd, isBlock: false))
            }
        } else if schoolEnd > windowStart {
            // Nothing is known about the school day itself: one plain stretch until school is out,
            // then whatever comes afterwards (a club at four).
            var lead = [Segment(kind: .plain, title: "", start: windowStart, end: schoolEnd, isBlock: false)]
            if let first = out.first {
                if first.start.timeIntervalSince(schoolEnd) >= 120 {
                    lead.append(Segment(kind: gapKind(schoolEnd, first.start), title: "", start: schoolEnd, end: first.start, isBlock: false))
                } else {
                    lead[0].end = first.start
                }
            }
            out = lead + out
        }
        segments = out
    }

    // MARK: What to say

    func index(at now: Date) -> Int? { segments.firstIndex { $0.start <= now && now < $0.end } }

    /// The lines that fit this moment, most useful first — each with the picture that goes in front of it — and
    /// a key that changes when the situation does (another stretch of the day, or its last minutes) so the
    /// rotation can start over.
    ///
    /// The pictures follow one rule: time left in what is going on is a clock; something coming up is the picture
    /// of that thing (book = lesson, cup = break, fork and knife = lunch, school = going home); something that
    /// begins this minute rings the bell.
    func messages(at now: Date) -> (phase: String, lines: [SchoolLine]) {
        guard now >= windowStart, now < windowEnd else { return ("", []) }
        let words = Wording(language: config.language)
        var phase = ""
        var lines: [SchoolLine] = []
        func say(_ text: String, _ icon: TickerIcon) { lines.append(SchoolLine(text: text, icon: icon)) }
        // Whole minutes left, with a second of slack so a timer that fires a hair late still says "5분".
        func minutes(to date: Date) -> Int { max(1, Int(((date.timeIntervalSince(now) - 1) / 60).rounded(.up))) }

        if let index = index(at: now) {
            let segment = segments[index]
            let remaining = minutes(to: segment.end)
            let total = Int((segment.end.timeIntervalSince(segment.start) / 60).rounded())
            let justBegan = now.timeIntervalSince(segment.start) < 50 && total >= 5
            let after = following(index)
            /// "수학 후 점심": what the stretch after the next lesson is.
            func afterNextLesson() {
                guard index + 1 < segments.count, segments[index + 1].kind == .lesson else { return }
                let then = following(index + 1)
                say(words.then(shortName(segments[index + 1].title, words), short(then, words)), icon(then))
            }
            /// "5분 후 Science · B310" — the room joins in for the last five minutes, when it is time to walk there.
            func countdown() {
                if after == .dismissal { return say(words.dismissal(in: remaining), .school) }
                var line = words.upcoming(short(after, words), in: remaining)
                if remaining <= 5, case .lesson(_, let room?) = after { line += " · " + room }
                say(line, icon(after))
            }
            /// "다음 Science 10:00": the lesson waiting behind the break that is about to begin.
            func lessonAfterBreak() {
                guard index + 2 < segments.count, !segments[index + 1].isBlock, segments[index + 2].kind == .lesson else { return }
                let next = segments[index + 2]
                say(words.next(words.at(Self.clip(next.title), Self.clock(next.start))), .book)
            }
            switch segment.kind {
            case .lesson:
                let name = Self.clip(segment.title)
                if justBegan {
                    phase = "\(index)-start"
                    say(words.started(name, total), .bell)
                } else if remaining > 5 {
                    phase = "\(index)-mid"
                    say(words.ends(name, in: remaining), .clock)
                    if after == .dismissal { say(words.lastLesson(remaining), .school) } else { say(words.next(long(after, words)), icon(after)) }
                    if remaining > 15, after != .dismissal, schoolEnd.timeIntervalSince(segment.end) > 60 {
                        say(words.dismissal(in: minutes(to: schoolEnd)), .school)
                    }
                } else {
                    phase = "\(index)-end"
                    countdown()
                    lessonAfterBreak()
                }
            case .lunch, .breakTime, .free:
                let label: String
                if segment.isBlock, !segment.title.isEmpty {
                    label = Self.clip(segment.title)
                } else {
                    label = segment.kind == .lunch ? words.lunchTime : segment.kind == .free ? words.free : words.breakTime
                }
                if justBegan {
                    phase = "\(index)-start"
                    say(words.underway(label, total), segment.kind == .lunch ? .meal : .cup)
                } else if segment.kind != .breakTime, remaining > 10 {
                    phase = "\(index)-mid"
                    say(words.left(label, remaining), .clock)
                    say(words.next(long(after, words, at: segment.end)), icon(after))
                } else {
                    phase = remaining > 5 ? "\(index)-end" : "\(index)-soon"
                    countdown()
                    if remaining <= 5 { afterNextLesson() }
                }
            case .beforeSchool:
                phase = remaining > 5 ? "\(index)-mid" : "\(index)-soon"
                if remaining > 60 {
                    say(words.next(long(after, words, at: segment.end)), icon(after))
                } else {
                    countdown()
                    if remaining <= 5 { afterNextLesson() }
                }
            case .tail, .plain:
                phase = "\(index)-mid"
                say(words.dismissal(in: remaining), .school)
            }
        } else if let last = segments.last, now >= last.end, now.timeIntervalSince(last.end) < 50 {
            phase = "out"
            say(words.schoolOut, .bell)
        }

        // Start-only events: counted down to during the half hour before, first in line for the last ten minutes.
        for point in points {
            let name = Self.clip(point.title)
            if now >= point.start {
                if now.timeIntervalSince(point.start) < 50 { lines.insert(SchoolLine(text: words.rightNow(name), icon: .bell), at: 0); phase += "+now" }
                continue
            }
            let wait = minutes(to: point.start)
            guard wait <= 30 else { continue }
            let line = SchoolLine(text: words.upcoming(name, in: wait), icon: .clock)
            if wait <= 10 { lines.insert(line, at: 0); phase += "+soon" } else { lines.append(line) }
        }
        return (phase, lines)
    }

    /// Which line gets this turn: the first one every other time, the rest taking the turns in between.
    static func pick(count: Int, turn: Int) -> Int {
        guard count > 1 else { return 0 }
        return turn % 2 == 0 ? 0 : 1 + (turn / 2) % (count - 1)
    }

    // MARK: When to speak next

    /// The next moment worth a turn: on the base rhythm counted back from the next change (…15, 10, 5 minutes
    /// before), on the extra turns of its last five minutes, and at the change itself.
    func nextShow(after now: Date, frequency: SchoolDayConfig.Frequency) -> Date? {
        guard !(segments.isEmpty && points.isEmpty), now < windowEnd else { return nil }
        if now < windowStart { return windowStart }
        let changes = segments.flatMap { [$0.start, $0.end] } + points.map(\.start)
        guard let target = changes.filter({ $0.timeIntervalSince(now) > 1 }).min() else { return nil }
        var offset = Int((target.timeIntervalSince(now) - 1) / 60)      // whole minutes that still fit before the change
        while offset > 0, !(frequency.urgentOffsets.contains(offset) || (offset > 5 && offset % frequency.baseMinutes == 0)) { offset -= 1 }
        let fire = target.addingTimeInterval(TimeInterval(-offset * 60))
        return fire < windowEnd ? fire : nil
    }

    // MARK: Pieces

    private enum Following: Equatable {
        /// Name and room.
        case lesson(String, String?)
        case lunch
        case breakTime(Int)
        case free(Int)
        case dismissal
    }

    /// What comes once stretch `index` is over.
    private func following(_ index: Int) -> Following {
        guard index + 1 < segments.count else { return .dismissal }
        let next = segments[index + 1]
        let length = Int((next.end.timeIntervalSince(next.start) / 60).rounded())
        switch next.kind {
        case .lesson: return .lesson(next.title, next.place)
        case .lunch: return .lunch
        case .breakTime: return next.isBlock && !next.title.isEmpty ? .lesson(next.title, next.place) : .breakTime(length)
        case .free: return .free(length)
        case .tail: return length > 15 ? .free(length) : .dismissal
        case .plain, .beforeSchool: return .dismissal
        }
    }

    /// The picture for what is coming.
    private func icon(_ following: Following) -> TickerIcon {
        switch following {
        case .lesson: return .book
        case .lunch: return .meal
        case .breakTime, .free: return .cup
        case .dismissal: return .school
        }
    }

    private func short(_ following: Following, _ words: Wording) -> String {
        switch following {
        case .lesson(let title, _): return Self.clip(title)
        case .lunch: return words.lunch
        case .breakTime: return words.breakTime
        case .free: return words.free
        case .dismissal: return words.dismissalWord
        }
    }

    /// With the detail that helps planning: how long the break is, when the next thing starts.
    private func long(_ following: Following, _ words: Wording, at start: Date? = nil) -> String {
        switch following {
        case .lesson(let title, _): return start.map { words.at(Self.clip(title), Self.clock($0)) } ?? Self.clip(title)
        case .lunch: return start.map { words.at(words.lunch, Self.clock($0)) } ?? words.lunch
        case .breakTime(let length): return "\(words.breakTime) \(words.span(length))"
        case .free(let length): return "\(words.free) \(words.span(length))"
        case .dismissal: return words.dismissalWord
        }
    }

    /// "수학 후 점심" reads well; "AP Computer Science A 후 점심" does not, so long names become "수업".
    private func shortName(_ title: String, _ words: Wording) -> String { title.count <= 10 ? title : words.lesson }

    /// An all-day entry that says there is no school ("겨울방학", "No School", "Winter Break").
    static func meansDayOff(_ title: String) -> Bool {
        let text = title.lowercased()
        if ["no school", "school closed", "휴교", "방학", "휴업"].contains(where: text.contains) { return true }
        let words = text.split { !$0.isLetter }.map(String.init)
        return words.contains("break") || words.contains("vacation")
    }

    /// Keeps the menu-bar item from growing across the screen.
    static func clip(_ title: String, limit: Int = 16) -> String {
        title.count <= limit ? title : String(title.prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    static func clock(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }
}

/// Every line the menu bar can show, in both languages.
struct Wording {
    let language: SchoolDayConfig.Language
    private var korean: Bool { language == .korean }

    func span(_ minutes: Int) -> String {
        let total = max(1, minutes)
        let hours = total / 60, rest = total % 60
        if korean {
            if hours == 0 { return "\(rest)분" }
            return rest == 0 ? "\(hours)시간" : "\(hours)시간 \(rest)분"
        }
        if hours == 0 { return rest == 1 ? "1 minute" : "\(rest) minutes" }
        return rest == 0 ? "\(hours) h" : "\(hours) h \(rest) min"
    }

    /// "12분 후 수학" · "Math in 12 minutes"
    func upcoming(_ what: String, in minutes: Int) -> String { korean ? "\(span(minutes)) 후 \(what)" : "\(what) in \(span(minutes))" }
    /// "수학 · 23분 후 끝남" · "Math ends in 23 minutes"
    func ends(_ what: String, in minutes: Int) -> String { korean ? "\(what) · \(span(minutes)) 후 끝남" : "\(what) ends in \(span(minutes))" }
    /// "점심시간 · 25분 남음"
    func left(_ what: String, _ minutes: Int) -> String { korean ? "\(what) · \(span(minutes)) 남음" : "\(what) · \(span(minutes)) left" }
    /// "수학 시작 · 45분"
    func started(_ what: String, _ minutes: Int) -> String { korean ? "\(what) 시작 · \(span(minutes))" : "\(what) starts · \(span(minutes))" }
    /// "쉬는시간 · 10분"
    func underway(_ what: String, _ minutes: Int) -> String { "\(what) · \(span(minutes))" }
    func next(_ what: String) -> String { korean ? "다음 \(what)" : "Next: \(what)" }
    /// "수학 후 점심" · "Lunch after Math"
    func then(_ first: String, _ after: String) -> String { korean ? "\(first) 후 \(after)" : "\(after) after \(first)" }
    func at(_ what: String, _ clock: String) -> String { korean ? "\(what) \(clock)" : "\(what) at \(clock)" }
    /// "마지막 수업 · 25분 남음"
    func lastLesson(_ minutes: Int) -> String { korean ? "마지막 수업 · \(span(minutes)) 남음" : "Last class · \(span(minutes)) left" }
    func rightNow(_ what: String) -> String { korean ? "지금 \(what)" : "\(what) now" }
    func dismissal(in minutes: Int) -> String {
        if korean { return minutes <= 60 ? "\(span(minutes)) 후 하교" : "하교까지 \(span(minutes))" }
        return "School ends in \(span(minutes))"
    }

    var lunch: String { korean ? "점심" : "Lunch" }
    var lunchTime: String { korean ? "점심시간" : "Lunch" }
    var breakTime: String { korean ? "쉬는시간" : "Break" }
    var free: String { korean ? "공강" : "Free period" }
    var lesson: String { korean ? "수업" : "class" }
    var dismissalWord: String { korean ? "하교" : "Dismissal" }
    var schoolOut: String { korean ? "하교 시간!" : "School's out!" }
}

/// School calendars name a lesson like a database row — "Individuals and Societies 8 Block 2 - MS".
/// This cuts that down to what fits in a menu bar: the course itself, and a short form of it ("I&S").
enum SchoolNames {
    /// The course without its grade, block, period, section and division tags.
    static func course(_ title: String) -> String {
        let original = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var text = original
        var tagged = false
        func strip(_ pattern: String) {
            let before = text
            text = text.replacingOccurrences(of: pattern, with: " ", options: [.regularExpression, .caseInsensitive])
            if text != before { tagged = true }
        }
        strip(#"\s+[-–—|]\s*[A-Za-z]{1,3}\d?\s*$"#)                                    // " - MS"
        strip(#"\b(?:block|blk|period|section)\b\.?\s*#?\s*[0-9A-Za-z]{1,2}\b"#)       // "Block 2", "Period A"
        strip(#"\b(?:grade|gr)\b\.?\s*\d{1,2}\b"#)                                    // "Grade 8"
        strip(#"\d{1,2}\s*(?:학년|교시)"#)                                               // "1학년", "3교시"
        func tidy() {
            text = text.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: " -–—:,·|/").union(.whitespacesAndNewlines))
        }
        tidy()
        // "Science 8 Block 4": with the other tags gone the trailing number is the grade. "Algebra 2" on its own keeps its number.
        if tagged {
            text = text.replacingOccurrences(of: #"\s+\d{1,2}$"#, with: "", options: .regularExpression)
            tidy()
        }
        return text.isEmpty ? original : text
    }

    /// What one course is filed under, whatever block or section the calendar puts it in that day.
    static func key(_ title: String) -> String { course(title).lowercased() }

    /// A name for the menu bar: long course names that have a usual short form get it.
    static func short(_ title: String) -> String {
        let name = course(title).replacingOccurrences(of: " & ", with: " and ")
        let lower = name.lowercased()
        /// The words in front of a phrase: "English" of "English Language and Literature".
        func lead(_ phrase: String) -> String? {
            guard let range = lower.range(of: phrase) else { return nil }
            let count = lower.distance(from: lower.startIndex, to: range.lowerBound)
            return String(name.prefix(count)).trimmingCharacters(in: .whitespaces)
        }
        if lower.contains("individuals and societies") { return "I&S" }
        if lower.contains("physical and health education") { return "PHE" }
        if lower.contains("physical education") { return "PE" }
        if let front = lead("language and literature") { return front.isEmpty ? "Lang & Lit" : front }
        if let front = lead("language acquisition") { return front.isEmpty ? "Lang Acq" : front }
        if lower.contains("study hall") { return "Study Hall" }
        if name.count > 12 {
            for word in ["Advisory", "Homeroom", "Assembly"] where lower.contains(word.lowercased()) { return word }
        }
        return course(title).replacingOccurrences(of: #"\bmathematics\b"#, with: "Math", options: [.regularExpression, .caseInsensitive])
    }

    /// A room worth showing next to a lesson: short ("B204", "GYM"), not a street address.
    static func place(_ location: String?) -> String? {
        guard let first = location?.split(whereSeparator: { $0 == "," || $0.isNewline }).first else { return nil }
        let room = first.trimmingCharacters(in: .whitespaces)
        return room.isEmpty || room.count > 10 ? nil : room
    }
}
