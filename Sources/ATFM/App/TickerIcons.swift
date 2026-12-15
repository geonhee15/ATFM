import AppKit

/// The small picture in front of a menu-bar line. Each one is a handful of strokes drawn by hand rather than
/// an image, so parts of it can move: the clock's hands go round once, the bell swings, a page turns over,
/// steam drifts up, fork and knife come together, the school's flag waves — and then it rests.
///
/// `draw` is a pure function of the time into that little animation, so a frame can be drawn anywhere and
/// costs a few path segments; nothing is redrawn once the picture has come to rest.
enum TickerIcon: String, CaseIterable {
    /// Time left in what is going on now.
    case clock
    /// A lesson coming up.
    case book
    /// Something begins this minute.
    case bell
    /// A break.
    case cup
    /// Lunch.
    case meal
    /// The end of the school day.
    case school
    /// An idea from the idea factory.
    case bulb

    /// Points. The strokes are laid out on a 16-unit grid.
    static let size: CGFloat = 15
    /// Seconds one play of the animation takes.
    static let duration: CFTimeInterval = 1.6

    private static func ease(_ t: CGFloat) -> CGFloat { t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2 }

    /// Draws into the `size`-point square whose bottom-left corner is `origin` (y pointing up).
    /// `time`: seconds into the animation; nil or anything past `duration` is the resting picture.
    func draw(in context: CGContext, origin: CGPoint, color: CGColor, time: CFTimeInterval? = nil) {
        let seconds = CGFloat(min(max(time ?? Self.duration, 0), Self.duration))
        let u = seconds / CGFloat(Self.duration)        // 0…1
        let settle = 1 - u                              // lets every wobble die out exactly at the end
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

        context.saveGState()
        context.translateBy(x: origin.x, y: origin.y)
        context.scaleBy(x: Self.size / 16, y: Self.size / 16)
        // Drawn solid into one layer that carries the colour's alpha: where strokes cross they must not add up.
        let solid = color.copy(alpha: 1) ?? color
        context.setAlpha(color.alpha)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        defer {
            context.endTransparencyLayer()
            context.restoreGState()
        }
        context.setStrokeColor(solid)
        context.setFillColor(solid)
        context.setLineWidth(1.4)
        context.setLineCap(.round)
        context.setLineJoin(.round)

        switch self {
        case .clock:
            // An hour goes by: the minute hand all the way round, the hour hand from nine to ten.
            context.strokeEllipse(in: CGRect(x: 1.7, y: 1.7, width: 12.6, height: 12.6))
            let turn = Self.ease(u)
            func hand(_ degrees: CGFloat, _ length: CGFloat) {
                let angle = (90 - degrees) * .pi / 180
                context.move(to: point(8, 8))
                context.addLine(to: point(8 + length * cos(angle), 8 + length * sin(angle)))
            }
            hand(270 + 30 * turn, 2.7)
            hand(60 + 360 * turn, 4.2)
            context.strokePath()

        case .book:
            func page(_ side: CGFloat) {        // +1 = the right-hand page
                context.move(to: point(8, 11.4))
                context.addCurve(to: point(8 + 5.8 * side, 11.8), control1: point(8 + 1.6 * side, 12.5), control2: point(8 + 4.0 * side, 12.5))
                context.addLine(to: point(8 + 5.8 * side, 3.8))
                context.addCurve(to: point(8, 3.4), control1: point(8 + 4.0 * side, 4.5), control2: point(8 + 1.6 * side, 4.5))
            }
            page(1)
            page(-1)
            context.move(to: point(8, 11.4))
            context.addLine(to: point(8, 3.4))
            context.strokePath()
            // One page turns over from the right to the left.
            let flip = Self.ease(min(1, u / 0.8))
            if flip > 0.02, flip < 0.98 {
                let reach = cos(.pi * flip), rise = 1.8 * sin(.pi * flip)
                let edge = 8 + 5.8 * reach
                context.move(to: point(8, 11.4))
                context.addQuadCurve(to: point(edge, 11.8 + rise), control: point(8 + 2.9 * reach, 12.7 + rise))
                context.addLine(to: point(edge, 3.8 + rise))
                context.addQuadCurve(to: point(8, 3.4), control: point(8 + 2.9 * reach, 4.7 + rise))
                context.setLineWidth(1.1)
                context.strokePath()
            }

        case .bell:
            // Rings: swings from its top, a little less each time; the clapper hangs back.
            let swing = 0.34 * sin(2 * .pi * 2.5 * seconds) * exp(-2.0 * seconds) * settle
            context.translateBy(x: 8, y: 13.2)
            context.rotate(by: swing)
            context.translateBy(x: -8, y: -13.2)
            context.move(to: point(3.0, 5.4))
            context.addLine(to: point(13.0, 5.4))
            context.move(to: point(4.4, 5.4))
            context.addCurve(to: point(8, 12.4), control1: point(4.4, 9.6), control2: point(5.4, 12.4))
            context.addCurve(to: point(11.6, 5.4), control1: point(10.6, 12.4), control2: point(11.6, 9.6))
            context.move(to: point(8, 12.4))
            context.addLine(to: point(8, 13.7))
            context.strokePath()
            let clapper = -sin(swing) * 3.4
            context.fillEllipse(in: CGRect(x: 8 + clapper - 1.25, y: 2.4, width: 2.5, height: 2.5))

        case .cup:
            context.move(to: point(3.0, 8.8))
            context.addLine(to: point(3.0, 5.2))
            context.addCurve(to: point(5.8, 2.4), control1: point(3.0, 3.6), control2: point(4.2, 2.4))
            context.addLine(to: point(7.8, 2.4))
            context.addCurve(to: point(10.6, 5.2), control1: point(9.4, 2.4), control2: point(10.6, 3.6))
            context.addLine(to: point(10.6, 8.8))
            context.closePath()
            context.move(to: point(10.6, 7.8))
            context.addCurve(to: point(10.6, 4.4), control1: point(13.5, 7.8), control2: point(13.5, 4.4))
            context.strokePath()
            // Steam: a ripple runs up each wisp twice, then it stands still.
            context.setLineWidth(1.15)
            for (index, x) in [CGFloat(5.2), 8.4].enumerated() {
                for step in 0...10 {
                    let s = CGFloat(step) / 10
                    let ripple = sin(2 * .pi * (s - 2 * u) + CGFloat(index) * 1.1)
                    let spot = point(x + 0.85 * sin(.pi * s) * ripple, 10.4 + 3.6 * s)
                    if step == 0 { context.move(to: spot) } else { context.addLine(to: spot) }
                }
            }
            context.strokePath()

        case .meal:
            // Fork and knife lean apart and come together, once past upright and back.
            let lean = 0.3 * exp(-3.2 * u) * cos(2 * .pi * 1.5 * u) * settle
            context.saveGState()
            context.translateBy(x: 5.2, y: 2.4)
            context.rotate(by: lean)
            context.translateBy(x: -5.2, y: -2.4)
            context.move(to: point(5.2, 2.4))
            context.addLine(to: point(5.2, 13.4))
            context.move(to: point(3.2, 13.4))
            context.addLine(to: point(3.2, 10.8))
            context.addCurve(to: point(7.2, 10.8), control1: point(3.2, 8.2), control2: point(7.2, 8.2))
            context.addLine(to: point(7.2, 13.4))
            context.strokePath()
            context.restoreGState()
            context.saveGState()
            context.translateBy(x: 11.0, y: 2.4)
            context.rotate(by: -lean)
            context.translateBy(x: -11.0, y: -2.4)
            context.move(to: point(11.0, 2.4))
            context.addLine(to: point(11.0, 7.4))
            context.strokePath()
            // A solid blade, so it reads as a knife and not as a letter.
            context.move(to: point(11.0, 13.5))
            context.addCurve(to: point(12.8, 7.4), control1: point(13.2, 12.4), control2: point(13.5, 9.6))
            context.addLine(to: point(11.0, 7.4))
            context.closePath()
            context.drawPath(using: .fillStroke)
            context.restoreGState()

        case .school:
            context.stroke(CGRect(x: 2.4, y: 2.4, width: 11.2, height: 5.0))
            context.move(to: point(4.2, 7.4))
            context.addLine(to: point(8, 10.8))
            context.addLine(to: point(11.8, 7.4))
            context.move(to: point(8, 10.8))
            context.addLine(to: point(8, 14.4))
            context.strokePath()
            context.fill(CGRect(x: 7.1, y: 2.4, width: 1.8, height: 2.7))
            // The flag on the roof waves and comes to rest.
            let wave = 1.3 * sin(2 * .pi * 2.5 * seconds) * settle
            context.move(to: point(8, 14.4))
            context.addQuadCurve(to: point(11.8, 13.4 + wave), control: point(9.9, 14.6 - wave * 0.7))
            context.addQuadCurve(to: point(8, 12.2), control: point(9.9, 12.5 - wave * 0.7))
            context.closePath()
            context.fillPath()

        case .bulb:
            // Switches on: the rays shoot out past their place, twinkle and settle.
            context.addArc(center: point(8, 8.4), radius: 3.7, startAngle: 305 * .pi / 180, endAngle: 235 * .pi / 180, clockwise: false)
            context.addLine(to: point(6.5, 4.3))
            context.addLine(to: point(9.5, 4.3))
            context.closePath()
            context.move(to: point(6.9, 2.9))
            context.addLine(to: point(9.1, 2.9))
            context.strokePath()
            context.fillEllipse(in: CGRect(x: 7.3, y: 1.0, width: 1.4, height: 1.2))
            let out = Self.ease(min(1, u / 0.3))
            context.setLineWidth(1.2)
            for (index, degrees) in [CGFloat(90), 38, 142, -8, 188].enumerated() {
                let angle = degrees * .pi / 180
                let twinkle = 1 + 0.45 * sin(2 * .pi * 2.2 * seconds + CGFloat(index) * 2.1) * settle
                let from: CGFloat = 5.2, to = 5.2 + 1.7 * out * twinkle
                context.move(to: point(8 + from * cos(angle), 8.4 + from * sin(angle)))
                context.addLine(to: point(8 + to * cos(angle), 8.4 + to * sin(angle)))
            }
            context.strokePath()
        }
    }
}
