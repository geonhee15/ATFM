import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The 파일 태그 tab: every file and folder that was given something, to look through, change and tidy — and the
/// switches for the card that comes up beside a file in Finder.
struct FileTagsView: View {
    let store: FileTagStore
    @Bindable var hover: FileTagHover
    let hotkeys: ToolHotkeys
    /// Opens the editor for these files.
    let edit: ([URL]) -> Void

    private enum Filter: Hashable {
        case all, starred, due, missing
        case tag(String)
    }

    @State private var search = ""
    @State private var filter: Filter = .all
    @State private var dropTargeted = false
    @State private var renaming: String?
    @State private var newName = ""
    @State private var showAll = false
    @State private var showHelp = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: 10) {
            header
            ScrollView {
                VStack(spacing: 10) {
                    if hover.isEnabled, !hover.trusted, !FileTagStore.scratch { permissionCard }
                    if store.marks.isEmpty { emptyCard } else {
                        filterCard
                        listCard
                    }
                    settingsCard
                }
                .padding(.bottom, 4)
            }
            .scrollIndicators(.never)
        }
        .padding(.horizontal, 20)
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { dropped($0) }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(Theme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay { Label("놓으면 태그를 달 수 있어요", systemImage: "tag").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.accent) }
                    .padding(.horizontal, 12)
                    .allowsHitTesting(false)
            }
        }
        .onAppear {
            hover.refresh()
            store.refreshLocations()
        }
        .onChange(of: store.revision) { if case .tag(let name) = filter, !store.tags.contains(where: { $0.name == name }) { filter = .all } }
        .alert("태그 이름 바꾸기", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("새 이름", text: $newName)
            Button("바꾸기") { if let renaming { store.rename(renaming, to: newName) }; renaming = nil }
            Button("취소", role: .cancel) { renaming = nil }
        } message: {
            Text("이 태그가 달린 모든 파일에서 바뀌어요. 이미 있는 이름으로 바꾸면 둘이 합쳐져요.")
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Text("파일 태그").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
            if !store.marks.isEmpty {
                Text("\(store.marks.count)개").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.accent)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(Theme.accent.opacity(0.14)))
            }
            Spacer()
            Button(action: pick) {
                Label("파일 고르기", systemImage: "plus").font(.system(size: 11.5, weight: .medium))
            }
            .controlSize(.small)
            .help("파일이나 폴더를 골라 태그 · 설명을 달아요. 이 탭에 끌어다 놓아도 돼요")
        }
        .padding(.horizontal, 2)
    }

    private var permissionCard: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.shield").font(.system(size: 18)).foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("마우스를 올렸을 때 보여 주려면 손쉬운 사용 권한이 필요해요").font(.system(size: 12, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                Text("Finder에게 마우스 아래의 파일이 무엇인지 묻는 데만 써요. 화면을 찍지 않아요.").font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button("설정 열기") {
                let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                _ = AXIsProcessTrustedWithOptions(options)
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") { NSWorkspace.shared.open(url) }
            }
            .controlSize(.small)
        }
        .padding(12)
        .card()
        .task {
            // Given in System Settings while this is showing: start watching without another click.
            while !Task.isCancelled, !hover.trusted {
                try? await Task.sleep(for: .seconds(2))
                hover.refresh()
            }
        }
    }

    private var emptyCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "tag").font(.system(size: 26, weight: .light)).foregroundStyle(.secondary)
            Text("아직 태그를 단 파일이 없어요").font(.system(size: 13, weight: .semibold))
            VStack(alignment: .leading, spacing: 5) {
                step("1", "Finder에서 파일이나 폴더를 **우클릭 → 서비스 → ATFM 태그 달기**")
                step("2", "또는 Finder에서 고른 다음 **\(hotkeys.combo(for: .fileTag).display)**")
                step("3", "또는 이 탭에 끌어다 놓거나 위의 **파일 고르기**")
            }
            Text("저장한 뒤 Finder에서 그 파일 위에 마우스를 잠깐 올려 두면, 이름 옆에 작은 카드로 보여요.")
                .font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
        .padding(.horizontal, 16)
        .card()
    }

    private func step(_ number: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(number).font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.accent)
                .frame(width: 16, height: 16).background(Theme.accent.opacity(0.14), in: Circle())
            Text(.init(text)).font(.system(size: 11.5)).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Finding

    private var filterCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(.secondary)
                TextField("이름 · 태그 · 설명 · 형식으로 찾기", text: $search)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(.tertiary) }.buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Theme.chipFill(scheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            FlowRow(spacing: 5) {
                filterChip(.all, "전부", nil, store.marks.count)
                let starred = store.marks.filter(\.starred).count
                if starred > 0 { filterChip(.starred, "중요", "star.fill", starred) }
                let due = store.marks.filter { $0.due != nil }.count
                if due > 0 { filterChip(.due, "기한", "calendar", due) }
                if !store.missing.isEmpty { filterChip(.missing, "없어진 파일", "questionmark.folder", store.missing.count) }
                ForEach(store.tags) { tag in
                    let chosen = filter == .tag(tag.name)
                    Button { filter = chosen ? .all : .tag(tag.name) } label: {
                        HStack(spacing: 4) {
                            Circle().fill(tag.color.color).frame(width: 6, height: 6)
                            Text(tag.name).font(.system(size: 11, weight: chosen ? .semibold : .medium)).lineLimit(1)
                            Text("\(store.count(of: tag.name))").font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(chosen ? tag.color.color.opacity(0.28) : tag.color.color.opacity(0.12), in: Capsule())
                        .overlay { Capsule().strokeBorder(chosen ? tag.color.color.opacity(0.8) : .clear, lineWidth: 1) }
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: 190)
                    .contextMenu {
                        Section("색") {
                            ForEach(TagColor.allCases) { color in
                                Button { store.recolor(tag.name, color) } label: {
                                    Label(color.title, systemImage: tag.color == color ? "checkmark.circle.fill" : "circle")
                                }
                            }
                        }
                        Divider()
                        Button { newName = tag.name; renaming = tag.name } label: { Label("이름 바꾸기…", systemImage: "pencil") }
                        Button(role: .destructive) { store.delete(tag: tag.name) } label: { Label("모든 파일에서 떼고 지우기", systemImage: "trash") }
                    }
                }
            }
            if !store.tags.isEmpty {
                Text("태그를 누르면 그 태그만 보이고, 우클릭하면 색 · 이름을 바꿀 수 있어요").font(.system(size: 10.5)).foregroundStyle(.tertiary)
            }
        }
        .padding(12)
        .card()
    }

    private func filterChip(_ value: Filter, _ title: String, _ symbol: String?, _ count: Int) -> some View {
        let chosen = filter == value
        return Button { filter = value } label: {
            HStack(spacing: 4) {
                if let symbol { Image(systemName: symbol).font(.system(size: 9.5)) }
                Text(title).font(.system(size: 11, weight: chosen ? .semibold : .medium))
                Text("\(count)").font(.system(size: 10)).foregroundStyle(chosen ? Theme.accent.opacity(0.8) : Color.secondary)
            }
            .foregroundStyle(chosen ? Theme.accent : Color.primary.opacity(0.8))
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(chosen ? Theme.accent.opacity(0.16) : Theme.chipFill(scheme), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var shown: [FileMark] {
        var list = store.marks
        switch filter {
        case .all: break
        case .starred: list = list.filter(\.starred)
        case .due: list = list.filter { $0.due != nil }.sorted { ($0.due ?? .distantFuture) < ($1.due ?? .distantFuture) }
        case .missing: list = list.filter { store.missing.contains($0.id) }
        case .tag(let name): list = list.filter { $0.tags.contains(name) }
        }
        let typed = search.trimmingCharacters(in: .whitespaces).lowercased()
        if !typed.isEmpty {
            list = list.filter { mark in
                mark.name.lowercased().contains(typed) || mark.note.lowercased().contains(typed) || mark.kind.lowercased().contains(typed)
                    || mark.tags.contains { $0.lowercased().contains(typed) }
            }
        }
        if filter != .due { list.sort { $0.starred != $1.starred ? $0.starred : $0.updatedAt > $1.updatedAt } }
        return list
    }

    // MARK: The list

    private var listCard: some View {
        let list = shown
        let visible = showAll ? list : Array(list.prefix(30))
        return VStack(alignment: .leading, spacing: 0) {
            if list.isEmpty {
                Text("여기에 맞는 파일이 없어요").font(.system(size: 12)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 18)
            }
            ForEach(Array(visible.enumerated()), id: \.element.id) { index, mark in
                if index > 0 { Divider().padding(.leading, 46) }
                FileMarkRow(mark: mark, missing: store.missing.contains(mark.id), color: { store.color(of: $0) },
                            edit: { edit([URL(fileURLWithPath: mark.path)]) },
                            reveal: { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: mark.path)]) },
                            open: { NSWorkspace.shared.open(URL(fileURLWithPath: mark.path)) },
                            star: { store.update(mark.id) { $0.starred.toggle() } },
                            remove: { store.remove(mark.id) },
                            pick: { filter = .tag($0) })
            }
            if list.count > visible.count {
                Divider()
                Button("나머지 \(list.count - visible.count)개 더 보기") { showAll = true }
                    .buttonStyle(.plain).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Theme.accent)
                    .frame(maxWidth: .infinity).padding(.vertical, 9)
            }
            if filter == .missing, !store.missing.isEmpty {
                Divider()
                HStack {
                    Text("파일을 지웠거나, 연결이 끊긴 디스크에 있어요.").font(.system(size: 11)).foregroundStyle(.secondary)
                    Spacer()
                    Button("없어진 것 모두 정리") { store.removeMissing(); filter = .all }.controlSize(.small)
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
            }
        }
        .card()
    }

    // MARK: Settings

    private var settingsCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsRow(title: "마우스를 올리면 보여 주기", subtitle: hover.isEnabled ? hoverState : "Finder에서 파일 옆에 카드를 띄우지 않아요") {
                Toggle("", isOn: $hover.isEnabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            if hover.isEnabled {
                Divider().padding(.horizontal, 12)
                SettingsRow(title: "올려 둔 뒤 뜨기까지", subtitle: String(format: "%.1f초 멈춰 있으면 떠요", hover.delay)) {
                    Slider(value: $hover.delay, in: 0.2...1.2, step: 0.1).frame(width: 120).controlSize(.small)
                }
            }
            Divider().padding(.horizontal, 12)
            HotkeyRow(action: .fileTag, hotkeys: hotkeys)
            if let message = hotkeys.message, hotkeys.recording == nil {
                Text(message).font(.system(size: 10.5)).foregroundStyle(.orange).padding(.horizontal, 14).padding(.bottom, 8)
            }
            Divider().padding(.horizontal, 12)
            Button { withAnimation(.snappy(duration: 0.2)) { showHelp.toggle() } } label: {
                HStack {
                    Text("우클릭 메뉴에 안 보일 때").font(.system(size: 13))
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary).rotationEffect(.degrees(showHelp ? 90 : 0))
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if showHelp {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Finder에서 파일을 우클릭하면 맨 아래 **서비스**(또는 빠른 동작 아래)에 ATFM 태그 달기 · ATFM 설명 쓰기 · ATFM 중요 표시가 있어요.")
                    Text("안 보이면 **시스템 설정 → 키보드 → 키보드 단축키 → 서비스 → 파일 및 폴더**에서 ATFM 항목을 켜 주세요. 거기서 단축키도 붙일 수 있어요.")
                    Button("키보드 설정 열기") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") { NSWorkspace.shared.open(url) }
                    }
                    .controlSize(.small)
                    .padding(.top, 2)
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .padding(.bottom, 12)
            }
        }
        .card()
    }

    private var hoverState: String {
        if FileTagStore.scratch { return "Finder에서 파일 이름 옆에 작은 카드로 보여요" }
        if !hover.trusted { return "손쉬운 사용 권한이 있어야 해요" }
        return store.marks.isEmpty ? "태그를 단 파일이 생기면 켜져요" : "Finder에서 파일 이름 옆에 작은 카드로 보여요"
    }

    // MARK: Adding

    private func pick() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "태그 달기"
        panel.message = "태그 · 설명을 달 파일이나 폴더를 골라 주세요"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        edit(panel.urls)
    }

    private func dropped(_ providers: [NSItemProvider]) -> Bool {
        let wanted = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !wanted.isEmpty else { return false }
        let group = DispatchGroup()
        let box = URLBox()
        for provider in wanted {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                if let url, url.isFileURL { box.add(url) }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            let urls = box.urls
            if !urls.isEmpty { edit(urls) }
        }
        return true
    }
}

