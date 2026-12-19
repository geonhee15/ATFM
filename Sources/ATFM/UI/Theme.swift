import SwiftUI

@MainActor
enum Theme {
    static let cardRadius: CGFloat = 12

    /// Accent color of the selected skin (see AppTheme / ThemeManager).
    static var accent: Color { ThemeManager.shared.current.accent }

    static func cardFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.07) : Color.white.opacity(0.58)
    }

    /// A card that stands on clear glass: it needs a backing of its own, or its text reads against whatever is behind the bubble.
    static func glassCardFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.black.opacity(0.22) : Color.white.opacity(0.50)
    }

    static func cardStroke(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06)
    }

    static func hoverFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.045)
    }

    static func chipFill(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06)
    }
}

struct CardBackground: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.onGlass) private var onGlass
    var radius: CGFloat

    func body(content: Content) -> some View {
        content
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(onGlass ? Theme.glassCardFill(scheme) : Theme.cardFill(scheme))
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Theme.cardStroke(scheme), lineWidth: 1)
                    .allowsHitTesting(false)
            )
    }
}

extension View {
    func card(radius: CGFloat = Theme.cardRadius) -> some View {
        modifier(CardBackground(radius: radius))
    }
}


/// Whether the bubble is on screen. Views with periodic timelines slow down to a crawl when it is not.
private struct BubbleVisibleKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var bubbleVisible: Bool {
        get { self[BubbleVisibleKey.self] }
        set { self[BubbleVisibleKey.self] = newValue }
    }
}
