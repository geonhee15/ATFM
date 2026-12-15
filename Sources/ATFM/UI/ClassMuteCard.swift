import SwiftUI

/// 사운드 tab card for "수업 중 자동 음소거": the switch, what it is doing right now, and the headphones option.
struct ClassMuteCard: View {
    var mute: ClassMute
    var school: SchoolTicker

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("수업 중 자동 음소거")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Toggle("", isOn: Binding(get: { mute.isEnabled }, set: { mute.setEnabled($0) }))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            status
            if mute.isEnabled {
                Toggle("헤드폰 · 이어폰으로 들을 때는 음소거하지 않기", isOn: Binding(get: { mute.sparesHeadphones }, set: { mute.setSparesHeadphones($0) }))
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(.system(size: 11))
            }
            Text("볼륨 크기는 건드리지 않고 음소거만 켜고 꺼요. 수업 중에 직접 소리를 켜면 그 수업이 끝날 때까지 다시 끄지 않고, 원래 음소거였다면 수업이 끝나도 그대로 둬요. 블루투스 기기는 이름에 스피커가 없으면 이어폰으로 봐요.")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .card()
    }

    @ViewBuilder private var status: some View {
        switch mute.status {
        case .off:
            note("켜면 학교 캘린더의 수업이 시작될 때 맥을 음소거하고, 쉬는시간 · 점심 · 하교 때 원래대로 되돌려요.")
        case .waiting(let next):
            if let next {
                line("speaker.wave.2", "다음 음소거 \(SchoolTimeline.clock(next.start)) · \(next.title)", tint: .secondary)
            } else {
                note(idleReason)
            }
        case .muting(let lesson):
            line("speaker.slash.fill", "\(lesson.title) 수업 중 · 음소거했어요. \(SchoolTimeline.clock(lesson.end))에 되돌려요.", tint: Theme.accent)
        case .alreadyMuted(let lesson):
            line("speaker.slash", "\(lesson.title) 수업 중 · 이미 음소거돼 있어서 그대로 뒀어요.", tint: .secondary)
        case .userUnmuted(let lesson):
            line("speaker.wave.2", "\(lesson.title) 수업 중 · 직접 소리를 켜서 \(SchoolTimeline.clock(lesson.end))까지 그대로 둬요.", tint: .secondary)
        case .headphones(let lesson):
            line("headphones", "\(lesson.title) 수업 중 · 헤드폰으로 듣는 중이라 그대로 뒀어요.", tint: .secondary)
        case .keptMuted:
            line("speaker.slash.fill", "수업은 끝났지만 소리가 재생 중이라 음소거를 유지하고 있어요. 재생이 멈추면 되돌려요.", tint: .orange)
        case .cannotMute:
            line("exclamationmark.triangle", "지금 출력 장치는 음소거를 지원하지 않아서 자동으로 끌 수 없어요.", tint: .orange)
        case .noOutput:
            note("출력 장치가 없어요.")
        }
    }

    /// Why nothing is coming up today.
    private var idleReason: String {
        let sources = school.status().sources
        if let off = sources.dayOff { return "오늘은 쉬는 날이라 음소거하지 않아요 (\(off))." }
        switch sources.calendarState {
        case .ready:
            return sources.calendar > 0 ? "오늘은 음소거할 수업이 더 없어요." : "오늘은 학교 캘린더에 수업이 없어요."
        case .off:
            return "학교 캘린더가 꺼져 있어요. 날짜 탭의 \"학교 스케줄 보이기\"를 켜고 학교 캘린더를 고르면 그날 수업에 맞춰 음소거해요."
        case .noAccess:
            return "캘린더 접근 권한이 없어서 수업 시간을 읽지 못해요. 날짜 탭의 \"학교 스케줄 보이기\"에서 권한을 허용해 주세요."
        case .noCalendars:
            return "날짜 탭의 \"학교 스케줄 보이기\"에서 학교 캘린더를 골라 주세요."
        }
    }

    private func line(_ symbol: String, _ text: String, tint: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 14)
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tint == .orange ? Color.orange : Color.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
