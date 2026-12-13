import AppKit

/// Where the camera housing ("notch") sits on a display, and the path around it that the visualizer follows.
struct NotchGeometry: Equatable {
    /// The notch in screen coordinates (its top edge is the top of the screen).
    let rect: CGRect
    let screenFrame: CGRect
    /// The housing's lower corners are rounded.
    var cornerRadius: CGFloat { min(10, rect.height / 3) }

    /// The display with a notch (the built-in one), if any. A notch is there when the menu bar row is split
    /// into a left and a right area.
    static func current() -> (screen: NSScreen, geometry: NotchGeometry)? {
        for screen in NSScreen.screens {
            guard screen.safeAreaInsets.top > 0,
                  let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea else { continue }
            let frame = screen.frame
            let minX = left.maxX, maxX = right.minX
            guard maxX - minX > 40 else { continue }
            let height = screen.safeAreaInsets.top
            return (screen, NotchGeometry(rect: CGRect(x: minX, y: frame.maxY - height, width: maxX - minX, height: height), screenFrame: frame))
        }
        return nil
    }

    struct Sample {
        let point: CGPoint      // on the outline
        let normal: CGVector    // pointing away from the notch
        /// 0 at the middle of the lower edge, 1 at the two top ends.
        let spread: CGFloat
    }

    /// `count` points along the outline — down the left side, around the lower corners, up the right side —
    /// for a notch placed at `origin` (its lower-left corner) in a view. Evenly spaced along the path.
    func samples(count: Int, origin: CGPoint) -> [Sample] {
        let r = cornerRadius
        let w = rect.width, h = rect.height
        let side = max(0, h - r)
        let arc = CGFloat.pi / 2 * r
        let bottom = max(0, w - 2 * r)
        let total = 2 * side + 2 * arc + bottom
        guard count > 1, total > 0 else { return [] }
        return (0..<count).map { index in
            let t = CGFloat(index) / CGFloat(count - 1)
            var s = t * total
            var point = CGPoint.zero
            var normal = CGVector.zero
            if s <= side {                                   // left side, top → down
                point = CGPoint(x: 0, y: h - s)
                normal = CGVector(dx: -1, dy: 0)
            } else if s <= side + arc {                      // lower-left corner
                s -= side
                let angle = CGFloat.pi + s / r
                normal = CGVector(dx: cos(angle), dy: sin(angle))
                point = CGPoint(x: r + r * normal.dx, y: r + r * normal.dy)
            } else if s <= side + arc + bottom {             // lower edge
                s -= side + arc
                point = CGPoint(x: r + s, y: 0)
                normal = CGVector(dx: 0, dy: -1)
            } else if s <= side + 2 * arc + bottom {         // lower-right corner
                s -= side + arc + bottom
                let angle = CGFloat.pi * 1.5 + s / r
                normal = CGVector(dx: cos(angle), dy: sin(angle))
                point = CGPoint(x: w - r + r * normal.dx, y: r + r * normal.dy)
            } else {                                         // right side, bottom → up
                s -= side + 2 * arc + bottom
                point = CGPoint(x: w, y: r + s)
                normal = CGVector(dx: 1, dy: 0)
            }
            return Sample(point: CGPoint(x: origin.x + point.x, y: origin.y + point.y), normal: normal, spread: abs(t - 0.5) * 2)
        }
    }

    /// Length of the outline (for choosing how many bars fit).
    var outlineLength: CGFloat {
        let r = cornerRadius
        return 2 * max(0, rect.height - r) + CGFloat.pi * r + max(0, rect.width - 2 * r)
    }
}
