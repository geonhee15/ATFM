import QuartzCore
import SwiftUI

/// How far the notch seems to be pulled out sideways at a moment, while the title of a new song is shown beside it.
/// The strip with the title is moved by SwiftUI and the visualizer's outline by its own frames; both take their
/// motion from here, so that the bars stay on the edge of the strip all the way out and back.
struct NotchStretch: Equatable {
    enum Move: Equatable {
        /// The strip comes out, changes its width while it is out, goes back in — or is simply there ("동작 줄이기").
        case open, change, close, jump

        private static let spring = Spring(response: NotchTitle.openTime, dampingRatio: 0.84)

        /// What SwiftUI is asked for.
        var animation: Animation? {
            switch self {
            case .open: return .spring(Self.spring)
            case .change: return .easeInOut(duration: NotchTitle.changeTime)
            case .close: return .easeIn(duration: NotchTitle.closeTime)
            case .jump: return nil
            }
        }

        /// The same motion in numbers: 0 at the start, 1 at the end (the spring goes a hair past it on the way).
        func progress(after time: TimeInterval) -> Double {
            switch self {
            case .open: return time <= 0 ? 0 : time >= 1 ? 1 : Self.spring.value(target: 1.0, initialVelocity: 0.0, time: time)
            case .change: return UnitCurve.easeInOut.value(at: min(1, max(0, time / NotchTitle.changeTime)))
            case .close: return UnitCurve.easeIn.value(at: min(1, max(0, time / NotchTitle.closeTime)))
            case .jump: return 1
            }
        }
    }

    private(set) var from: CGFloat = 0
    /// How wide each side is in the end.
    private(set) var to: CGFloat = 0
    private(set) var move = Move.jump
    private(set) var start: CFTimeInterval = 0

    /// How wide each side is at `time` (the clock of `CACurrentMediaTime`, which display links also use).
    func width(at time: CFTimeInterval) -> CGFloat {
        max(0, from + (to - from) * CGFloat(move.progress(after: time - start)))
    }

    /// The next move, from wherever this one has got to.
    func next(to width: CGFloat, _ move: Move, at time: CFTimeInterval) -> NotchStretch {
        NotchStretch(from: self.width(at: time), to: width, move: move, start: time)
    }
}
