import Foundation
import Observation

/// What "수업 중 자동 음소거" needs from the Mac's sound output. The real one is Core Audio (`SystemMuteOutput`);
/// probes and debug runs get one that lives in memory, so nothing they do reaches the speakers.
@MainActor
protocol MuteOutput: AnyObject {
    /// Which output this is: the device, and on Macs where the speakers and the jack share one device, which of the two.
    /// nil = there is no output.
    var route: String? { get }
    var canMute: Bool { get }
    var isMuted: Bool { get }
    /// Headphones or earphones: only the wearer hears them.
    var isPersonal: Bool { get }
    /// Some other app is sending sound to an output right now.
    var isPlaying: Bool { get }
    /// false = the device refused.
    @discardableResult func setMuted(_ muted: Bool) -> Bool
    /// The route or its mute switch changed, whoever did it.
    var onChange: (() -> Void)? { get set }
    /// Listen for those changes (off = nothing is registered with Core Audio at all).
    func watch(_ on: Bool)
}

/// "수업 중 자동 음소거": when a lesson from the school calendar begins the Mac is muted, and when the lesson is
/// over — a break, lunch, the end of school — the sound comes back, if it was ATFM that turned it off.
///
/// Only the mute switch is ever touched, never the volume level. The rules, in the order they win:
///   · The sound was already off before the lesson: nothing is held, so nothing is turned back on afterwards.
///   · The user turns the sound on during a lesson: it stays on until that lesson is over.
///   · Headphones are left alone (unless told otherwise); speakers that take over mid-lesson are muted at once.
///   · Giving the sound back while something is still playing would make the Mac blare, so it waits for silence.
///
/// One one-shot timer waits for the next lesson to start or end; everything else is Core Audio telling us
/// that the output or its switch changed. Nothing is polled.
@MainActor
@Observable
final class ClassMute {
    struct Lesson: Equatable {
        var title: String
        var start: Date
        var end: Date
    }

    enum Status: Equatable {
        case off
        /// No lesson right now; `next` is the next one today.
        case waiting(next: Lesson?)
        /// In a lesson, and it was ATFM that turned the sound off.
        case muting(Lesson)
        /// In a lesson, and the sound was off already.
        case alreadyMuted(Lesson)
        /// In a lesson, and the user turned the sound on.
        case userUnmuted(Lesson)
        case headphones(Lesson)
        /// The lesson is over but something is still playing: the sound stays off until it stops.
        case keptMuted
        case cannotMute
        case noOutput
    }

    /// Where the list of outputs ATFM has muted is kept, so a restart in the middle of a lesson still knows what to give back.
    struct Storage {
        var load: () -> [String: Double]
        var save: ([String: Double]) -> Void

        static let defaults = Storage(load: { UserDefaults.standard.dictionary(forKey: Keys.holds) as? [String: Double] ?? [:] },
                                      save: { UserDefaults.standard.set($0, forKey: Keys.holds) })
        /// Nothing is read and nothing is kept (debug runs).
        static let none = Storage(load: { [:] }, save: { _ in })
    }

    private enum Keys {
        static let enabled = "classMuteEnabled"
        static let headphones = "classMuteSparesHeadphones"
        static let holds = "classMuteHolds"
    }

    private(set) var isEnabled: Bool
    /// Headphones and earphones are left as they are.
    private(set) var sparesHeadphones: Bool
    private(set) var status: Status = .off

    /// Tells the user something they could not have guessed (the sound was kept off because something is playing).
    @ObservationIgnored var notify: ((String) -> Void)?
    /// Debug: every decision, without lesson names.
    @ObservationIgnored var trace: ((String) -> Void)?
    /// What the timer waits for (probes read it to walk through a day).
    @ObservationIgnored private(set) var nextFire: Date?

    @ObservationIgnored private let output: MuteOutput
    @ObservationIgnored private let day: () -> (now: Date, timeline: SchoolTimeline)
    @ObservationIgnored private let storage: Storage
    @ObservationIgnored private let remembersSettings: Bool
    /// Outputs ATFM muted, by route, with the start of the lesson it happened in.
    @ObservationIgnored private var holds: [String: Double]
    /// The start of the lesson in which the user turned the sound on.
    @ObservationIgnored private var released: Date?
    /// The output as it was at the last look.
    @ObservationIgnored private var seen: (route: String, muted: Bool)?
    /// When ATFM last muted an output (by the school clock): a device may take a moment to say so itself.
    @ObservationIgnored private var mutedAt: Date?
    /// The hold the user has been told about ("kept off because something is playing"), so it is said once.
    @ObservationIgnored private var told: Double?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var pruned = false

