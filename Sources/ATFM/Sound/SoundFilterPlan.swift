import CoreAudio
import Foundation

/// Which sounds the filter is put on.
enum SoundFilterScope: String, CaseIterable, Identifiable {
    /// Everything the Mac plays.
    case everything
    /// Only the apps ticked in the card; everything else plays untouched.
    case chosen

    var id: String { rawValue }
    var title: String { self == .everything ? "모든 소리" : "고른 앱만" }
}

/// An app that can be ticked for "고른 앱만".
struct SoundFilterCandidate: Identifiable, Equatable {
    /// Bundle ID or path: what the choice is remembered by.
    let id: String
    let name: String
    let bundlePath: String?
    var isPlaying: Bool
    /// Core Audio knows the app right now (it has opened audio), so the filter can sit on it.
    var isRunning: Bool
    var isChosen: Bool
}

/// What the audio path has to look like for the filter, worked out from plain values so it can be checked
/// without touching any audio: which processes the filter's own tap takes, and which of the per-app routes
/// (apps that have a volume of their own) carry the effects as well.
struct SoundFilterPlan: Equatable {
    enum Tap: Equatable {
        /// The filter needs no tap of its own (nothing to cover right now, or app routes cover it all).
        case none
        /// Everything the Mac plays except these processes.
        case everythingExcept([AudioObjectID])
        /// Only these processes, mixed together.
        case only([AudioObjectID])
    }

    /// An app Core Audio knows about, with every process that plays for it.
    struct App: Equatable {
        var key: String
        var storageKey: String
        var objectIDs: [AudioObjectID]
        var isPlaying = false
    }

    var tap: Tap
    /// Keys of the per-app routes that get the effects.
    var chained: Set<String>

    /// The filter is in somebody's audio path.
    var isActive: Bool { tap != .none || !chained.isEmpty }

    /// - Parameters:
    ///   - chosen: storage keys ticked for "고른 앱만".
    ///   - routed: per-app routes that exist (apps with a lowered volume), by app key, with the processes each one taps.
    ///   - own: ATFM's own process: what it plays is the result, never the input.
    static func make(scope: SoundFilterScope, chosen: Set<String>, apps: [App], routed: [String: [AudioObjectID]], own: AudioObjectID) -> SoundFilterPlan {
        switch scope {
        case .everything:
            // One tap takes everything else; an app with its own route is left out of it and filtered on that route instead.
            let excluded = Set(routed.values.flatMap { $0 }).subtracting([own]).sorted()
            return SoundFilterPlan(tap: .everythingExcept([own] + excluded), chained: Set(routed.keys))
        case .chosen:
            let picked = apps.filter { chosen.contains($0.storageKey) }
            let direct = Set(picked.filter { routed[$0.key] == nil }.flatMap(\.objectIDs)).subtracting([own]).sorted()
            return SoundFilterPlan(tap: direct.isEmpty ? .none : .only(direct),
                                   chained: Set(picked.filter { routed[$0.key] != nil }.map(\.key)))
        }
    }

    /// Whether the filter's own tap should be hearing something right now (for the "no sound is arriving" warning).
    static func expectsInput(scope: SoundFilterScope, chosen: Set<String>, apps: [App], routed: [String: [AudioObjectID]], othersPlaying: Bool) -> Bool {
        switch scope {
        case .everything: return othersPlaying
        case .chosen: return apps.contains { chosen.contains($0.storageKey) && routed[$0.key] == nil && $0.isPlaying }
        }
    }
}
