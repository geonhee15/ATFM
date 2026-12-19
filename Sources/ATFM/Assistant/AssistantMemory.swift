import Foundation
import Observation

/// The long-term memory, sorted into a few Markdown files the user can read and edit.
enum MemoryFile: String, CaseIterable, Identifiable {
    case aboutMe = "about_me"
    case howIWork = "how_i_work"
    case projects
    case whenToHelp = "when_to_help"
    case solved

    var id: String { rawValue }
    var fileName: String { rawValue.replacingOccurrences(of: "_", with: "-") + ".md" }

    var title: String {
        switch self {
        case .aboutMe: return "나에 대해"
        case .howIWork: return "일하는 방식"
        case .projects: return "하고 있는 일"
        case .whenToHelp: return "도움 기준"
        case .solved: return "해결한 것들"
        }
    }

    var about: String {
        switch self {
        case .aboutMe: return "사용자가 어떤 사람인지, 취향"
        case .howIWork: return "쓰는 앱과 도구, 버릇"
        case .projects: return "진행 중인 일과 어디까지 왔는지"
        case .whenToHelp: return "언제 도우면 반기고 언제 싫어하는지"
        case .solved: return "걸렸던 문제와 통한 해결법"
        }
    }
}

/// One thing the user wrote down about themselves: something that always holds, or something of one day.
struct ToldLine: Identifiable, Equatable {
    var text: String
    /// nil: worth knowing always. Otherwise the day it was written on, "2026-12-19".
    var day: String?
    var id: String { "\(day ?? "always")|\(text)" }
}

enum ToldKind {
    case always, today

    /// Words that tie a sentence to a day. Times of day are left out on purpose: "밤에 주로 작업함" is a habit.
    private static let dayWords = ["오늘", "방금", "아까", "어제", "그저께", "내일", "모레", "이번 주", "이번주", "다음 주", "다음주", "지난주", "지난 주",
                                   "today", "yesterday", "tomorrow", "tonight", "this morning", "this week", "next week", "last week"]

    /// A first guess the user can turn round with one click.
    static func guess(_ text: String) -> ToldKind {
        let text = text.lowercased()
        return dayWords.contains { text.contains($0) } ? .today : .always
    }
}

/// What the assistant remembers, on disk in its own folder:
///
///     MEMORY.md            the main file: what there is, and a line for every day
///     from-me.md           what the user wrote about themselves in the tab: read by Claude, never rewritten by it
///     about-me.md …        the long-term memory, one file per subject (the user may edit these)
///     days/2026-12-17.md   that day's watch notes (written from the .json next to it)
///     backup/              the last versions of the long-term files
///
/// Nothing here leaves the Mac except as part of a request to Claude.
@MainActor
@Observable
final class AssistantMemory {
    struct DayLine: Codable, Equatable, Identifiable {
        var day: String
        var title: String
        var notes: Int
        var id: String { day }
    }

    /// The day being written.
    private(set) var today: WatchDay?
    /// Every day there are notes of, newest first.
    private(set) var catalog: [DayLine] = []
    /// Goes up when one of the long-term files changes.
    private(set) var revision = 0
    /// The user's own words about themselves: what always holds first, then day by day, the newest day first.
    private(set) var told: [ToldLine] = []

    @ObservationIgnored let folder: URL
    @ObservationIgnored private let daysFolder: URL
    @ObservationIgnored private let backupFolder: URL

    /// How much of one long-term file goes into a request.
    static let longestFile = 2600
    static let longestFileWhileLooking = 1200
    /// How much of what the user wrote goes into a request — what always holds, and what was written on the last days.
    static let longestTold = (always: 4000, recent: 2000)
    static let longestToldWhileLooking = (always: 1500, recent: 800)
    static let longestToldLine = 500

    init(directory: URL) {
        folder = directory.appendingPathComponent("Assistant", isDirectory: true)
        daysFolder = folder.appendingPathComponent("days", isDirectory: true)
        backupFolder = folder.appendingPathComponent("backup", isDirectory: true)
        if let data = try? Data(contentsOf: folder.appendingPathComponent("catalog.json")),
           let lines = try? JSONDecoder().decode([DayLine].self, from: data) { catalog = lines }
        today = load(Self.key(Date()))
        told = Self.parseTold((try? String(contentsOf: toldFile, encoding: .utf8)) ?? "")
    }

    // MARK: Dates