    /// How long to wait before asking again whether the Mac has gone quiet.
    static let recheck: TimeInterval = 60
    /// How long an output gets to report the mute ATFM just asked for, before "not muted" is taken to be the user's doing.
    static let settle: TimeInterval = 1
    /// Holds on outputs that never came back are forgotten after this long.
    private static let staleHold: TimeInterval = 7 * 86_400

    /// `enabled` / `sparesHeadphones`: fixed values for probes and debug runs; nil = the saved settings (off and on).
    init(output: MuteOutput, day: @escaping () -> (now: Date, timeline: SchoolTimeline), storage: Storage = .defaults,
         enabled: Bool? = nil, sparesHeadphones: Bool? = nil) {
        self.output = output
        self.day = day
        self.storage = storage
        remembersSettings = enabled == nil
        let defaults = UserDefaults.standard
        isEnabled = enabled ?? defaults.bool(forKey: Keys.enabled)
        self.sparesHeadphones = sparesHeadphones ?? (defaults.object(forKey: Keys.headphones) as? Bool ?? true)
        holds = storage.load()
        output.onChange = { [weak self] in self?.sync(why: "output changed") }
    }

    // MARK: Switches

    /// Call once everything is wired.
    func start() {
        guard !started else { return }
        started = true
        guard isEnabled else { return }
        output.watch(true)
        sync(why: "launch")
    }

    func setEnabled(_ on: Bool) {
        guard on != isEnabled else { return }
        isEnabled = on
        if remembersSettings { UserDefaults.standard.set(on, forKey: Keys.enabled) }
        if on {
            output.watch(true)
            sync(why: "switched on")
        } else {
            giveBack()
            output.watch(false)
            timer?.invalidate()
            timer = nil
            nextFire = nil
            status = .off
        }
    }

    func setSparesHeadphones(_ spare: Bool) {
        guard spare != sparesHeadphones else { return }
        sparesHeadphones = spare
        if remembersSettings { UserDefaults.standard.set(spare, forKey: Keys.headphones) }
        // Headphones ATFM muted while the option was off get their sound back right away: only the wearer hears it.
        if spare, isEnabled, output.isPersonal, let route = output.route, holds[route] != nil {
            drop(route)
            if output.isMuted { output.setMuted(false) }
            seen = (route, output.isMuted)      // ATFM's own doing, not the user's
            trace?("headphones are left alone from now on: sound back on")
        }
        sync(why: "headphones option")
    }

    /// Follows the school day: every time the ticker rebuilds today (a new day, a wake-up, a clock or calendar change).
    func follow(_ school: SchoolTicker) {
        withObservationTracking {
            _ = school.revision
        } onChange: { [weak self, weak school] in
            Task { @MainActor in
                guard let self, let school else { return }
                self.sync(why: "school day rebuilt")
                self.follow(school)
            }
        }
    }

    // MARK: The decision

