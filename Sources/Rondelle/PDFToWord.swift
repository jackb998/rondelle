import AppKit
import CoreGraphics
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// PDF → Word that keeps the pages: same size and margins, one Word page per PDF page, paragraphs rather than one per
/// line, fonts and colours, pictures where they were and, behind the text, a picture of what the PDF draws (table
/// borders, coloured bands, charts). What stays text can be edited; what is drawn can't, and gradients aren't redrawn.
enum PDFToWord {
    /// Pictures and drawings inside one document: past this the file would be of little use, and it has to fit on disk.
    static let maxMediaBytes = 500_000_000
    static let drawingsDPI: CGFloat = 150
    /// The longest side of what is drawn in memory for one page: ≈ 45 MB on A4 proportions.
    static let maxDrawingSide: CGFloat = 4_000

    // MARK: What a page holds

    struct Run {
        var text: String
        let font: NSFont?
        let family: String
        let size: CGFloat
        let bold: Bool
        let italic: Bool
        let underline: Bool
        let color: NSColor?
        /// Read from a picture's pixels: stroke thickness and slant against the letters' height.
        var stroke: CGFloat = 0
        var slant: CGFloat = 0
        var hex: String? {
            guard let c = color?.usingColorSpace(.sRGB) else { return nil }
            let value = String(format: "%02X%02X%02X", Int(c.redComponent * 255 + 0.5), Int(c.greenComponent * 255 + 0.5), Int(c.blueComponent * 255 + 0.5))
            return value == "000000" ? nil : value
        }
    }

    /// One piece of text on one line, in points from the top left of the page as it is shown.
    struct Segment {
        var runs: [Run]
        var x: CGFloat
        var right: CGFloat
        var top: CGFloat
        var bottom: CGFloat
        /// Something drawn just before it (an icon, a check mark in a picture): it opens an item.
        var marked = false
        /// The right edge of a coloured box it sits in (a label in a picture): its text stays inside.
        var edge: CGFloat?
        /// Where its letters' pixels are, when that is more than its line (a slash going below it): what is painted out.
        var ink: CGRect?
        /// Its characters in the page's text, and the gaps between its words wider than a space (a table's cells set
        /// close together): known only for lines measured character by character (see `columns`).
        var characters: NSRange?
        var gaps: [Gap] = []
        /// Cut from the piece on its left at a gap the rows around it have too (a table's cell): never joined back.
        var apart = false
        /// A table's cell cut from its row: its translation gets smaller to stay on its line, never onto a second.
        var cell = false
        /// A sign drawn just before it on the page (a legend's coloured square, a drawn bullet): it starts an item.
        var sign = false
        /// A formula editor's line, its box made its letters' (see `PDFLayoutTranslate.flatten`).
        var flat = false
        /// A picture set in its line follows it (see `PDFLayoutTranslate.joins`).
        var pictured = false
        /// Followed on its row by a cell of figures (a table's label): see `blocks`.
        var tabled = false
        /// What the page draws it in, piece by piece (known only where «Traduci» reads the page, see `readLooks`).
        var looks: [Look] = []
        /// Its characters in the page's text, and which of them the page draws alike (as `looks`; empty if not known).
        var span: NSRange?
        var pieces: [Piece] = []
        #if DEBUG
        /// Gaps of a table's row left uncut (the rule switched off): counted by the layout check.
        var uncut: [String] = []
        #endif
        var size: CGFloat { runs.map(\.size).max() ?? 12 }
        var text: String { runs.map(\.text).joined() }
    }

    /// A piece of a line as the page draws it: its size, its style and how many letters it has.
    struct Look { let size: CGFloat; let bold: Bool; let slanted: Bool; let count: Int; var font = ""; var x: CGFloat = 0; var letters = 1 }

    /// Characters of a text the page draws alike: in one font and colour.
    struct Piece { var range: Range<Int>; var font: String; var size: CGFloat; var color: NSColor? }

    /// A gap between two words of a line, in points, and where the word after it starts in the page's text.
    struct Gap { var from: CGFloat; var to: CGFloat; var at: Int }

    enum Alignment { case left, center, right, justified }

    struct Paragraph {
        var runs: [Run]
        var top: CGFloat
        var left: CGFloat
        var firstLine: CGFloat = 0
        var right: CGFloat
        var leading: CGFloat
        var lines = 1
        var alignment = Alignment.left
        /// Where the other pieces of a row start, for a row laid out in columns.
        var tabs: [CGFloat] = []
        var lineRights: [CGFloat] = []
    }

    struct Picture {
        let file: String
        let rect: CGRect
        var behindText: Bool
    }

    struct Page {
        var size: CGSize
        /// Where the text starts and ends on pages of this size: the margins.
        var bodyLeft: CGFloat
        var bodyRight: CGFloat
        var paragraphs: [Paragraph]
        var pictures: [Picture]
    }

    // MARK: Reading the text

    private static func cleanFamily(_ font: NSFont) -> String {
        // Fonts embedded in a PDF are named «ABCDEF+Arial-BoldMT»; a font that isn't on this Mac has only that name.
        var name = font.familyName ?? font.fontName
        if name.count > 7, name[name.index(name.startIndex, offsetBy: 6)] == "+" { name = String(name.dropFirst(7)) }
        if let dash = name.firstIndex(of: "-") { name = String(name[..<dash]) }
        return name
    }

    private static func runs(of text: NSAttributedString) -> [Run] {
        var result: [Run] = []
        let whole = NSRange(location: 0, length: text.length)
        text.enumerateAttributes(in: whole, options: []) { attributes, range, _ in
            let piece = text.attributedSubstring(from: range).string.replacingOccurrences(of: "\n", with: "")
            guard !piece.isEmpty else { return }
            let font = attributes[.font] as? NSFont
            let traits = font?.fontDescriptor.symbolicTraits ?? []
            let name = font?.fontName.lowercased() ?? ""
            result.append(Run(text: piece, font: font, family: font.map(cleanFamily) ?? "Helvetica", size: font?.pointSize ?? 12,
                              bold: traits.contains(.bold) || name.contains("bold") || name.contains("black"),
                              italic: traits.contains(.italic) || name.contains("italic") || name.contains("oblique"),
                              underline: (attributes[.underlineStyle] as? Int ?? 0) != 0,
                              color: attributes[.foregroundColor] as? NSColor))
        }
        return result
    }

    static func segments(of page: PDFPage) -> (items: [Segment], size: CGSize) {
        let bounds = page.bounds(for: .cropBox)
        let transform = page.transform(for: .cropBox)
        let shown = bounds.applying(transform)
        var items: [Segment] = []
        let chars = page.string as NSString?
        for line in page.selection(for: bounds)?.selectionsByLine() ?? [] {
            guard let text = line.attributedString else { continue }
            let pieces = runs(of: text)
            guard !pieces.isEmpty, !pieces.allSatisfy({ $0.text.allSatisfy(\.isWhitespace) }) else { continue }
            let rect = line.bounds(for: page).applying(transform)
            let whole = Segment(runs: pieces, x: rect.minX - shown.minX, right: rect.maxX - shown.minX,
                                top: shown.maxY - rect.maxY, bottom: shown.maxY - rect.minY)
            items += columns(of: whole, line: line, text: text, page: page, transform: transform, left: shown.minX, chars: chars)
        }
        return (items, shown.size)
    }

    /// A table's row PDFKit gives as one line with its cells set close («Mean SD Min», «Pied Temps de marche [h]»,
    /// a long label and its figures): cut at a gap between words wider than a space where the rows just above and
    /// below are empty too and have text on both sides of it (the table's columns). A paragraph's spaces are
    /// narrower, and the lines around it have letters there. `cut` false only counts the gaps (layout check).
    static func cells(_ items: [Segment], page: PDFPage, cut: Bool = true) -> [Segment] {
        let rows = Self.rows(items, joining: false)
        let chars = page.string as NSString?
        let letters = { (w: String) in w.contains(where: \.isLetter) }
        // The words on each side of a gap.
        func words(_ g: Gap, of s: Segment) -> (String, String) {
            guard let chars, let range = s.characters, range.upperBound <= chars.length else { return ("", "") }
            let line = chars.substring(with: range) as NSString
            let at = max(0, min(line.length, g.at - range.location))
            return (line.substring(to: at).split(whereSeparator: \.isWhitespace).last.map(String.init) ?? "",
                    line.substring(from: at).split(whereSeparator: \.isWhitespace).first.map(String.init) ?? "")
        }
        // Most spaces between words a little wide on a long line: a font of fixed width (a listing, whose lines line
        // up their spaces) or a stretched line, not a table's row (whose gaps are wider still).
        func listing(_ s: Segment) -> Bool {
            guard !s.gaps.isEmpty, let chars, let range = s.characters, range.upperBound <= chars.length else { return false }
            let tokens = chars.substring(with: range).split(whereSeparator: \.isWhitespace).map(String.init)
            let pairs = zip(tokens, tokens.dropFirst()).filter { letters($0.0) && letters($0.1) }.count
            let wide = s.gaps.filter { let (a, b) = words($0, of: s); return letters(a) && letters(b) }.map { $0.to - $0.from }.sorted()
            return pairs >= 5 && wide.count * 10 >= pairs * 6 && wide[wide.count / 2] < s.size * 0.9
        }
        var result: [Segment] = []
        for (r, row) in rows.enumerated() {
            for s in row {
                guard !s.gaps.isEmpty, let range = s.characters, !listing(s) else { result.append(s); continue }
                let middle = (s.top + s.bottom) / 2
                func center(_ row: [Segment]) -> CGFloat { row.map { ($0.top + $0.bottom) / 2 }.reduce(0, +) / CGFloat(row.count) }
                let near = { (k: Int) in abs(center(rows[k]) - middle) <= s.size * 4 }
                let above = (0..<r).reversed().prefix { near($0) }.prefix(2)
                let below = ((r + 1)..<rows.count).prefix { near($0) }.prefix(2)
                let around = Array(above) + Array(below)
                let cuts = s.gaps.filter { g in
                    // (Not a contents entry's page number after its leader dots.)
                    let before = words(g, of: s).0
                    guard g.to - g.from >= s.size * 0.4, !before.hasSuffix(".."), !before.hasSuffix("…"), before != "." else { return false }
                    let m = (g.from + g.to) / 2, w = s.size * 0.1
                    let agree = around.filter { k in
                        let other = rows[k]
                        // Text on both sides of the gap, under the line's own span.
                        guard other.contains(where: { $0.x < m && $0.right > s.x - s.size }),
                              other.contains(where: { $0.right > m && $0.x < s.right + s.size }) else { return false }
                        // Nothing there: no piece across it, or a piece with a wide gap of its own across it (not a
                        // listing's space).
                        return !other.contains { o in
                            o.x < m + w && o.right > m - w && (!o.gaps.contains { $0.from <= m - w && $0.to >= m + w } || listing(o))
                        }
                    }
                    return agree.count >= 2
                }
                guard !cuts.isEmpty else { result.append(s); continue }
                guard cut else {
                    var counted = s
                    #if DEBUG
                    counted.uncut = cuts.map { g in "«\(s.text.prefix(30))» x\(Int(g.from))-\(Int(g.to))" }
                    #endif
                    result.append(counted)
                    continue
                }
                var start = range.location, x = s.x
                for (n, g) in (cuts + [Gap(from: s.right, to: s.right, at: range.upperBound)]).enumerated() {
                    guard g.at > start, let selected = page.selection(for: NSRange(location: start, length: g.at - start))?.attributedString else { continue }
                    let found = runs(of: selected)
                    if !found.isEmpty, !found.allSatisfy({ $0.text.allSatisfy(\.isWhitespace) }) {
                        var piece = Segment(runs: found, x: x, right: g.from, top: s.top, bottom: s.bottom, marked: n == 0 && s.marked, edge: s.edge)
                        piece.characters = NSRange(location: start, length: g.at - start)
                        piece.span = piece.characters
                        piece.gaps = s.gaps.filter { $0.at > start && $0.at < g.at }
                        piece.apart = n > 0 || s.apart
                        piece.cell = true
                        result.append(piece)
                    }
                    start = g.at
                    x = g.to
                }
            }
        }
        return result
    }

