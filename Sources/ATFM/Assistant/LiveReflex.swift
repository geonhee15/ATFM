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
    /// A web address in the default browser: a site everybody knows by its name, or a search for some words.
    case visit(String, did: String)

    /// What the bar says when it has done it.
    var did: String {
        switch self {
        case .key(_, _, let did), .scroll(_, let did), .visit(_, let did): return did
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

    /// One key each, on what is selected or on the tab in front. What the bar says afterwards is what it did —
    /// the key it pressed — and not what came of it: with nothing selected, "복사" copies nothing. Closing
    /// (a tab, a window), saving and Return are not here: what they do cannot be told without looking.
    private static let edits: [(LiveReflex, [String])] = [
        (.key(6, command, did: "실행 취소(⌘Z) 눌렀어"), ["실행취소", "되돌려", "되돌리기", "방금거되돌려", "방금한거되돌려", "방금거취소", "방금한거취소", "undo", "undothat"]),
        (.key(6, command | shift, did: "다시 실행(⌘⇧Z) 눌렀어"), ["다시실행", "redo"]),
        (.key(8, command, did: "복사(⌘C) 눌렀어"), ["복사", "이거복사", "선택한거복사", "copy", "copythis", "copythat"]),
        (.key(9, command, did: "붙여넣기(⌘V) 눌렀어"), ["붙여넣어", "붙여넣기", "붙여", "여기붙여넣어", "여기에붙여넣어", "여기붙여", "여기에붙여", "paste", "pastehere", "pasteit"]),
        (.key(7, command, did: "잘라내기(⌘X) 눌렀어"), ["잘라내", "잘라내기", "이거잘라내", "cut", "cutthis"]),
        (.key(0, command, did: "전체 선택(⌘A) 눌렀어"), ["전체선택", "모두선택", "전부선택", "다선택", "전부다선택", "selectall"]),
        (.key(17, command | shift, did: "닫은 탭 다시 열기(⌘⇧T) 눌렀어"),
         ["닫은탭다시열어", "닫은탭열어", "방금닫은탭열어", "방금닫은탭다시열어", "탭다시열어", "닫은탭되살려", "reopentab", "reopenclosedtab", "reopenthetab"]),
        (.key(37, command, did: "주소창(⌘L)으로 갔어"), ["주소창", "주소창으로", "주소창으로가", "주소창눌러", "주소창선택", "주소창클릭"]),
    ]

    /// "세 번째 탭으로 가 줘": ⌘1 to ⌘8, and ⌘9 for the last one, as browsers have it.
    private static let numbered: [(LiveReflex, [String])] = {
        let ordinals = [["첫번째", "1번", "일번", "1번째"], ["두번째", "2번", "2번째"], ["세번째", "3번", "삼번", "3번째"], ["네번째", "4번", "사번", "4번째"],
                        ["다섯번째", "5번", "오번", "5번째"], ["여섯번째", "6번", "육번", "6번째"], ["일곱번째", "7번", "칠번", "7번째"], ["여덟번째", "8번", "팔번", "8번째"], ["마지막", "맨끝", "맨마지막"]]
        let codes: [CGKeyCode] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
        let tails = ["탭", "탭으로", "탭으로가", "탭으로넘어가", "탭으로넘겨", "탭보여", "탭눌러", "탭열어", "탭클릭"]
        return ordinals.enumerated().map { index, names in
            (.key(codes[index], command, did: index == 8 ? "마지막 탭(⌘9)으로 갔어" : "\(index + 1)번째 탭(⌘\(index + 1))으로 갔어"),
             names.flatMap { name in tails.map { name + $0 } })
        }
    }()

    private static let table: [String: LiveReflex] = {
        var table: [String: LiveReflex] = [:]
        for (reflex, ways) in phrases + edits + numbered { for way in ways { table[way] = reflex } }
        return table
    }()

    /// Sites that take what to look for in their address.
    private static let searches: [(names: [String], title: String, url: String)] = [
        (["유튜브", "유투브", "youtube"], "유튜브", "https://www.youtube.com/results?search_query="),
        (["네이버", "naver"], "네이버", "https://search.naver.com/search.naver?query="),
        (["위키백과", "위키피디아", "wikipedia"], "위키백과", "https://ko.wikipedia.org/w/index.php?search="),
        (["깃허브", "깃헙", "github"], "GitHub", "https://github.com/search?q="),
        (["구글지도", "구글맵", "구글맵스", "googlemaps"], "구글 지도", "https://www.google.com/maps/search/?api=1&query="),
    ]

    /// "유튜브에서 고양이 영상 검색해 줘": the site and the words to look for there, when the sentence is nothing
    /// but that. Not what is to be played or opened there ("틀어 줘"), and nothing about what is on screen.
    static func siteQuery(_ text: String) -> (title: String, url: String, query: String)? {
        var words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = words.last, ".!?~ ".contains(last) { words.removeLast() }
        for name in ["클로드야", "클로드", "끌로드", "Claude", "claude"] where words.hasPrefix(name) {
            words = String(words.dropFirst(name.count)).trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
            break
        }
        guard let place = words.range(of: "에서 ") else { return nil }
        let site = words[words.startIndex..<place.lowerBound].lowercased().filter { !$0.isWhitespace }
        guard let found = searches.first(where: { $0.names.contains(site) }) else { return nil }
        let rest = String(words[place.upperBound...])
        guard let verb = rest.range(of: #"\s*(검색|찾아)\s*(좀\s*)?(해\s*주세요|해\s*줄래요?|해\s*줘\s*봐|해\s*줘요?|해\s*봐|해|봐\s*줘|주세요|줄래요?|줘\s*봐|줘요?|봐)?$"#, options: .regularExpression),
              verb.lowerBound > rest.startIndex else { return nil }
        var query = String(rest[rest.startIndex..<verb.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        // "고양이 영상을 검색": the particle belongs to the sentence, not to what is looked for.
        for particle in ["을", "를", "좀"] where query.hasSuffix(particle) && query.count > 2 {
            query = String(query.dropLast(particle.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        guard query.count >= 2, query.count <= 30, !pointing.contains(where: query.contains) else { return nil }
        return (found.title, found.url, query)
    }

    /// Words that point at something on the screen or earlier in the talk: what they mean takes a model.
    private static let pointing = ["이거", "이것", "이걸", "저거", "저것", "그거", "그것", "그걸", "여기", "저기", "화면", "에서", "선택", "드래그", "방금", "아까"]

    /// Sites everybody knows by a name, as they are said (without spaces). An app of the same name comes first.
    private static let sites: [String: (title: String, url: String)] = {
        let list: [([String], String, String)] = [
            (["유튜브", "유투브", "youtube"], "유튜브", "https://www.youtube.com"),
            (["쇼츠", "유튜브쇼츠", "유투브쇼츠", "youtubeshorts", "shorts"], "쇼츠", "https://www.youtube.com/shorts"),
            (["구글", "google"], "구글", "https://www.google.com"),
            (["네이버", "naver"], "네이버", "https://www.naver.com"),
            (["지메일", "gmail"], "Gmail", "https://mail.google.com"),
            (["구글드라이브", "googledrive"], "구글 드라이브", "https://drive.google.com"),
            (["구글캘린더", "googlecalendar"], "구글 캘린더", "https://calendar.google.com"),
            (["구글독스", "구글문서", "googledocs"], "구글 문서", "https://docs.google.com/document"),
            (["새구글독스", "새구글문서", "구글독스새로", "구글문서새로"], "새 구글 문서", "https://docs.new"),
            (["새구글시트", "구글시트새로"], "새 구글 시트", "https://sheets.new"),
            (["새구글슬라이드", "구글슬라이드새로"], "새 구글 슬라이드", "https://slides.new"),
            (["깃허브", "깃헙", "github"], "GitHub", "https://github.com"),
            (["넷플릭스", "netflix"], "넷플릭스", "https://www.netflix.com"),
            (["인스타", "인스타그램", "instagram"], "인스타그램", "https://www.instagram.com"),
            (["트위터", "twitter"], "X", "https://x.com"),
            (["틱톡", "tiktok"], "틱톡", "https://www.tiktok.com"),
            (["레딧", "reddit"], "레딧", "https://www.reddit.com"),
            (["치지직", "chzzk"], "치지직", "https://chzzk.naver.com"),
            (["트위치", "twitch"], "트위치", "https://www.twitch.tv"),
            (["나무위키"], "나무위키", "https://namu.wiki"),
            (["위키백과", "위키피디아", "wikipedia"], "위키백과", "https://ko.wikipedia.org"),
            (["챗지피티", "chatgpt"], "ChatGPT", "https://chatgpt.com"),
        ]
        var table: [String: (title: String, url: String)] = [:]
        for (names, title, url) in list { for name in names { table[name] = (title, url) } }
        return table
    }()

    /// "서울 날씨 검색해 줘": the words to look for, when the sentence is nothing but that. Not what is about
    /// something on screen ("이거 검색해 줘"): that needs a model. (A search inside a site that takes the words in
    /// its address is `siteQuery`.)
    static func query(_ text: String) -> String? {
        var words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = words.last, ".!?~ ".contains(last) { words.removeLast() }
        guard let found = words.range(of: #"\s*(검색|구글링)\s*(좀\s*)?(해\s*주세요|해\s*줄래요?|해\s*줘\s*봐|해\s*줘요?|해\s*봐|해)?$"#, options: .regularExpression),
              found.lowerBound > words.startIndex else { return nil }
        var query = String(words[words.startIndex..<found.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        for name in ["클로드야", "클로드", "끌로드", "Claude", "claude"] where query.hasPrefix(name) {
            query = String(query.dropFirst(name.count)).trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
            break
        }
        for place in ["구글에서", "구글에", "구글로", "인터넷에서", "인터넷에", "웹에서", "웹에"] where query.hasPrefix(place + " ") {
            query = String(query.dropFirst(place.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        guard query.count >= 2, query.count <= 30 else { return nil }
        guard !pointing.contains(where: query.contains) else { return nil }
        return query
    }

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
            guard name.count >= 2, name.count <= 16, !name.contains("에서") else { return nil }
            if knows(name) { return .open(name) }
            // No app of that name: a site everybody calls that.
            if let site = sites[name] { return .visit(site.url, did: "\(site.title) 열었어") }
            return nil
        }
        // Everything but plain letters and digits is escaped: the address has to be one on any macOS.
        let plainOnes = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        if let query = query(text), let escaped = query.addingPercentEncoding(withAllowedCharacters: plainOnes) {
            return .visit("https://www.google.com/search?q=\(escaped)", did: "\"\(query)\" 검색했어")
        }
        // "유튜브에서 고양이 영상 검색해 줘": straight to that site's own search.
        if let found = siteQuery(text), let escaped = found.query.addingPercentEncoding(withAllowedCharacters: plainOnes) {
            return .visit(found.url + escaped, did: "\(found.title)에서 \"\(found.query)\" 검색했어")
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
