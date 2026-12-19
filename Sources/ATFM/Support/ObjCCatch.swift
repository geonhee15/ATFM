import Foundation

@_silgen_name("ATFMCatch") private func ATFMCatch(_ block: @convention(block) () -> Void) -> Int32

enum ObjC {
    /// Runs the work and says whether it ran through — false when it raised an Objective-C exception, which Swift
    /// cannot catch by itself and which would otherwise end the app (ObjCCatch.m).
    ///
    /// Keep the work to the one call that may raise: what Swift would have tidied up in it is skipped when it does.
    @discardableResult
    static func survives(_ work: () -> Void) -> Bool {
        ATFMCatch(work) == 0
    }
}
