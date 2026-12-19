import AppKit
import Observation

/// 파일 태그: tags, a description, a colour and the like for any file or folder — ATFM's own, beside Finder's.
/// Everything is kept in filetags.json; the file itself only gets a small stamp (an extended attribute with the
/// mark's id), which is how a mark is found again after the file was renamed, moved or copied.
@MainActor
@Observable
final class FileTagStore {
    /// A run on scratch data touches only files inside its own folder.
    nonisolated static let scratch = ProcessInfo.processInfo.environment["ATFM_DEBUG_DATA_DIR"] != nil
    nonisolated static let stampName = "com.geonhee.atfm.mark"

    private(set) var marks: [FileMark] = []
    private(set) var tags: [FileTag] = []
    /// Marks whose file could not be found the last time it was looked for.
    private(set) var missing: Set<UUID> = []
    /// Goes up with every change.
    private(set) var revision = 0

    @ObservationIgnored let directory: URL
    @ObservationIgnored private let fileURL: URL
    @ObservationIgnored private var byPath: [String: UUID] = [:]
    @ObservationIgnored private var stamped: Set<UUID> = []
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    /// Called after a change, with nothing to say about what changed.
    @ObservationIgnored var onChange: (() -> Void)?

    private struct Saved: Codable {
        var version = 1
        var tags: [FileTag]
        var marks: [FileMark]
    }

    init(directory: URL) {
        self.directory = directory
        fileURL = directory.appendingPathComponent("filetags.json")
        load()
    }

    // MARK: Looking up

    /// The one way a path is written here, whatever it came as.
    nonisolated static func key(_ url: URL) -> String { url.standardizedFileURL.path }

    /// By path only: no disk, no questions asked.
    func peek(_ path: String) -> FileMark? {
        guard let id = byPath[path] else { return nil }
        return marks.first { $0.id == id }
    }

    func mark(_ id: UUID) -> FileMark? { marks.first { $0.id == id } }

    /// The mark of the file at this place. By path first; then by the stamp on the file, which tells a file that
    /// was moved or renamed (its mark follows it) from a copy (it gets a mark of its own, alike).
    func find(at url: URL) -> FileMark? {
        let path = Self.key(url)
        if let mark = peek(path) {
            restamp(mark)
            return mark
        }
        guard !marks.isEmpty, mayTouch(path), let id = Self.readStamp(path), let index = marks.firstIndex(where: { $0.id == id }) else { return nil }
        let known = marks[index]
        if FileManager.default.fileExists(atPath: known.path), Self.readStamp(known.path) == id {
            // The first one is still where it was: this is a copy of it.
            let copy = FileMark(path: path, bookmark: Self.bookmark(path), isFolder: Self.isFolder(path), tags: known.tags, note: known.note, kind: known.kind,
                            color: known.color, status: known.status, starred: known.starred, due: known.due)
            Self.writeStamp(copy.id, to: path)
            stamped.insert(copy.id)
            var list = marks
            list.insert(copy, at: 0)
            commit(list)
            return copy
        }
        var list = marks
        list[index].path = path
        list[index].bookmark = Self.bookmark(path) ?? known.bookmark
        list[index].isFolder = Self.isFolder(path)
        commit(list)
        var gone = missing
        gone.remove(id)
        missing = gone
        return list[index]
    }

    /// The stamp can be lost (a file written anew by a tool that replaces it): put it back, once per run.
    private func restamp(_ mark: FileMark) {
        guard !stamped.contains(mark.id), mayTouch(mark.path) else { return }
        stamped.insert(mark.id)
        if Self.readStamp(mark.path) != mark.id { Self.writeStamp(mark.id, to: mark.path) }
    }

    // MARK: Where the disk may be asked

    /// Desktop, Documents, Downloads, iCloud and other volumes make macOS ask before an app reads there. Hovering
    /// must never be what makes it ask: such a place is only read once something in it was given a mark, which
    /// the user did themselves.
    private func mayTouch(_ path: String) -> Bool {
        if Self.scratch { return path.hasPrefix(Self.key(directory)) || path.hasPrefix(directory.path) }
        guard let root = Self.guardedRoot(of: path) else { return true }
        return marks.contains { Self.guardedRoot(of: $0.path) == root }
    }

    nonisolated static func guardedRoot(of path: String) -> String? {
        let home = NSHomeDirectory()
        for folder in ["Desktop", "Documents", "Downloads", "Library/Mobile Documents", "Library/CloudStorage"] {
            let root = home + "/" + folder
            if path == root || path.hasPrefix(root + "/") { return root }
        }
        if path.hasPrefix("/Volumes/") {
            let parts = path.split(separator: "/")
            return parts.count >= 2 ? "/Volumes/" + parts[1] : "/Volumes"
        }
        return nil
    }

