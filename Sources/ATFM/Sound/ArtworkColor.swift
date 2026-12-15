import AppKit

/// "적응" colour of the notch visualizer: the colour an album cover is mostly made of, turned into one that
/// shows next to the black of the camera housing.
///
/// The cover is looked at 48 × 48. Pixels with a colour (not grey, white or black) are sorted by hue into
/// 36 bins, each pixel counting by how strong its colour is; the fullest stretch of three neighbouring bins
/// — "the colour there is most of": area times strength, so that a cream background does not outweigh the
/// blue figure standing on it — gives the hue. A cover with no colour to speak of gives silver with the
/// cover's own slight tint (white would vanish on a light menu bar). Done once a song.
enum ArtworkColor {
    static let side = 48
    private static let hueBins = 36
    /// Below this much difference between a pixel's strongest and weakest channel it counts as grey.
    private static let leastChroma = 0.12
    /// Darker than this and a pixel's hue is noise.
    private static let leastValue = 0.16
    /// With fewer coloured pixels than this share, the cover is a black-and-white one.
    private static let leastShare = 0.015
    /// As easy to see as the fixed swatches (the red one has 0.45).
    static let leastLuma = 0.42

    static func dominant(of image: NSImage) -> RGBA? {
        var rect = CGRect(origin: .zero, size: image.size)
        guard let picture = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        return dominant(of: picture)
    }

    static func dominant(of image: CGImage) -> RGBA? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))      // a wide thumbnail is squeezed: the shares stay the same
        guard let data = context.data else { return nil }
        return dominant(rgba: UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: side * side * 4))
    }

    /// `rgba`: premultiplied sRGB, four bytes a pixel. nil when nothing in it is opaque.
    static func dominant(rgba: UnsafeBufferPointer<UInt8>) -> RGBA? {
        var weight = [Double](repeating: 0, count: hueBins)
        var red = weight, green = weight, blue = weight
        var seen = 0.0, coloured = 0.0
        var allRed = 0.0, allGreen = 0.0, allBlue = 0.0
        var index = 0
        while index + 3 < rgba.count {
            defer { index += 4 }
            let alpha = Double(rgba[index + 3]) / 255
            guard alpha > 0.5 else { continue }
            let r = min(1, Double(rgba[index]) / 255 / alpha), g = min(1, Double(rgba[index + 1]) / 255 / alpha), b = min(1, Double(rgba[index + 2]) / 255 / alpha)
            seen += 1
            allRed += r; allGreen += g; allBlue += b
            let high = max(r, g, b), chroma = high - min(r, g, b)
            guard chroma >= leastChroma, high >= leastValue else { continue }
            coloured += 1
            var hue = high == r ? (g - b) / chroma : high == g ? 2 + (b - r) / chroma : 4 + (r - g) / chroma
            hue = (hue / 6).truncatingRemainder(dividingBy: 1)
            if hue < 0 { hue += 1 }
            let bin = min(hueBins - 1, Int(hue * Double(hueBins)))
            let w = chroma
            weight[bin] += w
            red[bin] += r * w; green[bin] += g * w; blue[bin] += b * w
        }
        guard seen > 0 else { return nil }
        guard coloured >= seen * leastShare else {
            return visible(RGBA(r: allRed / seen, g: allGreen / seen, b: allBlue / seen), neutral: true)
        }
        // Three bins together, so that a colour lying across the border of two bins does not lose to a lesser one inside a single bin.
        func stretch(_ centre: Int) -> [Int] { (-1...1).map { (centre + $0 + hueBins) % hueBins } }
        guard let peak = (0..<hueBins).max(by: { a, b in stretch(a).reduce(0) { $0 + weight[$1] } < stretch(b).reduce(0) { $0 + weight[$1] } }) else { return nil }
        let bins = stretch(peak)
        let total = bins.reduce(0) { $0 + weight[$1] }
        guard total > 0 else { return nil }
        return visible(RGBA(r: bins.reduce(0) { $0 + red[$1] } / total, g: bins.reduce(0) { $0 + green[$1] } / total, b: bins.reduce(0) { $0 + blue[$1] } / total))
    }

    /// The same hue, made to show around the notch over any menu bar: as bright as the fixed swatches, never
    /// greyer than a pastel, and — deep blues and reds are dark even at full brightness — lightened until it
    /// is as easy to see as the others. `neutral`: a cover without colour keeps only a trace of its tint, and
    /// is a silver that shows on a dark menu bar and on a light one.
    static func visible(_ color: RGBA, neutral: Bool = false) -> RGBA {
        let high = max(color.r, color.g, color.b), low = min(color.r, color.g, color.b), chroma = high - low
        var hue = 0.0
        if chroma > 0.0001 {
            hue = high == color.r ? (color.g - color.b) / chroma : high == color.g ? 2 + (color.b - color.r) / chroma : 4 + (color.r - color.g) / chroma
            hue = (hue / 6).truncatingRemainder(dividingBy: 1)
            if hue < 0 { hue += 1 }
        }
        var saturation = high > 0 ? chroma / high : 0
        saturation = neutral ? min(saturation, 0.10) : min(0.95, max(saturation, 0.42))
        let value = neutral ? 0.82 : max(high, 0.90)
        // HSB → RGB
        let sector = hue * 6, k = Int(sector) % 6, f = sector - floor(sector)
        let p = value * (1 - saturation), q = value * (1 - saturation * f), t = value * (1 - saturation * (1 - f))
        var (r, g, b): (Double, Double, Double)
        switch k {
        case 0: (r, g, b) = (value, t, p)
        case 1: (r, g, b) = (q, value, p)
        case 2: (r, g, b) = (p, value, t)
        case 3: (r, g, b) = (p, q, value)
        case 4: (r, g, b) = (t, p, value)
        default: (r, g, b) = (value, p, q)
        }
        let seen = luma(r, g, b)
        if seen < leastLuma {
            let mix = (leastLuma - seen) / (1 - seen)       // towards white: the hue stays
            r += (1 - r) * mix; g += (1 - g) * mix; b += (1 - b) * mix
        }
        return RGBA(r: r, g: g, b: b)
    }

    static func luma(_ r: Double, _ g: Double, _ b: Double) -> Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }

    /// 0…360, and how strong (0…1), for the probe's read-out.
    static func hueAndSaturation(_ color: RGBA) -> (hue: Double, saturation: Double) {
        let high = max(color.r, color.g, color.b), chroma = high - min(color.r, color.g, color.b)
        guard chroma > 0.0001, high > 0 else { return (0, 0) }
        var hue = high == color.r ? (color.g - color.b) / chroma : high == color.g ? 2 + (color.b - color.r) / chroma : 4 + (color.r - color.g) / chroma
        hue = (hue * 60).truncatingRemainder(dividingBy: 360)
        if hue < 0 { hue += 360 }
        return (hue, chroma / high)
    }
}