    /// PDFKit gives a table's row as one line: «Voce   100   200». Gaps wider than a line and a half separate its columns.
    /// Characters are measured only on lines wider than their text would be, so ordinary text costs nothing here.
    private static func columns(of whole: Segment, line: PDFSelection, text: NSAttributedString, page: PDFPage, transform: CGAffineTransform, left: CGFloat,
                                chars: NSString?) -> [Segment] {
        let count = line.numberOfTextRanges(on: page)
        #if DEBUG
        if ProcessInfo.processInfo.environment["RONDELLE_SEG_TRACE"] != nil {
            let r0 = line.range(at: 0, on: page)
            fputs("riga «\(text.string.prefix(30))» ranges \(count) len \(r0.length) loc \(r0.location) w \(Int(whole.right - whole.x)) sizes \(whole.runs.map(\.size))\n", stderr)
        }
        #endif
        // Pieces of text far apart in the page's drawing that PDFKit puts on one line (a figure's label on the left
        // page, a sentence on the right one): each piece on its own, at its own place, then cut at its gaps as below.
        if count > 1 {
            var result: [Segment] = []
            for r in 0..<count {
                let characters = line.range(at: r, on: page)
                guard characters.location != NSNotFound, characters.length > 0, let selection = page.selection(for: characters),
                      let selected = selection.attributedString else { continue }
                let found = runs(of: selected)
                guard !found.isEmpty, !found.allSatisfy({ $0.text.allSatisfy(\.isWhitespace) }) else { continue }
                let rect = selection.bounds(for: page).applying(transform)
                // `whole.top` is the page's top less the line's top: the same measure for the piece.
                let top = whole.top + line.bounds(for: page).applying(transform).maxY - rect.maxY
                let piece = Segment(runs: found, x: rect.minX - left, right: rect.maxX - left, top: top, bottom: top + rect.height)
                if selection.numberOfTextRanges(on: page) == 1 {
                    result += columns(of: piece, line: selection, text: selected, page: page, transform: transform, left: left, chars: chars)
                } else {
                    result.append(piece)
                }
            }
            return result.isEmpty ? [whole] : result
        }
        let characters = line.range(at: 0, on: page)
        var whole = whole
        whole.span = characters
        // Two lines PDFKit gives as one (a sentence going on below): taller than two of its lines. Each line apart.
        let tall = whole.bottom - whole.top > whole.size * 2.2
        // Against the smallest letters on the line: a large figure beside small text makes the line look full.
        let spread = (whole.right - whole.x) / CGFloat(max(1, characters.length)) / (whole.runs.map(\.size).min() ?? whole.size)
        // Cut at wide gaps on lines wider than their text. Lines a little less wide (a table's row with a long label)
        // are only measured: the gaps between their words are noted, for `cells`.
        let wide = tall || spread > 0.55
        guard characters.location != NSNotFound, characters.length > 2, wide || spread > 0.48 else { return [whole] }
        var gaps: [Gap] = []
        var inkEnd: CGFloat?
        func blank(_ i: Int) -> Bool {
            guard let chars, i < chars.length, let c = UnicodeScalar(chars.character(at: i)) else { return false }
            return CharacterSet.whitespacesAndNewlines.contains(c)
        }
        var result: [Segment] = []
        var lineOf: [Int] = []
        var start = characters.location
        // Each character's place through a selection: `characterBounds(at:)` is off by a few characters on some PDFs.
        // (PDFKit gives every character the whole line's height: lines it joined are told apart by going back left.)
        func place(_ i: Int) -> CGRect { (page.selection(for: NSRange(location: i, length: 1))?.bounds(for: page) ?? .zero).applying(transform) }
        var previous = place(start)
        var startX = tall && previous.width > 0.01 ? previous.minX - left : whole.x
        var farthest = previous.maxX
        var lineNo = 0
        func piece(_ range: NSRange, x: CGFloat, right: CGFloat) {
            guard let selected = page.selection(for: range)?.attributedString else { return }
            let found = runs(of: selected)
            if !found.isEmpty, !found.allSatisfy({ $0.text.allSatisfy(\.isWhitespace) }) {
                var s = Segment(runs: found, x: x, right: right, top: whole.top, bottom: whole.bottom)
                s.characters = range
                s.span = range
                s.gaps = gaps.filter { $0.at > range.location && $0.at < range.upperBound }
                result.append(s)
                lineOf.append(lineNo)
            }
        }
        let firstX = startX
        var skipped = false
        if !blank(start), previous.width > 0.01 { inkEnd = previous.maxX }
        // The narrowest and broadest letters: all alike, the font is one of fixed width (a listing), whose spaces
        // are as wide as its letters, and its gaps between words tell nothing.
        var narrow = CGFloat.infinity, broad: CGFloat = 0, letters = 0
        for i in (characters.location + 1)..<(characters.location + characters.length) {
            let bounds = place(i)
            let space = blank(i)
            // A space PDFKit puts between far pieces of text spans the gap: no glyph is that wide. And some have no width.
            guard bounds.width > 0.01, bounds.width < whole.size * 1.5 else { skipped = true; continue }
            let back = tall && bounds.minX < previous.minX - whole.size * 3
            if wide, back || bounds.minX - previous.maxX > whole.size * 1.5 {
                piece(NSRange(location: start, length: i - start), x: startX, right: (tall ? farthest : previous.maxX) - left)
                if back { lineNo += 1 }
                start = i
                // The next line's first characters had no place («des» before «Échelettes»): it starts where the first did.
                startX = back && skipped ? min(firstX, bounds.minX - left) : bounds.minX - left
                farthest = bounds.maxX
                inkEnd = nil
            } else {
                farthest = max(farthest, bounds.maxX)
            }
            // From the last letter to this one: a gap well over a space (a space is a quarter of the size or so).
            if !space, let end = inkEnd, bounds.minX - end >= whole.size * 0.4 {
                #if DEBUG
                if ProcessInfo.processInfo.environment["RONDELLE_SEG_TRACE"] != nil {
                    fputs("gap «\(text.string.prefix(24))» x\(Int(end - left))-\(Int(bounds.minX - left)) em \(String(format: "%.2f", (bounds.minX - end) / whole.size))\n", stderr)
                }
                #endif
                gaps.append(Gap(from: end - left, to: bounds.minX - left, at: i))
            }
            if !space {
                inkEnd = bounds.maxX
                narrow = min(narrow, bounds.width); broad = max(broad, bounds.width); letters += 1
            }
            previous = bounds
            skipped = false
        }
        if letters >= 8, broad - narrow < whole.size * 0.04 {
            gaps = []
            for k in result.indices { result[k].gaps = [] }
        }
        guard !result.isEmpty else {
            var measured = whole
            measured.characters = characters
            measured.gaps = gaps
            return [measured]
        }
        piece(NSRange(location: start, length: characters.upperBound - start), x: startX, right: tall ? farthest - left : whole.right)
        // Lines told apart share the height PDFKit gave them all: one usual leading apart (1.2 times the size).
        if lineNo > 0 {
            let height = whole.bottom - whole.top
            let pitch = min(whole.size * 1.2, height / CGFloat(lineNo + 1))
            let one = height - pitch * CGFloat(lineNo)
            for k in result.indices {
                result[k].top = whole.top + pitch * CGFloat(lineOf[k])
                result[k].bottom = result[k].top + one
            }
        }
        return result
    }

