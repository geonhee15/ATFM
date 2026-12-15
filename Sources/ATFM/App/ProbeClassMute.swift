import Foundation

/// One made-up school day with its own clock, sound output and saved state, for `ATFM_PROBE_CLASSMUTE`.
@MainActor
private final class MuteWorld {
    var now: Date
    let timeline: SchoolTimeline
    let output = MemoryMuteOutput()
    /// What a restart would find on disk.
    var saved: [String: Double] = [:]
    var told: [String] = []
    private(set) var mute: ClassMute!

    init(_ timeline: SchoolTimeline, at start: Date, enabled: Bool = true, spare: Bool = true, setUp: (MemoryMuteOutput) -> Void = { _ in }) {
        self.timeline = timeline
        now = start
        setUp(output)
        boot(enabled: enabled, spare: spare)
    }

    /// A fresh ClassMute on the same output and the same saved state: ATFM was restarted.
    func boot(enabled: Bool = true, spare: Bool = true) {
        mute = ClassMute(output: output, day: { [unowned self] in (self.now, self.timeline) },
                         storage: ClassMute.Storage(load: { [unowned self] in self.saved }, save: { [unowned self] in self.saved = $0 }),
                         enabled: enabled, sparesHeadphones: spare)
        mute.notify = { [unowned self] in self.told.append($0) }
        mute.sync(why: "launch")
    }

    /// The clock jumps (the Mac slept, or nothing happened in between) and ATFM looks again.
    func go(_ date: Date) {
        now = date
        mute.sync(why: "woke")
    }

    /// Lets the one timer run until `end`. Returns what the output was switched to, with the time: "08:30 mute speakers".
    @discardableResult
    func run(until end: Date) -> [String] {
        var events: [String] = []
        var rounds = 0
        while let fire = mute.nextFire, fire <= end, rounds < 5000 {
            rounds += 1
            let before = output.log.count
            now = fire
            mute.sync(why: "timer")
            for entry in output.log[before...] { events.append("\(SchoolTimeline.clock(fire)) \(entry)") }
        }
        now = end
        fires += rounds
        return events
    }

    /// How often the timer fired.
    private(set) var fires = 0

    var state: String {
        switch mute.status {
        case .off: return "off"
        case .waiting(let next): return next.map { "waiting(\(SchoolTimeline.clock($0.start)))" } ?? "waiting(-)"
        case .muting(let lesson): return "muting(\(SchoolTimeline.clock(lesson.end)))"
        case .alreadyMuted: return "alreadyMuted"
        case .userUnmuted: return "userUnmuted"
        case .headphones: return "headphones"
        case .keptMuted: return "keptMuted"
        case .cannotMute: return "cannotMute"
        case .noOutput: return "noOutput"
        }
    }
}

extension Probe {
    /// ATFM_PROBE_CLASSMUTE: "수업 중 자동 음소거" on made-up school days. Everything is muted in memory; with "device"
    /// it instead prints what this Mac's output reports and writes the mute switch its own value back.
    @MainActor
    static func probeClassMute(_ mode: String) {
        if mode == "device" {
            let real = SystemMuteOutput()
            print("class mute probe: this Mac's output — \(real.debugDescription)")
            let before = real.isMuted
            let wrote = real.setMuted(before)       // the value it already has: the write path runs, nothing audible changes
            print("    wrote the mute switch its own value (\(before)) → \(wrote ? "accepted" : "refused"), now \(real.isMuted)")
            real.watch(true)
            print("    \(real.debugDescription) (the mute switch, and speakers-or-jack where the device has both)")
            real.watch(false)
            print("    listeners removed")
            print("    real output in this run: \(ClassMute.usesRealOutput) (only the installed app uses it)")
            return
        }

        let calendar = Calendar.current
        let day = calendar.date(from: DateComponents(year: 2026, month: 12, day: 2))!        // a Wednesday
        func at(_ clock: String) -> Date {
            let parts = clock.split(separator: ":").compactMap { Double($0) }
            let base = calendar.date(bySettingHour: Int(parts[0]), minute: Int(parts[1]), second: 0, of: day)!
            return base.addingTimeInterval(parts.count > 2 ? parts[2] : 0)
        }
        func block(_ title: String, _ from: String, _ to: String, school: Bool = true) -> SchoolBlock {
            SchoolBlock(title: title, start: at(from), end: at(to), fromSchoolCalendar: school)
        }
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print("    \(ok ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : " — \(detail)")")
            if !ok { failures += 1 }
        }
        func expect(_ name: String, _ got: [String], _ wanted: [String]) {
            check(name, got == wanted, got == wanted ? got.joined(separator: " · ") : "got \(got) wanted \(wanted)")
        }
        func near(_ date: Date?, _ wanted: Date) -> Bool { date.map { abs($0.timeIntervalSince(wanted)) < 0.001 } ?? false }
        let config = SchoolDayConfig()
        // 08:30–09:35 · 10:00–11:10 · 12:00–13:10 · 13:30–14:40 · 14:45–15:35
        let sample = SchoolTimeline(day: day, blocks: SchoolBlock.sampleDay(day), config: config)

