import Foundation

/// The Claude models the assistant works with. Claude itself picks one of `helpers` for each situation (see
/// `AssistantPrompt`). Haiku only ever watches the live feed: it is a twentieth of Sonnet's price, which is what
/// makes looking every few seconds affordable; before anything is said to the user, Sonnet looks again.
/// Prices are list prices in US dollars per million tokens (as of December 2026) and only feed the estimates
/// shown in the tab and the daily limit.
enum AssistantModel: String, Codable, CaseIterable {
    case sonnet = "claude-sonnet-5-5"
    case opus = "claude-opus-5-5"
    case fable = "claude-fable-5-2"
    case haiku = "claude-haiku-5-5"

    /// The ones that help. Claude chooses among these.
    static let helpers: [AssistantModel] = [.sonnet, .opus, .fable]
    /// The ones that can watch the live feed.
    static let watchers: [AssistantModel] = [.haiku, .sonnet]

    /// The name Claude uses for it in its answers.
    var word: String {
        switch self {
        case .sonnet: return "sonnet"
        case .opus: return "opus"
        case .fable: return "fable"
        case .haiku: return "haiku"
        }
    }

    /// A helper by the name Claude gave it.
    init?(word: String) {
        guard let match = Self.helpers.first(where: { $0.word == word.lowercased() }) else { return nil }
        self = match
    }

    var title: String {
        switch self {
        case .sonnet: return "Sonnet 5.5"
        case .opus: return "Opus 5.5"
        case .fable: return "Fable 5.2"
        case .haiku: return "Haiku 5.5"
        }
    }

    /// Whether a request its safety filter declines can be handed to another model by the API itself.
    var hasFallback: Bool { self != .haiku }

    /// Whether the API will write its answers out faster for twice the price (`speed: "fast"`).
    var hasFastMode: Bool { self == .opus || self == .fable }

    /// How hard it thinks while helping (`output_config.effort`).
    var helpEffort: String { self == .fable ? "high" : "medium" }

    var price: (input: Double, cacheWrite: Double, cacheRead: Double, output: Double) {
        switch self {
        case .sonnet: return (2, 2.5, 0.10, 10)
        case .opus: return (4, 5, 0.20, 20)
        case .fable: return (8, 10, 0.20, 40)
        case .haiku: return (0.10, 0.125, 0.01, 0.50)             // for prompts up to 100,000 tokens; ours are a few thousand
        }
    }
}

/// What one request used.
struct AssistantUsage: Equatable {
    var input = 0
    var cacheWrite = 0
    var cacheRead = 0
    var output = 0
    var searches = 0

    /// A web search costs a cent on top of its tokens.
    func dollars(_ model: AssistantModel) -> Double {
        let price = model.price
        return (Double(input) * price.input + Double(cacheWrite) * price.cacheWrite + Double(cacheRead) * price.cacheRead
            + Double(output) * price.output) / 1_000_000 + Double(searches) * 0.01
    }
}

/// What a moment looked like, in a word. Claude sorts it; the policy learns per kind.
enum HelpKind: String, Codable, CaseIterable {
    case error, stuck, searching, repeating, writing, study, choice, none

    var title: String {
        switch self {
        case .error: return "오류가 떴을 때"
        case .stuck: return "손이 멈췄을 때"
        case .searching: return "뭔가 찾아 헤맬 때"
        case .repeating: return "같은 일을 되풀이할 때"
        case .writing: return "글을 쓸 때"
        case .study: return "공부할 때"
        case .choice: return "고르고 있을 때"
        case .none: return "그 밖의 때"
        }
    }
}

/// Why the watcher looked at the screen.
enum LookTrigger: String, Codable {
    case routine            // the regular look
    case stall              // the hands went still for a while
    case thrash             // jumping between apps
    case asked              // the user pressed the shortcut
    case heard              // something was said or played while the screen stood still

