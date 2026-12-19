import AVFAudio
import CoreAudio
import AppKit
import CoreVideo

/// ATFM_PROBE_ASSISTANT=feed: the live side of the assistant — when a feed that never stops is worth showing
/// to Claude, what the pictures look like, what the ear makes of sound — on made-up frames and made-up sound.
/// No screen is read, nothing is played or recorded, no request is made.
extension Probe {
    /// ATFM_PROBE_ASSISTANT=stream: the real feed for a few seconds, and only when recording the screen is allowed
    /// already. Numbers only — how many frames came and how large, how long one takes to look at, in what format
    /// sound arrives. No picture and no sound is shown, kept or sent, and what is on the screen or playing is not
    /// looked into: the classifier and the transcriber are not run.
    @MainActor
    static func probeAssistantStream() {
        print("assistant stream: preflight \(CGPreflightScreenCaptureAccess()), scratch \(AssistantCenter.scratch)")
        guard CGPreflightScreenCaptureAccess(), !AssistantCenter.scratch else { return print("assistant stream: not allowed here — nothing tried") }
        let feed = LiveFeed(), lock = NSLock(), began = Date()
        var frames = 0, firstAfter = 0.0, sizes = Set<String>(), changes: [Double] = [], last: FeedPrint?, latest: FeedFrame?
        var sounds = 0, soundFrames = 0, formats = Set<String>()
        feed.onFrame = { frame in
            lock.withLock {
                frames += 1
                if frames == 1 { firstAfter = Date().timeIntervalSince(began) }
                sizes.insert("\(frame.width)×\(frame.height)")
                if let last { changes.append(frame.print.change(from: last).share) }
                last = frame.print
                latest = frame
            }
        }
        feed.onAudio = { buffer in
            let format = buffer.format
            lock.withLock {
                sounds += 1
                soundFrames += Int(buffer.frameLength)
                formats.insert("\(Int(format.sampleRate)) Hz · \(format.channelCount) ch · \(format.commonFormat == .pcmFormatFloat32 ? "float32" : "format \(format.commonFormat.rawValue)") · \(format.isInterleaved ? "interleaved" : "planar") · \(buffer.floatChannelData != nil ? "readable" : "not readable")")
            }
        }
        feed.onStop = { byUser in print("assistant stream: stopped by itself (by the user: \(byUser))") }
        var done = false
        Task { @MainActor in
            defer { done = true }
            do {
                try await feed.start(LiveFeed.Setup(hidden: Set(ScreenEye.hiddenAtFirst.map(\.id)), video: true, audio: true))
                print(String(format: "assistant stream: started in %.0f ms", Date().timeIntervalSince(began) * 1000))
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                let (f1, s1) = lock.withLock { (frames, sounds) }
                feed.setGate(true)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                let (f2, s2) = lock.withLock { (frames, sounds) }
                print("assistant stream: \(f1) frames and \(s1) sound buffers in 4 s; while gated for 1 s: \(f2 - f1) and \(s2 - s1)")
                await feed.refilter(hidden: [])
                print("assistant stream: filter changed while running — still running: \(feed.isRunning)")
                if let frame = lock.withLock({ latest }) {
                    let at = Date()
                    let parts = LiveWatch.render(frame, shape: .full)
                    let small = LiveWatch.render(frame, shape: .same)
                    print(String(format: "assistant stream: one picture made in memory: %@, %d KB, %d tokens, small %d KB, %.0f ms for both — thrown away",
                                 parts.first.map { "\($0.width)×\($0.height)" } ?? "none", (parts.first?.jpeg.count ?? 0) / 1024, parts.first?.tokens ?? 0, (small.first?.jpeg.count ?? 0) / 1024, Date().timeIntervalSince(at) * 1000))
                }
                await feed.stop()
            } catch {
                print("assistant stream: could not start — \(error)")
            }
        }
        let until = Date().addingTimeInterval(20)
        while !done, Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        lock.withLock {
            let moved = changes.filter { $0 >= FeedMind.stir }.count
            print(String(format: "assistant stream: first frame after %.0f ms, sizes %@, %d of %d frames differed from the one before by five cells or more, largest change %.3f",
                         firstAfter * 1000, sizes.sorted().joined(separator: " "), moved, changes.count, changes.max() ?? 0))
            print("assistant stream: sound \(sounds) buffers, \(soundFrames) frames, \(formats.isEmpty ? "no format seen" : formats.sorted().joined(separator: " | "))")
        }
    }

