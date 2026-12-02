import SwiftUI

/// 날짜 tab card for "학교 시간 알림": the switch, what the menu bar would say right now, today as read from
/// the school calendar, the short names of the lessons, and the hours.
struct SchoolTickerCard: View {
    @Bindable var ticker: SchoolTicker
    @Environment(\.bubbleVisible) private var visible
    @Environment(\.colorScheme) private var scheme
    @State private var showToday = false
    @State private var showNames = false
    @State private var showSettings = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: "bell.badge")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("학교 시간 알림")
                        .font(.system(size: 14, weight: .semibold))
                    Text("학교에 있는 동안 메뉴 막대의 ✦가 잠깐 글자로 바뀌어, 학교 캘린더의 그날 수업에 맞춰 다음 수업 · 쉬는시간 · 점심 · 하교까지 남은 시간을 알려줘요.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Toggle("", isOn: $ticker.isEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            if ticker.isEnabled {
                Group {
                    // The line and the "지금" mark follow the clock only while the bubble is open.
                    TimelineView(.periodic(from: .now, by: visible ? 20 : 3600)) { _ in
                        let status = ticker.status()
                        VStack(alignment: .leading, spacing: 8) {
                            VStack(alignment: .leading, spacing: 4) { statusRows(status) }
                            if status.segments.contains(where: \.isBlock) {
                                DisclosureGroup(isExpanded: $showToday) {
                                    todayRows(status).padding(.top, 4)
                                } label: {
                                    label("오늘 일정 · \(status.segments.filter { $0.isBlock }.count)개 (자동)")
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    let courses = ticker.courses()
                    if !courses.isEmpty {
                        DisclosureGroup(isExpanded: $showNames) {
                            names(courses).padding(.top, 4)
                        } label: {
                            label("수업 이름 줄이기 · \(courses.count)개")
                        }
                    }
                    DisclosureGroup(isExpanded: $showSettings) {
                        settings.padding(.top, 4)
                    } label: {
                        label("시간 · 표시 방식 · \(SchoolClock.text(ticker.schoolStart))–\(SchoolClock.text(ticker.schoolEnd))")
                    }
                }
                .padding(.leading, 40)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .card()
        .onAppear {
            if let open = ProcessInfo.processInfo.environment["ATFM_DEBUG_SCHOOL_OPEN"] {   // snapshots: "today", "names", "settings"
                showToday = open.contains("today")
                showNames = open.contains("names")
                showSettings = open.contains("settings")
            }
        }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.secondary)
    }

    // MARK: Now

    @ViewBuilder
    private func statusRows(_ status: SchoolTicker.Status) -> some View {
        HStack(alignment: .center, spacing: 6) {
            if let icon = status.icon, status.line != nil {
                // The same picture the menu bar puts in front of this line.
                TickerIconView(icon: icon, size: 13)
                    .foregroundStyle(Theme.accent)
            } else {
                Image(systemName: "moon.zzz")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            if let line = status.line {
                (Text("지금  ").foregroundStyle(.secondary) + Text(line).fontWeight(.semibold))
                    .font(.system(size: 12))
                    .lineLimit(1)
            } else {
                Text(status.idleReason ?? "지금은 알릴 게 없어요")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Button("지금 보여주기") { ticker.demo() }
                .controlSize(.mini)
                .help("창을 닫고 메뉴 막대에서 한 번 보여줘요")
        }
        Text(sourceLine(status.sources))
            .font(.system(size: 10))
            .foregroundStyle(.tertiary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func sourceLine(_ sources: SchoolTicker.Sources) -> String {
        var parts: [String] = []
        if sources.calendar > 0 { parts.append("학교 캘린더 \(sources.calendar)개") }
        if sources.entries > 0 { parts.append("ATFM 일정 \(sources.entries)개") }
        if sources.calendar > 0 {
            return "오늘 일정을 자동으로 가져왔어요: " + parts.joined(separator: " · ")
        }
        let fallback = sources.entries > 0 ? " 지금은 " + parts.joined(separator: " · ") + "만 써요." : " 지금은 하교까지 남은 시간만 알려줘요."
        switch sources.calendarState {
        case .ready:
            return "오늘은 학교 캘린더에 시간이 있는 일정이 없어요." + fallback
        case .off:
            return "위의 \"학교 스케줄 보이기\"를 켜고 학교 캘린더를 고르면, 그날그날 수업에 맞춰 자동으로 알려줘요." + fallback
        case .noAccess:
            return "캘린더 접근 권한이 없어서 학교 일정을 읽지 못해요. 위의 \"학교 스케줄 보이기\"에서 권한을 허용해 주세요." + fallback
        case .noCalendars:
            return "위의 \"학교 스케줄 보이기\"에서 학교 캘린더를 골라 주세요." + fallback
        }
    }

    // MARK: Today

    private func todayRows(_ status: SchoolTicker.Status) -> some View {
        let words = Wording(language: ticker.language)
        let shown: [SchoolTimeline.Segment.Kind] = [.lesson, .lunch, .breakTime, .free]
        let rows = Array(status.segments.enumerated()).filter { shown.contains($0.element.kind) }
        return VStack(alignment: .leading, spacing: 3) {
            ForEach(rows, id: \.offset) { row in
                let segment = row.element
                HStack(spacing: 8) {
                    Text("\(SchoolTimeline.clock(segment.start))–\(SchoolTimeline.clock(segment.end))")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                    TickerIconView(icon: segment.kind == .lesson ? .book : segment.kind == .lunch ? .meal : .cup, size: 11)
                        .foregroundStyle(segment.isBlock ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                    Text(name(of: segment, words))
                        .font(.system(size: 11.5, weight: segment.isBlock ? .medium : .regular))
                        .foregroundStyle(segment.isBlock ? .primary : .secondary)
                        .lineLimit(1)
                    if let place = segment.place {
                        Text(place)
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                    Spacer(minLength: 0)
                    if row.offset == status.currentIndex {
                        Text("지금")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                    }
                }
            }
            Text("학교 캘린더의 오늘 일정 그대로예요. 사이의 빈 시간은 쉬는시간(30분 이하) · 점심(정오 무렵 30분 이상) · 공강으로 알아서 나눠요.")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
        }
    }

    private func name(of segment: SchoolTimeline.Segment, _ words: Wording) -> String {
        if segment.isBlock, !segment.title.isEmpty { return segment.title }
        switch segment.kind {
        case .lunch: return words.lunchTime
        case .free: return words.free
        default: return words.breakTime
        }
    }

    // MARK: Names

    private func names(_ courses: [SchoolTicker.Course]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(courses) { course in
                HStack(spacing: 6) {
                    Text(course.name)
                        .font(.system(size: 11))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help(course.name)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(.tertiary)
                    TextField(course.automatic, text: alias(course))
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .padding(.vertical, 3)
                        .padding(.horizontal, 6)
                        .frame(width: 96)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Theme.chipFill(scheme)))
                }
            }
            Text("메뉴 막대에 보일 이름이에요. 비워 두면 흐리게 보이는 자동 이름을 써요. 블록 · 학년 표시는 알아서 떼요.")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
        }
    }

    private func alias(_ course: SchoolTicker.Course) -> Binding<String> {
        Binding(get: { ticker.aliases[course.id] ?? "" },
                set: { value in
                    if value.trimmingCharacters(in: .whitespaces).isEmpty {
                        ticker.aliases.removeValue(forKey: course.id)
                    } else {
                        ticker.aliases[course.id] = String(value.prefix(16))
                    }
                })
    }

    // MARK: Settings

    private var settings: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("등교").font(.system(size: 11)).foregroundStyle(.secondary)
                MinuteField(minutes: $ticker.schoolStart)
                Text("하교").font(.system(size: 11)).foregroundStyle(.secondary)
                MinuteField(minutes: $ticker.schoolEnd)
                Text("알림 끝").font(.system(size: 11)).foregroundStyle(.secondary)
                MinuteField(minutes: $ticker.windowEnd)
                Spacer(minLength: 0)
            }
            Text("등교 시각부터 알림 끝 시각까지만 움직여요. 하교 뒤에는 그 뒤에 잡힌 일정(동아리 · 보충)이 있을 때만 알려줘요.")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            Picker("글자", selection: $ticker.language) {
                ForEach(SchoolDayConfig.Language.allCases) { language in Text(language.title).tag(language) }
            }
            .pickerStyle(.segmented)
            Text(ticker.language == .korean ? "\"12분 후 Science\" · \"Science · 23분 후 끝남\"" : "\"Science in 12 minutes\" · \"Science ends in 23 minutes\"")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
            Picker("빈도", selection: $ticker.frequency) {
                ForEach(SchoolDayConfig.Frequency.allCases) { frequency in Text(frequency.title).tag(frequency) }
            }
            .pickerStyle(.segmented)
            Text(frequencyHint)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("주말에도 알리기", isOn: $ticker.includesWeekends)
                .toggleStyle(.checkbox)
        }
        .controlSize(.small)
    }

    private var frequencyHint: String {
        let rhythm: String
        switch ticker.frequency {
        case .often: rhythm = "1분마다 알려줘요."
        case .normal: rhythm = "5분마다, 그리고 바뀌기 5 · 3 · 1분 전과 바뀌는 순간에 알려줘요."
        case .rarely: rhythm = "10분마다, 그리고 바뀌기 5분 전과 바뀌는 순간에 알려줘요."
        }
        return rhythm + " 화면이 꺼졌거나 메뉴 막대가 안 보이면 건너뛰고, 저전력 모드에서는 한 단계 덜 자주 알려줘요."
    }
}

/// A ticker picture at rest, in whatever foreground style the view has.
struct TickerIconView: View {
    let icon: TickerIcon
    var size: CGFloat = 12

    var body: some View {
        Rectangle()
            .mask {
                Canvas { context, canvas in
                    context.withCGContext { cg in
                        // Canvas counts y downwards; the pictures are drawn y up.
                        cg.translateBy(x: 0, y: canvas.height)
                        cg.scaleBy(x: canvas.width / TickerIcon.size, y: -canvas.height / TickerIcon.size)
                        icon.draw(in: cg, origin: .zero, color: CGColor(gray: 0, alpha: 1))
                    }
                }
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// "08:40" ⇄ minutes from midnight. Typing is forgiving: 840, 0840, 8:40, 8.40, 8 all work.
enum SchoolClock {
    static func text(_ minutes: Int) -> String { String(format: "%02d:%02d", minutes / 60, minutes % 60) }

    static func parse(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let parts = trimmed.split(whereSeparator: { !$0.isNumber }).map(String.init)
        var hour: Int?, minute: Int?
        if parts.count >= 2 {
            hour = Int(parts[0]); minute = Int(parts[1])
        } else if let digits = parts.first {
            switch digits.count {
            case 1, 2: hour = Int(digits); minute = 0
            case 3: hour = Int(digits.prefix(1)); minute = Int(digits.suffix(2))
            case 4: hour = Int(digits.prefix(2)); minute = Int(digits.suffix(2))
            default: break
            }
        }
        guard let hour, let minute, (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        return hour * 60 + minute
    }
}

/// A small HH:mm field. Commits when focus leaves or Return is pressed; anything unreadable snaps back.
private struct MinuteField: View {
    static let width: CGFloat = 44

    @Binding var minutes: Int
    @State private var text = ""
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.plain)
            .font(.system(size: 11, design: .monospaced))
            .multilineTextAlignment(.center)
            .padding(.vertical, 3)
            .frame(width: Self.width)
            .background(RoundedRectangle(cornerRadius: 5).fill(Theme.chipFill(scheme)))
            .focused($focused)
            .onAppear { text = SchoolClock.text(minutes) }
            .onChange(of: minutes) { _, value in if !focused { text = SchoolClock.text(value) } }
            .onChange(of: focused) { _, isFocused in if !isFocused { commit() } }
            .onSubmit { commit() }
    }

    private func commit() {
        if let value = SchoolClock.parse(text), value != minutes { minutes = value }
        text = SchoolClock.text(minutes)
    }
}
