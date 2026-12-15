import AppKit

extension Probe {
    /// ATFM_PROBE_NOTCHPROGRESS: the line around the notch, on made-up times. No window is put up, no calendar
    /// is read and no timer of the app is started. With a file name, a sheet of the line at several moments.
    @MainActor
    static func probeNotchProgress(_ mode: String) {
        typealias Plan = NotchProgressPlan
        typealias Segment = SchoolTimeline.Segment
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print("    \(ok ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : " — \(detail)")")
            if !ok { failures += 1 }
        }
        func near(_ a: Double?, _ b: Double, _ slack: Double = 0.001) -> Bool { a.map { abs($0 - b) <= slack } ?? false }
        let base = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 2))!
        func at(_ hour: Int, _ minute: Int, _ second: Int = 0) -> Date { base.addingTimeInterval(Double(hour * 3600 + minute * 60 + second)) }
        func segment(_ kind: Segment.Kind, _ title: String, _ from: Date, _ to: Date) -> Segment {
            Segment(kind: kind, title: title, start: from, end: to, isBlock: kind == .lesson)
        }
        // A made-up day: before school · lesson · break · lesson · lunch · lesson · free · lesson · tail.
        let day = [
            segment(.beforeSchool, "", at(8, 0), at(8, 30)),
            segment(.lesson, "Alpha", at(8, 30), at(9, 20)),
            segment(.breakTime, "쉬는시간", at(9, 20), at(9, 40)),
            segment(.lesson, "Beta", at(9, 40), at(10, 30)),
            segment(.lunch, "점심", at(10, 30), at(11, 30)),
            segment(.lesson, "Gamma", at(11, 30), at(12, 20)),
            segment(.free, "", at(12, 20), at(13, 30)),
            segment(.lesson, "Delta", at(13, 30), at(14, 20)),
            segment(.tail, "", at(14, 20), at(15, 0)),
        ]
        func show(_ pick: Plan.Pick, _ now: Date) -> String {
            guard let showing = pick.showing else { return "nothing · next look \(pick.nextLook.map { String(format: "in %.0f s", $0.timeIntervalSince(now)) } ?? "never")" }
            return String(format: "%@ %.3f left%@ · next look %@", "\(showing.kind)", showing.remaining(at: now), showing.frozen != nil ? " (paused)" : "",
                          pick.nextLook.map { String(format: "in %.0f s", $0.timeIntervalSince(now)) } ?? "never")
        }

        print("notch progress probe: 무엇을 보여 주나")
        var now = at(7, 0)
        var pick = Plan.pick(now: now, countdown: nil, segments: day)
        check("등교 전: 없음, 첫 수업 때 다시 봄", pick.showing == nil && pick.nextLook == at(8, 30), show(pick, now))
        now = at(8, 10)
        pick = Plan.pick(now: now, countdown: nil, segments: day)
        check("수업 전 대기 시간: 없음", pick.showing == nil && pick.nextLook == at(8, 30), show(pick, now))
        now = at(8, 30)
        pick = Plan.pick(now: now, countdown: nil, segments: day)
        check("수업이 시작한 순간: 꽉 찬 선", pick.showing?.kind == .lesson && near(pick.showing?.remaining(at: now), 1) && pick.nextLook == at(9, 20), show(pick, now))
        now = at(8, 55)
        pick = Plan.pick(now: now, countdown: nil, segments: day)
        check("수업 절반: 0.5", pick.showing?.kind == .lesson && pick.showing?.title == "Alpha" && near(pick.showing?.remaining(at: now), 0.5), show(pick, now))
        now = at(9, 19, 30)
        pick = Plan.pick(now: now, countdown: nil, segments: day)
        check("끝나기 30초 전: 0.01", near(pick.showing?.remaining(at: now), 0.01), show(pick, now))
        now = at(9, 20)
        pick = Plan.pick(now: now, countdown: nil, segments: day)
        check("수업이 끝난 순간: 쉬는시간으로, 다시 꽉 참", pick.showing?.kind == .breakTime && near(pick.showing?.remaining(at: now), 1) && pick.nextLook == at(9, 40), show(pick, now))
        now = at(11, 0)
        pick = Plan.pick(now: now, countdown: nil, segments: day)
        check("점심: 0.5", pick.showing?.kind == .lunch && near(pick.showing?.remaining(at: now), 0.5), show(pick, now))
        now = at(12, 40)
        pick = Plan.pick(now: now, countdown: nil, segments: day)
        check("긴 빈 시간: 없음, 다음 수업 때 다시 봄", pick.showing == nil && pick.nextLook == at(13, 30), show(pick, now))
        now = at(14, 30)
        pick = Plan.pick(now: now, countdown: nil, segments: day)
        check("마지막 수업 뒤: 없음, 다시 볼 일 없음", pick.showing == nil && pick.nextLook == nil, show(pick, now))
        pick = Plan.pick(now: now, countdown: nil, segments: [segment(.plain, "", at(8, 0), at(15, 0))])
        check("일정을 모르는 날: 없음", pick.showing == nil && pick.nextLook == nil, show(pick, now))

        print("notch progress probe: 타이머")
        now = at(8, 55)
        pick = Plan.pick(now: now, countdown: Plan.Countdown(remaining: 60, duration: 300), segments: day)
        check("도는 타이머가 수업보다 먼저", pick.showing?.kind == .timer && near(pick.showing?.remaining(at: now), 0.2) && pick.nextLook == now.addingTimeInterval(60), show(pick, now))
        pick = Plan.pick(now: now, countdown: Plan.Countdown(remaining: 0, duration: 300), segments: day)
        check("끝난 타이머: 수업으로 돌아감", pick.showing?.kind == .lesson, show(pick, now))
        pick = Plan.pick(now: now, countdown: Plan.Countdown(paused: 100, duration: 300), segments: day)
        check("일시정지한 타이머: 수업이 먼저", pick.showing?.kind == .lesson, show(pick, now))
        now = at(12, 40)
        pick = Plan.pick(now: now, countdown: Plan.Countdown(paused: 100, duration: 300), segments: day)
        check("수업이 없으면 일시정지한 타이머가 멈춘 채로", pick.showing?.kind == .timer && pick.showing?.frozen != nil && near(pick.showing?.remaining(at: now), 1.0 / 3)
              && near(pick.showing?.remaining(at: now.addingTimeInterval(500)), 1.0 / 3) && pick.nextLook == at(13, 30), show(pick, now))
        pick = Plan.pick(now: now, countdown: Plan.Countdown(remaining: 360, duration: 300), segments: [])
        check("+1분으로 처음보다 길어진 타이머: 꽉 찬 선에서 멈춰 있다가 줄어듦", near(pick.showing?.remaining(at: now), 1) && near(pick.showing?.remaining(at: now.addingTimeInterval(210)), 0.5), show(pick, now))
        pick = Plan.pick(now: now, countdown: Plan.Countdown(duration: 300), segments: [])
        check("맞춰만 둔 타이머: 없음", pick.showing == nil && pick.nextLook == nil, show(pick, now))
        pick = Plan.pick(now: at(8, 55), countdown: nil, segments: [])
        check("둘 다 끔: 없음", pick.showing == nil && pick.nextLook == nil)

        print("notch progress probe: 선이 얼마나 자주 움직이나 (둘레 240 pt · 2배 화면)")
        func step(_ seconds: Double) -> Double {
            NotchProgressShowing(kind: .lesson, title: "", start: base, end: base.addingTimeInterval(seconds)).step(length: 240, pixels: 2)
        }
        check("50분 수업: 12.5초에 한 번", near(step(3000), 12.5), String(format: "%.2f s → 한 시간에 %d번", step(3000), Int(3600 / step(3000))))
        check("5분 타이머: 1.25초에 한 번", near(step(300), 1.25), String(format: "%.2f s", step(300)))
        check("1분 타이머: 0.5초보다 잦지 않음", near(step(60), 0.5), String(format: "%.2f s", step(60)))
        check("3시간: 30초보다 뜸하지 않음", near(step(10800), 30), String(format: "%.2f s", step(10800)))
        check("일시정지: 움직일 일 없음", near(NotchProgressShowing(kind: .timer, title: "", start: base, end: base, frozen: 0.4).step(length: 240, pixels: 2), 30))
        let ends = [1.0, 0.5, 0.0].map { NotchProgressView.stroke(for: CGFloat($0)) }
        check("양 끝에서 가운데로 줄어듦", ends[0] == (0, 1) && ends[1] == (0.25, 0.75) && ends[2] == (0.5, 0.5), ends.map { String(format: "%.2f…%.2f", $0.start, $0.end) }.joined(separator: " · "))

        print("notch progress probe: 모델 (창 없이)")
        if NotchGeometry.current() == nil {
            print("    SKIP 노치가 있는 화면이 없어서 건너뜀")
        } else {
            var clock = at(8, 55)
            var timer: Plan.Countdown? = nil
            let keys = ["notchProgressEnabled", "notchProgressSchool", "notchProgressTimer"]
            let before = keys.map { UserDefaults.standard.object(forKey: $0) as? Bool }
            let model = NotchProgress(notch: nil, day: { (clock, day) }, countdown: { timer }, enabled: false)
            model.start()
            check("꺼져 있으면 아무것도 없음", model.showing == nil && model.debugWait == nil)
            model.setEnabled(true)
            let length = Double(NotchGeometry.current()?.geometry.outlineLength ?? 0)
            check("켜면 지금 수업", model.showing?.kind == .lesson && near(model.debugWait, 2 * 3000 / (length * 2), 0.01), String(format: "다음 걸음 %.2f s 뒤 · 둘레 %.1f pt", model.debugWait ?? -1, length))
            clock = at(9, 19, 58)
            model.sync(why: "probe")
            check("끝나기 직전: 끝나는 순간에 맞춰 다시 봄", near(model.debugWait, 2.02, 0.001), String(format: "%.2f s 뒤", model.debugWait ?? -1))
            timer = Plan.Countdown(remaining: 90, duration: 120)
            model.sync(why: "probe")
            check("타이머를 켜면 타이머", model.showing?.kind == .timer && near(model.debugWait, 0.5, 0.01), String(format: "다음 걸음 %.2f s 뒤", model.debugWait ?? -1))
            model.setShowsTimer(false)
            check("타이머 체크를 끄면 수업으로", model.showing?.kind == .lesson, "\(model.showing.map { "\($0.kind)" } ?? "nothing")")
            clock = at(9, 25)
            model.sync(why: "probe")
            check("수업이 끝나면 쉬는시간", model.showing?.kind == .breakTime && near(model.showing?.remaining(at: clock), 0.75), "\(model.showing.map { "\($0.kind)" } ?? "nothing")")
            model.setShowsSchool(false)
            check("둘 다 끄면 없음", model.showing == nil && model.debugWait == nil)
            model.setShowsTimer(true)
            timer = Plan.Countdown(paused: 30, duration: 120)
            model.sync(why: "probe")
            check("일시정지한 타이머: 멈춘 채로, 타이머 없음", model.showing?.frozen != nil && model.debugWait == nil)
            model.setEnabled(false)
            check("끄면 없음", model.showing == nil && model.debugWait == nil)
            model.shutdown()
            check("테스트 실행은 설정을 저장하지 않음", keys.map { UserDefaults.standard.object(forKey: $0) as? Bool } == before)
        }

        if mode.hasSuffix(".png") { notchProgressSheet(to: mode) }
        print(failures == 0 ? "notch progress probe: PASS" : "notch progress probe: FAIL (\(failures))")
    }

    /// The line at several moments, around a made-up notch on a light and a dark menu bar.
    @MainActor
    private static func notchProgressSheet(to path: String) {
        let notch = CGSize(width: 185, height: 32)
        let geometry = NotchGeometry(rect: CGRect(origin: .zero, size: notch), screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982))
        let margin = NotchProgressView.margin
        let sky = CGColor(srgbRed: 0.30, green: 0.72, blue: 1, alpha: 1), pink = CGColor(srgbRed: 1, green: 0.42, blue: 0.70, alpha: 1)
        let tiles: [(label: String, fraction: CGFloat, dim: Bool, color: CGColor, rainbow: Bool, dark: Bool)] = [
            ("100% 남음", 1, false, sky, false, false), ("75%", 0.75, false, sky, false, false), ("50%", 0.5, false, sky, false, false), ("25%", 0.25, false, sky, false, false),
            ("5%", 0.05, false, sky, false, false), ("0% (끝)", 0, false, sky, false, false), ("일시정지 66%", 0.66, true, sky, false, false), ("무지개 80%", 0.8, false, sky, true, false),
            ("100% · 어두운 메뉴 막대", 1, false, pink, false, true), ("50%", 0.5, false, pink, false, true), ("일시정지 66%", 0.66, true, pink, false, true), ("무지개 40%", 0.4, false, pink, true, true),
        ]
        let columns = 4, scale: CGFloat = 3
        let tile = CGSize(width: notch.width + 90, height: notch.height + 44)
        let rows = (tiles.count + columns - 1) / columns
        let size = CGSize(width: tile.width * CGFloat(columns), height: tile.height * CGFloat(rows))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return print("notch progress probe: no bitmap") }
        rep.size = size
        guard let graphics = NSGraphicsContext(bitmapImageRep: rep) else { return print("notch progress probe: no context") }
        let context = graphics.cgContext
        NSGraphicsContext.current = graphics
        for (index, item) in tiles.enumerated() {
            let column = index % columns, row = index / columns
            let origin = CGPoint(x: CGFloat(column) * tile.width, y: size.height - CGFloat(row + 1) * tile.height)
            let bar = CGRect(x: origin.x, y: origin.y + tile.height - notch.height, width: tile.width, height: notch.height)       // the menu bar row
            context.setFillColor(item.dark ? CGColor(gray: 0.16, alpha: 1) : CGColor(gray: 0.93, alpha: 1))
            context.fill(CGRect(origin: origin, size: tile))
            context.setFillColor(item.dark ? CGColor(gray: 0.22, alpha: 1) : CGColor(gray: 0.86, alpha: 1))
            context.fill(bar)
            let corner = CGPoint(x: origin.x + (tile.width - notch.width) / 2, y: bar.minY)       // the notch's lower-left corner
            let view = NotchProgressView(frame: CGRect(x: 0, y: 0, width: notch.width + margin * 2, height: notch.height + margin))
            view.configure(geometry: geometry, origin: CGPoint(x: margin, y: margin), color: item.color, rainbow: item.rainbow)
            view.setShown(true, animated: false)
            view.set(fraction: item.fraction, dim: item.dim)
            context.saveGState()
            context.translateBy(x: corner.x - margin, y: corner.y - margin)
            view.draw(in: context)
            context.restoreGState()
            // The housing itself, on top: square at the top of the screen, round below.
            let housing = CGMutablePath()
            let r = geometry.cornerRadius
            housing.move(to: CGPoint(x: corner.x, y: corner.y + notch.height))
            housing.addLine(to: CGPoint(x: corner.x, y: corner.y + r))
            housing.addArc(center: CGPoint(x: corner.x + r, y: corner.y + r), radius: r, startAngle: .pi, endAngle: .pi * 1.5, clockwise: false)
            housing.addLine(to: CGPoint(x: corner.x + notch.width - r, y: corner.y))
            housing.addArc(center: CGPoint(x: corner.x + notch.width - r, y: corner.y + r), radius: r, startAngle: .pi * 1.5, endAngle: .pi * 2, clockwise: false)
            housing.addLine(to: CGPoint(x: corner.x + notch.width, y: corner.y + notch.height))
            housing.closeSubpath()
            context.addPath(housing)
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fillPath()
            let text = NSAttributedString(string: item.label, attributes: [.font: NSFont.systemFont(ofSize: 10, weight: .medium),
                                                                          .foregroundColor: item.dark ? NSColor(white: 0.85, alpha: 1) : NSColor(white: 0.25, alpha: 1)])
            text.draw(at: CGPoint(x: origin.x + (tile.width - text.size().width) / 2, y: origin.y + 10))
        }
        NSGraphicsContext.current = nil
        guard let data = rep.representation(using: .png, properties: [:]) else { return print("notch progress probe: no png") }
        try? data.write(to: URL(fileURLWithPath: path))
        print("notch progress probe: sheet \(rep.pixelsWide) × \(rep.pixelsHigh) px → \(path)")
    }
}
