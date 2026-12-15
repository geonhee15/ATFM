import SwiftUI

/// 사운드 tab card for the song title beside the notch: the switch and a preview.
struct NotchTitleCard: View {
    var title: NotchTitle

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("노치 곡 제목")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Toggle("", isOn: Binding(get: { title.isEnabled }, set: { title.setEnabled($0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            if !title.hasNotch {
                note("노치(카메라 부분)가 있는 화면이 연결되어 있지 않아요. 맥북 화면이 켜져 있을 때 동작해요.")
            } else if !title.isEnabled {
                note("켜면 곡이 바뀔 때 노치가 양옆으로 잠깐 넓어지면서 커버 · 제목 · 가수를 보여 줘요. 3초쯤 뒤에 다시 들어가요.")
            } else {
                HStack {
                    if title.isShowing {
                        HStack(spacing: 6) {
                            Circle().fill(Color.green).frame(width: 6, height: 6)
                            Text("지금 보여 주는 중")
                                .font(.system(size: 11, weight: .medium))
                        }
                    } else {
                        note("켜져 있어요. 다음 곡이 시작되면 나타나요.")
                    }
                    Spacer()
                    Button("미리 보기") { title.preview() }
                        .controlSize(.small)
                }
            }
            Text("미니 플레이어에 뜨는 재생이면 다 따라가요(브라우저 영상 포함). 펼쳐진 동안에도 그 자리의 클릭은 그대로 통과하고, 곡이 바뀔 때 말고는 아무것도 돌지 않아요.")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .card()
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
