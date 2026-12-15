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
        let short = NotchTitleStage.widths(title: "Alpha", artist: "One")
        let long = NotchTitleStage.widths(title: String(repeating: "A very long song title ", count: 4), artist: String(repeating: "An orchestra with a long name ", count: 3))
        let solo = NotchTitleStage.widths(title: "Alpha", artist: "")
        check("짧은 제목: 글자만큼만", short.left > 60 && short.left < 100 && short.right > 30 && short.right < 60, String(format: "%.0f + %.0f pt", short.left, short.right))
        check("긴 제목 · 가수: 정해 둔 길이에서 잘림", long.left == NotchTitleStage.wing && long.right == 10 + NotchTitleStage.artistLimit + 12, String(format: "%.0f + %.0f pt (창이 내주는 자리 %.0f)", long.left, long.right, NotchTitleStage.wing))
        check("가수가 없으면 오른쪽은 둥근 끝만", solo.right == 14, String(format: "%.0f pt", solo.right))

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
            ("긴 제목은 … 으로", "Paper Lanterns (Live at the Harbor, Remastered 2024 Edition)", "The Quiet Arcade & The Harbor City Philharmonic Orchestra", cover(NSColor(srgbRed: 0.45, green: 0.10, blue: 0.40, alpha: 1), NSColor(srgbRed: 1.0, green: 0.45, blue: 0.75, alpha: 1)), true, false),
            ("가수 없음 · 커버 없음 (브라우저 영상 등)", "🎧 Study with me — 2 hours", "", nil, true, false),
            ("닫힌 모습 (창이 사라지기 직전)", "Midnight Drive", "Neon Skyline", nil, false, true),
        ]
        let notch = CGSize(width: 185, height: 32)
        let width = notch.width + NotchTitleStage.wing * 2 + 40, row: CGFloat = 78
        let scale: CGFloat = 2
        let size = CGSize(width: width, height: row * CGFloat(songs.count))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return print("notch title probe: no bitmap") }
        rep.size = size
        guard let graphics = NSGraphicsContext(bitmapImageRep: rep) else { return print("notch title probe: no context") }
        let context = graphics.cgContext
        NSGraphicsContext.current = graphics
        var drawn = 0
        for (index, song) in songs.enumerated() {
            let origin = CGPoint(x: 0, y: size.height - CGFloat(index + 1) * row)
            context.setFillColor(song.light ? CGColor(gray: 0.93, alpha: 1) : CGColor(gray: 0.16, alpha: 1))
            context.fill(CGRect(origin: origin, size: CGSize(width: width, height: row)))
            let bar = CGRect(x: 0, y: origin.y + row - notch.height, width: width, height: notch.height)
            context.setFillColor(song.light ? CGColor(gray: 0.86, alpha: 1) : CGColor(gray: 0.24, alpha: 1))
            context.fill(bar)
            let stage = NotchTitleStage()
            stage.notch = notch
            stage.set(title: song.title, artist: song.artist, cover: song.cover)
            stage.open = song.open
            let renderer = ImageRenderer(content: NotchTitleView(stage: stage).frame(width: notch.width + NotchTitleStage.wing * 2, height: notch.height))
            renderer.scale = scale
            if let image = renderer.cgImage {
                context.draw(image, in: CGRect(x: 20, y: bar.minY, width: notch.width + NotchTitleStage.wing * 2, height: notch.height))
                drawn += 1
            }
            let text = NSAttributedString(string: String(format: "%@ · 왼쪽 %.0f pt + 오른쪽 %.0f pt", song.label, stage.left, stage.right),
                                          attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: song.light ? NSColor(white: 0.25, alpha: 1) : NSColor(white: 0.85, alpha: 1)])
            text.draw(at: CGPoint(x: (width - text.size().width) / 2, y: origin.y + 16))
        }
        NSGraphicsContext.current = nil
        guard let data = rep.representation(using: .png, properties: [:]) else { return print("notch title probe: no png") }
        try? data.write(to: URL(fileURLWithPath: path))
        print("notch title probe: sheet \(rep.pixelsWide) × \(rep.pixelsHigh) px, \(drawn) of \(songs.count) strips drawn → \(path)")
    }
}