    /// Looks at the clock and the output and does what the rules say. Safe to call at any time, any number of times.
    func sync(why: String = "") {
        timer?.invalidate()
        timer = nil
        nextFire = nil
        guard isEnabled else { status = .off; return }
        let (now, timeline) = day()
        defer { trace?("\(why) → \(debugState), next look \(nextFire.map { "in \(Int($0.timeIntervalSince(now).rounded())) s" } ?? "not planned")") }
        if !pruned {
            // Once per launch: an output that was muted long ago and never came back is no longer ATFM's to give back.
            pruned = true
            let fresh = holds.filter { $0.value > now.timeIntervalSince1970 - Self.staleHold }
            if fresh.count != holds.count {
                holds = fresh
                storage.save(holds)
            }
        }
        let lesson = Self.lesson(in: timeline, at: now)
        /// Look again this many seconds from now, whatever the timetable says.
        var again: TimeInterval?
        defer { arm(now: now, timeline: timeline, lesson: lesson, again: again) }

        guard let route = output.route else {
            seen = nil
            status = .noOutput
            return
        }
        let muted = output.isMuted
        defer { seen = (route, output.isMuted) }

        if let lesson {
            // ATFM never turns the sound on during a lesson, so if it came back on, the user did that.
            let wasMuted = holds[route] != nil || (seen.map { $0.route == route && $0.muted } ?? false)
            if !muted, holds[route] != nil, let mutedAt, now.timeIntervalSince(mutedAt) < Self.settle, now >= mutedAt {
                // Asked for a moment ago and not reported yet: give the device a second before reading anything into it.
                again = Self.settle
                status = .muting(lesson)
                return
            }
            if !muted, wasMuted {
                released = lesson.start
                drop(route)
                trace?("\(why): the sound was turned on during the lesson → left on until it ends")
            }
            if muted {
                status = holds[route] != nil ? .muting(lesson) : .alreadyMuted(lesson)
            } else if released == lesson.start {
                status = .userUnmuted(lesson)
            } else if !output.canMute {
                status = .cannotMute
            } else if sparesHeadphones, output.isPersonal {
                status = .headphones(lesson)
            } else {
                holds[route] = lesson.start.timeIntervalSince1970
                storage.save(holds)
                mutedAt = now
                if output.setMuted(true) {
                    status = .muting(lesson)
                    trace?("\(why): lesson → muted")
                } else {
                    drop(route)
                    status = .cannotMute
                    trace?("\(why): lesson → the output refused to mute")
                }
            }
        } else {
            released = nil
            if let held = holds[route] {
                if !muted {
                    drop(route)                 // turned back on by hand in the meantime
                } else if output.isPlaying {
                    again = Self.recheck
                    status = .keptMuted
                    if told != held {
                        told = held
                        notify?("소리가 재생 중이라 음소거를 유지했어요")
                        trace?("\(why): lesson over, but something is playing → still muted")
                    }
                    return
                } else {
                    drop(route)
                    output.setMuted(false)
                    trace?("\(why): lesson over → sound back on")
                }
            }
            status = output.canMute ? .waiting(next: Self.nextLesson(in: timeline, after: now)) : .cannotMute
        }
    }

    /// Switched off: what ATFM muted comes back (unless that would make the Mac blare), and nothing is held any more.
    private func giveBack() {
        if let route = output.route, holds[route] != nil, output.isMuted, !output.isPlaying {
            output.setMuted(false)
            trace?("switched off → sound back on")
        }
        holds = [:]
        storage.save(holds)
        released = nil
        seen = nil
        told = nil
    }

    private func drop(_ route: String) {
        guard holds[route] != nil else { return }
        holds[route] = nil
        storage.save(holds)
    }

