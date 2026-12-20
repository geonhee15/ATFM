import AppKit

/// What the live bar does at once, on the Mac itself, without asking a model: the few commands that are one key
/// or one scroll in the window in front, and opening an app by its name.
///
/// A model's answer is most of a turn's time, and for "scroll down" there is nothing to think about. So the
/// whole utterance is compared — as a whole, never a part of it — with a short list of ways to say these things.
/// Anything longer, or said another way, goes to the model as before: a reflex that guesses is worse than a
/// second of waiting.
enum LiveReflex: Equatable {
    /// A key into the window in front: its code, the modifiers held, and what to say was done.
    case key(CGKeyCode, UInt64, did: String)
    /// A scroll in the window in front: screenfuls down (negative: up), or all the way.
    case scroll(pages: Double, did: String)
    case open(String)

    /// What the bar says when it has done it.
    var did: String {
        switch self {
        case .key(_, _, let did), .scroll(_, let did): return did
        case .open(let name): return "\(name) 열었어"
        }
    }

    private static let command = CGEventFlags.maskCommand.rawValue, control = CGEventFlags.maskControl.rawValue, shift = CGEventFlags.maskShift.rawValue

    /// Every way of saying each command, without spaces and without the polite endings.
    private static let phrases: [(LiveReflex, [String])] = [
        (.scroll(pages: 0.8, did: "아래로 내렸어"),
         ["스크롤내려", "스크롤", "스크롤다운", "아래로스크롤", "밑으로스크롤", "스크롤아래로", "스크롤밑으로", "아래로내려", "밑으로내려", "더내려", "더아래로", "scrolldown"]),
        (.scroll(pages: -0.8, did: "위로 올렸어"),
         ["스크롤올려", "스크롤업", "위로스크롤", "스크롤위로", "위로올려", "더올려", "더위로", "scrollup"]),
        (.scroll(pages: -1000, did: "맨 위로 올렸어"),
         ["맨위로", "맨위로가", "맨위로올려", "맨위로스크롤", "스크롤맨위로", "제일위로", "제일위로가", "제일위로올려", "scrolltotop", "gototop"]),
        (.scroll(pages: 1000, did: "맨 아래로 내렸어"),
         ["맨아래로", "맨밑으로", "맨아래로가", "맨밑으로가", "맨아래로내려", "맨밑으로내려", "맨아래로스크롤", "스크롤맨아래로", "맨끝으로", "맨끝으로가", "제일아래로", "제일밑으로",
          "scrolltobottom", "gotobottom"]),
        (.key(17, command, did: "새 탭 열었어"), ["새탭", "새탭열어", "새탭만들어", "새탭띄워", "탭새로열어", "탭하나열어", "새로운탭", "새로운탭열어", "newtab", "opennewtab", "openanewtab"]),
        (.key(48, control, did: "다음 탭으로 갔어"), ["다음탭", "다음탭으로", "다음탭으로가", "다음탭으로넘겨", "다음탭으로넘어가", "다음탭보여", "옆탭", "옆탭으로", "옆탭으로가", "nexttab"]),
        (.key(48, control | shift, did: "이전 탭으로 갔어"), ["이전탭", "이전탭으로", "이전탭으로가", "이전탭으로넘겨", "앞탭", "앞탭으로", "앞탭으로가", "전탭", "전탭으로", "전탭으로가", "previoustab"]),
        (.key(33, command, did: "뒤로 갔어"), ["뒤로", "뒤로가", "뒤로가기", "뒤로돌아가", "이전페이지", "이전페이지로", "이전페이지로가", "전페이지로", "전페이지로가", "goback"]),
        (.key(30, command, did: "앞으로 갔어"), ["앞으로가", "앞으로가기", "다음페이지로", "다음페이지로가", "goforward"]),
        (.key(15, command, did: "새로 고쳤어"), ["새로고침", "새로고쳐", "리로드", "리프레시", "페이지새로고침", "다시불러와", "reload", "refresh", "reloadthepage", "refreshthepage"]),
        (.key(24, command, did: "키웠어"), ["확대", "화면확대", "크게", "더크게", "글씨크게", "글자크게", "zoomin"]),
        (.key(27, command, did: "줄였어"), ["축소", "화면축소", "작게", "더작게", "글씨작게", "글자작게", "zoomout"]),
        (.key(45, command, did: "새 창 열었어"), ["새창", "새창열어", "새창띄워", "창새로열어", "새로운창", "새로운창열어", "newwindow", "openanewwindow"]),
    ]

