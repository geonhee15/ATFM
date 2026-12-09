import SwiftUI

/// 사운드 tab card for the sound filter: the switch, ready-made mixes, and every effect with its own
/// switch and sliders so they can be combined.
struct SoundFilterCard: View {
    var panel: SoundPanel
    @State private var showEffects = ProcessInfo.processInfo.environment["ATFM_DEBUG_FILTER_OPEN"] == "1"

    private var settings: SoundFilterSettings { panel.filterSettings }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("사운드 필터")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Toggle("", isOn: Binding(get: { panel.filterOn }, set: { panel.setFilter(on: $0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(!panel.supported)
            }
            status
            presets
            DisclosureGroup(isExpanded: $showEffects) {
                effects.padding(.top, 6)
            } label: {
                Text(settings.activeLabels.isEmpty ? "효과 직접 섞기" : "효과 직접 섞기 · \(settings.activeLabels.count)개 켜짐")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            Text("켜 두는 동안 다른 앱들의 소리를 ATFM이 받아 효과를 입혀서 내보내요(시스템 오디오 녹음 권한 사용). 볼륨은 그대로예요. 스위치를 끄거나 ATFM을 끄면 바로 원래 소리로 돌아오고, ATFM을 다시 켜면 꺼진 채로 시작해요.")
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
        if !panel.supported {
            note("사운드 필터는 macOS 14.2 이상에서만 가능해요.")
        } else if let error = panel.filterError {
            Text(error)
                .font(.system(size: 11))
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        } else if panel.filterRunning {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Circle().fill(Color.green).frame(width: 6, height: 6)
                    Text("적용 중 · \(settings.activeLabels.joined(separator: " + "))")
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if panel.filterQuiet {
                    Text("재생 중인데 아무 소리도 안 나오면 macOS가 소리를 넘겨주지 않는 거예요. 시스템 설정 › 개인정보 보호 및 보안 › 화면 및 시스템 오디오 녹음에서 ATFM의 '시스템 오디오 녹음'을 허용해 주세요. 스위치를 끄면 바로 원래대로 돌아와요.")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if settings.needsPitch {
                    note("피치를 쓰는 동안은 소리가 0.09초쯤 늦게 나와요(영상과 살짝 어긋날 수 있어요).")
                }
            }
        } else if panel.filterOn {
            note("켜진 효과가 없어요. 아래에서 하나 고르면 바로 걸려요.")
        } else {
            note("켜면 맥에서 나오는 모든 소리에 아래 효과가 걸려요. 여러 효과를 섞어 쓸 수 있어요.")
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Presets

    private var presets: some View {
        let current = settings.presetID
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 4), spacing: 6) {
            ForEach(SoundFilterSettings.presets) { preset in
                let selected = preset.id == current
                Button { panel.setFilter(preset.settings) } label: {
                    HStack(spacing: 3) {
                        Image(systemName: preset.symbol)
                            .font(.system(size: 9, weight: .medium))
                        Text(preset.name)
                            .font(.system(size: 11, weight: .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .padding(.horizontal, 4)
                    .foregroundStyle(selected ? Theme.accent : Color.primary)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(selected ? Theme.accent.opacity(0.16) : Color.primary.opacity(0.06)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(preset.settings.activeLabels.joined(separator: " + "))
            }
        }
    }

    // MARK: Effects

    private var effects: some View {
        VStack(alignment: .leading, spacing: 9) {
            effect("리버브", \.reverbOn) {
                picker("공간", \.reverbRoom, SoundFilterSettings.Room.allCases) { $0.label }
                slider("양", \.reverbMix, 0...100) { "\(Int($0.rounded()))%" }
            }
            effect("에코", \.echoOn) {
                slider("간격", \.echoTime, 0.05...1.2, step: 0.01) { String(format: "%.2f초", $0) }
                slider("반복", \.echoFeedback, 0...85) { "\(Int($0.rounded()))%" }
                slider("크기", \.echoMix, 0...100) { "\(Int($0.rounded()))%" }
            }
            effect("피치", \.pitchOn) {
                slider("높이", \.pitch, -12...12, step: 1) { $0 == 0 ? "0" : String(format: "%+.0f 반음", $0) }
            }
            effect("저음 · 고음", \.toneOn) {
                slider("저음", \.bass, -12...12, step: 1) { String(format: "%+.0f dB", $0) }
                slider("고음", \.treble, -12...12, step: 1) { String(format: "%+.0f dB", $0) }
            }
            effect("음색 필터", \.bandOn) {
                Picker("", selection: Binding(get: { settings.band }, set: { value in panel.updateFilter { $0.band = value } })) {
                    ForEach(SoundFilterSettings.Band.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
            }
            effect("디스토션", \.gritOn) {
                picker("종류", \.grit, SoundFilterSettings.Grit.allCases) { $0.label }
                slider("양", \.gritMix, 0...100) { "\(Int($0.rounded()))%" }
            }
            effect("8D 회전", \.orbitOn) {
                slider("한 바퀴", \.orbitSeconds, 3...20, step: 1) { "\(Int($0.rounded()))초" }
            }
            if !settings.activeLabels.isEmpty || settings != SoundFilterSettings() {
                Button("효과 모두 끄기") {
                    panel.updateFilter {
                        $0.reverbOn = false; $0.echoOn = false; $0.pitchOn = false; $0.toneOn = false
                        $0.bandOn = false; $0.gritOn = false; $0.orbitOn = false
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.accent)
                .disabled(![settings.reverbOn, settings.echoOn, settings.pitchOn, settings.toneOn, settings.bandOn, settings.gritOn, settings.orbitOn].contains(true))
            }
        }
    }

    /// One effect: its switch, and — only while it is on — its controls.
    private func effect<Content: View>(_ title: String, _ isOn: WritableKeyPath<SoundFilterSettings, Bool>,
                                       @ViewBuilder controls: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Toggle(isOn: Binding(get: { settings[keyPath: isOn] }, set: { value in panel.updateFilter { $0[keyPath: isOn] = value } })) {
                Text(title).font(.system(size: 12, weight: .medium))
            }
            .toggleStyle(.checkbox)
            .controlSize(.small)
            if settings[keyPath: isOn] {
                VStack(alignment: .leading, spacing: 4) { controls() }
                    .padding(.leading, 20)
            }
        }
    }

    private func slider(_ label: String, _ keyPath: WritableKeyPath<SoundFilterSettings, Double>, _ range: ClosedRange<Double>,
                        step: Double? = nil, text: (Double) -> String) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .leading)
            Slider(value: Binding(get: { settings[keyPath: keyPath] }, set: { value in
                // Snapped here rather than with the slider's own step, which would draw a row of tick marks.
                let snapped = step.map { (value / $0).rounded() * $0 } ?? value
                panel.updateFilter { $0[keyPath: keyPath] = snapped }
            }), in: range)
                .controlSize(.small)
            Text(text(settings[keyPath: keyPath]))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 58, alignment: .trailing)
        }
    }

    private func picker<Value: Hashable>(_ label: String, _ keyPath: WritableKeyPath<SoundFilterSettings, Value>, _ values: [Value],
                                         name: @escaping (Value) -> String) -> some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .leading)
            Picker("", selection: Binding(get: { settings[keyPath: keyPath] }, set: { value in panel.updateFilter { $0[keyPath: keyPath] = value } })) {
                ForEach(values, id: \.self) { Text(name($0)).tag($0) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            Spacer(minLength: 0)
        }
    }
}
