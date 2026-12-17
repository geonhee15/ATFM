import Foundation

/// When to speak up, learnt from the user's own answers. Every offer Claude makes by itself is a small bet:
/// "응" moves the moment it was made in (what was going on, in which app, why we looked) towards offering,
/// "아니" moves it away. Offers nobody answered, and help the user asked for, teach nothing.
///
/// It is a logistic model over a handful of on/off features, updated one answer at a time — small enough to
/// be read (`lessons`), and to notice a change of heart within a few answers.
struct HelpPolicy: Codable, Equatable {
    var bias = 0.0
    var weights: [String: Double] = [:]
    var yes = 0
    var no = 0
    var missed = 0
    /// Offers turned down, or not answered, one after the other.
    var refusedInARow = 0
    var missedInARow = 0

    static let step = 0.35
    static let furthest = 2.5
    /// Claude's own certainty that comes out as an even bet while nothing is known.
    static let evenAt = 0.55
    static let certaintyWeight = 5.0

    private static func features(_ signal: HelpSignal) -> [String] {
        ["kind:\(signal.kind.rawValue)", "trigger:\(signal.trigger.rawValue)", "app:\(signal.app)",
         "app+kind:\(signal.app)+\(signal.kind.rawValue)"]
    }

    /// 0…1: how likely it is that an offer is welcome now.
    func chance(_ signal: HelpSignal) -> Double {
        let sum = Self.features(signal).reduce(bias + Self.certaintyWeight * (signal.confidence - Self.evenAt)) { $0 + (weights[$1] ?? 0) }
        return 1 / (1 + exp(-sum))
    }

    /// Whether to offer. Now and then a moment that has fallen somewhat out of favour gets another try —
    /// otherwise a few early refusals would silence it for good. `dice`: 0..<1.
    func offers(_ signal: HelpSignal, dice: Double) -> Bool {
        let chance = chance(signal)
        return chance >= 0.5 || (chance >= 0.3 && dice < 0.12)
    }

    mutating func learn(_ signal: HelpSignal, _ answer: OfferAnswer) {
        switch answer {
        case .none:
            missed += 1
            missedInARow += 1
            return
        case .yes:
            yes += 1
            refusedInARow = 0
        case .no:
            no += 1
            refusedInARow += 1
        }
        missedInARow = 0
        let error = (answer == .yes ? 1 : 0) - chance(signal)
        func moved(_ value: Double, _ share: Double) -> Double { min(Self.furthest, max(-Self.furthest, value + Self.step * share * error)) }
        bias = moved(bias, 0.5)
        for feature in Self.features(signal) { weights[feature] = moved(weights[feature] ?? 0, 1) }
    }

    /// How long to keep quiet after an answer.
    var pause: TimeInterval {
        if refusedInARow > 0 { return min(7200, 900 * pow(2, Double(refusedInARow - 1))) }        // 15 min, 30, 1 h, 2 h
        if missedInARow > 0 { return min(3600, 600 * pow(2, Double(missedInARow - 1))) }          // 10 min, 20, 40, 1 h
        return 300
    }

    /// What it has come to think, in words: the moments it speaks up in and the ones it stays out of.
    func lessons(appName: (String) -> String) -> (welcome: [String], unwelcome: [String]) {
        var named: [(String, Double)] = []
        for (key, weight) in weights where abs(weight) >= 0.15 {
            if key.hasPrefix("kind:"), let kind = HelpKind(rawValue: String(key.dropFirst(5))), kind != .none { named.append((kind.title, weight)) }
            if key.hasPrefix("trigger:"), let trigger = LookTrigger(rawValue: String(key.dropFirst(8))), trigger != .routine { named.append((trigger.title, weight)) }
            if key.hasPrefix("app:") { named.append(("\(appName(String(key.dropFirst(4)))) 쓸 때", weight)) }
        }
        named.sort { abs($0.1) != abs($1.1) ? abs($0.1) > abs($1.1) : $0.0 < $1.0 }
        return (named.filter { $0.1 > 0 }.prefix(3).map(\.0), named.filter { $0.1 < 0 }.prefix(3).map(\.0))
    }
}