        print("class mute probe: A. 학교 캘린더의 하루를 통째로")
        do {
            let world = MuteWorld(sample, at: at("07:30"))
            check("등교 전에는 기다림", world.state == "waiting(08:30)" && world.output.log.isEmpty, world.state)
            let events = world.run(until: at("18:00"))
            expect("수업마다 끄고 쉬는시간마다 되돌림", events, [
                "08:30 mute speakers", "09:35 unmute speakers", "10:00 mute speakers", "11:10 unmute speakers", "12:00 mute speakers",
                "13:10 unmute speakers", "13:30 mute speakers", "14:40 unmute speakers", "14:45 mute speakers", "15:35 unmute speakers",
            ])
            check("하루 동안 타이머는 \(world.fires)번", world.fires == 10)
            check("하교 뒤에는 타이머 없음", world.mute.nextFire == nil && world.state == "waiting(-)" && world.mute.debugHolds == 0, world.state)
        }

        print("class mute probe: B. 수업 중에 직접 소리를 켬")
        do {
            let world = MuteWorld(sample, at: at("08:00"))
            world.run(until: at("08:30"))
            check("수업 시작에 음소거", world.state == "muting(09:35)" && world.output.isMuted, world.state)
            world.now = at("08:50")
            world.output.userSets(muted: false)
            check("직접 켜면 그대로 둠", world.state == "userUnmuted" && !world.output.isMuted && world.mute.debugHolds == 0, world.state)
            world.now = at("08:52")
            world.output.userSets(muted: true)
            check("직접 다시 끄면 ATFM 것이 아님", world.state == "alreadyMuted", world.state)
            world.output.userSets(muted: false)
            let events = world.run(until: at("10:00"))
            expect("그 수업 동안은 손대지 않고, 다음 수업에 다시 끔", world.output.log + ["|"] + events, ["mute speakers", "mute speakers", "|", "10:00 mute speakers"])
        }

        print("class mute probe: C. 수업 전부터 음소거였음")
        do {
            let world = MuteWorld(sample, at: at("08:00")) { $0.userSets(muted: true) }
            world.run(until: at("08:40"))
            check("그대로 둠", world.state == "alreadyMuted" && world.output.log.isEmpty, world.state)
            world.run(until: at("09:40"))
            check("수업이 끝나도 켜지 않음", world.output.isMuted && world.output.log.isEmpty && world.state == "waiting(10:00)", world.state)
            world.run(until: at("10:20"))
            world.output.userSets(muted: false)
            check("수업 중에 직접 켜면 다시 끄지 않음", world.state == "userUnmuted" && world.output.log.isEmpty, world.state)
        }

        print("class mute probe: D. 헤드폰")
        do {
            let spared = MuteWorld(sample, at: at("07:30")) { $0.route = "airpods"; $0.isPersonal = true }
            spared.run(until: at("08:40"))
            check("헤드폰은 그대로", spared.state == "headphones" && spared.output.log.isEmpty, spared.state)
            spared.run(until: at("18:00"))
            check("하루 내내 손대지 않음", spared.output.log.isEmpty)

            let strict = MuteWorld(sample, at: at("07:30"), spare: false) { $0.route = "airpods"; $0.isPersonal = true }
            strict.run(until: at("08:40"))
            check("옵션을 끄면 헤드폰도 끔", strict.state == "muting(09:35)" && strict.output.log == ["mute airpods"], strict.state)
            strict.mute.setSparesHeadphones(true)
            check("수업 중에 옵션을 켜면 바로 되돌림", strict.state == "headphones" && strict.output.log == ["mute airpods", "unmute airpods"] && strict.mute.debugHolds == 0, strict.state)
        }