    // MARK: Editing

    /// What the files have in common, to start an edit from.
    func content(of urls: [URL]) -> MarkContent {
        MarkContent.shared(by: urls.map { find(at: $0)?.content ?? MarkContent() })
    }

    /// Saves an edit made on `before` for every one of the files. A file left with nothing loses its mark.
    func apply(_ after: MarkContent, from before: MarkContent, to urls: [URL]) {
        // A run on scratch data marks only the made-up files in its own folder, whatever it is handed.
        let urls = Self.scratch ? urls.filter { mayTouch(Self.key($0)) } : urls
        guard !urls.isEmpty else { return }
        var cleaned = clean(after)
        cleaned.tags = cleaned.tags.map(canonical)
        define(cleaned.tags)
        for url in urls { _ = find(at: url) }                       // a file that was moved or copied gets its mark settled first
        var list = marks
        for url in urls {
            let path = Self.key(url)
            let index = list.firstIndex { $0.path == path }
            let old = index.map { list[$0].content } ?? MarkContent()
            let new = urls.count == 1 ? cleaned : old.applying(from: before, to: cleaned)
            if new.isBlank {
                if let index {
                    Self.removeStamp(from: path)
                    stamped.remove(list[index].id)
                    list.remove(at: index)
                }
                continue
            }
            if let index {
                guard list[index].content != new else { continue }
                list[index].content = new
                list[index].updatedAt = Date()
            } else {
                var mark = FileMark(path: path, bookmark: Self.bookmark(path), isFolder: Self.isFolder(path))
                mark.content = new
                list.insert(mark, at: 0)
                Self.writeStamp(mark.id, to: path)
                stamped.insert(mark.id)
            }
        }
        commit(list)
    }

    func update(_ id: UUID, _ change: (inout MarkContent) -> Void) {
        guard let mark = mark(id) else { return }
        var content = mark.content
        change(&content)
        apply(content, from: mark.content, to: [URL(fileURLWithPath: mark.path)])
    }

    /// ★ on or off: on for all when any is without it.
    @discardableResult
    func toggleStar(_ urls: [URL]) -> Bool {
        let on = urls.contains { find(at: $0)?.starred != true }
        for url in urls {
            let before = find(at: url)?.content ?? MarkContent()
            var after = before
            after.starred = on
            apply(after, from: before, to: [url])
        }
        return on
    }

    /// Takes the mark away and leaves the file as it was.
    func remove(_ id: UUID) {
        guard let index = marks.firstIndex(where: { $0.id == id }) else { return }
        let mark = marks[index]
        if mayTouch(mark.path) { Self.removeStamp(from: mark.path) }
        stamped.remove(id)
        var list = marks
        list.remove(at: index)
        var gone = missing
        gone.remove(id)
        missing = gone
        commit(list)
    }

    private func clean(_ content: MarkContent) -> MarkContent {
        var result = content
        var seen: Set<String> = []
        result.tags = content.tags.map(Self.tidy).filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        result.note = String(content.note.trimmingCharacters(in: .whitespacesAndNewlines).prefix(2000))
        result.kind = String(Self.tidy(content.kind).prefix(40))
        return result
    }

    /// A tag as it is kept: one line, no "#", not too long.
    nonisolated static func tidy(_ text: String) -> String {
        var name = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        while name.hasPrefix("#") { name.removeFirst() }
        return String(name.trimmingCharacters(in: .whitespaces).prefix(30))
    }

    // MARK: Tags

    func color(of tag: String) -> TagColor {
        tags.first { $0.name == tag }?.color ?? .gray
    }

    func count(of tag: String) -> Int {
        marks.reduce(0) { $0 + ($1.tags.contains(tag) ? 1 : 0) }
    }

    /// Kinds written before, most used first: offered again while typing.
    var kinds: [String] {
        var counts: [String: Int] = [:]
        for mark in marks where !mark.kind.isEmpty { counts[mark.kind, default: 0] += 1 }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
    }

    /// "Work" typed where "work" exists is the tag that exists.
    private func canonical(_ name: String) -> String {
        tags.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.name ?? name
    }

    private func define(_ names: [String]) {
        var list = tags
        for name in names where !list.contains(where: { $0.name == name }) {
            let used = Set(list.map(\.color))
            let color = TagColor.rotation.first { !used.contains($0) } ?? TagColor.rotation[list.count % TagColor.rotation.count]
            list.append(FileTag(name: name, color: color))
        }
        if list != tags { tags = list }
    }

    func recolor(_ tag: String, _ color: TagColor) {
        guard let index = tags.firstIndex(where: { $0.name == tag }), tags[index].color != color else { return }
        var list = tags
        list[index].color = color
        tags = list
        commit(marks)
    }

