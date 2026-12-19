import AppKit

/// What Finder's right-click menu calls: the entries under 서비스 that ATFM lists in its Info.plist (NSServices).
/// Finder hands over the chosen files on a pasteboard of its own; nothing is copied to the user's clipboard.
@MainActor
final class FileTagServices: NSObject {
    var edit: (([URL], FileTagEditSession.Focus) -> Void)?
    var star: (([URL]) -> Void)?

    @objc func tagFiles(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let urls = Self.files(on: pasteboard)
        guard !urls.isEmpty else { error.pointee = "파일을 받지 못했어요"; return }
        edit?(urls, .tags)
    }

    @objc func describeFiles(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let urls = Self.files(on: pasteboard)
        guard !urls.isEmpty else { error.pointee = "파일을 받지 못했어요"; return }
        edit?(urls, .note)
    }

    @objc func starFiles(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let urls = Self.files(on: pasteboard)
        guard !urls.isEmpty else { error.pointee = "파일을 받지 못했어요"; return }
        star?(urls)
    }

    static func files(on pasteboard: NSPasteboard) -> [URL] {
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty { return urls }
        if let paths = pasteboard.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String] { return paths.map { URL(fileURLWithPath: $0) } }
        return []
    }
}
