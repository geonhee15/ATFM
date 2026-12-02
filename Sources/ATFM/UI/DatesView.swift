import SwiftUI

struct DatesView: View {
    @Bindable var store: DateStore
    @Bindable var external: ExternalCalendarSource
    @Bindable var holidays: HolidayStore
    var school: SchoolTicker
    @Environment(\.colorScheme) private var scheme
    @State private var editing: DateEntry?
    @State private var showEditor = false
    @State private var query = ""
    @State private var showBulk = false
    @State private var bulkCalendarID = ""
    @State private var bulkIncludesDday = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                header
                if let mode = ProcessInfo.processInfo.environment["ATFM_DEBUG_DATES_EDITOR"], !mode.isEmpty {   // snapshot the editor inline
                    let link = external.sample == nil ? nil : CalendarMirror(calendarID: "sample-google-personal")
                    let sample = mode == "time"   // "time": an event with a time range
                        ? DateEntry(title: "팀 회의", year: 2026, month: 9, day: 21, hour: 15, minute: 0, endHour: 16, endMinute: 30, mirror: link)
                        : DateEntry(title: "제주 여행", year: 2026, month: 9, day: 21, colorIndex: 3, showsInDday: true, mirror: link)
                    EntryEditor(entry: sample, isNew: true, external: external) { _ in }
                        .card()
                }
                mirrorBanner
                searchBar
                if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                    searchResults
                }
                ClockCard()
                calendarCard
                selectedDayCard
                ddayCard
                holidayCard
                schoolCard
                SchoolTickerCard(ticker: school)
                mirrorCard
            }
            .padding(.bottom, 6)
        }
        .padding(.horizontal, 20)
        .onAppear {
            external.refresh(around: store.visibleMonth)
            if let q = UserDefaults.standard.string(forKey: "debugDatesSearch"), !q.isEmpty { query = q }
            if let mode = ProcessInfo.processInfo.environment["ATFM_DEBUG_DATES_BULK"], !mode.isEmpty {   // snapshot "모두 올리기" ("run": after it ran)
                beginBulk()
                if mode == "run" { runBulk() }
            }
        }
        .onChange(of: store.visibleMonth) { _, month in external.refresh(around: month) }
        .popover(isPresented: $showEditor, arrowEdge: .top) {
            if let editing {
                EntryEditor(entry: editing, isNew: !store.entries.contains { $0.id == editing.id }, external: external) { result in
                    switch result {
                    case .save(let entry): store.update(entry)
                    case .delete(let id): store.delete(id)
                    case .cancel: break
                    }
                    showEditor = false
                }
            }
        }
    }

    private var header: some View {
        HStack {
            Text("날짜")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer()
            Button("오늘") { store.goToday() }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.accent)
        }
        .padding(.horizontal, 2)
    }

    // MARK: 계정 캘린더 사본 (구글 캘린더에도 추가)

    /// Shown only when a copy could not be written or removed.
    @ViewBuilder
    private var mirrorBanner: some View {
        let pending = store.pendingMirrorCount
        if store.mirrorNotice != nil || pending > 0 {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                Text(store.mirrorNotice ?? "계정 캘린더에 아직 못 올린 일정이 \(pending)개 있어요.")
                    .font(.system(size: 11))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if pending > 0 {
                    Button("다시 시도") {
                        external.prepareMirroring()
                        store.retryPendingMirrors()
                    }
                    .controlSize(.mini)
                }
                if store.mirrorNotice != nil {
                    Button { store.dismissMirrorNotice() } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("닫기")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .card()
        }
    }

    // MARK: Search

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("일정 · 기념일 · 학교 일정 · 공휴일 검색", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .card()
    }

    private var searchResults: some View {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        let hits = store.search(query)
        let school = external.events.filter { $0.title.lowercased().contains(needle) || ($0.location?.lowercased().contains(needle) ?? false) }
            .sorted { $0.start < $1.start }
        let holidayHits = holidays.searchAll(needle)
        let f: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR"); f.dateFormat = "M월 d일 (E)"; return f }()
        let total = hits.count + school.count + holidayHits.count
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(total == 0 ? "결과 없음" : "결과 \(total)개 · 클릭하면 그 날짜로")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 4)
            ForEach(hits.prefix(20)) { hit in
                resultRow(color: hit.entry.color, title: hit.entry.title, date: f.string(from: hit.date),
                          tag: hit.entry.showsInDday && !hit.entry.showsInCalendar ? "D-day" : (hit.entry.repeatRule == .none ? "일정" : hit.entry.repeatRule.title)) {
                    store.jump(to: hit.date)
                }
            }
            ForEach(school.prefix(10)) { event in
                resultRow(color: event.color, title: event.title, date: f.string(from: event.start), tag: "학교") { store.jump(to: event.start) }
            }
            ForEach(holidayHits.prefix(10)) { holiday in
                resultRow(color: .red, title: "\(holiday.flag) \(holiday.title)", date: f.string(from: holiday.date), tag: holiday.isPublic ? "공휴일" : "기념일") {
                    store.jump(to: holiday.date)
                }
            }
            Spacer().frame(height: 6)
        }
        .card()
    }

    private func resultRow(color: Color, title: String, date: String, tag: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 4, height: 16)
                Text(title).font(.system(size: 12, weight: .medium)).lineLimit(1)
                Spacer()
                Text(tag).font(.system(size: 9)).foregroundStyle(.tertiary)
                Text(date).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Calendar

    private var calendarCard: some View {
        VStack(spacing: 6) {
            HStack {
                Button { store.shiftMonth(-1) } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                Spacer()
                Text(Self.monthTitle(store.visibleMonth))
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button { store.shiftMonth(1) } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 4)
            HStack(spacing: 0) {
                ForEach(Array(["일", "월", "화", "수", "목", "금", "토"].enumerated()), id: \.offset) { index, name in
                    Text(name)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(index == 0 ? Color.red.opacity(0.8) : index == 6 ? Color.blue.opacity(0.8) : Color.secondary)
                        .frame(maxWidth: .infinity)
                }
            }
            let grid = store.monthGrid()
            let calendar = Calendar.current
            let month = calendar.component(.month, from: store.visibleMonth)
            let today = calendar.startOfDay(for: Date())
            VStack(spacing: 2) {
                ForEach(0..<6, id: \.self) { row in
                    HStack(spacing: 2) {
                        ForEach(0..<7, id: \.self) { column in
                            let day = grid[row * 7 + column]
                            DayCell(day: day,
                                    inMonth: calendar.component(.month, from: day) == month,
                                    isToday: day == today,
                                    isSelected: day == store.selectedDay,
                                    weekday: column,
                                    events: store.events(on: day),
                                    external: external.events(on: day),
                                    isHoliday: holidays.isKoreanPublicHoliday(day),
                                    holidayFlags: holidays.holidays(on: day).filter { $0.region != "kr" }.map(\.flag)) {
                                store.selectedDay = day
                            } add: {
                                store.selectedDay = day
                                beginAdd(on: day, dday: false)
                            }
                            .contextMenu {
                                Button { store.selectedDay = day; beginAdd(on: day, dday: false) } label: { Label("이 날에 일정 추가", systemImage: "plus") }
                                let dayEvents = store.events(on: day)
                                if !dayEvents.isEmpty {
                                    Divider()
                                    ForEach(dayEvents) { event in
                                        Menu(event.title.isEmpty ? "(제목 없음)" : event.title) { contextMenu(for: event) }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .card()
    }

    private var selectedDayCard: some View {
        let events = store.events(on: store.selectedDay)
        let schoolEvents = external.events(on: store.selectedDay)
        let dayHolidays = holidays.holidays(on: store.selectedDay)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(Self.dayTitle(store.selectedDay))
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Button {
                    beginAdd(on: store.selectedDay, dday: false)
                } label: {
                    Label("일정 추가", systemImage: "plus")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.accent)
            }
            ForEach(dayHolidays) { holiday in
                HStack(spacing: 8) {
                    Text(holiday.flag).font(.system(size: 12))
                    Text(holiday.title)
                        .font(.system(size: 12, weight: holiday.isPublic && holiday.region == "kr" ? .semibold : .medium))
                        .foregroundStyle(holiday.isPublic && holiday.region == "kr" ? Color.red : Color.primary)
                        .lineLimit(1)
                    Spacer()
                    Text(holiday.region == "intl" ? "국제 기념일" : holiday.isPublic ? "공휴일" : "기념일")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
            }
            if events.isEmpty && schoolEvents.isEmpty && dayHolidays.isEmpty {
                Text("일정 없음 · 더블클릭 또는 우클릭으로 추가")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            } else {
                ForEach(events) { event in
                    EventRow(entry: event, day: store.selectedDay) { begin(edit: event) }
                        .contextMenu { contextMenu(for: event) }
                }
                ForEach(schoolEvents) { event in
                    ExternalEventRow(event: event)
                        .contextMenu {
                            Button { external.openInCalendarApp(event) } label: { Label("캘린더 앱에서 열기", systemImage: "calendar") }
                            Button { external.toggleCalendar(event.calendarID) } label: { Label("'\(event.calendarTitle)' 캘린더 숨기기", systemImage: "eye.slash") }
                        }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    // MARK: D-days

    private var ddayCard: some View {
        let items = store.ddays()
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("D-days")
                    .font(.system(size: 12, weight: .semibold))
                Spacer()
                Button {
                    beginAdd(on: Calendar.current.startOfDay(for: Date()), dday: true)
                } label: {
                    Label("기념일 추가", systemImage: "plus")
                        .font(.system(size: 11, weight: .medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.accent)
            }
            .padding(.bottom, 2)
            if items.isEmpty {
                Text("아직 없어요. 기념일을 추가하거나, 일정에서 'D-day에 표시'를 켜 보세요.")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(items) { info in
                    DDayRow(info: info) { begin(edit: info.entry) }
                        .contextMenu { contextMenu(for: info.entry) }
                    if info.id != items.last?.id { Divider() }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }

    // MARK: 공휴일 · 기념일

    private var holidayCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: "flag.2.crossed")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("공휴일 · 기념일")
                        .font(.system(size: 14, weight: .semibold))
                    Text(holidayStatus)
                        .font(.system(size: 11))
                        .foregroundStyle(holidays.lastError == nil ? Color.secondary : Color.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Button { holidays.refreshAll() } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("공휴일 데이터 새로 받기")
            }
            VStack(spacing: 6) {
                holidayToggle("🇰🇷 대한민국 공휴일", "설·추석·대체공휴일 포함 · 날짜가 빨갛게", isOn: $holidays.showKorean)
                holidayToggle("🇰🇷 한국 기념일", "식목일 · 어버이날 · 스승의날 · 국군의날 등", isOn: $holidays.showKoreanObservances)
                holidayToggle("🌐 국제 기념일", "세계 여성의 날 · 지구의 날 · 핼러윈 등", isOn: $holidays.showInternationalDays)
            }
            .padding(.leading, 40)
            DisclosureGroup {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), spacing: 6, alignment: .leading)], alignment: .leading, spacing: 4) {
                    ForEach(HolidayCountry.all) { country in
                        Toggle(isOn: Binding(get: { holidays.countries.contains(country.code) }, set: { _ in holidays.toggleCountry(country.code) })) {
                            Text("\(country.flag) \(country.name)").font(.system(size: 12))
                        }
                        .toggleStyle(.checkbox)
                        .controlSize(.small)
                    }
                }
                .padding(.top, 4)
            } label: {
                Text("다른 나라 공휴일 · \(holidays.activeCountries.count)개 나라")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.leading, 40)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .card()
    }

    private func holidayToggle(_ title: String, _ subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12, weight: .medium))
                Text(subtitle).font(.system(size: 10)).foregroundStyle(.tertiary).lineLimit(1)
            }
            Spacer()
            Toggle("", isOn: isOn).labelsHidden().toggleStyle(.switch).controlSize(.mini)
        }
    }

    private var holidayStatus: String {
        if let error = holidays.lastError { return error }
        if !holidays.fetching.isEmpty { return "공휴일 데이터를 받는 중…" }
        if let date = holidays.lastRefresh {
            let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR"); f.dateFormat = "M월 d일 HH:mm"
            return "Google 공휴일 캘린더 · \(f.string(from: date)) 갱신 · 일주일마다 자동"
        }
        return "Google 공휴일 캘린더에서 가져와요 (내려받기 전엔 내장 목록)."
    }

    // MARK: 학교 스케줄 (macOS 캘린더 앱에서 가져오기)

    private var schoolCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: "graduationcap")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("학교 스케줄 보이기")
                        .font(.system(size: 14, weight: .semibold))
                    Text(schoolSubtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Toggle("", isOn: $external.isEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }
            if external.isEnabled {
                if external.isDenied {
                    HStack(spacing: 8) {
                        Text("캘린더 접근이 꺼져 있어요.")
                            .font(.system(size: 11))
                            .foregroundStyle(.red)
                        Button("설정 열기") { external.openPrivacySettings() }
                            .controlSize(.mini)
                    }
                    .padding(.leading, 40)
                } else if !external.hasAccess {
                    HStack(spacing: 8) {
                        Text("캘린더 접근 권한이 필요해요.")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Button("권한 요청") { external.requestAccess() }
                            .controlSize(.mini)
                    }
                    .padding(.leading, 40)
                } else if external.calendars.isEmpty {
                    Text("캘린더 앱에 연결된 캘린더가 없어요. 시스템 설정 › 인터넷 계정에서 학교 계정을 추가하고 '캘린더'를 켜 주세요.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 40)
                } else {
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(external.groupedCalendars, id: \.account) { group in
                                HStack {
                                    Text(group.account)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    let allOn = group.calendars.allSatisfy { external.selectedIDs.contains($0.id) }
                                    Button(allOn ? "모두 해제" : "모두 선택") { external.selectAll(in: group.account, on: !allOn) }
                                        .buttonStyle(.plain)
                                        .font(.system(size: 10))
                                        .foregroundStyle(Theme.accent)
                                }
                                .padding(.top, 4)
                                ForEach(group.calendars) { calendar in
                                    Toggle(isOn: Binding(get: { external.selectedIDs.contains(calendar.id) },
                                                         set: { _ in external.toggleCalendar(calendar.id) })) {
                                        HStack(spacing: 6) {
                                            Circle().fill(calendar.color).frame(width: 8, height: 8)
                                            Text(calendar.title).font(.system(size: 12)).lineLimit(1)
                                        }
                                    }
                                    .toggleStyle(.checkbox)
                                    .controlSize(.small)
                                }
                            }
                        }
                        .padding(.top, 4)
                    } label: {
                        Text("가져올 캘린더 · \(external.selectedCalendars.count)개 선택")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.leading, 40)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .card()
    }

    private var schoolSubtitle: String {
        if !external.isEnabled { return "이 Mac의 캘린더 앱에 연결된 계정(학교 구글 계정 등)의 일정을 달력에 함께 보여줘요." }
        let count = external.events.count
        return count == 0 ? "이번 달 가져온 일정이 없어요. 아래에서 캘린더를 골라 보세요." : "이번 달 \(count)개 일정을 가져왔어요 (읽기 전용 · 링 모양 점)."
    }

    // MARK: 구글 캘린더에 한꺼번에 올리기

    private var mirrorCard: some View {
        let waiting = store.entriesWithoutMirror(includingDdayOnly: false).count
        let ddayOnly = store.entriesWithoutMirror(includingDdayOnly: true).count - waiting
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("구글 캘린더에 올리기")
                        .font(.system(size: 14, weight: .semibold))
                    Text(mirrorSubtitle(waiting: waiting, ddayOnly: ddayOnly))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            if showBulk {
                bulkPanel(waiting: waiting, ddayOnly: ddayOnly)
                    .padding(.leading, 40)
            } else {
                if let last = store.lastBulkMirror {
                    bulkReport(last)
                        .padding(.leading, 40)
                }
                if waiting + ddayOnly > 0 {
                    Button("모두 올리기…") { beginBulk() }
                        .controlSize(.small)
                        .padding(.leading, 40)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .card()
        .onChange(of: external.writableCalendars) { _, _ in
            // Access was just granted: pick the calendar that could not be chosen before.
            if showBulk, bulkCalendarID.isEmpty, let id = external.defaultMirrorCalendarID { bulkCalendarID = id }
        }
    }

    private func mirrorSubtitle(waiting: Int, ddayOnly: Int) -> String {
        let mirrored = store.entries.filter { $0.mirror != nil }.count
        if waiting + ddayOnly == 0 {
            return mirrored == 0 ? "ATFM에만 있는 일정을 한꺼번에 구글(계정) 캘린더에도 추가해요. 지금은 올릴 일정이 없어요."
                                 : "일정 \(mirrored)개가 모두 구글(계정) 캘린더에도 있어요."
        }
        var parts: [String] = []
        if waiting > 0 { parts.append("일정 \(waiting)개") }
        if ddayOnly > 0 { parts.append("D-day 기념일 \(ddayOnly)개") }
        let text = "ATFM에만 있는 \(parts.joined(separator: " · "))를 한꺼번에 구글(계정) 캘린더에도 추가할 수 있어요."
        return mirrored == 0 ? text : text + " 이미 올라간 일정은 \(mirrored)개예요."
    }

    private func bulkPanel(waiting: Int, ddayOnly: Int) -> some View {
        let count = waiting + (bulkIncludesDday ? ddayOnly : 0)
        let ready = external.mirrorState == .ready
        return VStack(alignment: .leading, spacing: 6) {
            if ready {
                Picker("올릴 캘린더", selection: $bulkCalendarID) {
                    if external.calendarInfo(bulkCalendarID) == nil {
                        Text("캘린더 고르기").tag(bulkCalendarID)
                    }
                    ForEach(external.groupedWritableCalendars, id: \.account) { group in
                        Section(group.account) {
                            ForEach(group.calendars) { calendar in
                                Text(calendar.title).tag(calendar.id)
                            }
                        }
                    }
                }
                if ddayOnly > 0 {
                    Toggle("D-day에만 있는 기념일 \(ddayOnly)개도 올리기", isOn: $bulkIncludesDday)
                        .toggleStyle(.checkbox)
                }
                Text("아직 안 올라간 일정 \(count)개를 이 캘린더에 추가해요 (지난 일정 · 반복 일정 포함). 이미 올라간 일정은 그대로 둬요.")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                MirrorSetupHelp(state: external.mirrorState, external: external)
            }
            HStack {
                Spacer()
                Button("취소") { showBulk = false }
                if ready {
                    Button("\(count)개 올리기") { runBulk() }
                        .disabled(count == 0 || external.calendarInfo(bulkCalendarID) == nil)
                }
            }
        }
        .controlSize(.small)
    }

    /// What the last "모두 올리기" did, with 되돌리기.
    private func bulkReport(_ last: DateStore.BulkMirror) -> some View {
        let name = external.calendarInfo(last.calendarID)?.title ?? "계정"
        var text: String
        if last.written == 0 {
            if let reason = last.stoppedBy { text = "올리지 못했어요 · \(reason)" }
            else if last.failed > 0 { text = "일정 \(last.failed)개를 올리지 못했어요. 탭 맨 위 안내에서 다시 시도할 수 있어요." }
            else { text = "올릴 일정이 없었어요." }
        } else {
            text = "일정 \(last.written)개를 '\(name)' 캘린더에 올렸어요."
            if last.failed > 0 { text += " \(last.failed)개는 실패했어요 (탭 맨 위 안내에서 다시 시도)." }
            if let reason = last.stoppedBy { text += " 도중에 멈췄어요 · \(reason)" }
        }
        let clean = last.written > 0 && last.failed == 0 && last.stoppedBy == nil
        return HStack(alignment: .top, spacing: 6) {
            Image(systemName: clean ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 11))
                .foregroundStyle(clean ? Color.green : Color.orange)
            Text(text)
                .font(.system(size: 11))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if !last.entryIDs.isEmpty {
                Button("되돌리기") { store.undoLastBulkMirror() }
                    .controlSize(.mini)
                    .help("방금 올린 사본을 계정 캘린더에서 지우고 ATFM 전용으로 되돌려요")
            }
            Button { store.dismissBulkMirrorReport() } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("닫기")
        }
    }

    private func beginBulk() {
        external.prepareMirroring()     // loads the calendar list; asks for calendar access the first time
        bulkCalendarID = external.defaultMirrorCalendarID ?? ""
        bulkIncludesDday = store.entriesWithoutMirror(includingDdayOnly: false).isEmpty
        showBulk = true
    }

    private func runBulk() {
        let result = store.mirrorAll(to: bulkCalendarID, includingDdayOnly: bulkIncludesDday)
        if result.written > 0 { external.mirrorCalendarID = bulkCalendarID }
        showBulk = false
    }

    // MARK: Context menu (우클릭)

    @ViewBuilder
    private func contextMenu(for entry: DateEntry) -> some View {
        Button { begin(edit: entry) } label: { Label("수정…", systemImage: "pencil") }
        Divider()
        Button {
            var copy = entry; copy.showsInDday.toggle()
            if !copy.showsInDday && !copy.showsInCalendar { copy.showsInCalendar = true }
            store.update(copy)
        } label: {
            Label(entry.showsInDday ? "D-day에서 빼기" : "D-day에 표시", systemImage: "flag")
        }
        Button {
            var copy = entry; copy.showsInCalendar.toggle()
            if !copy.showsInCalendar && !copy.showsInDday { copy.showsInDday = true }
            store.update(copy)
        } label: {
            Label(entry.showsInCalendar ? "캘린더에서 빼기" : "캘린더에 표시", systemImage: "calendar")
        }
        Button {
            var copy = entry
            if copy.mirror != nil {
                copy.mirror = nil
            } else {
                external.prepareMirroring()
                // Nothing to write to yet (no access / no account): open the editor, which explains what is missing.
                guard let id = external.defaultMirrorCalendarID else { begin(edit: entry); return }
                copy.mirror = CalendarMirror(calendarID: id)
            }
            store.update(copy)
        } label: {
            Label(entry.mirror == nil ? "구글 캘린더에도 추가" : "구글 캘린더에서 빼기",
                  systemImage: entry.mirror == nil ? "arrow.triangle.2.circlepath" : "xmark.circle")
        }
        if entry.showsInDday {
            Button {
                var copy = entry; copy.ddayStyle = entry.style == .elapsed ? .countdown : .elapsed
                store.update(copy)
            } label: {
                Label(entry.style == .elapsed ? "크게 표시: 기념일까지 D-" : "크게 표시: 처음부터 D+", systemImage: "arrow.left.arrow.right")
            }
        }
        Menu("반복") {
            ForEach(DateEntry.Repeat.allCases) { rule in
                Button {
                    var copy = entry; copy.repeatRule = rule; store.update(copy)
                } label: {
                    if entry.repeatRule == rule { Label(rule.title, systemImage: "checkmark") } else { Text(rule.title) }
                }
            }
        }
        Menu("색") {
            ForEach(Array(DateEntry.palette.enumerated()), id: \.offset) { index, _ in
                Button {
                    var copy = entry; copy.colorIndex = index; store.update(copy)
                } label: {
                    let name = ["파랑", "빨강", "주황", "초록", "보라", "분홍", "회색"][index]
                    if entry.colorIndex == index { Label(name, systemImage: "checkmark") } else { Text(name) }
                }
            }
        }
        Button {
            var copy = entry; copy.id = UUID(); copy.title += " 사본"; copy.createdAt = Date()
            store.add(copy)
        } label: { Label("복제", systemImage: "plus.square.on.square") }
        Divider()
        Button(role: .destructive) { store.delete(entry.id) } label: { Label("삭제", systemImage: "trash") }
    }

    // MARK: Editing

    private func beginAdd(on day: Date, dday: Bool) {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: day)
        var entry = DateEntry(title: "", year: c.year ?? 2026, month: c.month ?? 1, day: c.day ?? 1,
                              colorIndex: dday ? 1 : 0, showsInCalendar: !dday, showsInDday: dday,
                              repeatRule: dday ? .yearly : .none)
        if !dday, external.mirrorByDefault {
            // "구글 캘린더에도 추가" was on for the last new event: start with it on again.
            external.loadCalendarsIfPossible()
            entry.mirror = CalendarMirror(calendarID: external.defaultMirrorCalendarID ?? "")
        }
        editing = entry
        showEditor = true
    }

    private func begin(edit entry: DateEntry) {
        editing = entry
        showEditor = true
    }

    static func monthTitle(_ date: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR"); f.dateFormat = "yyyy년 M월"
        return f.string(from: date)
    }

    static func dayTitle(_ date: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR"); f.dateFormat = "M월 d일 (E)"
        let calendar = Calendar.current
        let text = f.string(from: date)
        return calendar.isDateInToday(date) ? text + " · 오늘" : text
    }
}

// MARK: - Clock

private struct ClockCard: View {
    @Environment(\.bubbleVisible) private var visible

    var body: some View {
        TimelineView(.periodic(from: .now, by: visible ? 1 : 3600)) { context in
            let now = context.date
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.dateText(now))
                        .font(.system(size: 15, weight: .semibold))
                    Text(Self.subText(now))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(Self.timeText(now))
                    .font(.system(size: 26, weight: .medium, design: .rounded))
                    .monospacedDigit()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .card()
        }
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR"); f.dateFormat = "yyyy년 M월 d일 EEEE"; return f
    }()
    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR"); f.dateFormat = "HH:mm:ss"; return f
    }()

    static func dateText(_ date: Date) -> String { dateFormatter.string(from: date) }
    static func timeText(_ date: Date) -> String { timeFormatter.string(from: date) }

    static func subText(_ date: Date) -> String {
        let calendar = Calendar.current
        let dayOfYear = calendar.ordinality(of: .day, in: .year, for: date) ?? 0
        let week = calendar.component(.weekOfYear, from: date)
        let daysInYear = calendar.range(of: .day, in: .year, for: date)?.count ?? 365
        return "올해 \(dayOfYear)일째 · \(week)주차 · \(daysInYear - dayOfYear)일 남음"
    }
}

// MARK: - Calendar cell

private struct DayCell: View {
    let day: Date
    let inMonth: Bool
    let isToday: Bool
    let isSelected: Bool
    let weekday: Int
    let events: [DateEntry]
    var external: [ExternalEvent] = []
    var isHoliday = false
    var holidayFlags: [String] = []
    let select: () -> Void
    let add: () -> Void

    private var number: String { "\(Calendar.current.component(.day, from: day))" }

    private var numberColor: Color {
        if isToday { return .white }
        if !inMonth { return Color.secondary.opacity(0.4) }
        if weekday == 0 || isHoliday { return Color.red.opacity(0.85) }
        if weekday == 6 { return Color.blue.opacity(0.85) }
        return .primary
    }

    var body: some View {
        VStack(spacing: 2) {
            Text(number)
                .font(.system(size: 11, weight: isToday || isHoliday ? .bold : .medium))
                .foregroundStyle(numberColor)
                .frame(width: 20, height: 20)
                .background(Circle().fill(isToday ? Theme.accent : Color.clear))
                .overlay(alignment: .topTrailing) {
                    if !holidayFlags.isEmpty {
                        Text(holidayFlags.prefix(2).joined())
                            .font(.system(size: 6))
                            .offset(x: 7, y: -2)
                    }
                }
            let singles = events.filter { !$0.isMultiDay }
            let spans = events.filter(\.isMultiDay)
            HStack(spacing: 2) {
                ForEach(singles.prefix(3)) { event in
                    Circle().fill(event.color).frame(width: 4, height: 4)
                }
                ForEach(external.prefix(max(0, 4 - min(singles.count, 3)))) { event in
                    Circle().strokeBorder(event.color, lineWidth: 1.2).frame(width: 5, height: 5)
                }
                if singles.count > 3 || external.count > 4 - min(singles.count, 3) {
                    Text("+").font(.system(size: 7)).foregroundStyle(.secondary)
                }
            }
            .frame(height: 5)
            VStack(spacing: 1) {
                ForEach(spans.prefix(2)) { event in
                    SpanBar(color: event.color, isStart: event.isSpanStart(day), isEnd: event.isSpanEnd(day))
                }
            }
            .frame(height: spans.isEmpty ? 0 : 5)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 40)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isSelected ? Theme.accent.opacity(0.14) : Color.clear)
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: add)
        .onTapGesture(perform: select)
        .opacity(inMonth ? 1 : 0.7)
    }
}

