import SwiftUI
import Observation

/// The tabs, sorted into a handful of named groups so that nobody has to learn 27 icons by heart.
/// 설정 has no group: it lives on the button at the bottom of the bubble.
enum TabGroup: String, CaseIterable, Identifiable {
    case favorites, keep, lookup, mac, screen, media, connect

    var id: String { rawValue }

    var title: String {
        switch self {
        case .favorites: return "즐겨찾기"
        case .keep: return "기록"
        case .lookup: return "도구"
        case .mac: return "맥"
        case .screen: return "화면"
        case .media: return "미디어"
        case .connect: return "AI·폰"
        }
    }

    /// The tabs that live here, in the order they are shown (favorites are the user's own, see `TabShelf`).
    var members: [AppTab] {
        switch self {
        case .favorites: return []
        case .keep: return [.clipboard, .checklist, .notes, .dates, .files]
        case .lookup: return [.dictionary, .calculator, .translate, .timers]
        case .mac: return [.system, .network, .awake, .actions]
        case .screen: return [.tools, .privacy, .autoclick, .autoscroll]
        case .media: return [.player, .sound, .audio, .convert, .cctv]
        case .connect: return [.ai, .ideas, .assistant, .phone]
        }
    }

    static let fixed: [TabGroup] = [.keep, .lookup, .mac, .screen, .media, .connect]

    static func home(of tab: AppTab) -> TabGroup? { fixed.first { $0.members.contains(tab) } }
}

extension AppTab {
    /// The name under the icon: short enough for a narrow cell.
    var short: String {
        switch self {
        case .privacy: return "프라이버시"
        case .audio: return "오디오 편집"
        case .player: return "플레이어"
        case .ideas: return "아이디어"
        case .assistant: return "Assistant"
        default: return title
        }
    }
}

/// The user's favorite tabs (right-click a tab), kept in the order they were added.
@MainActor
@Observable
final class TabShelf {
    static let shared = TabShelf()
    static let most = 6
    private static let key = "tabFavorites"

    private(set) var favorites: [AppTab]
    /// For pictures (ATFM_DEBUG_TABS): the group to show as if the pointer were on it.
    @ObservationIgnored let debugBrowsing: TabGroup?
    @ObservationIgnored private let persists: Bool

    private init() {
        // ATFM_DEBUG_TABS="fav=clipboard,phone;browse=media": made-up favorites for pictures, never saved.
        if let words = ProcessInfo.processInfo.environment["ATFM_DEBUG_TABS"] {
            var favorites: [AppTab] = [], browsing: TabGroup?
            for part in words.split(separator: ";") {
                let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
                guard pair.count == 2 else { continue }
                if pair[0] == "fav" { favorites = pair[1].split(separator: ",").compactMap { AppTab(rawValue: String($0)) } }
                if pair[0] == "browse" { browsing = TabGroup(rawValue: pair[1]) }
            }
            self.favorites = Array(favorites.prefix(Self.most))
            debugBrowsing = browsing
            persists = false
        } else {
            let stored = UserDefaults.standard.stringArray(forKey: Self.key) ?? []
            favorites = Array(stored.compactMap { AppTab(rawValue: $0) }.filter { $0 != .settings }.prefix(Self.most))
            debugBrowsing = nil
            persists = true
        }
    }

    func has(_ tab: AppTab) -> Bool { favorites.contains(tab) }
    var isFull: Bool { favorites.count >= Self.most }

    func toggle(_ tab: AppTab) {
        if let index = favorites.firstIndex(of: tab) {
            favorites.remove(at: index)
        } else if !isFull, tab != .settings {
            favorites.append(tab)
        }
        if persists { UserDefaults.standard.set(favorites.map(\.rawValue), forKey: Self.key) }
    }

    func tabs(in group: TabGroup) -> [AppTab] { group == .favorites ? favorites : group.members }
}

/// Two rows in one card: the names of the groups, and under them the tabs of one group with their names.
/// Putting the pointer on a group shows its tabs right away, so every tab is still one click away.
struct TabBar: View {
    @Binding var selection: AppTab
    var openPalette: (() -> Void)?

    @State private var shelf = TabShelf.shared
    /// The group whose tabs are shown while nothing else is being looked at: where the current tab was picked.
    @State private var home: TabGroup = .keep
    /// A group the user is looking into without having picked a tab there (pointer on its name, or a click).
    @State private var browsing: TabGroup?
    @State private var pending: Task<Void, Never>?
    @State private var hoveredTab: AppTab?
    @State private var hoveredGroup: TabGroup?
    @AppStorage("tabHoverOpens") private var hoverOpens = true
    @Environment(\.colorScheme) private var scheme

    private var groups: [TabGroup] { (shelf.favorites.isEmpty ? [] : [.favorites]) + TabGroup.fixed }
    private var shown: TabGroup {
        let wanted = shelf.debugBrowsing ?? browsing ?? home
        return groups.contains(wanted) ? wanted : (TabGroup.home(of: selection) ?? .keep)
    }

