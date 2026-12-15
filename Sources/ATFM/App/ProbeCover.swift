import AppKit

extension Probe {
    /// ATFM_PROBE_COVER=1|<file.png>: the "적응" colour of the notch visualizer on made-up album covers — each
    /// cover goes through JPEG data and `NSImage`, as a real one does — with what is expected of it, how long
    /// it takes, and (with a file name) a sheet: the cover, and the bars and the wave in the colour taken from it.
    /// No track is read, no window is shown, nothing is played.
    @MainActor static func probeCover(_ mode: String) {
        struct Cover {
            let name: String
            let expect: String
            let passes: (RGBA?) -> Bool
            let draw: (CGContext, CGRect) -> Void
        }
        var seed: UInt64 = 0x2545F4914F6CDD1D
        func random() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 33) / Double(1 << 31)
        }
        func fill(_ context: CGContext, _ rect: CGRect, _ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) {
            context.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: a))
            context.fill(rect)
        }
        func near(_ hue: Double, _ centre: Double, _ within: Double) -> Bool {
            let d = abs(hue - centre).truncatingRemainder(dividingBy: 360)
            return min(d, 360 - d) <= within
        }
        func hue(_ centre: Double, within: Double = 15) -> (RGBA?) -> Bool {
            { color in
                guard let color else { return false }
                let found = ArtworkColor.hueAndSaturation(color)
                return found.saturation >= 0.3 && near(found.hue, centre, within) && ArtworkColor.luma(color.r, color.g, color.b) >= ArtworkColor.leastLuma - 0.005
            }
        }
        let white: (RGBA?) -> Bool = { color in       // silver: seen on a dark menu bar and on a light one
            guard let color else { return false }
            let luma = ArtworkColor.luma(color.r, color.g, color.b)
            return ArtworkColor.hueAndSaturation(color).saturation <= 0.11 && luma >= 0.7 && luma <= 0.88
        }
        typealias Paint = (CGContext, CGRect) -> Void
        func box(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> CGRect { CGRect(x: x, y: y, width: width, height: height) }
        var covers: [Cover] = []
        let allRed: Paint = { c, r in fill(c, r, 0.8, 0.1, 0.1) }
        covers.append(Cover(name: "all red", expect: "red", passes: hue(0), draw: allRed))
        let neon: Paint = { c, r in
            let w = Double(r.width), h = Double(r.height)
            fill(c, r, 0.02, 0.02, 0.03)
            for row in 0..<3 {
                let y: Double = h * (0.3 + 0.14 * Double(row))
                fill(c, box(w * 0.2, y, w * 0.6, h * 0.028), 1.0, 0.2, 0.7)
            }
        }
        covers.append(Cover(name: "black, neon pink lettering (5%)", expect: "pink", passes: hue(322), draw: neon))
        let disc: Paint = { c, r in
            fill(c, r, 0.97, 0.97, 0.97)
            c.setFillColor(CGColor(srgbRed: 0.1, green: 0.3, blue: 0.8, alpha: 1))
            c.fillEllipse(in: r.insetBy(dx: r.width * 0.22, dy: r.height * 0.22))
        }
        covers.append(Cover(name: "white, blue disc (25%)", expect: "blue", passes: hue(218), draw: disc))
        let cream: Paint = { c, r in
            let w = Double(r.width), h = Double(r.height)
            fill(c, r, 0.96, 0.93, 0.84)
            fill(c, box(w * 0.25, 0, w * 0.5, h * 0.5), 0.15, 0.35, 0.8)
        }
        covers.append(Cover(name: "cream paper (70%), blue figure (25%)", expect: "blue, not the paper", passes: hue(222), draw: cream))
        let sky: Paint = { c, r in
            let w = Double(r.width), h = Double(r.height)
            fill(c, r, 0.97, 0.97, 0.97)
            fill(c, box(0, h * 0.3, w, h * 0.7), 0.55, 0.65, 0.78)
            fill(c, box(w * 0.4, h * 0.3, w * 0.2, h * 0.4), 0.85, 0.1, 0.1)
        }
        covers.append(Cover(name: "pale sky (70%), red coat (8%)", expect: "the sky's blue", passes: hue(214), draw: sky))
        let halves: Paint = { c, r in
            fill(c, r, 0.1, 0.6, 0.6)
            fill(c, box(0, 0, Double(r.width) * 0.55, Double(r.height)), 0.95, 0.55, 0.15)
        }
        covers.append(Cover(name: "orange (55%) and teal (45%)", expect: "orange", passes: hue(30), draw: halves))
        let navy: Paint = { c, r in fill(c, r, 0.05, 0.07, 0.25) }
        covers.append(Cover(name: "deep navy", expect: "blue, light enough to see", passes: hue(234), draw: navy))
        let dim: Paint = { c, r in fill(c, r, 0.30, 0.04, 0.05) }
        covers.append(Cover(name: "dark red, dim", expect: "red, light enough to see", passes: hue(0), draw: dim))
        let across: Paint = { c, r in
            fill(c, r, 0.2, 0.633, 0.85)                                                   // hue 200°, the same strength
            let columns = Int(Double(r.width) * 0.52)
            for column in 0..<columns {                                                    // hue 8° and 12° by turns
                let green: Double = column % 2 == 0 ? 0.287 : 0.33
                fill(c, box(Double(column), 0, 1, Double(r.height)), 0.85, green, 0.2)
            }
        }
        covers.append(Cover(name: "across two hue bins (52%) v. one (48%)", expect: "the 52% (red-orange)", passes: hue(10), draw: across))
        let photo: Paint = { c, r in
            let step = Double(r.width) / 60
            for row in 0..<60 {
                for column in 0..<60 {
                    let noise: Double = (random() - 0.5) * 0.2
                    let grey: Double = min(1, max(0, Double(row) / 60 * 0.8 + 0.1 + noise))
                    fill(c, box(Double(column) * step, Double(row) * step, step + 1, step + 1), grey, grey, grey)
                }
            }
        }
        covers.append(Cover(name: "black-and-white photo", expect: "silver", passes: white, draw: photo))
        let warm: Paint = { c, r in
            let step = Double(r.height) / 60
            for row in 0..<60 {
                let grey: Double = Double(row) / 60 * 0.8 + 0.1
                fill(c, box(0, Double(row) * step, Double(r.width), step + 1), min(1, grey + 0.035), grey, max(0, grey - 0.035))
            }
        }
        covers.append(Cover(name: "warm-toned black-and-white", expect: "silver, a trace of warmth", passes: white, draw: warm))
        let black: Paint = { c, r in fill(c, r, 0, 0, 0) }
        covers.append(Cover(name: "all black", expect: "silver", passes: white, draw: black))
        let nothing: Paint = { _, _ in }
        covers.append(Cover(name: "nothing (transparent)", expect: "no colour", passes: { $0 == nil }, draw: nothing))

        func bitmap(_ side: Int, _ draw: (CGContext, CGRect) -> Void) -> CGImage? {
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            draw(context, CGRect(x: 0, y: 0, width: side, height: side))
            return context.makeImage()
        }
        /// As a cover arrives: JPEG data made into an `NSImage`. (JPEG has no transparency: that one stays a bitmap.)
        func asCover(_ picture: CGImage, jpeg: Bool) -> NSImage? {
            guard jpeg else { return NSImage(cgImage: picture, size: NSSize(width: picture.width, height: picture.height)) }
            guard let data = NSBitmapImageRep(cgImage: picture).representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else { return nil }
            return NSImage(data: data)
        }
        func text(_ color: RGBA?) -> String {
            guard let color else { return "none" }
            let found = ArtworkColor.hueAndSaturation(color)
            return String(format: "#%02X%02X%02X  hue %3.0f°  strength %.2f  luma %.2f", Int((color.r * 255).rounded()), Int((color.g * 255).rounded()), Int((color.b * 255).rounded()),
                          found.hue, found.saturation, ArtworkColor.luma(color.r, color.g, color.b))
        }

        var results: [(cover: Cover, picture: CGImage, color: RGBA?)] = []
        var failed = 0
        for cover in covers {
            guard let picture = bitmap(300, cover.draw), let image = asCover(picture, jpeg: cover.name != "nothing (transparent)") else {
                print("cover probe: could not make \(cover.name)")
                failed += 1
                continue
            }
            let color = ArtworkColor.dominant(of: image)
            let passed = cover.passes(color)
            if !passed { failed += 1 }
            print("cover probe: \(passed ? "ok  " : "FAIL") \(cover.name.padding(toLength: 40, withPad: " ", startingAt: 0)) → \(text(color))   (expected: \(cover.expect))")
            results.append((cover, picture, color))
        }

        // The made-up track's own cover (drawn on demand, not a bitmap): the one the snapshots show.
        let sample = NSImage(size: NSSize(width: 300, height: 300), flipped: false) { rect in
            NSGradient(colors: [NSColor(srgbRed: 0.16, green: 0.20, blue: 0.55, alpha: 1), NSColor(srgbRed: 0.85, green: 0.35, blue: 0.55, alpha: 1),
                                NSColor(srgbRed: 0.98, green: 0.70, blue: 0.35, alpha: 1)])?.draw(in: rect, angle: 60)
            return true
        }
        print("cover probe: a cover drawn on demand (navy → pink → orange) → \(text(ArtworkColor.dominant(of: sample)))")

        // The fixed swatches are left as they are by `visible` when they are bright enough already.
        for swatch in NotchVisualizer.swatches.prefix(3) {
            print("cover probe: swatch \(swatch.name) \(text(swatch.color)) → shown as \(text(ArtworkColor.visible(swatch.color)))")
        }

        // What a song costs: a 640 × 640 JPEG decoded and looked at, and the looking alone.
        let mosaic: Paint = { c, _ in
            for row in 0..<64 {
                for column in 0..<64 { fill(c, box(Double(column) * 10, Double(row) * 10, 10, 10), random(), random() * 0.6, random()) }
            }
        }
        if let large = bitmap(640, mosaic), let data = NSBitmapImageRep(cgImage: large).representation(using: .jpeg, properties: [.compressionFactor: 0.85]) {
            var start = ProcessInfo.processInfo.systemUptime
            let rounds = 40
            for _ in 0..<rounds { _ = NSImage(data: data).flatMap { ArtworkColor.dominant(of: $0) } }
            let whole = (ProcessInfo.processInfo.systemUptime - start) / Double(rounds) * 1000
            start = ProcessInfo.processInfo.systemUptime
            for _ in 0..<200 { _ = ArtworkColor.dominant(of: large) }
            let looking = (ProcessInfo.processInfo.systemUptime - start) / 200 * 1000
            print(String(format: "cover probe: a 640 × 640 JPEG (%d KB) decoded and looked at in %.2f ms · the looking alone %.2f ms — once a song", data.count / 1024, whole, looking))
        }
        print("cover probe: \(failed == 0 ? "PASS" : "FAILED \(failed)") · \(covers.count) covers")

        guard mode.hasSuffix(".png") else { return }
        let geometry = NotchGeometry(rect: CGRect(x: 771, y: 1085, width: 185, height: 32), screenFrame: CGRect(x: 0, y: 0, width: 1728, height: 1117))
        let margin = NotchOverlayView.margin
        let cell = CGSize(width: geometry.rect.width + margin * 2, height: geometry.rect.height + margin)
        let pad: CGFloat = 10, factor: CGFloat = 2
        let sheet = CGSize(width: pad + cell.height + pad + (cell.width + pad) * 2, height: pad + (cell.height + pad) * CGFloat(results.count))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(sheet.width * factor), pixelsHigh: Int(sheet.height * factor), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = sheet
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor(white: 0.2, alpha: 1).setFill()
        NSRect(origin: .zero, size: sheet).fill()
        for (row, result) in results.enumerated() {
            let y = sheet.height - (cell.height + pad) * CGFloat(row + 1)
            let coverFrame = NSRect(x: pad, y: y, width: cell.height, height: cell.height)
            NSColor(white: 0.5, alpha: 1).setFill()
            coverFrame.fill()                                                   // shows through a transparent cover
            context.cgContext.draw(result.picture, in: coverFrame)
            (result.cover.name as NSString).draw(at: NSPoint(x: pad + 3, y: y + 2), withAttributes: [.font: NSFont.systemFont(ofSize: 7), .foregroundColor: NSColor.white,
                                                                                                    .backgroundColor: NSColor.black.withAlphaComponent(0.55)])
            for (column, look) in [NotchOverlayView.Look.bars, .wave].enumerated() {
                let frame = NSRect(x: pad + cell.height + pad + (cell.width + pad) * CGFloat(column), y: y, width: cell.width, height: cell.height)
                let light = column == 1 && row % 2 == 1
                (light ? NSColor(red: 0.80, green: 0.86, blue: 0.93, alpha: 1) : NSColor(red: 0.10, green: 0.13, blue: 0.20, alpha: 1)).setFill()
                frame.fill()
                (light ? NSColor(white: 0.96, alpha: 1) : NSColor(white: 0.16, alpha: 1)).setFill()
                NSRect(x: frame.minX, y: frame.maxY - geometry.rect.height - 1, width: frame.width, height: geometry.rect.height + 1).fill()
                if let color = result.color {
                    let view = NotchOverlayView(frame: NSRect(origin: .zero, size: cell))
                    view.configure(geometry: geometry, origin: CGPoint(x: margin, y: margin), look: look,
                                   color: CGColor(srgbRed: color.r, green: color.g, blue: color.b, alpha: 1), rainbow: false, scale: 1)
                    var time = 0.6
                    while time <= 1.6 {
                        view.advance(spectrum: NotchVisualizer.demoSpectrum(at: time), dt: 1.0 / 60)
                        time += 1.0 / 60
                    }
                    view.picture(pixels: factor)?.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
                }
                let notch = NSRect(x: frame.minX + margin, y: frame.minY + margin, width: geometry.rect.width, height: geometry.rect.height)
                let r = geometry.cornerRadius
                let path = NSBezierPath()
                path.move(to: NSPoint(x: notch.minX, y: notch.maxY))
                path.line(to: NSPoint(x: notch.minX, y: notch.minY + r))
                path.appendArc(withCenter: NSPoint(x: notch.minX + r, y: notch.minY + r), radius: r, startAngle: 180, endAngle: 270)
                path.line(to: NSPoint(x: notch.maxX - r, y: notch.minY))
                path.appendArc(withCenter: NSPoint(x: notch.maxX - r, y: notch.minY + r), radius: r, startAngle: 270, endAngle: 360)
                path.line(to: NSPoint(x: notch.maxX, y: notch.maxY))
                path.close()
                NSColor.black.setFill()
                path.fill()
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(fileURLWithPath: mode))
            print("cover probe: sheet written \(Int(sheet.width))×\(Int(sheet.height)) pt")
        }
    }
}
