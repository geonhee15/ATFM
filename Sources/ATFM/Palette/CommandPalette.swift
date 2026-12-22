import Foundation
import Observation

/// 명령 팔레트: one line that finds every tab, runs the things that need no tab, and looks through what is kept —
/// copied texts, notes, things to do. It only decides what to show and what was chosen; the window is
/// PalettePanelController's and the doing is AppDelegate's.
@MainActor
@Observable
final class CommandPalette {
    /// A run on scratch data never writes what was used into the real settings.
    nonisolated static let scratch = ProcessInfo.processInfo.environment["ATFM_DEBUG_DATA_DIR"] != nil
    private static let usageKey = "paletteUsage"
    static let rowLimit = 30

    var query = "" {
        didSet { if query != oldValue { refresh() } }
    }
    private(set) var results: [PaletteItem] = []
    private(set) var selection = 0
    private(set) var isOpen = false
    /// Goes up with every opening: the field takes the keyboard again.
    private(set) var openings = 0
    /// How many of the rows are "used lately" when nothing is typed.
    private(set) var recentCount = 0

    /// The app's state, read when the palette opens.
    @ObservationIgnored var world: () -> PaletteWorld = { PaletteWorld() }
    /// Does it. Called after the palette is closed.
    @ObservationIgnored var perform: (PaletteAction) -> Void = { _ in }
    /// Takes the window away.
    @ObservationIgnored var dismiss: () -> Void = {}
    @ObservationIgnored var trace: ((String) -> Void)?

    @ObservationIgnored private var state = PaletteWorld()
    @ObservationIgnored private var commands: [Entry] = []
    @ObservationIgnored private var kept: Kept?
    @ObservationIgnored private var usage: [String: Use]
    @ObservationIgnored private let remembers: Bool

    private struct Entry {
        let item: PaletteItem
        let title: PaletteKey
        let keywords: [PaletteKey]
    }

    /// The things kept, made ready for searching the first time something is typed.
    private struct Kept {
        var clips: [(ClipItem, PaletteKey)]
        var notes: [(QuickNote, PaletteKey)]
        var todos: [(ChecklistItem, PaletteKey)]
    }

    struct Use: Codable {
        var count: Int
        var last: Date
    }

    init(remembers: Bool = !CommandPalette.scratch) {
        self.remembers = remembers
        if remembers, let data = UserDefaults.standard.data(forKey: Self.usageKey), let stored = try? JSONDecoder().decode([String: Use].self, from: data) {
            usage = stored
        } else {
            usage = [:]
        }
    }

    // MARK: Opening and closing

    func open() {
        state = world()
        commands = PaletteCatalog.commands(state).map { Entry(item: $0, title: PaletteKey($0.title), keywords: $0.keywords.map { PaletteKey($0) }) }
        kept = nil
        isOpen = true
        openings += 1
        if query.isEmpty { refresh() } else { query = "" }
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        kept = nil
        dismiss()
    }

    // MARK: Moving and choosing

    func move(_ by: Int) {
        guard !results.isEmpty else { return }
        selection = (selection + by + results.count) % results.count
    }

    func select(_ index: Int) {
        guard results.indices.contains(index) else { return }
        selection = index
    }

    var selected: PaletteItem? { results.indices.contains(selection) ? results[selection] : nil }

    /// Enter: the chosen row. The palette goes first, then the thing is done.
    func run(_ item: PaletteItem? = nil) {
        guard let item = item ?? selected else { return }
        if item.counts { markUsed(item.id) }
        trace?("run \(item.id) → \(item.action)")
        let action = item.action
        close()
        perform(action)
    }

    private func markUsed(_ id: String) {
        var use = usage[id] ?? Use(count: 0, last: Date())
        use.count += 1
        use.last = Date()
        usage[id] = use
        guard remembers, let data = try? JSONEncoder().encode(usage) else { return }
        UserDefaults.standard.set(data, forKey: Self.usageKey)
    }

