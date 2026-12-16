import AppKit
import SwiftUI

extension Probe {
    /// ATFM_PROBE_NOTCHTITLE: the song title beside the notch, on made-up songs. Nothing that is really playing is
    /// looked at and no window is put up. With a file name, a sheet of the strip.
    @MainActor
    static func probeNotchTitle(_ mode: String) {
        typealias Song = NotchTitlePlan.Song
        var failures = 0
        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            print("    \(ok ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : " — \(detail)")")
            if !ok { failures += 1 }
        }
        let a = Song(title: "Alpha", artist: "One", isPlaying: true)
        let b = Song(title: "Beta", artist: "Two", isPlaying: true)
        func paused(_ song: Song) -> Song { Song(title: song.title, artist: song.artist, isPlaying: false) }

        print("notch title probe: 언제 보여 주나")
        var plan = NotchTitlePlan()
        check("ATFM을 켰을 때 이미 나오던 곡: 기억만", plan.next(song: a, armed: false) == .remember)
        check("같은 곡의 다음 보고(재생 위치 등): 없음", plan.next(song: a, armed: true) == .nothing)
        check("다른 곡이 시작됨: 보여 줌", plan.next(song: b, armed: true) == .show)
        check("일시정지: 없음", plan.next(song: paused(b), armed: true) == .nothing)
        check("다시 재생: 없음", plan.next(song: b, armed: true) == .nothing)
        check("멈춘 채로 다음 곡으로 넘김: 아직 없음", plan.next(song: paused(a), armed: true) == .nothing)
        check("그 곡이 재생되기 시작: 보여 줌", plan.next(song: a, armed: true) == .show)
        check("재생 정보가 잠깐 사라짐: 없음", plan.next(song: nil, armed: true) == .nothing)
        check("같은 곡이 다시 나타남: 없음", plan.next(song: a, armed: true) == .nothing)
        check("제목이 빈 보고: 없음", plan.next(song: Song(title: "", artist: "One", isPlaying: true), armed: true) == .nothing)
        check("제목은 같고 가수가 다름: 보여 줌", plan.next(song: Song(title: "Alpha", artist: "Three", isPlaying: true), armed: true) == .show)
        var fresh = NotchTitlePlan()
        fresh.remember(b)
        check("스위치를 켠 순간 나오던 곡: 없음, 다음 곡부터", fresh.next(song: b, armed: true) == .nothing && fresh.next(song: a, armed: true) == .show)
        var empty = NotchTitlePlan()
        check("아무것도 안 나오다가 첫 곡: 보여 줌", empty.next(song: nil, armed: true) == .nothing && empty.next(song: a, armed: true) == .show)

        print("notch title probe: 양옆 너비")
        let longTitle = String(repeating: "A very long song title ", count: 4), longArtist = String(repeating: "An orchestra with a long name ", count: 3)
        let short = NotchTitleStage.side(title: "Alpha", artist: "One")
        let long = NotchTitleStage.side(title: longTitle, artist: longArtist)
        let byArtist = NotchTitleStage.side(title: "Alpha", artist: longArtist)
        let solo = NotchTitleStage.side(title: "Alpha", artist: "")
        check("짧은 제목: 글자만큼만", short > 60 && short < 100, String(format: "양쪽 %.0f pt", short))
        check("제목이 길수록 넓어짐", NotchTitleStage.side(title: "Alpha Beta Gamma", artist: "One") > short)
        check("긴 제목 · 가수: 정해 둔 길이에서 잘림", long == NotchTitleStage.wing, String(format: "양쪽 %.0f pt (창이 내주는 자리 %.0f)", long, NotchTitleStage.wing))
        check("가수가 더 길면 가수에 맞춤", byArtist == 10 + NotchTitleStage.artistLimit + 12, String(format: "양쪽 %.0f pt", byArtist))
        check("가수가 없으면 커버 | 제목", solo > 40 && solo < short, String(format: "양쪽 %.0f pt", solo))
        for (name, title, artist) in [("짧은 제목", "Alpha", "One"), ("긴 제목 · 짧은 가수", longTitle, "One"), ("짧은 제목 · 긴 가수", "Alpha", longArtist), ("가수 없음", "Alpha Beta", "")] {
            let drawn = notchTitleSpan(title: title, artist: artist)
            check("그린 모양이 노치 한가운데 — \(name)", drawn.map { abs($0.left - $0.right) <= 0.5 && abs($0.left - NotchTitleStage.side(title: title, artist: artist)) <= 1 } ?? false,
                  drawn.map { String(format: "왼쪽 %.1f · 오른쪽 %.1f pt", $0.left, $0.right) } ?? "못 그림")
        }

