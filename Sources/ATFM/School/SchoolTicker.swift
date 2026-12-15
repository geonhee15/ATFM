import AppKit
import Observation

/// "학교 시간 알림": during school hours the menu-bar star turns into a short line now and then —
/// "12분 후 Science", "Science · 23분 후 끝남", "3분 후 점심" — and back.
///
/// Nothing is typed in: each day's lessons come from the school calendar the 날짜 tab already shows
/// ("학교 스케줄 보이기" — the Google account's calendars in Calendar.app), read fresh for that day.
/// ATFM entries with a time join in. Without either, it counts down to the end of school.
///
/// Built to cost next to nothing: today's timeline is worked out once and kept, a single one-shot timer
/// waits for the next turn (no polling, nothing per second), and nothing runs while the displays sleep
/// or outside the school window. The animation itself lives in `StatusTicker`.
@MainActor
@Observable
final class SchoolTicker {
    var isEnabled: Bool { didSet { defaults.set(isEnabled, forKey: Keys.enabled); settingsChanged() } }
    /// Minutes from midnight.
    var schoolStart: Int { didSet { defaults.set(schoolStart, forKey: Keys.start); settingsChanged() } }
    var schoolEnd: Int { didSet { defaults.set(schoolEnd, forKey: Keys.end); settingsChanged() } }
    var windowEnd: Int { didSet { defaults.set(windowEnd, forKey: Keys.window); settingsChanged() } }
    var language: SchoolDayConfig.Language { didSet { defaults.set(language.rawValue, forKey: Keys.language); settingsChanged() } }
    var frequency: SchoolDayConfig.Frequency { didSet { defaults.set(frequency.rawValue, forKey: Keys.frequency); settingsChanged() } }
    var includesWeekends: Bool { didSet { defaults.set(includesWeekends, forKey: Keys.weekends); settingsChanged() } }
    /// The user's own short names for lessons, by course (`SchoolNames.key`): "individuals and societies" → "사회".
    var aliases: [String: String] {
        didSet {
            guard aliases != oldValue else { return }
            if !isSample { defaults.set(aliases, forKey: Keys.aliases) }
            settingsChanged()
        }
    }

    /// Goes up whenever today's timeline was rebuilt, so the 날짜 tab's preview follows.
    private(set) var revision = 0

    @ObservationIgnored var dates: DateStore?
    @ObservationIgnored var external: ExternalCalendarSource?
    @ObservationIgnored var holidays: HolidayStore?
    /// Shows a line (with its picture) in the menu bar and calls back once the star is back. false = it cannot show right now.
    @ObservationIgnored var present: ((SchoolLine, @escaping () -> Void) -> Bool)?
    /// Gets the bubble out of the way before "지금 보여주기".
    @ObservationIgnored var prepareDemo: (() -> Void)?

    @ObservationIgnored private let defaults = UserDefaults.standard
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var refreshWork: DispatchWorkItem?
    @ObservationIgnored private var cache: (day: Date, timeline: SchoolTimeline, sources: Sources)?
    @ObservationIgnored private var lastPhase = ""
    @ObservationIgnored private var turn = 0
    @ObservationIgnored private var isPresenting = false
    @ObservationIgnored private var displaysAsleep = false
    @ObservationIgnored private var started = false
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    /// Debug (ATFM_DEBUG_SCHOOL_NOW): how far the pretend clock is from the real one.
    @ObservationIgnored private var clockOffset: TimeInterval = 0
    /// Debug (ATFM_DEBUG_SCHOOL_SAMPLE): a made-up school-calendar day; no calendar is read, nothing is saved.
    @ObservationIgnored private var isSample = false

    /// Where today's blocks came from, and why the day is skipped if it is.
    struct Sources: Equatable {
        enum CalendarState: Equatable { case ready, off, noAccess, noCalendars }
        var calendarState: CalendarState = .off
        /// Timed events from the school calendar.
        var calendar = 0
        /// ATFM entries with a time.
        var entries = 0
        var dayOff: String?
        /// Today's lessons as the calendar names them.
        var titles: [String] = []
        var total: Int { calendar + entries }
    }

    private enum Keys {
        static let enabled = "schoolTickerEnabled"
        static let start = "schoolTickerStart"
        static let end = "schoolTickerEnd"
        static let window = "schoolTickerWindowEnd"
        static let language = "schoolTickerLanguage"
        static let frequency = "schoolTickerFrequency"
        static let weekends = "schoolTickerWeekends"
        static let aliases = "schoolTickerAliases"
    }

