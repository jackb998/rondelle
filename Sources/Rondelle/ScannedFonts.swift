import AppKit

/// The family a picture's text is written again in (F2): among a few families installed with macOS (without serifs,
/// geometric and round, with serifs, narrow, handwritten), the one whose letters have the shape of the page's. Each
/// line is measured; the family is chosen over the document for each text size (see `PDFLayoutTranslate.unify`).
enum ScannedFonts {
    static let usual = "Helvetica Neue"
    static let families = [usual, "Futura", "Georgia", "Avenir Next Condensed", "Noteworthy"]

    /// How far each family's letters are from a line's, lower being closer: how the ink spreads over the rows
    /// (`profile`, see `PageBitmap.profile`) and how wide the line is against its letters' height (`width`). The
    /// height is the small letters', or the capitals' in a line of capitals.
    static func distances(_ text: String, profile: [Float], width: CGFloat, capitals: Bool) -> [String: CGFloat] {
        var result: [String: CGFloat] = [:]
        // (Regular faces only: measured against bold faces too, Helvetica Neue's comes close to most letters.)
        for family in families {
            guard let own = rendered(text, family: family, bold: false, capitals: capitals), own.width > 0, width > 0 else { return [:] }
            let shape = zip(profile, own.profile).reduce(Float(0)) { $0 + abs($1.0 - $1.1) }
            result[family] = CGFloat(shape) + abs(log(own.width / width))
        }
        return result
    }

    /// The size that gives a family's letters the height the page's have, against the size measured for Helvetica
    /// Neue's proportions (small letters 0.52 of the size, capitals 0.72).
    static func factor(_ family: String, capitals: Bool) -> CGFloat {
        guard let h = heights(family) else { return 1 }
        return capitals ? 0.72 / h.cap : 0.52 / h.x
    }

    /// A family's small letters' and capitals' height, per point of size.
    static func heights(_ family: String, bold: Bool = false) -> (x: CGFloat, cap: CGFloat)? {
        guard let font = face(family, bold: bold, size: 1000) else { return nil }
        let ct = font as CTFont
        func top(_ c: Character) -> CGFloat? {
            var units = Array(String(c).utf16)
            var glyph: CGGlyph = 0
            guard CTFontGetGlyphsForCharacters(ct, &units, &glyph, 1), glyph != 0 else { return nil }
            var r = CGRect.zero
            CTFontGetBoundingRectsForGlyphs(ct, .horizontal, &glyph, &r, 1)
            return r.maxY / 1000
        }
        guard let x = top("x"), let cap = top("H"), x > 0.2, cap > x else { return nil }
        return (x, cap)
    }

    /// A line written in a family with its letters' height as the unit: the share of its ink in each tenth of the
    /// unit from two units above the baseline to 0.6 below, and its ink's width in units.
    private static func face(_ family: String, bold: Bool, size: CGFloat) -> NSFont? {
        NSFontManager.shared.font(withFamily: family, traits: bold ? .boldFontMask : [], weight: bold ? 9 : 5, size: size)
    }

    private static func rendered(_ text: String, family: String, bold: Bool, capitals: Bool) -> (profile: [Float], width: CGFloat)? {
        guard let h = heights(family, bold: bold) else { return nil }
        let unit: CGFloat = 32
        guard let font = face(family, bold: bold, size: unit / (capitals ? h.cap : h.x)) else { return nil }
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        let w = Int(CTLineGetTypographicBounds(line, nil, nil, nil).rounded(.up)) + 16
        let height = Int(unit * 2.6) + 16
        guard w > 16, w < 30_000, let ctx = CGContext(data: nil, width: w, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                                       space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let data = ctx.data else { return nil }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: height))
        ctx.setFillColor(gray: 0, alpha: 1)
        let base = 8 + unit * 0.6
        ctx.textPosition = CGPoint(x: 8, y: base)
        CTLineDraw(line, ctx)
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var bins = [Float](repeating: 0, count: 26)
        var minX = Int.max, maxX = -1
        for row in 0..<height {
            // Memory rows run top down.
            let t = (CGFloat(height) - base - (CGFloat(row) + 0.5)) / unit
            let bin = Int(((2 - t) * 10).rounded(.down))
            var n = 0
            for x in 0..<w where bytes[row * ctx.bytesPerRow + x] < 128 {
                n += 1
                minX = min(minX, x)
                maxX = max(maxX, x)
            }
            if bin >= 0, bin < 26 { bins[bin] += Float(n) }
        }
        let total = bins.reduce(0, +)
        guard total > 0, maxX >= minX else { return nil }
        return (bins.map { $0 / total }, CGFloat(maxX - minX + 1) / unit)
    }
}
