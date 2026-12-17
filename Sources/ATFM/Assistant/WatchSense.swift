import Foundation

/// Decides when a look at the screen is worth paying for, from things that cost nothing to know: how long ago
/// the last key or click was, how often apps were switched, when we last looked. Pure, so a made-up day can be
/// run through it.
struct WatchSense {
    var pace: TimeInterval = LookPace.standard.seconds

    /// Hands still for this long is a pause worth a look …
    static let stallAfter: TimeInterval = 40
    /// … and for this long means nobody is there: no looks at all.
    static let awayAfter: TimeInterval = 180
    /// The least time between two looks, whatever the reason.
    static let leastGap: TimeInterval = 60
    /// App switches within a minute that look like searching.
    static let restlessAt = 7

    private(set) var lastLook: Date?
    /// When the hands went still for the pause that was already looked at: one look per pause.
    private var lookedAtPause: Date?
    private var lastThrash: Date?
    private var switches: [Date] = []

    /// Watching was switched on: the first look comes after some twenty seconds, not at once.
    mutating func begin(at now: Date) {
        self = WatchSense(pace: pace)
        lastLook = now.addingTimeInterval(20 - max(pace, Self.leastGap))
    }

    mutating func switchedApp(at now: Date) {
        switches.append(now)
        if switches.count > 60 { switches.removeFirst(20) }
    }

    func switchCount(at now: Date) -> Int { switches.reduce(0) { $0 + (now.timeIntervalSince($1) <= 60 && $1 <= now ? 1 : 0) } }

    static func isAway(idle: TimeInterval) -> Bool { idle >= awayAfter }

    func reason(at now: Date, idle: TimeInterval) -> LookTrigger? {
        guard !Self.isAway(idle: idle) else { return nil }
        let since = lastLook.map { now.timeIntervalSince($0) } ?? .infinity
        guard since >= Self.leastGap else { return nil }
        if idle >= Self.stallAfter {
            let began = now.addingTimeInterval(-idle)
            if let looked = lookedAtPause, abs(began.timeIntervalSince(looked)) < 5 { return nil }
            return .stall
        }
        if switchCount(at: now) >= Self.restlessAt, now.timeIntervalSince(lastThrash ?? .distantPast) >= 300 { return .thrash }
        return since >= pace ? .routine : nil
    }

    mutating func looked(_ trigger: LookTrigger, at now: Date, idle: TimeInterval) {
        lastLook = now
        if trigger == .stall { lookedAtPause = now.addingTimeInterval(-idle) }
        if trigger == .thrash { lastThrash = now }
    }
}

extension LookPace {
    var seconds: TimeInterval { TimeInterval(rawValue) }
}