    @MainActor
    static func probeAssistantFeed() {
        var failed = 0, passed = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            if ok { passed += 1 } else { failed += 1 }
            print("  \(ok ? "✓" : "✗") \(name)\(detail.isEmpty ? "" : " — \(detail)")")
        }
        let start = Date(timeIntervalSince1970: 1_797_500_000)

        /// A grey screen with boxes on it: (column, row, width, height, grey).
        func screen(_ grey: UInt8 = 100, _ boxes: [(Int, Int, Int, Int, UInt8)] = []) -> FeedPrint {
            var cells = [UInt8](repeating: grey, count: FeedPrint.columns * FeedPrint.rows)
            for box in boxes {
                for row in box.1..<min(FeedPrint.rows, box.1 + box.3) {
                    for column in box.0..<min(FeedPrint.columns, box.0 + box.2) { cells[row * FeedPrint.columns + column] = box.4 }
                }
            }
            return FeedPrint(cells: cells)
        }

        struct Shown {
            var at: Double
            var shape: FeedMind.Shape
            var earlier: Int
            var isFull: Bool { shape == .full }
            var isPatch: Bool { if case .patch = shape { return true } else { return false } }
        }

        /// Runs made-up seconds through the mind the way the app does: a frame arrives only when the screen
        /// changed (twice a second at most), and every second and a half it is asked whether to show something.
        func run(_ seconds: Double, gap: Double = 10, at screenAt: (Double) -> FeedPrint) -> [Shown] {
            var mind = FeedMind(), shown: [Shown] = [], last: FeedPrint?
            mind.begin(at: start, gap: gap)
            var beat = 0.0
            for tick in stride(from: 0.0, through: seconds, by: 0.5) {
                let now = start.addingTimeInterval(tick)
                let frame = screenAt(tick)
                if frame != last {
                    _ = mind.saw(frame, at: now)
                    last = frame
                }
                guard tick >= beat else { continue }
                beat = tick + 1.5
                if mind.due(at: now, gap: gap) {
                    let plan = mind.plan(at: now)
                    shown.append(Shown(at: tick, shape: plan.shape, earlier: plan.earlier.count))
                    mind.glanced(at: now, shape: plan.shape)
                }
            }
            return shown
        }
        func gaps(_ shown: [Shown]) -> Double { zip(shown, shown.dropFirst()).map { $1.at - $0.at }.min() ?? .infinity }
        func times(_ shown: [Shown]) -> String { shown.map { "\(Int($0.at))\($0.isFull ? "F" : $0.isPatch ? "p" : "=")" }.joined(separator: " ") }

