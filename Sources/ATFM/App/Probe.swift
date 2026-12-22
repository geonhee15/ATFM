import AppKit
import AVFoundation
import CoreAudio
import Translation

/// `ATFM --probe` prints what the system/network samplers can see on this Mac. Debug aid only.
enum Probe {
    /// ATFM_PROBE_ICONS=<file.png>: every ticker icon — at menu-bar size first, then enlarged at nine moments of its animation.
    static func probeIcons(to path: String) {
        let times: [CFTimeInterval] = [0, 0.1, 0.3, 0.5, 0.7, 0.9, 1.1, 1.3, 1.6]
        let zoom: CGFloat = 5
        let cell = TickerIcon.size * zoom + 16
        let width = Int(70 + cell * CGFloat(times.count)), height = Int(cell * CGFloat(TickerIcon.allCases.count))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return print("icons: no context") }
        context.setFillColor(CGColor(srgbRed: 0.16, green: 0.16, blue: 0.17, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let ink = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.92)
        for (row, icon) in TickerIcon.allCases.enumerated() {
            let y = CGFloat(height) - cell * CGFloat(row + 1) + 8
            context.saveGState()
            context.translateBy(x: 20, y: y + 22)
            context.scaleBy(x: 2, y: 2)                         // what a Retina menu bar shows
            icon.draw(in: context, origin: .zero, color: ink)
            context.restoreGState()
            for (column, time) in times.enumerated() {
                context.saveGState()
                context.translateBy(x: 70 + cell * CGFloat(column) + 8, y: y)
                context.scaleBy(x: zoom, y: zoom)
                icon.draw(in: context, origin: .zero, color: ink, time: time)
                context.restoreGState()
            }
        }
        guard let image = context.makeImage(), let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
        try? data.write(to: URL(fileURLWithPath: path))
        print("icons: \(TickerIcon.allCases.map(\.rawValue).joined(separator: ", ")) × \(times.count) moments → \(path)")
    }

    /// ATFM_PROBE_SCHOOL: what the menu bar would say through made-up school days, and when it would speak.
    static func probeSchool(_ mode: String) {
        let calendar = Calendar.current
        let day = calendar.date(from: DateComponents(year: 2026, month: 12, day: 2))!        // a Wednesday
        func at(_ clock: String) -> Date {
            let parts = clock.split(separator: ":").compactMap { Int($0) }
            return calendar.date(bySettingHour: parts[0], minute: parts[1], second: parts.count > 2 ? parts[2] : 0, of: day)!
        }
        func block(_ title: String, _ from: String, _ to: String? = nil, place: String? = nil) -> SchoolBlock {
            SchoolBlock(title: SchoolNames.short(title), start: at(from), end: to.map(at), place: place, source: title)
        }
        var config = SchoolDayConfig()
        if mode.contains("en") { config.language = .english }
        func describe(_ timeline: SchoolTimeline) {
            for segment in timeline.segments {
                print("    \(SchoolTimeline.clock(segment.start))–\(SchoolTimeline.clock(segment.end)) \(segment.kind)\(segment.title.isEmpty ? "" : " \(segment.title)")\(segment.isBlock ? "" : " (빈 시간)")")
            }
            for point in timeline.points { print("    \(SchoolTimeline.clock(point.start)) point \(point.title)") }
        }
        func say(_ timeline: SchoolTimeline, _ clocks: [String]) {
            for clock in clocks {
                let (phase, lines) = timeline.messages(at: at(clock))
                print("    \(clock)  [\(phase)]  \(lines.isEmpty ? "—" : lines.map { "‹\($0.icon.rawValue)› \($0.text)" }.joined(separator: "  |  "))")
            }
        }
        /// Walks the whole day the way the ticker does: next turn, pick a line, wait out the six seconds it is on screen.
        func walk(_ timeline: SchoolTimeline, _ frequency: SchoolDayConfig.Frequency, print lines: Bool) -> Int {
            var now = at("07:30"), turns = 0, lastPhase = "", turn = 0
            while let fire = timeline.nextShow(after: now, frequency: frequency) {
                let (phase, said) = timeline.messages(at: fire)
                if !said.isEmpty {
                    if phase == lastPhase { turn += 1 } else { turn = 0; lastPhase = phase }
                    turns += 1
                    let line = said[SchoolTimeline.pick(count: said.count, turn: turn)]
                    if lines { print("    \(SchoolTimeline.clock(fire))  ‹\(line.icon.rawValue)› \(line.text)") }
                }
                now = fire.addingTimeInterval(6)
            }
            return turns
        }

        print("school probe: 수업 이름 줄이기 (캘린더 이름 → 과목 → 메뉴 막대)")
        for title in ["Individuals and Societies 8 Block 2 - MS", "Science 8 Block 4 - MS", "English Language & Literature 8 Block 1 - MS",
                      "Physical & Health Education 8 Block 3 - MS", "Grade 8 Study Hall Community Time", "Korean Language Acquisition 9 Block 5 - HS",
                      "Mathematics 8 Block 6 - MS", "Design 8 Block 8 - MS", "Algebra 2", "MS Assembly", "Advisory 8 - MS", "수학", "2학년 체육 3교시", "Block Party"] {
            print("    \(title) → \(SchoolNames.course(title)) → \(SchoolNames.short(title))")
        }
        print("    교실: \(["B204", "GYM", " B310 ", "Main Campus, 45 Art Center-daero", "Middle School Library", ""].map { "\"\($0)\"→\(SchoolNames.place($0) ?? "nil")" }.joined(separator: ", "))")

        let week = SchoolBlock.sampleDay(day)
        let school = SchoolTimeline(day: day, blocks: week, config: config)
        print("school probe: 학교 캘린더에서 온 하루 (수업 \(week.count)개)")
        describe(school)
        say(school, ["07:59", "08:00", "08:20", "08:25", "08:28", "08:30", "08:31", "09:00", "09:30", "09:33", "09:35", "09:45", "09:55", "09:58",
                     "10:00", "11:06", "11:10", "11:30", "11:52", "11:57", "12:00", "13:07", "13:10", "13:27", "14:36", "14:40", "14:42", "14:45",
                     "15:10", "15:31", "15:35", "15:36", "17:00"])
        for frequency in SchoolDayConfig.Frequency.allCases {
            print("school probe: 하루 동안 \(frequency.title) = \(walk(school, frequency, print: false))번")
        }
        if mode.contains("trace") {
            print("school probe: 보통 빈도로 하루 전체")
            _ = walk(school, .normal, print: true)
        } else {
            print("school probe: 보통 빈도, 2번째 수업 끝 → 점심 → 3번째 수업 시작")
            var now = at("10:59"), lastPhase = "", turn = 0
            while let fire = school.nextShow(after: now, frequency: .normal), fire <= at("12:06") {
                let (phase, said) = school.messages(at: fire)
                if phase == lastPhase { turn += 1 } else { turn = 0; lastPhase = phase }
                if !said.isEmpty {
                    let line = said[SchoolTimeline.pick(count: said.count, turn: turn)]
                    print("    \(SchoolTimeline.clock(fire))  ‹\(line.icon.rawValue)› \(line.text)")
                }
                now = fire.addingTimeInterval(6)
            }
        }

        print("school probe: 캘린더에 일정이 없는 날")
        let plain = SchoolTimeline(day: day, blocks: [], config: config)
        describe(plain)
        say(plain, ["08:00", "10:00", "14:40", "15:30", "15:35", "16:00"])
        print("    하루 동안 보통 = \(walk(plain, .normal, print: false))번")

        print("school probe: 방과 후 일정만 있는 날 (동아리 16:00–17:00, 학원 17:30 시작)")
        let late = SchoolTimeline(day: day, blocks: [block("동아리", "16:00", "17:00"), block("학원", "17:30")], config: config)
        describe(late)
        say(late, ["15:20", "15:35", "15:50", "15:58", "16:00", "16:30", "16:57", "17:00", "17:10", "17:22", "17:30", "17:40"])