    /// Segments side by side on the same line, top to bottom.
    static func rows(_ segments: [Segment], joining: Bool = true) -> [[Segment]] {
        var result: [[Segment]] = []
        for segment in segments.sorted(by: { $0.top < $1.top }) {
            let middle = (segment.top + segment.bottom) / 2
            if let last = result.last?.first, middle > last.top, middle < last.bottom,
               (last.top + last.bottom) / 2 > segment.top, (last.top + last.bottom) / 2 < segment.bottom {
                result[result.count - 1].append(segment)
            } else {
                result.append([segment])
            }
        }
        return result.map { row in
            // Pieces with a word's space between them are one piece.
            var joined: [Segment] = []
            for segment in row.sorted(by: { $0.x < $1.x }) {
                // (Not a label's pill and the text after it: read apart on purpose, each with its own letters. Nor
                // a table's cell cut from its row.)
                if joining, var last = joined.last, segment.x - last.right < last.size, last.edge == nil, segment.edge == nil, !segment.apart {
                    let known = !last.pieces.isEmpty && !segment.pieces.isEmpty
                    if segment.x - last.right > last.size * 0.15, var space = last.runs.last {
                        space.text = " "
                        last.runs.append(space)
                    }
                    let offset = last.text.count
                    last.pieces = known ? last.pieces + segment.pieces.map { var p = $0; p.range = p.range.lowerBound + offset..<p.range.upperBound + offset; return p } : []
                    last.runs += segment.runs
                    last.right = max(last.right, segment.right)
                    last.top = min(last.top, segment.top)
                    last.bottom = max(last.bottom, segment.bottom)
                    if let a = last.ink, let b = segment.ink { last.ink = a.union(b) }
                    #if DEBUG
                    last.uncut += segment.uncut
                    #endif
                    joined[joined.count - 1] = last
                } else {
                    joined.append(segment)
                }
            }
            return joined
        }
    }

    // MARK: Lines into paragraphs

    /// The text of a line wrapped here on its own: the next line's first word wouldn't have fitted on it.
    private static func wrapped(_ line: Segment, _ next: Segment, limit: CGFloat) -> Bool {
        let text = next.text
        let word = text.prefix { !$0.isWhitespace }
        guard !word.isEmpty, !text.isEmpty else { return false }
        let width = (next.right - next.x) * CGFloat(word.count + 1) / CGFloat(text.count)
        return line.right + width >= limit - 2
    }

    static func startsAList(_ text: String) -> Bool {
        guard let first = text.first else { return false }
        if "•·‣▪◦–—-*".contains(first) { return true }
        let head = text.prefix(4)
        return head.first?.isNumber == true && (head.contains(".") || head.contains(")")) && head.contains(" ")
    }

    private static func paragraphs(of rows: [[Segment]], bodyLeft: CGFloat, bodyRight: CGFloat) -> [Paragraph] {
        var result: [Paragraph] = []
        var previous: Segment?
        for row in rows {
            guard row.count == 1 else {
                let first = row[0]
                result.append(Paragraph(runs: row.enumerated().flatMap { index, segment -> [Run] in
                    guard index > 0, var tab = segment.runs.first else { return segment.runs }
                    tab.text = "\t"
                    return [tab] + segment.runs
                }, top: row.map(\.top).min() ?? first.top, left: first.x - bodyLeft, right: 0,
                   leading: max(first.bottom - first.top, first.size * 1.1), tabs: row.dropFirst().map { $0.x - bodyLeft }))
                previous = nil
                continue
            }
            let line = row[0]
            if let last = previous, var paragraph = result.last {
                let distance = line.top - last.top
                let flush = abs(line.x - bodyLeft - paragraph.left - paragraph.firstLine) < 3 || abs(line.x - bodyLeft - paragraph.left) < 3
                let indented = paragraph.lines == 1 && last.x - line.x > 3 && last.x - line.x < 40
                let sameSize = abs(line.size - last.size) < 0.6
                let steady = distance > line.size * 0.9 && distance < line.size * 1.8
                    && (paragraph.lines == 1 || abs(distance - paragraph.leading) < 1.5)
                if sameSize, steady, flush || indented, wrapped(last, line, limit: bodyRight), !startsAList(line.text) {
                    if var space = paragraph.runs.last {
                        if space.text.hasSuffix("-"), line.text.first?.isLowercase == true, space.text.count > 1 {
                            paragraph.runs[paragraph.runs.count - 1].text.removeLast()
                        } else if !space.text.hasSuffix(" ") {
                            space.text = " "
                            paragraph.runs.append(space)
                        }
                    }
                    if indented {
                        paragraph.firstLine = last.x - line.x
                        paragraph.left = line.x - bodyLeft
                    }
                    paragraph.runs += line.runs
                    paragraph.leading = paragraph.lines == 1 ? distance : (paragraph.leading * CGFloat(paragraph.lines - 1) + distance) / CGFloat(paragraph.lines)
                    paragraph.lines += 1
                    paragraph.lineRights.append(line.right)
                    paragraph.right = max(paragraph.right, line.right)
                    result[result.count - 1] = paragraph
                    previous = line
                    continue
                }
            }
            result.append(Paragraph(runs: line.runs, top: line.top, left: line.x - bodyLeft, right: line.right,
                                    leading: max(line.bottom - line.top, line.size * 1.1), lineRights: [line.right]))
            previous = line
        }
        return result.map { finished($0, bodyLeft: bodyLeft, bodyRight: bodyRight) }
    }

    /// Alignment, from where the lines end; and `right` from the page's right edge from now on.
    private static func finished(_ paragraph: Paragraph, bodyLeft: CGFloat, bodyRight: CGFloat) -> Paragraph {
        var result = paragraph
        guard paragraph.tabs.isEmpty else { return result }
        let width = bodyRight - bodyLeft
        let gapLeft = paragraph.left, gapRight = bodyRight - paragraph.right
        if paragraph.lines == 1 {
            if gapLeft > 15, abs(gapLeft - gapRight) < 4 {
                result.alignment = .center
                result.left = 0
                result.right = 0
                return result
            }
            if gapRight < 2, gapLeft > width * 0.3 {
                result.alignment = .right
                result.left = 0
                result.right = 0
                return result
            }
            result.right = 0   // a single line: room to the right does no harm, and a wider font doesn't wrap
            return result
        }
        let ends = paragraph.lineRights.dropLast()
        if paragraph.lines >= 3, let low = ends.min(), let high = ends.max(), high - low < 1.5 { result.alignment = .justified }
        result.right = max(0, gapRight - 0.5)
        return result
    }

    // MARK: Pictures and drawings

    /// Replays what a page draws, leaving out the text: on a bitmap for what is drawn, as a list for the pictures.
    /// Bounded like every other reading of a page: `PDFTextScan.check` has already counted these operators.
    final class Replay {
        struct Found { let stream: CGPDFStreamRef; let rect: CGRect }

        let context: CGContext
        let origin: CGAffineTransform
        let height: CGFloat
        var found: [Found] = []
        var invisibleText = false
        var visibleText = false
        /// «Traduci» keeping the layout: pictures are drawn too, and what can't be redrawn faithfully is noted.
        var drawsImages = false
        var unsupported = false
        /// Why, for the layout trace.
        var reason = ""
        #if DEBUG
        /// Layout trace only: what the page uses that the replay doesn't follow (blend modes, alphas).
        var notes: [String] = []
        /// Layout check only: blends and faded groups painted plainly (with `RONDELLE_B3_OFF`), counted per page.
        var missed: [String] = []
        #endif
        /// Blend modes and faded transparency groups drawn as the PDF says (switched off for measuring with
        /// `RONDELLE_B3_OFF`, test builds only): painted plainly, a «Multiply» box hides what it should tint and a
        /// faded group shows the shapes inside it that cover each other.
        #if DEBUG
        static let blendRules = ProcessInfo.processInfo.environment["RONDELLE_B3_OFF"] == nil
        #else
        static let blendRules = true
        #endif
        private static let blendModes: [String: CGBlendMode] = [
            "Normal": .normal, "Compatible": .normal, "Multiply": .multiply, "Screen": .screen, "Overlay": .overlay, "Darken": .darken,
            "Lighten": .lighten, "ColorDodge": .colorDodge, "ColorBurn": .colorBurn, "HardLight": .hardLight, "SoftLight": .softLight,
            "Difference": .difference, "Exclusion": .exclusion, "Hue": .hue, "Saturation": .saturation, "Color": .color, "Luminosity": .luminosity]
        /// The transparency groups being drawn, innermost last: whether a blend inside one comes out as in the PDF
        /// (an isolated group blends with nothing under it, so it is drawn as a layer of its own; a non-isolated one
        /// blends with the page, so it is drawn on it).
        private var groups: [Bool] = []
        /// How many saved states belong to the forms being drawn: a form's stray `Q` doesn't undo the page's.
        private var stackFloor = 0
        /// The text's lines (points, top left): a thin line drawn just under one, no longer than it, is its underline.
        /// It is left out and noted, so that it can be drawn under the translated text, at that text's length.
        var underlineSpots: [CGRect] = []
        var underlined: Set<Int> = []
        /// Where each line's underlines are.
        var underlines: [Int: [CGRect]] = [:]
        private var textMode = 0
        private var depth = 0
        /// Where each piece of text starts (points, top left, on its baseline) and in which of the PDF's fonts:
        /// PDFKit names a font it can't load after the one it shows instead.
        /// `angle`: how far the piece's baseline is turned on the page as it is shown (degrees, 0 for a level line).
        /// A piece of text where it starts, in its font, at its angle, with how many bytes of codes it shows.
        struct Shown { let point: CGPoint; let font: String; let angle: CGFloat; var count = 1; var size: CGFloat = 0; var letters = 1 }
        var collectsText = false
        var shown: [Shown] = []
        private var textMatrix = CGAffineTransform.identity
        private var lineMatrix = CGAffineTransform.identity
        private var textLeading: CGFloat = 0
        private var fontName = ""
        private var fontSize: CGFloat = 0
        /// Its letters are written with two bytes each.
        private var fontWide = false
        /// Optional content (layers) the document has switched off, and how deep inside it the drawing is.
        private var hiddenGroups = Set<Int>()
        private var marked: [Bool] = []
        private var hiddenDepth = 0
        private var pendingClip: CGPathFillRule?
        private struct Paint { var fillAlpha: CGFloat = 1; var strokeAlpha: CGFloat = 1; var fillSpace = Space.other; var strokeSpace = Space.other; var skipFill = false; var skipStroke = false
            var blend = CGBlendMode.normal }
        private enum Space { case pattern, tint, other }
        private var paint = Paint()
        private var saved: [Paint] = []

