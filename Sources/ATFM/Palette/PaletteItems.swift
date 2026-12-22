import Foundation

/// Everything the palette can ask the app to do. Only a name for it: the doing is in one place (AppDelegate), so
/// a test run can write the name down instead.
enum PaletteAction: Equatable {
    case openTab(AppTab)
    case openSection(AppTab, String)
    case startTimer(TimeInterval)
    case timerStart, timerPause, timerReset, timerAddMinute
    case stopwatchToggle, stopwatchReset
    case keepAwake(Bool)
    case batteryBar(Bool)
    case captureText, pickColor
    case assistantHelp
    case assistantWatch(Bool)
    case chatPrivacy(Bool)
    case autoClick(Bool)
    case autoScroll(Bool)
    case lockScreen, screenSaver, sleepDisplay
    case keyboardBacklight(Bool)
    case hiddenFiles(Bool)
    case desktopIcons(hidden: Bool)
    case ejectAll
    case appearance(AppearanceMode)
    case theme(AppTheme)
    case playPause, nextTrack, previousTrack
    case miniPlayer(Bool)
    case mute(Bool)
    case speedTest
    case tagFiles
    case phoneLink(Bool)
    case phoneRing
    case newNote(String)
    case addTodo(String, someday: Bool)
    case toggleTodo(UUID)
    case openNote(UUID)
    case copyClip(Int64)
    case copyText(String)
    case tell(String)
    case lookUp(String)
    case translate(String)
    case askAI(String)
    case quit

    /// Starts picking something on the screen: the palette has to be gone, and the keyboard back, first.
    var needsClearScreen: Bool { self == .captureText || self == .pickColor }
}

struct PaletteItem: Identifiable {
    enum Kind: String {
        case tab, action, answer, make, todo, note, clip

        var label: String {
            switch self {
            case .tab: return "탭"
            case .action: return "동작"
            case .answer: return "계산"
            case .make: return "바로 하기"
            case .todo: return "할 일"
            case .note: return "메모"
            case .clip: return "클립보드"
            }
        }
    }

    /// The same from one opening to the next for tabs and actions ("tab.timers", "act.lock"), so use can be counted.
    let id: String
    let kind: Kind
    let title: String
    var subtitle: String?
    let symbol: String
    var keywords: [String] = []
    let action: PaletteAction
    /// Whether choosing it is worth remembering (tabs and actions: yes; a copied text or a sum: no).
    var counts: Bool { kind == .tab || kind == .action }
}

/// The state the list of commands is written from, read once when the palette opens.
struct PaletteWorld {
    var timerRunning = false
    var timerPaused = false
    var timerFinished = false
    var timerDuration: TimeInterval = 25 * 60
    var stopwatchRunning = false
    var stopwatchHasTime = false
    var awake = false
    /// nil when this Mac has no battery.
    var batteryBarOn: Bool?
    var watching = false
    /// The always-on watcher is put away: it is not offered.
    var watchArchived = false
    var phoneOn = false
    var phoneConnected = false
    var privacyOn = false
    var autoClickRunning = false
    var autoScrollOn = false
    var backlightAvailable = false
    var hiddenFilesShown = false
    var desktopIconsHidden = false
    var appearance: AppearanceMode = .system
    var theme: AppTheme = .atfm
    var miniPlayerOn = false
    /// nil when the output has no mute to flip.
    var muted: Bool?
    var calcDegrees = true
    var clips: [ClipItem] = []
    var notes: [QuickNote] = []
    var todos: [ChecklistItem] = []
}

