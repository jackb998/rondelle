import AppKit

/// «Traduci PDF»: the parts of a text the page draws in another weight or slant than the rest (a label up to its colon,
/// the pieces of a row between its bars), and where the translation has them (C2). Only where it can be told: at a sign
/// both texts have, or around words the translation leaves as they are. Nothing more goes to the translator.
enum StyledParts {
    typealias Block = PDFLayoutTranslate.Block

    /// Characters of a text alike in weight and slant; `own` false in a font of another family.
    private struct Run { var range: Range<Int>; var bold: Bool; var slanted: Bool; var own: Bool; var piece: PDFToWord.Piece
        func like(_ o: Run) -> Bool { bold == o.bold && slanted == o.slanted && own == o.own } }

    private static func heavy(_ weight: String) -> Bool { ["semibold", "bold", "heavy", "black", "ultra"].contains(weight) }

    /// The runs of a block's text, marks alone taken with the run they go with.
    private static func runs(_ block: Block, _ chars: [Character]) -> [Run] {
        guard Set(block.pieces.map(\.font)).count > 1, block.pieces.allSatisfy({ $0.range.upperBound <= chars.count }) else { return [] }
        let family = DocumentFonts.parts(block.pdfFont).family
        var known: [String: (family: String, weight: String, slanted: Bool)] = [:]
        var all: [Run] = []
        for p in block.pieces {
            let name = known[p.font] ?? DocumentFonts.parts(p.font)
            known[p.font] = name
            let run = Run(range: p.range, bold: heavy(name.weight), slanted: name.slanted, own: name.family == family, piece: p)
            if let last = all.last, last.like(run) { all[all.count - 1].range = last.range.lowerBound..<p.range.upperBound } else { all.append(run) }
        }
        func wordy(_ r: Run) -> Bool { chars[r.range].contains { $0.isLetter || $0.isNumber } }
        var result: [Run] = []
        var start: Int?
        let (_, weight, slanted) = DocumentFonts.parts(block.pdfFont)
        for (n, item) in all.enumerated() {
            var r = item
            // (A bar or a dash between two parts, in neither's style: with the one in the text's own.)
            if n > 0, !wordy(r), chars[r.range].contains(where: { signs[1].contains($0) || signs[2].contains($0) }), n + 1 < all.count, !all[n + 1].like(r),
               let last = result.last, !last.like(r), last.bold != heavy(weight) || last.slanted != slanted { start = r.range.lowerBound; continue }
            if let s = start { r.range = s..<r.range.upperBound; start = nil }
            if let last = result.last, last.like(r) || !wordy(r) && !(n + 1 < all.count && all[n + 1].like(r)) {
                result[result.count - 1].range = last.range.lowerBound..<r.range.upperBound
            } else if let last = result.last, !wordy(last), result.count == 1 {
                result[0] = r
                result[0].range = last.range.lowerBound..<r.range.upperBound
            } else { result.append(r) }
        }
        return result
    }

    /// The signs a style may end at, by kind; «–» and «|» as the translator may write them.
    private static let signs: [[Character]] = [[":"], ["│", "|", "¦", "┃"], ["–", "—"], [".", "?", "!"]]

    private static func places(_ kind: Int, in t: [Character]) -> [Int] {
        t.indices.filter { k in
            guard signs[kind].contains(t[k]) else { return false }
            let before = k == 0 || t[k - 1].isWhitespace, after = k + 1 == t.count || t[k + 1].isWhitespace
            switch kind {
            case 0: return before || after
            case 2: return before && after
            case 3: return after || ")]”»\"’'".contains(t[k + 1])
            default: return true
            }
        }
    }

    private static func trimmed(_ r: Range<Int>, _ t: [Character]) -> Range<Int> {
        var (a, b) = (r.lowerBound, r.upperBound)
        while a < b, t[a].isWhitespace { a += 1 }
        while b > a, t[b - 1].isWhitespace { b -= 1 }
        return a..<b
    }