        init?(_ page: CGPDFPage, size: CGSize, scale: CGFloat) {
            guard let context = CGContext(data: nil, width: max(Int(size.width * scale), 1), height: max(Int(size.height * scale), 1), bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            self.context = context
            height = size.height
            context.scaleBy(x: scale, y: scale)
            origin = context.ctm
            context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
            hiddenGroups = Self.switchedOff(page)
        }

        /// On a context of the caller's (a PDF page): the same drawing, the same coordinates.
        init(drawingOn context: CGContext, page: CGPDFPage, size: CGSize) {
            self.context = context
            height = size.height
            origin = context.ctm
            drawsImages = true
            context.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
            hiddenGroups = Self.switchedOff(page)
        }

        /// The layers the document shows switched off.
        private static func switchedOff(_ page: CGPDFPage) -> Set<Int> {
            var result = Set<Int>()
            var properties: CGPDFDictionaryRef?, defaults: CGPDFDictionaryRef?, off: CGPDFArrayRef?
            guard let catalog = page.document?.catalog, CGPDFDictionaryGetDictionary(catalog, "OCProperties", &properties), let properties,
                  CGPDFDictionaryGetDictionary(properties, "D", &defaults), let defaults,
                  CGPDFDictionaryGetArray(defaults, "OFF", &off), let off else { return result }
            for i in 0..<min(CGPDFArrayGetCount(off), 10_000) {
                var group: CGPDFDictionaryRef?
                if CGPDFArrayGetDictionary(off, i, &group), let group { result.insert(unsafeBitCast(group, to: Int.self)) }
            }
            return result
        }

        /// A layer, or a set of layers shown when any of them is on.
        private func isHidden(_ group: CGPDFDictionaryRef) -> Bool {
            guard !hiddenGroups.isEmpty else { return false }
            var members: CGPDFArrayRef?
            var single: CGPDFDictionaryRef?
            if CGPDFDictionaryGetArray(group, "OCGs", &members), let members {
                let count = CGPDFArrayGetCount(members)
                return count > 0 && (0..<count).allSatisfy { i in
                    var member: CGPDFDictionaryRef?
                    return CGPDFArrayGetDictionary(members, i, &member) && member.map { hiddenGroups.contains(unsafeBitCast($0, to: Int.self)) } == true
                }
            }
            if CGPDFDictionaryGetDictionary(group, "OCGs", &single), let single { return hiddenGroups.contains(unsafeBitCast(single, to: Int.self)) }
            return hiddenGroups.contains(unsafeBitCast(group, to: Int.self))
        }

        private func beginMarked(_ scanner: CGPDFScannerRef, withProperties: Bool) {
            var hidden = false
            if withProperties {
                var object: CGPDFObjectRef?
                var tag: UnsafePointer<CChar>?
                if CGPDFScannerPopObject(scanner, &object), CGPDFScannerPopName(scanner, &tag), let tag, strcmp(tag, "OC") == 0, let object {
                    var group: CGPDFDictionaryRef?
                    var name: UnsafePointer<CChar>?
                    if CGPDFObjectGetValue(object, .name, &name), let name,
                       let found = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), "Properties", name) {
                        CGPDFObjectGetValue(found, .dictionary, &group)
                    } else {
                        CGPDFObjectGetValue(object, .dictionary, &group)
                    }
                    if let group { hidden = isHidden(group) }
                }
            }
            marked.append(hidden)
            if hidden { hiddenDepth += 1 }
        }

        private func moveText(_ x: CGFloat, _ y: CGFloat) {
            lineMatrix = CGAffineTransform(translationX: x, y: y).concatenating(lineMatrix)
            textMatrix = lineMatrix
        }

        /// Only the start of each piece: the letters' widths aren't followed, so a piece written right after
        /// another without moving is noted where the line started.
        private func noteShown(count: Int) {
            guard collectsText, !fontName.isEmpty else { return }
            let m = textMatrix.concatenating(context.ctm).concatenating(origin.inverted())
            let p = CGPoint.zero.applying(m)
            // The size as drawn: the font's size times the text's own scale upward.
            shown.append(Shown(point: CGPoint(x: p.x, y: height - p.y), font: fontName, angle: atan2(m.b, m.a) * 180 / .pi, count: max(1, count),
                               size: fontSize * (m.c * m.c + m.d * m.d).squareRoot(), letters: max(1, fontWide ? count / 2 : count)))
        }

        private func noteText(count: Int = 1) {
            guard hiddenDepth == 0 else { return }
            noteShown(count: count)
            if textMode == 3 { invisibleText = true } else { visibleText = true }
            if textMode >= 4 { unsupported = true; reason += "clip-text " }   // text that also clips what follows
        }

        private func endMarked() {
            if marked.popLast() == true { hiddenDepth -= 1 }
        }

        func run(_ page: CGPDFPage) {
            scan(CGPDFContentStreamCreateWithPage(page))
        }

        private func scan(_ stream: CGPDFContentStreamRef) {
            let scanner = CGPDFScannerCreate(stream, Self.table, Unmanaged.passUnretained(self).toOpaque())
            CGPDFScannerScan(scanner)
            CGPDFScannerRelease(scanner)
            CGPDFContentStreamRelease(stream)
        }

        private func numbers(_ scanner: CGPDFScannerRef, _ count: Int) -> [CGFloat]? {
            var values = [CGFloat](repeating: 0, count: count)
            for i in stride(from: count - 1, through: 0, by: -1) {
                var number: CGPDFReal = 0
                guard CGPDFScannerPopNumber(scanner, &number) else { return nil }
                values[i] = number
            }
            return values
        }

        private func finishPath(_ draw: CGPathDrawingMode?) {
            if draw != nil, pendingClip == nil, !underlineSpots.isEmpty, !context.isPathEmpty {
                let r = context.boundingBoxOfPath.applying(context.ctm.concatenating(origin.inverted()))
                let box = CGRect(x: r.minX, y: height - r.maxY, width: r.width, height: r.height)
                if box.height <= 1.6, box.width > 4, let line = underlineSpots.firstIndex(where: {
                    box.minY >= $0.maxY - 2.5 && box.minY <= $0.maxY + 3 && box.minX >= $0.minX - 3 && box.maxX <= $0.maxX + 3
                }) {
                    underlined.insert(line)
                    underlines[line, default: []].append(box)
                    context.beginPath()
                    return
                }
            }
            let path = pendingClip != nil ? context.path : nil
            if let draw, hiddenDepth == 0 {
                // What can't be painted (a pattern, a shading) is left out, not drawn in the wrong colour.
                let even = draw == .eoFill || draw == .eoFillStroke
                let fills = draw != .stroke && !paint.skipFill
                let strokes = (draw == .stroke || draw == .fillStroke || draw == .eoFillStroke) && !paint.skipStroke
                if (draw != .stroke && paint.skipFill) || (draw != .fill && draw != .eoFill && paint.skipStroke) { unsupported = true; reason += "pattern " }
                if fills || strokes {
                    context.setAlpha(fills ? paint.fillAlpha : paint.strokeAlpha)
                    context.drawPath(using: fills && strokes ? (even ? .eoFillStroke : .fillStroke) : fills ? (even ? .eoFill : .fill) : .stroke)
                } else {
                    context.beginPath()
                }
            } else {
                context.beginPath()
            }
            if let rule = pendingClip {
                if let path { context.addPath(path) }
                context.clip(using: rule)
                pendingClip = nil
            }
        }

        private func setColor(_ scanner: CGPDFScannerRef, stroke: Bool) {
            let space = stroke ? paint.strokeSpace : paint.fillSpace
            var values: [CGFloat] = []
            var number: CGPDFReal = 0
            while values.count < 32, CGPDFScannerPopNumber(scanner, &number) { values.insert(number, at: 0) }
            if space == .pattern || values.isEmpty {
                if stroke { paint.skipStroke = true } else { paint.skipFill = true }
                return
            }
            if stroke { paint.skipStroke = false } else { paint.skipFill = false }
            let color: CGColor?
            switch (space, values.count) {
            case (.tint, _): color = CGColor(gray: 1 - (values.first ?? 1), alpha: 1)   // a spot colour: its tint, in grey
            case (_, 1): color = CGColor(gray: values[0], alpha: 1)
            case (_, 3): color = CGColor(srgbRed: values[0], green: values[1], blue: values[2], alpha: 1)
            case (_, 4): color = CGColor(colorSpace: CGColorSpace(name: CGColorSpace.genericCMYK)!, components: values + [1])
            default: color = nil
            }
            guard let color else {
                if stroke { paint.skipStroke = true } else { paint.skipFill = true }
                return
            }
            if stroke { context.setStrokeColor(color) } else { context.setFillColor(color) }
        }