        print("assistant feed probe: 언제 보여 줄까")
        do {
            let still = run(300) { _ in screen() }
            check("가만히 있는 화면은 처음 한 번만", still.count == 1 && still[0].isFull && still[0].at >= 4 && still[0].at <= 8, times(still))

            // Typing: a line grows by a cell every second.
            let typing = run(240) { t in screen(100, [(8, 20, 1 + Int(t) % 40, 1, 220), (8, 22, Int(t) / 40 * 6, 1, 220)]) }
            check("타자 치는 동안: 간격을 지키고, 바뀐 부분만", gaps(typing) >= 10 && typing.dropFirst().filter(\.isPatch).count >= 14 && typing.count >= 18 && typing.count <= 25, "\(typing.count)번 · \(times(typing))")
            let fulls = typing.filter(\.isFull).map(\.at)
            check("그래도 1분 30초마다 전체를 한 번", fulls.count >= 3 && zip(fulls, fulls.dropFirst()).allSatisfy { $1 - $0 >= 80 && $1 - $0 <= 110 }, fulls.map { "\(Int($0))" }.joined(separator: " "))
            let fast = run(120, gap: 5) { t in screen(100, [(8, 20, 1 + Int(t * 4) % 40, 1, 220)]) }
            let slow = run(120, gap: 30) { t in screen(100, [(8, 20, 1 + Int(t * 4) % 40, 1, 220)]) }
            check("쉬지 않고 빨리 쳐도 영상으로 치지 않음 · 간격 5초와 30초", gaps(fast) >= 5 && gaps(slow) >= 30 && fast.count > slow.count * 3, "\(fast.count)번 · \(slow.count)번")
            // A talking head in a small player: a few dozen cells in every frame.
            let lecture = run(200) { t in screen(60, [(40, 24, 8, 6, UInt8(90 + (Int(t * 2) * 41) % 150))]) }
            check("작은 창의 영상도 30초에 한 번", lecture.filter { $0.at > 40 }.count <= 6, "\(lecture.count)번 · \(times(lecture))")

            // A cursor that blinks: one cell, a little grey — and one cell, a lot.
            let faint = run(180) { t in screen(100, [(30, 20, 1, 1, Int(t * 2) % 2 == 0 ? 100 : 110)]) }
            let blink = run(180) { t in screen(100, [(30, 20, 1, 1, Int(t * 2) % 2 == 0 ? 100 : 230)]) }
            check("깜빡이는 커서는 안 침", faint.count == 1 && blink.count == 1, "\(faint.count) · \(blink.count)")

            // Another app comes to the front at 30 s.
            let cut = run(120) { t in t < 30 ? screen(100, [(4, 6, 40, 20, 60)]) : screen(230, [(10, 8, 44, 26, 30)]) }
            check("화면이 통째로 바뀌면 곧바로 전체를", cut.count == 2 && cut[1].isFull && cut[1].at >= 31 && cut[1].at <= 34, times(cut))

            // A film: a large part of the screen is different in every frame, for three minutes.
            let film = run(200) { t in screen(40, [(6, 4, 52, 30, UInt8(60 + (Int(t * 2) * 37) % 180))]) }
            let later = film.filter { $0.at > 40 }
            check("영상은 30초에 한 번까지만", later.count >= 3 && later.count <= 6 && zip(later, later.dropFirst()).allSatisfy { $1.at - $0.at >= 30 }, "\(film.count)번 · \(times(film))")

            // It changes all the time for 14 seconds and then stands still.
            let burst = run(60) { t in t > 12 && t < 26 ? screen(100, [(8, 8, 30, 12, UInt8(120 + (Int(t * 2) * 29) % 120))]) : screen(100, [(8, 8, 30, 12, t >= 26 ? 240 : 100)]) }
            check("잠깐 움직이다 멈추면: 멈춘 모습까지 봄", burst.count >= 2 && burst.count <= 3 && (burst.last?.at ?? 0) >= 27, times(burst))

            // Three cells change at 20 s: too little to interrupt for, but not forgotten.
            let drip = run(200) { t in t < 20 ? screen() : screen(100, [(20, 20, 4, 1, 200)]) }
            check("아주 작은 변화는 1분 뒤에 한 번", drip.count == 2 && drip[1].at >= 64 && drip[1].at <= 70 && drip[1].isPatch, times(drip))

            // Another window for three seconds, then back, then a line is typed.
            var mind = FeedMind()
            mind.begin(at: start, gap: 10)
            let home = screen(100, [(4, 6, 40, 20, 60)]), away = screen(220, [(10, 8, 44, 26, 30)])
            _ = mind.saw(home, at: start)
            mind.glanced(at: start.addingTimeInterval(6), shape: .full)
            let kept = mind.saw(away, at: start.addingTimeInterval(20))
            _ = mind.saw(home, at: start.addingTimeInterval(23))
            check("잠깐 다녀온 화면: 돌아오면 볼 게 없음", kept != nil && !mind.due(at: start.addingTimeInterval(40), gap: 10))
            _ = mind.saw(screen(100, [(4, 6, 40, 20, 60), (8, 30, 12, 1, 220)]), at: start.addingTimeInterval(41))
            let plan = mind.plan(at: start.addingTimeInterval(43))
            check("…다음에 볼 때 그 화면도 작게 함께", mind.due(at: start.addingTimeInterval(43), gap: 10) && plan.earlier == [kept ?? -1] && { if case .patch = plan.shape { return true } else { return false } }(), "\(plan.shape)")
            mind.glanced(at: start.addingTimeInterval(43), shape: plan.shape)
            check("보여 준 뒤에는 비움", mind.kept.isEmpty && mind.pending == .none)
            mind.blank(at: start.addingTimeInterval(50))
            _ = mind.saw(home, at: start.addingTimeInterval(60))
            check("가렸다가 다시 볼 때는 전체부터", mind.plan(at: start.addingTimeInterval(61)).shape == .full && mind.pending.share == 1)
            check("손이 멈췄을 때는 전체를", { var m = FeedMind(); m.begin(at: start, gap: 10); _ = m.saw(home, at: start); m.glanced(at: start.addingTimeInterval(6), shape: .full)
                _ = m.saw(screen(100, [(4, 6, 40, 20, 60), (8, 30, 12, 1, 220)]), at: start.addingTimeInterval(20))
                if case .patch = m.plan(at: start.addingTimeInterval(22)).shape { return m.plan(at: start.addingTimeInterval(22), whole: true).shape == .full }
                return false }())

            let sliver = FeedMind.pad(CGRect(x: 0.5, y: 0.5, width: 1.0 / 64, height: 1.0 / 40))
            let corner = FeedMind.pad(CGRect(x: 0.97, y: 0.95, width: 0.03, height: 0.05))
            check("바뀐 부분에 여유를 두고, 화면 밖으로 안 나감", sliver.width >= 0.1999 && sliver.height >= 0.1399 && corner.maxX <= 1.0001 && corner.maxY <= 1.0001 && corner.width >= 0.1999 && corner.minX >= 0,
                  String(format: "%.2f×%.2f · %.2f…%.2f", sliver.width, sliver.height, corner.minX, corner.maxX))
            check("하루 한도의 절반 · 80%를 쓰면 간격이 2배 · 4배", FeedPace.gap(.ten, used: 0.2) == 10 && FeedPace.gap(.ten, used: 0.5) == 20 && FeedPace.gap(.five, used: 0.85) == 20 && FeedPace.gap(.thirty, used: 1) == 120)
        }

