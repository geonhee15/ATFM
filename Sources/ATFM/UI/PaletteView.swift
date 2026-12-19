import SwiftUI

/// The palette's card: the line to type in, what it found, and a line of hints.
struct PaletteView: View {
    @Bindable var palette: CommandPalette
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool
    @State private var lastMouse = NSEvent.mouseLocation

    private let radius: CGFloat = 16

    var body: some View {
        card
            .frame(width: PalettePanelController.width)
            .fixedSize(horizontal: false, vertical: true)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .background(Color(nsColor: .windowBackgroundColor).opacity(scheme == .dark ? 0.4 : 0.5), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .background(CardGlass(radius: radius))
            .background {
                // The shadow only, cut out under the card: it must not darken the glass.
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(.black)
                    .shadow(color: .black.opacity(scheme == .dark ? 0.6 : 0.3), radius: 22, y: 10)
                    .mask {
                        Rectangle().padding(-PalettePanelController.margin)
                            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).blendMode(.destinationOut))
                            .compositingGroup()
                    }
            }
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(scheme == .dark ? 0.18 : 0.1), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .padding(PalettePanelController.margin)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .onChange(of: palette.openings, initial: true) { _, _ in
                focused = true
                lastMouse = NSEvent.mouseLocation
            }
    }

    private var card: some View {
        VStack(spacing: 0) {
            field
            Divider().opacity(0.7)
            if palette.results.isEmpty {
                Text("찾은 것이 없어요")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: PalettePanelController.rowHeight * 1.4)
            } else {
                list
            }
            Divider().opacity(0.7)
            hints
        }
    }

    private var field: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(.secondary)
            TextField("탭 · 동작 · 클립보드 · 메모 · 할 일 찾기", text: $palette.query)
                .textFieldStyle(.plain)
                .font(.system(size: 20))
                .focused($focused)
                .onSubmit { palette.run() }
            if !palette.query.isEmpty {
                Button { palette.query = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 15)).foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("지우기")
            }
        }
        .padding(.horizontal, 20)
        .frame(height: 58)
    }

    private var showsRecent: Bool { palette.query.isEmpty && palette.recentCount > 0 }

    private var listHeight: CGFloat {
        let rows = CGFloat(palette.results.count) * PalettePanelController.rowHeight
        let headers: CGFloat = showsRecent ? 2 * 26 : 0
        return min(rows + headers + 12, CGFloat(PalettePanelController.visibleRows) * PalettePanelController.rowHeight + 34)
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(palette.results.enumerated()), id: \.element.id) { index, item in
                        if showsRecent, index == 0 { header("최근에 쓴 것") }
                        if showsRecent, index == palette.recentCount { header("전부") }
                        PaletteRow(item: item, isSelected: index == palette.selection)
                            .id(item.id)
                            .onHover { inside in
                                // Only a mouse that moved chooses: rows sliding under a resting one do not.
                                let now = NSEvent.mouseLocation
                                guard inside, now != lastMouse else { return }
                                lastMouse = now
                                palette.select(index)
                            }
                            .onTapGesture { palette.run(item) }
                    }
                }
                .padding(.vertical, 6)
            }
            .frame(height: listHeight)
            .onChange(of: palette.selection) { _, selection in
                guard palette.results.indices.contains(selection) else { return }
                proxy.scrollTo(palette.results[selection].id)
            }
            .onChange(of: palette.query) { _, _ in
                if let first = palette.results.first { proxy.scrollTo(first.id, anchor: .top) }
            }
        }
    }

    private func header(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .frame(height: 26)
    }

    private var hints: some View {
        HStack(spacing: 14) {
            hint("↑↓", "이동")
            hint("↩", "실행")
            hint("esc", "닫기")
            Spacer(minLength: 8)
            Text(palette.query.isEmpty ? "타이머 25분 · 할 일 우유 사기 · 12×3 · ㅋㄹㅂㄷ" : "\(palette.results.count)개")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .padding(.horizontal, 18)
        .frame(height: 30)
    }

    private func hint(_ key: String, _ what: String) -> some View {
        HStack(spacing: 5) {
            Text(key)
                .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                .padding(.horizontal, 5)
                .frame(minWidth: 18, minHeight: 17)
                .background(RoundedRectangle(cornerRadius: 4.5, style: .continuous).fill(Theme.chipFill(scheme)))
            Text(what).font(.system(size: 11))
        }
        .foregroundStyle(.secondary)
    }
}

private struct PaletteRow: View {
    let item: PaletteItem
    let isSelected: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: item.symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(isSelected ? Theme.accent : Color.secondary)
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(isSelected ? Theme.accent.opacity(0.16) : Theme.chipFill(scheme)))
            VStack(alignment: .leading, spacing: 1.5) {
                Text(item.title)
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let subtitle = item.subtitle {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 10)
            Text(item.kind.label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(Capsule().fill(Theme.chipFill(scheme)))
            if isSelected {
                Image(systemName: "return")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.accent)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: PalettePanelController.rowHeight - 4)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(isSelected ? Theme.accent.opacity(0.13) : Color.clear))
        .padding(.horizontal, 8)
        .frame(height: PalettePanelController.rowHeight)
        .contentShape(Rectangle())
    }
}