    /// Renames a tag everywhere. Renaming onto a tag that exists joins the two.
    func rename(_ tag: String, to raw: String) {
        let name = Self.tidy(raw)
        guard !name.isEmpty, name != tag, let index = tags.firstIndex(where: { $0.name == tag }) else { return }
        var definitions = tags
        let target = definitions.first { $0.name.caseInsensitiveCompare(name) == .orderedSame && $0.name != tag }?.name
        if target != nil { definitions.remove(at: index) } else { definitions[index].name = name }
        let final = target ?? name
        var list = marks
        for i in list.indices where list[i].tags.contains(tag) {
            var seen: Set<String> = []
            list[i].tags = list[i].tags.map { $0 == tag ? final : $0 }.filter { seen.insert($0).inserted }
            list[i].updatedAt = Date()
        }
        tags = definitions
        commit(list)
    }

    /// Deletes a tag everywhere; a file that had nothing else loses its mark.
    func delete(tag: String) {
        var list = marks
        for i in list.indices { list[i].tags.removeAll { $0 == tag } }
        for mark in list where mark.isBlank {
            if mayTouch(mark.path) { Self.removeStamp(from: mark.path) }
            stamped.remove(mark.id)
        }
        list.removeAll(where: \.isBlank)
        let kept = tags.filter { $0.name != tag }
        tags = kept
        commit(list)
    }

    // MARK: Files that went somewhere

    /// Looks for every marked file: one that is not where it was is followed through its bookmark, and one that
    /// cannot be found is listed as missing. Run when the tab is opened, not while hovering.
    func refreshLocations() {
        var list = marks
        var gone: Set<UUID> = []
        var changed = false
        for index in list.indices {
            let mark = list[index]
            guard mayTouch(mark.path) else { continue }
            if FileManager.default.fileExists(atPath: mark.path) { continue }
            if let data = mark.bookmark, let moved = Self.resolve(data), moved != mark.path, FileManager.default.fileExists(atPath: moved),
               !list.contains(where: { $0.path == moved }) {
                list[index].path = moved
                list[index].bookmark = Self.bookmark(moved) ?? data
                changed = true
            } else {
                gone.insert(mark.id)
            }
        }
        if gone != missing { missing = gone }
        if changed { commit(list) }
    }

    /// Takes away every mark whose file is gone.
    func removeMissing() {
        guard !missing.isEmpty else { return }
        let list = marks.filter { !missing.contains($0.id) }
        missing = []
        commit(list)
    }

    // MARK: Keeping

    private func commit(_ list: [FileMark]) {
        marks = list
        var index: [String: UUID] = [:]
        for mark in list { index[mark.path] = mark.id }
        byPath = index
        // A tag nothing carries any more is forgotten, colour and all.
        let used = Set(list.flatMap(\.tags))
        let kept = tags.filter { used.contains($0.name) }
        if kept != tags { tags = kept }
        revision += 1
        scheduleSave()
        onChange?()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let saved = try? decoder.decode(Saved.self, from: data) else { return }
        tags = saved.tags
        marks = saved.marks
        var index: [String: UUID] = [:]
        for mark in marks { index[mark.path] = mark.id }
        byPath = index
    }

    private func scheduleSave() {
        saveTask?.cancel()
        let snapshot = Saved(tags: tags, marks: marks)
        let url = fileURL
        saveTask = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            Self.write(snapshot, to: url)
        }
    }

    func flush() {
        saveTask?.cancel()
        saveTask = nil
        Self.write(Saved(tags: tags, marks: marks), to: fileURL)
    }

    nonisolated private static func write(_ snapshot: Saved, to url: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(snapshot) { try? data.write(to: url, options: .atomic) }
    }

    // MARK: The stamp on the file, and its bookmark

    nonisolated static func readStamp(_ path: String) -> UUID? {
        var buffer = [UInt8](repeating: 0, count: 64)
        let length = getxattr(path, stampName, &buffer, buffer.count, 0, 0)
        guard length > 0 else { return nil }
        return UUID(uuidString: String(decoding: buffer[0..<length], as: UTF8.self))
    }

    @discardableResult
    nonisolated static func writeStamp(_ id: UUID, to path: String) -> Bool {
        let bytes = Array(id.uuidString.utf8)
        return setxattr(path, stampName, bytes, bytes.count, 0, 0) == 0
    }

    nonisolated static func removeStamp(from path: String) {
        removexattr(path, stampName, 0)
    }

    nonisolated static func bookmark(_ path: String) -> Data? {
        try? URL(fileURLWithPath: path).bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    nonisolated static func resolve(_ bookmark: Data) -> String? {
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale) else { return nil }
        return key(url)
    }

    nonisolated static func isFolder(_ path: String) -> Bool {
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &directory), directory.boolValue else { return false }
        return !NSWorkspace.shared.isFilePackage(atPath: path)
    }
}