    func forgetUsage() {
        usage = [:]
        if remembers { UserDefaults.standard.removeObject(forKey: Self.usageKey) }
        if isOpen { refresh() }
    }

    var hasUsage: Bool { !usage.isEmpty }

    // MARK: Finding

    private func refresh() {
        let asked = PaletteQuery(query)
        selection = 0
        guard !asked.isEmpty else {
            // Nothing typed: what was used lately, then everything in order.
            let recent = commands.filter { usage[$0.item.id] != nil }
                .sorted { (usage[$0.item.id]?.last ?? .distantPast) > (usage[$1.item.id]?.last ?? .distantPast) }
                .prefix(5).map(\.item)
            let ids = Set(recent.map(\.id))
            recentCount = recent.count
            results = recent + commands.map(\.item).filter { !ids.contains($0.id) }
            return
        }
        recentCount = 0
        var ranked: [(item: PaletteItem, score: Int)] = []
        var actions: [PaletteAction] = []

        // What the line asks for by itself comes first.
        let parsed = PaletteCatalog.parsed(asked.text, world: state)
        for (index, item) in parsed.enumerated() {
            ranked.append((item, 400 - index))
            actions.append(item.action)
        }
        let now = Date()
        for entry in commands {
            let found = PaletteMatch.score(asked, title: entry.title, keywords: entry.keywords)
            guard found > 0, !actions.contains(entry.item.action) else { continue }
            var score = found + (entry.item.kind == .tab ? 22 : 20)
            if let use = usage[entry.item.id] {
                score += min(use.count, 8) * 2 + (now.timeIntervalSince(use.last) < 7 * 86_400 ? 4 : 0)
            }
            ranked.append((entry.item, score))
        }

        // Then what is kept: the best few of each. Where in the text the words were found counts for little here
        // (a long copied text is no worse than a short one), so things to do come first, then notes, then what
        // was copied, newest first — and a command of the same name still comes before all of them.
        func keptScore(_ found: Int, _ kind: Int) -> Int { 60 + found / 5 + kind }
        let kept = self.kept ?? index()
        self.kept = kept
        var todos: [(PaletteItem, Int)] = []
        for (todo, key) in kept.todos {
            let found = max(PaletteMatch.score(asked, content: key), PaletteMatch.initials(asked.key, in: key))
            if found > 0 { todos.append((PaletteCatalog.item(for: todo, now: now), keptScore(found, todo.isDone ? 10 : 16))) }
        }
        var notes: [(PaletteItem, Int)] = []
        for (note, key) in kept.notes {
            let found = PaletteMatch.score(asked, content: key)
            if found > 0 { notes.append((PaletteCatalog.item(for: note, around: asked), keptScore(found, 8))) }
        }
        var clips: [(PaletteItem, Int)] = []
        if asked.key.units.count >= 2 {                         // one key finds half of everything ever copied
            for (clip, key) in kept.clips {
                let found = PaletteMatch.score(asked, content: key)
                if found > 0 { clips.append((PaletteCatalog.item(for: clip, now: now), keptScore(found, 0))) }
                if clips.count >= 200 { break }                 // newest first: enough to pick the best from
            }
        }
        func best(_ list: [(PaletteItem, Int)], _ limit: Int) -> [(PaletteItem, Int)] {
            Array(list.enumerated().sorted { $0.element.1 != $1.element.1 ? $0.element.1 > $1.element.1 : $0.offset < $1.offset }.prefix(limit).map(\.element))
        }
        ranked += best(todos, 4).map { (item: $0.0, score: $0.1) }
        ranked += best(notes, 4).map { (item: $0.0, score: $0.1) }
        ranked += best(clips, 6).map { (item: $0.0, score: $0.1) }

        var sorted = ranked.enumerated().sorted { $0.element.score != $1.element.score ? $0.element.score > $1.element.score : $0.offset < $1.offset }.map(\.element.item)
        if sorted.count > Self.rowLimit - 4 { sorted = Array(sorted.prefix(Self.rowLimit - 4)) }
        // A line that asks for nothing by itself can still be put somewhere: last, below whatever it found.
        if parsed.isEmpty { sorted += PaletteCatalog.fallbacks(asked.text) }
        results = sorted
    }

