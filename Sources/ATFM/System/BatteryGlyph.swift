import AppKit
import CoreText

/// How the battery in the menu bar is drawn.
enum BatteryStyle: String, CaseIterable, Identifiable {
    /// A solid battery with the number inside it.
    case inside
    /// The number, and the usual outlined battery after it.
    case beside

    var id: String { rawValue }
    var title: String {
        switch self {
        case .inside: return "안에 숫자"
        case .beside: return "나란히"
        }
    }
}

/// Everything the picture depends on: as long as this stays the same, nothing is drawn again.
struct BatteryLook: Equatable {
    /// Where the power comes from: the battery, a charger that fills it, or a charger that only holds it (full, or paused by macOS).
    enum Power { case battery, charging, plugged }

    var percent: Int
    var power: Power = .battery
    var lowPower = false
    var style: BatteryStyle = .inside
    var colorful = true

    static let lowMark = 20

    var isLow: Bool { power == .battery && percent <= Self.lowMark }

    /// The colour of the fill; nil: the menu bar's own ink.
    var tint: NSColor? {
        guard colorful else { return nil }
        if isLow { return NSColor(srgbRed: 1, green: 0.27, blue: 0.23, alpha: 1) }
        if lowPower { return NSColor(srgbRed: 1, green: 0.80, blue: 0.04, alpha: 1) }
        if power == .charging { return NSColor(srgbRed: 0.20, green: 0.80, blue: 0.36, alpha: 1) }
        return nil
    }
}

/// Draws the battery. Without a colour it is a template, so macOS inks it like every other icon of the menu bar;
/// with one, the ink is picked from the appearance it is drawn in.
enum BatteryGlyph {
    private static let body = CGSize(width: 28, height: 14)
    private static let outline = CGSize(width: 24, height: 12)

    /// `dark` says what it stands on; nil: whatever the view that draws it stands on.
    static func image(_ look: BatteryLook, dark: Bool? = nil) -> NSImage {
        let size = self.size(look)
        let tinted = look.tint != nil
        let image = NSImage(size: size, flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let onDark = dark ?? (NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
            let ink = !tinted ? CGColor(gray: 0, alpha: 1) : onDark ? CGColor(gray: 1, alpha: 1) : CGColor(gray: 0, alpha: 0.88)
            draw(look, in: context, ink: ink, onDark: onDark)
            return true
        }
        image.isTemplate = !tinted
        image.cacheMode = .never            // the same picture stands on light and dark menu bars
        return image
    }

    static func size(_ look: BatteryLook) -> CGSize {
        switch look.style {
        case .inside: return CGSize(width: body.width + 3, height: body.height)
        case .beside: return CGSize(width: ceil(line(besideText(look), besideFont).width) + 4 + outline.width + 2.5, height: 16)
        }
    }

    static func draw(_ look: BatteryLook, in context: CGContext, ink: CGColor, onDark: Bool) {
        switch look.style {
        case .inside: drawInside(look, in: context, ink: ink, onDark: onDark)
        case .beside: drawBeside(look, in: context, ink: ink)
        }
    }

    // MARK: The number inside

    /// The number is one piece, whatever part of it the charge has reached (a digit that changes colour halfway
    /// cannot be read at this size). So the empty part has to be solid enough to carry it as well: in ink alone
    /// the number is cut out of both; with a colour it is dark on both.
    private static func drawInside(_ look: BatteryLook, in context: CGContext, ink: CGColor, onDark: Bool) {
        let frame = CGRect(origin: .zero, size: body)
        let shell = CGPath(roundedRect: frame, cornerWidth: 4.4, cornerHeight: 4.4, transform: nil)
        let track = ink.copy(alpha: ink.alpha * (look.tint == nil || onDark ? 0.52 : 0.26)) ?? ink
        cap(after: frame, height: 5, in: context, color: track)

        // Never quite empty, and never quite full before it is: a sliver tells more than nothing.
        let share = CGFloat(min(100, max(0, look.percent))) / 100
        let edge = share >= 1 ? frame.maxX : min(frame.maxX - 1.5, max(2, (frame.width * share * 2).rounded() / 2))
        let filled = CGRect(x: 0, y: 0, width: edge, height: frame.height)
        let empty = CGRect(x: edge, y: 0, width: frame.maxX - edge, height: frame.height)

        context.saveGState()
        context.addPath(shell)
        context.clip()
        context.setFillColor(track)
        context.fill(empty)
        context.setFillColor(look.tint?.cgColor ?? ink)
        context.fill(filled)
        context.restoreGState()

        context.addPath(content(look, room: frame.width - 4.5, middle: CGPoint(x: frame.midX, y: frame.midY)))
        context.saveGState()
        if look.tint == nil {
            context.setBlendMode(.clear)
        } else {
            context.setFillColor(CGColor(gray: 0, alpha: 0.88))
        }
        context.fillPath()
        context.restoreGState()
    }

    /// The number with its sign, as large as fits, centred.
    private static func content(_ look: BatteryLook, room: CGFloat, middle: CGPoint) -> CGPath {
        let path = CGMutablePath()
        for step in 0...8 {
            let size = 11.5 - CGFloat(step) * 0.5
            let number = line("\(look.percent)", insideFont(size))
            let sign = mark(look.power, height: size * 0.78)
            let gap: CGFloat = sign == nil ? 0 : 1.2
            let width = number.width + gap + (sign?.width ?? 0)
            guard width <= room || step == 8 else { continue }
            let left = middle.x - width / 2
            let digits = number.path.boundingBoxOfPath
            path.addPath(number.path, transform: CGAffineTransform(translationX: left, y: middle.y - digits.midY))
            if let sign {
                path.addPath(sign.path, transform: CGAffineTransform(translationX: left + number.width + gap, y: middle.y - sign.height / 2))
            }
            break
        }
        return path
    }

    // MARK: The number beside

    private static func besideText(_ look: BatteryLook) -> String { "\(look.percent)%" }
    private static var besideFont: NSFont { NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium) }

