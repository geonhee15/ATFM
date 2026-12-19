import SwiftUI

/// The editor card: tags, a description, a colour, a kind, where it stands and when it is due — for one file or
/// for several at once.
struct FileTagEditorView: View {
    let session: FileTagEditSession
    let store: FileTagStore
    let save: () -> Void
    let cancel: () -> Void
    let clear: () -> Void
    /// The card's own height, whenever it changes: the window follows it.
    let resized: (CGFloat) -> Void

    @Environment(\.colorScheme) private var scheme
    @FocusState private var focus: Field?
    private enum Field { case tags, note, kind }
    private let radius: CGFloat = 14

    var body: some View {
        @Bindable var session = session
        VStack(alignment: .leading, spacing: 12) {
            header
            section("태그") {
                VStack(alignment: .leading, spacing: 7) {
                    if !session.content.tags.isEmpty {
                        TagFlow(maxWidth: FileTagEditorController.width - 32) {
                            ForEach(session.content.tags, id: \.self) { tag in
                                TagChip(name: tag, color: store.color(of: tag), size: 12) { session.remove(tag: tag) }
                            }
                        }
                    }
                    TextField("태그를 적고 Enter · 쉼표로 여러 개", text: $session.tagDraft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .focused($focus, equals: .tags)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(Theme.chipFill(scheme), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .onSubmit { if session.tagDraft.trimmingCharacters(in: .whitespaces).isEmpty { save() } else { session.commitDraft(); focus = .tags } }
                        .onChange(of: session.tagDraft) { _, typed in if typed.contains(",") || typed.contains("，") { session.commitDraft() } }
                    let offered = suggestions
                    if !offered.isEmpty {
                        TagFlow(maxWidth: FileTagEditorController.width - 32) {
                            ForEach(offered) { tag in
                                Button { session.add(tag: tag.name); session.tagDraft = "" } label: {
                                    TagChip(name: tag.name, color: tag.color, size: 11).opacity(0.8)
                                }
                                .buttonStyle(.plain)
                                .help("이 태그 달기")
                            }
                        }
                    }
                }
            }
            section("설명") {
                TextField("이 파일이 무엇인지, 왜 두었는지", text: $session.content.note, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .lineLimit(2...5)
                    .focused($focus, equals: .note)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(Theme.chipFill(scheme), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .onSubmit(save)
            }
            section("색상") { colors }
            section("형식") {
                HStack(spacing: 6) {
                    TextField("예: 과제, 계약서, 참고 자료", text: $session.content.kind)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .focused($focus, equals: .kind)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(Theme.chipFill(scheme), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .onSubmit(save)
                    // Kinds written before, to pick instead of typing.
                    ForEach(kindSuggestions, id: \.self) { kind in
                        Button(kind) { session.content.kind = kind }
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Theme.chipFill(scheme), in: Capsule())
                            .fixedSize()
                    }
                }
            }
            section("상태") { statuses }
            section("기한") { due }
            Divider().padding(.horizontal, -16)
            footer
        }
        .padding(16)
        .frame(width: FileTagEditorController.width, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))       // before the backing: glass must not be drawn through a mask
        .background(CardGlass(radius: radius, wash: scheme == .dark ? 0.4 : 0.5))
        .overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.primary.opacity(scheme == .dark ? 0.16 : 0.09), lineWidth: 1)
        }
        .background {
            GeometryReader { geometry in
                Color.clear.onChange(of: geometry.size.height, initial: true) { _, height in resized(height) }
            }
        }
        .onChange(of: session.focusRequests, initial: true) { focus = session.focus == .note ? .note : .tags }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: session.urls.count > 1 ? "doc.on.doc" : "tag")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Theme.accent)
                .frame(width: 30, height: 30)
                .background(Theme.accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(session.title).font(.system(size: 13.5, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text(session.place).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
            Spacer(minLength: 6)
            Button { session.content.starred.toggle() } label: {
                Image(systemName: session.content.starred ? "star.fill" : "star")
                    .font(.system(size: 15))
                    .foregroundStyle(session.content.starred ? Color.yellow : Color.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(session.content.starred ? "중요 표시 떼기" : "중요 표시")
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            content()
        }
    }

    private var colors: some View {
        HStack(spacing: 5) {
            colorDot(nil)
            ForEach(TagColor.allCases) { colorDot($0) }
        }
    }

    private func colorDot(_ color: TagColor?) -> some View {
        let chosen = session.content.color == color
        return Button { session.content.color = color } label: {
            ZStack {
                if let color {
                    Circle().fill(color.color)
                } else {
                    Circle().strokeBorder(Color.secondary.opacity(0.6), lineWidth: 1.2)
                    Rectangle().fill(Color.secondary.opacity(0.6)).frame(width: 12, height: 1.2).rotationEffect(.degrees(-45))
                }
            }
            .frame(width: 15, height: 15)
            .padding(2.5)
            .overlay { Circle().strokeBorder(chosen ? Color.primary.opacity(0.75) : .clear, lineWidth: 1.5) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(color?.title ?? "색 없음")
    }

    private var statuses: some View {
        HStack(spacing: 5) {
            statusChip(nil)
            ForEach(MarkStatus.allCases) { statusChip($0) }
        }
    }

    private func statusChip(_ status: MarkStatus?) -> some View {
        let chosen = session.content.status == status
        return Button { session.content.status = status } label: {
            HStack(spacing: 3) {
                if let status { Image(systemName: status.symbol).font(.system(size: 10)) }
                Text(status?.title ?? "없음").font(.system(size: 11.5, weight: chosen ? .semibold : .regular))
            }
            .foregroundStyle(chosen ? (status?.color.color ?? Color.primary) : Color.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(chosen ? (status?.color.color ?? Color.primary).opacity(0.16) : Theme.chipFill(scheme), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var due: some View {
        HStack(spacing: 6) {
            if let date = session.content.due {
                DatePicker("", selection: Binding(get: { date }, set: { session.content.due = Calendar.current.startOfDay(for: $0) }), displayedComponents: .date)
                    .datePickerStyle(.stepperField)
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                Text(MarkContent.dueLabel(date).text).font(.system(size: 11, weight: .medium)).foregroundStyle(MarkContent.dueLabel(date).late ? Color.red : Color.orange)
                Spacer(minLength: 4)
                Button("없애기") { session.content.due = nil }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary)
            } else {
                ForEach([("오늘", 0), ("내일", 1), ("일주일 뒤", 7), ("한 달 뒤", 30)], id: \.0) { label, days in
                    Button(label) { session.content.due = Calendar.current.date(byAdding: .day, value: days, to: Calendar.current.startOfDay(for: Date())) }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Theme.chipFill(scheme), in: Capsule())
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if session.hadMark {
                Button("표시 지우기", role: .destructive, action: clear)
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(.red.opacity(0.85))
                    .help("이 파일에 달아 둔 것을 모두 지워요. 파일은 그대로예요")
            }
            Spacer()
            Button("취소", action: cancel)
                .keyboardShortcut(.cancelAction)
                .controlSize(.regular)
            Button("저장", action: save)
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
                .controlSize(.regular)
                .disabled(!session.changed)
        }
    }

    /// Tags used before that are not on yet: the ones that match what is being typed, else the most used.
    private var suggestions: [FileTag] {
        let typed = session.tagDraft.trimmingCharacters(in: .whitespaces).lowercased()
        let free = store.tags.filter { !session.content.tags.contains($0.name) }
        let matching = typed.isEmpty ? free : free.filter { $0.name.lowercased().contains(typed) }
        return Array(matching.sorted { store.count(of: $0.name) > store.count(of: $1.name) }.prefix(8))
    }

    private var kindSuggestions: [String] {
        Array(store.kinds.filter { $0 != session.content.kind && $0.count <= 8 }.prefix(2))
    }
}