    /// The parts of a block's translation in a style that isn't the block's, as the page draws them.
    static func spans(_ block: Block, _ translation: String) -> [(range: Range<Int>, piece: PDFToWord.Piece, source: Range<Int>)] {
        let chars = Array(block.text), t = Array(translation)
        let list = runs(block, chars)
        guard list.count > 1, list.count <= 60, !t.isEmpty else { return [] }
        let (_, weight, slanted) = DocumentFonts.parts(block.pdfFont)
        func styled(_ r: Run) -> Bool { r.own && (r.bold != heavy(weight) || r.slanted != slanted) }
        // Each end between two runs, at the sign of the same kind and number in the translation.
        var ends: [Int?] = [0]
        for (left, right) in zip(list, list.dropFirst()) {
            let a = trimmed(left.range, chars), b = trimmed(right.range, chars)
            var found: Int?
            for (at, after) in [(a.upperBound - 1, true), (b.lowerBound, false)] where found == nil && chars.indices.contains(at) {
                guard let kind = signs.firstIndex(where: { $0.contains(chars[at]) }) else { continue }
                let here = places(kind, in: chars), there = places(kind, in: t)
                // (A label's colon is its first, whatever the text after it has.)
                guard let n = here.firstIndex(of: at), here.count == there.count || kind == 0 && n == 0 && !there.isEmpty else { continue }
                let end = there[n] + (after ? 1 : 0)
                guard abs(CGFloat(end) / CGFloat(t.count) - CGFloat(right.range.lowerBound) / CGFloat(chars.count)) <= 0.4 else { continue }
                found = end
            }
            ends.append(found)
        }
        ends.append(t.count)
        let sure = ends.compactMap { $0 }
        if zip(sure, sure.dropFirst()).contains(where: { $0 >= $1 }) { ends = [0] + Array(repeating: nil, count: list.count - 1) + [t.count] }
        var result: [(range: Range<Int>, piece: PDFToWord.Piece, source: Range<Int>)] = []
        for (n, run) in list.enumerated() where styled(run) {
            if let a = ends[n], let b = ends[n + 1], case let r = trimmed(a..<b, t), !r.isEmpty {
                result.append((r, run.piece, trimmed(run.range, chars)))
            } else if let (r, source) = same(run.range, chars, t) { result.append((r, run.piece, source)) }
        }
        return result.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    /// The font and colour of the text after a label in bold («Ingredients: salt», «Line 12 │ …»), which the label
    /// may be longer than; nil without one.
    static func afterLabel(_ block: Block) -> PDFToWord.Piece? {
        let chars = Array(block.text)
        let list = runs(block, chars)
        guard list.count > 1, list[0].own, list[0].bold, !list[1].bold, case let a = trimmed(list[0].range, chars), case let b = trimmed(list[1].range, chars), !a.isEmpty, !b.isEmpty,
              signs.contains(where: { $0.contains(chars[a.upperBound - 1]) || $0.contains(chars[b.lowerBound]) }) else { return nil }
        return list.dropFirst().filter(\.own).max { $0.range.count < $1.range.count }?.piece
    }

    /// Words both texts have as often: where the translation has them.
    private static func same(_ range: Range<Int>, _ chars: [Character], _ t: [Character]) -> (Range<Int>, Range<Int>)? {
        var r = trimmed(range, chars)
        while !r.isEmpty, ",.;:".contains(chars[r.upperBound - 1]) { r = r.lowerBound..<r.upperBound - 1 }
        while !r.isEmpty, ",.;:".contains(chars[r.lowerBound]) { r = r.lowerBound + 1..<r.upperBound }
        guard r.count <= 400, chars[r].filter(\.isLetter).count >= 3 else { return nil }
        func all(_ text: [Character]) -> [Int] {
            guard text.count >= r.count else { return [] }
            return (0...(text.count - r.count)).filter { s in
                text[s] == chars[r.lowerBound] && text[s..<s + r.count].elementsEqual(chars[r])
                    && !(s > 0 && text[s - 1].isLetter) && !(s + r.count < text.count && text[s + r.count].isLetter)
            }
        }
        let here = all(chars), there = all(t)
        guard here.count == there.count, let n = here.firstIndex(of: r.lowerBound) else { return nil }
        return (there[n]..<there[n] + r.count, r)
    }

    /// The same, each with the font and the colour the page draws it in, where that font can be used.
    static func places(_ block: Block, _ translation: String, fonts: [String: CGFont]) -> [PDFLinks.Place] {
        let chars = Array(block.text)
        return spans(block, translation).compactMap { s in
            style(s.piece, String(chars[s.source]), of: block, fonts: fonts).map { PDFLinks.Place(range: s.range, link: nil, fixed: false, style: $0, part: true) }
        }
    }

    /// All the parts of a text the translation leaves as it was, in another style or colour than the block's; nil if one
    /// is in another family or in a font that can't be used.
    static func asWritten(_ block: Block, fonts: [String: CGFont]) -> [PDFLinks.Place]? {
        let chars = Array(block.text)
        let family = DocumentFonts.parts(block.pdfFont).family
        var result: [PDFLinks.Place] = []
        for piece in block.pieces where piece.range.upperBound <= chars.count {
            guard chars[piece.range].contains(where: { $0.isLetter || $0.isNumber }),
                  EmbeddedFonts.cleanName(piece.font) != EmbeddedFonts.cleanName(block.pdfFont)
                      || PDFLayoutTranslate.colorKey(piece.color) != PDFLayoutTranslate.colorKey(block.color) else { continue }
            let range = trimmed(piece.range, chars)
            guard DocumentFonts.parts(piece.font).family == family, let style = style(piece, String(chars[range]), of: block, fonts: fonts) else { return nil }
            if let last = result.last, last.style?.pdfFont == piece.font, PDFLayoutTranslate.colorKey(last.style?.color) == PDFLayoutTranslate.colorKey(piece.color),
               chars[last.range.upperBound..<range.lowerBound].allSatisfy(\.isWhitespace) {
                result[result.count - 1].range = last.range.lowerBound..<range.upperBound
            } else { result.append(PDFLinks.Place(range: range, link: nil, fixed: false, style: style, part: true)) }
        }
        return result
    }

    private static func style(_ piece: PDFToWord.Piece, _ text: String, of block: Block, fonts: [String: CGFont]) -> PDFLinks.Style? {
        let name = EmbeddedFonts.cleanName(piece.font)
        let program = fonts[piece.font] ?? fonts[name]
        let installed = NSFont(name: name, size: 12).flatMap { $0.fontName == name ? $0 : nil }
        // (A font that isn't here, in a text whose font isn't either: the installed one that text is set in, in the part's
        // style.)
        guard program.map({ EmbeddedFonts.covers($0, text) }) ?? (installed != nil || block.embedded == nil) else { return nil }
        let (_, weight, slanted) = DocumentFonts.parts(name)
        return PDFLinks.Style(color: piece.color, font: installed, family: block.family, bold: heavy(weight), italic: slanted, embedded: program, pdfFont: piece.font)
    }
}
