import AppKit
import CoreAudio

extension Probe {
    /// ATFM_PROBE_NOTCH=1|<file.png>: where the notch is on the displays (screen properties only), what the
    /// analyzer's 24 bands make of made-up signals, and — with a file name — the visualizer drawn around a
    /// mock notch at several moments of the silent demo. No tap, no window on screen, nothing played.
    @MainActor static func probeNotch(_ mode: String) {
        for (index, screen) in NSScreen.screens.enumerated() {
            let f = screen.frame
            let left = screen.auxiliaryTopLeftArea.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))×\(Int($0.height))" } ?? "-"
            let right = screen.auxiliaryTopRightArea.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))×\(Int($0.height))" } ?? "-"
            print("notch probe: screen \(index) frame \(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))×\(Int(f.height)) scale \(screen.backingScaleFactor) safe-top \(screen.safeAreaInsets.top) visible-top-gap \(Int(f.maxY - screen.visibleFrame.maxY)) left[\(left)] right[\(right)]")
        }
        let found = NotchGeometry.current()
        if let g = found?.geometry {
            print("notch probe: notch \(g.rect.minX),\(g.rect.minY) \(g.rect.width)×\(g.rect.height) · centred offset \(g.rect.midX - g.screenFrame.midX) · outline \(Int(g.outlineLength)) pt · corner \(g.cornerRadius)")
        } else {
            print("notch probe: no display with a notch")
        }
        let geometry = found?.geometry ?? NotchGeometry(rect: CGRect(x: 771, y: 1085, width: 185, height: 32), screenFrame: CGRect(x: 0, y: 0, width: 1728, height: 1117))

        // The outline: symmetric, evenly spaced, normals pointing away.
        let samples = geometry.samples(count: 49, origin: .zero)
        let gaps = zip(samples, samples.dropFirst()).map { hypot($1.point.x - $0.point.x, $1.point.y - $0.point.y) }
        let mirrored = zip(samples, samples.reversed()).allSatisfy { abs($0.point.x + $1.point.x - geometry.rect.width) < 0.01 && abs($0.point.y - $1.point.y) < 0.01 }
        print(String(format: "notch probe: outline 49 samples · spacing %.2f…%.2f pt · mirrored %d · first (%.0f,%.0f)→(%.0f,%.0f) middle (%.1f,%.1f)→(%.0f,%.0f) spread %.2f/%.2f",
                     gaps.min() ?? 0, gaps.max() ?? 0, mirrored ? 1 : 0, samples[0].point.x, samples[0].point.y, samples[0].normal.dx, samples[0].normal.dy,
                     samples[24].point.x, samples[24].point.y, samples[24].normal.dx, samples[24].normal.dy, samples[0].spread, samples[24].spread))

        // The analyzer on made-up signals (fed the way the tap feeds it; nothing is played).
        func spectrum(_ name: String, _ signal: (Int) -> Float) {
            let analyzer = BandAnalyzer()
            analyzer.configure(sampleRate: 44100, channels: 2, interleaved: true)
            let block = 512
            let buffer = UnsafeMutablePointer<Float>.allocate(capacity: block * 2)
            defer { buffer.deallocate() }
            for index in 0..<60 {
                for frame in 0..<block {
                    let value = signal(index * block + frame)
                    buffer[frame * 2] = value
                    buffer[frame * 2 + 1] = value
                }
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(block * 8), mData: buffer))
                analyzer.process(&list)
            }
            var values = [Float](repeating: 0, count: BandAnalyzer.spectrumCount)
            let heard = analyzer.readSpectrum(into: &values)
            print("notch probe: \(name.padding(toLength: 22, withPad: " ", startingAt: 0)) heard \(heard ? 1 : 0) · \(values.map { String(format: "%2d", Int(($0 * 99).rounded())) }.joined(separator: " "))")
        }
        func sine(_ hz: Double, _ amplitude: Float) -> (Int) -> Float { { amplitude * Float(sin(2 * Double.pi * hz * Double($0) / 44100)) } }
        var seed: UInt64 = 0x9E3779B97F4A7C15
        func white() -> Float {
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return Float(Int64(bitPattern: seed) >> 40) / Float(1 << 23)
        }
        var b0: Float = 0, b1: Float = 0, b2: Float = 0
        func pink() -> Float {                                   // Paul Kellet's economy filter: −3 dB per octave
            let w = white()
            b0 = 0.99765 * b0 + w * 0.0990460
            b1 = 0.96300 * b1 + w * 0.2965164
            b2 = 0.57000 * b2 + w * 1.0526913
            return (b0 + b1 + b2 + w * 0.1848) * 0.2
        }
        print("notch probe: bands (Hz)             \((0..<BandAnalyzer.spectrumCount).map { band in String(format: "%2d", band) }.joined(separator: " "))  — 0 = 45 Hz … 23 = 14 kHz")
        spectrum("silence", { _ in 0 })
        spectrum("60 Hz  −12 dB", sine(60, 0.25))
        spectrum("440 Hz −12 dB", sine(440, 0.25))
        spectrum("3 kHz  −12 dB", sine(3000, 0.25))
        spectrum("10 kHz −12 dB", sine(10000, 0.25))
        spectrum("pink noise (music-like)", { _ in pink() })
        spectrum("pink noise, quiet −20", { _ in pink() * 0.1 })
        spectrum("white noise −20 dB", { _ in white() * 0.1 })

        // The window is not pushed below the menu bar (ordered in empty and transparent for an instant).
        let window = NotchOverlayWindow()
        let margin = NotchOverlayView.margin
        let wanted = NSRect(x: geometry.rect.minX - margin, y: geometry.rect.minY - margin, width: geometry.rect.width + margin * 2, height: geometry.rect.height + margin)
        window.setFrame(wanted, display: false)
        window.orderFrontRegardless()
        print("notch probe: window wanted \(Int(wanted.minX)),\(Int(wanted.minY)) \(Int(wanted.width))×\(Int(wanted.height)) → got \(Int(window.frame.minX)),\(Int(window.frame.minY)) \(Int(window.frame.width))×\(Int(window.frame.height)) · level \(window.level.rawValue) (menu bar \(NSWindow.Level.mainMenu.rawValue)) · ignores mouse \(window.ignoresMouseEvents ? 1 : 0)")
        window.orderOut(nil)

        guard mode.hasSuffix(".png") else { return }

        // The demo drawn around a mock notch: rows of looks, columns of moments.
        struct Row { let name: String; let look: NotchOverlayView.Look; let color: RGBA; let rainbow: Bool; let scale: CGFloat; let light: Bool; var analyzed: Float = 0 }
        let sky = NotchVisualizer.swatches[0].color, pinkTone = NotchVisualizer.swatches[3].color, green = NotchVisualizer.swatches[7].color
        let rows = [
            Row(name: "bars", look: .bars, color: sky, rainbow: false, scale: 1, light: false),
            Row(name: "bars rainbow", look: .bars, color: sky, rainbow: true, scale: 1, light: false),
            Row(name: "bars 160%", look: .bars, color: green, rainbow: false, scale: 1.6, light: true),
            Row(name: "wave", look: .wave, color: pinkTone, rainbow: false, scale: 1, light: false),
            Row(name: "wave rainbow", look: .wave, color: sky, rainbow: true, scale: 1, light: false),
            Row(name: "wave 60%", look: .wave, color: sky, rainbow: false, scale: 0.6, light: true),
            // Made-up music (pink noise with a beat and a moving tone) through the real analyzer, loud and 26 dB quieter.
            Row(name: "analyzer · loud", look: .bars, color: sky, rainbow: false, scale: 1, light: false, analyzed: 1),
            Row(name: "analyzer · quiet", look: .bars, color: sky, rainbow: false, scale: 1, light: false, analyzed: 0.05),
        ]
        let moments: [CFTimeInterval] = [0.28, 0.8, 1.6, 2.4, 3.9]
        let cell = CGSize(width: geometry.rect.width + margin * 2, height: geometry.rect.height + margin)
        let pad: CGFloat = 10
        let sheet = CGSize(width: pad + (cell.width + pad) * CGFloat(moments.count), height: pad + (cell.height + pad) * CGFloat(rows.count))
        let factor: CGFloat = 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(sheet.width * factor), pixelsHigh: Int(sheet.height * factor), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = sheet
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor(white: 0.2, alpha: 1).setFill()
        NSRect(origin: .zero, size: sheet).fill()
        for (rowIndex, row) in rows.enumerated() {
            for (column, moment) in moments.enumerated() {
                let origin = CGPoint(x: pad + (cell.width + pad) * CGFloat(column), y: sheet.height - (cell.height + pad) * CGFloat(rowIndex + 1))
                let frame = NSRect(origin: origin, size: cell)
                // Desktop below, menu bar on top.
                (row.light ? NSColor(red: 0.80, green: 0.86, blue: 0.93, alpha: 1) : NSColor(red: 0.10, green: 0.13, blue: 0.20, alpha: 1)).setFill()
                frame.fill()
                (row.light ? NSColor(white: 0.96, alpha: 1) : NSColor(white: 0.16, alpha: 1)).setFill()
                NSRect(x: frame.minX, y: frame.maxY - geometry.rect.height - 1, width: frame.width, height: geometry.rect.height + 1).fill()

                let view = NotchOverlayView(frame: NSRect(origin: .zero, size: cell))
                view.configure(geometry: geometry, origin: CGPoint(x: margin, y: margin), look: row.look,
                               color: CGColor(srgbRed: row.color.r, green: row.color.g, blue: row.color.b, alpha: 1), rainbow: row.rainbow, scale: row.scale)
                if row.analyzed > 0 {
                    let analyzer = BandAnalyzer()
                    analyzer.configure(sampleRate: 44100, channels: 2, interleaved: true)
                    let block = 512
                    let buffer = UnsafeMutablePointer<Float>.allocate(capacity: block * 2)
                    var values = [Float](repeating: 0, count: BandAnalyzer.spectrumCount)
                    var sample = 0
                    var fed = 0.0
                    var time = 0.0
                    var top: Float = 0
                    while time <= moment + 3 {                        // three seconds in, so the automatic gain has settled
                        fed += 44100.0 / 60
                        while fed >= Double(block) {
                            for frame in 0..<block {
                                let t = Double(sample) / 44100
                                let beat = Float(pow(max(0, sin(t * .pi * 2 * 2)), 8))
                                let value = (pink() * (0.25 + 0.75 * beat) + 0.25 * Float(sin(2 * Double.pi * (300 + 250 * sin(t * 1.3)) * t)) * 0.6) * row.analyzed
                                buffer[frame * 2] = value
                                buffer[frame * 2 + 1] = value
                                sample += 1
                            }
                            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(block * 8), mData: buffer))
                            analyzer.process(&list)
                            fed -= Double(block)
                        }
                        _ = analyzer.readSpectrum(into: &values)
                        view.advance(spectrum: values, dt: 1.0 / 60)
                        top = max(top, values.max() ?? 0)
                        time += 1.0 / 60
                    }
                    buffer.deallocate()
                    if column == 0 { print("notch probe: \(row.name) → loudest band \(String(format: "%.2f", top)) · now \(values.map { String(format: "%2d", Int(($0 * 99).rounded())) }.joined(separator: " "))") }
                } else {
                    var time = max(0, moment - 1)
                    while time <= moment {
                        view.advance(spectrum: NotchVisualizer.demoSpectrum(at: time), dt: 1.0 / 60)
                        time += 1.0 / 60
                    }
                }
                if let cellRep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(cell.width * factor), pixelsHigh: Int(cell.height * factor), bitsPerSample: 8,
                                                  samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) {
                    cellRep.size = cell
                    view.cacheDisplay(in: view.bounds, to: cellRep)
                    cellRep.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
                }
                // The housing itself hides whatever lies under it.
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
                if column == 0 {
                    (row.name as NSString).draw(at: NSPoint(x: frame.minX + 4, y: frame.minY + 3),
                                                withAttributes: [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: row.light ? NSColor.black : NSColor.white])
                }
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(fileURLWithPath: mode))
            print("notch probe: sheet written \(Int(sheet.width))×\(Int(sheet.height)) pt")
        }
    }
}