    private static func drawBeside(_ look: BatteryLook, in context: CGContext, ink: CGColor) {
        let height = size(look).height
        let text = line(besideText(look), besideFont)
        let digits = line("0", besideFont).path.boundingBoxOfPath
        context.saveGState()
        context.translateBy(x: 0, y: height / 2 - digits.midY)
        context.addPath(text.path)
        context.setFillColor(ink)
        context.fillPath()
        context.restoreGState()

        let frame = CGRect(x: ceil(text.width) + 4, y: (height - outline.height) / 2, width: outline.width, height: outline.height)
        let line = ink.copy(alpha: ink.alpha * 0.42) ?? ink
        context.addPath(CGPath(roundedRect: frame.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 3.4, cornerHeight: 3.4, transform: nil))
        context.setStrokeColor(line)
        context.setLineWidth(1)
        context.strokePath()
        cap(after: frame, height: 4, in: context, color: line)

        let room = frame.insetBy(dx: 2, dy: 2)
        let share = CGFloat(min(100, max(0, look.percent))) / 100
        context.saveGState()
        context.addPath(CGPath(roundedRect: room, cornerWidth: 2, cornerHeight: 2, transform: nil))
        context.clip()
        context.setFillColor(look.tint?.cgColor ?? ink)
        context.fill(CGRect(x: room.minX, y: room.minY, width: max(1.5, room.width * share), height: room.height))
        context.restoreGState()

        // The bolt or plug stands on the battery with a little air around it, so it reads over the fill as well as beside it.
        guard let sign = mark(look.power, height: look.power == .plugged ? 9.5 : 11) else { return }
        var place = CGAffineTransform(translationX: frame.midX - sign.width / 2, y: frame.midY - sign.height / 2)
        guard let path = sign.path.copy(using: &place) else { return }
        context.saveGState()
        context.setBlendMode(.clear)
        context.addPath(path)
        context.setLineWidth(look.power == .plugged ? 2 : 2.6)
        context.setLineJoin(.round)
        context.strokePath()
        context.addPath(path)
        context.fillPath()
        context.restoreGState()
        context.addPath(path)
        context.setFillColor(ink)
        context.fillPath()
    }