        print("class mute probe: E. 수업 중에 출력 장치가 바뀜")
        do {
            let world = MuteWorld(sample, at: at("08:00"))
            world.run(until: at("08:30"))
            world.now = at("08:40")
            world.output.userSwitches(to: "airpods", personal: true)
            check("헤드폰을 꽂으면 헤드폰은 그대로", world.state == "headphones" && world.output.log == ["mute speakers"], world.state)
            world.run(until: at("09:36"))
            check("수업이 끝나도 스피커는 아직 꺼 둠", world.output.isMuted(route: "speakers") && world.mute.debugHolds == 1 && world.output.log == ["mute speakers"])
            world.now = at("09:40")
            world.output.userSwitches(to: "speakers", personal: false)
            check("쉬는시간에 스피커로 돌아오면 그때 되돌림", !world.output.isMuted && world.output.log == ["mute speakers", "unmute speakers"] && world.mute.debugHolds == 0, world.state)

            let dying = MuteWorld(sample, at: at("08:00")) { $0.route = "airpods"; $0.isPersonal = true }
            dying.run(until: at("08:30"))
            dying.now = at("08:45")
            dying.output.userSwitches(to: "speakers", personal: false)
            check("이어폰이 끊겨 스피커로 넘어가면 바로 끔", dying.state == "muting(09:35)" && dying.output.log == ["mute speakers"], dying.state)

            let later = MuteWorld(sample, at: at("08:00"))
            later.run(until: at("08:30"))
            later.now = at("08:40")
            later.output.userSwitches(to: "airpods", personal: true)
            later.run(until: at("10:05"))
            later.now = at("10:10")
            later.output.userSwitches(to: "speakers", personal: false)
            check("다음 수업 중에 스피커로 돌아오면 계속 꺼 둠", later.state == "muting(11:10)" && later.output.log == ["mute speakers"], later.state)
            expect("그 수업이 끝나면 되돌림", later.run(until: at("11:11")), ["11:10 unmute speakers"])
        }

        print("class mute probe: F. 수업이 끝났는데 소리가 재생 중")
        do {
            let world = MuteWorld(sample, at: at("08:00"))
            world.run(until: at("08:30"))
            world.output.isPlaying = true
            world.run(until: at("09:35"))
            check("음소거 유지 + 한 번 알림", world.state == "keptMuted" && world.output.isMuted && world.told.count == 1, "\(world.state) told \(world.told.count)")
            check("1분 뒤 다시 확인", near(world.mute.nextFire, at("09:36")))
            world.run(until: at("09:38"))
            check("계속 재생 중이면 계속 유지, 알림은 한 번만", world.state == "keptMuted" && world.told.count == 1 && world.output.log == ["mute speakers"], "\(world.state) told \(world.told.count)")
            world.output.isPlaying = false
            expect("재생이 멈추면 되돌림", world.run(until: at("09:40")), ["09:39 unmute speakers"])

            let long = MuteWorld(sample, at: at("08:00"))
            long.run(until: at("08:30"))
            long.output.isPlaying = true
            long.run(until: at("10:30"))
            check("다음 수업까지 재생 중이면 그대로 수업 음소거", long.state == "muting(11:10)" && long.output.log == ["mute speakers"] && long.told.count == 1, long.state)
            long.output.isPlaying = false
            expect("그 수업 뒤에 되돌림", long.run(until: at("11:11")), ["11:10 unmute speakers"])

            let hand = MuteWorld(sample, at: at("08:00"))
            hand.run(until: at("08:30"))
            hand.output.isPlaying = true
            hand.run(until: at("09:35"))
            hand.now = at("09:35:20")
            hand.output.userSets(muted: false)
            check("유지 중에 직접 켜면 끝", hand.state == "waiting(10:00)" && hand.mute.debugHolds == 0 && hand.output.log == ["mute speakers"], hand.state)
        }

        print("class mute probe: G. ATFM을 다시 켬")
        do {
            let world = MuteWorld(sample, at: at("08:00"))
            world.run(until: at("08:30"))
            world.now = at("08:50")
            world.boot()
            check("수업 중 재시작: 계속 꺼 둠", world.state == "muting(09:35)" && world.output.log == ["mute speakers"], world.state)
            expect("그리고 끝나면 되돌림", world.run(until: at("09:36")), ["09:35 unmute speakers"])

            let after = MuteWorld(sample, at: at("08:00"))
            after.run(until: at("08:30"))
            after.now = at("09:50")
            after.boot()
            check("수업 뒤에 재시작: 바로 되돌림", !after.output.isMuted && after.output.log == ["mute speakers", "unmute speakers"], after.state)

            let meanwhile = MuteWorld(sample, at: at("08:00"))
            meanwhile.run(until: at("08:30"))
            meanwhile.output.silentlySets(muted: false)          // ATFM was not running when the user did this
            meanwhile.now = at("08:50")
            meanwhile.boot()
            check("꺼져 있는 동안 직접 켰으면 그대로 둠", meanwhile.state == "userUnmuted" && meanwhile.output.log == ["mute speakers"], meanwhile.state)
        }