    private static let table: [String: LiveReflex] = {
        var table: [String: LiveReflex] = [:]
        for (reflex, ways) in phrases { for way in ways { table[way] = reflex } }
        return table
    }()

    /// The endings that only make a command polite, longest first.
    private static let endings = ["해주세요", "해줄래요", "해줄래", "해줘봐", "해줘요", "해줘", "해봐", "해요", "해라", "주세요", "줄래요", "줄래", "줘봐", "줘요", "줘", "봐", "해", "please"]
    private static let names = ["클로드야", "클로드", "끌로드", "claude"]
    private static let openers = ["열어", "켜", "실행", "띄워", "틀어", "open", "launch"]

    /// The utterance without what does not change its meaning: the bar's name, "좀", "한번", the polite ending.
    static func bare(_ text: String) -> String {
        var plain = VoiceWords.plain(text)
        for name in names where plain.hasPrefix(name) && plain.count > name.count { plain.removeFirst(name.count) }
        for filler in ["좀", "한번만", "한번", "please", "can you", "canyou"] { plain = plain.replacingOccurrences(of: filler.replacingOccurrences(of: " ", with: ""), with: "") }
        for ending in endings where plain.hasSuffix(ending) && plain.count > ending.count {
            plain.removeLast(ending.count)
            break
        }
        return plain
    }

    /// The command these words are, when they are nothing but that. `knows` says whether an app of that name is
    /// on this Mac, plainly enough to open it without asking anybody.
    static func match(_ text: String, knows: (String) -> Bool = { _ in false }) -> LiveReflex? {
        guard text.count <= 40 else { return nil }
        let bare = bare(text)
        if let reflex = table[bare] { return reflex }
        // "사파리 열어 줘": the name of one app and nothing else.
        for opener in openers where bare.hasSuffix(opener) && bare.count > opener.count {
            let name = String(bare.dropLast(opener.count))
            // "…에서 …", "…을 …": a sentence about something in an app, not the app.
            guard name.count >= 2, name.count <= 16, !name.contains("에서"), knows(name) else { return nil }
            return .open(name)
        }
        return nil
    }

    /// An app of this name is on this Mac, and only one: its whole name, or the beginning of one name alone.
    @MainActor
    static func knows(_ name: String, among apps: [LiveOpen.App]? = nil) -> Bool {
        let all = apps ?? LiveOpen.apps()
        var whole = 0, partly = 0
        for app in all {
            let best = app.names.map { LiveOpen.fit(name, $0) }.max() ?? 0
            if best == 4 { whole += 1 } else if best == 3 { partly += 1 }
        }
        return whole == 1 || (whole == 0 && partly == 1)
    }
}

/// Holds a turn's effects back until something is known about its words: that they were for the bar (a quick
/// model is reading them meanwhile), or that they were heard right (the transcriber has not had its last word
/// yet). The request leaves at once; what comes of it waits here. That way neither question costs any time when
/// the answer is yes — and when it is no, nothing was done and nothing was shown.
@MainActor
final class LiveGate {
    private(set) var verdict: Bool?
    private var waiting: [CheckedContinuation<Bool, Never>] = []

    func settle(_ yes: Bool) {
        guard verdict == nil else { return }
        verdict = yes
        let all = waiting
        waiting = []
        for one in all { one.resume(returning: yes) }
    }

    func wait() async -> Bool {
        if let verdict { return verdict }
        return await withCheckedContinuation { waiting.append($0) }
    }
}
