import AppKit
import SwiftUI

/// The colours a tag, or a file itself, can have.
enum TagColor: String, Codable, CaseIterable, Identifiable {
    case gray, red, orange, yellow, green, mint, blue, purple, pink

    var id: String { rawValue }

    var title: String {
        switch self {
        case .gray: return "회색"
        case .red: return "빨강"
        case .orange: return "주황"
        case .yellow: return "노랑"
        case .green: return "초록"
        case .mint: return "민트"
        case .blue: return "파랑"
        case .purple: return "보라"
        case .pink: return "분홍"
        }
    }

    var nsColor: NSColor {
        switch self {
        case .gray: return .systemGray
        case .red: return .systemRed
        case .orange: return .systemOrange
        case .yellow: return .systemYellow
        case .green: return .systemGreen
        case .mint: return .systemMint
        case .blue: return .systemBlue
        case .purple: return .systemPurple
        case .pink: return .systemPink
        }
    }

    var color: Color { Color(nsColor: nsColor) }

    /// New tags take these in turn, so the first few are easy to tell apart.
    static let rotation: [TagColor] = [.blue, .green, .orange, .purple, .pink, .mint, .red, .yellow]
}

/// Where a file stands, when that is worth saying.
enum MarkStatus: String, Codable, CaseIterable, Identifiable {
    case todo, doing, done, hold

    var id: String { rawValue }

    var title: String {
        switch self {
        case .todo: return "할 일"
        case .doing: return "진행 중"
        case .done: return "끝남"
        case .hold: return "보류"
        }
    }

    var symbol: String {
        switch self {
        case .todo: return "circle"
        case .doing: return "circle.lefthalf.filled"
        case .done: return "checkmark.circle.fill"
        case .hold: return "pause.circle"
        }
    }

    var color: TagColor {
        switch self {
        case .todo: return .orange
        case .doing: return .blue
        case .done: return .green
        case .hold: return .gray
        }
    }
}

/// A tag's name and the colour it is shown in everywhere.
struct FileTag: Codable, Identifiable, Hashable {
    var name: String
    var color: TagColor

    var id: String { name }
}

/// What was given to one file or folder: ATFM's own, kept beside Finder's.
struct FileMark: Codable, Identifiable, Equatable {
    let id: UUID
    var path: String
    /// Finds the file again after it was moved or renamed.
    var bookmark: Data?
    var isFolder: Bool
    var tags: [String]
    var note: String
    var kind: String
    var color: TagColor?
    var status: MarkStatus?
    var starred: Bool
    var due: Date?
    var createdAt: Date
    var updatedAt: Date

    init(id: UUID = UUID(), path: String, bookmark: Data? = nil, isFolder: Bool = false, tags: [String] = [], note: String = "", kind: String = "",
         color: TagColor? = nil, status: MarkStatus? = nil, starred: Bool = false, due: Date? = nil, createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.path = path
        self.bookmark = bookmark
        self.isFolder = isFolder
        self.tags = tags
        self.note = note
        self.kind = kind
        self.color = color
        self.status = status
        self.starred = starred
        self.due = due
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey { case id, path, bookmark, isFolder, tags, note, kind, color, status, starred, due, createdAt, updatedAt }

    /// Forgiving: a file written by an older build, or touched by hand, still loads.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        path = try c.decode(String.self, forKey: .path)
        bookmark = try c.decodeIfPresent(Data.self, forKey: .bookmark)
        isFolder = try c.decodeIfPresent(Bool.self, forKey: .isFolder) ?? false
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? ""
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? ""
        color = (try? c.decodeIfPresent(TagColor.self, forKey: .color)) ?? nil
        status = (try? c.decodeIfPresent(MarkStatus.self, forKey: .status)) ?? nil
        starred = try c.decodeIfPresent(Bool.self, forKey: .starred) ?? false
        due = try c.decodeIfPresent(Date.self, forKey: .due)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
    }

    var name: String { (path as NSString).lastPathComponent }

    /// The folder it is in, with the home folder written as ~.
    var place: String {
        let folder = (path as NSString).deletingLastPathComponent
        return (folder as NSString).abbreviatingWithTildeInPath
    }

    var content: MarkContent {
        get { MarkContent(tags: tags, note: note, kind: kind, color: color, status: status, starred: starred, due: due) }
        set {
            tags = newValue.tags
            note = newValue.note
            kind = newValue.kind
            color = newValue.color
            status = newValue.status
            starred = newValue.starred
            due = newValue.due
        }
    }

    /// Nothing left to say about the file: such a mark is not kept.
    var isBlank: Bool { content.isBlank }
}

/// The part of a mark that is typed in: what the editor holds while it is open.
struct MarkContent: Equatable {
    var tags: [String] = []
    var note = ""
    var kind = ""
    var color: TagColor?
    var status: MarkStatus?
    var starred = false
    var due: Date?

    var isBlank: Bool {
        tags.isEmpty && note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && kind.trimmingCharacters(in: .whitespaces).isEmpty
            && color == nil && status == nil && !starred && due == nil
    }

    /// What several files have in common: the tags all of them carry, and anything else only when it is the same everywhere.
    static func shared(by contents: [MarkContent]) -> MarkContent {
        guard var result = contents.first else { return MarkContent() }
        for other in contents.dropFirst() {
            result.tags = result.tags.filter(other.tags.contains)
            if result.note != other.note { result.note = "" }
            if result.kind != other.kind { result.kind = "" }
            if result.color != other.color { result.color = nil }
            if result.status != other.status { result.status = nil }
            if result.starred != other.starred { result.starred = false }
            if result.due != other.due { result.due = nil }
        }
        return result
    }

    /// Carries an edit over to another file: only what was changed between `before` and `after` changes there too,
    /// so writing one description for five files does not wipe their own tags.
    func applying(from before: MarkContent, to after: MarkContent) -> MarkContent {
        var result = self
        let removed = before.tags.filter { !after.tags.contains($0) }
        result.tags = result.tags.filter { !removed.contains($0) }
        for tag in after.tags where !result.tags.contains(tag) { result.tags.append(tag) }
        if before.note != after.note { result.note = after.note }
        if before.kind != after.kind { result.kind = after.kind }
        if before.color != after.color { result.color = after.color }
        if before.status != after.status { result.status = after.status }
        if before.starred != after.starred { result.starred = after.starred }
        if before.due != after.due { result.due = after.due }
        return result
    }

    /// "D-3", "오늘", "D+2": how far the day is, counted in days.
    static func dueLabel(_ due: Date, now: Date = Date()) -> (text: String, late: Bool) {
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: due)).day ?? 0
        if days == 0 { return ("오늘까지", false) }
        return days > 0 ? ("D-\(days)", false) : ("D+\(-days)", true)
    }
}
