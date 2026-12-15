import Foundation

/// What the user said about an idea. Everything is kept, whatever the answer.
enum IdeaVerdict: String, Codable, CaseIterable {
    case pending, approved, rejected

    var mark: String {
        switch self {
        case .pending: return "·"
        case .approved: return "✓"
        case .rejected: return "✗"
        }
    }
}

struct Idea: Identifiable, Codable, Equatable {
    var id = UUID()
    /// Its place in the factory's archive, counted from 1 and never reused.
    var number: Int
    var text: String
    var createdAt: Date
    var verdict: IdeaVerdict = .pending
    var judgedAt: Date?
    /// Seconds from asking to showing.
    var thinkSeconds: Double = 0
    /// "키우기": the plan Claude wrote for it when asked — what to build first, how, and the first step.
    var plan: [String]?
    var plannedAt: Date?
    /// When the idea was put on the checklist (as a "someday" task).
    var sentAt: Date?
    /// When the plan's first step was put on today's checklist.
    var stepSentAt: Date?

    /// The plan's last line, when the plan has all three: the one thing to do today.
    var firstStep: String? { plan.flatMap { $0.count == IdeaPlan.labels.count ? $0.last : nil } }
}

/// The Claude models a factory can run on. Prices are list prices in US dollars per million tokens
/// (as of November 2026) and only feed the rough cost shown next to a factory.
enum ClaudeModel: String, CaseIterable, Identifiable {
    case opus = "claude-opus-5-5"
    case sonnet = "claude-sonnet-5-5"
    case haiku = "claude-haiku-5-5"

    static let standard = ClaudeModel.opus

    var id: String { rawValue }

    var title: String {
        switch self {
        case .opus: return "Opus 5.5"
        case .sonnet: return "Sonnet 5.5"
        case .haiku: return "Haiku 5.5"
        }
    }

    var note: String {
        switch self {
        case .opus: return "가장 깊게 생각 · 기본"
        case .sonnet: return "빠름 · Opus의 절반 값"
        case .haiku: return "가장 빠르고 쌈 · Opus의 1/40 값"
        }
    }

    var price: (input: Double, output: Double) {
        switch self {
        case .opus: return (4, 20)
        case .sonnet: return (2, 10)
        case .haiku: return (0.10, 0.50)
        }
    }

    /// Whether a request may ask the API to hand a declined request to another model by itself.
    var takesFallbacks: Bool { self != .haiku }
}

/// How hard the model thinks before answering (`output_config.effort`).
enum ThinkDepth: String, Codable, CaseIterable, Identifiable {
    case low, medium, high

    var id: String { rawValue }

    var title: String {
        switch self {
        case .low: return "가볍게"
        case .medium: return "보통"
        case .high: return "깊게"
        }
    }
}

/// How long a factory is asked to run.
enum RunLength: Hashable, Identifiable {
    case hours(Int)
    case days(Int)
    /// Until this many more ideas have come out.
    case ideas(Int)
    case untilOff

    static let byTime: [RunLength] = [.hours(1), .hours(3), .hours(6), .hours(12), .days(1), .days(3), .days(7)]
    static let byCount: [RunLength] = [.ideas(1), .ideas(10), .ideas(30)]

    var id: String { title }

    var title: String {
        switch self {
        case .hours(let count): return "\(count)시간"
        case .days(let count): return "\(count)일"
        case .ideas(let count): return count == 1 ? "하나만" : "\(count)개"
        case .untilOff: return "끌 때까지"
        }
    }

    /// As it reads on the button that starts a factory.
    var startTitle: String {
        switch self {
        case .hours, .days: return "\(title) 동안"
        case .ideas(let count): return count == 1 ? "하나만 만들기" : "\(count)개 만들 때까지"
        case .untilOff: return "끌 때까지 계속"
        }
    }

    func end(from start: Date) -> Date? {
        switch self {
        case .hours(let count): return start.addingTimeInterval(Double(count) * 3600)
        case .days(let count): return start.addingTimeInterval(Double(count) * 86400)
        case .ideas, .untilOff: return nil
        }
    }

    var count: Int? {
        if case .ideas(let count) = self { return count }
        return nil
    }
}

/// A factory that is switched on.
struct FactoryRun: Codable, Equatable {
    var startedAt: Date
    /// nil: no end by the clock.
    var until: Date?
    /// Ideas still to make before it stops by itself; nil: no such limit.
    var remaining: Int?
    /// When the next idea is due to be thought about.
    var nextAt: Date
}

struct TokenUsage: Codable, Equatable {
    var input = 0
    var output = 0
    var requests = 0
    /// Estimated from list prices at the time of each request.
    var dollars: Double = 0
}

struct IdeaFactory: Identifiable, Codable, Equatable {
    var id = UUID()
    var name: String
    /// The topic, as the user threw it in.
    var keywords: String
    var createdAt: Date
    var model: String = ClaudeModel.standard.rawValue
    var depth: ThinkDepth = .medium
    /// Seconds of rest between one idea and thinking about the next.
    var pace: Double = IdeaFactory.standardPace
    var run: FactoryRun?
    var nextNumber = 1
    var ideas: [Idea] = []
    var usage = TokenUsage()
    var lastError: String?

    static let standardPace: Double = 300
    static let paces: [(seconds: Double, title: String)] = [
        (0, "쉬지 않고"), (60, "1분"), (300, "5분"), (900, "15분"), (1800, "30분"), (3600, "1시간"),
    ]

    var isRunning: Bool { run != nil }
    var claudeModel: ClaudeModel { ClaudeModel(rawValue: model) ?? .standard }
    var paceTitle: String { Self.paces.first { $0.seconds == pace }?.title ?? "\(Int(pace / 60))분" }

    func count(_ verdict: IdeaVerdict) -> Int { ideas.reduce(0) { $0 + ($1.verdict == verdict ? 1 : 0) } }

    /// A name for a factory made from these keywords: the first of them.
    static func suggestedName(for keywords: String) -> String {
        let first = keywords.split(whereSeparator: { ",，、/\n".contains($0) }).first.map(String.init) ?? keywords
        let trimmed = first.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.prefix(16))
    }
}