/// Collects what was dropped, from whichever thread it arrives on.
private final class URLBox: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [URL] = []
    func add(_ url: URL) { lock.lock(); list.append(url); lock.unlock() }
    var urls: [URL] { lock.lock(); defer { lock.unlock() }; return list }
}

/// One marked file in the list.
private struct FileMarkRow: View {
    let mark: FileMark
    let missing: Bool
    let color: (String) -> TagColor
    let edit: () -> Void
    let reveal: () -> Void
    let open: () -> Void
    let star: () -> Void
    let remove: () -> Void
    let pick: (String) -> Void

    @State private var hovered = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: missing ? "questionmark.folder" : mark.isFolder ? "folder.fill" : "doc.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(missing ? Color.secondary : (mark.color?.color ?? Theme.accent))
                    .frame(width: 28, height: 28)
                    .background((mark.color?.color ?? Theme.accent).opacity(missing ? 0.06 : 0.13), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                if mark.starred {
                    Image(systemName: "star.fill").font(.system(size: 8.5)).foregroundStyle(.yellow)
                        .padding(1.5).background(Color(nsColor: .windowBackgroundColor), in: Circle()).offset(x: 4, y: 4)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(mark.name).font(.system(size: 12.5, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(missing ? Color.secondary : Color.primary)
                    if missing { Text("찾을 수 없음").font(.system(size: 10, weight: .medium)).foregroundStyle(.orange) }
                }
                Text(mark.place).font(.system(size: 10.5)).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.head)
                let badges = MarkBadges(content: mark.content)
                if !badges.isEmpty { badges }
                if !mark.tags.isEmpty {
                    FlowRow(spacing: 4) {
                        ForEach(mark.tags, id: \.self) { tag in
                            Button { pick(tag) } label: { TagChip(name: tag, color: color(tag), size: 10.5) }.buttonStyle(.plain)
                        }
                    }
                }
                if !mark.note.isEmpty {
                    Text(mark.note).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if hovered {
                HStack(spacing: 2) {
                    iconButton("pencil", "고치기", edit)
                    if !missing { iconButton("folder", "Finder에서 보기", reveal) }
                    iconButton("trash", "표시 지우기 (파일은 그대로)", remove)
                }
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(hovered ? Theme.hoverFill(scheme) : .clear)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture(count: 2, perform: edit)
        .contextMenu {
            Button { edit() } label: { Label("태그 · 설명 고치기…", systemImage: "pencil") }
            Button { star() } label: { Label(mark.starred ? "중요 표시 떼기" : "중요 표시", systemImage: mark.starred ? "star.slash" : "star") }
            if !missing {
                Divider()
                Button { open() } label: { Label("열기", systemImage: "arrow.up.forward.app") }
                Button { reveal() } label: { Label("Finder에서 보기", systemImage: "folder") }
            }
            Divider()
            Button(role: .destructive) { remove() } label: { Label("표시 지우기 (파일은 그대로)", systemImage: "trash") }
        }
    }

    private func iconButton(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11.5, weight: .medium)).foregroundStyle(.secondary)
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