    var title: String {
        switch self {
        case .routine: return "평소처럼 훑어볼 때"
        case .stall: return "손을 멈추고 뜸들일 때"
        case .thrash: return "앱 사이를 왔다 갔다 할 때"
        case .asked: return "직접 불렀을 때"
        case .heard: return "소리를 듣고 있을 때"
        }
    }
}

/// What Claude made of one picture of the screen.
struct ScreenLook: Equatable {
    /// What is on the screen and what changed, in a line: the next look gets it back, so Claude knows what it saw.
    var seen = ""
    var situation = ""
    var needsHelp = false
    var confidence = 0.0            // 0…1
    var kind = HelpKind.none
    var helper = AssistantModel.opus
    var dayTitle = ""
    var noteTitle = ""
    var note = ""

    /// From the JSON the request asked for (`AssistantPrompt.lookSchema`).
    init?(json text: String) {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return nil }
        func line(_ key: String) -> String { (object[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        seen = String(line("seen").replacingOccurrences(of: "\n", with: " ").prefix(200))
        situation = Self.blank(line("situation"))
        needsHelp = object["needs_help"] as? Bool ?? false
        confidence = min(1, max(0, (object["confidence"] as? NSNumber)?.doubleValue ?? 0) / 100)
        kind = HelpKind(rawValue: line("kind")) ?? .none
        helper = AssistantModel(word: line("helper")) ?? .opus
        dayTitle = line("day_title")
        noteTitle = line("note_title")
        note = line("note")
    }

    init() {}

    /// The situation has to fit "지금 상황 보니까 ___ 같은데 맞아?": no full stop, no "같은데" of its own.
    static func blank(_ text: String) -> String {
        var line = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        line = line.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”‘’.?!…"))
        for tail in ["같은데 맞아", "같은데", "것 같아", "같아"] where line.hasSuffix(tail) {
            line = String(line.dropLast(tail.count)).trimmingCharacters(in: .whitespaces)
            if tail == "것 같아" { line += " 것" }
            break
        }
        return String(line.prefix(120))
    }
}

/// What became of an offer to help that Claude made by itself.
enum OfferAnswer: String, Codable {
    case yes, no
    /// Nobody answered. Not a "no": the user may simply not have seen it, so nothing is learnt from it.
    case none

    var mark: String {
        switch self {
        case .yes: return "응"
        case .no: return "아니"
        case .none: return "무응답"
        }
    }
}

/// What the policy knows about a moment when it decides whether to speak up.
struct HelpSignal: Codable, Equatable {
    var kind: HelpKind
    var trigger: LookTrigger
    var app: String                 // bundle identifier, or the name when there is none
    var appName: String
    /// How sure Claude was, 0…1.
    var confidence: Double
}

struct HelpOffer: Codable, Identifiable, Equatable {
    var id = UUID()
    var at: Date
    var signal: HelpSignal
    var situation: String
    /// What the policy gave this offer before it was made.
    var chance: Double
    var answer: OfferAnswer = .none
}

/// One thing the watcher wrote down. `until` moves on while the same thing goes on.
struct WatchNote: Codable, Equatable, Identifiable {
    var id = UUID()
    var from: Date
    var until: Date
    var app: String
    var title: String
    var detail: String
    /// Written because the user was helped, not because of a look.
    var isHelp = false
}

/// One day of watching.
struct WatchDay: Codable, Equatable {
    var day: String                 // "2026-12-17"
    var title = ""
    var summary = ""
    var notes: [WatchNote] = []
    /// How many of the notes have been worked into the long-term memory.
    var tidied = 0
}

/// How often the watcher looks while nothing in particular is going on.
enum LookPace: Int, CaseIterable, Identifiable {
    case minute = 60, three = 180, five = 300, ten = 600

    static let standard = LookPace.three
    var id: Int { rawValue }
    var title: String { "\(rawValue / 60)분마다" }
}

enum DayLimit {
    static let standard = 1.0
    /// 0: no limit.
    static let choices: [Double] = [0.5, 1, 2, 5, 0]
    static func title(_ dollars: Double) -> String { dollars == 0 ? "한도 없음" : String(format: "하루 $%g", dollars) }
}