/// The commands: every tab, and the things that can be done without opening one.
@MainActor
enum PaletteCatalog {
    private static let tabWords: [AppTab: [String]] = [
        .clipboard: ["clipboard", "복사 기록", "히스토리", "history", "붙여넣기", "paste"],
        .checklist: ["checklist", "할 일", "할일", "투두", "todo", "마감", "보관함"],
        .notes: ["notes", "memo", "미니 메모", "노트", "note"],
        .dates: ["dates", "달력", "캘린더", "calendar", "디데이", "d-day", "일정", "공휴일", "학교 시간"],
        .dictionary: ["dictionary", "영어사전", "국어사전", "단어", "뜻"],
        .calculator: ["calculator", "calc", "계산"],
        .translate: ["translate", "번역기", "통역"],
        .timers: ["timers", "timer", "카운트다운", "알람"],
        .awake: ["awake", "잠자기 방지", "잠들지 않게", "caffeine", "카페인", "덮개"],
        .system: ["system", "cpu", "메모리", "배터리", "온도", "저장 공간", "프로세스"],
        .network: ["network", "와이파이", "wifi", "인터넷", "ip", "속도"],
        .actions: ["actions", "휴지통", "숨김 파일", "앱 정리", "디스크 추출"],
        .tools: ["tools", "ocr", "텍스트 복사", "색상 추출", "컬러 피커", "스포이트"],
        .autoclick: ["autoclick", "자동 클릭", "auto click", "연타"],
        .autoscroll: ["autoscroll", "쇼츠", "shorts", "릴스", "reels", "auto scroll"],
        .privacy: ["privacy", "가리기", "블러", "카톡", "메신저"],
        .cctv: ["cctv", "카메라", "웹캠", "감시 카메라", "움직임"],
        .convert: ["convert", "변환", "다운로드", "유튜브", "youtube", "mp3", "mp4"],
        .audio: ["audio", "오디오", "자르기", "트림", "페이드"],
        .player: ["player", "음악", "가사", "노치", "비주얼라이저", "플레이리스트", "now playing"],
        .sound: ["sound", "볼륨", "음량", "앱별 볼륨", "사운드 필터", "수업 중 음소거"],
        .ai: ["ai", "gemini", "제미나이", "챗봇", "채팅"],
        .ideas: ["ideas", "아이디어", "claude", "클로드"],
        .assistant: ["assistant", "어시스턴트", "도우미", "상시 감시", "직접 알려 주기"],
        .files: ["files", "file tags", "태그", "꼬리표", "파일 설명", "finder"],
        .phone: ["phone", "핸드폰", "휴대폰", "안드로이드", "android", "알림", "전화", "kde connect", "갤럭시"],
        .settings: ["settings", "환경설정", "preferences", "테마", "로그인 시 실행"],
    ]