/// A slice of a multi-day event: rounded on the first/last day so the run reads as one bar.
private struct SpanBar: View {
    let color: Color
    let isStart: Bool
    let isEnd: Bool

    var body: some View {
        UnevenRoundedRectangle(topLeadingRadius: isStart ? 2 : 0, bottomLeadingRadius: isStart ? 2 : 0,
                               bottomTrailingRadius: isEnd ? 2 : 0, topTrailingRadius: isEnd ? 2 : 0)
            .fill(color.opacity(0.85))
            .frame(height: 2)
            .padding(.leading, isStart ? 3 : -1)
            .padding(.trailing, isEnd ? 3 : -1)
    }
}

private struct EventRow: View {
    let entry: DateEntry
    /// The day this row is listed under (a span shows a different time on its first and last day).
    let day: Date
    let edit: () -> Void
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2).fill(entry.color).frame(width: 4, height: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.title.isEmpty ? "(제목 없음)" : entry.title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                if entry.isMultiDay {
                    Text(entry.rangeText).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                } else if !entry.note.isEmpty {
                    Text(entry.note).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if entry.repeatRule != .none {
                Text(entry.repeatRule.title).font(.system(size: 10)).foregroundStyle(.tertiary)
            }
            if entry.showsInDday {
                Image(systemName: "flag.fill").font(.system(size: 9)).foregroundStyle(entry.color)
            }
            if let mirror = entry.mirror {
                Image(systemName: mirror.needsWrite ? "exclamationmark.arrow.triangle.2.circlepath" : "arrow.triangle.2.circlepath")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(mirror.needsWrite ? Color.orange : Color.secondary)
                    .help(mirror.needsWrite ? "계정 캘린더에 아직 못 올렸어요" : "구글(계정) 캘린더에도 있는 일정")
            }
            Text(entry.timeText(on: day) ?? "종일")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8).fill(hovering ? Theme.hoverFill(scheme) : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture(perform: edit)
        .onHover { hovering = $0 }
        .help("클릭: 편집 · 우클릭: 더 많은 옵션")
    }
}