        private func setSpace(_ scanner: CGPDFScannerRef, stroke: Bool) {
            var name: UnsafePointer<CChar>?
            guard CGPDFScannerPopName(scanner, &name), let name else { return }
            var space = Space.other
            if strcmp(name, "Pattern") == 0 {
                space = .pattern
            } else if let object = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), "ColorSpace", name) {
                var array: CGPDFArrayRef?
                var kind: UnsafePointer<CChar>?
                if CGPDFObjectGetValue(object, .array, &array), let array, CGPDFArrayGetName(array, 0, &kind), let kind {
                    if strcmp(kind, "Pattern") == 0 { space = .pattern }
                    if strcmp(kind, "Separation") == 0 || strcmp(kind, "DeviceN") == 0 { space = .tint }
                }
            }
            if stroke {
                paint.strokeSpace = space
                paint.skipStroke = space == .pattern
                context.setStrokeColor(gray: 0, alpha: 1)
            } else {
                paint.fillSpace = space
                paint.skipFill = space == .pattern
                context.setFillColor(gray: 0, alpha: 1)
            }
        }

        private func setState(_ scanner: CGPDFScannerRef) {
            var name: UnsafePointer<CChar>?
            var state: CGPDFDictionaryRef?
            guard CGPDFScannerPopName(scanner, &name), let name,
                  let object = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), "ExtGState", name),
                  CGPDFObjectGetValue(object, .dictionary, &state), let state else { return }
            var value: CGPDFReal = 0
            if CGPDFDictionaryGetNumber(state, "ca", &value) { paint.fillAlpha = value }
            if CGPDFDictionaryGetNumber(state, "CA", &value) { paint.strokeAlpha = value }
            if CGPDFDictionaryGetNumber(state, "LW", &value) { context.setLineWidth(value) }
            #if DEBUG
            var mode: UnsafePointer<CChar>?
            if CGPDFDictionaryGetName(state, "BM", &mode), let mode, strcmp(mode, "Normal") != 0 { notes.append("bm:" + String(cString: mode)) }
            if paint.fillAlpha < 1 { notes.append("ca<1") }
            var flag: CGPDFBoolean = 0
            if CGPDFDictionaryGetBoolean(state, "OP", &flag), flag != 0 { notes.append("OP") }
            if CGPDFDictionaryGetBoolean(state, "op", &flag), flag != 0 { notes.append("op") }
            var any: CGPDFObjectRef?
            if CGPDFDictionaryGetObject(state, "SMask", &any), any != nil { var n: UnsafePointer<CChar>?; if !(CGPDFObjectGetValue(any!, .name, &n)) { notes.append("smask") } }
            #endif
            // A soft mask (transparency drawn through another drawing) isn't redrawn here.
            var mask: CGPDFDictionaryRef?
            if drawsImages, CGPDFDictionaryGetDictionary(state, "SMask", &mask) { unsupported = true; reason += "smask " }
            guard let blend = Self.blendName(state) else { return }
            if Self.blendRules {
                guard let found = Self.blendModes[blend] else { unsupported = true; reason += "bm "; return }
                context.setBlendMode(found)
                paint.blend = found
                // Inside a group drawn against the wrong backdrop the blend would come out wrong: a picture instead.
                if found != .normal, groups.last == false { unsupported = true; reason += "bm-group " }
            } else {
                #if DEBUG
                if Self.blendModes[blend] != .normal { missed.append("bm:" + blend) }
                #endif
            }
        }

        /// The blend mode a graphics state sets: a name, or a list whose first known name counts.
        private static func blendName(_ state: CGPDFDictionaryRef) -> String? {
            var name: UnsafePointer<CChar>?
            if CGPDFDictionaryGetName(state, "BM", &name), let name { return String(cString: name) }
            var list: CGPDFArrayRef?
            guard CGPDFDictionaryGetArray(state, "BM", &list), let list else { return nil }
            var first: String?
            for i in 0..<min(CGPDFArrayGetCount(list), 32) where CGPDFArrayGetName(list, i, &name) {
                guard let name else { continue }
                let text = String(cString: name)
                if blendModes[text] != nil { return text }
                if first == nil { first = text }
            }
            return first
        }

        private func drawObject(_ scanner: CGPDFScannerRef) {
            var name: UnsafePointer<CChar>?
            var stream: CGPDFStreamRef?
            var subtype: UnsafePointer<CChar>?
            guard CGPDFScannerPopName(scanner, &name), let name,
                  let object = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), "XObject", name),
                  CGPDFObjectGetValue(object, .stream, &stream), let stream,
                  let dictionary = CGPDFStreamGetDictionary(stream),
                  CGPDFDictionaryGetName(dictionary, "Subtype", &subtype), let subtype, hiddenDepth == 0 else { return }
            var group: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(dictionary, "OC", &group), let group, isHidden(group) { return }
            if strcmp(subtype, "Image") == 0 {
                // The unit square, from the page's coordinates to the top left ones of the document.
                let matrix = context.ctm.concatenating(origin.inverted())
                let box = CGRect(x: 0, y: 0, width: 1, height: 1).applying(matrix)
                found.append(Found(stream: stream, rect: CGRect(x: box.minX, y: height - box.maxY, width: box.width, height: box.height)))
                if drawsImages {
                    if let decoded = PDFToWord.decode(stream) {
                        context.saveGState()
                        context.setAlpha(paint.fillAlpha)
                        context.interpolationQuality = .high
                        context.draw(decoded.image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                        context.restoreGState()
                    } else {
                        unsupported = true; reason += "image "
                    }
                }
                return
            }
            guard strcmp(subtype, "Form") == 0, depth < PDFTextScan.maxFormDepth else { return }
            // A transparency group: faded or blended, it is so as a whole, its shapes covering each other inside it.
            var transparency: CGPDFDictionaryRef?
            var kind: UnsafePointer<CChar>?
            var flag: CGPDFBoolean = 0
            let isGroup = CGPDFDictionaryGetDictionary(dictionary, "Group", &transparency) && transparency != nil
                && CGPDFDictionaryGetName(transparency!, "S", &kind) && kind.map { strcmp($0, "Transparency") == 0 } == true
            let isolated = isGroup && CGPDFDictionaryGetBoolean(transparency!, "I", &flag) && flag != 0
            let knockout = isGroup && CGPDFDictionaryGetBoolean(transparency!, "K", &flag) && flag != 0
            let fades = paint.fillAlpha < 1 || paint.blend != .normal
            let layer = Self.blendRules && isGroup && fades
            #if DEBUG
            if isGroup { notes.append("group" + (isolated ? "-I" : "") + (knockout ? "-K" : "") + (fades ? "-faded" : "")) }
            if !Self.blendRules, isGroup, fades { missed.append("group") }
            #endif
            // Each shape inside drawn as if alone: not redrawn here.
            if Self.blendRules, knockout { unsupported = true; reason += "knockout " }
            context.saveGState()
            saved.append(paint)
            var array: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(dictionary, "Matrix", &array), let array, CGPDFArrayGetCount(array) == 6 {
                var v = [CGPDFReal](repeating: 0, count: 6)
                if (0..<6).allSatisfy({ CGPDFArrayGetNumber(array, $0, &v[$0]) }) {
                    context.concatenate(CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5]))
                }
            }
            if CGPDFDictionaryGetArray(dictionary, "BBox", &array), let array, CGPDFArrayGetCount(array) == 4 {
                var v = [CGPDFReal](repeating: 0, count: 4)
                if (0..<4).allSatisfy({ CGPDFArrayGetNumber(array, $0, &v[$0]) }) {
                    context.clip(to: CGRect(x: v[0], y: v[1], width: v[2] - v[0], height: v[3] - v[1]))
                }
            }
            var resources: CGPDFDictionaryRef?
            CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources)
            if layer {
                // Composited with the alpha and blend at `Do`; inside, drawn plainly from a clear backdrop.
                context.setAlpha(paint.fillAlpha)
                context.beginTransparencyLayer(auxiliaryInfo: nil)
                context.saveGState()
                context.setBlendMode(.normal)
                paint.fillAlpha = 1
                paint.strokeAlpha = 1
                paint.blend = .normal
            }
            if Self.blendRules, isGroup { groups.append(layer == isolated) }
            let floor = stackFloor
            if Self.blendRules { stackFloor = saved.count }
            depth += 1
            scan(CGPDFContentStreamCreateWithStream(stream, resources ?? dictionary, CGPDFScannerGetContentStream(scanner)))
            depth -= 1
            // States the form saved and didn't restore.
            while Self.blendRules, saved.count > stackFloor { saved.removeLast(); context.restoreGState() }
            stackFloor = floor
            if Self.blendRules, isGroup { groups.removeLast() }
            if layer {
                context.restoreGState()
                context.endTransparencyLayer()
            }
            if let last = saved.popLast() { paint = last }
            context.restoreGState()
        }

        private static func me(_ info: UnsafeMutableRawPointer?) -> Replay { Unmanaged<Replay>.fromOpaque(info!).takeUnretainedValue() }

        // Built once: callbacks can't capture, each finds the replay from `info`.
        nonisolated(unsafe) private static let table: CGPDFOperatorTableRef = {
            let table = CGPDFOperatorTableCreate()!
            func on(_ name: String, _ callback: @escaping CGPDFOperatorCallback) { CGPDFOperatorTableSetCallback(table, name, callback) }
            on("q") { _, i in let r = me(i); r.context.saveGState(); r.saved.append(r.paint) }
            on("Q") { _, i in let r = me(i); if r.saved.count > r.stackFloor, let last = r.saved.popLast() { r.paint = last; r.context.restoreGState() } }
            on("cm") { s, i in let r = me(i); if let v = r.numbers(s, 6) { r.context.concatenate(CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5])) } }
            on("w") { s, i in let r = me(i); if let v = r.numbers(s, 1) { r.context.setLineWidth(v[0]) } }
            on("J") { s, i in let r = me(i); if let v = r.numbers(s, 1) { r.context.setLineCap(CGLineCap(rawValue: Int32(v[0])) ?? .butt) } }
            on("j") { s, i in let r = me(i); if let v = r.numbers(s, 1) { r.context.setLineJoin(CGLineJoin(rawValue: Int32(v[0])) ?? .miter) } }
            on("M") { s, i in let r = me(i); if let v = r.numbers(s, 1) { r.context.setMiterLimit(v[0]) } }
            on("d") { s, i in
                let r = me(i)
                var phase: CGPDFReal = 0
                var array: CGPDFArrayRef?
                guard CGPDFScannerPopNumber(s, &phase), CGPDFScannerPopArray(s, &array), let array else { return }
                var lengths: [CGFloat] = []
                for k in 0..<min(CGPDFArrayGetCount(array), 32) {
                    var v: CGPDFReal = 0
                    if CGPDFArrayGetNumber(array, k, &v) { lengths.append(v) }
                }
                r.context.setLineDash(phase: phase, lengths: lengths)
            }
            on("m") { s, i in let r = me(i); if let v = r.numbers(s, 2) { r.context.move(to: CGPoint(x: v[0], y: v[1])) } }
            on("l") { s, i in let r = me(i); if let v = r.numbers(s, 2), !r.context.isPathEmpty { r.context.addLine(to: CGPoint(x: v[0], y: v[1])) } }
            on("c") { s, i in let r = me(i); if let v = r.numbers(s, 6), !r.context.isPathEmpty { r.context.addCurve(to: CGPoint(x: v[4], y: v[5]), control1: CGPoint(x: v[0], y: v[1]), control2: CGPoint(x: v[2], y: v[3])) } }
            on("v") { s, i in let r = me(i); if let v = r.numbers(s, 4), !r.context.isPathEmpty { r.context.addCurve(to: CGPoint(x: v[2], y: v[3]), control1: r.context.currentPointOfPath, control2: CGPoint(x: v[0], y: v[1])) } }
            on("y") { s, i in let r = me(i); if let v = r.numbers(s, 4), !r.context.isPathEmpty { r.context.addCurve(to: CGPoint(x: v[2], y: v[3]), control1: CGPoint(x: v[0], y: v[1]), control2: CGPoint(x: v[2], y: v[3])) } }
            on("h") { _, i in let r = me(i); if !r.context.isPathEmpty { r.context.closePath() } }
            on("re") { s, i in let r = me(i); if let v = r.numbers(s, 4) { r.context.addRect(CGRect(x: v[0], y: v[1], width: v[2], height: v[3])) } }
            on("S") { _, i in me(i).finishPath(.stroke) }
            on("s") { _, i in let r = me(i); if !r.context.isPathEmpty { r.context.closePath() }; r.finishPath(.stroke) }
            for name in ["f", "F"] { on(name) { _, i in me(i).finishPath(.fill) } }
            on("f*") { _, i in me(i).finishPath(.eoFill) }
            on("B") { _, i in me(i).finishPath(.fillStroke) }
            on("B*") { _, i in me(i).finishPath(.eoFillStroke) }
            on("b") { _, i in let r = me(i); if !r.context.isPathEmpty { r.context.closePath() }; r.finishPath(.fillStroke) }
            on("b*") { _, i in let r = me(i); if !r.context.isPathEmpty { r.context.closePath() }; r.finishPath(.eoFillStroke) }
            on("n") { _, i in me(i).finishPath(nil) }
            on("W") { _, i in me(i).pendingClip = .winding }
            on("W*") { _, i in me(i).pendingClip = .evenOdd }
            on("g") { s, i in let r = me(i); r.paint.fillSpace = .other; r.setColor(s, stroke: false) }
            on("G") { s, i in let r = me(i); r.paint.strokeSpace = .other; r.setColor(s, stroke: true) }
            on("rg") { s, i in let r = me(i); r.paint.fillSpace = .other; r.setColor(s, stroke: false) }
            on("RG") { s, i in let r = me(i); r.paint.strokeSpace = .other; r.setColor(s, stroke: true) }
            on("k") { s, i in let r = me(i); r.paint.fillSpace = .other; r.setColor(s, stroke: false) }
            on("K") { s, i in let r = me(i); r.paint.strokeSpace = .other; r.setColor(s, stroke: true) }
            on("cs") { s, i in me(i).setSpace(s, stroke: false) }
            on("CS") { s, i in me(i).setSpace(s, stroke: true) }
            for name in ["sc", "scn"] { on(name) { s, i in me(i).setColor(s, stroke: false) } }
            for name in ["SC", "SCN"] { on(name) { s, i in me(i).setColor(s, stroke: true) } }
            on("gs") { s, i in me(i).setState(s) }
            on("Do") { s, i in me(i).drawObject(s) }
            on("Tr") { s, i in let r = me(i); if let v = r.numbers(s, 1) { r.textMode = Int(v[0]) } }
            on("BT") { _, i in let r = me(i); r.textMatrix = .identity; r.lineMatrix = .identity }
            on("Tf") { s, i in
                let r = me(i)
                var size: CGPDFReal = 0
                var name: UnsafePointer<CChar>?
                guard CGPDFScannerPopNumber(s, &size), CGPDFScannerPopName(s, &name), let name else { return }
                r.fontSize = size
                r.fontName = ""
                var font: CGPDFDictionaryRef?
                var base: UnsafePointer<CChar>?
                if r.collectsText, let object = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(s), "Font", name),
                   CGPDFObjectGetValue(object, .dictionary, &font), let font, CGPDFDictionaryGetName(font, "BaseFont", &base), let base {
                    r.fontName = String(cString: base)
                    var kind: UnsafePointer<CChar>?
                    r.fontWide = CGPDFDictionaryGetName(font, "Subtype", &kind) && kind.map { String(cString: $0) } == "Type0"
                }
            }
            on("TL") { s, i in let r = me(i); if let v = r.numbers(s, 1) { r.textLeading = v[0] } }
            on("Td") { s, i in let r = me(i); if let v = r.numbers(s, 2) { r.moveText(v[0], v[1]) } }
            on("TD") { s, i in let r = me(i); if let v = r.numbers(s, 2) { r.textLeading = -v[1]; r.moveText(v[0], v[1]) } }
            on("Tm") { s, i in
                let r = me(i)
                if let v = r.numbers(s, 6) { r.textMatrix = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5]); r.lineMatrix = r.textMatrix }
            }
            on("T*") { _, i in let r = me(i); r.moveText(0, -r.textLeading) }
            // How much each piece shows: the bytes of its strings.
            let shownString: CGPDFOperatorCallback = { s, i in
                var string: CGPDFStringRef?
                me(i).noteText(count: CGPDFScannerPopString(s, &string) ? string.map(CGPDFStringGetLength) ?? 1 : 1)
            }
            let shownArray: CGPDFOperatorCallback = { s, i in
                var array: CGPDFArrayRef?
                var count = 0
                if CGPDFScannerPopArray(s, &array), let array {
                    for k in 0..<CGPDFArrayGetCount(array) {
                        var string: CGPDFStringRef?
                        if CGPDFArrayGetString(array, k, &string), let string { count += CGPDFStringGetLength(string) }
                    }
                }
                me(i).noteText(count: count)
            }
            // Shadings and inline images aren't redrawn here.
            on("sh") { _, i in let r = me(i); if r.hiddenDepth == 0 { r.unsupported = true; r.reason += "sh " } }
            on("BMC") { s, i in me(i).beginMarked(s, withProperties: false) }
            on("BDC") { s, i in me(i).beginMarked(s, withProperties: true) }
            on("EMC") { _, i in me(i).endMarked() }
            for name in ["BI", "EI"] { on(name) { _, i in let r = me(i); r.unsupported = true; r.reason += "inline " } }
            on("Tj", shownString)
            on("TJ", shownArray)
            // These two go to the next line first.
            on("'") { _, i in let r = me(i); r.moveText(0, -r.textLeading); r.noteText() }
            on("\"") { _, i in let r = me(i); r.moveText(0, -r.textLeading); r.noteText() }
            return table
        }()
    }

    /// The bitmap as a file, unless nothing but white or nothing at all was drawn on it.
    private static func drawingsFile(_ context: CGContext, into folder: URL, name: String) throws -> String? {
        guard let data = context.data else { return nil }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var blank = true
        outer: for y in 0..<context.height {
            let row = bytes + y * context.bytesPerRow
            for x in 0..<context.width where row[x * 4 + 3] > 8 && (row[x * 4] < 245 || row[x * 4 + 1] < 245 || row[x * 4 + 2] < 245) {
                blank = false
                break outer
            }
        }
        guard !blank, let image = context.makeImage() else { return nil }
        let file = name + ".png"
        try writeImage(image, to: folder.appendingPathComponent(file), type: .png)
        return file
    }

    /// Through ImageIO with no properties: what a photo in the PDF says about itself (where it was taken…) stays out.
    private static func writeImage(_ image: CGImage, to url: URL, type: UTType) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else { throw OpError.failed(L("scrittura del DOCX")) }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw OpError.failed(L("scrittura del DOCX")) }
    }

    /// The picture a PDF image holds. Nil when it's of a kind not read here, or can't safely be unpacked: the page's own
    /// drawing is used for that area instead.
    static func decode(_ stream: CGPDFStreamRef, depth: Int = 0) -> (image: CGImage, opaque: Bool)? {
        guard let dictionary = CGPDFStreamGetDictionary(stream) else { return nil }
        var width: CGPDFInteger = 0, height: CGPDFInteger = 0
        guard CGPDFDictionaryGetInteger(dictionary, "Width", &width), CGPDFDictionaryGetInteger(dictionary, "Height", &height),
              width > 0, height > 0, width * height <= Limits.maxEditorPixels else { return nil }
        var stencil: CGPDFBoolean = 0
        if CGPDFDictionaryGetBoolean(dictionary, "ImageMask", &stencil), stencil != 0 { return nil }
        var format = CGPDFDataFormat.raw
        guard let data = CGPDFStreamCopyData(stream, &format) as Data? else { return nil }
        var image: CGImage?
        if format == .raw {
            image = raw(data, dictionary, width: width, height: height)
        } else if let source = CGImageSourceCreateWithData(data as CFData, nil) {
            image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        guard let image else { return nil }
        // A transparency mask: only here, one level down.
        var soft: CGPDFStreamRef?
        if depth == 0, CGPDFDictionaryGetStream(dictionary, "SMask", &soft), let soft, let mask = decode(soft, depth: 1)?.image,
           let masked = applying(mask, to: image) {
            return (masked, false)
        }
        return (image, true)
    }

    private static func applying(_ mask: CGImage, to image: CGImage) -> CGImage? {
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let alpha = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        let box = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        alpha.draw(mask, in: box)
        guard let values = alpha.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        context.draw(image, in: box)
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        for y in 0..<image.height {
            let row = pixels + y * context.bytesPerRow
            let source = values + y * alpha.bytesPerRow
            for x in 0..<image.width {
                let a = UInt16(source[x])
                row[x * 4] = UInt8(UInt16(row[x * 4]) * a / 255)
                row[x * 4 + 1] = UInt8(UInt16(row[x * 4 + 1]) * a / 255)
                row[x * 4 + 2] = UInt8(UInt16(row[x * 4 + 2]) * a / 255)
                row[x * 4 + 3] = UInt8(a)
            }
        }
        return context.makeImage()
    }

    private static func raw(_ data: Data, _ dictionary: CGPDFDictionaryRef, width: Int, height: Int) -> CGImage? {
        var bits: CGPDFInteger = 8
        CGPDFDictionaryGetInteger(dictionary, "BitsPerComponent", &bits)
        guard let (space, components) = colorSpace(dictionary), [1, 2, 4, 8].contains(bits) else { return nil }
        let bytesPerRow = (width * components * bits + 7) / 8
        guard data.count >= bytesPerRow * height, let provider = CGDataProvider(data: data as CFData) else { return nil }
        var decode: [CGFloat]?
        var array: CGPDFArrayRef?
        if CGPDFDictionaryGetArray(dictionary, "Decode", &array), let array, CGPDFArrayGetCount(array) == components * 2 {
            var values = [CGFloat](repeating: 0, count: components * 2)
            if (0..<(components * 2)).allSatisfy({ CGPDFArrayGetNumber(array, $0, &values[$0]) }) { decode = values }
        }
        return CGImage(width: width, height: height, bitsPerComponent: bits, bitsPerPixel: bits * components, bytesPerRow: bytesPerRow,
                       space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider,
                       decode: decode, shouldInterpolate: true, intent: .defaultIntent)
    }

    private static func device(_ components: Int) -> CGColorSpace? {
        switch components {
        case 1: return CGColorSpaceCreateDeviceGray()
        case 3: return CGColorSpace(name: CGColorSpace.sRGB)
        case 4: return CGColorSpace(name: CGColorSpace.genericCMYK)
        default: return nil
        }
    }

    private static func colorSpace(_ dictionary: CGPDFDictionaryRef) -> (CGColorSpace, Int)? {
        var name: UnsafePointer<CChar>?
        if CGPDFDictionaryGetName(dictionary, "ColorSpace", &name), let name {
            let components = strcmp(name, "DeviceGray") == 0 ? 1 : strcmp(name, "DeviceRGB") == 0 ? 3 : strcmp(name, "DeviceCMYK") == 0 ? 4 : 0
            return device(components).map { ($0, components) }
        }
        var array: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(dictionary, "ColorSpace", &array), let array, CGPDFArrayGetName(array, 0, &name), let name else { return nil }
        return arraySpace(array, kind: name)
    }

    private static func baseComponents(_ array: CGPDFArrayRef, at index: Int) -> Int? {
        var name: UnsafePointer<CChar>?
        if CGPDFArrayGetName(array, index, &name), let name {
            return strcmp(name, "DeviceGray") == 0 ? 1 : strcmp(name, "DeviceRGB") == 0 ? 3 : strcmp(name, "DeviceCMYK") == 0 ? 4 : nil
        }
        var inner: CGPDFArrayRef?
        var stream: CGPDFStreamRef?
        var count: CGPDFInteger = 0
        guard CGPDFArrayGetArray(array, index, &inner), let inner, CGPDFArrayGetName(inner, 0, &name), let name, strcmp(name, "ICCBased") == 0,
              CGPDFArrayGetStream(inner, 1, &stream), let stream, let info = CGPDFStreamGetDictionary(stream),
              CGPDFDictionaryGetInteger(info, "N", &count) else { return nil }
        return count
    }

    private static func arraySpace(_ array: CGPDFArrayRef, kind: UnsafePointer<CChar>) -> (CGColorSpace, Int)? {
        if strcmp(kind, "ICCBased") == 0 {
            var stream: CGPDFStreamRef?
            var count: CGPDFInteger = 0
            guard CGPDFArrayGetStream(array, 1, &stream), let stream, let info = CGPDFStreamGetDictionary(stream),
                  CGPDFDictionaryGetInteger(info, "N", &count) else { return nil }
            return device(count).map { ($0, count) }
        }
        if strcmp(kind, "Indexed") == 0 || strcmp(kind, "I") == 0 {
            var last: CGPDFInteger = 0
            guard let components = baseComponents(array, at: 1), let base = device(components),
                  CGPDFArrayGetInteger(array, 2, &last), last >= 0, last <= 255 else { return nil }
            var table: Data?
            var text: CGPDFStringRef?
            var stream: CGPDFStreamRef?
            var format = CGPDFDataFormat.raw
            if CGPDFArrayGetString(array, 3, &text), let text, let bytes = CGPDFStringGetBytePtr(text) {
                table = Data(bytes: bytes, count: CGPDFStringGetLength(text))
            } else if CGPDFArrayGetStream(array, 3, &stream), let stream {
                table = CGPDFStreamCopyData(stream, &format) as Data?
            }
            guard let table, table.count >= (last + 1) * components else { return nil }
            let space = table.withUnsafeBytes { CGColorSpace(indexedBaseSpace: base, last: last, colorTable: $0.bindMemory(to: UInt8.self).baseAddress!) }
            return space.map { ($0, 1) }
        }
        return nil
    }

    // MARK: Building the document

    /// `media` nil: the text only, as RTF can't hold the rest.
    static func read(_ url: URL, into media: URL?, largestStream: Int) throws -> [Page] {
        guard let doc = PDFDocument(url: url), let graphics = CGPDFDocument(url as CFURL) else { throw OpError.unreadable(url) }
        var measured: [(rows: [[Segment]], size: CGSize)] = []
        for i in 0..<doc.pageCount {
            try PDFOps.checkCancelled()
            autoreleasepool {
                guard let page = doc.page(at: i) else { return }
                let found = segments(of: page)
                measured.append((rows(found.items), found.size))
            }
        }
        // Margins for the whole document, so that all pages line up as they do in the PDF.
        var pages: [Page] = []
        var mediaBytes = 0
        var known: [Int: String] = [:]
        var bodies: [String: (left: CGFloat, right: CGFloat)] = [:]
        for size in Set(measured.map { "\($0.size)" }) { bodies[size] = body(of: measured.filter { "\($0.size)" == size }) }
        for (i, item) in measured.enumerated() {
            try PDFOps.checkCancelled()
            let bounds = bodies["\(item.size)"] ?? (56, item.size.width - 56)
            var result = Page(size: item.size, bodyLeft: bounds.left, bodyRight: bounds.right,
                              paragraphs: paragraphs(of: item.rows, bodyLeft: bounds.left, bodyRight: bounds.right), pictures: [])
            try autoreleasepool {
                guard let media, let page = graphics.page(at: i + 1) else { return }
                try addPictures(to: &result, page: page, index: i, rows: item.rows, media: media, largestStream: largestStream, known: &known, bytes: &mediaBytes)
            }
            pages.append(result)
        }
        return pages
    }

    private static func addPictures(to result: inout Page, page: CGPDFPage, index: Int, rows: [[Segment]], media: URL, largestStream: Int,
                                    known: inout [Int: String], bytes: inout Int) throws {
        let size = result.size
        let scale = min(drawingsDPI / 72, maxDrawingSide / max(size.width, size.height, 1))
        guard let replay = Replay(page, size: size, scale: scale) else { return }
        replay.run(page)
        let text = rows.flatMap { $0 }
        func covered(_ rect: CGRect) -> Bool {
            text.contains { rect.intersects(CGRect(x: $0.x, y: $0.top, width: $0.right - $0.x, height: $0.bottom - $0.top)) }
        }
        func add(_ file: String, _ rect: CGRect) {
            bytes += FileNaming.fileSize(media.appendingPathComponent(file))
            result.pictures.append(Picture(file: file, rect: rect, behindText: covered(rect)))
        }
        if let file = try drawingsFile(replay.context, into: media, name: "disegni\(index + 1)") {
            add(file, CGRect(origin: .zero, size: size))
            result.pictures[result.pictures.count - 1].behindText = true
        }
        let pageArea = size.width * size.height
        var whole: CGImage?
        for (n, item) in replay.found.enumerated() {
            try PDFOps.checkCancelled()
            guard item.rect.width >= 2, item.rect.height >= 2 else { continue }
            // A scan with its recognized text hidden on top: the text is what a Word document is for.
            if replay.invisibleText, !replay.visibleText, item.rect.width * item.rect.height > pageArea * 0.7 { continue }
            let key = unsafeBitCast(item.stream, to: Int.self)
            if let seen = known[key] {
                add(seen, item.rect)
                continue
            }
            var file: String?
            if largestStream <= PDFTextScan.maxBytesToReadMaps, let decoded = decode(item.stream) {
                let type: UTType = decoded.opaque && decoded.image.width * decoded.image.height > 250_000 ? .jpeg : .png
                let name = "immagine\(index + 1)_\(n + 1).\(type == .jpeg ? "jpeg" : "png")"
                try writeImage(decoded.image, to: media.appendingPathComponent(name), type: type)
                file = name
                known[key] = name
            } else {
                // Of a kind not read here: that area of the page as it is drawn, whatever lies on top of it included.
                if whole == nil { whole = PDFOps.render(page, dpi: min(200, maxDrawingSide * 72 / max(size.width, size.height, 1))) }
                if let whole {
                    let k = CGFloat(whole.width) / size.width
                    let crop = CGRect(x: item.rect.minX * k, y: item.rect.minY * k, width: item.rect.width * k, height: item.rect.height * k)
                    if let piece = whole.cropping(to: crop) {
                        let name = "immagine\(index + 1)_\(n + 1).png"
                        try writeImage(piece, to: media.appendingPathComponent(name), type: .png)
                        file = name
                    }
                }
            }
            if let file { add(file, item.rect) }
            if bytes > maxMediaBytes { throw OpError.unsupported(L("le immagini del PDF superano %@ MB", maxMediaBytes / 1_000_000)) }
        }
    }

    private static func body(of pages: [(rows: [[Segment]], size: CGSize)]) -> (left: CGFloat, right: CGFloat) {
        let all = pages.flatMap { $0.rows.flatMap { $0 } }
        return (all.map(\.x).min() ?? 56, all.map(\.right).max() ?? (pages.first?.size.width ?? 595) - 56)
    }

    // MARK: Word's XML

    private static func twips(_ points: CGFloat) -> Int { Int((points * 20).rounded()) }
    private static func emu(_ points: CGFloat) -> Int { Int((points * 12700).rounded()) }

    private static func escaped(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default:
                // What XML 1.0 can't hold is left out: Word would refuse the whole file.
                let v = scalar.value
                if v == 9 || v == 10 || v == 13 || (v >= 0x20 && v <= 0xD7FF) || (v >= 0xE000 && v <= 0xFFFD) || v >= 0x10000 { out.unicodeScalars.append(scalar) }
            }
        }
        return out
    }

    private static func xml(_ run: Run) -> String {
        var properties = "<w:rFonts w:ascii=\"\(escaped(run.family))\" w:hAnsi=\"\(escaped(run.family))\" w:cs=\"\(escaped(run.family))\"/>"
        if run.bold { properties += "<w:b/>" }
        if run.italic { properties += "<w:i/>" }
        if let hex = run.hex { properties += "<w:color w:val=\"\(hex)\"/>" }
        let half = max(2, Int((run.size * 2).rounded()))
        properties += "<w:sz w:val=\"\(half)\"/><w:szCs w:val=\"\(half)\"/>"
        if run.underline { properties += "<w:u w:val=\"single\"/>" }
        let content = run.text == "\t" ? "<w:tab/>" : "<w:t xml:space=\"preserve\">\(escaped(run.text))</w:t>"
        return "<w:r><w:rPr>\(properties)</w:rPr>\(content)</w:r>"
    }

    private static func drawing(_ picture: Picture, id: Int, relation: String) -> String {
        let x = emu(picture.rect.minX), y = emu(picture.rect.minY), cx = emu(picture.rect.width), cy = emu(picture.rect.height)
        return """
        <w:r><w:drawing><wp:anchor distT="0" distB="0" distL="0" distR="0" simplePos="0" relativeHeight="\(id)" behindDoc="\(picture.behindText ? 1 : 0)" locked="0" layoutInCell="1" allowOverlap="1">\
        <wp:simplePos x="0" y="0"/><wp:positionH relativeFrom="page"><wp:posOffset>\(x)</wp:posOffset></wp:positionH>\
        <wp:positionV relativeFrom="page"><wp:posOffset>\(y)</wp:posOffset></wp:positionV>\
        <wp:extent cx="\(cx)" cy="\(cy)"/><wp:effectExtent l="0" t="0" r="0" b="0"/><wp:wrapNone/><wp:docPr id="\(id)" name="Immagine \(id)"/><wp:cNvGraphicFramePr/>\
        <a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture"><pic:pic><pic:nvPicPr><pic:cNvPr id="\(id)" name="Immagine \(id)"/><pic:cNvPicPr/></pic:nvPicPr>\
        <pic:blipFill><a:blip r:embed="\(relation)"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>\
        <pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="\(cx)" cy="\(cy)"/></a:xfrm><a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr></pic:pic></a:graphicData></a:graphic>\
        </wp:anchor></w:drawing></w:r>
        """
    }

    /// Writes the document's parts in `folder`, next to the pictures already in `folder`/word/media.
    static func writeParts(_ pages: [Page], in folder: URL) throws {
        var relations: [String: String] = [:]
        func relation(_ file: String) -> String {
            if let known = relations[file] { return known }
            let id = "rId\(relations.count + 10)"
            relations[file] = id
            return id
        }
        var body = ""
        var nextID = 1
        func top(_ page: Page) -> CGFloat {
            max(0, (pages.filter { $0.size == page.size }.flatMap(\.paragraphs).map(\.top).min() ?? 56) - 2)
        }
        var tops: [String: CGFloat] = [:]
        for page in pages where tops["\(page.size)"] == nil { tops["\(page.size)"] = top(page) }
        func section(_ page: Page) -> String {
            // Word's largest page; 14 points at the foot, so that a slightly wider font doesn't spill onto a new page.
            let w = min(twips(page.size.width), 31_680), h = min(twips(page.size.height), 31_680)
            let right = max(0, page.size.width - page.bodyRight - 1)
            return "<w:sectPr><w:pgSz w:w=\"\(w)\" w:h=\"\(h)\"\(w > h ? " w:orient=\"landscape\"" : "")/>"
                + "<w:pgMar w:top=\"\(twips(tops["\(page.size)"] ?? 56))\" w:right=\"\(twips(right))\" w:bottom=\"\(twips(14))\" w:left=\"\(twips(max(0, page.bodyLeft)))\" w:header=\"0\" w:footer=\"0\" w:gutter=\"0\"/></w:sectPr>"
        }
        for (index, page) in pages.enumerated() {
            let top = tops["\(page.size)"] ?? 56
            var cursor = top
            var anchors = ""
            for picture in page.pictures {
                anchors += drawing(picture, id: nextID, relation: relation(picture.file))
                nextID += 1
            }
            let sizeChanges = index + 1 < pages.count && pages[index + 1].size != page.size
            let list = page.paragraphs.isEmpty ? [Paragraph(runs: [], top: top, left: 0, right: 0, leading: 12)] : page.paragraphs
            for (n, paragraph) in list.enumerated() {
                var properties = ""
                if n == 0, index > 0 { properties += "<w:pageBreakBefore/>" }
                if !paragraph.tabs.isEmpty {
                    properties += "<w:tabs>" + paragraph.tabs.map { "<w:tab w:val=\"left\" w:pos=\"\(twips($0))\"/>" }.joined() + "</w:tabs>"
                }
                let before = max(0, paragraph.top - cursor)
                properties += "<w:spacing w:before=\"\(twips(before))\" w:after=\"0\" w:line=\"\(twips(paragraph.leading))\" w:lineRule=\"exact\"/>"
                properties += "<w:ind w:left=\"\(twips(paragraph.left))\" w:right=\"\(twips(paragraph.right))\"\(paragraph.firstLine > 0 ? " w:firstLine=\"\(twips(paragraph.firstLine))\"" : "")/>"
                switch paragraph.alignment {
                case .left: break
                case .center: properties += "<w:jc w:val=\"center\"/>"
                case .right: properties += "<w:jc w:val=\"right\"/>"
                case .justified: properties += "<w:jc w:val=\"both\"/>"
                }
                if n == list.count - 1, sizeChanges { properties += section(page) }
                body += "<w:p><w:pPr>\(properties)</w:pPr>\(n == 0 ? anchors : "")\(paragraph.runs.map(xml).joined())</w:p>"
                cursor = max(cursor, paragraph.top) + paragraph.leading * CGFloat(paragraph.lines)
            }
        }
        body += pages.last.map(section) ?? ""

        let declaration = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        let word = folder.appendingPathComponent("word", isDirectory: true)
        try FileManager.default.createDirectory(at: word.appendingPathComponent("_rels"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("_rels"), withIntermediateDirectories: true)
        func write(_ text: String, _ path: String) throws { try Data(text.utf8).write(to: folder.appendingPathComponent(path)) }
        try write(declaration + "<w:document xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\" xmlns:wp=\"http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing\" xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:pic=\"http://schemas.openxmlformats.org/drawingml/2006/picture\"><w:body>\(body)</w:body></w:document>", "word/document.xml")
        try write(declaration + "<w:settings xmlns:w=\"http://schemas.openxmlformats.org/wordprocessingml/2006/main\"><w:compat><w:compatSetting w:name=\"compatibilityMode\" w:uri=\"http://schemas.microsoft.com/office/word\" w:val=\"15\"/></w:compat></w:settings>", "word/settings.xml")
        let links = relations.sorted { $0.key < $1.key }.map { "<Relationship Id=\"\($0.value)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/image\" Target=\"media/\($0.key)\"/>" }.joined()
        try write(declaration + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/settings\" Target=\"settings.xml\"/>\(links)</Relationships>", "word/_rels/document.xml.rels")
        try write(declaration + "<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"word/document.xml\"/></Relationships>", "_rels/.rels")
        try write(declaration + "<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Default Extension=\"png\" ContentType=\"image/png\"/><Default Extension=\"jpeg\" ContentType=\"image/jpeg\"/><Override PartName=\"/word/document.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml\"/><Override PartName=\"/word/settings.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.settings+xml\"/></Types>", "[Content_Types].xml")
    }

    // MARK: Text alone

    static func plainText(_ pages: [Page]) -> NSAttributedString {
        let paragraphs = pages.flatMap(\.paragraphs).map { $0.runs.map(\.text).joined() }
        return NSAttributedString(string: paragraphs.joined(separator: "\n"))
    }

    // MARK: RTF, which holds the text and its look but neither pictures nor pages of a set size

    static func attributedText(_ pages: [Page]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (index, page) in pages.enumerated() {
            var cursor = page.paragraphs.first?.top ?? 0
            for (n, paragraph) in page.paragraphs.enumerated() {
                let style = NSMutableParagraphStyle()
                style.paragraphSpacingBefore = n == 0 ? 0 : max(0, paragraph.top - cursor)
                style.firstLineHeadIndent = paragraph.left + paragraph.firstLine
                style.headIndent = paragraph.left
                style.tabStops = paragraph.tabs.map { NSTextTab(textAlignment: .left, location: $0) }
                switch paragraph.alignment {
                case .left: style.alignment = .left
                case .center: style.alignment = .center
                case .right: style.alignment = .right
                case .justified: style.alignment = .justified
                }
                for run in paragraph.runs {
                    var attributes: [NSAttributedString.Key: Any] = [.paragraphStyle: style, .font: run.font ?? NSFont.systemFont(ofSize: run.size)]
                    if let color = run.color { attributes[.foregroundColor] = color }
                    if run.underline { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
                    result.append(NSAttributedString(string: run.text, attributes: attributes))
                }
                result.append(NSAttributedString(string: "\n", attributes: [.paragraphStyle: style]))
                cursor = max(cursor, paragraph.top) + paragraph.leading * CGFloat(paragraph.lines)
            }
            if index + 1 < pages.count { result.append(NSAttributedString(string: "\u{0C}")) }
        }
        return result
    }
}