    static func commands(_ world: PaletteWorld) -> [PaletteItem] {
        var list: [PaletteItem] = []
        func add(_ id: String, _ title: String, _ symbol: String, _ action: PaletteAction, _ keywords: [String] = [], subtitle: String? = nil) {
            list.append(PaletteItem(id: "act." + id, kind: .action, title: title, subtitle: subtitle, symbol: symbol, keywords: keywords, action: action))
        }
        for tab in AppTab.allCases {
            list.append(PaletteItem(id: "tab." + tab.rawValue, kind: .tab, title: tab.title, subtitle: nil, symbol: tab.icon,
                                    keywords: tabWords[tab] ?? [tab.rawValue], action: .openTab(tab)))
        }

        // 타이머 · 스톱워치
        let length = TimerCenter.format(world.timerDuration, showFraction: false)
        if world.timerRunning {
            add("timer.pause", "타이머 일시 정지", "pause.circle", .timerPause, ["timer pause", "멈춤"])
            add("timer.more", "타이머 1분 더", "plus.circle", .timerAddMinute, ["timer add minute", "연장"])
        } else if world.timerPaused {
            add("timer.start", "타이머 계속", "play.circle", .timerStart, ["timer resume", "재개"])
            add("timer.more", "타이머 1분 더", "plus.circle", .timerAddMinute, ["timer add minute", "연장"])
        } else {
            add("timer.start", "타이머 시작", "play.circle", .timerStart, ["timer start"], subtitle: "지난번 길이 그대로 · \(length)")
        }
        if world.timerRunning || world.timerPaused || world.timerFinished {
            add("timer.reset", "타이머 지우기", "arrow.counterclockwise.circle", .timerReset, ["timer reset", "초기화", "취소"])
        }
        for minutes in [5, 10, 25] {
            add("timer.\(minutes)", "타이머 \(minutes)분", "timer", .startTimer(Double(minutes * 60)), ["timer \(minutes)"],
                subtitle: world.timerRunning || world.timerPaused ? "지금 타이머를 지우고 새로 시작" : nil)
        }
        add("stopwatch.toggle", world.stopwatchRunning ? "스톱워치 멈춤" : "스톱워치 시작", "stopwatch", .stopwatchToggle, ["stopwatch"])
        if world.stopwatchHasTime { add("stopwatch.reset", "스톱워치 지우기", "arrow.counterclockwise", .stopwatchReset, ["stopwatch reset", "초기화"]) }
        add("stopwatch.open", "스톱워치 열기", "stopwatch", .openSection(.timers, "stopwatch"), ["stopwatch", "랩"])

        // 켜고 끄는 것
        add("awake", world.awake ? "절전 방지 끄기" : "절전 방지 켜기", world.awake ? "moon.zzz.fill" : "moon.zzz", .keepAwake(!world.awake),
            ["잠자기 방지", "잠들지 않게", "awake", "caffeine", "카페인", "keep awake"])
        if let on = world.batteryBarOn {
            add("batterybar", on ? "메뉴 막대 배터리 숨기기" : "메뉴 막대 배터리 보이기", on ? "eye.slash" : "battery.75percent", .batteryBar(!on),
                ["배터리 퍼센트", "배터리 표시", "battery percentage", "menu bar battery", "켜기", "끄기"])
        }
        add("privacy", world.privacyOn ? "채팅 프라이버시 끄기" : "채팅 프라이버시 켜기", world.privacyOn ? "eye" : "eye.slash", .chatPrivacy(!world.privacyOn),
            ["chat privacy", "대화 가리기", "블러"])
        if !world.watchArchived {
            add("watch", world.watching ? "상시 감시 끄기" : "상시 감시 켜기", world.watching ? "eye.slash.circle" : "eye.circle", .assistantWatch(!world.watching),
                ["assistant watch", "어시스턴트", "화면 지켜보기"])
        }
        add("phone", world.phoneOn ? "폰 연결 끄기" : "폰 연결 켜기", world.phoneOn ? "iphone.slash" : "smartphone", .phoneLink(!world.phoneOn),
            ["phone link", "핸드폰", "휴대폰", "안드로이드", "알림 받기"])
        if world.phoneConnected { add("phone.ring", "폰 울리기", "bell.and.waves.left.and.right", .phoneRing, ["find my phone", "폰 찾기", "핸드폰 찾기", "휴대폰 찾기", "벨"]) }
        add("help", "라이브 Assistant 깨우기/재우기", "sparkle.magnifyingglass", .assistantHelp, ["assistant help", "어시스턴트", "도와줘", "claude", "라이브", "live", "도움 부르기", "말로"])
        add("autoclick", world.autoClickRunning ? "오토클릭 정지" : "오토클릭 시작", "cursorarrow.click.2", .autoClick(!world.autoClickRunning),
            ["auto click", "자동 클릭"], subtitle: world.autoClickRunning ? nil : "탭에서 정한 대로 바로 누르기 시작해요")
        add("autoscroll", world.autoScrollOn ? "자동 스크롤 끄기" : "자동 스크롤 켜기", "play.square.stack", .autoScroll(!world.autoScrollOn),
            ["auto scroll", "쇼츠", "shorts", "릴스"])
        add("miniplayer", world.miniPlayerOn ? "미니 플레이어 끄기" : "미니 플레이어 켜기", "music.note.list", .miniPlayer(!world.miniPlayerOn), ["mini player"])
        if let muted = world.muted {
            add("mute", muted ? "음소거 풀기" : "음소거", muted ? "speaker.wave.2" : "speaker.slash", .mute(!muted), ["mute", "소리 끄기", "무음", "조용히"])
        }

        // 화면에서 집어 오기
        add("ocr", "화면 텍스트 복사", "text.viewfinder", .captureText, ["ocr", "글자 인식", "text capture", "스크린 텍스트"], subtitle: "영역을 끌어서 고르면 글자를 복사해요")
        add("color", "화면 색상 추출", "eyedropper", .pickColor, ["color picker", "컬러 피커", "스포이트", "색 뽑기", "hex"], subtitle: "화면의 한 점을 눌러 색을 복사해요")

        // 음악
        add("play", "재생 / 일시 정지", "playpause", .playPause, ["play pause", "음악", "노래", "멈춤"])
        add("next", "다음 곡", "forward.end", .nextTrack, ["next track", "노래 넘기기", "스킵", "skip"])
        add("previous", "이전 곡", "backward.end", .previousTrack, ["previous track", "앞 곡"])

        // 맥
        add("lock", "화면 잠금", "lock", .lockScreen, ["lock screen", "잠그기"])
        add("screensaver", "화면 보호기 시작", "sparkles.tv", .screenSaver, ["screen saver"])
        add("displayoff", "디스플레이 끄기", "display", .sleepDisplay, ["sleep display", "화면 끄기", "모니터 끄기"])
        if world.backlightAvailable {
            add("backlight.on", "키보드 백라이트 켜기", "keyboard", .keyboardBacklight(true), ["keyboard backlight on", "키보드 불"])
            add("backlight.off", "키보드 백라이트 끄기", "keyboard", .keyboardBacklight(false), ["keyboard backlight off", "키보드 불"])
        }
        add("hidden", world.hiddenFilesShown ? "숨김 파일 가리기" : "숨김 파일 보기", "eye.square", .hiddenFiles(!world.hiddenFilesShown),
            ["hidden files", "dotfiles", "숨긴 파일"], subtitle: "Finder를 다시 시작해요")
        add("desktop", world.desktopIconsHidden ? "데스크탑 아이콘 보이기" : "데스크탑 아이콘 숨기기", "menubar.dock.rectangle", .desktopIcons(hidden: !world.desktopIconsHidden),
            ["desktop icons", "바탕화면 아이콘"], subtitle: "Finder를 다시 시작해요")
        add("eject", "외장 디스크 모두 추출", "eject", .ejectAll, ["eject", "usb 꺼내기", "디스크 꺼내기"])
        add("speedtest", "인터넷 속도 측정", "speedometer", .speedTest, ["speed test", "속도 테스트", "핑", "ping"])
        add("filetag", "Finder에서 고른 파일에 태그 달기", "tag", .tagFiles, ["file tag", "파일 태그", "설명 달기", "꼬리표"], subtitle: "Finder에서 파일을 고른 채로 실행해요")

        // ATFM
        add("note.new", "새 메모", "square.and.pencil", .newNote(""), ["new note", "메모 쓰기", "노트"])
        add("storyboard", "스토리보드 열기", "rectangle.split.3x1", .openSection(.notes, "storyboard"), ["storyboard", "영상 기획"])
        add("periodic", "주기율표 열기", "atom", .openSection(.dictionary, "periodic"), ["periodic table", "원소"])
        for mode in AppearanceMode.allCases where mode != world.appearance {
            let words = mode == .dark ? ["다크 모드", "dark mode", "어둡게"] : mode == .light ? ["라이트 모드", "light mode", "밝게"] : ["시스템 모양", "자동"]
            add("look." + mode.rawValue, "ATFM 모양: " + mode.title, mode == .dark ? "moon" : mode == .light ? "sun.max" : "circle.lefthalf.filled", .appearance(mode),
                ["appearance"] + words)
        }
        for theme in AppTheme.allCases where theme != world.theme {
            add("theme." + theme.rawValue, "테마: " + theme.title, "paintpalette", .theme(theme), ["theme", theme.rawValue, "색"])
        }
        add("quit", "ATFM 종료", "power", .quit, ["quit", "끝내기", "exit"])
        return list
    }

