import SwiftUI

/// 사운드 tab card for the line around the notch: the switch, what it follows and a preview.
struct NotchProgressCard: View {
    var progress: NotchProgress
    var notch: NotchVisualizer

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("노치 진행선")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Toggle("", isOn: Binding(get: { progress.isEnabled }, set: { progress.setEnabled($0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            status
            if progress.isEnabled, progress.hasNotch {
                options
            }
            Text("색은 노치 비주얼라이저에서 고른 색을 따라가요. 선은 몇 초에 한 번, 한 픽셀씩만 짧아져서 CPU를 거의 쓰지 않아요.")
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
        if !progress.hasNotch {
            note("노치(카메라 부분)가 있는 화면이 연결되어 있지 않아요. 맥북 화면이 켜져 있을 때 동작해요.")
        } else if !progress.isEnabled {
            note("켜면 지금 수업 · 쉬는시간이나 타이머의 남은 시간이 화면 맨 위 카메라 둘레의 가는 선으로 보여요. 처음엔 둘레를 다 감싸고, 시간이 갈수록 가운데로 짧아져요.")
        } else if progress.isPreviewing {
            HStack(spacing: 6) {
                Circle().fill(Color.green).frame(width: 6, height: 6)
                Text("미리 보기 · 5초 동안 줄어들어요")
                    .font(.system(size: 11, weight: .medium))
            }
        } else if let showing = progress.showing {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Circle().fill(progress.hiddenBySound ? Color.secondary : Color.green).frame(width: 6, height: 6)
                    Text(label(for: showing))
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                }
                if progress.hiddenBySound {
                    note("소리에 맞춰 비주얼라이저가 움직이는 동안에는 숨어 있어요.")
                }
            }
        } else if !progress.showsSchool, !progress.showsTimer {
            note("보여 줄 것을 아래에서 하나 이상 골라 주세요.")
        } else {
            note("지금은 보여 줄 것이 없어요. 수업이 시작되거나 타이머를 켜면 나타나요.")
        }
    }

    private func label(for showing: NotchProgressShowing) -> String {
        switch showing.kind {
        case .timer: return showing.frozen != nil ? "보여 주는 중 · 일시정지한 타이머" : "보여 주는 중 · 타이머의 남은 시간"
        case .lesson: return "보여 주는 중 · \(showing.title) 수업의 남은 시간"
        case .breakTime: return "보여 주는 중 · 쉬는시간의 남은 시간"
        case .lunch: return "보여 주는 중 · 점심시간의 남은 시간"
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
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: Binding(get: { progress.showsSchool }, set: { progress.setShowsSchool($0) })) {
                Text("수업 · 쉬는시간 · 점심 (학교 캘린더)")
                    .font(.system(size: 11))
            }
            .toggleStyle(.checkbox)
            .controlSize(.small)
            HStack {
                Toggle(isOn: Binding(get: { progress.showsTimer }, set: { progress.setShowsTimer($0) })) {
                    Text("타이머 (카운트다운)")
                        .font(.system(size: 11))
                }
                .toggleStyle(.checkbox)
                .controlSize(.small)
                Spacer()
                Button("미리 보기") { progress.preview() }
                    .controlSize(.small)
                    .disabled(progress.isPreviewing)
            }
            if notch.isEnabled {
                note("타이머가 돌면 타이머가 먼저예요. 소리가 나와 비주얼라이저가 움직이는 동안에는 선이 숨어요.")
            } else {
                note("타이머가 돌면 타이머가 먼저예요.")
            }
        }
    }
}