        print("class mute probe: H. 스위치")
        do {
            let world = MuteWorld(sample, at: at("08:00"), enabled: false)
            world.run(until: at("12:30"))
            world.go(at("12:30"))
            check("꺼져 있으면 아무것도 안 함", world.state == "off" && world.output.log.isEmpty && world.mute.nextFire == nil)
            world.mute.setEnabled(true)
            check("수업 중에 켜면 바로 음소거", world.state == "muting(13:10)" && world.output.log == ["mute speakers"], world.state)
            world.now = at("12:40")
            world.mute.setEnabled(false)
            check("끄면 되돌리고 기억도 지움", world.state == "off" && !world.output.isMuted && world.mute.debugHolds == 0 && world.saved.isEmpty)

            let loud = MuteWorld(sample, at: at("08:00"))
            loud.run(until: at("08:30"))
            loud.output.isPlaying = true
            loud.mute.setEnabled(false)
            check("끌 때 재생 중이면 켜지 않음", loud.output.isMuted && loud.mute.debugHolds == 0)
        }

        print("class mute probe: I. 끌 수 없는 출력")
        do {
            let fixed = MuteWorld(sample, at: at("07:30")) { $0.canMute = false }
            fixed.run(until: at("08:40"))
            check("음소거 스위치가 없는 장치", fixed.state == "cannotMute" && fixed.output.log.isEmpty, fixed.state)
            let none = MuteWorld(sample, at: at("08:40")) { $0.route = nil }
            check("출력 장치 없음", none.state == "noOutput" && none.output.log.isEmpty, none.state)
            none.output.userSwitches(to: "speakers", personal: false)
            check("장치가 생기면 바로 끔", none.state == "muting(09:35)", none.state)
        }

        print("class mute probe: J. 수업이 아닌 것")
        do {
            func quiet(_ name: String, _ timeline: SchoolTimeline) {
                let world = MuteWorld(timeline, at: at("07:00"))
                world.run(until: at("23:00"))
                for clock in ["08:31", "10:30", "12:30", "17:30"] { world.go(at(clock)) }
                check(name, world.output.log.isEmpty && world.mute.nextFire == nil, world.output.log.joined(separator: ","))
            }
            quiet("쉬는 날", SchoolTimeline(day: day, blocks: SchoolBlock.sampleDay(day), config: config, isSchoolDay: false))
            quiet("캘린더에 일정이 없는 날", SchoolTimeline(day: day, blocks: [], config: config))
            quiet("내가 넣은 ATFM 일정만 있는 날", SchoolTimeline(day: day, blocks: [block("학원", "10:00", "11:30", school: false), block("약속", "16:00", "17:30", school: false)], config: config))

            let mixed = SchoolTimeline(day: day, blocks: [
                block("Science", "09:00", "10:00"), block("Lunch", "11:30", "12:10"), block("Morning Break", "10:00", "10:20"),
                block("Math", "10:20", "11:30"), block("학원", "16:00", "17:30", school: false),
                block("Science", "09:00", "10:00", school: false),          // the same lesson typed in by hand as well
            ], config: config)
            let world = MuteWorld(mixed, at: at("07:00"))
            expect("점심 · 쉬는시간 블록과 내 일정은 건너뜀", world.run(until: at("23:00")),
                   ["09:00 mute speakers", "10:00 unmute speakers", "10:20 mute speakers", "11:30 unmute speakers"])
        }

        print("class mute probe: K. 붙어 있는 수업")
        do {
            let joined = SchoolTimeline(day: day, blocks: [block("A", "09:00", "10:00"), block("B", "10:00", "11:00"), block("C", "11:01", "12:00")], config: config)
            let world = MuteWorld(joined, at: at("08:00"))
            expect("사이에 켜지 않음", world.run(until: at("13:00")), ["09:00 mute speakers", "12:00 unmute speakers"])

            let again = MuteWorld(joined, at: at("08:00"))
            again.run(until: at("09:00"))
            again.now = at("09:30")
            again.output.userSets(muted: false)
            expect("앞 수업에서 직접 켰어도 다음 수업에서 다시 끔", again.run(until: at("13:00")), ["10:00 mute speakers", "12:00 unmute speakers"])
        }

