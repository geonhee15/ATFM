import AppKit

extension Probe {
    /// ATFM_PROBE_BATTERY: the battery of the menu bar, on made-up levels. This Mac's own battery is not read and
    /// nothing is put in the menu bar. With a file name, a sheet of both styles on a dark and a light bar.
    @MainActor
    static func probeBattery(_ mode: String) {
        var passed = 0, failed = 0
        func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            if ok { passed += 1 } else { failed += 1 }
            print("  \(ok ? "✓" : "✗") \(name)\(ok ? "" : " — " + detail())")
        }
        func look(_ text: String, lowPower: Bool = false, style: BatteryStyle = .inside, colorful: Bool = true) -> BatteryLook {
            BatteryBar.look(BatteryBar.madeUp(text)!, lowPower: lowPower, style: style, colorful: colorful)
        }

        print("battery — what it says")
        check("on battery: no sign, the menu bar's own ink", look("49").power == .battery && look("49").tint == nil)
        check("charging: a bolt, and green", look("49,charging").power == .charging && look("49,charging").tint != nil)
        check("held by the charger: a plug, no colour", look("80,plugged").power == .plugged && look("80,plugged").tint == nil)
        check("red from 20% down, not at 21%", look("20").isLow && look("20").tint != nil && !look("21").isLow && look("21").tint == nil)
        check("7% on the charger is not a warning", !look("7,charging").isLow)
        check("Low Power Mode is its own colour", look("62", lowPower: true).tint != nil && look("62", lowPower: true).tint != look("62,charging").tint)
        check("low beats Low Power Mode", look("12", lowPower: true).tint == look("12").tint)
        check("without colours, never a colour", ["7", "49,charging", "80,plugged"].allSatisfy { look($0, lowPower: true, colorful: false).tint == nil })
        check("spoken: 충전 중", BatteryBar.words(look("49,charging")) == "배터리 49%, 충전 중", BatteryBar.words(look("49,charging")))
        check("spoken: 저전력 모드", BatteryBar.words(look("62", lowPower: true)) == "배터리 62%, 저전력 모드", BatteryBar.words(look("62", lowPower: true)))
        check("its place: just right of Wi-Fi, left of the input source", BatteryBar.Place.native(battery: nil, wifi: 311, input: 70) == 310)
        check("…where macOS's battery was dragged to, if it was", BatteryBar.Place.native(battery: 205, wifi: 311, input: 70) == 205)
        check("…next to the input source without Wi-Fi, and macOS's choice without either",
              BatteryBar.Place.native(battery: nil, wifi: nil, input: 70) == 71 && BatteryBar.Place.native(battery: nil, wifi: nil, input: nil) == nil)
        check("nothing without a battery", BatteryBar.madeUp("none") == nil && BatteryBar(scratch: true, sample: { nil }).look() == nil)

        print("battery — how it is drawn")
        check("same state, same look (nothing drawn again)", look("49") == look("49") && look("49") != look("48"))
        check("plain ink is a template, a colour is not", BatteryGlyph.image(look("49")).isTemplate && !BatteryGlyph.image(look("49,charging")).isTemplate)
        let widths = Set((0...100).flatMap { level in ["", ",charging", ",plugged"].map { BatteryGlyph.size(look("\(level)\($0)")).width } })
        check("안에 숫자: the width never changes", widths.count == 1, "\(widths)")
        let steps = Set((10...99).map { BatteryGlyph.size(look("\($0)", style: .beside)).width })
        check("나란히: two digits are always as wide", steps.count == 1, "\(steps)")
        check("it fits the menu bar", BatteryStyle.allCases.allSatisfy { BatteryGlyph.size(look("100", style: $0)).height <= NSStatusBar.system.thickness })

        // How far the fill reaches, read along the bottom, under the number (its left end is rounded off there).
        func filled(_ level: Int) -> Double {
            let look = look("\(level)", colorful: false), size = BatteryGlyph.size(look), scale = 4
            guard let context = Self.canvas(Int(size.width) * scale, Int(size.height) * scale) else { return -1 }
            context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            BatteryGlyph.draw(look, in: context, ink: CGColor(gray: 0, alpha: 1), onDark: false)
            guard let picture = context.makeImage() else { return -1 }
            let rep = NSBitmapImageRep(cgImage: picture)
            let row = rep.pixelsHigh - 5, end = 28 * scale
            return Double(((0..<end).last { (rep.colorAt(x: $0, y: row)?.alphaComponent ?? 0) > 0.8 } ?? -1) + 1) / Double(end)
        }
        let shares = [30, 50, 70, 90].map { ($0, filled($0)) }
        check("the fill is the percentage", shares.allSatisfy { abs($0.1 - Double($0.0) / 100) < 0.05 }, "\(shares)")