        print("assistant feed probe: 보낼 사진")
        do {
            guard let before = FeedSample.frame("code:3", at: start), let after = FeedSample.frame("code:4", at: start), let web = FeedSample.frame("web:8", at: start) else { return check("가짜 화면", false) }
            let line = after.print.change(from: before.print), scene = web.print.change(from: before.print)
            check("한 줄이 늘어난 것과 다른 화면을 가려냄", line.share > FeedMind.drip && line.share < 0.05 && scene.share >= FeedMind.cut, String(format: "%.4f · %.2f", line.share, scene.share))
            let full = LiveWatch.render(after, shape: .full)
            check("전체: 한 장, 선명하게", full.count == 1 && full[0].width == 1440 && full[0].tokens == 52 * 34 && full[0].label.hasPrefix("전체 화면 · "), "\(full.first?.tokens ?? 0) 토큰 · \((full.first?.jpeg.count ?? 0) / 1024) KB")
            let box = FeedMind.pad(line.box ?? .zero)
            let patch = LiveWatch.render(after, shape: .patch(box))
            let tokens = patch.reduce(0) { $0 + $1.tokens }
            check("바뀐 부분만: 작은 전체 + 선명한 조각", patch.count == 2 && patch[0].width == 720 && patch[0].label.contains("작게") && patch[1].label.hasPrefix("바뀐 부분") && patch[1].width < 1440 && tokens * 2 < full[0].tokens,
                  "\(patch.map { "\($0.width)×\($0.height)" }.joined(separator: " + ")) = \(tokens) 토큰")
            // The crop holds what changed: the new line is in it.
            if patch.count == 2, let cut = NSBitmapImageRep(data: patch[1].jpeg)?.cgImage, let old = FeedSample.image("code:3")?.cropping(to: CGRect(x: box.minX * 1440, y: box.minY * 936, width: box.width * 1440, height: box.height * 936).integral) {
                check("조각에 새로 생긴 줄이 들어 있음", ScreenEye.difference(ScreenEye.print(of: cut), ScreenEye.print(of: old)) > 0.01)
            }
            let same = LiveWatch.render(after, shape: .same)
            check("그대로일 때: 작은 한 장", same.count == 1 && same[0].width == 720 && same[0].tokens == 26 * 17)
            let clip = FeedClip(parts: patch, shape: .patch(box))
            let blocks = clip.blocks
            check("사진마다 바로 앞에 이름표", blocks.count == 4 && blocks[0]["type"] as? String == "text" && blocks[1]["type"] as? String == "image" && blocks[2]["text"] as? String == patch[1].label)

            // The same thing straight from a frame buffer, as the feed gets it.
            func buffer(_ image: CGImage) -> CVPixelBuffer? {
                var made: CVPixelBuffer?
                CVPixelBufferCreate(nil, image.width, image.height, kCVPixelFormatType_32BGRA, [kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary, &made)
                guard let made else { return nil }
                CVPixelBufferLockBaseAddress(made, [])
                defer { CVPixelBufferUnlockBaseAddress(made, []) }
                let context = CGContext(data: CVPixelBufferGetBaseAddress(made), width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(made),
                                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
                context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
                return made
            }
            if let a = FeedSample.image("code:3").flatMap(buffer), let b = FeedSample.image("code:4").flatMap(buffer), let c = FeedSample.image("web:8").flatMap(buffer),
               let pa = FeedPrint(buffer: a), let pa2 = FeedPrint(buffer: a), let pb = FeedPrint(buffer: b), let pc = FeedPrint(buffer: c) {
                let line = pb.change(from: pa)
                let began = Date()
                for _ in 0..<50 { _ = FeedPrint(buffer: a) }
                let each = Date().timeIntervalSince(began) / 50 * 1000
                check("프레임에서 곧바로: 같은 화면은 같게, 다른 줄은 그 자리에", pa == pa2 && line.cells > 0 && line.share < 0.05 && (line.box?.minY ?? 0) > 0.15 && (line.box?.maxY ?? 1) < 0.4 && pc.change(from: pa).share >= FeedMind.cut,
                      String(format: "%d칸, 세로 %.2f…%.2f · 한 프레임 %.2f ms", line.cells, line.box?.minY ?? 0, line.box?.maxY ?? 0, each))
                check("프레임 하나 살피는 데 10 ms 안쪽 (최적화 없는 빌드 기준)", each < 10, String(format: "%.2f ms", each))
            } else {
                check("프레임 버퍼", false)
            }
        }

        print("assistant feed probe: 들은 것")
        do {
            var ear = EarTimeline()
            for second in stride(from: 0.0, to: 30, by: 1.5) {
                ear.heard(kinds: ["speech": 0.9, "whispering": 0.3, "music": second < 6 ? 0.6 : 0.05], at: start.addingTimeInterval(second))
                if second == 7.5 { ear.said("오늘은 고유값과 고유벡터를 알아보겠습니다", at: start.addingTimeInterval(8)) }
                if second == 15 { ear.said("행렬 A에 벡터 v를 곱했을 때 방향이 그대로라면", at: start.addingTimeInterval(16)) }
            }
            let now = start.addingTimeInterval(30)
            let kinds = ear.kinds(since: start.addingTimeInterval(-1), now: now)
            check("소리의 종류: 많이 들린 것부터, 같은 이름은 한 번", kinds.map(\.name) == ["말소리", "음악"] && kinds[0].share == 1 && abs(kinds[1].share - 0.2) < 0.01, kinds.map { "\($0.name) \(Int($0.share * 100))%" }.joined(separator: " · "))
            let report = ear.report(since: start.addingTimeInterval(-1), now: now) ?? ""
            check("Claude에게 가는 글", report.contains("말소리(대부분)") && report.contains("음악(잠깐)") && report.contains("받아 적은 말") && report.contains("고유값과 고유벡터") && report.contains("방향이 그대로"),
                  report.replacingOccurrences(of: "\n", with: " ⏎ "))
            check("지금 들리는 것", ear.headline(at: start.addingTimeInterval(31)) == "말소리" && ear.headline(at: start.addingTimeInterval(45)) == nil && ear.sounded(within: 60, at: start.addingTimeInterval(45)))
            check("새로 들은 글자 수", ear.words(since: start.addingTimeInterval(10)) == "행렬 A에 벡터 v를 곱했을 때 방향이 그대로라면".count && ear.words(since: now) == 0)
            check("들은 게 없으면 없음", ear.report(since: start.addingTimeInterval(40), now: start.addingTimeInterval(70)) == nil)
            for index in 0..<40 { ear.said("받아 적은 줄 \(index)번 " + String(repeating: "가", count: 60), at: start.addingTimeInterval(31 + Double(index))) }
            let long = ear.report(since: start, now: start.addingTimeInterval(72), limit: 600) ?? ""
            check("길면 최근 것을 남기고 줄였다고 적음", long.contains("39번") && !long.contains(" 3번 ") && long.contains("줄은 줄임") && long.count < 1100, "\(long.count)자")
            ear.heard(kinds: ["music": 0.8], at: start.addingTimeInterval(400))
            check("5분이 지난 것은 잊음", ear.lines.isEmpty && ear.mixes.count == 1)
            check("소리 이름", ["speech", "music", "electric_guitar", "singing", "laughter", "typing", "silence"].map(EarTimeline.name).prefix(5) == ["말소리", "음악", "음악", "노래", "웃음"])

            // The level meter and the classifier, on sound made here and played nowhere.
            let format = AVAudioFormat(standardFormatWithSampleRate: Double(LiveFeed.sampleRate), channels: 1)!
            func tone(_ seconds: Double, level: Float, from: Int = 0) -> AVAudioPCMBuffer {
                let count = Int(seconds * format.sampleRate), buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
                buffer.frameLength = AVAudioFrameCount(count)
                let data = buffer.floatChannelData![0]
                for index in 0..<count { data[index] = level * sin(2 * .pi * 440 * Float(from + index) / Float(format.sampleRate)) }
                return buffer
            }
            let loud = AssistantEar.level(tone(0.1, level: 0.5)), silent = AssistantEar.level(tone(0.1, level: 0))
            check("소리 크기 재기", abs(loud - (-9.03)) < 0.3 && silent <= -100 && loud > AssistantEar.quiet && AssistantEar.level(tone(0.1, level: 0.001)) < AssistantEar.quiet, String(format: "%.1f dB", loud))

            // Who has the microphone, on made-up lists of processes.
            func process(_ pid: pid_t, _ bundle: String?, plays: Bool, records: Bool) -> AudioProcess { AudioProcess(objectID: AudioObjectID(pid), pid: pid, bundleID: bundle, isRunningOutput: plays, isRunningInput: records) }
            func why(_ list: [AudioProcess], hidden: Set<String> = []) -> String? { AssistantEar.reasonNotToListen(list, hidden: hidden, me: 1, mine: "com.geonhee.atfm") }
            let music = process(10, "com.example.music", plays: true, records: false)
            check("통화 · 회의 · 녹음 중에는 안 들음", why([music, process(11, "us.example.meeting", plays: true, records: true)]) != nil && why([music, process(12, "com.example.recorder", plays: false, records: true)]) != nil
                  && why([process(13, "com.apple.WebKit.GPU", plays: true, records: true)]) != nil && why([process(14, nil, plays: true, records: true)]) != nil)
            check("음악만 나올 때 · 받아쓰기나 음성 호출 대기 · ATFM 자신은 상관없음", why([music]) == nil && why([music, process(15, "com.apple.corespeechd", plays: false, records: true), process(16, nil, plays: false, records: true)]) == nil
                  && why([music, process(17, "com.geonhee.atfm", plays: true, records: true), process(1, "com.example.self", plays: true, records: true)]) == nil && why([]) == nil)
            check("안 보는 앱이 내는 소리는 안 들음", why([process(18, "com.kakao.KakaoTalkMac", plays: true, records: false)], hidden: ["com.kakao.KakaoTalkMac"])?.contains("안 보는 앱") == true
                  && why([process(19, "com.kakao.KakaoTalkMac.helper", plays: true, records: false)], hidden: ["com.kakao.KakaoTalkMac"]) != nil
                  && why([process(20, "com.kakao.KakaoTalkMac", plays: false, records: false), music], hidden: ["com.kakao.KakaoTalkMac"]) == nil)

            let listener = AssistantEar()
            let lock = NSLock()
            var got: [[String: Double]] = [], paused: String?, speech: [SpeechState] = []
            listener.onEvent = { event in
                lock.withLock {
                    switch event {
                    case .kinds(let kinds): got.append(kinds)
                    case .paused(let why): paused = why
                    case .speech(let state): speech.append(state)
                    case .said: break
                    }
                }
            }
            listener.configure(writes: false, language: .korean, hidden: [])
            // A second of silence first: nothing may come of it.
            for _ in 0..<10 { listener.take(tone(0.1, level: 0)) }
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            let quietCount = lock.withLock { got.count }
            var sent = 0
            for _ in 0..<60 { listener.take(tone(0.1, level: 0.3, from: sent)); sent += 1600 }
            let until = Date().addingTimeInterval(6)
            while Date() < until, lock.withLock({ got.isEmpty && paused == nil }) { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            let (heard, why) = lock.withLock { (got, paused) }
            if let why {
                print("  – 소리 분류는 건너뜀: \(why)")
            } else {
                check("조용하면 분류기를 돌리지 않음", quietCount == 0)
                check("소리가 나면 맥 안에서 종류를 알아냄", !heard.isEmpty && heard.allSatisfy { !$0.isEmpty }, "\(heard.count)번 · \(heard.first.map { $0.sorted { $0.value > $1.value }.prefix(3).map { "\($0.key) \(Int($0.value * 100))%" }.joined(separator: ", ") } ?? "-")")
            }
            check("받아 적기를 끄면 음성 인식을 건드리지 않음", lock.withLock { speech.allSatisfy { $0 == .off } })
            listener.reset()
        }

        print("assistant feed probe: 요청과 설정")
        do {
            func call(_ model: AssistantModel) -> [String: Any] {
                AssistantAPI.body(AssistantAPI.Call(apiKey: "", model: model, effort: "low", system: "s", messages: [["role": "user", "content": "c"]], schema: AssistantPrompt.lookSchema, maxTokens: 5000))
            }
            let haiku = call(.haiku), sonnet = call(.sonnet)
            check("Haiku 요청에는 대신 받을 모델을 적지 않음", haiku["fallbacks"] == nil && sonnet["fallbacks"] as? String == "default" && haiku["model"] as? String == "claude-haiku-5-5" && (haiku["thinking"] as? [String: String]) == ["type": "adaptive"])
            let properties = AssistantPrompt.lookSchema["properties"] as? [String: Any] ?? [:]
            let helpers = (properties["helper"] as? [String: Any])?["enum"] as? [String] ?? []
            check("Haiku는 지켜보기만: 도우미로는 못 고름", helpers == ["sonnet", "opus", "fable"] && AssistantModel(word: "haiku") == nil && AssistantModel(word: "Opus") == .opus && AssistantModel.watchers == [.haiku, .sonnet])
            check("본 것을 한 줄로 돌려받음", (AssistantPrompt.lookSchema["required"] as? [String])?.contains("seen") == true && properties["seen"] != nil
                  && ScreenLook(json: #"{"seen":"ViewController.swift 42행에서 오류\n빨간 줄","situation":"","needs_help":false,"confidence":10,"kind":"none","helper":"sonnet","day_title":"","note_title":"","note":""}"#)?.seen == "ViewController.swift 42행에서 오류 빨간 줄")
            let tools = AssistantPrompt.helpTools.compactMap { $0["name"] as? String }
            let models = ((AssistantPrompt.helpTools.first { $0["name"] as? String == "switch_model" }?["input_schema"] as? [String: Any])?["properties"] as? [String: Any])?["model"] as? [String: Any]
            check("도울 때 쓰는 도구에 listen", tools.contains("listen") && tools.contains("look_at_screen") && models?["enum"] as? [String] == ["sonnet", "opus", "fable"])

            var words = AssistantPrompt.LiveWords(seen: [(start, "Xcode에서 ContentView.swift를 고치는 중"), (start.addingTimeInterval(12), "빌드 오류 2개가 뜸")], screen: "한 부분만 바뀜", heard: "소리 (지난 12초): 말소리(대부분)", listening: true)
            let text = AssistantPrompt.lookText(scene: ScreenScene(appName: "Xcode", bundleID: "com.apple.dt.Xcode", windowTitle: "ContentView.swift"), trigger: .routine, idle: 3, switches: 0, now: start.addingTimeInterval(24), day: nil, offers: [], live: words)
            check("함께 가는 글: 직전에 본 것 · 화면이 어떻게 바뀌었는지 · 소리", text.contains("본 이유: 화면이 달라짐") && text.contains("지난번에 본 뒤로 화면: 한 부분만 바뀜") && text.contains("직전에 본 것") && text.contains("빌드 오류 2개가 뜸") && text.contains("소리 (지난 12초)"))
            words.heard = nil
            let quiet = AssistantPrompt.lookText(scene: ScreenScene(appName: "Xcode"), trigger: .heard, idle: 3, switches: 0, now: start, day: nil, offers: [], live: words)
            let photo = AssistantPrompt.lookText(scene: ScreenScene(appName: "Xcode"), trigger: .routine, idle: 3, switches: 0, now: start, day: nil, offers: [])
            check("조용할 때와 예전 방식", quiet.contains("소리: 조용함") && quiet.contains("소리가 이어지고") && photo.contains("평소처럼 훑어보기") && !photo.contains("소리") && !photo.contains("직전에 본 것"))
            check("화면이 어떻게 바뀌었는지 한마디", AssistantCenter.words(for: FeedMind.Plan(shape: .patch(.zero), change: FeedChange(cells: 9, share: 0.004, box: nil))) == "한 부분만 바뀜"
                  && AssistantCenter.words(for: FeedMind.Plan(shape: .full, earlier: [1], change: FeedChange(cells: 2000, share: 0.8, box: nil), steady: true)) == "장면이 바뀜 · 쉬지 않고 움직이는 중 (영상이나 스크롤) · 그사이 다른 화면이 1번 지나감"
                  && AssistantCenter.words(for: FeedMind.Plan(shape: .same)) == "그대로")
            var behind = ScreenScene(appName: "메모", bundleID: "com.apple.Notes", windowTitle: "숙제")
            behind.privateBehind = true
            check("시크릿 창이 뒤에만 떠 있어도 안 봄", behind.isPrivateWindow && !ScreenScene(appName: "메모", windowTitle: "숙제").isPrivateWindow)

            // What a look costs, by the list prices: the words of the request (~2,300 tokens, mostly read from the
            // cache), the pictures, and ~350 tokens of answer and thinking.
            func cost(_ model: AssistantModel, pictures: Int) -> Double { AssistantUsage(input: 500 + pictures, cacheWrite: 0, cacheRead: 1800, output: 350).dollars(model) }
            let patch = cost(.haiku, pictures: 700), whole = cost(.haiku, pictures: 1768), old = cost(.sonnet, pictures: 1768)
            check("Haiku로 한 번 보는 값이 Sonnet의 1/15 아래", whole * 15 < old && patch < whole, String(format: "바뀐 부분 $%.5f · 전체 $%.5f · Sonnet 전체 $%.4f", patch, whole, old))
            print(String(format: "  · 10초마다 쉬지 않고 한 시간(360번, 전체 1/9): $%.2f — Sonnet으로 3분마다 한 장(20번): $%.2f", (patch * 8 + whole) / 9 * 360, old * 20))
        }
        print("assistant feed probe: \(passed) passed, \(failed) failed")
    }
}