    /// What a line asks for by itself, best first: a sum, a countdown, an errand.
    static func parsed(_ text: String, world: PaletteWorld) -> [PaletteItem] {
        var list: [PaletteItem] = []
        if let sum = PaletteParser.calculation(text, degrees: world.calcDegrees) {
            // Shown with its thousands apart, copied without: 1,024 pasted into a sheet or a line of code is not a number.
            list.append(PaletteItem(id: "calc", kind: .answer, title: "= " + sum.result, subtitle: sum.expression + " · ↩ 결과 복사", symbol: "equal.circle",
                                    action: .copyText(sum.result.replacingOccurrences(of: ",", with: ""))))
        }
        if let seconds = PaletteParser.duration(text) {
            let busy = world.timerRunning || world.timerPaused
            list.append(PaletteItem(id: "timer.custom", kind: .make, title: PaletteParser.words(for: seconds) + " 타이머 시작",
                                    subtitle: busy ? "지금 타이머를 지우고 새로 시작" : "↩ 바로 시작", symbol: "timer", action: .startTimer(seconds)))
        }
        if let errand = PaletteParser.errand(text) {
            list.append(item(for: errand, asked: true))
        }
        return list
    }

    /// What can always be done with a line that names nothing: last in the list.
    static func fallbacks(_ text: String) -> [PaletteItem] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return [] }
        return [.todo(trimmed, someday: false), .note(trimmed), .lookUp(trimmed), .translate(trimmed)].map { item(for: $0, asked: false) }
    }

    private static func item(for errand: PaletteParser.Errand, asked: Bool) -> PaletteItem {
        func short(_ text: String) -> String { text.count > 44 ? String(text.prefix(44)) + "…" : text }
        switch errand {
        case .todo(let text, let someday):
            return PaletteItem(id: asked ? "make.todo" : "more.todo", kind: .make, title: (someday ? "언젠가 할 일에 추가: " : "체크리스트에 추가: ") + short(text),
                               subtitle: nil, symbol: "checklist", action: .addTodo(text, someday: someday))
        case .note(let text):
            return PaletteItem(id: asked ? "make.note" : "more.note", kind: .make, title: "메모로 저장: " + short(text), subtitle: nil, symbol: "note.text.badge.plus", action: .newNote(text))
        case .tell(let text):
            return PaletteItem(id: "make.tell", kind: .make, title: "Assistant에게 알려 주기: " + short(text), subtitle: "직접 알려 준 것에 적어 둬요", symbol: "person.text.rectangle", action: .tell(text))
        case .lookUp(let text):
            return PaletteItem(id: asked ? "make.dict" : "more.dict", kind: .make, title: "사전에서 찾기: " + short(text), subtitle: nil, symbol: "character.book.closed", action: .lookUp(text))
        case .translate(let text):
            return PaletteItem(id: asked ? "make.translate" : "more.translate", kind: .make, title: "번역하기: " + short(text), subtitle: nil, symbol: "translate", action: .translate(text))
        case .ask(let text):
            return PaletteItem(id: "make.ask", kind: .make, title: "간편 AI에 묻기: " + short(text), subtitle: "입력칸에 넣어 둬요 · 보내는 건 거기서", symbol: "bubble.left.and.text.bubble.right", action: .askAI(text))
        }
    }

    // MARK: Things kept

    static func item(for clip: ClipItem, now: Date = Date()) -> PaletteItem {
        let line = clip.text.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        let title: String
        switch clip.kind {
        case .files:
            let names = clip.filePaths.map { ($0 as NSString).lastPathComponent }
            title = names.count > 1 ? "\(names[0]) 외 \(names.count - 1)개" : names.first ?? "파일"
        case .image: title = line.isEmpty ? "이미지 \(clip.imageWidth)×\(clip.imageHeight)" : line
        case .text: title = line.isEmpty ? "(빈 줄)" : line
        }
        return PaletteItem(id: "clip.\(clip.id)", kind: .clip, title: String(title.prefix(90)),
                           subtitle: [clip.app.name, ago(clip.createdAt, now: now), "↩ 복사"].compactMap { $0 }.joined(separator: " · "),
                           symbol: clip.kind.symbol, action: .copyClip(clip.id))
    }

    static func item(for note: QuickNote, around query: PaletteQuery? = nil) -> PaletteItem {
        var subtitle = "↩ 열기"
        let lines = note.text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if let query, lines.count > 1 {
            // The line it was found on, when that is not the title.
            if let line = lines.dropFirst().first(where: { PaletteMatch.score(query, content: PaletteKey($0)) > 0 }) { subtitle = String(line.prefix(70)) }
        }
        return PaletteItem(id: "note.\(note.id.uuidString)", kind: .note, title: String(note.title.prefix(90)), subtitle: subtitle, symbol: "note.text", action: .openNote(note.id))
    }

    static func item(for todo: ChecklistItem, now: Date = Date()) -> PaletteItem {
        var parts: [String] = []
        if todo.isSomeday { parts.append("언젠가") }
        if let due = todo.dueAt { parts.append((todo.isOverdue ? "지남 · " : "마감 ") + Deadline.label(due, now: now)) }
        parts.append(todo.isDone ? "↩ 다시 할 일로" : "↩ 끝냄으로 표시")
        return PaletteItem(id: "todo.\(todo.id.uuidString)", kind: .todo, title: String(todo.text.prefix(90)), subtitle: parts.joined(separator: " · "),
                           symbol: todo.isDone ? "checkmark.circle.fill" : "circle", action: .toggleTodo(todo.id))
    }

    static func ago(_ date: Date, now: Date = Date()) -> String {
        let seconds = Int(now.timeIntervalSince(date))
        if seconds < 60 { return "방금" }
        if seconds < 3600 { return "\(seconds / 60)분 전" }
        if seconds < 86_400 { return "\(seconds / 3600)시간 전" }
        return "\(seconds / 86_400)일 전"
    }
}