    var body: some View {
        VStack(spacing: 3) {
            HStack(spacing: 2) {
                ForEach(groups) { group in groupChip(group) }
                if let openPalette {
                    Button(action: openPalette) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 26, height: 26)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("한 줄로 찾기 (명령 팔레트)")
                    .accessibilityLabel("명령 팔레트 열기")
                }
            }
            Rectangle()
                .fill(Theme.cardStroke(scheme))
                .frame(height: 1)
                .padding(.horizontal, 6)
            HStack(spacing: 2) {
                ForEach(shelf.tabs(in: shown)) { tab in tabCell(tab) }
            }
            .id(shown)
            .transition(.opacity)
        }
        .padding(4)
        .card(radius: 14)
        .onHover { inside in
            // Leaving the bar without picking anything: go back to where the current tab lives.
            if !inside { settle(after: 0.45) }
        }
        .onAppear { home = TabGroup.home(of: selection) ?? home }
        .onChange(of: selection) { _, tab in
            // Picked somewhere else (the palette, a shortcut, the 설정 button): follow it, unless it is already on show.
            if !shelf.tabs(in: home).contains(tab), let group = TabGroup.home(of: tab) { home = group }
            browsing = nil
        }
        .onChange(of: shelf.favorites) { _, favorites in
            if favorites.isEmpty, home == .favorites { home = TabGroup.home(of: selection) ?? .keep }
        }
    }

    private func groupChip(_ group: TabGroup) -> some View {
        let holdsCurrent = shelf.tabs(in: group).contains(selection) && (group == home || !shelf.tabs(in: home).contains(selection))
        let isShown = group == shown
        return Button {
            pending?.cancel()
            withAnimation(.snappy(duration: 0.18)) { browsing = group }
        } label: {
            Group {
                if group == .favorites {
                    Image(systemName: "star.fill").font(.system(size: 10.5, weight: .semibold))
                } else {
                    Text(group.title)
                        .font(.system(size: 11.5, weight: isShown || holdsCurrent ? .semibold : .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            .foregroundStyle(holdsCurrent ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(isShown ? .primary : .secondary))
            .frame(maxWidth: group == .favorites ? 26 : .infinity)
            .frame(height: 26)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isShown ? (holdsCurrent ? Theme.accent.opacity(0.16) : Theme.chipFill(scheme))
                          : (hoveredGroup == group ? Theme.hoverFill(scheme) : Color.clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            hoveredGroup = inside ? group : (hoveredGroup == group ? nil : hoveredGroup)
            guard hoverOpens else { return }
            pending?.cancel()
            guard inside, group != shown else { return }
            // A short wait, so that sweeping across the names on the way down to a tab does not flip the row.
            pending = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(110))
                guard !Task.isCancelled else { return }
                withAnimation(.snappy(duration: 0.18)) { browsing = group }
            }
        }
        .help(group == .favorites ? "즐겨찾기 — 탭을 우클릭해서 넣고 뺍니다" : shelf.tabs(in: group).map(\.title).joined(separator: " · "))
        .accessibilityLabel(group.title)
    }

    private func tabCell(_ tab: AppTab) -> some View {
        let isCurrent = selection == tab
        return Button {
            pending?.cancel()
            home = shown
            browsing = nil
            withAnimation(.snappy(duration: 0.2)) { selection = tab }
        } label: {
            VStack(spacing: 3) {
                Image(systemName: tab.icon)
                    .font(.system(size: 15, weight: .medium))
                    .frame(height: 18)
                Text(tab.short)
                    .font(.system(size: 10, weight: isCurrent ? .semibold : .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .foregroundStyle(isCurrent ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(hoveredTab == tab ? .primary : .secondary))
            .padding(.horizontal, 2)
            .frame(maxWidth: .infinity)
            .frame(height: 46)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isCurrent ? Theme.accent.opacity(0.16) : (hoveredTab == tab ? Theme.hoverFill(scheme) : Color.clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in hoveredTab = inside ? tab : (hoveredTab == tab ? nil : hoveredTab) }
        .help(tab.title)
        .accessibilityLabel(tab.title)
        .contextMenu {
            if shelf.has(tab) {
                Button("즐겨찾기에서 빼기") { shelf.toggle(tab) }
            } else {
                Button("즐겨찾기에 넣기") { shelf.toggle(tab) }.disabled(shelf.isFull)
                if shelf.isFull { Text("즐겨찾기는 \(TabShelf.most)개까지") }
            }
        }
    }

    private func settle(after seconds: Double) {
        pending?.cancel()
        guard browsing != nil else { return }
        pending = Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            withAnimation(.snappy(duration: 0.18)) { browsing = nil }
        }
    }
}
