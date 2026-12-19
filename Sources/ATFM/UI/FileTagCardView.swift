import AppKit
import SwiftUI

/// Chips on as many lines as they need, no wider than they are: a card with two short tags stays small.
struct TagFlow: Layout {
    var spacing: CGFloat = 5
    var maxWidth: CGFloat = 240

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        place(subviews, width: min(proposal.width ?? maxWidth, maxWidth)).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, point) in zip(subviews, place(subviews, width: max(bounds.width, 1)).points) {
            view.place(at: CGPoint(x: bounds.minX + point.x, y: bounds.minY + point.y), proposal: .unspecified)
        }
    }

    private func place(_ subviews: Subviews, width: CGFloat) -> (points: [CGPoint], size: CGSize) {
        var points: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width + 0.5 { x = 0; y += row + spacing; row = 0 }
            points.append(CGPoint(x: x, y: y))
            x += size.width
            widest = max(widest, x)
            x += spacing
            row = max(row, size.height)
        }
        return (points, CGSize(width: min(widest, width), height: y + row))
    }
}

/// A tag as it is shown everywhere: its colour as a dot and a faint wash, its name beside it.
struct TagChip: View {
    let name: String
    let color: TagColor
    var size: CGFloat = 11
    var remove: (() -> Void)?

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(color.color).frame(width: size * 0.55, height: size * 0.55)
            Text(name).font(.system(size: size, weight: .medium)).lineLimit(1)
            if let remove {
                Button(action: remove) {
                    Image(systemName: "xmark").font(.system(size: size * 0.6, weight: .bold)).foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("이 태그 떼기")
            }
        }
        .padding(.horizontal, size * 0.6)
        .padding(.vertical, size * 0.27)
        .background(color.color.opacity(0.17), in: Capsule())
        .frame(maxWidth: 200)
        .fixedSize()
    }
}

/// The small things about a file that fit in a word: ★, what kind it is, where it stands, when it is due.
struct MarkBadges: View {
    let content: MarkContent
    var size: CGFloat = 10.5
    var now = Date()

    var body: some View {
        HStack(spacing: 5) {
            if content.starred {
                Image(systemName: "star.fill").font(.system(size: size)).foregroundStyle(.yellow)
            }
            if !content.kind.isEmpty {
                badge(content.kind, symbol: "doc.text", tint: .secondary)
            }
            if let status = content.status {
                badge(status.title, symbol: status.symbol, tint: status.color.color)
            }
            if let due = content.due {
                let label = MarkContent.dueLabel(due, now: now)
                badge(label.text, symbol: "calendar", tint: label.late ? .red : content.status == .done ? .secondary : .orange)
            }
        }
    }

    var isEmpty: Bool { !content.starred && content.kind.isEmpty && content.status == nil && content.due == nil }

    private func badge(_ text: String, symbol: String, tint: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: size * 0.85, weight: .medium))
            Text(text).font(.system(size: size, weight: .medium)).lineLimit(1)
        }
        .foregroundStyle(tint)
        .fixedSize()
    }
}

/// What comes up beside a file in Finder: its tags, its description and the rest, as small as they can be said.
struct FileTagCardView: View {
    let mark: FileMark
    let colors: [String: TagColor]
    /// Drawn on a plain fill instead of glass: for pictures taken without a screen behind.
    var plain = false

    @Environment(\.colorScheme) private var scheme
    static let width: CGFloat = 236
    private let radius: CGFloat = 10

    /// As wide as the note's longest line, up to the card's width: a two-word note makes a small card.
    private var noteWidth: CGFloat {
        let widest = (mark.note as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11.5)]).width
        return min(Self.width - 24, ceil(widest) + 4)
    }

    var body: some View {
        let badges = MarkBadges(content: mark.content)
        HStack(alignment: .top, spacing: 0) {
            if let color = mark.color {
                // The file's own colour: a bar down the side.
                Capsule().fill(color.color).frame(width: 4).padding(.vertical, 8).padding(.leading, 7)
            }
            VStack(alignment: .leading, spacing: 6) {
                if !badges.isEmpty { badges }
                if !mark.tags.isEmpty {
                    TagFlow(maxWidth: Self.width - 24) {
                        ForEach(mark.tags, id: \.self) { TagChip(name: $0, color: colors[$0] ?? .gray) }
                    }
                }
                if !mark.note.isEmpty {
                    Text(mark.note)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.primary.opacity(0.88))
                        .lineLimit(5)
                        .lineSpacing(1.5)
                        .multilineTextAlignment(.leading)
                        .frame(width: noteWidth, alignment: .leading)       // a width of its own: lines wrap inside it and the card is as tall as they need
                        .fixedSize(horizontal: false, vertical: true)
                }
                if badges.isEmpty, mark.tags.isEmpty, mark.note.isEmpty, let color = mark.color {
                    Text(color.title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .fixedSize()
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))       // before the backing: glass must not be drawn through a mask
        .background {
            if plain {
                RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color(nsColor: .windowBackgroundColor))
            } else {
                CardGlass(radius: radius)
            }
        }
        .overlay {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(Color.primary.opacity(scheme == .dark ? 0.18 : 0.10), lineWidth: 1)
        }
    }
}
