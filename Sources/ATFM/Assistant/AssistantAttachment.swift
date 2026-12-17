import AppKit
import AVFoundation
import UniformTypeIdentifiers

/// Something handed to the assistant along with a message.
struct AssistantAttachment: Identifiable {
    enum Content {
        case picture(Data, type: String)
        /// The models take pictures, not films: a video goes as a row of stills with their times.
        case film([(time: Double, jpeg: Data)], seconds: Double)
        case pdf(Data)
        case text(String)
    }

    var id = UUID()
    var name: String
    var content: Content
    var thumbnail: NSImage?

    var icon: String {
        switch content {
        case .picture: return "photo"
        case .film: return "film"
        case .pdf: return "doc.richtext"
        case .text: return "doc.text"
        }
    }

    /// How it reads in a request.
    var blocks: [[String: Any]] {
        func text(_ text: String) -> [String: Any] { ["type": "text", "text": text] }
        switch content {
        case .picture(let data, let type):
            return [text("첨부한 이미지: \(name)"), ScreenPicture.imageBlock(data, type)]
        case .film(let stills, let seconds):
            return [text("첨부한 영상: \(name) (길이 \(Self.clock(seconds)), 고르게 뽑은 장면 \(stills.count)장, 소리는 없음)")]
                + stills.flatMap { [text("\(Self.clock($0.time)) 장면"), ScreenPicture.imageBlock($0.jpeg, "image/jpeg")] }
        case .pdf(let data):
            return [text("첨부한 PDF: \(name)"),
                    ["type": "document", "source": ["type": "base64", "media_type": "application/pdf", "data": data.base64EncodedString()] as [String: Any]]]
        case .text(let body):
            return [text("첨부한 파일: \(name)\n<file>\n\(body)\n</file>")]
        }
    }

    static func clock(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded(.down))
        return whole >= 3600 ? String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60) : String(format: "%d:%02d", whole / 60, whole % 60)
    }

    // MARK: Making one

    struct Problem: Error { var message: String }

    static let longestSide: CGFloat = 1568
    static let largestPDF = 20_000_000
    static let longestText = 60_000

    static func picture(_ image: CGImage, name: String) throws -> AssistantAttachment {
        guard let small = shrink(image, to: longestSide), let jpeg = ScreenEye.encode(small, quality: 0.82) else { throw Problem(message: "이미지를 읽지 못했어.") }
        return AssistantAttachment(name: name, content: .picture(jpeg, type: "image/jpeg"), thumbnail: thumbnail(small))
    }

    /// From a file, by what it is. Anything that is neither picture, film, PDF nor text is turned away.
    static func load(_ url: URL) async throws -> AssistantAttachment {
        let name = url.lastPathComponent
        let values = try? url.resourceValues(forKeys: [.contentTypeKey, .fileSizeKey, .isDirectoryKey])
        guard values?.isDirectory != true else { throw Problem(message: "폴더는 첨부할 수 없어. 파일을 골라 줘.") }
        let type = values?.contentType ?? UTType(filenameExtension: url.pathExtension) ?? .data
        let size = values?.fileSize ?? 0
        if type.conforms(to: .image) {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceThumbnailMaxPixelSize: longestSide] as CFDictionary) else { throw Problem(message: "\(name)을(를) 이미지로 읽지 못했어.") }
            return try picture(image, name: name)
        }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return try await film(url, name: name) }
        if type.conforms(to: .pdf) {
            guard size <= largestPDF, let data = try? Data(contentsOf: url) else { throw Problem(message: "PDF는 20MB까지만 보낼 수 있어.") }
            return AssistantAttachment(name: name, content: .pdf(data))
        }
        guard size <= 4_000_000, let data = try? Data(contentsOf: url), !data.prefix(4096).contains(0),
              let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else {
            throw Problem(message: "\(name)은(는) 읽을 수 없는 종류야. 이미지, 영상, PDF, 글 파일을 보내 줘.")
        }
        let cut = text.count > longestText ? String(text.prefix(longestText)) + "\n…(너무 길어서 여기까지만)" : text
        return AssistantAttachment(name: name, content: .text(cut))
    }

    /// Up to a dozen stills, evenly spread.
    static func film(_ url: URL, name: String) async throws -> AssistantAttachment {
        let asset = AVURLAsset(url: url)
        guard let length = try? await asset.load(.duration).seconds, length.isFinite, length > 0 else { throw Problem(message: "\(name)을(를) 영상으로 읽지 못했어.") }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 960, height: 960)
        let slack = CMTime(seconds: min(1, length / 30), preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = slack
        generator.requestedTimeToleranceAfter = slack
        let count = min(12, max(3, Int(length / 2)))
        var stills: [(Double, Data)] = [], first: CGImage?
        for index in 0..<count {
            let time = length * (Double(index) + 0.5) / Double(count)
            guard let image = try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)).image,
                  let jpeg = ScreenEye.encode(image, quality: 0.7) else { continue }
            if first == nil { first = image }
            stills.append((time, jpeg))
        }
        guard !stills.isEmpty else { throw Problem(message: "\(name)에서 장면을 뽑지 못했어.") }
        return AssistantAttachment(name: name, content: .film(stills, seconds: length), thumbnail: first.flatMap(thumbnail))
    }

    /// Pictures and files lying on the clipboard. Plain text is left to the text field.
    static func onPasteboard(_ board: NSPasteboard = .general) -> (files: [URL], picture: CGImage?) {
        let files = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
        if !files.isEmpty { return (files, nil) }
        guard board.string(forType: .string) == nil, let image = NSImage(pasteboard: board) else { return ([], nil) }
        return ([], image.cgImage(forProposedRect: nil, context: nil, hints: nil))
    }

    static func shrink(_ image: CGImage, to side: CGFloat) -> CGImage? {
        let longest = CGFloat(max(image.width, image.height))
        guard longest > side else { return image }
        let scale = side / longest
        let width = Int((CGFloat(image.width) * scale).rounded()), height = Int((CGFloat(image.height) * scale).rounded())
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    private static func thumbnail(_ image: CGImage) -> NSImage? {
        shrink(image, to: 120).map { NSImage(cgImage: $0, size: NSSize(width: $0.width / 2, height: $0.height / 2)) }
    }
}