        print("notch title probe: 비주얼라이저가 같이 넓어지기")
        let housing = NotchGeometry(rect: CGRect(x: 771, y: 1085, width: 185, height: 32), screenFrame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
        let count = max(9, Int(housing.outlineLength / 5) | 1), pitch = housing.outlineLength / CGFloat(count - 1)
        let before = housing.samples(count: count, origin: .zero), rest = housing.samples(pitch: pitch, origin: .zero)
        let moved = zip(before, rest).map { hypot($0.point.x - $1.point.x, $0.point.y - $1.point.y) }.max() ?? 99
        check("평소 막대 자리는 전과 같음", before.count == rest.count && moved < 0.001, "\(rest.count)개")
        var uneven = 0.0, lopsided = 0.0, offTop = 0.0
        var counts: [Int] = []
        for width in stride(from: CGFloat(0), through: NotchOverlayView.widest, by: 3.7) {
            let wide = housing.widened(by: width), points = wide.samples(pitch: pitch, origin: CGPoint(x: -width, y: 0))
            counts.append(points.count)
            let gaps = zip(points, points.dropFirst()).map { hypot($1.point.x - $0.point.x, $1.point.y - $0.point.y) }
            uneven = max(uneven, Double((gaps.max() ?? 99) - pitch))
            for (a, b) in zip(points, points.reversed()) { lopsided = max(lopsided, Double(max(abs(a.point.x + b.point.x - 185), abs(a.point.y - b.point.y)))) }
            offTop = max(offTop, Double(max(32 - points[0].point.y, abs(points[0].point.x + width))))
        }
        check("넓어지는 내내 좌우 대칭", lopsided < 0.001)
        check("넓어지는 내내 막대 간격은 그대로(개수만 늘어남)", uneven < 0.01 && counts.first == count && counts == counts.sorted(), "\(counts.first ?? 0) → \(counts.last ?? 0)개")
        check("양 끝은 늘 화면 맨 위", offTop < 0.001)
        let out = NotchStretch().next(to: 134, .open, at: 10)
        check("펼침: 0에서 시작해 제자리에 멈춤", out.width(at: 10) == 0 && out.width(at: 11) == 134 && out.width(at: 10.15) > 40 && out.width(at: 10.15) < 134,
              [0.05, 0.1, 0.2, 0.3, 0.42].map { String(format: "%.2f초 %.0f", $0, out.width(at: 10 + $0)) }.joined(separator: " · "))
        check("살짝 넘쳤다 돌아오는 폭은 2 pt 안쪽", stride(from: 10.0, through: 11.2, by: 0.01).allSatisfy { out.width(at: $0) < 136 })
        let back = out.next(to: 0, .close, at: 10.1)
        check("펼치는 도중에 닫힘: 그 자리에서 이어서", abs(back.width(at: 10.1) - out.width(at: 10.1)) < 0.001 && back.width(at: 10.1 + NotchTitle.closeTime) == 0)
        check("동작 줄이기: 바로", NotchStretch().next(to: 90, .jump, at: 5).width(at: 5) == 90)
        let bars = NotchOverlayView(frame: NSRect(x: 0, y: 0, width: 185 + 2 * (NotchOverlayView.margin + NotchOverlayView.widest), height: 32 + NotchOverlayView.margin))
        bars.configure(geometry: housing, origin: CGPoint(x: NotchOverlayView.margin + NotchOverlayView.widest, y: NotchOverlayView.margin), look: .bars, color: .white, rainbow: false, scale: 1)
        func shown(_ width: CGFloat) -> (bars: Int, left: CGFloat, right: CGFloat) {
            bars.pull(to: width)
            for step in 0..<40 { bars.advance(spectrum: NotchVisualizer.demoSpectrum(at: 1 + Double(step) / 60), dt: 1.0 / 60) }
            return bars.debugShownBars()
        }
        let closed = shown(0), opened = shown(134), again = shown(0)
        check("레이어로도 같이 벌어졌다 돌아옴", opened.bars > closed.bars * 2 && again.bars == closed.bars && abs(opened.left + opened.right) < 0.1
              && abs((opened.right - closed.right) - 134) < 0.1 && again.right == closed.right,
              String(format: "막대 %d → %d → %d개 · 노치 가운데에서 %.0f → %.0f → %.0f pt", closed.bars, opened.bars, again.bars, closed.right, opened.right, again.right))

        print("notch title probe: 모델 (재생 정보 없이)")
        let model = NotchTitle(nowPlaying: nil, notch: nil, follows: false, enabled: false)
        model.start(armedAfter: 0)
        let saved = UserDefaults.standard.object(forKey: "notchTitleEnabled") as? Bool
        model.setEnabled(true)
        check("테스트 실행은 실제 재생 정보를 따라가지 않음", !model.isShowing && model.debugShown == 0)
        if NotchGeometry.current() != nil {
            model.preview()
            check("미리 보기: 가짜 곡으로 한 번", model.isShowing && model.debugShown == 1 && model.stage.title == "곡 제목")
            model.setEnabled(false)
            check("끄면 바로 닫힘", !model.isShowing && !model.stage.open)
        } else {
            print("    SKIP 노치가 있는 화면이 없어서 미리 보기는 건너뜀")
        }
        check("테스트 실행은 설정을 저장하지 않음", (UserDefaults.standard.object(forKey: "notchTitleEnabled") as? Bool) == saved)
        model.shutdown()

        if mode.hasSuffix(".png") { notchTitleSheet(to: mode) }
        print(failures == 0 ? "notch title probe: PASS" : "notch title probe: FAIL (\(failures))")
    }