    // MARK: Pieces

    private static func cap(after frame: CGRect, height: CGFloat, in context: CGContext, color: CGColor) {
        let box = CGRect(x: frame.maxX + 1, y: frame.midY - height / 2, width: 1.8, height: height)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: box.minX, y: box.minY))
        path.addCurve(to: CGPoint(x: box.minX, y: box.maxY), control1: CGPoint(x: box.maxX + 0.7, y: box.minY + 0.4), control2: CGPoint(x: box.maxX + 0.7, y: box.maxY - 0.4))
        path.closeSubpath()
        context.addPath(path)
        context.setFillColor(color)
        context.fillPath()
    }

    private struct Shape {
        var path: CGPath
        var width: CGFloat
        var height: CGFloat
    }

    private static func insideFont(_ size: CGFloat) -> NSFont {
        let plain = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .bold)
        return plain.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? plain
    }

    /// The outline of a line of text, from the origin on.
    private static func line(_ text: String, _ font: NSFont) -> Shape {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        let path = CGMutablePath()
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let count = CTRunGetGlyphCount(run)
            var glyphs = [CGGlyph](repeating: 0, count: count), places = [CGPoint](repeating: .zero, count: count)
            CTRunGetGlyphs(run, CFRange(), &glyphs)
            CTRunGetPositions(run, CFRange(), &places)
            let attributes = CTRunGetAttributes(run) as NSDictionary
            let used = attributes[kCTFontAttributeName as String].map { $0 as! CTFont } ?? font as CTFont
            for (glyph, place) in zip(glyphs, places) {
                guard let outline = CTFontCreatePathForGlyph(used, glyph, nil) else { continue }
                path.addPath(outline, transform: CGAffineTransform(translationX: place.x, y: place.y))
            }
        }
        return Shape(path: path, width: CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)), height: font.capHeight)
    }

    /// A bolt while it charges, a plug while the charger only holds it.
    private static func mark(_ power: BatteryLook.Power, height: CGFloat) -> Shape? {
        switch power {
        case .battery: return nil
        case .charging:
            let width = height * 0.62
            let points: [(CGFloat, CGFloat)] = [(0.66, 1), (0.02, 0.42), (0.44, 0.42), (0.34, 0), (0.98, 0.58), (0.56, 0.58)]
            let path = CGMutablePath()
            path.addLines(between: points.map { CGPoint(x: $0.0 * width, y: $0.1 * height) })
            path.closeSubpath()
            return Shape(path: path, width: width, height: height)
        case .plugged:
            let width = height * 0.66
            func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x * width, y: y * height, width: w * width, height: h * height) }
            let path = CGMutablePath()
            path.addRoundedRect(in: box(0.16, 0.64, 0.18, 0.36), cornerWidth: 0.09 * width, cornerHeight: 0.09 * width)
            path.addRoundedRect(in: box(0.66, 0.64, 0.18, 0.36), cornerWidth: 0.09 * width, cornerHeight: 0.09 * width)
            // The body: straight at the top, round below.
            path.move(to: CGPoint(x: 0, y: 0.70 * height))
            path.addLine(to: CGPoint(x: width, y: 0.70 * height))
            path.addLine(to: CGPoint(x: width, y: 0.52 * height))
            path.addCurve(to: CGPoint(x: 0, y: 0.52 * height), control1: CGPoint(x: width, y: 0.14 * height), control2: CGPoint(x: 0, y: 0.14 * height))
            path.closeSubpath()
            path.addRect(box(0.40, 0, 0.20, 0.32))
            return Shape(path: path, width: width, height: height)
        }
    }
}