    private func index() -> Kept {
        let todos = state.todos.filter { !$0.isArchived }.map { ($0, PaletteKey($0.text, limit: 200)) }
        let notes = state.notes.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.map { ($0, PaletteKey($0.text, limit: 3000)) }
        let clips = state.clips.prefix(1500).filter { !$0.text.isEmpty }.map { ($0, PaletteKey($0.text, limit: 300)) }
        return Kept(clips: clips, notes: notes, todos: todos)
    }

    /// For the probe: the commands as they would be listed for this state, without a window.
    func debugOpen(with world: PaletteWorld) {
        self.world = { world }
        open()
    }
}

extension PaletteAction: CustomStringConvertible {
    var description: String {
        switch self {
        case .openTab(let tab): return "openTab(\(tab.rawValue))"
        case .openSection(let tab, let section): return "openSection(\(tab.rawValue), \(section))"
        case .startTimer(let seconds): return "startTimer(\(Int(seconds)))"
        case .timerStart: return "timerStart"
        case .timerPause: return "timerPause"
        case .timerReset: return "timerReset"
        case .timerAddMinute: return "timerAddMinute"
        case .stopwatchToggle: return "stopwatchToggle"
        case .stopwatchReset: return "stopwatchReset"
        case .keepAwake(let on): return "keepAwake(\(on))"
        case .batteryBar(let on): return "batteryBar(\(on))"
        case .captureText: return "captureText"
        case .pickColor: return "pickColor"
        case .assistantHelp: return "assistantHelp"
        case .assistantWatch(let on): return "assistantWatch(\(on))"
        case .chatPrivacy(let on): return "chatPrivacy(\(on))"
        case .autoClick(let on): return "autoClick(\(on))"
        case .autoScroll(let on): return "autoScroll(\(on))"
        case .lockScreen: return "lockScreen"
        case .screenSaver: return "screenSaver"
        case .sleepDisplay: return "sleepDisplay"
        case .keyboardBacklight(let on): return "keyboardBacklight(\(on))"
        case .hiddenFiles(let on): return "hiddenFiles(\(on))"
        case .desktopIcons(let hidden): return "desktopIcons(hidden: \(hidden))"
        case .ejectAll: return "ejectAll"
        case .appearance(let mode): return "appearance(\(mode.rawValue))"
        case .theme(let theme): return "theme(\(theme.rawValue))"
        case .playPause: return "playPause"
        case .nextTrack: return "nextTrack"
        case .previousTrack: return "previousTrack"
        case .miniPlayer(let on): return "miniPlayer(\(on))"
        case .mute(let on): return "mute(\(on))"
        case .speedTest: return "speedTest"
        case .tagFiles: return "tagFiles"
        case .phoneLink(let on): return "phoneLink(\(on))"
        case .phoneRing: return "phoneRing"
        case .newNote(let text): return "newNote(\"\(text)\")"
        case .addTodo(let text, let someday): return "addTodo(\"\(text)\"\(someday ? ", someday" : ""))"
        case .toggleTodo: return "toggleTodo"
        case .openNote: return "openNote"
        case .copyClip(let id): return "copyClip(\(id))"
        case .copyText(let text): return "copyText(\"\(text)\")"
        case .tell(let text): return "tell(\"\(text)\")"
        case .lookUp(let text): return "lookUp(\"\(text)\")"
        case .translate(let text): return "translate(\"\(text)\")"
        case .askAI(let text): return "askAI(\"\(text)\")"
        case .quit: return "quit"
        }
    }
}
