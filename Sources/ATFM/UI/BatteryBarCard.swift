import SwiftUI

/// 시스템 tab card for the battery in the menu bar: the switch, how it is drawn, and where macOS's own one is switched off.
struct BatteryBarCard: View {
    var bar: BatteryBar
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("메뉴 막대 배터리")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Toggle("", isOn: Binding(get: { bar.isEnabled }, set: { bar.setEnabled($0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityLabel("메뉴 막대 배터리")
                    .disabled(bar.stats == nil)
            }
            if bar.stats == nil {
                note("이 맥에는 배터리가 없어요.")
            } else if !bar.isEnabled {
                note("켜면 화면 위 메뉴 막대에 배터리 그림과 남은 퍼센트가 함께 보여요.")
            } else {
                HStack(spacing: 8) {
                    ForEach(BatteryStyle.allCases) { tile($0) }
                }
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("색으로 알려 주기").font(.system(size: 11, weight: .medium))
                        note("충전 중 초록 · \(BatteryLook.lowMark)% 이하 빨강 · 저전력 모드 노랑")
                    }
                    Spacer()
                    Toggle("", isOn: Binding(get: { bar.colorful }, set: { bar.setColorful($0) }))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .accessibilityLabel("색으로 알려 주기")
                }
                Divider().opacity(0.5)
                HStack(alignment: .center, spacing: 10) {
                    note("배터리가 두 개 보이면 시스템 설정 → \(BatteryBar.menuBarSettingsName)에서 macOS의 ‘배터리’를 꺼 주세요.")
                    Spacer(minLength: 0)
                    Button("설정 열기") { bar.openMenuBarSettings() }
                        .controlSize(.small)
                }
                HStack(alignment: .center, spacing: 10) {
                    note("⌘를 누른 채 끌면 자리가 옮겨져요. 처음 자리는 Wi-Fi 바로 옆이에요.")
                    Spacer(minLength: 0)
                    Button("Wi-Fi 옆으로") { bar.moveHome() }
                        .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .card()
        .onAppear { bar.refresh() }
    }

    /// The battery as it would stand in the menu bar right now.
    private func tile(_ style: BatteryStyle) -> some View {
        let selected = bar.style == style
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        return Button { bar.setStyle(style) } label: {
            VStack(spacing: 6) {
                if let look = bar.look(style) {
                    Image(nsImage: BatteryGlyph.image(look, dark: scheme == .dark))
                        .foregroundStyle(.primary)
                        .frame(height: 18)
                }
                Text(style.title)
                    .font(.system(size: 10.5, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? .primary : .secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 9)
            .background(shape.fill(Color.primary.opacity(selected ? 0.08 : 0.04)))
            .overlay(shape.strokeBorder(selected ? Theme.accent : Color.clear, lineWidth: 1.5))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("모양: \(style.title)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