        print("school probe: 겹치는 일정 · 같은 수업이 두 곳에서 · 점심 칸 · 긴 이름 · 공강")
        let mixed = SchoolTimeline(day: day, blocks: [
            block("AP Computer Science A", "08:00", "09:20"), block("ap computer science a", "08:00", "09:20"),
            block("Advisory", "08:30", "08:45"),
            block("Chemistry", "09:25", "10:45"), block("Lunch", "10:50", "11:30"),
            block("English", "11:30", "12:50"), block("Orchestra", "14:15", "15:35"),
        ], config: config)
        describe(mixed)
        say(mixed, ["08:10", "08:30", "08:44", "08:50", "09:17", "09:22", "10:41", "10:50", "11:10", "11:26", "12:46", "12:50", "13:30", "14:11", "15:31"])

        print("school probe: 쉬는 날 → 구간 \(SchoolTimeline(day: day, blocks: week, config: config, isSchoolDay: false).segments.count)개, 다음 알림 \(String(describing: SchoolTimeline(day: day, blocks: week, config: config, isSchoolDay: false).nextShow(after: at("09:00"), frequency: .normal)))")
        print("school probe: 쉬는 날 낱말 — \(["겨울방학", "No School - PD Day", "Winter Break", "개교기념일 휴업", "Breakfast meeting", "Holiday Concert", "수학 시험"].map { "\($0)=\(SchoolTimeline.meansDayOff($0))" }.joined(separator: ", "))")
        print("school probe: 시각 읽기 — \(["840", "0840", "8:40", "15.35", "8", "25:00", "abc"].map { "\($0)→\(SchoolClock.parse($0).map(SchoolClock.text) ?? "nil")" }.joined(separator: ", "))")
    }

    /// ATFM_PROBE_CONVERT=<dir> converts test.png / test.mp4 / test.wav found in <dir> through every engine path.
    static func probeConversions(in dir: URL) {
        let ffmpeg = FFmpegConverter.locate()
        print("convert engine: \(ffmpeg?.versionString ?? "builtin") writable images: \(OutputFormat.image.map(\.id))")
        let png = dir.appendingPathComponent("test.png")
        for format in OutputFormat.image where format.id != "png" {
            let out = dir.appendingPathComponent("out-image.\(format.ext)")
            do {
                try ImageConverter.convert(input: png, output: out, format: format, quality: 0.8, maxPixelSize: 256)
                let size = (try? FileManager.default.attributesOfItem(atPath: out.path)[.size] as? Int) ?? 0
                print("  image → \(format.id): ok \(size) bytes")
            } catch { print("  image → \(format.id): FAIL \(error.localizedDescription)") }
        }
        guard let ffmpeg else { print("  (no ffmpeg; skipping video/audio)"); return }
        let jobs: [(String, String)] = [("test.mp4", "mp4-hevc"), ("test.mp4", "gif-anim"), ("test.mp4", "mp3"), ("test.mp4", "webm-vp9"),
                                        ("test.wav", "mp3"), ("test.wav", "flac"), ("test.wav", "m4a"), ("test.wav", "ogg-opus")]
        let options = FFmpegConverter.VideoOptions(resolution: .p480, quality: .medium, audioBitrate: 192)
        for (file, formatID) in jobs {
            guard let format = (OutputFormat.videoFFmpeg + OutputFormat.audioFFmpeg).first(where: { $0.id == formatID }) else { continue }
            let input = dir.appendingPathComponent(file)
            let out = dir.appendingPathComponent("out-\(file.replacingOccurrences(of: ".", with: "-")).\(format.ext)")
            let args = ffmpeg.arguments(input: input, output: out, format: format, video: options, audioBitrate: 192)
            let semaphore = DispatchSemaphore(value: 0)
            var result = "ok"
            var lastProgress = 0.0
            let job = FFmpegConverter.Job()
            Task.detached {
                do {
                    try await ffmpeg.run(arguments: args, duration: ffmpeg.duration(of: input), job: job) { p in lastProgress = max(lastProgress, p) }
                } catch { result = "FAIL \(error.localizedDescription)" }
                semaphore.signal()
            }
            _ = semaphore.wait(timeout: .now() + 120)
            let size = (try? FileManager.default.attributesOfItem(atPath: out.path)[.size] as? Int) ?? 0
            print("  \(file) → \(formatID): \(result) \(size) bytes (progress seen \(Int(lastProgress * 100))%)")
        }
    }

    @MainActor
    static func run() {
        if ProcessInfo.processInfo.environment["ATFM_PROBE_IDEAS"] != nil {   // the idea factory's parts on made-up input (no request, no sound)
            MainActor.assumeIsolated { probeIdeas(); probeIdeaGrowth(); probeKeyWait() }
            return
        }
        if ProcessInfo.processInfo.environment["ATFM_PROBE_PHONE"] != nil {   // the phone link on made-up packets, and two made-up devices that find each other on this Mac's own address (nothing leaves the Mac, no phone is looked for)
            MainActor.assumeIsolated { probePhone() }
            return
        }
        if let mode = ProcessInfo.processInfo.environment["ATFM_PROBE_FILETAGS"] {   // "1" — file tags on made-up files in the scratch folder: marks that follow a rename, a move and a copy, tags, where the card goes · "finder" — whether Finder tells which file is where (counts only, no names)
            MainActor.assumeIsolated { mode == "finder" ? probeFileTagsFinder() : probeFileTags() }
            return
        }
        if ProcessInfo.processInfo.environment["ATFM_PROBE_PALETTE"] != nil {   // the command palette's finding and reading on made-up things (no window, nothing done)
            MainActor.assumeIsolated { probePalette() }
            return
        }
        if let mode = ProcessInfo.processInfo.environment["ATFM_PROBE_ASSISTANT"] {   // "1" — when the assistant looks, offers and learns, on made-up days (no screen, no request) · "eye" — one real picture, in memory only · "feed" — the live feed and the ear on made-up frames and made-up sound (nothing read from the screen, nothing played) · "stream" — the real feed for a few seconds, numbers only
            MainActor.assumeIsolated { mode == "live" ? probeAssistantLive() : mode == "hands" ? probeAssistantHands() : mode == "windows" ? probeAssistantWindows() : mode == "ghost" ? probeAssistantGhost() : mode == "ghost-window" ? ghostProbeWindow() : mode.hasPrefix("marks:") ? probeAssistantMarks(to: String(mode.dropFirst(6))) : mode == "eye" ? probeAssistantEye() : mode == "feed" ? probeAssistantFeed() : mode == "stream" ? probeAssistantStream() : probeAssistant() }
            return
        }
        if let mode = ProcessInfo.processInfo.environment["ATFM_PROBE_BATTERY"] {   // "1" · <file.png> — the battery of the menu bar on made-up levels; the file gets a sheet of both styles
            MainActor.assumeIsolated { probeBattery(mode) }
            return
        }
        if let mode = ProcessInfo.processInfo.environment["ATFM_PROBE_NOTCHTITLE"] {   // "1" · <file.png> — the song title beside the notch: which changes are announced, how wide the strip gets; the file gets a sheet of the strip with made-up songs
            MainActor.assumeIsolated { probeNotchTitle(mode) }
            return
        }
        if let mode = ProcessInfo.processInfo.environment["ATFM_PROBE_NOTCHPROGRESS"] {   // "1" · <file.png> — the line around the notch: which thing gets it, how much is left, how often it moves; the file gets a sheet of the line at several moments
            MainActor.assumeIsolated { probeNotchProgress(mode) }
            return
        }
        if let mode = ProcessInfo.processInfo.environment["ATFM_PROBE_CLASSMUTE"] {   // "1" — the rules walked through made-up school days on an output in memory · "device" — what this Mac's output reports (nothing audible changes)
            MainActor.assumeIsolated { probeClassMute(mode) }
            return
        }
        if let mode = ProcessInfo.processInfo.environment["ATFM_PROBE_COVER"] {   // "1" · <file.png> — the visualizer's "적응" colour taken from made-up album covers
            MainActor.assumeIsolated { probeCover(mode) }
            return
        }
        if let mode = ProcessInfo.processInfo.environment["ATFM_PROBE_NOTCH"] {   // "1" · <file.png> — where the notch is, and the visualizer drawn around a made-up one
            MainActor.assumeIsolated { probeNotch(mode) }
            return
        }
        if let mode = ProcessInfo.processInfo.environment["ATFM_PROBE_FILTER"] {   // "1" · "stress" — the sound filter's effects on numbers alone (nothing is played)
            probeFilter(mode)
            return
        }
        if let path = ProcessInfo.processInfo.environment["ATFM_PROBE_ICONS"] {
            probeIcons(to: path)
            return
        }
        if let mode = ProcessInfo.processInfo.environment["ATFM_PROBE_SCHOOL"] {   // "1" · "en" · "trace" (every turn of the day) — the 학교 시간 알림 engine on made-up days, nothing else
            probeSchool(mode)
            return
        }
        print("chip: \(CPUProbe.chipName), cores: \(CPUProbe.coreCount)")
        let thermal = ThermalProbe()
        print("thermal available: \(thermal.isAvailable)")
        let readings = thermal.readAll()
        for r in readings.prefix(40) { print(String(format: "  %-32@ %.1f °C", r.name as NSString, r.celsius)) }
        let summary = ThermalProbe.summarize(readings)
        print("  cpu avg: \(summary.cpu.map { String(format: "%.1f", $0) } ?? "-"), gpu avg: \(summary.gpu.map { String(format: "%.1f", $0) } ?? "-")")
        if let gpu = GPUProbe.sample() { print("gpu: device \(gpu.device)% renderer \(gpu.renderer)% tiler \(gpu.tiler)%") } else { print("gpu: unavailable") }
        if let m = MemoryProbe.sample() {
            print("memory: used \(Format.memory(m.used)) / \(Format.memory(m.total)) app \(Format.memory(m.appMemory)) wired \(Format.memory(m.wired)) compressed \(Format.memory(m.compressed)) swap \(Format.memory(m.swapUsed)) pressure \(m.pressureLevel)")
        }
        if let b = BatteryProbe.sample() {
            print("battery: \(b.percent)% \(b.statusText) temp \(b.temperatureC ?? -1) cycles \(b.cycleCount ?? -1) health \(b.healthPercent ?? -1)")
        } else { print("battery: none") }

        print("step: resolver"); fflush(stdout)
        let resolver = ProcessIdentityResolver()
        print("step: sampler"); fflush(stdout)
        let sampler = ProcessSampler(resolver: resolver)
        print("step: ticks"); fflush(stdout)
        let ticks0 = CPUProbe.perCoreTicks()
        print("step: pids \(ProcessIdentityResolver.allPIDs().count)"); fflush(stdout)
        print("step: identity self = \(resolver.identity(for: getpid()).name)"); fflush(stdout)
        print("step: sample1"); fflush(stdout)
        _ = sampler.sample()
        print("step: sleep"); fflush(stdout)
        Thread.sleep(forTimeInterval: 1.5)
        let usage = CPUProbe.usage(from: ticks0, to: CPUProbe.perCoreTicks())
        print("cpu total: \(String(format: "%.1f", usage.reduce(0, +) / Double(max(1, usage.count))))% per-core: \(usage.map { Int($0) })")
        let apps = sampler.sample().sorted { $0.cpuPercent > $1.cpuPercent }
        print("apps (\(apps.count) groups, energy data: \(sampler.hasEnergyData)):")
        for a in apps.prefix(8) {
            print(String(format: "  %-28@ cpu %5.1f%%  mem %10@  energy %8@  procs %d  app=%@", a.name as NSString, a.cpuPercent, Format.memory(a.memoryBytes) as NSString, Format.milliwatts(a.energyMilliwatts) as NSString, a.processCount, (a.bundlePath != nil) ? "yes" : "no"))
        }
        print("uptime: \(UptimeProbe.format(UptimeProbe.uptime))")
        if let spec = ProcessInfo.processInfo.environment["ATFM_PROBE_LYRICS"] {
            let parts = spec.components(separatedBy: "|")
            if parts.count >= 2 {
                let semaphore = DispatchSemaphore(value: 0)
                let title = parts[0], artist = parts[1]
                let duration = parts.count > 2 ? Double(parts[2]) ?? 0 : 0
                Task.detached {
                    do {
                        let candidates = try await LyricsService.candidates(title: title, artist: artist, album: "", duration: duration)
                        print("lyrics: \(candidates.count) candidates")
                        for c in candidates.prefix(6) {
                            print(String(format: "  score %5.0f  hangul=%@  %@", LyricsService.score(c, title: title, artist: artist, duration: duration), c.containsHangul ? "yes" : "no ", c.summary as NSString))
                        }
                        if let best = candidates.first {
                            for line in (best.lyrics().synced ?? []).prefix(3) { print(String(format: "  [%6.2f] %@", line.time, line.text as NSString)) }
                        }
                    } catch { print("lyrics: error \(error.localizedDescription)") }
                    semaphore.signal()
                }
                _ = semaphore.wait(timeout: .now() + 30)
            }
        }
        if ProcessInfo.processInfo.environment["ATFM_PROBE_NOWPLAYING"] == "1" {
            if let resources = NowPlayingMonitor.bridgeResources {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
                process.arguments = [resources.script.path, resources.dylib.path]
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardInput = Pipe()
                try? process.run()
                Thread.sleep(forTimeInterval: 3)
                process.terminate()
                let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                for line in text.split(separator: "\n").prefix(3) {
                    var shown = String(line)
                    if let range = shown.range(of: "\"artwork\":\"") {
                        shown = String(shown[..<range.lowerBound]) + "\"artwork\":\"…\"}"
                    }
                    print("nowplaying: \(shown.prefix(300))")
                }
                if text.isEmpty { print("nowplaying: (no output)") }
            } else {
                print("nowplaying: bridge resources missing")
            }
        }
        if let spec = ProcessInfo.processInfo.environment["ATFM_PROBE_DOWNLOAD"] {
            // ATFM_PROBE_DOWNLOAD="<url>|<dir>[|quality]" — real download through MediaDownloader, prints progress.
            let parts = spec.components(separatedBy: "|")
            if parts.count >= 2 {
                let downloader = MediaDownloader()
                print("download probe: yt-dlp=\(downloader.ytdlpPath ?? "missing")")
                downloader.url = parts[0]
                if parts.count > 2, let q = DownloadQuality(rawValue: parts[2]) { downloader.quality = q }
                UserDefaults.standard.set(parts[1], forKey: "downloadDirectory")
                let fresh = MediaDownloader()
                fresh.url = parts[0]
                fresh.quality = downloader.quality
                fresh.start()
                var lastPrinted = ""
                let deadline = Date().addingTimeInterval(180)
                while fresh.isBusy, Date() < deadline {
                    RunLoop.main.run(until: Date().addingTimeInterval(0.25))
                    let line = "  \(fresh.phase) \(Int(fresh.progress * 100))% \(fresh.sizeText) \(fresh.speed) eta \(fresh.eta) title='\(fresh.title)'"
                    if line != lastPrinted, fresh.phase == .downloading || fresh.phase == .merging { print(line); lastPrinted = line }
                }
                switch fresh.phase {
                case .done: print("download probe: done → \(fresh.lastFile?.path ?? "-") (\(fresh.duration), \(fresh.resolution))")
                case .failed(let m): print("download probe: failed: \(m)")
                default: print("download probe: still \(fresh.phase) at timeout")
                }
                UserDefaults.standard.removeObject(forKey: "downloadDirectory")
            }
        }
        if ProcessInfo.processInfo.environment["ATFM_PROBE_TRANSLATE"] == "1" {
            if #available(macOS 15.0, *) {
                let semaphore = DispatchSemaphore(value: 0)
                Task.detached {
                    let availability = LanguageAvailability()
                    let supported = await availability.supportedLanguages
                    print("translate probe: \(supported.count) supported languages: \(supported.prefix(12).map { $0.minimalIdentifier }.joined(separator: " "))…")
                    for (from, to) in [("en", "ko"), ("ko", "en"), ("ja", "ko")] {
                        let status = await availability.status(from: Locale.Language(identifier: from), to: Locale.Language(identifier: to))
                        print("translate probe: \(from)→\(to) status=\(status)")
                    }
                    if let auto = try? await availability.status(for: "The quick brown fox", to: Locale.Language(identifier: "ko")) {
                        print("translate probe: auto(en text)→ko status=\(auto)")
                    }
                    semaphore.signal()
                }
                _ = semaphore.wait(timeout: .now() + 20)
            } else {
                print("translate probe: macOS 15+ only")
            }
        }
        if let spec = ProcessInfo.processInfo.environment["ATFM_PROBE_PLAYLIST"] {   // video id or URL; "|nolyrics" to skip lyrics
            MainActor.assumeIsolated {
                let parts = spec.split(separator: "|").map(String.init)
                let videoID = PlaylistAnalyzer.videoID(from: parts[0]) ?? parts[0]
                let analyzer = PlaylistAnalyzer()
                analyzer.analyzeVideo(id: videoID)
                let deadline = Date().addingTimeInterval(120)
                while analyzer.isBusy, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.25)) }
                switch analyzer.state {
                case .ready:
                    let a = analyzer.analysis!
                    print("playlist probe: \(a.videoTitle) · \(a.channel) · \(Int(a.duration))s · source=\(a.source) · ai=\(a.usedAI) · \(a.segments.count) songs")
                    for seg in a.segments.prefix(40) { print("   \(seg.timeLabel)  \(seg.title)  —  \(seg.artist.isEmpty ? "?" : seg.artist)   [\(seg.raw)]") }
                    if !parts.contains("nolyrics"), let first = a.segments.first {
                        analyzer.ensureLyrics(for: first)
                        let until = Date().addingTimeInterval(20)
                        while analyzer.lyricsLoading.contains(first.id), Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.25)) }
                        if let found = analyzer.lyrics[first.id] {
                            print("playlist probe: lyrics for '\(first.title)': synced=\(found.isSynced) lines=\(found.synced?.count ?? 0) plain=\((found.plain ?? "").prefix(60))")
                        } else { print("playlist probe: no lyrics for '\(first.title)'") }
                    }
                case .failed(let message): print("playlist probe: FAILED \(message)")
                default: print("playlist probe: timed out in state \(analyzer.state)")
                }
            }
        }
        if let mode = ProcessInfo.processInfo.environment["ATFM_PROBE_SOUND"] {   // "list" or "route" (passes the first playing app through at 100% for 3 s)
            MainActor.assumeIsolated {
                let output = AudioProcesses.defaultOutputDevice()
                print("sound probe: output=\(output?.name ?? "?") uid=\(output?.uid ?? "?")")
                let processes = AudioProcesses.list()
                let running = Dictionary(uniqueKeysWithValues: NSWorkspace.shared.runningApplications.map { ($0.processIdentifier, $0.localizedName ?? "?") })
                for p in processes where p.isRunningOutput || p.bundleID != nil {
                    print("sound probe: pid=\(p.pid) obj=\(p.objectID) \(running[p.pid] ?? "-") [\(p.bundleID ?? "-")] playing=\(p.isRunningOutput)")
                }
                if let output {
                    var pan = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStereoPan, mScope: kAudioObjectPropertyScopeOutput, mElement: kAudioObjectPropertyElementMain)
                    var value: Float32 = -1; var size = UInt32(4)
                    let has = AudioObjectHasProperty(output.id, &pan)
                    if has { _ = AudioObjectGetPropertyData(output.id, &pan, 0, nil, &size, &value) }
                    print("sound probe: stereo pan available=\(has) value=\(value)")
                }
                let panel = SoundPanel()
                print("sound probe: channels available=\(panel.channelsAvailable) left=\(panel.left) right=\(panel.right)")
                if mode == "route", #available(macOS 14.2, *), let output, let target = processes.first(where: { $0.isRunningOutput && $0.bundleID != Bundle.main.bundleIdentifier }) {
                    do {
                        let route = try ProcessTapRoute(key: "probe", objectIDs: [target.objectID], outputUID: output.uid, gain: 1.0)
                        print("sound probe: route created for pid \(target.pid) tap=\(route.tapID) aggregate=\(route.aggregateID); passing audio through for 3 s…")
                        RunLoop.main.run(until: Date().addingTimeInterval(3))
                        route.stop()
                        print("sound probe: route stopped")
                    } catch { print("sound probe: route FAILED \(error.localizedDescription)") }
                }
            }
        }
        if let days = ProcessInfo.processInfo.environment["ATFM_PROBE_HOLIDAYS"] {   // "2026-09-24,2026-09-26"
            MainActor.assumeIsolated {
                let dir = ProcessInfo.processInfo.environment["ATFM_DEBUG_DATA_DIR"].map { URL(fileURLWithPath: $0) }
                    ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("ATFM")
                let store = HolidayStore(directory: dir)
                let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX")
                print("holiday probe: kr loaded=\(store.loaded["kr"]?.count ?? -1)")
                for day in days.split(separator: ",").map(String.init) {
                    guard let date = f.date(from: day) else { continue }
                    let list = store.holidays(on: date).map { "\($0.flag)\($0.title)\($0.isPublic ? "(공휴일)" : "")" }
                    print("holiday probe: \(day) public=\(store.isKoreanPublicHoliday(date)) → \(list)")
                }
                let sept = (store.loaded["kr"] ?? []).filter { Calendar.current.component(.year, from: $0.date) == 2026 && Calendar.current.component(.month, from: $0.date) == 9 }
                print("holiday probe: 2026-09 kr entries: \(sept.map { "\(Calendar.current.component(.day, from: $0.date)) \($0.title) \($0.isPublic)" })")
            }
        }
        if ProcessInfo.processInfo.environment["ATFM_PROBE_MIRROR"] == "1" {   // "구글 캘린더에도 추가" sync logic against an in-memory backend (no EventKit)
            MainActor.assumeIsolated {
                let dir = FileManager.default.temporaryDirectory.appendingPathComponent("atfm-mirror-probe-\(UUID().uuidString)")
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: dir) }
                // An old file without the `mirror` key must still load.
                let legacy = #"[{"id":"\#(UUID().uuidString)","title":"옛 일정","year":2026,"month":11,"day":20,"note":"","colorIndex":0,"showsInCalendar":true,"showsInDday":false,"repeatRule":"none","createdAt":"2026-09-01T00:00:00Z"}]"#
                try? legacy.write(to: dir.appendingPathComponent("dates.json"), atomically: true, encoding: .utf8)
                let store = DateStore(directory: dir)
                let backend = SampleMirrorBackend()
                store.mirrorBackend = backend
                print("mirror probe: legacy entries loaded=\(store.entries.count) mirror=\(String(describing: store.entries.first?.mirror))")
                var mark = 0
                @MainActor func step(_ name: String) {
                    let fresh = backend.log[mark...].joined(separator: " | ")
                    mark = backend.log.count
                    print("mirror probe: \(name) → \(fresh.isEmpty ? "(no write)" : fresh) · pending=\(store.pendingMirrorCount) notice=\(store.mirrorNotice ?? "-")")
                }
                @MainActor func current(_ id: UUID) -> DateEntry { store.entries.first { $0.id == id }! }
                let google = "sample-google-personal", icloud = "sample-icloud-home"

                var meeting = DateEntry(title: "팀 회의", year: 2026, month: 11, day: 20, hour: 15, minute: 0, mirror: CalendarMirror(calendarID: google))
                store.add(meeting); step("add mirrored")
                meeting = current(meeting.id); meeting.colorIndex = 3; meeting.showsInDday = true
                store.update(meeting); step("colour + D-day flag only")
                meeting = current(meeting.id); meeting.title = "팀 회의 (변경)"
                store.update(meeting); step("rename")
                meeting = current(meeting.id); meeting.repeatRule = .monthly
                store.update(meeting); step("repeat monthly")
                var copy = current(meeting.id); copy.id = UUID(); copy.title += " 사본"
                store.add(copy); step("duplicate")
                print("mirror probe: duplicate has its own event=\(current(copy.id).mirror?.eventID != current(meeting.id).mirror?.eventID)")
                meeting = current(meeting.id); meeting.mirror = CalendarMirror(calendarID: icloud)
                store.update(meeting); step("move to another calendar")
                meeting = current(meeting.id); meeting.mirror = nil
                store.update(meeting); step("option off")
                backend.failNextWrites = 1
                var trip = DateEntry(title: "제주 여행", year: 2026, month: 12, day: 21, mirror: CalendarMirror(calendarID: google))
                trip.setEnd(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 25)))
                store.add(trip); step("add while the write fails")
                store.retryPendingMirrors(); step("retry")
                backend.failNextWrites = 1
                trip = current(trip.id); trip.title = "제주 여행 (연장)"
                store.update(trip); step("update while the write fails")
                print("mirror probe: stale=\(current(trip.id).mirror?.stale == true) keeps id=\(current(trip.id).mirror?.eventID ?? "nil")")
                store.retryPendingMirrors(); step("retry")
                store.delete(trip.id); step("delete mirrored")
                store.delete(copy.id); step("delete duplicate")
                print("mirror probe: events left in backend=\(backend.events.count) hidden ids=\(store.mirroredEventIDs.count)")
                // Persistence round trip keeps the link.
                var kept = DateEntry(title: "치과", year: 2026, month: 11, day: 25, hour: 10, minute: 30, mirror: CalendarMirror(calendarID: google))
                store.add(kept); kept = current(kept.id); store.flush()
                let reloaded = DateStore(directory: dir)
                print("mirror probe: reload keeps link=\(reloaded.entries.first { $0.id == kept.id }?.mirror == kept.mirror)")

                // Entry → event mapping.
                let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd HH:mm"; f.locale = Locale(identifier: "en_US_POSIX")
                func show(_ name: String, _ entry: DateEntry) {
                    let spec = MirrorEventSpec(entry)
                    print("mirror probe: spec \(name): allDay=\(spec.isAllDay) \(f.string(from: spec.start)) → \(f.string(from: spec.end)) repeat=\(spec.recurrence.rawValue) notes=\(spec.notes ?? "nil")")
                }
                show("all-day", DateEntry(title: "a", year: 2026, month: 11, day: 20))
                show("timed", DateEntry(title: "b", year: 2026, month: 11, day: 20, hour: 15, minute: 30, note: "회의실 B"))
                var span = DateEntry(title: "c", year: 2026, month: 12, day: 21); span.setEnd(Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 25)))
                show("all-day span", span)
                span.hour = 9; span.minute = 0
                show("timed span", span)
                show("yearly", DateEntry(title: "d", year: 2024, month: 3, day: 14, repeatRule: .yearly))
                // End times ("언제부터 언제까지").
                let ranged = DateEntry(title: "e", year: 2026, month: 11, day: 20, hour: 15, minute: 0, endHour: 16, endMinute: 30)
                show("time range", ranged)
                let overnight = DateEntry(title: "f", year: 2026, month: 11, day: 20, hour: 23, minute: 0, endHour: 1, endMinute: 0)
                show("overnight", overnight)
                span.endHour = 18; span.endMinute = 0
                show("span with end time", span)
                show("end time without start", DateEntry(title: "g", year: 2026, month: 11, day: 20, endHour: 16, endMinute: 30))
                let day21 = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 21))!
                let day23 = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 23))!
                let day25 = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 25))!
                print("mirror probe: labels range=\(ranged.timeText ?? "nil") overnight=\(overnight.timeText ?? "nil") nextDay=\(overnight.endsNextDay)/\(ranged.endsNextDay)"
                      + " span first=\(span.timeText(on: day21) ?? "종일") middle=\(span.timeText(on: day23) ?? "종일") last=\(span.timeText(on: day25) ?? "종일")")
                span.endHour = nil; span.endMinute = nil
                print("mirror probe: labels span without end: first=\(span.timeText(on: day21) ?? "종일") last=\(span.timeText(on: day25) ?? "종일")")
                // Round trip of the new keys, and an end-time change reaching the copy.
                var lecture = DateEntry(title: "특강", year: 2026, month: 11, day: 27, hour: 13, minute: 0, endHour: 14, endMinute: 0, mirror: CalendarMirror(calendarID: google))
                store.add(lecture); step("add with time range")
                lecture = current(lecture.id); lecture.endMinute = 30
                store.update(lecture); step("end time changed")
                store.flush()
                let again = DateStore(directory: dir).entries.first { $0.id == lecture.id }
                print("mirror probe: reload keeps end time=\(again?.endHour == 14 && again?.endMinute == 30)")

                // "모두 올리기": every entry without a copy, D-day-only ones opt-in.
                let bulkDir = dir.appendingPathComponent("bulk")
                try? FileManager.default.createDirectory(at: bulkDir, withIntermediateDirectories: true)
                let bulk = DateStore(directory: bulkDir)
                let bulkBackend = SampleMirrorBackend()
                bulk.mirrorBackend = bulkBackend
                bulk.add(DateEntry(title: "이미 올라간 일정", year: 2026, month: 11, day: 1, mirror: CalendarMirror(calendarID: google)))
                bulk.add(DateEntry(title: "지난 일정", year: 2025, month: 3, day: 2))
                bulk.add(DateEntry(title: "회의", year: 2026, month: 11, day: 20, hour: 15, minute: 0, endHour: 16, endMinute: 0))
                bulk.add(DateEntry(title: "월세", year: 2026, month: 1, day: 25, repeatRule: .monthly))
                bulk.add(DateEntry(title: "사귄 날", year: 2024, month: 3, day: 14, showsInCalendar: false, showsInDday: true, repeatRule: .yearly))
                var bulkMark = bulkBackend.log.count
                @MainActor func bulkStep(_ name: String) {
                    let fresh = bulkBackend.log[bulkMark...].joined(separator: " | ")
                    bulkMark = bulkBackend.log.count
                    let linked = bulk.entries.filter { $0.mirror != nil }.count
                    print("mirror probe: bulk \(name) → \(fresh.isEmpty ? "(no write)" : fresh) · linked=\(linked)/\(bulk.entries.count) pending=\(bulk.pendingMirrorCount) events=\(bulkBackend.events.count) notice=\(bulk.mirrorNotice ?? "-")")
                }
                print("mirror probe: bulk candidates calendar=\(bulk.entriesWithoutMirror(includingDdayOnly: false).count) withDday=\(bulk.entriesWithoutMirror(includingDdayOnly: true).count)")
                var outcome = bulk.mirrorAll(to: google, includingDdayOnly: false)
                bulkStep("upload (calendar entries) written=\(outcome.written) failed=\(outcome.failed)")
                outcome = bulk.mirrorAll(to: google, includingDdayOnly: false)
                bulkStep("upload again written=\(outcome.written)")
                outcome = bulk.mirrorAll(to: icloud, includingDdayOnly: true)
                bulkStep("upload with D-day-only written=\(outcome.written)")
                print("mirror probe: bulk undo unlinked=\(bulk.undoLastBulkMirror())"); bulkStep("undo (only the last batch)")
                // One write fails in the middle: that entry stays pending, the rest go through, 되돌리기 takes all of them back.
                for entry in bulk.entries where entry.title != "이미 올라간 일정" { var e = entry; e.mirror = nil; bulk.update(e) }
                bulkStep("unlink by hand")
                bulkBackend.failNextWrites = 1
                outcome = bulk.mirrorAll(to: google, includingDdayOnly: true)
                bulkStep("upload, first write fails written=\(outcome.written) failed=\(outcome.failed)")
                bulk.retryPendingMirrors(); bulkStep("retry")
                print("mirror probe: bulk undo unlinked=\(bulk.undoLastBulkMirror())"); bulkStep("undo")
                // No backend calendar / no access: the batch stops at once and links nothing.
                final class Refusing: CalendarMirrorBackend {
                    func writeMirror(_ spec: MirrorEventSpec, link: CalendarMirror) throws -> CalendarMirror { throw MirrorError.noAccess }
                    func removeMirror(_ link: CalendarMirror) throws {}
                    func mirrorLinksChanged() {}
                }
                bulk.mirrorBackend = Refusing()
                outcome = bulk.mirrorAll(to: google, includingDdayOnly: true)
                print("mirror probe: bulk without access → written=\(outcome.written) failed=\(outcome.failed) stoppedBy=\(outcome.stoppedBy ?? "-") linked=\(bulk.entries.filter { $0.mirror != nil }.count) undoable=\(bulk.lastBulkMirror?.entryIDs.count ?? -1) notice=\(bulk.mirrorNotice ?? "-")")
            }
        }
        if let spec = ProcessInfo.processInfo.environment["ATFM_PROBE_CALC"] {   // "expr;expr;…"
            for expr in spec.split(separator: ";").map(String.init) {
                var engine = CalcEngine(degrees: true, ans: 42)
                do { print("calc probe: \(expr) = \(CalcEngine.format(try engine.evaluate(expr)))") }
                catch { print("calc probe: \(expr) → error: \(error.localizedDescription)") }
            }
        }
        if let word = ProcessInfo.processInfo.environment["ATFM_PROBE_DICT"] {
            let dictionary = SystemDictionary.shared
            for kind in SystemDictionary.Kind.allCases {
                print("dict probe: \(kind.rawValue) available=\(dictionary.isAvailable(kind)) installed=\(dictionary.isInstalled(kind))")
            }
            for kind in [SystemDictionary.Kind.koreanEnglish, .korean] {
                let entries = dictionary.entries(for: word, in: kind)
                print("dict probe: [\(kind.title)] '\(word)' → \(entries.count) entries")
                for entry in entries.prefix(3) { print("   • \(entry.headword): \(SystemDictionary.prettify(entry.text).prefix(160).replacingOccurrences(of: "\n", with: " ⏎ "))") }
                if entries.isEmpty { print("   suggestions: \(dictionary.suggestions(for: word, in: kind))") }
            }
            print("dict probe: periodic table \(PeriodicTable.elements.count) elements; search('철') = \(PeriodicTable.search("철").map(\.sym)); search('26') = \(PeriodicTable.search("26").map(\.ko)); search('칼륨') = \(PeriodicTable.search("칼륨").map(\.sym))")
        }
        if let what = ProcessInfo.processInfo.environment["ATFM_PROBE_AUTOSCROLL"] {
            // "js" prints the page agent call; "script" prints the Chrome AppleScript (for osacompile checks).
            switch what {
            case "js": print(ShortsAgent.call(repeat: 2, enabled: true, comments: true))
            case "reels": print(ReelsAgent.call(repeat: 2, enabled: true, comments: true))
            case "reels-script": print(ShortsBrowser.chrome.script(js: ReelsAgent.call(repeat: 1, enabled: true, comments: false), urlNeedle: ScrollPlatform.instagramReels.urlNeedle))
            case "script": print(ShortsBrowser.chrome.script(js: ShortsAgent.call(repeat: 2, enabled: true)))
            case "safari": print(ShortsBrowser.safari.script(js: ShortsAgent.call(repeat: 1, enabled: true)))
            default: break
            }
        }
        if let what = ProcessInfo.processInfo.environment["ATFM_PROBE_PRIVACY"] {   // "cluster" (synthetic) or a window id
            if what == "cluster" {
                // A 600 pt tall window: composer text at 40–56, then 6 message blocks going up, 22 pt apart, two-line ones 6 pt apart.
                var lines: [ChatLayoutAnalyzer.Block] = [.init(bottom: 40, top: 56), .init(bottom: 12, top: 24)]
                var y: CGFloat = 120
                for i in 0..<6 {
                    lines.append(.init(bottom: y, top: y + 14))
                    if i % 2 == 0 { lines.append(.init(bottom: y + 20, top: y + 34)); y += 34 + 22 } else { y += 14 + 22 }
                }
                for n in 1...3 {
                    let r = ChatLayoutAnalyzer.cluster(lines, windowHeight: 600, composerHeight: 96, recentCount: n)
                    print("recent=\(n): messages=\(r.messageCount) clear=\(Int(r.clearHeight)) blocks=\(r.blocks.map { "\(Int($0.bottom))-\(Int($0.top))" })")
                    _ = r.cover
                }
            } else if what == "browser" {
                let running = ShortsBrowser.allCases.filter(\.isRunning)
                print("running browsers: \(running.map(\.rawValue))")
                var pending = running.count
                for browser in running {
                    AppleScriptRunner.run(ChatPrivacyMode.frontTabScript(bundle: browser.rawValue), timeout: 5) { output, error in
                        let url = output.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                        let hit = PrivacyTarget.urlMatches(url, keywords: PrivacyTarget.googleChatURLs)
                        print("  \(browser.rawValue): \(error ?? "ok") front tab is Google Chat: \(hit) (url length \(url.count))")
                        pending -= 1
                    }
                }
                while pending > 0 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }   // completions land on the main actor
            } else if what == "sample" {
                // Offscreen sample chat → analyzer: header/notice detection and the clear boundary, no windows involved.
                guard let image = PrivacySampleWindow.renderImage() else { print("render failed"); return }
                let size = CGSize(width: 420, height: 620)
                for n in 1...3 {
                    if let r = ChatLayoutAnalyzer.analyze(image, windowSize: size, panel: nil, headerInset: 46, composerHeight: 96, recentCount: n) {
                        print("recent=\(n): image \(image.width)x\(image.height) messages=\(r.messageCount) clear=\(Int(r.clearHeight)) coverTop=\(Int(r.cover.maxY)) header=\(r.detectedHeader) notice=\(Int(r.noticeHeight)) x=\(Int(r.cover.minX))-\(Int(r.cover.maxX)) blocks=\(r.blocks.prefix(4).map { "\(Int($0.bottom))-\(Int($0.top))" }) \(Int(ChatLayoutAnalyzer.lastDuration * 1000))ms")
                    } else { print("analysis failed") }
                }
            } else if what == "dom" {
                // Geometry of the Google Chat page in the front Chrome tab (roles/rects only, no text).
                let js = """
                (() => { const r = e => { const b = e.getBoundingClientRect(); return [Math.round(b.left), Math.round(b.top), Math.round(b.width), Math.round(b.height)]; };
                  const q = s => Array.from(document.querySelectorAll(s));
                  const out = { url: location.host + location.pathname, inner: [innerWidth, innerHeight], outer: [outerWidth, outerHeight] };
                  out.iframes = q('iframe').map(f => ({ rect: r(f), src: (f.src || '').replace(/\\?.*$/, '').slice(0, 80), name: (f.name || '').slice(0, 30) }));
                  out.main = q('[role=main]').map(r);
                  out.lists = q('[role=list]').map(e => ({ rect: r(e), items: e.querySelectorAll(':scope > [role=listitem]').length }));
                  const items = q('[role=listitem]'); out.listitems = items.length; out.lastItems = items.slice(-3).map(r);
                  out.textbox = q('[role=textbox]').map(r);
                  out.headings = q('[role=heading]').slice(0, 8).map(e => ({ rect: r(e), level: e.getAttribute('aria-level') }));
                  return JSON.stringify(out); })()
                """
                let escaped = js.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
                // Run in the first tab (any window) whose URL is Google Chat, so the user's current tab is untouched.
                let script = """
                tell application id "com.google.Chrome"
                    repeat with w in windows
                        repeat with t in tabs of w
                            set u to URL of t
                            if u contains "chat.google.com" or u contains "google.com/chat" or (u contains "google.com" and u contains "#chat") then
                                return execute t javascript "\(escaped)"
                            end if
                        end repeat
                    end repeat
                    return "no Google Chat tab"
                end tell
                """
                var done = false
                AppleScriptRunner.run(script, timeout: 8) { output, error in
                    print(error.map { "error: \($0)" } ?? output)
                    done = true
                }
                while !done { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            } else if what == "windows" {
                // Layer-0 windows of running messenger/browser apps. Titles are masked unless they are just the app's name.
                let info = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
                let apps = NSWorkspace.shared.runningApplications.filter { app in
                    PrivacyTarget.presets.contains { $0.matches(bundle: app.bundleIdentifier ?? "", appName: app.localizedName) }
                }
                for app in apps {
                    print("\(app.localizedName ?? "?") pid \(app.processIdentifier) \(app.bundleIdentifier ?? "")")
                    for entry in info where (entry[kCGWindowOwnerPID as String] as? pid_t) == app.processIdentifier {
                        let layer = entry[kCGWindowLayer as String] as? Int ?? -1
                        let bounds = (entry[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } ?? .zero
                        let title = entry[kCGWindowName as String] as? String
                        let shown: String
                        if let title {
                            let plain = title.trimmingCharacters(in: .whitespaces)
                            let appName = app.localizedName ?? ""
                            let generic = ["카카오톡", "KakaoTalk", appName, "", "Google Chrome", "Safari"].contains(plain)
                            shown = generic ? "\"\(plain)\"" : "<masked \(plain.count) chars, ends with \(plain.suffix(16).contains("Chrome") || plain.suffix(16).contains("Gmail") || plain.suffix(16).contains("Google Chat") ? String(plain.suffix(16)) : "…")>"
                        } else { shown = "(no title)" }
                        print("  #\(entry[kCGWindowNumber as String] as? Int ?? 0) layer \(layer) \(Int(bounds.width))x\(Int(bounds.height)) alpha \(entry[kCGWindowAlpha as String] as? Double ?? 1) \(shown)")
                    }
                }
            } else if let id = UInt32(what), let image = CGWindowListCreateImage(.null, .optionIncludingWindow, id, [.boundsIgnoreFraming, .nominalResolution]) {
                let size = CGSize(width: image.width, height: image.height)
                if let r = ChatLayoutAnalyzer.analyze(image, windowSize: size, panel: nil, headerInset: 60, composerHeight: 110, recentCount: 2) {
                    print("window \(id): \(image.width)x\(image.height) messages=\(r.messageCount) clear=\(Int(r.clearHeight)) coverTop=\(Int(r.cover.maxY)) header=\(r.detectedHeader) notice=\(Int(r.noticeHeight)) blocks=\(r.blocks.map { "\(Int($0.bottom))-\(Int($0.top))" })")
                } else { print("analysis failed") }
            } else { print("no image for window \(what)") }
            return
        }
        if let spec = ProcessInfo.processInfo.environment["ATFM_PROBE_STREAM"] {   // MJPEG url: connect for 6 s and report
            guard let url = MJPEGClient.normalize(spec) else { print("bad url"); return }
            print("normalized: \(url.absoluteString)")
            let client = MJPEGClient(url: url)
            var frames = 0
            client.onConnected = { print("connected: \($0.absoluteString)") }
            client.onFrame = { image, _ in frames += 1; if frames == 1 { print("first frame \(Int(image.size.width))x\(Int(image.size.height))") } }
            client.onError = { print("error: \($0)") }
            client.start()
            let deadline = Date().addingTimeInterval(6)
            while Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
            client.stop()
            print("frames in 6 s: \(frames)")
            return
        }
        if ProcessInfo.processInfo.environment["ATFM_PROBE_AUTOCLICK"] == "1" {   // permission state + a 2 s dry run (no events posted)
            print("accessibility trusted: \(AXIsProcessTrusted())")
            let clicker = AutoClicker()
            clicker.intervalMs = 50
            clicker.repeatMode = .forever
            clicker.startDryRun()
            let deadline = Date().addingTimeInterval(2)
            while Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            clicker.stop(reason: "probe")
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            print("dry run: \(clicker.clickCount) ticks in 2 s at 50 ms (expected ≈ 40), stop reason: \(clicker.lastStopReason ?? "-")")
            return
        }
        if let spec = ProcessInfo.processInfo.environment["ATFM_PROBE_AUDIOEDIT"] {
            // "in|out|start|end|speed|flags" — flags: nopitch, reverse, norm, fade, gain. Prints the ffmpeg filter and the result length.
            let parts = spec.components(separatedBy: "|")
            guard parts.count >= 5, let ffmpeg = FFmpegConverter.locate(), let full = ffmpeg.duration(of: URL(fileURLWithPath: parts[0])) else {
                print("usage: in|out|start|end|speed|flags (needs ffmpeg + ffprobe)"); return
            }
            let flags = parts.count > 5 ? parts[5] : ""
            var settings = AudioEditSettings(start: Double(parts[2]) ?? 0, end: Double(parts[3]) ?? full, speed: Double(parts[4]) ?? 1)
            settings.keepPitch = !flags.contains("nopitch")
            settings.reverse = flags.contains("reverse")
            settings.normalize = flags.contains("norm")
            if flags.contains("fade") { settings.fadeIn = 1; settings.fadeOut = 2 }
            if flags.contains("gain") { settings.gainDB = -6 }
            let output = URL(fileURLWithPath: parts[1])
            let format = AudioExportFormat(rawValue: output.pathExtension.lowercased()) ?? .wav
            let arguments = settings.arguments(input: URL(fileURLWithPath: parts[0]), output: output, format: format, bitrate: 192, sampleRate: 44100, fullDuration: full)
            print("source \(String(format: "%.2f", full)) s · filter: \(settings.filterChain(sampleRate: 44100).joined(separator: ",")) · expected \(String(format: "%.2f", settings.outputDuration)) s")
            let semaphore = DispatchSemaphore(value: 0)
            Task.detached {
                do {
                    try await ffmpeg.run(arguments: arguments, duration: settings.outputDuration, job: FFmpegConverter.Job()) { _ in }
                    let size = ((try? FileManager.default.attributesOfItem(atPath: output.path)[.size]) as? NSNumber)?.intValue ?? 0
                    print("ok \(output.lastPathComponent): \(String(format: "%.2f", ffmpeg.duration(of: output) ?? -1)) s, \(size) bytes")
                } catch { print("failed: \(error.localizedDescription)") }
                semaphore.signal()
            }
            _ = semaphore.wait(timeout: .now() + 120)
            return
        }
        if let seconds = ProcessInfo.processInfo.environment["ATFM_PROBE_BRIDGE"].flatMap(Double.init) {   // run the bridge server, report clients/tabs, exec a test
            let bridge = BrowserBridge()
            bridge.start()
            print("bridge starting on 127.0.0.1:\(BrowserBridge.port) for \(Int(seconds)) s")
            let deadline = Date().addingTimeInterval(seconds)
            var reported = false
            var stateReported = false
            while Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.2))
                if !stateReported, bridge.isListening || bridge.lastError != nil {
                    stateReported = true
                    print(bridge.isListening ? "listening" : "listener error: \(bridge.lastError ?? "?")")
                }
                if !reported, let client = bridge.clients.first, !client.tabs.isEmpty {
                    reported = true
                    print("client: \(client.browser) \(client.version) tabs=\(client.tabs.count) active=\(client.activeTab.map { URL(string: $0.url)?.host ?? $0.url } ?? "-")")
                    bridge.exec("JSON.stringify({title: document.title.length, w: innerWidth})", needle: "") { results, error in
                        print("exec: \(results.count) results, error=\(error ?? "none") first=\(results.first.map { $0.value ?? $0.error ?? "" } ?? "")")
                    }
                }
            }
            print("clients at end: \(bridge.clients.map(\.browser))")
            bridge.stop()
            return
        }
        if ProcessInfo.processInfo.environment["ATFM_PROBE_CCTV"] == "1" {
            let discovery = AVCaptureDevice.DiscoverySession(deviceTypes: [.continuityCamera, .builtInWideAngleCamera, .external], mediaType: .video, position: .unspecified)
            print("camera permission: \(AVCaptureDevice.authorizationStatus(for: .video).rawValue) (3 = authorized)")
            for device in discovery.devices {
                print("  \(device.localizedName) type=\(device.deviceType.rawValue) connected=\(device.isConnected) formats=\(device.formats.count)")
            }
            if discovery.devices.isEmpty { print("  (no cameras)") }
            return
        }
        if ProcessInfo.processInfo.environment["ATFM_PROBE_HOTKEY"] == "1" {
            // Key-cap names + a real Carbon registration round-trip for the default combos.
            MainActor.assumeIsolated {
                for action in ToolHotkeys.Action.allCases {
                    let combo = action.defaultCombo
                    let result = HotkeyCenter.shared.register(combo) {}
                    switch result {
                    case .success(let id):
                        print("hotkey probe: \(action.rawValue) = \(combo.display) registered (id \(id))")
                        HotkeyCenter.shared.unregister(id)
                    case .failure(let error):
                        print("hotkey probe: \(action.rawValue) = \(combo.display) FAILED \(error.message)")
                    }
                }
                let samples: [UInt16] = [0, 12, 18, 29, 49, 122, 126, 44, 27, 24]
                print("hotkey probe: key names " + samples.map { "\($0)=\(KeyCombo.keyName(for: $0))" }.joined(separator: " "))
                let shiftOnly = KeyCombo(keyCode: 0, flags: [.shift])
                print("hotkey probe: shift-only usable = \(shiftOnly.isUsable), F1 usable = \(KeyCombo(keyCode: 122, flags: []).isUsable)")
            }
        }
        if ProcessInfo.processInfo.environment["ATFM_PROBE_OCR"] == "1" {
            // Draws Korean + English text into a bitmap and runs the Vision path used by 빠른 툴.
            let image = NSImage(size: NSSize(width: 760, height: 220), flipped: false) { rect in
                NSColor.white.setFill()
                rect.fill()
                let text = NSAttributedString(string: "안녕하세요, ATFM 빠른 툴 테스트입니다.\nScreen text capture 1234 · 서울시 강남구 테헤란로",
                                              attributes: [.font: NSFont.systemFont(ofSize: 26, weight: .medium),
                                                           .foregroundColor: NSColor.black])
                text.draw(in: rect.insetBy(dx: 30, dy: 50))
                return true
            }
            if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                let semaphore = DispatchSemaphore(value: 0)
                Task.detached {
                    let text = await ScreenOCR.recognize(cg)
                    print("ocr probe (\(cg.width)x\(cg.height)):\n\(text)")
                    semaphore.signal()
                }
                _ = semaphore.wait(timeout: .now() + 30)
            } else {
                print("ocr probe: could not render the test image")
            }
        }
        if let dir = ProcessInfo.processInfo.environment["ATFM_PROBE_CONVERT"] {
            Self.probeConversions(in: URL(fileURLWithPath: dir))
        }
        let semaphore = DispatchSemaphore(value: 0)
        Task.detached {
            func log(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }
            log("gemini step: start")
            GeminiAPI.debugLog = { log("  " + $0) }
            do {
                var probeRequest = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent")!)
                probeRequest.httpMethod = "POST"
                probeRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
                probeRequest.setValue("invalid-key-for-probe", forHTTPHeaderField: "x-goog-api-key")
                probeRequest.httpBody = Data("{\"contents\":[{\"role\":\"user\",\"parts\":[{\"text\":\"hi\"}]}]}".utf8)
                let (data, response) = try await URLSession.shared.data(for: probeRequest)
                log("gemini step: data(for:) status \((response as? HTTPURLResponse)?.statusCode ?? -1) bytes \(data.count)")
            } catch {
                log("gemini step: data(for:) error \(error.localizedDescription)")
            }
            do {
                var received = ""
                for try await event in GeminiAPI.stream(apiKey: "invalid-key-for-probe", model: "gemini-2.5-flash",
                                                        history: [ChatMessage(id: UUID(), role: .user, text: "hi", date: Date())],
                                                        useSearch: false) {
                    if case .text(let chunk) = event { received += chunk }
                }
                print("gemini probe: unexpected success \(received.prefix(40))")
            } catch {
                print("gemini probe (invalid key → expected error): \(error.localizedDescription)")
            }
            // With a stored key (ATFM_PROBE_LIVE=1): list models, pick one, ask a grounded question.
            if ProcessInfo.processInfo.environment["ATFM_PROBE_LIVE"] == "1",
               let key = UserDefaults.standard.string(forKey: "geminiAPIKey"), !key.isEmpty {
                do {
                    let models = try await GeminiAPI.listModels(apiKey: key)
                    log("live models (\(models.count)): \(models.joined(separator: ", "))")
                    let saved = UserDefaults.standard.string(forKey: "geminiModel") ?? "-"
                    let env = ProcessInfo.processInfo.environment
                    let pick = env["ATFM_PROBE_MODEL"] ?? (models.contains(saved) ? saved : (GeminiChat.bestModel(from: models) ?? saved))
                    let search = env["ATFM_PROBE_SEARCH"] != "0"
                    log("live model: saved=\(saved) using=\(pick) search=\(search) best=\(GeminiChat.bestModel(from: models) ?? "-")")
                    let prompt = ProcessInfo.processInfo.environment["ATFM_PROBE_PROMPT"] ?? "내일 인천 날씨 어때? 두 문장으로."
                    var answer = ""
                    var sources: [WebSource] = []
                    for try await event in GeminiAPI.stream(apiKey: key, model: pick,
                                                            history: [ChatMessage(id: UUID(), role: .user, text: prompt, date: Date())],
                                                            useSearch: search) {
                        switch event {
                        case .text(let t): answer += t
                        case .sources(let s): sources += s
                        }
                    }
                    log("live answer: \(answer.replacingOccurrences(of: "\n", with: " ").prefix(300))")
                    log("live sources: \(sources.map(\.title).prefix(5))")
                } catch {
                    log("live error: \(error.localizedDescription)")
                }
            }
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + 90)
        let handle = dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW)
        print("corebrightness dlopen: \(handle != nil) \(handle == nil ? String(cString: dlerror()) : "")")
        if let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type {
            let obj = cls.init()
            for name in ["copyKeyboardBackgroundServiceIDs", "brightnessForKeyboard:", "setBrightness:forKeyboard:", "isKeyboardBuiltIn:", "enableAutoBrightness:forKeyboard:"] {
                print("  responds \(name): \(obj.responds(to: NSSelectorFromString(name)))")
            }
            var count: UInt32 = 0
            if let methods = class_copyMethodList(cls, &count) {
                let names = (0..<Int(count)).map { NSStringFromSelector(method_getName(methods[$0])) }
                print("  methods: \(names.sorted().joined(separator: " | "))")
                free(methods)
            }
            typealias BoolForID = @convention(c) (AnyObject, Selector, UInt64) -> Bool
            typealias FloatForID = @convention(c) (AnyObject, Selector, UInt64) -> Float
            if let send = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "objc_msgSend") {
                let builtIn = unsafeBitCast(send, to: BoolForID.self)
                let bright = unsafeBitCast(send, to: FloatForID.self)
                for id: UInt64 in 0...3 {
                    print("  id \(id): builtIn \(builtIn(obj, NSSelectorFromString("isKeyboardBuiltIn:"), id)) brightness \(bright(obj, NSSelectorFromString("brightnessForKeyboard:"), id))")
                }
            }
        } else {
            print("  KeyboardBrightnessClient class not found")
        }
        do { _ = try FileManager.default.contentsOfDirectory(atPath: NSHomeDirectory() + "/.Trash") } catch { print("trash read error: \(error.localizedDescription)") }
        let kb = KeyboardBacklight()
        print("keyboard backlight: available \(kb.isAvailable), brightness \(kb.brightness.map { String($0) } ?? "-"), set(same) ok: \(kb.setBrightness(kb.brightness ?? 0))")
        print("lock screen symbol: \(ScreenControl.canLock)")
        print("finder hidden files: \(FinderPrefs.showsHiddenFiles), desktop icons: \(FinderPrefs.desktopIconsVisible)")
        print("trash items: \(TrashInfo.itemCount.map(String.init) ?? "-"), external volumes: \(Volumes.external().map(\.lastPathComponent))")
    }
}