        print("class mute probe: L. 잠들었다 깸")
        do {
            let world = MuteWorld(sample, at: at("08:00"))
            world.run(until: at("08:30"))
            world.go(at("10:30"))
            check("다음 수업 중에 깨면 그대로 꺼 둠", world.state == "muting(11:10)" && world.output.log == ["mute speakers"], world.state)
            world.go(at("17:00"))
            check("하교 뒤에 깨면 되돌림", !world.output.isMuted && world.output.log == ["mute speakers", "unmute speakers"], world.state)
            let late = MuteWorld(sample, at: at("07:00"))
            late.go(at("10:30"))
            check("수업 중에 처음 켜지면 바로 끔", late.state == "muting(11:10)" && late.output.log == ["mute speakers"], late.state)
        }

        print("class mute probe: M. 장치가 음소거를 늦게 알려 줌")
        do {
            let slow = MuteWorld(sample, at: at("08:00"))
            slow.run(until: at("08:30"))
            slow.now = at("08:30:00.3")
            slow.output.userSets(muted: false)              // the device still says "not muted" a moment after being asked
            check("1초는 기다려 줌", slow.state == "muting(09:35)" && slow.mute.debugHolds == 1 && near(slow.mute.nextFire, at("08:30:01.3")), slow.state)
            slow.output.silentlySets(muted: true)
            slow.run(until: at("08:30:02"))
            check("그 사이 반영되면 그대로 음소거", slow.state == "muting(09:35)" && slow.mute.debugHolds == 1, slow.state)

            let quick = MuteWorld(sample, at: at("08:00"))
            quick.run(until: at("08:30"))
            quick.now = at("08:30:00.3")
            quick.output.userSets(muted: false)
            quick.run(until: at("08:30:02"))
            check("1초 뒤에도 켜져 있으면 사용자가 켠 것", quick.state == "userUnmuted" && quick.mute.debugHolds == 0 && quick.output.log == ["mute speakers"], quick.state)
        }

        print("class mute probe: N. 헤드폰 구별")
        do {
            let blue = OutputKind.bluetooth, builtIn = OutputKind.fourCC("bltn"), usb = OutputKind.fourCC("usb "), hdmi = OutputKind.fourCC("hdmi")
            let rows: [(String, UInt32, String, String, UInt32?, Bool)] = [
                ("내장 스피커", builtIn, "BuiltInSpeakerDevice", "MacBook Pro Speakers", nil, false),
                ("이어폰 잭", builtIn, "BuiltInHeadphoneOutputDevice", "External Headphones", nil, true),
                ("이어폰 잭 (한국어 이름)", builtIn, "BuiltInHeadphoneOutputDevice", "외장 헤드폰", nil, true),
                ("인텔 맥 스피커", builtIn, "AppleHDAEngineOutput:1B,0,1,1:0", "Built-in Output", OutputKind.fourCC("ispk"), false),
                ("인텔 맥 이어폰 잭", builtIn, "AppleHDAEngineOutput:1B,0,1,1:0", "Built-in Output", OutputKind.headphoneSource, true),
                ("블루투스 이어폰", blue, "AA-BB-CC-DD-EE-FF:output", "Sample AirPods Pro", nil, true),
                ("이름 없는 블루투스", blue, "11-22-33-44-55-66:output", "WH-1000XM5", nil, true),
                ("블루투스 스피커", blue, "11-22-33-44-55-67:output", "Kitchen Speaker", nil, false),
                ("USB 이어폰", usb, "AppleUSBAudioEngine:Apple:EarPods:1", "EarPods", nil, true),
                ("USB 스피커", usb, "AppleUSBAudioEngine:Maker:Desk:2", "USB Audio Device", nil, false),
                ("모니터", hdmi, "AppleGFXHDAEngineOutputDP:0", "Studio Display", nil, false),
            ]
            for row in rows {
                let got = OutputKind.isPersonal(transport: row.1, uid: row.2, name: row.3, dataSource: row.4)
                check("\(row.0) → \(got ? "이어폰" : "스피커")", got == row.5)
            }
        }

        print(failures == 0 ? "class mute probe: PASS" : "class mute probe: FAIL (\(failures))")
    }
}