    init() {
        let fallback = SchoolDayConfig()
        isEnabled = defaults.object(forKey: Keys.enabled) as? Bool ?? true
        schoolStart = defaults.object(forKey: Keys.start) as? Int ?? fallback.schoolStart
        schoolEnd = defaults.object(forKey: Keys.end) as? Int ?? fallback.schoolEnd
        windowEnd = defaults.object(forKey: Keys.window) as? Int ?? fallback.windowEnd
        language = SchoolDayConfig.Language(rawValue: defaults.string(forKey: Keys.language) ?? "") ?? fallback.language
        frequency = SchoolDayConfig.Frequency(rawValue: defaults.string(forKey: Keys.frequency) ?? "") ?? fallback.frequency
        includesWeekends = defaults.bool(forKey: Keys.weekends)
        aliases = defaults.dictionary(forKey: Keys.aliases) as? [String: String] ?? [:]
    }

    var config: SchoolDayConfig {
        SchoolDayConfig(schoolStart: schoolStart, schoolEnd: schoolEnd, windowEnd: windowEnd, language: language, frequency: frequency)
    }

    // MARK: Running

    /// Call once the sources and `present` are wired.
    func start() {
        guard !started else { return }
        started = true
        let workspace = NSWorkspace.shared.notificationCenter
        let center = NotificationCenter.default
        func watch(_ on: NotificationCenter, _ name: Notification.Name, _ action: @escaping @MainActor (SchoolTicker) -> Void) {
            let token = on.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { action(self) } }
            }
            observers.append((on, token))
        }
        // A new day, a changed clock or a wake-up: yesterday's timeline and the pending timer are stale.
        watch(center, .NSCalendarDayChanged) { $0.refresh() }
        watch(center, .NSSystemClockDidChange) { $0.refresh() }
        watch(center, .NSSystemTimeZoneDidChange) { $0.refresh() }
        watch(center, .NSProcessInfoPowerStateDidChange) { $0.schedule() }
        watch(workspace, NSWorkspace.didWakeNotification) { $0.refresh() }
        // Nobody is looking while the displays sleep: no timer at all until they wake.
        watch(workspace, NSWorkspace.screensDidSleepNotification) { $0.displaysAsleep = true; $0.schedule() }
        watch(workspace, NSWorkspace.screensDidWakeNotification) { $0.displaysAsleep = false; $0.schedule() }
        observeSources()
        schedule()
    }

    /// The school calendar changed underneath (EventKit): a lesson moved, today's events arrived.
    func calendarChanged() { refreshSoon() }

    private func observeSources() {
        withObservationTracking {
            _ = dates?.entries
            _ = external?.isEnabled
            _ = external?.selectedIDs
            _ = external?.authorization
            _ = holidays?.loaded
            _ = holidays?.showKorean
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.refreshSoon()
                self?.observeSources()
            }
        }
    }

    private func settingsChanged() {
        guard started else {
            cache = nil
            revision += 1
            return
        }
        refreshSoon()
    }

    /// Several changes in a row (typing a short name, a calendar sync) end in one rebuild.
    private func refreshSoon() {
        refreshWork?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.refresh() } }
        refreshWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    private func refresh() {
        refreshWork?.cancel()
        cache = nil
        revision += 1
        schedule()
        if ProcessInfo.processInfo.environment["ATFM_DEBUG_SCHOOL_RUN"] == "1" {    // counts only — never what the calendar says
            let sources = today(now).sources
            NSLog("ATFM school: refresh #%d · calendar %d · entries %d · next turn in %.0fs", revision, sources.calendar, sources.entries,
                  timer?.fireDate.timeIntervalSinceNow ?? -1)
        }
    }

    private var now: Date { Date().addingTimeInterval(clockOffset) }

    private var effectiveFrequency: SchoolDayConfig.Frequency {
        ProcessInfo.processInfo.isLowPowerModeEnabled ? frequency.calmer : frequency
    }

    /// Arms the one timer for the next turn — or for the next morning when today has nothing left.
    private func schedule() {
        timer?.invalidate()
        timer = nil
        guard started, isEnabled, !displaysAsleep, !isPresenting else { return }
        let moment = now
        let fire = today(moment).timeline.nextShow(after: moment, frequency: effectiveFrequency) ?? nextMorning(after: moment)
        let timer = Timer(fire: fire.addingTimeInterval(-clockOffset), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.turnDue() }
        }
        timer.tolerance = fire.timeIntervalSince(moment) > 600 ? 5 : 0.3
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func nextMorning(after moment: Date) -> Date {
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: moment)
        let opens = calendar.date(bySettingHour: schoolStart / 60, minute: schoolStart % 60, second: 0, of: dayStart) ?? dayStart
        if opens > moment { return opens }
        return calendar.date(byAdding: .day, value: 1, to: opens) ?? moment.addingTimeInterval(86_400)
    }

    private func turnDue() {
        timer = nil
        let moment = now
        let (phase, lines) = today(moment).timeline.messages(at: moment)
        guard !lines.isEmpty, let present else { return schedule() }
        if phase == lastPhase { turn += 1 } else { turn = 0; lastPhase = phase }
        let line = lines[SchoolTimeline.pick(count: lines.count, turn: turn)]
        isPresenting = true
        let shown = present(line) { [weak self] in
            self?.isPresenting = false
            self?.schedule()
        }
        if !shown {
            // Menu bar hidden, bubble open or a timer counting there: skip this turn, keep the rhythm.
            isPresenting = false
            schedule()
        }
    }

    // MARK: Today

    private func today(_ moment: Date) -> (timeline: SchoolTimeline, sources: Sources) {
        let day = Calendar.current.startOfDay(for: moment)
        if let cache, cache.day == day { return (cache.timeline, cache.sources) }
        let (blocks, sources) = gather(day)
        let timeline = SchoolTimeline(day: day, blocks: blocks, config: config, isSchoolDay: sources.dayOff == nil)
        cache = (day, timeline, sources)
        return (timeline, sources)
    }

    /// The ticker's clock and today's timeline, for what else follows the school day ("수업 중 자동 음소거").
    /// Reading `revision` on the way makes an observer hear about every rebuild (a new day, a wake-up, a calendar change).
    func schoolDay() -> (now: Date, timeline: SchoolTimeline) {
        _ = revision
        let moment = now
        return (moment, today(moment).timeline)
    }

    /// The name a lesson goes by in the menu bar: the user's own short name, else the automatic one.
    func displayName(for title: String) -> String {
        let custom = aliases[SchoolNames.key(title)]?.trimmingCharacters(in: .whitespaces) ?? ""
        return custom.isEmpty ? SchoolNames.short(title) : custom
    }

    private func gather(_ day: Date) -> ([SchoolBlock], Sources) {
        let calendar = Calendar.current
        var sources = Sources()
        let weekday = calendar.component(.weekday, from: day)
        if !includesWeekends, weekday == 1 || weekday == 7 { sources.dayOff = "주말" }
        if sources.dayOff == nil, holidays?.isKoreanPublicHoliday(day) == true { sources.dayOff = "공휴일" }

        var blocks: [SchoolBlock] = []
        if isSample {
            blocks = SchoolBlock.sampleDay(day, name: displayName(for:))
            sources.calendarState = .ready
            sources.calendar = blocks.count
            sources.titles = blocks.map(\.source)
            return (blocks, sources)
        }
        // The school calendar: whatever it holds for this very day — block schedules differ from day to day.
        if let external {
            sources.calendarState = !external.isEnabled ? .off : !external.hasAccess ? .noAccess : external.selectedIDs.isEmpty ? .noCalendars : .ready
            for event in external.events(onDay: day) {
                if event.isAllDay {
                    if sources.dayOff == nil, SchoolTimeline.meansDayOff(event.title) { sources.dayOff = event.title }
                } else {
                    blocks.append(SchoolBlock(title: displayName(for: event.title), start: event.start, end: event.end,
                                              place: SchoolNames.place(event.location), source: event.title))
                    sources.calendar += 1
                    sources.titles.append(event.title)
                }
            }
        }
        if let dates {
            for entry in dates.events(on: day) {
                guard let hour = entry.hour, let minute = entry.minute else {
                    if sources.dayOff == nil, SchoolTimeline.meansDayOff(entry.title) { sources.dayOff = entry.title }
                    continue
                }
                guard !entry.isMultiDay, let start = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) else { continue }
                var end: Date?
                if let endHour = entry.endHour, let endMinute = entry.endMinute,
                   let finish = calendar.date(bySettingHour: endHour, minute: endMinute, second: 0, of: day) {
                    end = finish > start ? finish : calendar.date(byAdding: .day, value: 1, to: finish)
                }
                blocks.append(SchoolBlock(title: entry.title, start: start, end: end, fromSchoolCalendar: false))
                sources.entries += 1
            }
        }
        return (blocks, sources)
    }

    // MARK: For the 날짜 tab

    struct Status: Equatable {
        /// What the menu bar would say right now (nil = nothing).
        var line: String?
        /// The picture that goes with it.
        var icon: TickerIcon?
        var sources: Sources
        /// Why there is nothing to say: day off, outside the window…
        var idleReason: String?
        /// Today as the ticker sees it: lessons and the breaks worked out between them.
        var segments: [SchoolTimeline.Segment]
        /// Which of them is going on right now.
        var currentIndex: Int?
    }

    func status() -> Status {
        _ = revision
        let moment = now
        let (timeline, sources) = today(moment)
        let first = timeline.messages(at: moment).lines.first
        let line = first?.text
        var reason: String?
        if line == nil {
            if let off = sources.dayOff { reason = "오늘은 쉬는 날이에요 (\(off))" }
            else if moment < timeline.windowStart { reason = "\(SchoolTimeline.clock(timeline.windowStart))부터 알려줘요" }
            else { reason = "오늘 학교 시간이 끝났어요" }
        }
        return Status(line: line, icon: first?.icon, sources: sources, idleReason: reason, segments: timeline.segments, currentIndex: timeline.index(at: moment))
    }

    /// A lesson whose menu-bar name can be changed.
    struct Course: Identifiable, Equatable {
        /// `SchoolNames.key`.
        var id: String
        /// "Individuals and Societies"
        var name: String
        /// "I&S"
        var automatic: String
    }

    /// Today's lessons first, then the other lessons of the month the 날짜 tab has loaded (the regular ones before one-offs).
    func courses(limit: Int = 14) -> [Course] {
        _ = revision
        var order: [String] = []
        var names: [String: String] = [:]
        var counts: [String: Int] = [:]
        func note(_ title: String) {
            let key = SchoolNames.key(title)
            guard !key.isEmpty else { return }
            counts[key, default: 0] += 1
            if names[key] == nil {
                names[key] = SchoolNames.course(title)
                order.append(key)
            }
        }
        let todays = today(now).sources.titles
        todays.forEach(note)
        let pinned = order.count
        if !isSample, let external {
            for event in external.events where !event.isAllDay { note(event.title) }
        }
        let rest = order.dropFirst(pinned).sorted { (counts[$0] ?? 0) > (counts[$1] ?? 0) }
        var keys = Array(order.prefix(pinned)) + rest
        // A name given earlier stays editable even when its lesson is not on this month's calendar.
        for key in aliases.keys.sorted() where names[key] == nil {
            names[key] = key
            keys.append(key)
        }
        return keys.prefix(limit).map { Course(id: $0, name: names[$0] ?? $0, automatic: SchoolNames.short(names[$0] ?? $0)) }
    }

    /// "지금 보여주기": runs the animation once with the current line (or an example outside school hours).
    func demo() {
        let current = status()
        let line = current.line.map { SchoolLine(text: $0, icon: current.icon ?? .clock) }
            ?? SchoolLine(text: Wording(language: language).upcoming("Science", in: 12), icon: .book)
        prepareDemo?()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !self.isPresenting, let present = self.present else { return }
                self.timer?.invalidate()
                self.timer = nil
                self.isPresenting = true
                let shown = present(line) { [weak self] in
                    self?.isPresenting = false
                    self?.schedule()
                }
                if !shown { self.isPresenting = false; self.schedule() }
            }
        }
    }

    // MARK: Debug

    /// ATFM_DEBUG_SCHOOL_SAMPLE=1: a made-up block-schedule day stands in for the school calendar.
    func enableSample() {
        isSample = true
        cache = nil
    }

    /// ATFM_DEBUG_SCHOOL_NOW="10:42" (today) or "2026-12-03 10:42": the ticker's clock starts there and keeps running.
    func pretend(now text: String) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        var target: Date?
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        target = formatter.date(from: text)
        if target == nil {
            let parts = text.split(separator: ":").compactMap { Int($0) }
            if parts.count >= 2 {
                target = Calendar.current.date(bySettingHour: parts[0], minute: parts[1], second: parts.count > 2 ? parts[2] : 0, of: Date())
            }
        }
        guard let target else { return }
        clockOffset = target.timeIntervalSinceNow
        cache = nil
    }
}