    /// How far the drawn strip reaches past the housing on each side, measured on its pixels.
    @MainActor
    private static func notchTitleSpan(title: String, artist: String) -> (left: CGFloat, right: CGFloat)? {
        let stage = NotchTitleStage()
        stage.notch = CGSize(width: 185, height: 32)
        stage.set(title: title, artist: artist, cover: nil)
        stage.open = true
        let scale: CGFloat = 2, total = stage.notch.width + NotchTitleStage.wing * 2
        let renderer = ImageRenderer(content: NotchTitleView(stage: stage).frame(width: total, height: stage.notch.height))
        renderer.scale = scale
        guard let image = renderer.cgImage else { return nil }
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        // Any row but the last few: the bottom corners are rounded.
        let row = height / 2
        let solid = (0..<width).filter { pixels[(row * width + $0) * 4 + 3] > 127 }
        guard let first = solid.first, let last = solid.last else { return nil }
        let middle = CGFloat(width) / 2, half = stage.notch.width / 2
        return ((middle - CGFloat(first)) / scale - half, (CGFloat(last + 1) - middle) / scale - half)
    }

    /// The strip with made-up songs, as SwiftUI draws it (no window): a menu bar row behind, the housing in front.
    @MainActor
    private static func notchTitleSheet(to path: String) {
        func cover(_ a: NSColor, _ b: NSColor) -> NSImage {
            NSImage(size: NSSize(width: 120, height: 120), flipped: false) { rect in
                NSGradient(colors: [a, b])?.draw(in: rect, angle: 50)
                NSColor.white.withAlphaComponent(0.8).setFill()
                NSBezierPath(ovalIn: NSRect(x: 70, y: 20, width: 34, height: 34)).fill()
                return true
            }
        }
        let songs: [(label: String, title: String, artist: String, cover: NSImage?, open: Bool, light: Bool)] = [
            ("펼쳐진 모습", "Midnight Drive", "Neon Skyline", cover(NSColor(srgbRed: 0.16, green: 0.20, blue: 0.55, alpha: 1), NSColor(srgbRed: 0.98, green: 0.55, blue: 0.35, alpha: 1)), true, true),
            ("한글 제목", "겨울밤의 산책", "달빛 정류장", cover(NSColor(srgbRed: 0.05, green: 0.30, blue: 0.22, alpha: 1), NSColor(srgbRed: 0.25, green: 0.85, blue: 0.50, alpha: 1)), true, true),
            ("짧은 제목 · 긴 가수", "Ember", "The Quiet Arcade Orchestra", cover(NSColor(srgbRed: 0.50, green: 0.18, blue: 0.05, alpha: 1), NSColor(srgbRed: 1.0, green: 0.70, blue: 0.20, alpha: 1)), true, true),
            ("긴 제목 · 짧은 가수", "Letters I Never Sent You", "Mio", cover(NSColor(srgbRed: 0.10, green: 0.15, blue: 0.35, alpha: 1), NSColor(srgbRed: 0.35, green: 0.75, blue: 1.0, alpha: 1)), true, false),
            ("긴 제목은 … 으로", "Paper Lanterns (Live at the Harbor, Remastered 2024 Edition)", "The Quiet Arcade & The Harbor City Philharmonic Orchestra", cover(NSColor(srgbRed: 0.45, green: 0.10, blue: 0.40, alpha: 1), NSColor(srgbRed: 1.0, green: 0.45, blue: 0.75, alpha: 1)), true, false),
            ("가수 없음 · 커버 없음 (브라우저 영상 등)", "🎧 Study with me — 2 hours", "", nil, true, false),
            ("닫힌 모습 (창이 사라지기 직전)", "Midnight Drive", "Neon Skyline", nil, false, true),
        ]
        // With the visualizer (the silent demo, painted by its view) around the strip: looks and widths.
        let around: [Int: (look: NotchOverlayView.Look, rainbow: Bool, name: String)] = [
            0: (.bars, false, "막대"), 1: (.wave, false, "물결"), 3: (.bars, true, "막대 무지개"), 4: (.wave, true, "물결 무지개"), 6: (.bars, false, "막대, 닫힌 뒤"),
        ]
        let notch = CGSize(width: 185, height: 32)
        let width = notch.width + (NotchTitleStage.wing + NotchOverlayView.margin) * 2
        let plain: CGFloat = 70, tall: CGFloat = 102
        let height = songs.indices.reduce(0) { $0 + plain + (around[$1] == nil ? 0 : tall) }
        let scale: CGFloat = 2
        let size = CGSize(width: width, height: height)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return print("notch title probe: no bitmap") }
        rep.size = size
        guard let graphics = NSGraphicsContext(bitmapImageRep: rep) else { return print("notch title probe: no context") }
        let context = graphics.cgContext
        NSGraphicsContext.current = graphics
        var drawn = 0, top = size.height
        for (index, song) in songs.enumerated() {
            for visualizer in [false, true] where !visualizer || around[index] != nil {
                let row = visualizer ? tall : plain
                top -= row
                context.setFillColor(song.light ? CGColor(gray: 0.93, alpha: 1) : CGColor(gray: 0.16, alpha: 1))
                context.fill(CGRect(x: 0, y: top, width: width, height: row))
                let bar = CGRect(x: 0, y: top + row - notch.height, width: width, height: notch.height)
                context.setFillColor(song.light ? CGColor(gray: 0.86, alpha: 1) : CGColor(gray: 0.24, alpha: 1))
                context.fill(bar)
                let stage = NotchTitleStage()
                stage.notch = notch
                stage.set(title: song.title, artist: song.artist, cover: song.cover)
                stage.open = song.open
                if visualizer, let around = around[index] {
                    let margin = NotchOverlayView.margin
                    let view = NotchOverlayView(frame: NSRect(x: 0, y: 0, width: width, height: notch.height + margin))
                    let paint = song.cover.flatMap { ArtworkColor.dominant(of: $0) } ?? NotchVisualizer.swatches[0].color
                    view.configure(geometry: NotchGeometry(rect: CGRect(origin: .zero, size: notch), screenFrame: .zero), origin: CGPoint(x: margin + NotchOverlayView.widest, y: margin),
                                   look: around.look, color: CGColor(srgbRed: paint.r, green: paint.g, blue: paint.b, alpha: 1), rainbow: around.rainbow, scale: 1)
                    view.pull(to: song.open ? stage.side : 0)
                    for step in 0..<60 { view.advance(spectrum: NotchVisualizer.demoSpectrum(at: 0.6 + Double(step) / 60), dt: 1.0 / 60) }
                    view.picture(pixels: scale)?.draw(in: NSRect(x: 0, y: bar.minY - margin, width: width, height: notch.height + margin), from: .zero, operation: .sourceOver,
                                                      fraction: 1, respectFlipped: false, hints: nil)
                }
                let renderer = ImageRenderer(content: NotchTitleView(stage: stage).frame(width: notch.width + NotchTitleStage.wing * 2, height: notch.height))
                renderer.scale = scale
                if let image = renderer.cgImage {
                    context.draw(image, in: CGRect(x: NotchOverlayView.margin, y: bar.minY, width: notch.width + NotchTitleStage.wing * 2, height: notch.height))
                    drawn += 1
                }
                let label = song.label + (visualizer ? " · 비주얼라이저(\(around[index]?.name ?? ""))" : "")
                let text = NSAttributedString(string: String(format: "%@ · 양쪽 %.0f pt", label, song.open ? stage.side : 0),
                                              attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: song.light ? NSColor(white: 0.25, alpha: 1) : NSColor(white: 0.85, alpha: 1)])
                text.draw(at: CGPoint(x: (width - text.size().width) / 2, y: top + 10))
            }
        }
        NSGraphicsContext.current = nil
        guard let data = rep.representation(using: .png, properties: [:]) else { return print("notch title probe: no png") }
        try? data.write(to: URL(fileURLWithPath: path))
        print("notch title probe: sheet \(rep.pixelsWide) × \(rep.pixelsHigh) px, \(drawn) of \(songs.count + around.count) strips drawn → \(path)")
    }
}
