import AppKit
import UserNotifications
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = ClipboardStore()
    private var statusItem: NSStatusItem?
    private var bubble: BubblePanelController?
    private var monitor: ClipboardMonitor?
    private var viewModel: ClipboardViewModel?
    private let appState = AppState()
    private let identityResolver = ProcessIdentityResolver()
    private var systemMonitor: SystemMonitor?
    private var networkMonitor: NetworkMonitor?
    private let speedTester = SpeedTester()
    private let quickActions = QuickActions()
    private var checklist: ChecklistStore?
    private var notes: QuickNotesStore?
    private var storyboards: StoryboardStore?
    private var dates: DateStore?
    private var holidays: HolidayStore?
    private var school: SchoolTicker?
    private var classMute: ClassMute?
    private var notchProgress: NotchProgress?
    private var notchTitle: NotchTitle?
    private var batteryBar: BatteryBar?
    private var statusTicker: StatusTicker?
    private var cleaner: AppCleaner?
    private let keepAwake = KeepAwake()
    private var gemini: GeminiChat?
    private var ideas: IdeaFactoryCenter?
    private var assistant: AssistantCenter?
    private var assistantCard: AssistantCardController?
    private var liveBar: LiveBarController?
    private let converter = FileConverter()
    private let downloader = MediaDownloader()
    private let audioEditor = AudioEditor()
    private let screenTools = ScreenTools()
    private let autoScroller = AutoScroller()
    private let autoClicker = AutoClicker()
    private let chatPrivacy = ChatPrivacyMode()
    private let cctv = CCTVMonitor()
    private let bridge = BrowserBridge()
    private var privacySampleWindow: NSWindow?
    private let dictionary = DictionaryHub()
    private let calculator = CalculatorModel()
    private let translator = TranslatorModel()
    private let timers = TimerCenter()
    private let externalCalendar = ExternalCalendarSource()
    private let soundPanel = SoundPanel()
    private let nowPlaying = NowPlayingMonitor()
    private var miniPlayer: MiniPlayerController?
    private let palette = CommandPalette()
    private var palettePanel: PalettePanelController?
    private var phone: PhoneCenter?
    private var phoneToasts: PhoneToastController?
    private var fileTags: FileTagStore?
    private var fileTagHover: FileTagHover?
    private var fileTagEditor: FileTagEditorController?
    private let fileTagServices = FileTagServices()

    func applicationDidFinishLaunching(_ notification: Notification) {
        let launchStart = Date()
        let timing = ProcessInfo.processInfo.environment["ATFM_DEBUG_LAUNCH_TIMING"] == "1"
        var lastMark = launchStart
        func mark(_ name: String) {
            guard timing else { return }
            let now = Date()
            NSLog("ATFM launch: %@ +%.0f ms (total %.0f ms)", name, now.timeIntervalSince(lastMark) * 1000, now.timeIntervalSince(launchStart) * 1000)
            lastMark = now
        }
        MainMenuBuilder.install()

        let vm = ClipboardViewModel(store: store)
        let monitor = ClipboardMonitor { [weak vm] clip in vm?.ingest(clip) }
        vm.monitor = monitor
        monitor.start()
        viewModel = vm
        self.monitor = monitor

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
            let image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "ATFM")?
                .withSymbolConfiguration(config)
            image?.isTemplate = true
            button.image = image
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "ATFM"
        }
        statusItem = item
        mark("clipboard + status item")

        let systemMonitor = SystemMonitor(resolver: identityResolver)
        let networkMonitor = NetworkMonitor(resolver: identityResolver)
        self.systemMonitor = systemMonitor
        self.networkMonitor = networkMonitor
        appState.systemMonitor = systemMonitor
        appState.networkMonitor = networkMonitor
        appState.quickActions = quickActions
        appState.soundPanel = soundPanel
        appState.cctv = cctv
        appState.audioEditor = audioEditor
        appState.nowPlaying = nowPlaying
        appState.autoClicker = autoClicker
        let cleaner = AppCleaner(resolver: identityResolver, network: networkMonitor)
        cleaner.restoreMonitors = { [weak self] in self?.appState.updateMonitors() }
        cleaner.playingBundleID = { [weak self] in
            guard let track = self?.nowPlaying.track, track.isPlaying else { return nil }
            return track.sourceBundleID
        }
        self.cleaner = cleaner

        mark("monitors + cleaner")
        let checklist = ChecklistStore(directory: store.directory)
        self.checklist = checklist
        let notesDirectory = ProcessInfo.processInfo.environment["ATFM_DEBUG_NOTES_DIR"].map { URL(fileURLWithPath: $0) } ?? store.directory
        let notes = QuickNotesStore(directory: notesDirectory)
        self.notes = notes
        if ProcessInfo.processInfo.environment["ATFM_DEBUG_NOTES_RICH"] == "1" { notes.debugApplySampleFormatting() }
        let storyboards = StoryboardStore(directory: store.directory)
        self.storyboards = storyboards
        if ProcessInfo.processInfo.environment["ATFM_DEBUG_STORYBOARD_SAMPLE"] == "1" {
            storyboards.seedSample(musicPath: ProcessInfo.processInfo.environment["ATFM_DEBUG_STORYBOARD_MUSIC"],
                                   imagePath: ProcessInfo.processInfo.environment["ATFM_DEBUG_STORYBOARD_IMAGE"])
            if let trim = ProcessInfo.processInfo.environment["ATFM_DEBUG_STORYBOARD_TRIM"] {   // "5,30" seconds
                let parts = trim.split(separator: ",").compactMap { Double($0) }
                if parts.count == 2 { storyboards.setTrim(start: parts[0], end: parts[1]) }
            }
        }
        mark("checklist + notes + storyboards")
        let dates = DateStore(directory: store.directory)
        self.dates = dates
        // "구글 캘린더에도 추가": entries that ask for it get a copy in an account calendar through EventKit.
        if ProcessInfo.processInfo.environment["ATFM_DEBUG_MIRROR_SAMPLE"] == "1" { externalCalendar.enableMirrorSample() }
        dates.mirrorBackend = externalCalendar
        externalCalendar.mirroredEventIDs = { [weak dates] in dates?.mirroredEventIDs ?? [] }
        let holidays = HolidayStore(directory: store.directory)
        self.holidays = holidays
        // "학교 시간 알림": the menu-bar star turns into "12분 후 수학" now and then during school hours.
        let school = SchoolTicker()
        self.school = school
        school.dates = dates
        school.external = externalCalendar
        school.holidays = holidays
        externalCalendar.onStoreChanged = { [weak school] in school?.calendarChanged() }
        if ProcessInfo.processInfo.environment["ATFM_DEBUG_SCHOOL_SAMPLE"] == "1" { school.enableSample() }
        if let pretend = ProcessInfo.processInfo.environment["ATFM_DEBUG_SCHOOL_NOW"] { school.pretend(now: pretend) }
        // "수업 중 자동 음소거": the same school day mutes the Mac while a lesson is on.
        let classMute = ClassMute.make(school: school)
        self.classMute = classMute
        mark("dates + holidays")
        let gemini = GeminiChat(directory: store.directory)
        gemini.copyToPasteboard = { [weak monitor] text in
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            monitor?.markOwnChange()
        }
        self.gemini = gemini
        // "아이디어 공장": factories that keep asking Claude for one short idea at a time.
        let ideas = IdeaFactoryCenter(directory: store.directory)
        ideas.copyToPasteboard = gemini.copyToPasteboard
        self.ideas = ideas
        // "ATFM Assistant": watches the screen, learns when help is welcome, and speaks from its own card. Same key.
        let assistant = AssistantCenter(directory: store.directory)
        assistant.key = { [weak ideas] in ideas?.apiKey ?? "" }
        // The key is read from the keychain in the background (macOS may ask the user first): until it is in,
        // the assistant is told "not yet" rather than "none", and hears when that changes.
        assistant.keyStatus = { [weak ideas] in ideas?.keyStatus ?? .known }
        assistant.rereadKey = { [weak ideas] in ideas?.readKey() }
        ideas.keyChanged = { [weak assistant] in assistant?.keyChanged() }
        self.assistant = assistant
        let assistantCard = AssistantCardController(center: assistant)
        assistantCard.copyToPasteboard = gemini.copyToPasteboard
        self.assistantCard = assistantCard
        // The live bar: floats at the top of the screen, is talked to, answers in text and with the mouse and keyboard.
        let liveBar = LiveBarController(talk: assistant.talk)
        liveBar.copy = gemini.copyToPasteboard
        liveBar.openSettings = { [weak self] in
            guard let self else { return }
            self.appState.select(.assistant)
            if self.bubble?.isVisible != true { self.bubble?.show() }
        }
        self.liveBar = liveBar
        // "파일 태그": tags, a description and the like for any file or folder, shown beside it in Finder.
        let fileTags = FileTagStore(directory: store.directory)
        let fileTagHover = FileTagHover(store: fileTags)
        let fileTagEditor = FileTagEditorController(store: fileTags)
        self.fileTags = fileTags
        self.fileTagHover = fileTagHover
        self.fileTagEditor = fileTagEditor
        setUpFileTags(fileTags, hover: fileTagHover, editor: fileTagEditor)
        // "폰 연결": an Android phone's notifications and calls, over the KDE Connect protocol. Nothing runs until it is switched on.
        let phone = PhoneCenter(directory: store.directory)
        let phoneToasts = PhoneToastController(center: phone)
        phone.copy = gemini.copyToPasteboard
        phone.hidesNow = { [weak self] in self?.chatPrivacy.isEnabled ?? false }
        phone.musicIsPlaying = { [weak nowPlaying] in nowPlaying?.track?.isPlaying ?? false }
        phone.toggleMusic = { [weak nowPlaying] in nowPlaying?.togglePlayPause() }
        self.phone = phone
        self.phoneToasts = phoneToasts
        let miniPlayer = MiniPlayerController(monitor: nowPlaying)
        self.miniPlayer = miniPlayer
        miniPlayer.notch.start()
        // "노치 진행선": what is left of the lesson or the countdown, as a line around the notch.
        let notchProgress = NotchProgress.make(notch: miniPlayer.notch, school: school, timers: timers)
        self.notchProgress = notchProgress
        // "노치 곡 제목": the notch grows sideways for a moment when another song starts.
        let notchTitle = NotchTitle.make(nowPlaying: nowPlaying, notch: miniPlayer.notch)
        self.notchTitle = notchTitle
        // "메뉴 막대 배터리": a battery with its number, beside the star.
        let batteryBar = BatteryBar()
        self.batteryBar = batteryBar
        batteryBar.openTab = { [weak self] in
            guard let self else { return }
            self.appState.select(.system)
            if self.bubble?.isVisible != true { self.bubble?.show() }
        }
        mark("gemini + mini player")
        nowPlaying.start()

        let root = RootView(appState: appState, viewModel: vm, systemMonitor: systemMonitor, batteryBar: batteryBar,
                            networkMonitor: networkMonitor, speedTester: speedTester,
                            quickActions: quickActions, cleaner: cleaner, checklist: checklist, notes: notes, storyboards: storyboards, dates: dates, externalCalendar: externalCalendar, holidays: holidays, school: school, classMute: classMute, notchProgress: notchProgress, notchTitle: notchTitle, dictionary: dictionary,
                            calculator: calculator, translator: translator, timers: timers,
                            keepAwake: keepAwake, gemini: gemini, ideas: ideas, assistant: assistant, converter: converter, downloader: downloader, audioEditor: audioEditor, screenTools: screenTools, autoScroller: autoScroller, autoClicker: autoClicker, chatPrivacy: chatPrivacy, cctv: cctv, bridge: bridge,
                            nowPlaying: nowPlaying, miniPlayer: miniPlayer, sound: soundPanel,
                            fileTags: fileTags, fileTagHover: fileTagHover, editFileTags: { [weak fileTagEditor] in fileTagEditor?.open($0) },
                            phone: phone,
                            quit: { NSApp.terminate(nil) })
        batteryBar.start()
        mark("root view")
        let heightOverride = Double(ProcessInfo.processInfo.environment["ATFM_PANEL_HEIGHT"] ?? "")
        let bubble = BubblePanelController(
            size: NSSize(width: BubblePanelController.defaultSize.width, height: heightOverride ?? BubblePanelController.defaultSize.height),
            useStoredSize: heightOverride == nil,
            content: root,
            anchorProvider: { [weak self] in
                self?.statusTicker?.cancel()        // the bubble hangs from the star, not from a passing line of text
                return self?.statusItemScreenRect()
            }
        )
        bubble.onVisibilityChanged = { [weak self] visible in
            self?.statusItem?.button?.highlight(visible)
            self?.appState.setBubbleVisible(visible)
            if visible { self?.fileTagHover?.refresh() }        // the Accessibility permission may have been given since
            if visible { vm.presentationCount += 1 } else { self?.screenTools.hotkeys.cancelRecording() }
        }
        let env = ProcessInfo.processInfo.environment
        screenTools.willStartTool = { [weak bubble] in bubble?.hide() }
        miniPlayer.notify = { [weak self] title, message in
            self?.screenTools.hud.show(.message("\(title) · \(message)", symbol: "music.note.list"), duration: 4)
        }
        timers.onFinished = { [weak self] message in
            self?.screenTools.hud.show(.message(message, symbol: "timer"), duration: 3)
        }
        UNUserNotificationCenter.current().delegate = self
        observeMenuBarText()
        let statusTicker = StatusTicker(statusItem: item)
        self.statusTicker = statusTicker
        school.present = { [weak self, weak bubble] line, done in
            // The bubble hangs from the star and a running timer writes next to it: both come first.
            guard let self, bubble?.isVisible != true, self.timers.menuBarText == nil else { return false }
            let shown = statusTicker.show(line.text, icon: line.icon, completion: done)
            if env["ATFM_DEBUG_SCHOOL_RUN"] == "1" { NSLog("ATFM school: [%@] \"%@\" shown=%d", line.icon.rawValue, line.text, shown ? 1 : 0) }
            return shown
        }
        school.prepareDemo = { [weak bubble] in bubble?.hide() }
        // An idea takes the star's place the same way, with ✓ and ✗ after it.
        ideas.present = { [weak self, weak bubble] text, hold, answer in
            guard let self, bubble?.isVisible != true, self.timers.menuBarText == nil else { return false }
            return statusTicker.ask(text, icon: .bulb, hold: hold, answer: answer)
        }
        ideas.reveal = { [weak self] in self?.appState.select(.ideas) }
        // "키우기": an approved idea (or the first step of its plan) goes on the checklist.
        ideas.addToChecklist = { [weak checklist] text, someday in checklist?.add(text, someday: someday) }
        if env["ATFM_DEBUG_IDEAS_RUN"] == "1" {             // follow the loop in the log; ATFM_DEBUG_IDEAS_ANSWER clicks for us
            ideas.trace = { NSLog("ATFM ideas: %@ [cpu %.2fs]", $0, Double(clock()) / Double(CLOCKS_PER_SEC)) }
            let script = (env["ATFM_DEBUG_IDEAS_ANSWER"] ?? "").split(separator: ",").map(String.init)
            var round = 0
            let present = ideas.present
            ideas.present = { text, hold, answer in
                guard present?(text, hold, answer) == true else { return false }
                let choice = round < script.count ? script[round] : ""
                round += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) {
                    MainActor.assumeIsolated {
                        switch choice {
                        case "approve": NSLog("ATFM ideas: click ✓ → %d", statusTicker.debugClick(.approve) ? 1 : 0)
                        case "reject": NSLog("ATFM ideas: click ✗ → %d", statusTicker.debugClick(.reject) ? 1 : 0)
                        case "open": statusTicker.openedByClick(); statusTicker.cancel()
                        default: break
                        }
                    }
                }
                return true
            }
        }
        ideas.start()
        if let script = env["ATFM_DEBUG_IDEAS_GROW"], env["ATFM_DEBUG_DATA_DIR"] != nil, let factory = ideas.factories.first?.id {   // "키우기" without a mouse, on scratch data only: "plan:4,send:2,step:4,clear:4" by idea numbers of the first factory
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                for word in script.split(separator: ",") {
                    let parts = word.split(separator: ":")
                    guard parts.count == 2, let number = Int(parts[1]),
                          let idea = ideas.factory(factory)?.ideas.first(where: { $0.number == number })?.id else { continue }
                    switch parts[0] {
                    case "plan":
                        ideas.requestPlan(for: idea, in: factory)
                        for _ in 0..<160 where ideas.planning.contains(idea) { try? await Task.sleep(nanoseconds: 250_000_000) }
                    case "send": ideas.sendToChecklist(idea, in: factory)
                    case "step": ideas.sendFirstStep(idea, in: factory)
                    case "clear": ideas.clearPlan(for: idea, in: factory)
                    default: break
                    }
                    let now = ideas.factory(factory)?.ideas.first { $0.id == idea }
                    NSLog("ATFM ideas: grow %@ → plan %d lines · error %d · sent %d · step sent %d · checklist %d items · requests %d", String(word),
                          now?.plan?.count ?? 0, ideas.planErrors[idea] != nil ? 1 : 0, now?.sentAt != nil ? 1 : 0, now?.stepSentAt != nil ? 1 : 0,
                          checklist.items.count, ideas.factory(factory)?.usage.requests ?? 0)
                }
                ideas.flush()
            }
        }
        if let text = env["ATFM_DEBUG_IDEAS_ASK"], let directory = env["ATFM_DEBUG_TICKER_DIR"] {      // pictures of a question, drawn off screen
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated {
                    guard let button = item.button else { return }
                    let folder = URL(fileURLWithPath: directory, isDirectory: true)
                    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    for (index, line) in text.components(separatedBy: "|").enumerated() {
                        StatusTicker.writeAskFrames(button: button, text: line, to: folder.appendingPathComponent("ask-\(index).png"))
                    }
                }
            }
        }
        // Screenshot runs on scratch data keep the menu bar still unless the ticker itself is being looked at.
        if env["ATFM_DEBUG_DATA_DIR"] == nil || env["ATFM_DEBUG_SCHOOL_RUN"] == "1" { school.start() }
        classMute.notify = { [weak self] message in
            self?.screenTools.hud.show(.message(message, symbol: "speaker.slash.fill"), duration: 3.5)
        }
        if env["ATFM_DEBUG_SCHOOL_RUN"] == "1" || env["ATFM_DEBUG_CLASSMUTE"] != nil {            // decisions only — never a lesson's name
            classMute.trace = { NSLog("ATFM class mute: %@", $0) }
            classMute.notify = { NSLog("ATFM class mute: told the user \"%@\"", $0) }
        }
        classMute.follow(school)
        classMute.start()
        if env["ATFM_DEBUG_NOTCH_PROGRESS"] != nil {                                              // numbers only — never a lesson's name
            notchProgress.trace = { NSLog("ATFM notch progress: %@", $0) }
        }
        notchProgress.start()
        if let debug = env["ATFM_DEBUG_NOTCH_TITLE"] {             // "on" / "off", "next<seconds>" (the made-up track changes after that long; "latecover": its cover comes 1.2 s after it), "preview<seconds>"; counts only in the log — never a title
            notchTitle.trace = { NSLog("ATFM notch title: %@", $0) }
            notchTitle.start(armedAfter: 0.5)
            for word in debug.split(separator: ",").map(String.init) {
                if word.hasPrefix("next"), let after = Double(word.dropFirst(4)) {
                    let late = debug.contains("latecover")
                    DispatchQueue.main.asyncAfter(deadline: .now() + after) { MainActor.assumeIsolated { self.nowPlaying.debugNextSampleTrack(coverAfter: late ? 1.2 : 0.3) } }
                }
                if word.hasPrefix("preview"), let after = Double(word.dropFirst(7)) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + after) { MainActor.assumeIsolated { notchTitle.preview() } }
                }
            }
            if let path = env["ATFM_DEBUG_NOTCH_TITLE_STILL"] {   // the strip beside the real notch, captured ATFM_DEBUG_NOTCH_TITLE_AT seconds in (4 unless given)
                let wait = Double(env["ATFM_DEBUG_NOTCH_TITLE_AT"] ?? "") ?? 4
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) { MainActor.assumeIsolated { notchTitle.debugCapture(to: path) } }
            }
        } else {
            notchTitle.start()
        }
        if let path = env["ATFM_DEBUG_NOTCH_PROGRESS_STILL"] {      // the line around the real notch, captured ATFM_DEBUG_NOTCH_PROGRESS_AT seconds in (2 unless given); "preview" in ATFM_DEBUG_NOTCH_PROGRESS runs the preview first
            let wait = Double(env["ATFM_DEBUG_NOTCH_PROGRESS_AT"] ?? "") ?? 2
            if env["ATFM_DEBUG_NOTCH_PROGRESS"]?.contains("preview") == true {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { MainActor.assumeIsolated { notchProgress.preview() } }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { MainActor.assumeIsolated { notchProgress.debugCapture(to: path) } }
        }
        if let text = env["ATFM_DEBUG_TICKER_DEMO"] {       // run the star → text swap once; ATFM_DEBUG_TICKER_DIR keeps pictures of it
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated {
                    statusTicker.debugDemo(text, icon: TickerIcon(rawValue: env["ATFM_DEBUG_TICKER_ICON"] ?? ""), directory: env["ATFM_DEBUG_TICKER_DIR"])
                }
            }
        }
        mark("bubble + HUD wiring")
        screenTools.hotkeys.handlers = [
            .captureText: { [weak self] in self?.screenTools.captureText() },
            .pickColor: { [weak self] in self?.screenTools.pickColor() },
            .chatPrivacy: { [weak self] in self?.chatPrivacy.toggle() },
            .autoClick: { [weak self] in self?.autoClicker.toggle() },
            .assistantHelp: { [weak self] in self?.assistant?.callForHelp() },
            .assistantWatch: { [weak self] in self?.assistant?.toggleWatching() },
            .palette: { [weak self] in self?.palettePanel?.toggle() },
            .fileTag: { [weak self] in self?.tagFinderSelection() },
        ]
        // The always-on watcher is put away: its shortcut is not taken either.
        let followArchive = { [weak self] in
            guard let self else { return }
            self.screenTools.hotkeys.disabled = self.assistant?.watchArchived == true ? [.assistantWatch] : []
        }
        followArchive()
        assistant.archiveChanged = followArchive
        audioEditor.notify = { [weak self] title, message in
            self?.screenTools.hud.show(.message("\(title) · \(message)", symbol: "waveform"), duration: 2.5)
        }
        if let path = env["ATFM_DEBUG_AUDIO_FILE"] {      // load a file (and optional "start,end,speed") for snapshots
            audioEditor.load(URL(fileURLWithPath: path))
            if let spec = env["ATFM_DEBUG_AUDIO_EDIT"] {
                let parts = spec.split(separator: ",").compactMap { Double($0) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                    MainActor.assumeIsolated {
                        if parts.count > 1 { self.audioEditor.setTrimStart(parts[0]); self.audioEditor.setTrimEnd(parts[1]) }
                        if parts.count > 2 { self.audioEditor.settings.speed = parts[2] }
                        if parts.count > 3 { self.audioEditor.settings.fadeOut = parts[3] }
                        self.audioEditor.seek(to: parts.first ?? 0)
                        if env["ATFM_DEBUG_AUDIO_PLAY"] == "muted" {
                            self.audioEditor.debugPlayMuted(seconds: 2) { NSLog("ATFM audio: %@", $0) }
                        }
                    }
                }
            }
        }
        assistant.notify = { [weak self] text, symbol in
            self?.screenTools.hud.show(.message(text, symbol: symbol), duration: 2.2)
        }
        assistant.addToChecklist = { [weak checklist] text, someday in checklist?.add(text, someday: someday) }
        runAssistantDebug(assistant, card: assistantCard, bar: liveBar)
        assistant.start()
        liveBar.start()
        runPhoneDebug(phone, toasts: phoneToasts)
        phone.resume()
        cctv.notify = { [weak self] title, message in
            self?.screenTools.hud.show(.message("\(title) · \(message)", symbol: "web.camera"), duration: 2.5)
        }
        autoClicker.notify = { [weak self] title, message in
            self?.screenTools.hud.show(.message("\(title) · \(message)", symbol: "cursorarrow.click.2"), duration: 2)
        }
        if env["ATFM_DEBUG_AUTOCLICK_DRYRUN"] == "1" {    // screenshots: the loop runs, nothing is posted
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { MainActor.assumeIsolated { self.autoClicker.startDryRun() } }
        }
        chatPrivacy.onToggled = { [weak self] on in
            self?.screenTools.hud.show(.message(on ? "채팅 프라이버시 켬" : "채팅 프라이버시 끔", symbol: on ? "eye.slash.fill" : "eye"), duration: 1.4)
        }
        chatPrivacy.start()
        screenTools.hotkeys.focusForRecording = { [weak bubble] in bubble?.panel.makeKey() }
        screenTools.hotkeys.registerAll()
        mark("hotkeys")
        bridge.start()
        autoScroller.bridge = bridge
        chatPrivacy.bridge = bridge
        AppleScriptRunner.bridge = bridge
        autoScroller.start()
        mark("bridge + autoscroll + privacy (launch done)")
        if let record = env["ATFM_DEBUG_HOTKEY_RECORD"], let action = ToolHotkeys.Action(rawValue: record) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                MainActor.assumeIsolated { self.screenTools.hotkeys.beginRecording(action) }
            }
        }
        vm.onRequestKeyboardReturn = { [weak bubble] in bubble?.returnKeyboardFocus() }
        appState.resizeBubble = { [weak bubble] delta in bubble?.applyResize(delta) }
        appState.resetBubbleSize = { [weak bubble] in bubble?.resetSize() }
        if let spec = env["ATFM_DEBUG_RESIZE"] {
            // e.g. "left:-40,bottom:120" applied after the bubble appears
            var delta = BubbleResizeDelta()
            for part in spec.split(separator: ",") {
                let kv = part.split(separator: ":")
                guard kv.count == 2, let value = Double(kv[1]) else { continue }
                switch kv[0] {
                case "left": delta.left = value
                case "right": delta.right = value
                case "bottom": delta.bottom = value
                default: break
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                MainActor.assumeIsolated { bubble.applyResize(delta) }
            }
        }
        appState.applyAppearance = { [weak self] _ in self?.applyLook() }
        ThemeManager.shared.onChange = { [weak self] _ in self?.applyLook() }
        self.bubble = bubble
        setUpPalette()
        applyLook()
        NSLog("ATFM: appearance mode %@, theme %@ (bundle %@)", appState.appearanceMode.rawValue,
              ThemeManager.shared.current.rawValue, Bundle.main.bundleIdentifier ?? "nil")

        if let tabName = env["ATFM_TAB"], let initial = AppTab(rawValue: tabName) {
            appState.select(initial)
        }
        // Debug hooks (dev only): start keep-awake / send a chat prompt right after launch.
        if env["ATFM_DEBUG_AWAKE"] == "1" { keepAwake.setActive(true) }
        if let spec = env["ATFM_DEBUG_DICT"] {   // "english|apple", "korean|사과", "periodic|26"
            let parts = spec.split(separator: "|", maxSplits: 1).map(String.init)
            if let section = DictionaryHub.Section(rawValue: parts.first ?? "") { dictionary.section = section }
            if parts.count > 1 {
                if dictionary.section == .periodic {
                    dictionary.elementQuery = parts[1]
                    dictionary.selectElement(PeriodicTable.search(parts[1]).first)
                } else {
                    dictionary.query = parts[1]
                    dictionary.lookup()
                }
            }
        }
        if let path = env["ATFM_DEBUG_NOTCH_PREVIEW"] {   // run the silent four-second preview around the notch; log frames, capture the live view at 1.5 s
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {       // after the launch work has died down
                MainActor.assumeIsolated {
                    self.miniPlayer?.notch.preview()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        MainActor.assumeIsolated { self.miniPlayer?.notch.debugCapture(to: path) }
                    }
                }
            }
        }
        if let after = env["ATFM_DEBUG_COVER_SWAP"].flatMap(Double.init) {   // the made-up track gets another cover after this many seconds: "적응" follows it (a second capture one second later)
            DispatchQueue.main.asyncAfter(deadline: .now() + after) {
                MainActor.assumeIsolated {
                    self.nowPlaying.debugSwapSampleCover()
                    guard let path = env["ATFM_DEBUG_NOTCH_PREVIEW"] else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                        MainActor.assumeIsolated { self.miniPlayer?.notch.debugCapture(to: path.replacingOccurrences(of: ".png", with: "-swap.png")) }
                    }
                }
            }
        }
        if let path = env["ATFM_DEBUG_NOTCH_STILL"] {   // the overlay standing still at one moment of the silent demo, as the window server shows it
            let moment = Double(env["ATFM_DEBUG_NOTCH_STILL_AT"] ?? "") ?? 1.6
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                MainActor.assumeIsolated {
                    self.miniPlayer?.notch.debugStill(at: moment)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                        MainActor.assumeIsolated { self.miniPlayer?.notch.debugCapture(to: path) }
                    }
                }
            }
        }
        if env["ATFM_DEBUG_AUDIO_TAP"] == "1" {   // start the visualizer tap right away and log levels for a few seconds
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                MainActor.assumeIsolated {
                    self.miniPlayer?.audio.start()
                    for second in 1...6 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + Double(second)) {
                            MainActor.assumeIsolated {
                                guard let audio = self.miniPlayer?.audio else { return }
                                audio.debugNote("t+\(second)s")
                                if second == 6 { audio.stop() }
                            }
                        }
                    }
                }
            }
        }
        if env["ATFM_DEBUG_EXTCAL"] == "1" { externalCalendar.isEnabled = true }
        if env["ATFM_DEBUG_TABS_LOG"] == "1" {   // which YouTube tab the playlist analyzer would pick → Application Support/ATFM/tabs.txt (no titles)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                MainActor.assumeIsolated {
                    AppleScriptRunner.browserTabs { tabs, error in
                        var text = "error: \(error ?? "none")\ntabs: \(tabs.count)\n"
                        for tab in tabs { text += "\(PlaylistAnalyzer.videoID(from: tab.url) ?? "-")\t\(URL(string: tab.url)?.host ?? "?")\n" }
                        let title = self.nowPlaying.track?.title ?? "(no track)"
                        text += "match: \(PlaylistAnalyzer.matchVideo(tabs: tabs, trackTitle: title) ?? "nil")\n"
                        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("ATFM/tabs.txt")
                        try? text.write(to: url, atomically: true, encoding: .utf8)
                    }
                }
            }
        }
        if env["ATFM_DEBUG_PLAYLIST_SAMPLE"] == "1" {   // with ATFM_DEBUG_NOWPLAYING_SAMPLE=1: fake analysed playlist, box open
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                MainActor.assumeIsolated {
                    self.miniPlayer?.playlist.debugInjectSample()
                    self.miniPlayer?.setPlaylistExpanded(true)
                }
            }
        }
        if let q = env["ATFM_DEBUG_DATES_SEARCH"] { UserDefaults.standard.set(q, forKey: "debugDatesSearch") } else { UserDefaults.standard.removeObject(forKey: "debugDatesSearch") }
        if let day = env["ATFM_DEBUG_DATES_SELECT"] {   // "2026-09-25": select a day in the 날짜 tab
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
            if let date = f.date(from: day) { dates.selectedDay = Calendar.current.startOfDay(for: date); dates.visibleMonth = dates.selectedDay }
        }
        if let expr = env["ATFM_DEBUG_CALC"] { calculator.input = expr }
        if let text = env["ATFM_DEBUG_TRANSLATE"] {
            translator.sourceText = text
            if env["ATFM_DEBUG_TRANSLATE_RUN"] == "1" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { MainActor.assumeIsolated { self.translator.translate() } }
            }
        }
        if let mode = env["ATFM_DEBUG_TIMER"] {     // "stopwatch" or "timer": start a sample run for snapshots
            UserDefaults.standard.set(mode, forKey: "timersSection")
            if mode == "stopwatch" {
                timers.stopwatchToggle()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { MainActor.assumeIsolated { self.timers.stopwatchLap() } }
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.4) { MainActor.assumeIsolated { self.timers.stopwatchLap() } }
            } else {
                timers.setDuration(25 * 60)
                timers.startTimer()
            }
        }
        if env["ATFM_DEBUG_PRIVACY_SAMPLE"] == "1" {   // fake messenger window + overlay (development / screenshots)
            chatPrivacy.debugAllowSelf = true
            chatPrivacy.update(PrivacySampleWindow.target())
            if !chatPrivacy.targets.contains(where: { $0.id == "debug:self" }) {
                // update() only replaces; register the sample target directly
                chatPrivacy.addDebugTarget(PrivacySampleWindow.target())
            }
            chatPrivacy.debugLog = { NSLog("ATFM privacy: %@", $0) }
            let originX = Double(env["ATFM_DEBUG_PRIVACY_X"] ?? "") ?? 120
            let originY = Double(env["ATFM_DEBUG_PRIVACY_Y"] ?? "") ?? 120
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                MainActor.assumeIsolated {
                    self.privacySampleWindow = PrivacySampleWindow.show(at: NSPoint(x: originX, y: originY))
                    self.chatPrivacy.setEnabled(true, announce: false)
                    if let path = env["ATFM_SNAPSHOT_PRIVACY"] {
                        let delay = Double(env["ATFM_SNAPSHOT_DELAY"] ?? "") ?? 3
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                            MainActor.assumeIsolated { self.snapshotPrivacySample(to: path) }
                        }
                    }
                }
            }
        }
        if env["ATFM_DEBUG_CLEANUP_SCAN"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { MainActor.assumeIsolated { self.cleaner?.scan() } }
        }
        if let prompt = env["ATFM_DEBUG_GEMINI_PROMPT"], !prompt.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                MainActor.assumeIsolated {
                    gemini.draft = prompt
                    gemini.send()
                }
            }
        }
        if let files = env["ATFM_DEBUG_CONVERT_FILES"], !files.isEmpty {
            converter.add(urls: files.split(separator: ":").map { URL(fileURLWithPath: String($0)) })
            if env["ATFM_DEBUG_CONVERT_RUN"] == "1" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    MainActor.assumeIsolated { self.converter.run() }
                }
            }
        }
        if env["ATFM_DEBUG_LYRICS"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                MainActor.assumeIsolated { self.miniPlayer?.setLyricsExpanded(true) }
            }
        }
        if let spec = env["ATFM_DEBUG_MINI_AWAY"] {   // "10,22": the mini player leaves every display 10 s after launch and is back at 22 s
            let times = spec.split(separator: ",").compactMap { Double($0) }
            for (index, time) in times.prefix(2).enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + time) {
                    MainActor.assumeIsolated { self.miniPlayer?.debugSetAway(index == 0) }
                }
            }
        }
        if let miniPath = env["ATFM_SNAPSHOT_MINI"] {
            let delay = Double(env["ATFM_SNAPSHOT_DELAY"] ?? "") ?? 2.0
            DispatchQueue.main.asyncAfter(deadline: .now() + delay + 0.5) {
                MainActor.assumeIsolated { self.miniPlayer?.writeSnapshot(to: miniPath) }
            }
        }
        if env["ATFM_AUTO_SHOW"] == "1" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                MainActor.assumeIsolated { self.bubble?.show() }
            }
        }
        // ATFM_DEBUG_GLASS_TEST=<png>: samples of the glass over a made-up backdrop, pictured without the rest of the screen.
        if let path = env["ATFM_DEBUG_GLASS_TEST"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                MainActor.assumeIsolated { GlassTest.run(to: path) { NSApp.terminate(nil) } }
            }
        }
        // Debug helper: ATFM_DEBUG_TOOLS=ocr-bubble|hud-text|hud-color|overlay exercises 빠른 툴 without a mouse;
        // ATFM_SNAPSHOT_HUD=/path/out.png captures the HUD / overlay window.
        if let mode = env["ATFM_DEBUG_TOOLS"] {
            let delay = (Double(env["ATFM_SNAPSHOT_DELAY"] ?? "") ?? 2.0) + 0.5
            screenTools.hud.snapshotPath = env["ATFM_SNAPSHOT_HUD"]
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                MainActor.assumeIsolated {
                    switch mode {
                    case "ocr-bubble":
                        if let frame = self.bubble?.panel.frame {
                            self.screenTools.debugRecognize(rect: frame.insetBy(dx: 6, dy: 6))
                        }
                    case "hud-text":
                        self.screenTools.hud.show(.text("안녕하세요, 화면에서 읽은 텍스트예요.\n두 번째 줄도 이렇게 보여요."), duration: 3)
                    case "hud-color":
                        self.screenTools.hud.show(.color(NSColor(srgbRed: 0.23, green: 0.48, blue: 0.84, alpha: 1), hex: "#3A7BD5"), duration: 3)
                    case "overlay":
                        let screen = NSScreen.main?.frame ?? .zero
                        let fake = CGRect(x: screen.midX - 220, y: screen.midY - 90, width: 440, height: 180)
                        self.screenTools.debugOverlay(fakeRect: fake, snapshotTo: env["ATFM_SNAPSHOT_HUD"])
                    default:
                        break
                    }
                }
            }
        }
        // Debug helper: ATFM_SNAPSHOT=/path/out.png writes a PNG of the bubble (own-window capture).
        if let snapshotPath = env["ATFM_SNAPSHOT"] {
            let delay = Double(env["ATFM_SNAPSHOT_DELAY"] ?? "") ?? 2.0
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                MainActor.assumeIsolated { self.bubble?.writeSnapshot(to: snapshotPath) }
            }
        }
        // ATFM_SNAPSHOT_GLASS (the bubble) / ATFM_SNAPSHOT_GLASS_ALL (every window on a display), with ATFM_DEBUG_GLASS=1:
        // the real glass, over a made-up backdrop.
        if let path = env["ATFM_SNAPSHOT_GLASS"] {
            let delay = Double(env["ATFM_SNAPSHOT_DELAY"] ?? "") ?? 2.0
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                MainActor.assumeIsolated { self.bubble?.writeGlassPicture(to: path) }
            }
        }
        if let folder = env["ATFM_SNAPSHOT_GLASS_ALL"] {
            let delay = Double(env["ATFM_SNAPSHOT_DELAY"] ?? "") ?? 2.0
            DispatchQueue.main.asyncAfter(deadline: .now() + delay + 1.0) {         // after a HUD from ATFM_DEBUG_TOOLS has faded in
                MainActor.assumeIsolated { GlassTest.pictureAll(to: folder) { NSLog("ATFM glass test: all done") } }
            }
        }
    }

    /// Countdown next to the menu bar icon while a timer runs.
    private func observeMenuBarText() {
        withObservationTracking {
            _ = timers.menuBarText
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.applyMenuBarText()
                self?.observeMenuBarText()
            }
        }
        applyMenuBarText()
    }

    private func applyMenuBarText() {
        guard let statusItem, let button = statusItem.button else { return }
        if timers.menuBarText != nil { statusTicker?.cancel() }     // the timer read-out takes the menu bar over
        if let text = timers.menuBarText {
            button.attributedTitle = NSAttributedString(string: " " + text, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                .baselineOffset: 0,
            ])
            button.imagePosition = .imageLeading
            statusItem.length = NSStatusItem.variableLength
        } else {
            button.attributedTitle = NSAttributedString(string: "")
            button.imagePosition = .imageOnly
            statusItem.length = NSStatusItem.squareLength
        }
    }

    /// Appearance + theme tint for every floating surface.
    private func applyLook() {
        let theme = ThemeManager.shared.current
        let appearance = theme.forcedAppearance ?? appState.appearanceMode.nsAppearance
        bubble?.apply(appearance: appearance)
        bubble?.apply(tint: theme.tint)
        miniPlayer?.apply(appearance: appearance)
        miniPlayer?.apply(tint: theme.tint)
        screenTools.appearance = appearance
        assistantCard?.appearance = appearance
        liveBar?.appearance = appearance
        palettePanel?.appearance = appearance
        fileTagHover?.appearance = appearance
        fileTagEditor?.appearance = appearance
        phoneToasts?.appearance = appearance
    }

    func applicationWillTerminate(_ notification: Notification) {
        AssistantHands.active?.releaseAll("quit")
        ScreenMarks.shared.clear("quit")
        monitor?.stop()
        systemMonitor?.setActive(false)
        networkMonitor?.setActive(false)
        keepAwake.setActive(false)
        converter.cancel()
        downloader.cancel()
        screenTools.hotkeys.unregisterAll()
        autoScroller.stop()
        chatPrivacy.stop()
        cctv.stop()
        bridge.stop()
        audioEditor.shutdown()
        autoClicker.shutdown()
        notes?.flush()
        fileTags?.flush()
        fileTagHover?.shutdown()
        storyboards?.flush()
        soundPanel.stopAll()
        miniPlayer?.notch.shutdown()
        notchProgress?.shutdown()
        notchTitle?.shutdown()
        batteryBar?.shutdown()
        ideas?.shutdown()
        assistant?.shutdown()
        phone?.shutDown()
        dates?.flush()
        nowPlaying.stop()
    }

    /// Screen-region capture of the sample messenger window plus the glass overlay above it.
    private func snapshotPrivacySample(to path: String) {
        guard let window = privacySampleWindow, let screen = NSScreen.screens.first else { return }
        NSLog("ATFM privacy: %@", chatPrivacy.debugOverlayDescription)
        let frame = window.frame   // exactly the sample window, so nothing else on screen ends up in the capture
        let cgRect = CGRect(x: frame.minX, y: screen.frame.height - frame.maxY, width: frame.width, height: frame.height)
        // The sample window was ordered front regardless of activation, so the on-screen composite of its
        // frame is just the sample plus the glass sheet above it.
        guard let image = CGWindowListCreateImage(cgRect, .optionOnScreenOnly, kCGNullWindowID, [.bestResolution]) else {
            NSLog("ATFM privacy: snapshot capture failed")
            return
        }
        let rep = NSBitmapImageRep(cgImage: image)
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }

    private func statusItemScreenRect() -> CGRect? {
        guard let button = statusItem?.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    @objc private func statusItemClicked(_ sender: Any?) {
        let isRightClick = NSApp.currentEvent?.type == .rightMouseUp
        if let ticker = statusTicker, ticker.isAsking, !isRightClick {
            // An idea is waiting for its answer: ✓ and ✗ give it; a click on the words opens the factory it came from.
            if let button = statusItem?.button, let event = NSApp.currentEvent,
               ticker.click(at: button.convert(event.locationInWindow, from: nil)) { return }
            ticker.openedByClick()
        }
        if statusTicker?.isShowing == true {
            // Put the star back first, so the bubble hangs from the icon and not from the wide text.
            statusTicker?.cancel()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                MainActor.assumeIsolated { self?.handleStatusClick(isRightClick: isRightClick) }
            }
            return
        }
        handleStatusClick(isRightClick: isRightClick)
    }

    private func handleStatusClick(isRightClick: Bool) {
        if isRightClick {
            showContextMenu()
        } else {
            bubble?.toggle()
        }
    }

    @objc private func toggleAssistantWatching() { assistant?.toggleWatching() }
    @objc private func callAssistant() { assistant?.callForHelp() }

    /// ATFM_DEBUG_ASSISTANT, on scratch data only: "fill" (made-up notes and learning), "card:<state>" (a card in a
    /// made-up state, beyond every display; ATFM_DEBUG_ASSISTANT_CARD=<png> keeps a picture of it).
    private func runAssistantDebug(_ assistant: AssistantCenter, card: AssistantCardController, bar: LiveBarController) {
        let env = ProcessInfo.processInfo.environment
        guard AssistantCenter.scratch else { return }
        if let state = env["ATFM_DEBUG_LIVE"] {             // the live bar in one of its states, on made-up words; ATFM_DEBUG_LIVE_SHOT keeps a picture of it
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { MainActor.assumeIsolated { assistant.talk.debugShow(state) } }
            if let path = env["ATFM_DEBUG_LIVE_SHOT"] {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { MainActor.assumeIsolated { bar.debugSnapshot(to: path) } }
            }
        }
        guard let words = env["ATFM_DEBUG_ASSISTANT"] else { return }
        assistant.trace = { NSLog("ATFM assistant: %@", $0) }
        if let script = env["ATFM_DEBUG_ASSISTANT_PLAY"] { Task { await assistant.debugPlay(script) } }
        for word in words.split(separator: ",").map(String.init) {
            if word == "fill" {
                assistant.debugFill()
                assistant.talk.debugTimings()
            }
            if word == "frames", let path = env["ATFM_DEBUG_ASSISTANT_CARD"] {          // pictures of the card growing from the offer into the question
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    MainActor.assumeIsolated {
                        assistant.session?.acceptOffer()
                        for frame in 0..<12 {
                            DispatchQueue.main.asyncAfter(deadline: .now() + Double(frame) * 0.055) {
                                MainActor.assumeIsolated { card.debugSnapshot(to: path.replacingOccurrences(of: ".png", with: String(format: "-%02d.png", frame))) }
                            }
                        }
                    }
                }
            }
            if word == "hittest" {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { MainActor.assumeIsolated { card.debugHitTestOnScreen { NSLog("ATFM assistant: click test: %@", $0) } } }
            }
            if word.hasPrefix("card:") {
                assistant.debugCard(String(word.dropFirst(5)))
                if let path = env["ATFM_DEBUG_ASSISTANT_CARD"] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { MainActor.assumeIsolated { card.debugSnapshot(to: path) } }
                }
            }
        }
    }

    /// ATFM_DEBUG_PHONE, on scratch data only: made-up words for pictures ("fill", "call", "cards", "pairing", "setup",
    /// "asked", "away", "quiet", "hide", "blue", "bluelinked"; ATFM_DEBUG_PHONE_CARD=<png> keeps a picture of the cards), or with
    /// ATFM_DEBUG_PHONE_PLAY=<steps> a run against a made-up phone on this Mac (ATFM_DEBUG_PHONE_NET names its ports;
    /// ATFM_DEBUG_PHONE_BLUE names the ports that stand in for Bluetooth).
    private func runPhoneDebug(_ phone: PhoneCenter, toasts: PhoneToastController) {
        let env = ProcessInfo.processInfo.environment
        guard PhoneCenter.scratch else { return }
        if let script = env["ATFM_DEBUG_PHONE_PLAY"] {
            phone.trace = { NSLog("ATFM phone: %@", $0) }
            Task { await phone.debugPlay(script) }
        }
        guard let words = env["ATFM_DEBUG_PHONE"] else { return }
        phone.debugFill(Set(words.split(separator: ",").map(String.init)))
        if let path = env["ATFM_DEBUG_PHONE_CARD"] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { MainActor.assumeIsolated { toasts.debugSnapshot(to: path) } }
        }
    }

    @objc private func toggleFromMenu() {
        bubble?.toggle()
    }

    // MARK: - 파일 태그

    private func setUpFileTags(_ store: FileTagStore, hover: FileTagHover, editor: FileTagEditorController) {
        store.onChange = { [weak hover] in hover?.marksChanged() }
        editor.onDone = { [weak self] text, symbol in self?.screenTools.hud.show(.message(text, symbol: symbol), duration: 1.8) }
        // Finder's right-click menu (서비스): the entries are listed in Info.plist, and this is who answers them.
        fileTagServices.edit = { [weak editor] urls, focus in editor?.open(urls, focus: focus) }
        fileTagServices.star = { [weak self, weak store] urls in
            guard let store else { return }
            let on = store.toggleStar(urls)
            self?.screenTools.hud.show(.message(on ? "중요 표시 ★" : "중요 표시를 뗐어요", symbol: on ? "star.fill" : "star.slash"), duration: 1.6)
        }
        NSApp.servicesProvider = fileTagServices
        hover.refresh()
        runFileTagDebug(store, hover: hover, editor: editor)
    }

    /// The shortcut: the editor for what is chosen in Finder — or, when Finder is not in front or nothing is
    /// chosen, for the file the pointer is on.
    private func tagFinderSelection() {
        guard let fileTagEditor else { return }
        fileTagHover?.refresh()
        guard FinderLens.isTrusted else {
            screenTools.hud.show(.message("손쉬운 사용 권한이 필요해요 · 파일 태그 탭에서 켤 수 있어요", symbol: "lock.shield"), duration: 2.6)
            return
        }
        let mouse = NSEvent.mouseLocation
        let finderInFront = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == FinderLens.finderID
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var urls = finderInFront ? FinderLens.selection() : []
            if urls.isEmpty, let item = FinderLens.item(at: mouse) { urls = [item.url] }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if urls.isEmpty {
                        self?.screenTools.hud.show(.message("Finder에서 파일을 고른 다음 눌러 주세요", symbol: "tag"), duration: 2.2)
                    } else {
                        fileTagEditor.open(urls)
                    }
                }
            }
        }
    }

    /// ATFM_DEBUG_FILETAGS, on scratch data only: steps separated by ";" — "fill" (made-up files with made-up
    /// marks, inside the scratch folder), "card:<png>" (the card that comes up in Finder, for the fullest mark),
    /// "edit:<번호>" (the editor for that sample file; 6 has nothing yet, "edit:0,3" is two at once), "note" (the
    /// same, starting in the description), "shot:<png>", "close". The windows stay beyond every display.
    private func runFileTagDebug(_ store: FileTagStore, hover: FileTagHover, editor: FileTagEditorController) {
        guard FileTagStore.scratch, let script = ProcessInfo.processInfo.environment["ATFM_DEBUG_FILETAGS"] else { return }
        var steps = script.components(separatedBy: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var files: [URL] = []
        if steps.first == "fill" {                       // before the first picture of the tab
            files = FileTagSample.fill(store)
            steps.removeFirst()
            NSLog("ATFM file tags: filled — %d marks, %d tags, %d missing", store.marks.count, store.tags.count, store.missing.count)
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 900_000_000)
            for step in steps {
                let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
                let word = parts[0], value = parts.count > 1 ? parts[1] : ""
                switch word {
                case "card":
                    if let mark = store.marks.max(by: { $0.note.count + $0.tags.count * 10 < $1.note.count + $1.tags.count * 10 }) {
                        var colors: [String: TagColor] = [:]
                        for tag in mark.tags { colors[tag] = store.color(of: tag) }
                        hover.debugSnapshot(mark, colors: colors, to: value)
                    }
                case "edit", "note":
                    let chosen = value.split(separator: ",").compactMap { Int($0) }.filter { files.indices.contains($0) }.map { files[$0] }
                    editor.open(chosen.isEmpty ? Array(files.suffix(1)) : chosen, focus: word == "note" ? .note : .tags)
                case "shot":
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    editor.debugSnapshot(to: value)
                case "close": editor.close()
                default: NSLog("ATFM file tags: unknown step %@", step)
                }
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            NSLog("ATFM file tags: script done")
        }
    }

    // MARK: - 명령 팔레트

    @objc private func openPaletteFromMenu() {
        // After the menu has gone: it would take the keyboard back from the palette on its way out.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in MainActor.assumeIsolated { self?.palettePanel?.show() } }
    }

    private func setUpPalette() {
        let panel = PalettePanelController(palette: palette)
        palettePanel = panel
        palette.world = { [weak self] in self?.paletteWorld() ?? PaletteWorld() }
        appState.openPalette = { [weak panel] in panel?.show() }
        if CommandPalette.scratch {
            // A run on scratch data writes down what it would have done, and does none of it.
            palette.trace = { NSLog("ATFM palette: %@", $0) }
            palette.perform = { NSLog("ATFM palette: would do %@", $0.description) }
            runPaletteDebug(panel)
        } else {
            palette.perform = { [weak self] action in self?.performPalette(action) }
        }
    }

    /// What the commands are written from: read when the palette opens, nothing kept.
    private func paletteWorld() -> PaletteWorld {
        var world = PaletteWorld()
        world.timerRunning = timers.timerRunning
        world.timerPaused = timers.timerPaused
        world.timerFinished = timers.timerFinished
        world.timerDuration = timers.duration
        world.stopwatchRunning = timers.stopwatchRunning
        world.stopwatchHasTime = timers.stopwatchElapsed() > 0
        world.awake = keepAwake.isActive
        if let batteryBar, batteryBar.stats != nil { world.batteryBarOn = batteryBar.isEnabled }
        world.watching = assistant?.isWatching ?? false
        world.watchArchived = assistant?.watchArchived ?? false
        world.phoneOn = phone?.isOn ?? false
        world.phoneConnected = phone?.isConnected ?? false
        world.privacyOn = chatPrivacy.isEnabled
        world.autoClickRunning = autoClicker.isRunning
        world.autoScrollOn = autoScroller.isEnabled
        world.backlightAvailable = quickActions.keyboardBacklightAvailable
        world.hiddenFilesShown = FinderPrefs.showsHiddenFiles
        world.desktopIconsHidden = !FinderPrefs.desktopIconsVisible
        world.appearance = appState.appearanceMode
        world.theme = ThemeManager.shared.current
        world.miniPlayerOn = miniPlayer?.isEnabled ?? false
        if !CommandPalette.scratch, let volume = miniPlayer?.systemVolume, volume.isAvailable { world.muted = volume.isMuted }
        world.calcDegrees = calculator.degrees
        world.clips = viewModel?.items ?? []
        world.notes = notes?.notes ?? []
        world.todos = checklist?.items ?? []
        return world
    }

    private func performPalette(_ action: PaletteAction) {
        guard action.needsClearScreen else { return doPalette(action) }
        // Picking from the screen starts once the palette is gone and the keyboard is back where it was.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in MainActor.assumeIsolated { self?.doPalette(action) } }
    }

    /// The one place where a chosen row becomes something done.
    private func doPalette(_ action: PaletteAction) {
        func say(_ text: String, _ symbol: String) { screenTools.hud.show(.message(text, symbol: symbol), duration: 1.8) }
        func short(_ text: String) -> String { text.count > 28 ? String(text.prefix(28)) + "…" : text }
        func reveal(_ tab: AppTab) {
            appState.select(tab)
            if bubble?.isVisible != true { bubble?.show() }
        }
        func showNotes(_ section: String) {
            UserDefaults.standard.set(section, forKey: "memoSection")
            NotificationCenter.default.post(name: .atfmMemoSection, object: section)
        }
        /// A quick action tells of trouble in its own tab; the palette has to pass it on.
        func quick(_ done: String, _ symbol: String, _ work: () -> Void) {
            let before = quickActions.status
            work()
            if let status = quickActions.status, status != before, status.isError { say(status.text, "exclamationmark.triangle") } else { say(done, symbol) }
        }
        switch action {
        case .openTab(let tab):
            reveal(tab)
        case .openSection(let tab, let section):
            switch tab {
            case .timers: UserDefaults.standard.set(section, forKey: "timersSection")
            case .notes: showNotes(section)
            case .dictionary: if let wanted = DictionaryHub.Section(rawValue: section) { dictionary.section = wanted }
            default: break
            }
            reveal(tab)
        case .startTimer(let seconds):
            timers.resetTimer()
            timers.setDuration(seconds)
            timers.startTimer()
            say("\(PaletteParser.words(for: seconds)) 타이머 시작", "timer")
        case .timerStart:
            let resumed = timers.timerPaused
            if timers.timerFinished { timers.resetTimer() }
            timers.startTimer()
            say(resumed ? "타이머 계속" : "\(PaletteParser.words(for: timers.remaining())) 타이머 시작", "play.circle")
        case .timerPause:
            timers.pauseTimer()
            say("타이머 일시 정지 · \(TimerCenter.format(timers.remaining(), showFraction: false)) 남음", "pause.circle")
        case .timerReset:
            timers.resetTimer()
            say("타이머를 지웠어요", "arrow.counterclockwise.circle")
        case .timerAddMinute:
            timers.addMinute()
            say("1분 더 · \(TimerCenter.format(timers.remaining(), showFraction: false)) 남음", "plus.circle")
        case .stopwatchToggle:
            timers.stopwatchToggle()
            say(timers.stopwatchRunning ? "스톱워치 시작" : "스톱워치 멈춤 · \(TimerCenter.format(timers.stopwatchElapsed(), showFraction: false))", "stopwatch")
        case .stopwatchReset:
            timers.stopwatchReset()
            say("스톱워치를 지웠어요", "arrow.counterclockwise")
        case .keepAwake(let on):
            keepAwake.setActive(on)
            say(on ? "절전 방지 켬" : "절전 방지 끔", on ? "moon.zzz.fill" : "moon.zzz")
        case .batteryBar(let on):
            batteryBar?.setEnabled(on)
            say(on ? "메뉴 막대에 배터리를 보여 줘요" : "메뉴 막대 배터리를 숨겼어요", on ? "battery.75percent" : "eye.slash")
        case .captureText:
            screenTools.captureText()
        case .pickColor:
            screenTools.pickColor()
        case .assistantHelp:
            assistant?.callForHelp()
        case .assistantWatch(let on):
            if let assistant, assistant.isWatching != on { assistant.toggleWatching() }
        case .chatPrivacy(let on):
            chatPrivacy.setEnabled(on)
        case .autoClick(let on):
            if autoClicker.isRunning != on { autoClicker.toggle() }
        case .autoScroll(let on):
            autoScroller.setEnabled(on)
            say(on ? "자동 스크롤 켬" : "자동 스크롤 끔", "play.square.stack")
        case .lockScreen:
            let before = quickActions.status
            quickActions.lockScreen()
            if let status = quickActions.status, status != before, status.isError { say(status.text, "exclamationmark.triangle") }
        case .screenSaver:
            quickActions.startScreenSaver()
        case .sleepDisplay:
            let before = quickActions.status
            quickActions.sleepDisplay()
            if let status = quickActions.status, status != before, status.isError { say(status.text, "exclamationmark.triangle") }
        case .keyboardBacklight(let on):
            quick(on ? "키보드 백라이트 켬" : "키보드 백라이트 끔", "keyboard") { quickActions.setKeyboardBacklight(on) }
        case .hiddenFiles(let on):
            quick(on ? "숨김 파일을 보여요" : "숨김 파일을 가려요", "eye.square") { quickActions.setShowHiddenFiles(on) }
        case .desktopIcons(let hidden):
            quick(hidden ? "데스크탑 아이콘을 숨겼어요" : "데스크탑 아이콘을 보여요", "menubar.dock.rectangle") { quickActions.setDesktopIconsHidden(hidden) }
        case .ejectAll:
            quickActions.ejectAll()
            if let status = quickActions.status { say(status.text, status.isError ? "exclamationmark.triangle" : "eject") }
        case .appearance(let mode):
            appState.setAppearance(mode)
            say("ATFM 모양: \(mode.title)", "circle.lefthalf.filled")
        case .theme(let theme):
            ThemeManager.shared.set(theme)
            say("테마: \(theme.title)", "paintpalette")
        case .playPause:
            nowPlaying.togglePlayPause()
        case .nextTrack:
            nowPlaying.next()
        case .previousTrack:
            nowPlaying.previous()
        case .miniPlayer(let on):
            miniPlayer?.setEnabled(on)
            say(on ? "미니 플레이어 켬" : "미니 플레이어 끔", "music.note.list")
        case .mute(let on):
            miniPlayer?.systemVolume.setMuted(on)
            say(on ? "음소거" : "음소거를 풀었어요", on ? "speaker.slash.fill" : "speaker.wave.2.fill")
        case .speedTest:
            reveal(.network)
            speedTester.run()
        case .phoneLink(let on):
            phone?.setOn(on)
            say(on ? "폰 연결을 켰어요" : "폰 연결을 껐어요", "smartphone")
        case .phoneRing:
            if let phone, let device = phone.phone, device.isLinked {
                phone.ring(device.id)
                say("\(device.name)을 울리고 있어요", "bell.and.waves.left.and.right")
            } else {
                say("연결된 폰이 없어요", "iphone.slash")
            }
        case .tagFiles:
            tagFinderSelection()
        case .newNote(let text):
            guard let notes else { return }
            if text.isEmpty {
                _ = notes.addNote()
                showNotes("notes")
                reveal(.notes)
            } else {
                // Jotted down without leaving what is open in the tab.
                let open = notes.selectedID
                _ = notes.addNote()
                notes.update(text: text)
                if let open, notes.notes.contains(where: { $0.id == open }) { notes.select(open) }
                say("메모로 저장: \(short(text))", "note.text.badge.plus")
            }
        case .addTodo(let text, let someday):
            checklist?.add(text, someday: someday)
            say((someday ? "언젠가 할 일에 추가: " : "체크리스트에 추가: ") + short(text), "checklist")
        case .toggleTodo(let id):
            guard let checklist, let item = checklist.items.first(where: { $0.id == id }) else { return }
            checklist.toggle(id)
            say((item.isDone ? "다시 할 일로: " : "끝냄: ") + short(item.text), item.isDone ? "circle" : "checkmark.circle.fill")
        case .openNote(let id):
            notes?.select(id)
            showNotes("notes")
            reveal(.notes)
        case .copyClip(let id):
            guard let viewModel, let item = viewModel.items.first(where: { $0.id == id }) else { return }
            viewModel.copyToPasteboard(item)
            say("복사했어요 · ⌘V로 붙여 넣기", "doc.on.clipboard")
        case .copyText(let text):
            gemini?.copyToPasteboard?(text)
            say("\(short(text)) 복사했어요", "equal.circle")
        case .tell(let text):
            let added = assistant?.memory.tell(text) ?? []
            say(added.isEmpty ? "이미 적혀 있어요" : added[0].day == nil ? "기억했어요 · 늘 알아 둘 것" : "기억했어요 · 그날의 일", "person.text.rectangle")
        case .lookUp(let text):
            dictionary.section = DictionaryHub.isLatin(text) ? .english : .korean
            dictionary.query = text
            dictionary.lookup()
            reveal(.dictionary)
        case .translate(let text):
            translator.sourceText = text
            reveal(.translate)
            // Once the tab is there to carry the request out.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                MainActor.assumeIsolated { if self?.translator.canTranslate == true { self?.translator.translate() } }
            }
        case .askAI(let text):
            gemini?.draft = text
            reveal(.ai)
        case .quit:
            NSApp.terminate(nil)
        }
    }

    /// ATFM_DEBUG_PALETTE, on scratch data only: steps separated by ";" — "fill" (made-up copied texts, notes and
    /// things to do), "open", "type:<글>", "down" · "up" · "tab", "run", "close", "shot:<png>" (a picture of the card,
    /// which stays beyond every display), "wait:<초>". What it finds and what it would do go to the log.
    private func runPaletteDebug(_ panel: PalettePanelController) {
        guard let script = ProcessInfo.processInfo.environment["ATFM_DEBUG_PALETTE"] else { return }
        monitor?.stop()             // nothing copied while this runs may end up among the made-up things
        let steps = script.components(separatedBy: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            for step in steps {
                guard let self else { return }
                let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
                let word = parts[0], value = parts.count > 1 ? parts[1] : ""
                switch word {
                case "fill": self.fillPaletteSample()
                case "open": panel.show()
                case "close": self.palette.close()
                case "type":
                    self.palette.query = value
                    let rows = self.palette.results.prefix(8).map { "[\($0.kind.rawValue)] \($0.title)" }.joined(separator: " | ")
                    NSLog("ATFM palette: \"%@\" → %d rows: %@", value, self.palette.results.count, rows)
                case "down": panel.handle(keyCode: 125, flags: [])
                case "up": panel.handle(keyCode: 126, flags: [])
                case "tab": panel.handle(keyCode: 48, flags: [])
                case "run":
                    NSLog("ATFM palette: enter on \"%@\"", self.palette.selected?.title ?? "(nothing)")
                    self.palette.run()
                    NSLog("ATFM palette: open after run = %d", self.palette.isOpen ? 1 : 0)
                case "shot":
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    panel.debugSnapshot(to: value)
                case "wait": try? await Task.sleep(nanoseconds: UInt64((Double(value) ?? 1) * 1_000_000_000))
                default: NSLog("ATFM palette: unknown step %@", step)
                }
                try? await Task.sleep(nanoseconds: 300_000_000)
            }
            NSLog("ATFM palette: script done")
        }
    }

    /// Made-up things to look through, written into the scratch folder's own stores.
    private func fillPaletteSample() {
        guard CommandPalette.scratch, let viewModel, let checklist, let notes else { return }
        let now = Date()
        let copied: [(String, String, TimeInterval)] = [
            ("https://example.com/atfm/release-notes", "Safari", 40),
            ("회의록 초안: 다음 주 화요일까지 발표 자료 정리", "메모", 600),
            ("let palette = CommandPalette()", "Xcode", 3_600),
            ("서울특별시 가나구 다라로 123", "지도", 7_200),
            ("회의실 예약 번호 A-2417", "Mail", 90_000),
        ]
        for (text, app, ago) in copied.reversed() {
            viewModel.ingest(CapturedClip(payload: .text(text), source: SourceApp(name: app, bundleID: nil, path: nil), date: now.addingTimeInterval(-ago)))
        }
        for text in ["발표 자료 초안 쓰기", "우유 사기", "회의 안건 정리해서 보내기"] { checklist.add(text) }
        checklist.add("기타 줄 갈기", someday: true)
        for text in ["독서 기록\n이번 달에 읽은 책 정리\n회의 때 추천받은 책도 적기", "여행 준비물\n충전기, 여권, 우산"] {
            _ = notes.addNote()
            notes.update(text: text)
        }
        NSLog("ATFM palette: filled — %d copied, %d to do, %d notes", viewModel.items.count, checklist.items.count, notes.notes.count)
    }

    private func showContextMenu() {
        guard let statusItem else { return }
        let menu = NSMenu()
        let title = bubble?.isVisible == true ? "ATFM 닫기" : "ATFM 열기"
        let open = NSMenuItem(title: title, action: #selector(toggleFromMenu), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        let find = NSMenuItem(title: "명령 팔레트  \(screenTools.hotkeys.combo(for: .palette).display)", action: #selector(openPaletteFromMenu), keyEquivalent: "")
        find.target = self
        menu.addItem(find)
        menu.addItem(.separator())
        if let assistant, assistant.hasKey {
            if !assistant.watchArchived {
                let watch = NSMenuItem(title: "상시 감시", action: #selector(toggleAssistantWatching), keyEquivalent: "")
                watch.target = self
                watch.state = assistant.isWatching ? .on : .off
                menu.addItem(watch)
            }
            let help = NSMenuItem(title: "도움 부르기", action: #selector(callAssistant), keyEquivalent: "")
            help.target = self
            menu.addItem(help)
            menu.addItem(.separator())
        }
        menu.addItem(NSMenuItem(title: "ATFM 종료", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }
}


extension AppDelegate: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}
