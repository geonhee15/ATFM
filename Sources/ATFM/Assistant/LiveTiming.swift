import Foundation

/// Where one turn of the live bar spent its time — numbers only, never a word of what was said or seen.
///
/// The bar cannot be made faster by guessing: the model's own time to its first word is most of a turn, and it
/// differs by model, by network and by hour. So every turn is measured where it runs, the last few are kept in
/// memory (not on disk), and the tab shows them.
struct LiveTiming: Equatable, Identifiable {
    var id: Int
    var at: Date
    var model: String
    var spoken = false
    /// From the last word heard to the utterance being handed over (the pause that ends it, the transcriber's
    /// last words). Nil for typed words and for words that ended by letting the key go.
    var heardFor: Double?
    /// Asking the quick judge whether the words were for the bar, where it was asked.
    var judged: Double?
    /// From the words to the first request leaving (the picture of the screen is most of it).
    var prepared = 0.0
    /// The requests of this turn.
    var requests = 0
    /// From a request leaving to the model's first sign of an answer, added up — and the first one alone.
    var waited = 0.0
    var firstWait: Double?
    /// From that first sign to the end of each answer, added up.
    var wrote = 0.0
    /// Waiting for the screen to come to rest and taking its picture, added up.
    var settled = 0.0
    var actions = 0
    /// From the words to the first input reaching the Mac.
    var firstAction: Double?
    /// From the words to the bar being free again.
    var total = 0.0
    /// The turn ended with its last action, without another request to say so.
    var oneShot = false
    /// Done on the Mac itself: no request at all.
    var reflex = false
    /// The conversation was kept on the API's side: later requests carried only what was new.
    var kept = false
    /// The request left when the pause came, before the transcriber's last word on the utterance.
    var early = false
    /// Tokens read from the API's cache, and tokens that were not.
    var cached = 0
    var fresh = 0

    /// One line for the tab: "1.4초 · 첫 동작 0.9초 · 요청 1번(기다림 0.7초)".
    var line: String {
        func s(_ seconds: Double) -> String { String(format: "%.1f초", seconds) }
        var parts = ["전체 \(s(total))"]
        if let firstAction { parts.append("첫 동작 \(s(firstAction))") }
        if reflex {
            parts.append("맥에서 바로")
        } else {
            parts.append("요청 \(requests)번 (첫 응답까지 \(s(firstWait ?? waited)), 모델 \(s(waited + wrote)))")
        }
        if settled > 0.05 { parts.append("화면 확인 \(s(settled))") }
        if let heardFor { parts.append("말 끝 기다림 \(s(heardFor))") }
        if let judged { parts.append("가려 듣기 \(s(judged))") }
        var tags: [String] = [model]
        if oneShot { tags.append("한 번에 끝냄") }
        if kept { tags.append("이어 보내기") }
        if early { tags.append("미리 보냄") }
        return parts.joined(separator: " · ") + " — " + tags.joined(separator: ", ")
    }

    /// The middle one of some numbers.
    static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        return sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2
    }

    /// What the last turns came to, for one line above the list.
    static func summary(_ turns: [LiveTiming]) -> String? {
        let asked = turns.filter { !$0.reflex && $0.requests > 0 }
        guard asked.count >= 2 else { return nil }
        func s(_ seconds: Double?) -> String { seconds.map { String(format: "%.1f초", $0) } ?? "–" }
        let first = median(asked.compactMap(\.firstWait)), whole = median(asked.map(\.total))
        let acted = median(asked.compactMap(\.firstAction))
        let perRequest = median(asked.map { ($0.waited + $0.wrote) / Double(max(1, $0.requests)) })
        return "최근 \(asked.count)번의 가운데 값 — 첫 응답까지 \(s(first)), 요청 하나 \(s(perRequest)), 첫 동작까지 \(s(acted)), 전체 \(s(whole))"
    }
}
