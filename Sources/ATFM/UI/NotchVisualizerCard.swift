import SwiftUI

/// 사운드 tab card for the notch visualizer: the switch, the colour, the shape and a silent preview.
struct NotchVisualizerCard: View {
    var notch: NotchVisualizer

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("노치 비주얼라이저")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Toggle("", isOn: Binding(get: { notch.isEnabled }, set: { notch.setEnabled($0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            status
            if notch.isEnabled {
                options
            }
            Text("미니 플레이어의 비주얼라이저와 같은 소리 분석을 함께 써요(시스템 오디오 녹음 권한). 소리를 바꾸지는 않고, 소리가 없을 때는 아무것도 그리지 않고 쉬어요.")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .card()
    }

    // MARK: Status

    @ViewBuilder private var status: some View {
        if !notch.hasNotch {
            note("노치(카메라 부분)가 있는 화면이 연결되어 있지 않아요. 맥북 화면이 켜져 있을 때 동작해요.")
        } else if !notch.isEnabled {
            note("켜면 소리가 나올 때 화면 맨 위 카메라 둘레에서 고른 색의 비주얼라이저가 소리에 맞춰 움직여요.")
        } else if case .unavailable(let reason) = notch.audio.status {
            Text("소리를 읽지 못했어요 · \(reason)")
                .font(.system(size: 11))
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        } else if notch.isListening, notch.starved {
            Text("재생 중인 앱에서 아직 소리가 들어오지 않았어요. 소리가 나는데도 움직이지 않으면 시스템 설정 › 개인정보 보호 및 보안 › 화면 및 시스템 오디오 녹음에서 ATFM의 '시스템 오디오 녹음'을 허용해 주세요.")
                .font(.system(size: 11))
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        } else if notch.isListening {
            HStack(spacing: 6) {
                Circle().fill(Color.green).frame(width: 6, height: 6)
                Text(notch.heardSound ? "소리에 맞춰 움직이는 중" : "재생 중인 앱을 듣는 중")
                    .font(.system(size: 11, weight: .medium))
            }
        } else {
            note("켜져 있어요. 소리가 나오면 움직이기 시작해요.")
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Options

    private var options: some View {
        VStack(alignment: .leading, spacing: 8) {
            row("색상", alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        ForEach(Array(NotchVisualizer.swatches.enumerated()), id: \.offset) { _, entry in
                            swatch(selected: !notch.rainbow && !notch.adaptive && entry.color == notch.color, help: entry.name) {
                                Circle().fill(entry.color.color)
                            } action: {
                                notch.setColor(entry.color)
                            }
                        }
                        swatch(selected: notch.rainbow, help: "무지개") {
                            Circle().fill(AngularGradient(colors: [.red, .orange, .yellow, .green, .cyan, .blue, .purple, .red], center: .center))
                        } action: {
                            notch.setRainbow()
                        }
                        swatch(selected: notch.adaptive, help: "적응 — 재생 중인 곡의 앨범 커버 색") {
                            // The cover's colour while it is followed; otherwise just "music".
                            let cover = notch.adaptive ? notch.coverColor : nil
                            ZStack {
                                Circle().fill(cover?.color ?? Color(white: 0.34))
                                Image(systemName: "music.note")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(cover == nil ? Color.white : Color.black.opacity(0.7))
                            }
                        } action: {
                            notch.setAdaptive()
                        }
                    }
                    if notch.adaptive {
                        Text(notch.coverColor == nil
                             ? "적응 · 앨범 커버가 있는 곡이 나오면 그 커버의 색으로 바뀌어요. 그 전에는 아래에서 고른 색이에요."
                             : "적응 · 재생 중인 곡의 앨범 커버에서 가장 많이 쓰인 색을 따라가요.")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    ColorPicker("직접 고르기", selection: Binding(get: { notch.color.color }, set: { notch.setColor(RGBA($0)) }), supportsOpacity: false)
                        .controlSize(.small)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
            row("모양") {
                Picker("", selection: Binding(get: { notch.style }, set: { notch.setStyle($0) })) {
                    ForEach(NotchVisualizer.Style.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 130)
            }
            row("크기") {
                HStack(spacing: 8) {
                    Slider(value: Binding(get: { notch.size }, set: { notch.setSize(($0 * 20).rounded() / 20) }), in: NotchVisualizer.sizeRange)
                        .controlSize(.small)
                    Text("\(Int((notch.size * 100).rounded()))%")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .frame(width: 40, alignment: .trailing)
                }
            }
            HStack(spacing: 10) {
                Toggle(isOn: Binding(get: { notch.showsInFullScreen }, set: { notch.setShowsInFullScreen($0) })) {
                    Text("전체 화면에서도 보이기").font(.system(size: 11))
                }
                .toggleStyle(.checkbox)
                .controlSize(.small)
                Spacer()
                Button(notch.isPreviewing ? "미리 보는 중…" : "미리 보기") { notch.preview() }
                    .controlSize(.small)
                    .disabled(!notch.hasNotch)
                    .help("소리 없이 4초 동안 가짜 음악으로 움직여 봐요")
            }
        }
    }

    private func row<Content: View>(_ label: String, alignment: VerticalAlignment = .firstTextBaseline, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: alignment, spacing: 8) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .leading)
                .padding(.top, alignment == .top ? 4 : 0)      // level with the middle of the swatches
            content()
        }
    }

    private func swatch<Fill: View>(selected: Bool, help: String, @ViewBuilder fill: () -> Fill, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            fill()
                .frame(width: 18, height: 18)
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
                .padding(2.5)
                .overlay(Circle().strokeBorder(selected ? Theme.accent : Color.clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