    nonisolated private static func formatter(_ format: String, _ locale: String = "ko_KR") -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: locale)
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = format
        return formatter
    }
    nonisolated(unsafe) private static let keyFormat = formatter("yyyy-MM-dd", "en_US_POSIX")
    nonisolated(unsafe) private static let stampFormat = formatter("yyyy-MM-dd (E) HH:mm")
    nonisolated(unsafe) private static let longFormat = formatter("yyyy-MM-dd (E)")
    nonisolated(unsafe) private static let clockFormat = formatter("HH:mm", "en_US_POSIX")

    nonisolated static func key(_ date: Date) -> String { keyFormat.string(from: date) }
    nonisolated static func stamp(_ date: Date) -> String { stampFormat.string(from: date) }
    nonisolated static func clock(_ date: Date) -> String { clockFormat.string(from: date) }
    nonisolated static func longDay(_ key: String) -> String { keyFormat.date(from: key).map { longFormat.string(from: $0) } ?? key }

    // MARK: The long-term files

    func url(_ file: MemoryFile) -> URL { folder.appendingPathComponent(file.fileName) }
    var mainFile: URL { folder.appendingPathComponent("MEMORY.md") }
    func url(day: String) -> URL { daysFolder.appendingPathComponent("\(day).md") }

    /// The file without its heading. Read from disk every time: the user may have edited it.
    func read(_ file: MemoryFile) -> String {
        guard let text = try? String(contentsOf: url(file), encoding: .utf8) else { return "" }
        var lines = text.components(separatedBy: "\n")
        if lines.first?.hasPrefix("# ") == true { lines.removeFirst() }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func write(_ body: String, to file: MemoryFile) {
        let body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        let old = read(file)
        guard body != old else { return }
        makeFolders()
        if !old.isEmpty { backUp(file) }
        try? "# \(file.title)\n\n\(body)\n".write(to: url(file), atomically: true, encoding: .utf8)
        revision += 1
        writeIndex()
    }

    /// Adds one line, unless it is there already.
    func add(_ fact: String, to file: MemoryFile) {
        let line = fact.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " -•"))
        guard !line.isEmpty else { return }
        let old = read(file)
        guard !old.contains(line) else { return }
        write(old.isEmpty ? "- \(line)" : "\(old)\n- \(line)", to: file)
    }

    /// Takes a rewritten file from Claude — but not one that lost most of what was there.
    @discardableResult
    func accept(_ body: String, for file: MemoryFile) -> Bool {
        let body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return false }
        let old = read(file)
        guard old.count < 400 || Double(body.count) > Double(old.count) * 0.3 else { return false }
        write(String(body.prefix(6000)), to: file)
        return true
    }

    /// The last few versions of a file are kept, in case a rewrite dropped something.
    private func backUp(_ file: MemoryFile) {
        let manager = FileManager.default
        let prefix = file.fileName.replacingOccurrences(of: ".md", with: "")
        let name = "\(prefix)-\(Int(Date().timeIntervalSince1970 * 1000)).md"
        try? manager.copyItem(at: url(file), to: backupFolder.appendingPathComponent(name))
        let kept = ((try? manager.contentsOfDirectory(atPath: backupFolder.path)) ?? []).filter { $0.hasPrefix(prefix + "-") }.sorted()
        for old in kept.dropLast(8) { try? manager.removeItem(at: backupFolder.appendingPathComponent(old)) }
    }

    /// The memory as it goes into a request: the user's own words first.
    func prompt(whileLooking: Bool, now: Date = Date()) -> String {
        let limit = whileLooking ? Self.longestFileWhileLooking : Self.longestFile
        let files: [MemoryFile] = whileLooking ? [.aboutMe, .projects, .whenToHelp] : MemoryFile.allCases
        var parts: [String] = []
        let own = toldPrompt(whileLooking: whileLooking, now: now)
        if !own.isEmpty { parts.append(own) }
        for file in files {
            let text = read(file)
            parts.append("## \(file.title)\n\(text.isEmpty ? "(아직 아는 것이 없음)" : String(text.prefix(limit)))")
        }
        return parts.joined(separator: "\n\n")
    }

    // MARK: What the user wrote themselves

    var toldFile: URL { folder.appendingPathComponent("from-me.md") }
    static let toldTitle = "내가 직접 알려 준 것"

    /// From disk again: the user may have edited the file by hand.
    func readTold() {
        let lines = Self.parseTold((try? String(contentsOf: toldFile, encoding: .utf8)) ?? "")
        if lines != told { told = lines }
    }

    /// Takes what was typed: every line of it becomes an item, for good or for today (guessed unless said).
    /// Returns what was new.
    @discardableResult
    func tell(_ words: String, kind: ToldKind? = nil, at now: Date = Date()) -> [ToldLine] {
        readTold()
        var lines = told, added: [ToldLine] = []
        for piece in words.split(whereSeparator: \.isNewline) {
            let text = Self.cleanTold(String(piece))
            guard !text.isEmpty else { continue }
            let line = ToldLine(text: text, day: (kind ?? ToldKind.guess(text)) == .today ? Self.key(now) : nil)
            guard !lines.contains(line) else { continue }
            lines.append(line)
            added.append(line)
        }
        if !added.isEmpty { writeTold(lines) }
        return added
    }

    func untell(_ line: ToldLine) {
        readTold()
        let lines = told.filter { $0 != line }
        if lines != told { writeTold(lines) }
    }

    /// "늘" becomes "오늘" and the other way round. Returns the line as it is now.
    @discardableResult
    func retag(_ line: ToldLine, at now: Date = Date()) -> ToldLine? {
        readTold()
        guard told.contains(line) else { return nil }
        let turned = ToldLine(text: line.text, day: line.day == nil ? Self.key(now) : nil)
        var lines = told.filter { $0 != line && $0 != turned }
        lines.append(turned)
        writeTold(lines)
        return turned
    }

    private func writeTold(_ lines: [ToldLine]) {
        let lines = Self.ordered(lines)
        if lines.isEmpty {
            try? FileManager.default.removeItem(at: toldFile)
        } else {
            makeFolders()
            try? Self.renderTold(lines).write(to: toldFile, atomically: true, encoding: .utf8)
        }
        told = lines
        revision += 1
        writeIndex()
    }

    nonisolated static func cleanTold(_ text: String) -> String {
        let words = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return String(words.trimmingCharacters(in: CharacterSet(charactersIn: " -•*")).prefix(longestToldLine))
    }

    /// What always holds first, then the days, the newest first; within each, the order they were written in.
    nonisolated static func ordered(_ lines: [ToldLine]) -> [ToldLine] {
        let days = Set(lines.compactMap(\.day)).sorted(by: >)
        return lines.filter { $0.day == nil } + days.flatMap { day in lines.filter { $0.day == day } }
    }

    nonisolated static func renderTold(_ lines: [ToldLine]) -> String {
        var out = ["# \(toldTitle)", "", "ATFM Assistant 탭에서 적은 것이에요. Claude는 이 파일을 읽기만 하고 고치지 않아요. 직접 고쳐도 돼요.", ""]
        let always = lines.filter { $0.day == nil }
        if !always.isEmpty { out += ["## 늘 알아 둘 것", ""] + always.map { "- \($0.text)" } + [""] }
        for day in Set(lines.compactMap(\.day)).sorted(by: >) {
            out += ["## \(longDay(day))", ""] + lines.filter { $0.day == day }.map { "- \($0.text)" } + [""]
        }
        return out.joined(separator: "\n")
    }

    /// Reads the file back, forgiving about how it was edited: a heading that begins with a date opens that day,
    /// any other heading means "always", and a plain line under a heading counts like one with a dash.
    nonisolated static func parseTold(_ text: String) -> [ToldLine] {
        var lines: [ToldLine] = [], day: String?, inSection = false
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") {
                guard line.hasPrefix("## ") else { continue }           // the title of the file
                inSection = true
                let start = String(line.dropFirst(3).trimmingCharacters(in: .whitespaces).prefix(10))
                day = start.count == 10 && keyFormat.date(from: start) != nil ? start : nil
                continue
            }
            let isItem = line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ")
            guard !line.isEmpty, isItem || inSection else { continue }  // the words under the title are no item
            let item = ToldLine(text: cleanTold(line), day: day)
            if !item.text.isEmpty, !lines.contains(item) { lines.append(item) }
        }
        return ordered(lines)
    }

    /// The user's own words as they go into a request: all of what always holds, and what was written on the
    /// last days (today and yesterday while only looking, a week when helping) with the day it was written on.
    func toldPrompt(whileLooking: Bool, now: Date = Date()) -> String {
        readTold()
        let limit = whileLooking ? Self.longestToldWhileLooking : Self.longestTold
        let since = Self.key(now.addingTimeInterval(-86_400 * (whileLooking ? 1 : 6)))
        let always = Self.fit(told.filter { $0.day == nil }.map { "- \($0.text)" }, into: limit.always)
        let recent = Self.fit(told.filter { ($0.day ?? "") >= since && ($0.day ?? "") <= Self.key(now) }.map { "- \(Self.longDay($0.day ?? ""))에 적음: \($0.text)" }, into: limit.recent)
        guard !always.isEmpty || !recent.isEmpty else { return "" }
        var out = ["## 사용자가 직접 알려 준 것 (손수 적은 것이라 아래의 다른 기억보다 믿을 만함)"]
        out += always
        if !recent.isEmpty { out += ["최근에 직접 적은 일:"] + recent }
        return out.joined(separator: "\n")
    }

    /// For tidying a day: what always holds, and what the user wrote on that day.
    func toldText(day: String) -> String {
        readTold()
        let always = told.filter { $0.day == nil }.map { "- \($0.text)" }, thatDay = told.filter { $0.day == day }.map { "- \($0.text)" }
        guard !always.isEmpty || !thatDay.isEmpty else { return "" }
        return (always + (thatDay.isEmpty ? [] : ["그날 직접 적은 일:"] + thatDay)).joined(separator: "\n")
    }

    /// How much of what always holds does not fit into a request for help any more, in characters.
    var toldOverflow: Int { max(0, told.filter { $0.day == nil }.reduce(0) { $0 + $1.text.count + 3 } - Self.longestTold.always) }

    private nonisolated static func fit(_ lines: [String], into limit: Int) -> [String] {
        var kept: [String] = [], used = 0
        for line in lines where used + line.count + 1 <= limit { kept.append(line); used += line.count + 1 }
        return kept
    }

    // MARK: Days

    private func jsonURL(_ day: String) -> URL { daysFolder.appendingPathComponent("\(day).json") }

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }()

    func load(_ day: String) -> WatchDay? {
        guard let data = try? Data(contentsOf: jsonURL(day)) else { return nil }
        return try? Self.decoder.decode(WatchDay.self, from: data)
    }

    /// Writes a look down: a new note, or — when nothing new came up — more time on the last one.
    func note(title: String, detail: String, app: String, dayTitle: String, at now: Date, isHelp: Bool = false) {
        let key = Self.key(now)
        var day = today?.day == key ? today! : load(key) ?? WatchDay(day: key)
        let title = title.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        if !dayTitle.isEmpty { day.title = String(dayTitle.replacingOccurrences(of: "\n", with: " ").prefix(60)) }
        if title.isEmpty && detail.isEmpty {
            guard let last = day.notes.indices.last, !day.notes[last].isHelp, now.timeIntervalSince(day.notes[last].until) < 1800 else { return }
            day.notes[last].until = now
        } else {
            day.notes.append(WatchNote(from: now, until: now, app: app, title: title.isEmpty ? String(detail.prefix(24)) : title, detail: detail, isHelp: isHelp))
            if day.title.isEmpty { day.title = title }
        }
        save(day)
    }

    func save(_ day: WatchDay) {
        makeFolders()
        if let data = try? Self.encoder.encode(day) { try? data.write(to: jsonURL(day.day), options: .atomic) }
        try? Self.render(day).write(to: url(day: day.day), atomically: true, encoding: .utf8)
        if day.day == Self.key(Date()) { today = day }
        let line = DayLine(day: day.day, title: day.title, notes: day.notes.count)
        var lines = catalog.filter { $0.day != day.day }
        lines.append(line)
        lines.sort { $0.day > $1.day }
        if lines != catalog {
            catalog = lines
            if let data = try? JSONEncoder().encode(lines) { try? data.write(to: folder.appendingPathComponent("catalog.json"), options: .atomic) }
            writeIndex()
        }
    }

    /// A new day begins a new page. Returns whether it just did.
    func turnPage(to now: Date) -> Bool {
        let key = Self.key(now)
        guard today != nil, today?.day != key else { return false }
        today = load(key)
        return true
    }

    static func render(_ day: WatchDay) -> String {
        var lines = ["# \(longDay(day.day)) · \(day.title.isEmpty ? "감시 노트" : day.title)", ""]
        if let first = day.notes.first, let last = day.notes.last {
            let helps = day.notes.filter(\.isHelp).count
            lines.append("\(clock(first.from))~\(clock(last.until)) · 노트 \(day.notes.count - helps)개" + (helps > 0 ? " · 도움 \(helps)번" : ""))
            lines.append("")
        }
        if !day.summary.isEmpty { lines += ["## 요약", "", day.summary, ""] }
        lines += ["## 기록", ""]
        for note in day.notes {
            let span = clock(note.from) == clock(note.until) ? clock(note.from) : "\(clock(note.from))~\(clock(note.until))"
            lines.append("### \(span) · \(note.app.isEmpty ? "" : "\(note.app) · ")\(note.title)")
            if !note.detail.isEmpty { lines += ["", note.detail] }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    /// The main file: what is where.
    private func writeIndex() {
        var lines = ["# ATFM Assistant 기억", "", "이 파일은 저절로 다시 쓰여요. 아래 범주별 파일은 직접 고쳐도 돼요.", "", "## 범주", ""]
        if FileManager.default.fileExists(atPath: toldFile.path) { lines.append("- [\(Self.toldTitle)](from-me.md) — 탭에서 손수 적은 것. Claude는 읽기만 함") }
        for file in MemoryFile.allCases where FileManager.default.fileExists(atPath: url(file).path) {
            lines.append("- [\(file.title)](\(file.fileName)) — \(file.about)")
        }
        lines += ["", "## 날짜별 감시 노트", ""]
        for day in catalog { lines.append("- [\(Self.longDay(day.day))](days/\(day.day).md) — \(day.title) (\(day.notes)개)") }
        try? (lines.joined(separator: "\n") + "\n").write(to: mainFile, atomically: true, encoding: .utf8)
    }

    /// Days whose notes are not worked into the long-term memory yet, oldest first. Looks back two weeks.
    func untidied(before key: String) -> [WatchDay] {
        catalog.prefix(14).filter { $0.day < key }.reversed().compactMap { load($0.day) }.filter { $0.notes.count > $0.tidied }
    }

    // MARK: Looking things up

    /// Notes and memory lines with the words asked for, the best and newest first.
    func search(_ query: String, limit: Int = 12) -> String {
        let words = query.lowercased().split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init).filter { !$0.isEmpty }
        guard !words.isEmpty else { return "찾을 낱말이 없음" }
        func score(_ text: String) -> Int { let text = text.lowercased(); return words.reduce(0) { $0 + (text.contains($1) ? 1 : 0) } }
        var hits: [(score: Int, line: String)] = []
        for line in told {
            let points = score(line.text)
            if points > 0 { hits.append((points * 2 + 1, "[직접 알려 줌 · \(line.day.map(Self.longDay) ?? "늘")] \(line.text)")) }
        }
        for file in MemoryFile.allCases {
            for line in read(file).split(separator: "\n") {
                let points = score(String(line))
                if points > 0 { hits.append((points * 2, "[\(file.title)] \(line.trimmingCharacters(in: CharacterSet(charactersIn: "- ")))")) }
            }
        }
        for line in catalog.prefix(120) {
            guard let day = load(line.day) else { continue }
            let extra = score(day.title)
            for note in day.notes.reversed() {
                let points = score("\(note.title) \(note.detail) \(note.app)")
                if points > 0 { hits.append((points * 2 + (extra > 0 ? 1 : 0), "[\(Self.longDay(day.day)) \(Self.clock(note.from)) \(note.app)] \(note.title): \(note.detail)")) }
            }
        }
        guard !hits.isEmpty else { return "찾은 것이 없음" }
        // A stable sort: among equals the newer one, which came first, stays first.
        let best = hits.enumerated().sorted { $0.element.score != $1.element.score ? $0.element.score > $1.element.score : $0.offset < $1.offset }
        return best.prefix(limit).map { String($0.element.line.prefix(500)) }.joined(separator: "\n")
    }

    // MARK: Folder

    private func makeFolders() {
        let manager = FileManager.default
        guard !manager.fileExists(atPath: daysFolder.path) || !manager.fileExists(atPath: backupFolder.path) else { return }
        let onlyMe: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        for url in [folder, daysFolder, backupFolder] { try? manager.createDirectory(at: url, withIntermediateDirectories: true, attributes: onlyMe) }
    }

    /// The folder, for opening in the Finder: made if there is nothing in it yet.
    func prepareFolder() -> URL {
        makeFolders()
        if !FileManager.default.fileExists(atPath: mainFile.path) { writeIndex() }
        return folder
    }

    /// Forgets what was watched and learnt. What the user wrote themselves stays: that is theirs to take out.
    func erase() {
        readTold()
        let own = told
        try? FileManager.default.trashItem(at: folder, resultingItemURL: nil)
        today = nil
        catalog = []
        revision += 1
        if !own.isEmpty { writeTold(own) }
    }
}