private struct ExternalEventRow: View {
    let event: ExternalEvent
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2).strokeBorder(event.color, lineWidth: 1.5).frame(width: 4, height: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(event.title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Text(event.location.map { "\(event.calendarTitle) · \($0)" } ?? event.calendarTitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Image(systemName: "graduationcap.fill").font(.system(size: 9)).foregroundStyle(event.color)
            Text(event.timeText)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8).fill(hovering ? Theme.hoverFill(scheme) : Color.clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .help("캘린더 앱에서 가져온 일정 · 우클릭으로 열기")
    }
}

private struct DDayRow: View {
    let info: DDayInfo
    let edit: () -> Void
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme

    /// 처음부터 D+ → blue, 기념일까지 D- / D-Day → red (the user's convention).
    private var labelColor: Color {
        info.isElapsed ? Color(red: 0.25, green: 0.50, blue: 0.95) : Color(red: 0.92, green: 0.27, blue: 0.30)
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(info.label)
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(labelColor)
                .frame(minWidth: 64, alignment: .leading)
            VStack(alignment: .leading, spacing: 1) {
                Text(info.entry.title.isEmpty ? "(제목 없음)" : info.entry.title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Text(info.secondary)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if info.entry.showsInCalendar {
                Image(systemName: "calendar").font(.system(size: 10)).foregroundStyle(.tertiary).help("캘린더에도 표시")
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8).fill(hovering ? Theme.hoverFill(scheme) : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture(perform: edit)
        .onHover { hovering = $0 }
        .help("클릭: 편집 · 우클릭: 더 많은 옵션")
    }
}

/// What is still missing before a copy can be written (no calendar access, no account), with the button that fixes it.
private struct MirrorSetupHelp: View {
    let state: ExternalCalendarSource.MirrorState
    let external: ExternalCalendarSource

    var body: some View {
        switch state {
        case .ready:
            EmptyView()
        case .denied:
            row("캘린더 접근이 꺼져 있어요.", tone: .red, button: "설정 열기") { external.openPrivacySettings() }
        case .needsPermission:
            row("캘린더 접근 권한이 필요해요.", tone: .secondary, button: "권한 요청") { external.requestAccess() }
        case .noCalendars:
            row("쓸 수 있는 계정 캘린더가 없어요. 시스템 설정 › 인터넷 계정에서 Google 계정을 추가하고 '캘린더'를 켜 주세요.",
                tone: .secondary, button: "인터넷 계정 열기") { external.openInternetAccounts() }
        }
    }

    private func row(_ text: String, tone: Color, button: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text)
                .font(.system(size: 10))
                .foregroundStyle(tone)
                .fixedSize(horizontal: false, vertical: true)
            Button(button, action: action)
                .controlSize(.mini)
        }
    }
}

// MARK: - Editor

private struct EntryEditor: View {
    enum Result { case save(DateEntry), delete(UUID), cancel }

    @State var entry: DateEntry
    let isNew: Bool
    let external: ExternalCalendarSource
    let finish: (Result) -> Void
    /// The entry already had a copy in an account calendar when the editor opened.
    private let wasMirrored: Bool

    @State private var date: Date
    @State private var time: Date
    @State private var endTime: Date
    @State private var hasEndTime: Bool
    @State private var endDate: Date
    @State private var hasEnd: Bool
    @FocusState private var titleFocused: Bool

    init(entry: DateEntry, isNew: Bool, external: ExternalCalendarSource, finish: @escaping (Result) -> Void) {
        _entry = State(initialValue: entry)
        self.isNew = isNew
        self.external = external
        self.finish = finish
        wasMirrored = !isNew && entry.mirror?.isWritten == true
        _date = State(initialValue: entry.date)
        _endDate = State(initialValue: entry.isMultiDay ? entry.endDate : (Calendar.current.date(byAdding: .day, value: 1, to: entry.date) ?? entry.date))
        _hasEnd = State(initialValue: entry.isMultiDay)
        var t = DateComponents(); t.hour = entry.hour ?? 9; t.minute = entry.minute ?? 0
        _time = State(initialValue: Calendar.current.date(from: t) ?? Date())
        var e = DateComponents(); e.hour = entry.endHour ?? ((entry.hour ?? 9) + 1) % 24; e.minute = entry.endMinute ?? entry.minute ?? 0
        _endTime = State(initialValue: Calendar.current.date(from: e) ?? Date())
        _hasEndTime = State(initialValue: entry.hasEndTime)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(isNew ? (entry.showsInDday && !entry.showsInCalendar ? "기념일 추가" : "일정 추가") : "편집")
                .font(.system(size: 13, weight: .semibold))
            TextField("제목", text: $entry.title)
                .textFieldStyle(.roundedBorder)
                .focused($titleFocused)
            DatePicker(hasEnd ? "시작" : "날짜", selection: $date, displayedComponents: .date)
                .datePickerStyle(.compact)
            Toggle("기간 (며칠부터 며칠까지)", isOn: $hasEnd)
            if hasEnd {
                DatePicker("종료", selection: $endDate, in: date..., displayedComponents: .date)
                    .datePickerStyle(.compact)
                Text("\(spanDaysPreview)일간")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
            Toggle("시간", isOn: Binding(get: { entry.hasTime }, set: { on in
                if on { entry.hour = Calendar.current.component(.hour, from: time); entry.minute = Calendar.current.component(.minute, from: time) }
                else { entry.hour = nil; entry.minute = nil }
            }))
            if entry.hasTime {
                HStack(spacing: 6) {
                    DatePicker("", selection: $time, displayedComponents: .hourAndMinute)
                        .datePickerStyle(.compact)
                        .labelsHidden()
                    if hasEndTime {
                        Text("부터").font(.system(size: 11)).foregroundStyle(.secondary)
                        DatePicker("", selection: $endTime, displayedComponents: .hourAndMinute)
                            .datePickerStyle(.compact)
                            .labelsHidden()
                        Text("까지").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                Toggle("끝나는 시간 (몇 시부터 몇 시까지)", isOn: Binding(get: { hasEndTime }, set: { on in
                    // Turning it on starts from one hour after the start time.
                    if on { endTime = Calendar.current.date(byAdding: .hour, value: 1, to: time) ?? time }
                    hasEndTime = on
                }))
                if hasEndTime {
                    Text(endTimeHint)
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            TextField("메모 (선택)", text: $entry.note)
                .textFieldStyle(.roundedBorder)
            HStack(spacing: 6) {
                Text("색").font(.system(size: 11)).foregroundStyle(.secondary)
                ForEach(Array(DateEntry.palette.enumerated()), id: \.offset) { index, color in
                    Circle().fill(color).frame(width: 16, height: 16)
                        .overlay(Circle().strokeBorder(Color.primary.opacity(entry.colorIndex == index ? 0.7 : 0), lineWidth: 2))
                        .onTapGesture { entry.colorIndex = index }
                }
            }
            Divider()
            Toggle("캘린더에 표시", isOn: $entry.showsInCalendar)
            Toggle("D-day에 표시", isOn: $entry.showsInDday)
            Picker("반복", selection: $entry.repeatRule) {
                ForEach(DateEntry.Repeat.allCases) { rule in Text(rule.title).tag(rule) }
            }
            .pickerStyle(.segmented)
            Text(repeatHint)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            if entry.showsInDday {
                Picker("크게 표시", selection: Binding(get: { entry.style }, set: { entry.ddayStyle = $0 })) {
                    ForEach(DateEntry.DDayStyle.allCases) { style in Text(style.title).tag(style) }
                }
                .pickerStyle(.segmented)
                HStack(spacing: 6) {
                    Circle().fill(Color(red: 0.92, green: 0.27, blue: 0.30)).frame(width: 8, height: 8)
                    Text("기념일까지는 빨강").font(.system(size: 10)).foregroundStyle(.tertiary)
                    Circle().fill(Color(red: 0.25, green: 0.50, blue: 0.95)).frame(width: 8, height: 8)
                    Text("처음부터는 파랑").font(.system(size: 10)).foregroundStyle(.tertiary)
                }
                if entry.style == .elapsed {
                    Toggle("시작일을 1일로 세기 (D+1부터)", isOn: Binding(get: { entry.startsAtOne }, set: { entry.countsStartAsOne = $0 }))
                }
            }
            Divider()
            mirrorSection
            HStack {
                if !isNew {
                    Button("삭제", role: .destructive) { finish(.delete(entry.id)) }
                }
                Spacer()
                Button("취소") { finish(.cancel) }
                Button("저장") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!entry.showsInCalendar && !entry.showsInDday)
            }
        }
        .controlSize(.small)
        .padding(14)
        .frame(width: 280)
        .onAppear {
            titleFocused = true
            external.loadCalendarsIfPossible()
        }
        .onChange(of: external.writableCalendars) { _, _ in
            // Access was just granted: fill in the calendar that could not be picked before.
            if entry.mirror?.calendarID.isEmpty == true, let id = external.defaultMirrorCalendarID {
                entry.mirror = CalendarMirror(calendarID: id)
            }
        }
    }

    // MARK: 구글 캘린더에도 추가

    @ViewBuilder
    private var mirrorSection: some View {
        Toggle("구글 캘린더에도 추가", isOn: Binding(get: { entry.mirror != nil }, set: { on in
            if on {
                external.prepareMirroring()
                entry.mirror = CalendarMirror(calendarID: external.defaultMirrorCalendarID ?? "")
            } else {
                entry.mirror = nil
            }
        }))
        if let mirror = entry.mirror {
            if external.mirrorState != .ready {
                MirrorSetupHelp(state: external.mirrorState, external: external)
            } else {
                Picker("캘린더", selection: Binding(get: { entry.mirror?.calendarID ?? "" },
                                                 set: { entry.mirror = CalendarMirror(calendarID: $0) })) {
                    if external.calendarInfo(mirror.calendarID) == nil {
                        Text(mirror.calendarID.isEmpty ? "캘린더 고르기" : "(없어진 캘린더)").tag(mirror.calendarID)
                    }
                    ForEach(external.groupedWritableCalendars, id: \.account) { group in
                        Section(group.account) {
                            ForEach(group.calendars) { calendar in
                                Text(calendar.title).tag(calendar.id)
                            }
                        }
                    }
                }
                Text(wasMirrored ? "이 캘린더에도 있는 일정이에요. 고치거나 지우면 같이 바뀌어요."
                                 : "저장하면 이 캘린더에도 같은 일정이 생기고, 고치거나 지우면 같이 바뀌어요. 이 Mac 캘린더 앱의 계정 동기화로 올라가요.")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else if wasMirrored {
            Text("저장하면 계정 캘린더에 있던 사본을 지워요.")
                .font(.system(size: 10))
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var spanDaysPreview: Int {
        let a = Calendar.current.startOfDay(for: date), b = Calendar.current.startOfDay(for: endDate)
        return max(1, (Calendar.current.dateComponents([.day], from: a, to: b).day ?? 0) + 1)
    }

    /// Spells out what the two times mean: how long, "다음 날" when the end is not after the start, or both days of a span.
    private var endTimeHint: String {
        let calendar = Calendar.current
        let s = calendar.dateComponents([.hour, .minute], from: time), e = calendar.dateComponents([.hour, .minute], from: endTime)
        let startMinutes = (s.hour ?? 0) * 60 + (s.minute ?? 0), endMinutes = (e.hour ?? 0) * 60 + (e.minute ?? 0)
        let startClock = String(format: "%02d:%02d", s.hour ?? 0, s.minute ?? 0)
        let endClock = String(format: "%02d:%02d", e.hour ?? 0, e.minute ?? 0)
        if hasEnd, spanDaysPreview > 1 {
            let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR"); f.dateFormat = "M/d"
            return "\(f.string(from: date)) \(startClock)부터 \(f.string(from: endDate)) \(endClock)까지"
        }
        if endMinutes <= startMinutes {
            return "다음 날 \(endClock)까지 · \(Self.durationText(endMinutes + 24 * 60 - startMinutes))"
        }
        return Self.durationText(endMinutes - startMinutes)
    }

    private static func durationText(_ minutes: Int) -> String {
        let hours = minutes / 60, rest = minutes % 60
        if hours == 0 { return "\(rest)분" }
        return rest == 0 ? "\(hours)시간" : "\(hours)시간 \(rest)분"
    }

    private var repeatHint: String {
        switch entry.repeatRule {
        case .none: return "지나면 D+N 으로 세어요."
        case .monthly: return "매월 같은 날짜까지 D-N 으로 세어요."
        case .yearly: return "매년 같은 날짜까지 D-N, 그리고 N주년 · 처음부터 D+N 도 보여줘요."
        }
    }

    private func save() {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        entry.year = c.year ?? entry.year
        entry.month = c.month ?? entry.month
        entry.day = c.day ?? entry.day
        if entry.hasTime {
            entry.hour = Calendar.current.component(.hour, from: time)
            entry.minute = Calendar.current.component(.minute, from: time)
        }
        if entry.hasTime, hasEndTime {
            entry.endHour = Calendar.current.component(.hour, from: endTime)
            entry.endMinute = Calendar.current.component(.minute, from: endTime)
        } else {
            entry.endHour = nil
            entry.endMinute = nil
        }
        entry.setEnd(hasEnd ? endDate : nil)
        if entry.title.trimmingCharacters(in: .whitespaces).isEmpty { entry.title = entry.showsInDday ? "기념일" : "일정" }
        // Remember the choice for the next new calendar event.
        if let id = entry.mirror?.calendarID, !id.isEmpty { external.mirrorCalendarID = id }
        if isNew, entry.showsInCalendar { external.mirrorByDefault = entry.mirror != nil }
        finish(.save(entry))
    }
}