        print("battery — the settings of a scratch run")
        let before = ["batteryBarEnabled", "batteryBarStyle", "batteryBarColorful"].map { UserDefaults.standard.object(forKey: $0) as? NSObject }
        let bar = BatteryBar(scratch: true, sample: { BatteryBar.madeUp("49") })
        bar.refresh()
        bar.setStyle(.beside)
        bar.setColorful(false)
        check("they take effect", bar.look()?.style == .beside && bar.look()?.colorful == false)
        // Its menu, filled as it would be when it opens (nothing opens).
        let menu = NSMenu()
        bar.menuNeedsUpdate(menu)
        let titles = menu.items.map(\.title)
        check("the menu says how much and how long", titles.contains("배터리 49%") && titles.contains("배터리 · 4시간 54분 남음"), titles.joined(separator: " | "))
        check("…and marks the style in use", menu.items.filter { $0.state == .on }.map(\.title) == ["모양: 나란히"], titles.joined(separator: " | "))
        if let other = menu.items.first(where: { $0.title == "모양: 안에 숫자" }), let action = other.action { _ = bar.perform(action, with: other) }
        check("picking the other one takes it", bar.style == .inside)
        bar.menuNeedsUpdate(menu)
        check("opened again, nothing is there twice", menu.items.count == titles.count, "\(menu.items.count) / \(titles.count)")
        bar.setEnabled(false)
        check("off is off", !bar.isEnabled)
        bar.setEnabled(true)
        bar.shutdown()
        let after = ["batteryBarEnabled", "batteryBarStyle", "batteryBarColorful"].map { UserDefaults.standard.object(forKey: $0) as? NSObject }
        check("and leave the installed app's alone", before == after)
        print("battery: \(passed) passed, \(failed) failed")
        if mode != "1" { batterySheet(to: mode) }
    }

    private static func canvas(_ width: Int, _ height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    @MainActor
    private static func batterySheet(to path: String) {
        let states: [(String, BatteryStats, Bool)] = [("배터리 사용 중", "87", false), ("절반", "49", false), ("20% 이하", "12", false), ("충전 중", "49,charging", false),
                                                      ("전원 연결됨", "100,plugged", false), ("저전력 모드", "62", true)].map { ($0.0, BatteryBar.madeUp($0.1)!, $0.2) }
        let cell = CGSize(width: 120, height: 74), scale: CGFloat = 2, zoom: CGFloat = 1.6
        let size = CGSize(width: cell.width * CGFloat(states.count), height: cell.height * 4)
        guard let context = canvas(Int(size.width * scale), Int(size.height * scale)) else { return }
        context.scaleBy(x: scale, y: scale)
        for (row, (style, dark)) in [(BatteryStyle.inside, true), (.inside, false), (.beside, true), (.beside, false)].enumerated() {
            let band = CGRect(x: 0, y: size.height - cell.height * CGFloat(row + 1), width: size.width, height: cell.height)
            context.setFillColor(dark ? CGColor(srgbRed: 0.17, green: 0.19, blue: 0.24, alpha: 1) : CGColor(srgbRed: 0.90, green: 0.92, blue: 0.95, alpha: 1))
            context.fill(band)
            let ink = dark ? CGColor(gray: 1, alpha: 1) : CGColor(gray: 0, alpha: 0.88)
            for (column, state) in states.enumerated() {
                let look = BatteryBar.look(state.1, lowPower: state.2, style: style, colorful: true)
                let own = BatteryGlyph.size(look), middle = band.minX + cell.width * (CGFloat(column) + 0.5)
                // On a layer of its own: a number that is cut out shows the bar behind it.
                context.saveGState()
                context.translateBy(x: middle - own.width * zoom / 2, y: band.minY + 42 - own.height * zoom / 2)
                context.scaleBy(x: zoom, y: zoom)
                context.beginTransparencyLayer(auxiliaryInfo: nil)
                BatteryGlyph.draw(look, in: context, ink: ink, onDark: dark)
                context.endTransparencyLayer()
                context.restoreGState()
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
                let text = NSAttributedString(string: state.0, attributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: (dark ? NSColor.white : .black).withAlphaComponent(0.6)])
                text.draw(at: CGPoint(x: middle - text.size().width / 2, y: band.minY + 10))
                NSGraphicsContext.restoreGraphicsState()
            }
        }
        guard let image = context.makeImage(), let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return }
        do { try data.write(to: URL(fileURLWithPath: path)); print("battery: sheet written") } catch { print("battery: sheet not written") }
    }
}