    /// One timer for the next moment the answer can change: this lesson's end, the next lesson's start, or —
    /// while waiting for the Mac to go quiet — a minute from now.
    private func arm(now: Date, timeline: SchoolTimeline, lesson: Lesson?, again: TimeInterval?) {
        var fire = lesson?.end ?? Self.nextLesson(in: timeline, after: now)?.start
        if let again {
            let soon = now.addingTimeInterval(again)
            fire = min(fire ?? soon, soon)
        }
        nextFire = fire
        guard let fire, started else { return }
        let delay = max(0.2, fire.timeIntervalSince(now))
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.sync(why: "timer") }
        }
        timer.tolerance = delay > 600 ? 5 : 0.3
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    // MARK: Lessons

    /// A lesson worth keeping quiet in: a block from the school calendar that is not lunch or a break.
    private static func isLesson(_ segment: SchoolTimeline.Segment) -> Bool {
        segment.kind == .lesson && segment.isBlock && segment.fromSchoolCalendar
    }

    private static func lesson(_ segment: SchoolTimeline.Segment) -> Lesson {
        Lesson(title: segment.title, start: segment.start, end: segment.end)
    }

    static func lesson(in timeline: SchoolTimeline, at now: Date) -> Lesson? {
        timeline.segments.first { isLesson($0) && $0.start <= now && now < $0.end }.map(lesson)
    }

    static func nextLesson(in timeline: SchoolTimeline, after now: Date) -> Lesson? {
        timeline.segments.first { isLesson($0) && $0.start > now }.map(lesson)
    }

    // MARK: Debug

    /// How many outputs ATFM is holding muted (probes).
    var debugHolds: Int { holds.count }

    /// The status without the lesson's name.
    var debugState: String {
        switch status {
        case .off: return "off"
        case .waiting(let next): return next == nil ? "waiting, no lesson left today" : "waiting for the next lesson"
        case .muting: return "in a lesson, muted by ATFM"
        case .alreadyMuted: return "in a lesson, was muted already"
        case .userUnmuted: return "in a lesson, the user turned the sound on"
        case .headphones: return "in a lesson, headphones left alone"
        case .keptMuted: return "lesson over, kept muted while something plays"
        case .cannotMute: return "the output cannot be muted"
        case .noOutput: return "no output"
        }
    }

    // MARK: Which output

    /// Only the installed app touches the Mac's real mute switch: not a snapshot or sample run, and not a
    /// development copy started from the build folder.
    static var usesRealOutput: Bool {
        guard !SoundPanel.simulated, ProcessInfo.processInfo.environment["ATFM_DEBUG_CLASSMUTE"] == nil else { return false }
        return Bundle.main.bundleURL.deletingLastPathComponent().lastPathComponent == "Applications"
    }

    /// The app's instance. Anywhere but the installed app it mutes an output that exists only in memory, and
    /// ATFM_DEBUG_CLASSMUTE sets that output up: "on" / "off" (the switch), "headphones", "nospare", "muted" (off already),
    /// "nomute" (no mute switch), "held" (muted by ATFM in an earlier lesson), "playing" — joined with commas.
    static func make(school: SchoolTicker) -> ClassMute {
        let day = { [unowned school] in school.schoolDay() }
        if usesRealOutput { return ClassMute(output: SystemMuteOutput(), day: day) }
        let memory = MemoryMuteOutput()
        guard let words = ProcessInfo.processInfo.environment["ATFM_DEBUG_CLASSMUTE"]?.split(separator: ",").map(String.init) else {
            // Switched off whatever the saved setting says: a test run has no business reading the school calendar at launch.
            return ClassMute(output: memory, day: day, storage: .none, enabled: false)
        }
        if words.contains("headphones") {
            memory.route = "headphones"
            memory.isPersonal = true
        }
        if words.contains("muted") || words.contains("held") { memory.userSets(muted: true) }
        memory.canMute = !words.contains("nomute")
        memory.isPlaying = words.contains("playing")
        let held = words.contains("held") ? [memory.route ?? "": Date().timeIntervalSince1970] : [:]
        return ClassMute(output: memory, day: day, storage: Storage(load: { held }, save: { _ in }),
                         enabled: !words.contains("off"), sparesHeadphones: !words.contains("nospare"))
    }
}

/// An output that exists only in memory: what probes and debug runs mute instead of the Mac.
@MainActor
final class MemoryMuteOutput: MuteOutput {
    var route: String? = "speakers"
    var canMute = true
    var isPersonal = false
    var isPlaying = false
    var onChange: (() -> Void)?
    /// Every switch ATFM flipped, in order ("mute speakers", "unmute speakers").
    private(set) var log: [String] = []
    /// Like real devices, each output remembers its own switch.
    private var muted: [String: Bool] = [:]

    var isMuted: Bool { route.flatMap { muted[$0] } ?? false }

    func setMuted(_ value: Bool) -> Bool {
        guard canMute, let route else { return false }
        muted[route] = value
        log.append("\(value ? "mute" : "unmute") \(route)")
        return true
    }

    func watch(_ on: Bool) {}

    /// The user presses the mute key.
    func userSets(muted value: Bool) {
        silentlySets(muted: value)
        onChange?()
    }

    /// The switch changes without ATFM hearing about it (it was not running, or the device is slow to say so).
    func silentlySets(muted value: Bool) {
        guard let route else { return }
        muted[route] = value
    }

    /// Another output takes over (headphones connect, AirPods run out of battery).
    func userSwitches(to route: String?, personal: Bool) {
        self.route = route
        isPersonal = personal
        onChange?()
    }

    func isMuted(route: String) -> Bool { muted[route] ?? false }
    func clearLog() { log = [] }
}
