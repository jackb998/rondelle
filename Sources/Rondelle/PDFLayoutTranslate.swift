import AppKit
import PDFKit

/// «Traduci» for a PDF, keeping its pages: every page is drawn again without its text, and the translated text is
/// written where the original was, in the same size, weight and colour. A page that can't be redrawn faithfully
/// (shadings, patterns, pictures of a kind not read here, a scan) becomes a picture with its text painted over.
/// Either way the original text is not in the result.
enum PDFLayoutTranslate {
    /// A piece of text with the room it had on the page, in points from the top left of the page as shown.
    struct Block {
        var text: String
        var rect: CGRect
        /// Where a single line may grow to on the right without reaching what comes next.
        var limit: CGFloat
        var size: CGFloat
        var leading: CGFloat
        var lines: Int
        var alignment: NSTextAlignment
        var font: NSFont?
        var family: String
        var bold: Bool
        var italic: Bool
        var color: NSColor?
        /// The original lines' rectangles: what is painted over on a page made a picture.
        var lineRects: [CGRect]
        /// The right edge of the column the block starts in: the farthest line starting where it starts.
        var column: CGFloat = 0
        /// Kept from the line above or below it by its size and style only (C2): it stays in its column, and takes a
        /// second line before it gets much smaller than the line it was next to.
        var own = false
        /// Laid out with its section (C2, see `SectionLayout`): at this size whatever its room, or as the page's own
        /// drawing made as much smaller.
        var arranged = false
        var fixed: CGFloat = 0
        var keepScale: CGFloat = 1
        /// From the block's left: where its first line starts, and the others (a list item's hanging indent).
        var firstIndent: CGFloat = 0
        var headIndent: CGFloat = 0
        /// How far the first line's baseline is above its rectangle's bottom.
        var descent: CGFloat = 0
        /// How tall the translated text may grow: down to the next text below, a few lines at most.
        var room: CGFloat = 0
        var underline = false
        /// The PDF's own font for this text, when it has the letters for it.
        var embedded: CGFont?
        /// The letters that font lacks, made from its family's, or the installed font in its place (C2).
        var extra: DocumentFonts.Extra?
        var substitute: DocumentFonts.Substitute?
        /// The PDF's font most of the text is in, and whether the PDF carries that font's program but it can't be
        /// used (not read, or without the letters of the text): the block is then set in an installed font.
        var pdfFont = ""
        /// That font's family, as the document's fonts are told apart (C2).
        var pdfFamily: String?
        var fontUnused = false
        /// The weight the page's text gives the block, before its font's name does: what sentences are joined by.
        var textBold: Bool?
        /// On a picture: how far each family's letters are from the block's, summed over its measured lines by
        /// letter (see `ScannedFonts`), and how many letters were measured.
        var shapes: [String: CGFloat] = [:]
        var shapeLetters = 0
        /// Left as the page has it: figures, turned text, text not seen, text the translation leaves the same.
        var keep = false
        /// How far down a kept block is drawn, when the text above it has grown.
        var shift: CGFloat = 0
        /// Written at an angle on the page (an axis' label): its lines' boxes are the tilted text's, not its letters'.
        var turned = false
        /// In the page's text but not seen on it (white on white, under a picture): nothing to put back.
        var unseen = false
        /// How much of its lines the page shows (see `showing`); nil where it couldn't be told.
        var shows: Float?
        /// A formula editor's line with words, translated: a box much taller than its letters, at no angle.
        var tall = false
        /// Kept from the line above or below it by what the page draws between them: a table's cell.
        var celled = false
        /// Such a line, put where its letters are (see `flatten`).
        var flat = false
        /// From a picture's pixels (see `PDFToWord.Run`).
        var stroke: CGFloat = 0
        var slant: CGFloat = 0
        /// Its first line follows an icon or a bullet drawn as a picture: an item, whose next lines hang.
        var opened = false
        /// What is painted out on a picture: each line's letters, which may reach beyond the line.
        var inkRects: [CGRect] = []
        /// The largest share of its size the text may be drawn at: text of one size on a page shrinks together.
        var cap: CGFloat = 1
        /// A picture's text: how wide its lines' letters are on the page, all lines together.
        var inkWidth: CGFloat = 0
        /// Where its letters must stop so as not to touch other text (see `separate`).
        var bottomLimit = CGFloat.infinity
        var rightLimit = CGFloat.infinity
        /// Its text goes on from another block (a sentence cut by a column, a box or a page): translated with it.
        var continued = false
        /// A line in a label's pill: it gets smaller to stay in it, never onto a second line.
        var boxed = false
        /// A single word with a capital: how much of the area around it the page draws without its text (a map, a
        /// figure). See `keepFigureNames`.
        var drawnUnder: Float = 0
        /// Kept as written by the rules on numbers (a datum, a figure's name). It still holds its place among sentences
        /// across blocks (see `continuations`): the text after it doesn't go to another sentence.
        var asWritten = false
        /// Kept as written, but drawn as text again (a link alone in a font that is here, C1): a cut-out of the page
        /// would be a picture of it.
        var redraw = false
        /// A contents entry (A1): its text without the leader and the page number, which don't go to the translator
        /// and are drawn again after the translation (see `Leader`).
        var leader: Leader?
        /// A sign opening the block's first line («•», «→», a glyph the PDF gives as other characters, «--E») (A2): not
        /// in its text, it is put back as the original page draws it (this rectangle of it), and the translation
        /// starts where the text after it started.
        var sign: CGRect?
        /// Its first piece's colour (`colorKey`): what tells a block from the next (a label in another colour), as
        /// before A3; `color` is the colour it is drawn in.
        var look = 0
        /// Left as it is because it is already in the target language, or in one that can't be translated (C3): a
        /// paragraph, not a name, so written again as text in the PDF's own font where it can be, not as a picture.
        var stays = false
        /// The links in its text (C1), and, once translated, where they are in the translation.
        var links: [PDFLinks.Span] = []
        var places: [PDFLinks.Place] = []
        /// Which of its characters the page draws in which font and colour (C2); empty if not known.
        var pieces: [PDFToWord.Piece] = []
        /// The translation leaves it as it was, and it is written as text again (C2): its font has all its letters, as
        /// the page has them (`asPage`, see `DocumentFonts`), and its lines come out as the page's.
        var again = false
        var asPage = false
        #if DEBUG
        /// Lines or cells joined that `apart` would keep apart (the rule switched off), and lines joined far apart.
        var joinedApart: [String] = []
        /// The colour (`colorKey`) most of its first line's words have (A3, layout check).
        var letterColor: Int?
        #endif

        #if DEBUG
        /// Traced: its lines are drawn in more than one style.
        var mixed = false
        #endif

        /// Keeps a range of its characters only.
        mutating func cut(_ range: Range<Int>) {
            pieces = pieces.compactMap { p in
                let from = max(p.range.lowerBound, range.lowerBound), to = min(p.range.upperBound, range.upperBound)
                guard from < to else { return nil }
                var q = p
                q.range = from - range.lowerBound..<to - range.lowerBound
                return q
            }
        }
    }

    /// A contents entry's end: the leader (dots, or dots and spaces) and the page number when the line has it. The
    /// leader runs from the translated entry to the number, which ends where the page has it.
    struct Leader {
        /// One step of the leader: «.» or «. ».
        var dot: String
        var number: String?
        /// Where the line ends on the page: the number's right edge, or the leader's when the number is apart.
        var end: CGFloat
        /// A space between the leader and the number.
        var gap: Bool
    }

    struct PageText {
        var size: CGSize
        var blocks: [Block]
        /// The text is part of a picture (a scan, slides saved as images, a picture under an invisible text layer):
        /// the page is a picture with the letters painted out.
        var picture = false
        /// The page's link annotations (C1).
        var links: [PDFLinks.Link] = []
        /// The fonts the page's PDF carries, by name (C2).
        var fonts: [String: CGFont] = [:]
    }

    /// Pictures for pages that can't be redrawn: enough for print, as «Oscura».
    static let pictureDPI: CGFloat = 220

    // MARK: Reading

    static func pages(of doc: PDFDocument) throws -> [PageText] {
        var result: [PageText] = []
        let links = PDFLinks.read(doc)
        for i in 0..<doc.pageCount {
            try PDFOps.checkCancelled()
            try autoreleasepool {
                guard let page = doc.page(at: i), let cg = page.pageRef else { return }
                let (raw, size) = PDFToWord.segments(of: page)
                var carried: [String: CGFont] = [:]
                // A table's row given as one line: its cells apart (S3).
                let segments = PDFToWord.cells(raw, page: page, cut: !rowsApartOff)
                var picture = false
                var shown: [PDFToWord.Replay.Shown] = []
                // Text only as an invisible layer over a picture (a scan made searchable, slides saved as images):
                // the letters seen are the picture's, read again from it with their colours.
                if !segments.isEmpty, let probe = probeContext() {
                    let replay = PDFToWord.Replay(drawingOn: probe, page: cg, size: size)
                    replay.collectsText = true
                    replay.run(cg)
                    picture = replay.invisibleText && !replay.visibleText
                    shown = replay.shown
                }
                // The page as seen and drawn without its text: text under a picture or a filled shape changes
                // nothing, and is left out (nothing to translate, nothing to put back).
                let seen = picture || segments.isEmpty ? nil : PDFOps.render(cg, dpi: 100).flatMap { PageBitmap($0, pageWidth: size.width) }
                let bare = seen.flatMap { textless(cg, size: size, like: $0) }
                #if DEBUG
                let off = ProcessInfo.processInfo.environment["RONDELLE_COVERED_OFF"] != nil
                #else
                let off = false
                #endif
                var visible = segments
                if !off, let seen, let bare {
                    let gone = covered(segments, seen: seen, bare: bare, shown: shown)
                    #if DEBUG
                    if LayoutCheck.on { for k in gone.sorted() { fputs("coperto\tp\(i + 1)\t\(segments[k].text.prefix(50))\n", stderr) } }
                    #endif
                    visible = segments.indices.filter { !gone.contains($0) }.map { segments[$0] }
                }
                if !picture {
                    readLooks(shown, into: &visible)
                    readPieces(of: page, into: &visible)
                }
                // A legend's square or a drawn bullet before a line: it starts an item of its own.
                if let bare {
                    for k in visible.indices {
                        visible[k].sign = bare.sign(before: visible[k].x, top: visible[k].top, bottom: visible[k].bottom, size: visible[k].size)
                    }
                }
                // A picture set at a line's end (a formula) is a piece of its own: the text before it stops there.
                if !picture, !Self.off(.pictures) {
                    for k in visible.indices where visible[k].text.contains("\u{FFFC}") && blank(visible[k].text) {
                        let p = visible[k]
                        let row = visible.indices.filter { j in
                            let middle = (visible[j].top + visible[j].bottom) / 2
                            return j != k && middle > p.top && middle < p.bottom && visible[j].text.contains(where: \.isLetter)
                        }
                        guard !row.contains(where: { visible[$0].x >= p.right - visible[$0].size && visible[$0].x - p.right < visible[$0].size }) else { continue }
                        visible[k].apart = true
                        for j in row where visible[j].right <= p.x + visible[j].size && p.x - visible[j].right < visible[j].size * 2 { visible[j].pictured = true }
                    }
                }
                if !picture, !Self.off(.tall) { flatten(&visible, shown: shown) }
                var blocks = picture ? [] : self.blocks(PDFToWord.rows(visible), width: size.width, bare: bare)
                if blocks.isEmpty {
                    blocks = try scannedBlocks(cg, size: size)
                    picture = true
                }
                if picture {
                    // Figures, and one or two letters alone (a page number OCR misreads), stay in the picture. Data
                    // too, once the document's sizes are set (see below).
                    for k in blocks.indices where blocks[k].text.filter(\.isLetter).count <= 2 { blocks[k].keep = true }
                    // (An address or a link alone stays in it too, once the sizes are set: see below.)
                    try PDFLinks.attach(links[i], to: &blocks, page: page, shown: [], fonts: [:], picture: true)
                } else {
                    var unread = Set<String>()
                    var fresh = Set<String>()
                    let fonts = EmbeddedFonts.programs(of: cg, unread: &unread, fresh: &fresh)
                    carried = fonts
                    #if DEBUG
                    if ProcessInfo.processInfo.environment["RONDELLE_LAYOUT_TRACE"] != nil {
                        fputs("font p\(i): \(fonts.keys.sorted()) pezzi \(shown.count)\n", stderr)
                        for (name, program) in fonts {
                            let f = CTFontCreateWithGraphicsFont(program, 12, nil, nil)
                            let missing = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789,.".unicodeScalars.filter { !EmbeddedFonts.has(f, $0) }
                            fputs("  \(name): glifi \(program.numberOfGlyphs) mancano \(String(String.UnicodeScalarView(missing)))\n", stderr)
                        }
                    }
                    #endif
                    #if DEBUG
                    if let dir = ProcessInfo.processInfo.environment["RONDELLE_BARE_DUMP"], let image = seen?.context.makeImage(),
                       let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
                        try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("seen-p\(i + 1).png"))
                    }
                    #endif
                    for k in blocks.indices where !entriesOff {
                        // A contents entry: only the entry goes to the translator; its leader and page number are drawn
                        // again after it (A1).
                        if let entry = leader(blocks[k].text), let last = blocks[k].lineRects.last {
                            let before = blocks[k].text.prefix { $0.isWhitespace }.count
                            blocks[k].cut(before..<before + entry.head.count)
                            blocks[k].text = entry.head
                            blocks[k].leader = Leader(dot: entry.dot, number: entry.number, end: last.maxX, gap: entry.gap)
                            // An entry's line PDFKit gives much taller than its text (with an empty line under it): the
                            // line of its size on the page, its baseline where the leader's dots and the number stand.
                            let b = blocks[k], line = b.lineRects[0]
                            if b.lines == 1, line.height > b.size * 1.9, let seen, let bare,
                               let ink = inkSpan(CGRect(x: line.maxX - b.size * 3, y: line.minY, width: b.size * 3, height: line.height), seen: seen, bare: bare) {
                                let usual = blocks.filter { $0.lines == 1 && abs($0.size - b.size) < 0.3 && $0.rect.height <= $0.size * 1.9 }.map(\.rect.height).sorted()
                                let height = usual.isEmpty ? b.size * 1.37 : usual[usual.count / 2]
                                let r = CGRect(x: line.minX, y: ink.bottom + b.descent - height, width: line.width, height: height)
                                blocks[k].rect = r
                                blocks[k].lineRects = [r]
                                blocks[k].inkRects = [r]
                            }
                        }
                        // A sign opening the first line stays as the page draws it; the translation starts where the
                        // text after it did (A2).
                        let b = blocks[k]
                        // (Not on a formula editor's tall line: without its bullet, mostly mathematics, the translator
                        // gives the text back as it was.)
                        if b.alignment != .center || b.lineRects[0].width >= b.rect.width * 0.8, b.lineRects[0].height <= b.size * 1.9, !b.flat,
                           let word = signWord(b.text), let seen, let bare,
                           let at = signPlace(b.lineRects[0], size: b.size, seen: seen, bare: bare) {
                            let line = b.lineRects[0]
                            // (A full line taken as centred or set to the right is an item: from its sign on.)
                            if b.alignment == .right || b.alignment == .center {
                                blocks[k].alignment = .left
                                blocks[k].rect = Self.off(.follow) ? line : b.lineRects.reduce(line) { $0.union($1) }
                                blocks[k].limit = max(b.limit, line.maxX)
                            }
                            let from = min(line.minX, at.from) - 1
                            blocks[k].sign = CGRect(x: from, y: line.minY, width: (at.to + at.text) / 2 - from, height: line.height)
                            let rest = String(b.text.drop { $0.isWhitespace }.dropFirst(word.count).drop { $0.isWhitespace })
                            blocks[k].cut(b.text.count - rest.count..<b.text.count)
                            blocks[k].text = rest
                            blocks[k].firstIndent = at.text - blocks[k].rect.minX
                        }
                        #if DEBUG
                        if ProcessInfo.processInfo.environment["RONDELLE_LAYOUT_TRACE"] != nil {
                            if let l = blocks[k].leader { fputs("voce\tp\(i + 1)\t\(k)\t«\(l.dot)» \(l.number ?? "-")\(l.gap ? " spazio" : "")\t\(blocks[k].text.prefix(50))\n", stderr) }
                            if let word = signWord(b.text) {
                                var pattern = ""
                                if blocks[k].sign == nil, let seen, let bare, let box = seen.box(CGRect(x: b.lineRects[0].minX - b.size * 0.5, y: b.lineRects[0].minY, width: b.size * 4.5, height: b.lineRects[0].height)) {
                                    pattern = String(format: " al%d pos%@ x%.1f y%.1f h%.1f ", b.alignment.rawValue, signPlace(b.lineRects[0], size: b.size, seen: seen, bare: bare) == nil ? "no" : "sì", b.lineRects[0].minX, b.lineRects[0].minY, b.lineRects[0].height) + String((box.x0...box.x1).map { x in (box.y0...box.y1).contains { y in PageBitmap.distance(seen.get(x, y), bare.get(min(x, bare.width - 1), min(y, bare.height - 1))) > 40 } ? "#" : "." })
                                }
                                fputs("segno\tp\(i + 1)\t\(k)\t«\(word)»\t\(blocks[k].sign.map { String(format: "x%.1f-%.1f testo %.1f", $0.minX, $0.maxX, blocks[k].rect.minX + blocks[k].firstIndent) } ?? "non misurato" + pattern)\t\(b.text.prefix(40))\n", stderr)
                            }
                        }
                        #endif
                    }
                    try PDFLinks.attach(links[i], to: &blocks, page: page, shown: shown, fonts: fonts, picture: false)
                    let bands = blocks.map { b in b.lineRects.map { letters($0, of: b, above: 0.75, below: 0.22) } }
                    for k in blocks.indices {
                        let b = blocks[k]
                        // The PDF's font most of the block's pieces start in.
                        var votes: [String: Int] = [:]
                        // (By the letters each piece shows: a paragraph with a few words in bold is in its light font.)
                        for s in shown where b.lineRects.contains(where: { $0.insetBy(dx: -2, dy: -2).contains(s.point) }) { votes[s.font, default: 0] += fontsOff ? 1 : s.count }
                        let name = votes.max { ($0.value, $0.key) < ($1.value, $1.key) }?.key ?? b.font?.fontName ?? ""
                        blocks[k].pdfFont = name
                        // The size the page draws the text at, where the PDF's text gives another (F1): most of the
                        // block's letters at one size, far from the given one.
                        if !fontsOff {
                            var sizes: [CGFloat: Int] = [:]
                            var all = 0
                            var pieces = shown.filter { s in s.size >= 3 && s.size <= 200 && b.lineRects.contains(where: { $0.insetBy(dx: -2, dy: -2).contains(s.point) }) }
                            // (A contents entry: its words, not its leader's dots, which may be smaller.)
                            if b.leader != nil, let line = b.lineRects.first {
                                pieces = Array(pieces.filter { line.insetBy(dx: -2, dy: -2).contains($0.point) }.sorted { $0.point.x < $1.point.x }.prefix(1))
                            }
                            for s in pieces {
                                sizes[(s.size * 4).rounded() / 4, default: 0] += s.count
                                all += s.count
                            }
                            if let (drawn, n) = sizes.max(by: { ($0.value, $0.key) < ($1.value, $1.key) }), n * 10 >= all * 7,
                               abs(drawn - b.size) > b.size * 0.08 {
                                #if DEBUG
                                if ProcessInfo.processInfo.environment["RONDELLE_LAYOUT_TRACE"] != nil {
                                    fputs("corpo\tp\(i + 1)\t\(k)\ts\(b.size) → s\(drawn)\t\(b.text.prefix(40))\n", stderr)
                                }
                                #endif
                                blocks[k].size = drawn
                            }
                        }
                        let program = fonts[name] ?? fonts[EmbeddedFonts.cleanName(name)]
                        if let program, EmbeddedFonts.covers(program, b.text) {
                            blocks[k].embedded = program
                            // (Only where the font is used by the rules of F1: elsewhere sentences are joined as before.)
                            if !fontsOff, fresh.contains(name) || fresh.contains(EmbeddedFonts.cleanName(name)) || !EmbeddedFonts.covers(program, b.text, strict: true) {
                                blocks[k].textBold = b.bold
                            }
                            let lower = name.lowercased()
                            blocks[k].bold = ["bold", "black", "heavy", "semibold", "demi"].contains { lower.contains($0) }
                            blocks[k].italic = lower.contains("italic") || lower.contains("oblique")
                        } else {
                            blocks[k].fontUnused = program != nil || unread.contains(name) || unread.contains(EmbeddedFonts.cleanName(name))
                        }
                        #if DEBUG
                        if ProcessInfo.processInfo.environment["RONDELLE_LAYOUT_TRACE"] != nil {
                            var state = blocks[k].embedded != nil ? "usato" : program != nil ? "senza lettere" : blocks[k].fontUnused ? "non letto" : "assente"
                            if blocks[k].embedded == nil, let program {
                                let f = CTFontCreateWithGraphicsFont(program, 12, nil, nil)
                                state += " " + String(String.UnicodeScalarView(Set(b.text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) && !EmbeddedFonts.usable(f, $0) }).sorted().prefix(20)))
                            }
                            fputs("font-blocco\tp\(i + 1)\t\(k)\t\(name)\t\(state)\t\(b.text.prefix(40))\n", stderr)
                        }
                        #endif
                        // Not a line that can be written again: a label at an angle (PDFKit gives its tilted box),
                        // rows that come as one line, a formula in a mathematics font. Its box is much taller than
                        // its letters.
                        let turned = b.lines == 1 && b.rect.height > b.size * 1.9
                        // Really at an angle: a fair share of its pieces are written turned (a row of slanted
                        // labels comes as one line with the level text around it). Where the page's pieces don't
                        // say, the tall box does.
                        let turns = angles(of: b, shown: shown)
                        let pieces = turns.values.reduce(0, +)
                        blocks[k].turned = pieces > 0 ? turns.filter { abs($0.key) > 5 }.values.reduce(0, +) * 5 >= pieces : turned
                        var hidden = seen.map { s in !b.lineRects.contains { s.ink(in: $0, threshold: 24) != nil } } ?? false
                        // Ink in its box isn't enough: a picture or a shape drawn over the text has ink too. The text
                        // shows only where the page drawn without any text differs from the page as seen (covered
                        // pieces are already left out; this is what the layout check measures). Only lines of the
                        // usual height, where the page's own drawing puts the text: a tall line (a formula editor's)
                        // has its letters somewhere in it, the band would miss them and the text, taken as covered,
                        // would not be put back.
                        let placed = shown.contains { s in b.lineRects.contains { $0.insetBy(dx: -2, dy: -2).contains(s.point) } }
                        let usual = b.lineRects.allSatisfy { $0.height <= b.size * 1.9 }
                        if !hidden, placed, usual, let seen, let bare {
                            let others = bands.indices.filter { $0 != k }.flatMap { bands[$0] }
                            blocks[k].shows = showing(bands[k], seen: seen, bare: bare, others: others)
                            #if DEBUG
                            if LayoutCheck.on, let v = blocks[k].shows {
                                fputs("vista\tp\(i + 1)\t\(k)\t\(String(format: "%.3f", v))\t\(String(format: "x%.0f y%.0f w%.0f h%.0f", b.rect.minX, b.rect.minY, b.rect.width, b.rect.height))\t\(b.text.prefix(50).replacingOccurrences(of: "\n", with: " "))\n", stderr)
                            }
                            #endif
                            if !off, let v = blocks[k].shows, v < Self.showsLeast { hidden = true }
                        }
                        blocks[k].unseen = hidden
                        // A name on a drawing? What the page draws around a single word with a capital.
                        if !numbersOff, let bare, Self.name(b.text), let box = bare.box(b.rect.insetBy(dx: -b.size, dy: -b.size / 2)) {
                            blocks[k].drawnUnder = bare.offPaper(box)
                        }
                        // A tall line that isn't turned: a formula editor's line (its mathematics font's line is
                        // several times its letters), or rows of a label that come as one line. Words in a formula
                        // editor's line are translated; a formula alone (mathematics letters, no word) and rows that
                        // come as one line are left as the page draws them, which writing them again would lose.
                        // Several rows of a paragraph or a table cell can come as one such line too: its text is
                        // much wider than the line.
                        let level = turned && !blocks[k].turned
                        let formula = level && (Self.formula(b.text) || mathematics(of: b, shown: shown) == 0
                            || textWidth(blocks[k], size: b.size) > (b.lineRects.first?.width ?? b.rect.width) * 1.1)
                        blocks[k].tall = level && !formula
                        // A datum (a figure's value, a measure) is written as the page has it (N1).
                        // Links alone too (C1).
                        let datum = !numbersOff && Self.datum(b.text) || PDFLinks.only(b)
                        if blocks[k].turned || hidden || formula || !b.text.contains(where: \.isLetter) { blocks[k].keep = true }
                        // (A line with a picture set among its words: written again, its words would be over it.)
                        if !Self.off(.pictures), level, Self.inset(b.text) { blocks[k].keep = true }
                        // (Its place is its letters', not its line's: the text over and under it isn't on it.)
                        if !Self.off(.tall), level, blocks[k].keep, !hidden, !blank(b.text) { blocks[k].rect = letters(b.lineRects[0], of: blocks[k]) }
                        if datum, !blocks[k].keep { blocks[k].keep = true; blocks[k].asWritten = true }
                        if blocks[k].keep, !blocks[k].turned, !hidden, !formula, !turned, PDFLinks.only(b) { blocks[k].redraw = hasFont(blocks[k]) }
                    }
                }
                for k in blocks.indices {
                    let b = blocks[k].rect
                    let below = blocks.filter { $0.rect.minY >= b.maxY - 1 && min($0.rect.maxX, b.maxX) - max($0.rect.minX, b.minX) > 0 }.map(\.rect.minY).min()
                    let most = b.height + blocks[k].leading * 4
                    // Half the original gap to what follows stays free.
                    let next = below ?? size.height - 20
                    blocks[k].room = max(b.height, min(most, next - b.minY - max(2, (next - b.maxY) / 2)))
                }
                #if DEBUG
                if ProcessInfo.processInfo.environment["RONDELLE_LAYOUT_TRACE"] != nil {
                    for (k, b) in blocks.enumerated() {
                        for l in b.links { fputs("link\tp\(i + 1)\t\(k)\t\(l.link.map { "\(links[i][$0].target)" } ?? "testo")\t\(l.fixed ? "fermo" : "tradotto")\t\(l.style?.pdfFont ?? "")\t«\(String(Array(b.text)[l.range.clamped(to: 0..<b.text.count)]))»\n", stderr) }
                        let why = !b.keep ? "" : picture ? "lettere≤2" : b.unseen ? "nascosto"
                            : !b.text.contains(where: \.isLetter) ? (blank(b.text) ? "vuoto" : "cifre") : b.turned ? "girato" : datum(b.text) && !numbersOff ? "dato" : PDFLinks.only(b) ? "link" : "formula"
                        let lines = b.lineRects.map { String(format: "%.1f,%.1f,%.1f,%.1f", $0.minX, $0.minY, $0.width, $0.height) }.joined(separator: ";")
                        fputs("riquadro\tp\(i + 1)\t\(k)\t\(picture ? "immagine" : "testo")\t\(b.keep ? "tenuto" : "tradotto")\t\(why)\t\(String(format: "%.1f,%.1f,%.1f,%.1f", b.rect.minX, b.rect.minY, b.rect.width, b.rect.height))\t\(lines)\ts\(b.size)\t\(b.text.prefix(60).replacingOccurrences(of: "\n", with: " "))\td\(String(format: "%.2f", b.descent))\t\(angles(of: b, shown: shown).sorted { $0.value > $1.value }.map { "\($0.key)×\($0.value)" }.joined(separator: ";"))\tm\(mathematics(of: b, shown: shown))\tw\(String(format: "%.2f", textWidth(b, size: b.size) / max(b.lineRects.first?.width ?? 1, 1)))\tc\(colorKey(b.color))\n", stderr)
                    }
                    for b in blocks {
                        fputs("blocco p\(i) \(b.lines)r x\(Int(b.rect.minX)) y\(Int(b.rect.minY)) s\(b.size) \(b.font?.fontName ?? b.family)\(b.embedded.map { " emb:" + (($0.postScriptName as String?) ?? "") } ?? "")\(b.keep ? " keep" : "")\(b.bold ? " b" : "") \(b.text.prefix(50))\n", stderr)
                    }
                }
                #endif
                result.append(PageText(size: size, blocks: blocks, picture: picture, links: links[i], fonts: carried))
            }
        }
        #if DEBUG
        if ProcessInfo.processInfo.environment["RONDELLE_STYLE_TRACE"] != nil {
            for (n, page) in result.enumerated() where !page.picture {
                for (k, b) in page.blocks.enumerated() where !b.keep || b.redraw {
                    let t = Array(b.text)
                    if b.pieces.isEmpty { fputs("stili\tp\(n + 1)\t\(k)\tnon letti\t\(b.lines)\t\(b.mixed)\t\(b.text.prefix(60))\n", stderr); continue }
                    func name(_ p: PDFToWord.Piece) -> String {
                        let l = p.font.lowercased()
                        return (["bold", "black", "heavy", "demi"].contains { l.contains($0) } ? "B" : "") + (l.contains("italic") || l.contains("oblique") ? "I" : "")
                    }
                    var parts: [(String, String)] = []
                    for p in b.pieces where p.range.upperBound <= t.count {
                        let s = String(t[p.range])
                        if !s.contains(where: { $0.isLetter || $0.isNumber }), !parts.isEmpty { parts[parts.count - 1].1 += s; continue }
                        if let last = parts.last, last.0 == name(p) { parts[parts.count - 1].1 += s } else { parts.append((name(p), s)) }
                    }
                    if parts.count > 1 { fputs("stili\tp\(n + 1)\t\(k)\t\(parts.count)\t\(parts.map { "[\($0.0)]\($0.1)" }.joined(separator: "\u{1}"))\n", stderr) }
                }
            }
        }
        #endif
        unify(&result)
        // A picture's addresses and links alone stay in it (C1): only now, as its data below.
        for p in result.indices where result[p].picture {
            for k in result[p].blocks.indices where !result[p].blocks[k].keep && PDFLinks.only(result[p].blocks[k]) {
                result[p].blocks[k].keep = true
                result[p].blocks[k].asWritten = true
            }
        }
        if !numbersOff {
            // A picture's data stay in it (N1). Only now: the sizes are set over the text that is written again, which
            // a datum (a formula read from the pixels, with its own size) is not part of either way.
            for p in result.indices where result[p].picture {
                for k in result[p].blocks.indices where !result[p].blocks[k].keep && datum(result[p].blocks[k].text) {
                    result[p].blocks[k].keep = true
                    result[p].blocks[k].asWritten = true
                    #if DEBUG
                    if ProcessInfo.processInfo.environment["RONDELLE_LAYOUT_TRACE"] != nil {
                        fputs("dato\tp\(p + 1)\t\(k)\t\(result[p].blocks[k].text.prefix(60).replacingOccurrences(of: "\n", with: " "))\n", stderr)
                    }
                    #endif
                }
            }
            keepFigureNames(&result)
        }
        return result
    }

    /// One word with a capital, which may be a place's or a thing's name («Echallens», «Mont-d’Or»).
    static func name(_ text: String) -> Bool {
        let word = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return word.first?.isUppercase == true && !word.contains(where: \.isWhitespace) && word.filter(\.isLetter).count >= 2
    }

    /// A map's places and a figure's names (N2). In a figure (many short labels much smaller than the text), a single
    /// word with a capital on what the page draws is a name: the translator, given it alone, makes a word of it
    /// («Léman» → «Ginevra», «Echallens» → «Scagli»). It stays as the page has it. Only where such names are most of
    /// the labels with words, as on a map: a chart's categories are phrases («Fraud Examiners»), and its few single
    /// words («Economists») are translated with them.
    private static func keepFigureNames(_ pages: inout [PageText]) {
        var weights: [CGFloat: Int] = [:]
        for b in pages.filter({ !$0.picture }).flatMap(\.blocks) where !b.keep { weights[(b.size * 2).rounded() / 2, default: 0] += b.text.count }
        guard let body = weights.max(by: { ($0.value, $0.key) < ($1.value, $1.key) })?.key else { return }
        for p in pages.indices where !pages[p].picture {
            let labels = pages[p].blocks.indices.filter { k in
                let b = pages[p].blocks[k]
                return b.size < body * 0.6 && b.text.split(whereSeparator: \.isWhitespace).count <= 3
            }
            let worded = labels.filter { pages[p].blocks[$0].text.filter(\.isLetter).count >= 2 && !datum(pages[p].blocks[$0].text) }
            let names = labels.filter { !pages[p].blocks[$0].keep && name(pages[p].blocks[$0].text) && pages[p].blocks[$0].drawnUnder >= 0.3 }
            let figure = names.count >= 8 && names.count * 2 >= worded.count
            #if DEBUG
            if ProcessInfo.processInfo.environment["RONDELLE_LAYOUT_TRACE"] != nil, !names.isEmpty {
                fputs("figura\tp\(p + 1)\tetichette \(labels.count) con parole \(worded.count) nomi \(names.count)\t\(figure ? "tenuti" : "tradotti")\t\(names.map { pages[p].blocks[$0].text.prefix(20) }.joined(separator: "|").prefix(300))\n", stderr)
            }
            #endif
            guard figure else { continue }
            for k in names { pages[p].blocks[k].keep = true; pages[p].blocks[k].asWritten = true }
        }
    }

    /// Each measured size moved to the densest size near it (mean shift): lines of one kind, measured a little
    /// differently each, end up with one size, and a few headings keep theirs.
    static func modes(_ values: [CGFloat]) -> [CGFloat: CGFloat] {
        var result: [CGFloat: CGFloat] = [:]
        for v in Set(values) {
            var c = v
            for _ in 0..<12 {
                let near = values.filter { abs($0 - c) <= c * 0.09 }
                guard !near.isEmpty else { break }
                let next = near.reduce(0, +) / CGFloat(near.count)
                if abs(next - c) < 0.01 { break }
                c = next
            }
            result[v] = c
        }
        return result
    }

    /// Pages that are pictures: sizes, weight and slant decided over the whole document, so that one kind of text
    /// looks the same on every page (pixels measure each line a little differently).
    private static func unify(_ pages: inout [PageText]) {
        let all = pages.filter(\.picture).flatMap(\.blocks).filter { !$0.keep }
        guard all.count >= 3 else { return }
        let snapped = modes(all.flatMap { b in Array(repeating: b.size, count: b.lines) })
        let strokes = all.map(\.stroke).sorted()
        let usual = strokes[strokes.count / 2]
        // One kind of text by its colour, other than the text's own (headings in grey): when the kind is usually
        // heavier than the text, it is set in a heavier face. A semibold in a light colour measures thinner than a
        // bold in black, and line by line falls just short of it.
        var kinds: [Int: (strokes: [CGFloat], lines: Int)] = [:]
        for b in all {
            kinds[b.look, default: ([], 0)].strokes.append(b.stroke)
            kinds[b.look, default: ([], 0)].lines += b.lines
        }
        let text = kinds.max { ($0.value.lines, $0.key) < ($1.value.lines, $1.key) }?.key
        let heavy = Set(kinds.filter { $0.key != text && $0.value.strokes.count >= 5
            && $0.value.strokes.sorted()[$0.value.strokes.count / 2] >= usual * 1.1 }.keys)
        func bold(_ b: Block, on page: [Block]) -> Bool {
            let kind = b.look
            guard heavy.contains(kind) else { return b.stroke > usual * 1.3 }
            guard startsLowercase(b.text) else { return b.stroke > usual * 1.05 }
            // Starting in small letters, it goes on from the line just above it (a heading's second line, a byline
            // under its title) and has its weight; with none above, it is measured as the text is.
            let above = page.filter { !$0.keep && $0.look == kind && $0.rect.midY < b.rect.minY && b.rect.minY - $0.rect.maxY < b.size
                && min($0.rect.maxX, b.rect.maxX) > max($0.rect.minX, b.rect.minX) }.max { $0.rect.maxY < $1.rect.maxY }
            if let above { return above.stroke > usual * 1.05 }
            return b.stroke > usual * 1.3
        }
        // The family for each text size (F2): the one closest to the letters of the size's lines over the document,
        // when clearly closer than Helvetica Neue's (by a quarter, over a hundred letters or more).
        func level(_ b: Block) -> CGFloat { ((snapped[b.size] ?? b.size) * 2).rounded() / 2 }
        var groups: [CGFloat: (sums: [String: CGFloat], letters: Int)] = [:]
        for b in all where b.shapeLetters > 0 {
            for (family, d) in b.shapes { groups[level(b), default: ([:], 0)].sums[family, default: 0] += d }
            groups[level(b), default: ([:], 0)].letters += b.shapeLetters
        }
        var chosen: [CGFloat: String] = [:]
        for (key, g) in groups where g.letters >= 100 {
            guard let usual = g.sums[ScannedFonts.usual], let best = g.sums.min(by: { ($0.value, $0.key) < ($1.value, $1.key) }),
                  best.key != ScannedFonts.usual, best.value < usual * 0.75 else { continue }
            chosen[key] = best.key
        }
        #if DEBUG
        if ProcessInfo.processInfo.environment["RONDELLE_LAYOUT_TRACE"] != nil {
            for (key, g) in groups.sorted(by: { $0.key < $1.key }) {
                let list = ScannedFonts.families.map { "\($0) " + String(format: "%.3f", (g.sums[$0] ?? 0) / CGFloat(max(g.letters, 1))) }.joined(separator: " · ")
                fputs("famiglia\ts\(key)\tlettere \(g.letters)\t\(list)\t→ \(chosen[key] ?? ScannedFonts.usual)\n", stderr)
            }
        }
        #endif
        var families: [(p: Int, k: Int, family: String, size: CGFloat)] = []
        // Set once the sizes are checked (below): a block whose size is found misread (a label in a figure measured
        // as tall as the text) keeps Helvetica Neue.
        defer {
            for f in families where pages[f.p].blocks[f.k].size == f.size {
                let b = pages[f.p].blocks[f.k]
                pages[f.p].blocks[f.k].family = f.family
                pages[f.p].blocks[f.k].size = (b.size * ScannedFonts.factor(f.family, capitals: !b.text.contains(where: \.isLowercase)) * 2).rounded() / 2
            }
        }
        for p in pages.indices where pages[p].picture {
            let page = pages[p].blocks
            for k in pages[p].blocks.indices {
                var b = pages[p].blocks[k]
                // (Only a block whose own letters were measured and are closer to it too.)
                var family = b.keep ? nil : chosen[level(b)]
                if let f = family, !(b.shapeLetters > 0 && (b.shapes[f] ?? .infinity) < (b.shapes[ScannedFonts.usual] ?? 0)) { family = nil }
                defer { if let family { families.append((p, k, family, pages[p].blocks[k].size)) } }
                if let mode = snapped[b.size] {
                    let size = (mode * 2).rounded() / 2
                    if b.lines == 1 { b.leading = max(b.leading * size / b.size, size * 1.15) }
                    b.size = size
                }
                b.bold = bold(b, on: page)
                pages[p].blocks[k] = b
                #if DEBUG
                if ProcessInfo.processInfo.environment["RONDELLE_BOLD_TRACE"] != nil, !b.keep {
                    fputs("grassetto p\(p + 1) \(b.bold ? "B" : "-") \(String(format: "%.2f", b.stroke / max(usual, 0.0001))) \(b.text.prefix(40))\n", stderr)
                    fputs("aspetto p\(p + 1) s\(b.size) c\(colorKey(b.color)) r\(b.lines) y\(Int(b.rect.minY)) \(String(format: "%.2f", b.stroke / max(usual, 0.0001))) \(b.text.prefix(30))\n", stderr)
                }
                #endif
            }
        }
        // A block whose text, at its size, is much wider or narrower against its letters on the page than the
        // document's text usually is: its size was misread (or given another line's). It takes the usual proportion.
        func ratio(_ b: Block) -> CGFloat? { b.inkWidth > b.size * 1.5 ? textWidth(b, size: b.size) / b.inkWidth : nil }
        let ratios = pages.filter(\.picture).flatMap(\.blocks).filter { !$0.keep }.compactMap(ratio).sorted()
        guard ratios.count >= 5 else { return }
        #if DEBUG
        if ProcessInfo.processInfo.environment["RONDELLE_OLD"] != nil { return }
        #endif
        let middle = ratios[ratios.count / 2]
        // The document's sizes: those of three lines or more. A corrected size goes to the nearest of them.
        var lines: [CGFloat: Int] = [:]
        for b in pages.filter(\.picture).flatMap(\.blocks) where !b.keep { lines[b.size, default: 0] += b.lines }
        let levels = lines.filter { $0.value >= 3 }.map(\.key)
        // A short word too (a handwritten label in a figure, measured much taller than its letters are wide): at its
        // size its text twice as wide as its letters on the page or more.
        func misread(_ b: Block) -> CGFloat? {
            if let r = ratio(b) { return r }
            guard keepsOffDrawing, b.inkWidth > 0, case let r = textWidth(b, size: b.size) / b.inkWidth, r > 2 else { return nil }
            return r
        }
        for p in pages.indices where pages[p].picture {
            for k in pages[p].blocks.indices where !pages[p].blocks[k].keep {
                let b = pages[p].blocks[k]
                guard let r = misread(b), r < middle * 0.8 || r > middle * 1.25 else { continue }
                var size = (b.size * middle / r * 2).rounded() / 2
                if let level = levels.min(by: { abs($0 - size) < abs($1 - size) }), abs(level - size) < size * 0.12 { size = level }
                pages[p].blocks[k].size = size
                if b.lines == 1 { pages[p].blocks[k].leading = max(b.leading * size / b.size, size * 1.15) }
            }
        }
    }

    private static func probeContext() -> CGContext? {
        CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    /// The lines OCR finds in the page's picture, joined into blocks as a page's own text would be, with the size,
    /// colour and weight their pixels show.
    private static func scannedBlocks(_ page: CGPDFPage, size: CGSize) throws -> [Block] {
        guard let image = PDFOps.render(page, dpi: 200), let bitmap = PageBitmap(image, pageWidth: size.width) else { return [] }
        struct Found { var text: String; var ink: PageBitmap.Ink; var size: CGFloat; var baseline: CGFloat; var stroke: CGFloat; var slant: CGFloat; var box: CGFloat; var ocr: CGRect
                       var shapes: [String: CGFloat] = [:] }
        var recognized: [TextRecognition.Line] = []
        #if DEBUG
        // Layout rounds: Vision reads a page a little differently each time; the lines kept in a file make rounds comparable.
        var cacheFile: URL?
        if let dir = ProcessInfo.processInfo.environment["RONDELLE_OCR_CACHE"], let data = image.dataProvider?.data as Data? {
            var hash: UInt64 = 0xcbf29ce484222325
            for i in stride(from: 0, to: data.count, by: 31) { hash = (hash ^ UInt64(data[i])) &* 0x100000001b3 }
            let file = URL(fileURLWithPath: dir).appendingPathComponent("\(image.width)x\(image.height)-\(String(hash, radix: 16)).json")
            cacheFile = file
            if let rows = try? JSONDecoder().decode([[String]].self, from: Data(contentsOf: file)) {
                recognized = rows.map { r in
                    TextRecognition.Line(text: r[0], box: CGRect(x: Double(r[1])!, y: Double(r[2])!, width: Double(r[3])!, height: Double(r[4])!))
                }
            }
        }
        if recognized.isEmpty {
            recognized = try TextRecognition.lines(in: image)
            if let cacheFile {
                let rows = recognized.map { [$0.text, "\($0.box.minX)", "\($0.box.minY)", "\($0.box.width)", "\($0.box.height)"] }
                try? JSONEncoder().encode(rows).write(to: cacheFile)
            }
        }
        #else
        recognized = try TextRecognition.lines(in: image)
        #endif
        // OCR boxes, in points from the top. A box reaching into the line below or above (a tall box over a list
        // item) stops halfway between the two lines: otherwise the other line's letters are measured as its own.
        var boxes = recognized.map { line in
            CGRect(x: line.box.minX * size.width, y: (1 - line.box.maxY) * size.height, width: line.box.width * size.width, height: line.box.height * size.height)
        }
        let original = boxes
        // (Only against a line about as tall: a heading's box over its small byline is left whole.)
        for i in boxes.indices {
            for (j, o) in original.enumerated() where j != i && min(o.maxX, original[i].maxX) - max(o.minX, original[i].minX) > 0
                && o.minY < original[i].maxY && o.maxY > original[i].minY && o.height >= original[i].height * 0.7 {
                let middle = (original[i].midY + o.midY) / 2
                if o.midY > original[i].midY + 2, middle < boxes[i].maxY { boxes[i].size.height = middle - boxes[i].minY }
                if o.midY < original[i].midY - 2, middle > boxes[i].minY { boxes[i].size.height = boxes[i].maxY - middle; boxes[i].origin.y = middle }
            }
        }
        var found = recognized.indices.compactMap { index -> Found? in
            let line = recognized[index]
            let rect = boxes[index]
            let text = line.text
            #if DEBUG
            if ProcessInfo.processInfo.environment["RONDELLE_SIZE_TRACE"] != nil, rect.height > 2 {
                let ink = bitmap.ink(in: rect)
                if ink == nil || bitmap.core(of: ink!) == nil { fputs("scartata «\(text.prefix(24))» \(ink == nil ? "senza inchiostro" : "senza banda") y\(Int(rect.minY))\n", stderr) }
            }
            #endif
            guard rect.height > 2, text.contains(where: { $0.isLetter || $0.isNumber }), let ink = bitmap.ink(in: rect),
                  let core = bitmap.core(of: ink) else { return nil }
            // The densest rows are the small letters' height, about half the size, or the capitals' in a line of
            // capitals; their bottom is the baseline.
            let capitals = !text.contains(where: \.isLowercase)
            // Mostly figures and capitals («Auto: 15.000€»): the densest rows are their height, not the small letters'.
            let small = text.filter(\.isLowercase).count
            let tall = text.filter { $0.isNumber || $0.isUppercase || "€$£%".contains($0) }.count
            // A line of capitals: their full height (the step method finds a crossbar).
            let band = core.bottom - core.top
            var figures = !capitals && tall * 3 > small * 2
            var size = capitals ? (core.bottom - ink.rect.minY) / 0.72 : band / (figures ? 0.72 : 0.52)
            var baseline = core.bottom
            // Against the OCR line's own height: far from it, the pixels were misread (a coloured bar's edge).
            let usual = rect.height * 0.85
            if size > usual * 1.4 || size < usual * 0.6 {
                size = usual
                baseline = min(rect.maxY, ink.rect.maxY)
            } else if !capitals, !figures, tall > 0, core.top - ink.rect.minY < band * 0.15, ink.rect.maxY - core.bottom <= band * 0.5,
                      band / 0.72 >= usual * 0.9 {
                // The band starts where the letters' ink does, in a line with capitals or figures, and nothing but
                // descenders hangs below it: it is the capitals' height, however few they are («all'Offerta Fuori
                // Sede" CFAOFS).»), and the line as tall as its OCR line says.
                size = band / 0.72
                figures = true
            }
            // The strokes are measured against the band's height: in a line mostly of figures («Casa: 200.000€») the band
            // is the capitals' height, not the small letters', and bold letters there measured as thin as regular ones.
            let stroke = core.stroke * (figures ? 0.72 / 0.52 : 1)
            #if DEBUG
            if ProcessInfo.processInfo.environment["RONDELLE_SIZE_TRACE"] != nil {
                fputs("testa «\(text.prefix(24))» y\(Int(rect.minY)) testa \(String(format: "%.2f", (core.top - ink.rect.minY) / band)) coda \(String(format: "%.2f", (ink.rect.maxY - core.bottom) / band)) banda \(String(format: "%.1f", band)) min \(small) alte \(tall) \(capitals ? "M" : figures ? "A" : "x") s\(String(format: "%.1f", size)) ocr \(String(format: "%.1f", rect.height))\n", stderr)
            }
            #endif
            // The letters' shape, for the family (F2): lines of letters measured on their own band.
            var shapes: [String: CGFloat] = [:]
            let unit = capitals ? core.bottom - ink.rect.minY : band
            if !fontsOff, !figures, baseline == core.bottom, text.filter(\.isLetter).count >= 6, unit * bitmap.k >= 8,
               let profile = bitmap.profile(of: ink, baseline: core.bottom, unit: unit) {
                shapes = ScannedFonts.distances(text, profile: profile, width: ink.rect.width / unit, capitals: capitals)
                #if DEBUG
                if ProcessInfo.processInfo.environment["RONDELLE_SIZE_TRACE"] != nil {
                    fputs("forma «\(text.prefix(24))» y\(Int(rect.minY)) \(ScannedFonts.families.map { "\($0) " + String(format: "%.2f", shapes[$0] ?? -1) }.joined(separator: " · "))\n", stderr)
                }
                #endif
            }
            return Found(text: text, ink: ink, size: size, baseline: baseline, stroke: stroke, slant: core.slant, box: rect.height, ocr: rect, shapes: shapes)
        }
        // A label's pill and the text after it, read by OCR as one line: two lines, the pill's and the page's.
        found = found.flatMap { f -> [Found] in
            guard let end = bitmap.pillEnd(of: f.ink, baseline: f.baseline, size: f.size) else { return [f] }
            let width = max(f.ink.rect.width, 1)
            let guess = Int((CGFloat(f.text.count) * (end - f.ink.rect.minX) / width).rounded())
            let spaces = f.text.indices.filter { f.text[$0] == " " }.map { f.text.distance(from: f.text.startIndex, to: $0) }
            guard let cut = spaces.min(by: { abs($0 - guess) < abs($1 - guess) }), abs(cut - guess) <= 4 else { return [f] }
            let at = f.text.index(f.text.startIndex, offsetBy: cut)
            let left = String(f.text[..<at]), right = String(f.text[f.text.index(after: at)...])
            let leftRect = CGRect(x: f.ink.rect.minX, y: f.ink.rect.minY, width: end - f.ink.rect.minX, height: f.ink.rect.height)
            let rightRect = CGRect(x: end + 1, y: f.ink.rect.minY, width: f.ink.rect.maxX - end - 1, height: f.ink.rect.height)
            guard !left.isEmpty, !right.isEmpty, let a = bitmap.ink(in: leftRect), let b = bitmap.ink(in: rightRect) else { return [f] }
            var l = f, r = f
            l.text = left; l.ink = a; l.ocr = leftRect
            r.text = right; r.ink = b; r.ocr = CGRect(x: b.rect.minX, y: f.ocr.minY, width: f.ocr.maxX - b.rect.minX, height: f.ocr.height)
            return [l, r]
        }
        #if DEBUG
        if ProcessInfo.processInfo.environment["RONDELLE_SIZE_TRACE"] != nil {
            for f in found { fputs("misura «\(f.text.prefix(24))» s\(String(format: "%.1f", f.size)) ocr h\(String(format: "%.1f", f.box)) ink h\(String(format: "%.1f", f.ink.rect.height)) y\(Int(f.ocr.minY)) tratto \(String(format: "%.3f", f.stroke))\n", stderr) }
        }
        #endif
        // Lines of one size measure a little differently with their letters: close sizes are one size.
        let sizes = found.map(\.size).sorted()
        let strokes = found.map(\.stroke).sorted()
        let usual = strokes.isEmpty ? 0 : strokes[strokes.count / 2]
        let snapped = modes(sizes)
        let segments = found.map { f -> PDFToWord.Segment in
            let size = ((snapped[f.size] ?? f.size) * 2).rounded() / 2
            let bold = found.count >= 3 && f.stroke > usual * 1.3
            var r = f.ink.rect
            // Light letters on a coloured pill: what stands out from the page is part of the pill, not the letters.
            // The line is then as wide as OCR saw it.
            if r.width < f.ocr.width * 0.7 { r = CGRect(x: f.ocr.minX, y: r.minY, width: f.ocr.width, height: r.height) }
            var text = f.text
            var marked = false
            // An icon read as the line's start («* », or just its edge): the line starts after it, the icon stays.
            if let start = bitmap.startAfterMark(of: f.ink, gap: size * 0.3, reach: size * 2.5), start - r.minX <= size * 2.3 {
                r = CGRect(x: start, y: r.minY, width: r.maxX - start, height: r.height)
                marked = true
                if let first = text.first, !first.isLetter, !first.isNumber, text.dropFirst().first == " " {
                    text = String(text.dropFirst()).trimmingCharacters(in: .whitespaces)
                }
            }
            // (Never one that can't be seen on what the letters sit on.)
            let color = bitmap.readable(bitmap.letterColor(in: r) ?? f.ink.color, in: r)
            #if DEBUG
            if ProcessInfo.processInfo.environment["RONDELLE_SIZE_TRACE"] != nil, let c = color.usingColorSpace(.sRGB) {
                fputs("colore «\(text.prefix(20))» \(Int(c.redComponent * 255)),\(Int(c.greenComponent * 255)),\(Int(c.blueComponent * 255)) r \(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))x\(Int(r.height))\n", stderr)
                let g = bitmap.box(r).map { bitmap.commonest($0) }
                fputs("fondo «\(text.prefix(20))» lettere \(Int(c.redComponent * 255)),\(Int(c.greenComponent * 255)),\(Int(c.blueComponent * 255)) fondo \(g.map { "\(Int($0.r)),\(Int($0.g)),\(Int($0.b))" } ?? "-") carta \(Int(bitmap.pagePaper.r)),\(Int(bitmap.pagePaper.g)),\(Int(bitmap.pagePaper.b)) \(bitmap.letterColor(in: r) == nil ? "da-inchiostro" : "da-lettere") y\(Int(r.minY))\n", stderr)
            }
            #endif
            let run = PDFToWord.Run(text: text, font: nil, family: "Helvetica Neue", size: size, bold: bold, italic: false, underline: false, color: color,
                                    stroke: f.stroke, slant: f.slant)
            let before = CGRect(x: r.minX - size * 2.2, y: f.baseline - size * 0.75, width: size * 1.6, height: size * 0.9)
            // Bottom at the baseline plus a descent, as a font's line would be (and covering all the letters' pixels).
            return PDFToWord.Segment(runs: [run], x: r.minX, right: r.maxX, top: f.baseline - size * 0.75,
                                     bottom: f.baseline + size * 0.22, marked: marked || bitmap.marked(before),
                                     edge: bitmap.boxEdge(of: f.ink, baseline: f.baseline, size: size).map { $0 - size * 0.4 },
                                     ink: r.union(CGRect(x: r.minX, y: f.baseline - size * 0.75, width: r.width, height: size * 0.97)))
        }
        // How wide the letters are on the page: with the text's own width at its size, the size is checked over
        // the whole document (see `unify`).
        return blocks(PDFToWord.rows(segments), width: size.width).map { block in
            var b = block
            b.inkWidth = b.inkRects.compactMap { bitmap.ink(in: $0)?.rect.width }.reduce(0, +)
            for f in found where f.shapes.count == ScannedFonts.families.count
                && b.lineRects.contains(where: { $0.insetBy(dx: -1, dy: -1).contains(CGPoint(x: f.ink.rect.midX, y: f.ink.rect.midY)) }) {
                let n = f.text.filter(\.isLetter).count
                for (family, d) in f.shapes { b.shapes[family, default: 0] += d * CGFloat(n) }
                b.shapeLetters += n
            }
            return b
        }
    }

    /// How wide a block's text is in one line at its size, in the font it is drawn with.
    static func textWidth(_ block: Block, size: CGFloat) -> CGFloat {
        let face = installedFont(for: block, size: size)
        return CTLineGetTypographicBounds(CTLineCreateWithAttributedString(NSAttributedString(string: block.text, attributes: [.font: face])), nil, nil, nil)
    }

    private static func rect(_ s: PDFToWord.Segment) -> CGRect { CGRect(x: s.x, y: s.top, width: s.right - s.x, height: s.bottom - s.top) }

    /// Lines into blocks: lines one under the other, same size, steady spacing, the first wrapped onto the next.
    /// Columns side by side are followed each on its own: a row of the page may hold a line of each.
    static func blocks(_ rows: [[PDFToWord.Segment]], width: CGFloat, bare: PageBitmap? = nil) -> [Block] {
        // A label followed on its row by a cell of figures: a table's row (see `apart`). Not a legend's item beside
        // a paragraph (figures with their colour's square before them).
        var rows = rows
        for r in rows.indices {
            for n in rows[r].indices {
                let s = rows[r][n]
                rows[r][n].tabled = rows[r].contains { o in
                    o.x > s.right + s.size * 0.5 && !o.sign && !o.text.contains(where: \.isLetter) && o.text.contains(where: \.isNumber)
                }
            }
        }
        let all = rows.flatMap { $0 }
        guard !all.isEmpty else { return [] }
        let bodyLeft = all.map(\.x).min() ?? 0
        let bodyRight = max(all.map(\.right).max() ?? width, width - bodyLeft)
        // The page's text size: the one most of its letters have. Lines well above it are headings.
        var letters: [CGFloat: Int] = [:]
        for s in all { letters[(s.size * 2).rounded() / 2, default: 0] += s.text.count }
        let body = letters.max { ($0.value, -$0.key) < ($1.value, -$1.key) }?.key ?? 10

        struct Open { var block: Block; var last: PDFToWord.Segment; var rights: [CGFloat]; var entry = false }
        var done: [Block] = []
        var open: [Open] = []

        func finish(_ item: Open) {
            var block = item.block
            // Justified: a wide block whose lines all end at the same place (a narrow column may do so by chance).
            if block.lines >= 3, block.rect.width > (bodyRight - bodyLeft) * 0.45,
               let low = item.rights.dropLast().min(), let high = item.rights.dropLast().max(), high - low < 1.5 {
                block.alignment = .justified
            }
            if block.alignment == .left || block.alignment == .justified {
                block.firstIndent = block.lineRects[0].minX - block.rect.minX
                block.headIndent = block.lines > 1 ? block.lineRects[1].minX - block.rect.minX : block.firstIndent
            }
            done.append(block)
        }

        func started(_ s: PDFToWord.Segment, limit: CGFloat, alone: Bool) -> Open {
            let main = mainRun(s.runs)
            var alignment = NSTextAlignment.left
            var r = rect(s)
            var lim = limit
            if alone {
                let middle = (s.x + s.right) / 2
                if abs(middle - width / 2) < 4, s.x - bodyLeft > 20 {
                    alignment = .center
                    let half = min(middle - bodyLeft, bodyRight - middle)
                    r = CGRect(x: middle - half, y: r.minY, width: 2 * half, height: r.height)
                    lim = r.maxX
                } else if bodyRight - s.right < 2, s.x - bodyLeft > (bodyRight - bodyLeft) * 0.3 {
                    alignment = .right
                    r = CGRect(x: bodyLeft, y: r.minY, width: s.right - bodyLeft, height: r.height)
                    lim = r.maxX
                }
            }
            var text = s.text
            var pieces = s.pieces
            // «☐Objectif»: a box glued to its word translates as one strange word.
            if startsABox(text), let first = text.firstIndex(where: { !$0.isWhitespace }), text.index(after: first) < text.endIndex,
               text[text.index(after: first)].isLetter {
                let at = text.distance(from: text.startIndex, to: first) + 1
                text.insert(" ", at: text.index(after: first))
                for k in pieces.indices { pieces[k].range = (pieces[k].range.lowerBound + (pieces[k].range.lowerBound >= at ? 1 : 0))..<(pieces[k].range.upperBound + (pieces[k].range.upperBound >= at ? 1 : 0)) }
            }
            // The line's baseline is above its bottom by the deepest descent among its fonts.
            let descent = s.flat ? main.size * 0.23 : s.runs.compactMap { $0.font.map { -$0.descender } }.max() ?? main.size * 0.22
            if let edge = s.edge { lim = min(lim, max(edge, s.right)) }
            let boxed = s.edge != nil && s.runs.first?.font == nil || s.cell
            let column = all.filter { (off(.pictures) || !blank($0.text)) && abs($0.x - s.x) < 3 && $0.top > s.top - s.size * 30 && $0.top < s.top + s.size * 30 }.map(\.right).max() ?? s.right
            var block = Block(text: text, rect: r, limit: lim, size: main.size, leading: max(s.bottom - s.top, main.size * 1.15), lines: 1,
                              alignment: alignment, font: main.font, family: main.family, bold: main.bold, italic: main.italic,
                              color: drawnColor(s.runs), lineRects: [rect(s)], column: min(lim, column), descent: descent,
                              stroke: main.stroke, slant: main.slant, opened: s.marked, inkRects: [s.ink ?? rect(s)], boxed: boxed)
            #if DEBUG
            block.joinedApart = s.uncut.map { "riga " + $0 }
            block.letterColor = mostColor(s.runs.filter { $0.family == main.family && $0.bold == main.bold && $0.italic == main.italic && abs($0.size - main.size) < 0.3 })?.key ?? colorKey(main.color)
            #endif
            block.look = colorKey(main.color)
            block.flat = s.flat
            block.pieces = pieces
            #if DEBUG
            block.mixed = Set(s.looks.filter { $0.letters > 1 }.map { "\($0.bold)\($0.slanted)" }).count > 1
            #endif
            return Open(block: block, last: s, rights: [s.right])
        }

        // A contents entry: a line followed on its row by a page number set apart, or ending in leader dots. The next
        // line is another entry, however close.
        func ends(_ s: PDFToWord.Segment, in row: [PDFToWord.Segment]) -> Bool {
            let t = s.text.trimmingCharacters(in: .whitespaces)
            if t.hasSuffix(". . .") || t.hasSuffix("...") || t.hasSuffix("…") { return true }
            // «… . . . . 27», «… by occupation. 25»: the page number in the line's own text.
            if t.range(of: #"(\.\s*){3,}\d{1,4}$"#, options: .regularExpression) != nil
                || t.range(of: #"[a-z]\.\s+\d{1,4}$"#, options: .regularExpression) != nil { return true }
            return row.contains { o in
                let figure = o.text.trimmingCharacters(in: .whitespaces)
                return o.x > s.right + s.size * 0.5 && !figure.isEmpty && figure.count <= 4 && figure.allSatisfy(\.isNumber)
            }
        }

        // The lines of one size, how far apart they usually are in a column.
        var distances: [Int: [Int: Int]] = [:]
        // (Thousands of pieces are a drawing.)
        for s in all where all.count <= 3_000 && !blank(s.text) {
            let next = all.filter { $0.top > s.top + s.size * 0.5 && $0.top < s.top + s.size * 3 && abs($0.x - s.x) < 3 && abs($0.size - s.size) < 0.6 && !blank($0.text) }.map(\.top).min()
            if let next { distances[Int((s.size * 2).rounded()), default: [:]][Int(((next - s.top) / s.size * 10).rounded()), default: 0] += 1 }
        }
        let usually = distances.mapValues { CGFloat($0.max { ($0.value, -$0.key) < ($1.value, -$1.key) }?.key ?? 0) / 10 }
        // Lines of two cells of a table (a rule across both, or two grounds), or two items of one cell (lines farther
        // apart than the page's).
        func parted(_ item: Open, _ s: PDFToWord.Segment) -> Bool {
            let last = item.last
            let usual = usually[Int((s.size * 2).rounded())] ?? 0
            if usual > 0, usual < 1.6, s.top - last.top > s.size * 1.9, !startsLowercase(s.text), item.block.lines == 1 || item.block.leading < s.size * 1.6 { return true }
            return bare.map { ruled(rect(last), rect(s), size: s.size, on: $0) } ?? false
        }

        for row in rows {
            var joined = Set<Int>()
            for (n, s) in row.enumerated() {
                #if DEBUG
                if ProcessInfo.processInfo.environment["RONDELLE_JOIN_TRACE"] != nil {
                    fputs("riga y\(Int(s.top))-\(Int(s.bottom)) x\(Int(s.x))-\(Int(s.right)) «\(s.text.prefix(16))» aperti: \(open.map { "\($0.block.text.prefix(10))|b\(Int($0.last.bottom))|e\($0.entry)" })\n", stderr)
                }
                #endif
                // The open block right above this line, in the same column.
                if let k = open.indices.first(where: { k in
                    // Lines a font draws tall (long ascenders and descenders) overlap the line below a little.
                    !joined.contains(k) && !open[k].entry && open[k].last.bottom <= s.top + s.size * 0.5
                        && min(max(open[k].block.rect.maxX, open[k].last.right), s.right) - max(open[k].block.rect.minX, s.x) > 0
                        && joins(open[k].last, s, block: open[k].block, body: body) && (off(.rows) || !parted(open[k], s))
                }) {
                    var item = open[k]
                    var block = item.block
                    let distance = s.top - item.last.top
                    #if DEBUG
                    if LayoutCheck.on {
                        let read = mainRun(s.runs).font == nil && block.font == nil
                        block.joinedApart += apart(item.last, s, read: read).map { "\($0) «\(item.last.text.prefix(25))» + «\(s.text.prefix(25))»" }
                        block.joinedApart += s.uncut.map { "riga " + $0 }
                        if blank(s.text) || blank(item.last.text) { block.joinedApart.append("figura «\(item.last.text.prefix(25))» + «\(s.text.prefix(25))»") }
                        if parted(open[k], s) { block.joinedApart.append("celle «\(item.last.text.prefix(25))» + «\(s.text.prefix(25))»") }
                        if distance > s.size * 2.2 { block.joinedApart.append("largo \(String(format: "%.2f", distance / s.size)) «\(item.last.text.prefix(25))» + «\(s.text.prefix(25))»") }
                    }
                    #endif
                    block.leading = block.lines == 1 ? distance : (block.leading * CGFloat(block.lines - 1) + distance) / CGFloat(block.lines)
                    let previous = block.text
                    // (An address cut at the line's end goes on without a space, C1.)
                    block.text = previous + (previous.hasSuffix(" ") || previous.hasSuffix("-") || PDFLinks.goesOn(previous, s.text) ? "" : " ") + s.text
                    let offset = block.text.count - s.text.count
                    if let n = block.pieces.indices.last { block.pieces[n].range = block.pieces[n].range.lowerBound..<offset }
                    #if DEBUG
                    block.mixed = block.mixed || Set((item.last.looks + s.looks).filter { $0.letters > 1 }.map { "\($0.bold)\($0.slanted)" }).count > 1
                    #endif
                    block.pieces = block.pieces.isEmpty || s.pieces.isEmpty ? []
                        : block.pieces + s.pieces.map { var p = $0; p.range = p.range.lowerBound + offset..<p.range.upperBound + offset; return p }
                    block.lines += 1
                    // Lines read from pixels: the block takes the larger size (a line measured short is the error).
                    if block.font == nil, mainRun(s.runs).font == nil { block.size = max(block.size, mainRun(s.runs).size) }
                    block.lineRects.append(rect(s))
                    block.inkRects.append(s.ink ?? rect(s))
                    let left = min(block.rect.minX, s.x)
                    block.rect = CGRect(x: left, y: block.rect.minY, width: max(block.rect.maxX, s.right) - left, height: s.bottom - block.rect.minY)
                    if block.alignment != .center { block.alignment = .left }
                    block.limit = block.rect.maxX
                    item.block = block
                    item.last = s
                    item.rights.append(s.right)
                    item.entry = ends(s, in: row)
                    open[k] = item
                    joined.insert(k)
                    continue
                }
                let next = n + 1 < row.count ? row[n + 1].x - s.size * 0.6 : bodyRight
                var item = started(s, limit: max(next, s.right), alone: row.count == 1)
                // One paragraph but for its look: both stay in the column it would have had.
                if !looksApartOff, let k = open.indices.first(where: { k in
                    !joined.contains(k) && !open[k].entry && open[k].last.bottom <= s.top + s.size * 0.5
                        && min(max(open[k].block.rect.maxX, open[k].last.right), s.right) - max(open[k].block.rect.minX, s.x) > 0
                        && joins(open[k].last, s, block: open[k].block, body: body, looks: false) && (off(.rows) || !parted(open[k], s))
                }) {
                    open[k].block.own = true
                    open[k].block.limit = max(open[k].block.rect.maxX, min(open[k].block.limit, open[k].block.column))
                    item.block.own = true
                    item.block.limit = max(item.block.rect.maxX, min(item.block.limit, item.block.column))
                }
                // A table's cells, told apart only by its drawing: they stop at what is drawn beside them.
                if !off(.rows), let k = open.indices.first(where: { k in
                    !joined.contains(k) && open[k].last.bottom <= s.top + s.size * 0.5 && min(open[k].block.rect.maxX, s.right) - max(open[k].block.rect.minX, s.x) > 0
                        && joins(open[k].last, s, block: open[k].block, body: body) && parted(open[k], s)
                }) {
                    open[k].block.celled = true
                    item.block.celled = true
                }
                item.entry = ends(s, in: row)
                open.append(item)
                joined.insert(open.count - 1)
            }
            // A block ends when something else lies below it in its column, or when the page has moved well past it.
            let lowest = row.map(\.bottom).max() ?? 0
            var still: [Open] = []
            for (k, item) in open.enumerated() {
                let span = (item.block.rect.minX, max(item.block.rect.maxX, item.last.right))
                let covered = !joined.contains(k) && row.contains { min(span.1, $0.right) - max(span.0, $0.x) > 0 }
                if covered || lowest - item.last.bottom > item.block.size * 3 { finish(item) } else { still.append(item) }
            }
            open = still
        }
        open.forEach(finish)
        return done
    }

    /// Whether the page draws a rule, or the edge of a coloured cell, between two lines: from before the text's start on,
    /// and all along it (an underline starts and ends with its text).
    static func ruled(_ a: CGRect, _ z: CGRect, size: CGFloat, on bare: PageBitmap) -> Bool {
        let left = min(a.minX, z.minX), right = max(a.maxX, z.maxX)
        guard let box = bare.box(CGRect(x: left - 2.5, y: a.midY, width: right - left + 2.5, height: max(1, z.midY - a.midY))), box.x1 - box.x0 > 8, box.y1 - box.y0 > 3 else { return false }
        let step = max(1, (box.x1 - box.x0) / 80)
        let columns = Array(stride(from: box.x0, through: box.x1, by: step))
        for y in (box.y0 + 1)..<box.y1 {
            var edges = 0, missed = 0
            for x in columns {
                if PageBitmap.distance(bare.get(x, y - 1), bare.get(x, y + 1)) > 7 { edges += 1 } else { missed += 1 }
                if missed * 20 > columns.count { break }
            }
            if edges * 20 >= columns.count * 19 { return true }
        }
        return false
    }

    private static func joins(_ last: PDFToWord.Segment, _ line: PDFToWord.Segment, block: Block, body: CGFloat, looks: Bool = !looksApartOff) -> Bool {
        // A picture's place in the page's text (a formula's) isn't a line of the text before it.
        // Nor does the line before it go on under it, nor a long one after another: their text would be written over it.
        if !off(.pictures), blank(line.text) || blank(last.text) || last.pictured || inset(last.text) || inset(line.text)
            || line.pictured && line.right - line.x > block.rect.width * 0.4 { return false }
        let distance = line.top - last.top
        let main = mainRun(line.runs)
        let size = main.size
        let read = main.font == nil && block.font == nil
        if !rowsApartOff, apart(last, line, read: read).contains(where: { $0 != "stile" || looks }) { return false }
        // A label above its text (another colour, another weight) is its own block, however close.
        let sameLook = main.bold == block.bold && colorKey(main.color) == block.look
        // Sizes read from pixels vary a little from line to line.
        let tolerance = read ? max(0.6, max(size, block.size) * 0.25) : 0.6
        #if DEBUG
        if ProcessInfo.processInfo.environment["RONDELLE_JOIN_TRACE"] != nil {
            fputs("prova «\(line.text.prefix(20))» d\(Int(distance)) s\(size)/\(block.size) marked \(line.marked)\n", stderr)
        }
        #endif
        guard abs(size - block.size) < tolerance, (sameLook && !read) || distance < size * 1.75,
              distance > size * 0.9, distance < size * 2.6,
              block.lines == 1 || abs(distance - block.leading) < (read ? size * 0.5 : 1.5),
              !line.marked, !PDFToWord.startsAList(line.text), !startsABox(line.text), !startsAScore(line.text) else { return false }
        let centered = block.alignment == .center && abs((line.x + line.right) / 2 - block.rect.midX) < 4
        let first = block.lineRects[0].minX
        // Lines read from pixels start a few points apart even when aligned, and slides' right edges are ragged.
        let near: CGFloat = read ? 8 : 3
        let flush = block.lines == 1 ? abs(line.x - first) < near : abs(line.x - block.lineRects[1].minX) < near
        // A paragraph's first line set in: a full line (not a short one centred in its column: «James Riley»).
        let indented = block.lines == 1 && first - line.x > 3 && first - line.x < 40 && last.right - last.x > size * 12
        // A list item's next lines start under its text, not under its bullet.
        let hanging = block.lines == 1 && line.x - first > 3 && line.x - first < 40
            && (PDFToWord.startsAList(block.text) || startsABox(block.text) || startsAMark(block.text) || block.opened)
        guard centered || flush || indented || hanging else { return false }
        // A heading set on several lines («Performance or Principle: / Resistance to Artificial / Intelligence…»): its
        // lines are broken by hand, not at the margin. Close lines of one large size, one under the other, are one title.
        if !read, size >= body * 1.3, flush || centered, distance < size * 1.5, sameLook { return true }
        // Centred lines of text size go on only mid-sentence: an author's name over its lab («James Riley / blackbox
        // Lab») or a lab over its school are lines of their own.
        if centered {
            let end = last.text.trimmingCharacters(in: .whitespaces)
            let lastWord = end.split(separator: " ").last.map(String.init) ?? ""
            return end.hasSuffix(",") || end.hasSuffix("-") || (lastWord.first?.isLowercase == true && startsLowercase(line.text))
        }
        // Lines that start alike («Guadagni 2.000€… / Guadagni 3.000€…», «Debiti a breve… / Debiti a lungo…») are
        // items of a list, however they end.
        let opening = { (t: String) in t.split(separator: " ").first.map(String.init) ?? "" }
        if let first = opening(last.text).first, first.isUppercase, opening(last.text).count > 2, opening(last.text) == opening(line.text) { return false }
        // Wrapped: the next line's first word wouldn't have fitted at the end of this one. A line ending a sentence at
        // the margin goes on (a justified paragraph); a short line doesn't, whatever follows it (an address).
        let text = line.text
        let word = text.prefix { !$0.isWhitespace }
        guard !word.isEmpty else { return false }
        let wordWidth = (line.right - line.x) * CGFloat(word.count + 1) / CGFloat(max(text.count, 1))
        let longer = line.right > last.right + 1 && last.right - last.x > size * 12
        let edge = block.lines > 1 ? max(block.rect.maxX, line.right) : longer ? line.right : max(block.column, line.right)
        #if DEBUG
        if ProcessInfo.processInfo.environment["RONDELLE_JOIN_TRACE"] != nil {
            fputs("unisci? \(Int(last.right))+\(Int(wordWidth)) vs \(Int(edge)) «\(line.text.prefix(20))»\n", stderr)
        }
        #endif
        // Ragged lines stop a little before the column's end now and then: a short word may not have been moved up.
        return last.right + wordWidth >= edge - (read ? size * 4 : max(2, size * 1.2))
    }

    /// Why two lines one under the other are items of their own, however close (S3): the line has a sign drawn
    /// before it (a legend's square); both lines are labels of a table's rows, each followed by its figures; a cell
    /// cut from its row and figures alone; or each is all in one colour and the colours differ (a legend's lines in
    /// its series' colours). Colours and looks (C2) are told apart
    /// only on the PDF's own text: read from pixels they vary.
    static func apart(_ last: PDFToWord.Segment, _ line: PDFToWord.Segment, read: Bool) -> [String] {
        var why: [String] = []
        if line.sign { why.append("segno") }
        // (A sentence going on, in lower case, is one item: a paragraph beside a figure's figures, a sentence
        // changing colour.)
        let goesOn = startsLowercase(line.text)
        if last.tabled, line.tabled, !goesOn { why.append("celle") }
        // A table's cell cut from its row over or under a line of figures alone (a column's heading and its first
        // figure).
        if last.cell || line.cell, last.text.contains(where: \.isLetter) != line.text.contains(where: \.isLetter) { why.append("cifre") }
        let keys = { (s: PDFToWord.Segment) in Set(s.runs.filter { $0.text.contains { !$0.isWhitespace } }.map { colorKey($0.color) }) }
        if !read, !goesOn, case let a = keys(last), case let b = keys(line), a.count == 1, b.count == 1, a != b { why.append("colore") }
        if !read, !goesOn, looksApart(last, line) { why.append("stile") }
        return why
    }

    /// The line is all in one size and style of its own: nothing in the line above has that size, and the words that
    /// line ends with have another slant or weight. A CV's dates and place over the italic line of a thesis or of a
    /// company: reaching the margin doesn't make the first one go on. Both are needed: one paragraph may change
    /// slant, and two lines of one paragraph may be drawn a little apart. Raised figures and lone marks don't count.
    private static func looksApart(_ last: PDFToWord.Segment, _ line: PDFToWord.Segment) -> Bool {
        let over = last.looks.filter { $0.count > 2 }, under = line.looks.filter { $0.count > 2 }
        guard let end = over.last, let start = under.first, end.bold != start.bold || end.slanted != start.slanted else { return false }
        return under.allSatisfy { $0.bold == start.bold && $0.slanted == start.slanted && abs($0.size - start.size) < 0.15 }
            && over.allSatisfy { abs($0.size - start.size) >= 0.3 }
    }

    /// A formula editor's line has the box of its mathematics font, several times its letters' height: text with words
    /// in it is put where its letters are drawn, so that the lines are read in their order and go on into each other.
    /// Not formulas alone, rows that come as one line, or a line with a picture in it.
    private static func flatten(_ segments: inout [PDFToWord.Segment], shown: [PDFToWord.Replay.Shown]) {
        guard shown.count <= 20_000 else { return }
        var budget = 400
        for k in segments.indices where budget > 0 {
            let s = segments[k]
            guard s.bottom - s.top > s.size * 1.9, s.bottom - s.top < s.size * 12, !blank(s.text), !s.text.contains("\u{FFFC}"),
                  s.text.contains(where: \.isLetter) && !formula(s.text) || s.text.trimmingCharacters(in: .whitespaces).count == 1 && s.text.contains(where: \.isPunctuation) else { continue }
            budget -= 1
            // (A full stop in that font may be drawn with what is before it.)
            let mark = !s.text.contains(where: \.isLetter)
            let area = rect(s).insetBy(dx: mark ? -s.size * 12 : -2, dy: 0)
            // (The line's own pieces are near its middle: those of the lines over and under it are in its box too.)
            let pieces = shown.filter { area.contains($0.point) && abs($0.angle) < 1 && abs($0.point.y - area.midY - s.size * 0.35) < s.size * 0.6 }
            guard pieces.contains(where: { $0.font.range(of: "Math", options: .caseInsensitive) != nil }),
                  !shown.contains(where: { area.insetBy(dx: 0, dy: s.size * 1.5).contains($0.point) && abs($0.angle) > 5 }) else { continue }
            let font = mainRun(s.runs).font ?? NSFont.systemFont(ofSize: s.size)
            guard mark || NSAttributedString(string: s.text, attributes: [.font: font]).size().width <= (s.right - s.x) * 1.1 else { continue }
            var letters: [Int: Int] = [:]
            for p in pieces { letters[Int((p.point.y * 2).rounded()), default: 0] += max(1, p.letters) }
            guard let most = letters.max(by: { ($0.value, $0.key) < ($1.value, $1.key) }) else { continue }
            let base = CGFloat(most.key) / 2
            segments[k].flat = true
            segments[k].bottom = base + s.size * 0.23
            segments[k].top = segments[k].bottom - s.size * 1.2
        }
    }

    /// The sizes and styles each line is drawn in, in the order it is read: from the page itself, since for a font that
    /// isn't on this Mac PDFKit gives another one, neither bold nor italic.
    private static func readLooks(_ shown: [PDFToWord.Replay.Shown], into segments: inout [PDFToWord.Segment]) {
        var rows: [Int: [Int]] = [:]
        for (n, s) in shown.enumerated() where abs(s.angle) < 1 && abs(s.point.x) < 100_000 && abs(s.point.y) < 100_000 {
            rows[Int(s.point.y.rounded(.down)), default: []].append(n)
        }
        // (A row of thousands of pieces is no line of text.)
        rows = rows.filter { $0.value.count <= 1000 }
        var styles: [String: (bold: Bool, slanted: Bool)] = [:]
        for k in segments.indices {
            let s = segments[k]
            guard s.top > -100_000, s.bottom < 100_000, s.bottom > s.top, s.bottom - s.top < 300 else { continue }
            let inside = (Int(s.top.rounded(.down))...Int(s.bottom.rounded(.down))).flatMap { rows[$0] ?? [] }.filter {
                let p = shown[$0].point
                return p.y > s.top && p.y < s.bottom && p.x > s.x - 2 && p.x < s.right
            }
            // (Pieces written one after the other are noted where their line starts: in the order they are drawn.)
            segments[k].looks = inside.sorted { (shown[$0].point.x, $0) < (shown[$1].point.x, $1) }.map { n in
                let piece = shown[n]
                let style = styles[piece.font] ?? {
                    let name = piece.font.lowercased()
                    return (["bold", "black", "heavy", "demi"].contains { name.contains($0) }, name.contains("italic") || name.contains("oblique"))
                }()
                styles[piece.font] = style
                return PDFToWord.Look(size: piece.size, bold: style.bold, slanted: style.slanted, count: piece.count, font: piece.font, x: piece.point.x, letters: piece.letters)
            }
        }
    }

    /// Which characters of each line the page draws in which font and colour (C2): the piece drawn last at their left,
    /// by the place of each letter. Only where a line has more than one, and up to some thousand letters a page.
    private static func readPieces(of page: PDFPage, into segments: inout [PDFToWord.Segment]) {
        guard let string = page.string as NSString? else { return }
        let transform = page.transform(for: .cropBox)
        let left = page.bounds(for: .cropBox).applying(transform).minX
        var budget = 6_000
        for k in segments.indices {
            let s = segments[k]
            let drawn = s.looks.filter { $0.size > 0 && !$0.font.isEmpty }
            guard !drawn.isEmpty, drawn.count <= 400, s.bottom - s.top <= s.size * 2.2 else { continue }
            var colors: [NSColor?] = []
            for run in s.runs { colors += Array(repeating: run.color, count: run.text.count) }
            let text = Array(s.text)
            guard !text.isEmpty, colors.count == text.count else { continue }
            var owner = [Int](repeating: 0, count: text.count)
            if Set(drawn.map { "\($0.font) \(($0.size * 4).rounded())" }).count > 1 {
                guard let span = s.span, span.upperBound <= string.length, text.count <= budget else { continue }
                budget -= text.count
                var at = span.location, good = true
                for (n, c) in text.enumerated() {
                    // (A line's end inside it isn't in its text.)
                    while at < span.upperBound, string.character(at: at) == 10 || string.character(at: at) == 13 { at += 1 }
                    let length = String(c).utf16.count
                    guard at + length <= span.upperBound, string.substring(with: NSRange(location: at, length: length)) == String(c),
                          let box = page.selection(for: NSRange(location: at, length: length))?.bounds(for: page).applying(transform) else { good = false; break }
                    at += length
                    owner[n] = c.isWhitespace && n > 0 ? owner[n - 1] : max(0, (drawn.firstIndex { $0.x > box.midX - left } ?? drawn.count) - 1)
                }
                // Pieces written one after the other, all noted where the first starts: by how many letters each has, when
                // they add up.
                var first = 0
                while good, first < drawn.count {
                    let last = drawn.lastIndex { abs($0.x - drawn[first].x) < 0.01 } ?? first
                    defer { first = last + 1 }
                    guard last > first, Set(drawn[first...last].map(\.font)).count > 1 else { continue }
                    let mine = owner.indices.filter { (first...last).contains(owner[$0]) }
                    let full = mine.filter { !text[$0].isWhitespace }
                    let total = drawn[first...last].reduce(0) { $0 + $1.letters }
                    guard let list = total == mine.count ? mine : total == full.count ? full : total == mine.count + 1 ? mine : nil else { good = false; break }
                    var at = 0
                    for n in first...last { for k in list[min(at, list.count)..<min(at + drawn[n].letters, list.count)] { owner[k] = n }; at += drawn[n].letters }
                    for n in mine where text[n].isWhitespace && n > 0 && !list.contains(n) { owner[n] = owner[n - 1] }
                }
                guard good else { continue }
            }
            var pieces: [PDFToWord.Piece] = []
            for n in text.indices {
                let look = drawn[owner[n]]
                if let last = pieces.last, last.font == look.font, abs(last.size - look.size) < 0.1, text[n].isWhitespace || colorKey(last.color) == colorKey(colors[n]) {
                    pieces[pieces.count - 1].range = last.range.lowerBound..<n + 1
                } else { pieces.append(PDFToWord.Piece(range: n..<n + 1, font: look.font, size: look.size, color: colors[n])) }
            }
            segments[k].pieces = pieces
        }
    }

    /// A colour in steps coarse enough that one colour read twice from pixels is the same.
    static func colorKey(_ color: NSColor?) -> Int {
        guard let c = color?.usingColorSpace(.sRGB) else { return 0 }
        return Int(c.redComponent * 7.99) << 6 | Int(c.greenComponent * 7.99) << 3 | Int(c.blueComponent * 7.99)
    }

    /// «0-2:», «6+:», «2024:»: figures and a colon opening a line.
    private static func startsAScore(_ text: String) -> Bool {
        let head = text.trimmingCharacters(in: .whitespaces).prefix { !$0.isWhitespace }
        return head.count >= 2 && head.hasSuffix(":") && head.dropLast().allSatisfy { $0.isNumber || "+-–/.".contains($0) } && head.first?.isNumber == true
    }

    /// «/ », «→ », «> »: a sign and a space opening an item.
    private static func startsAMark(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespaces)
        guard let first = t.first, !first.isLetter, !first.isNumber, t.dropFirst().first == " " else { return false }
        return true
    }

    private static func startsABox(_ text: String) -> Bool {
        guard let first = text.trimmingCharacters(in: .whitespaces).first else { return false }
        return "☐☑☒□■▢✓✔".contains(first)
    }

    // MARK: Sentences across blocks

    /// Blocks whose sentence goes on in another block, by index in `pages.flatMap(\.blocks)`: a block ending without a
    /// full stop, and the block that reads next and starts in lower case with text of the same look (below it in its
    /// column, at the top of the next column, at the top of the next page). Translated apart, each half is a wrong
    /// sentence; translated together, the translation is shared out again (`share`).
    static func continuations(_ pages: [PageText]) -> [Int: Int] {
        var first: [Int] = []
        var n = 0
        for page in pages { first.append(n); n += page.blocks.count }
        var next: [Int: Int] = [:]
        var taken = Set<Int>()
        for (p, page) in pages.enumerated() {
            // A block kept as written takes its place as before: the label after a figure's value goes on from it (it
            // is translated alone, see `TranslateOps`), and isn't handed to the sentence before.
            // A contents entry ends with its page number: the next entry is not its sentence going on (A1).
            for (i, a) in page.blocks.enumerated() where (!a.keep || a.asWritten) && a.leader == nil {
                let tail = a.text.trimmingCharacters(in: .whitespaces)
                guard let last = tail.last, last.isLetter || last.isNumber || ",-".contains(last) else { continue }
                var best: (index: Int, score: CGFloat)?
                for q in p...min(p + 1, pages.count - 1) {
                    // A line opening with a sign starts an item (A2).
                    for (j, b) in pages[q].blocks.enumerated() where (!b.keep || b.asWritten) && b.sign == nil && !(q == p && j == i) && !taken.contains(first[q] + j) {
                        // (Weight read from pixels is unsure: on a picture it doesn't part two halves of a sentence.)
                        // A short label over a much wider paragraph («Cosa significa» on its pill) is not its start.
                        guard !(a.lines == 1 && a.text.split(separator: " ").count <= 3 && b.rect.width > a.rect.width * 2) else { continue }
                        // A contents entry's line right under the start of its entry goes on from it, though the PDF
                        // may give the two lines different sizes (A1).
                        let entry = b.leader != nil && q == p && b.rect.minY >= a.rect.maxY - 2 && b.rect.minY - a.rect.maxY < max(a.size, b.size)
                            && b.rect.minX >= a.rect.minX - 2
                        // (Weight as the page's text gives it: a font's name read for the block's majority of
                        // letters isn't the weight of its first or last words.)
                        guard startsLowercase(b.text), (b.textBold ?? b.bold) == (a.textBold ?? a.bold) || a.font == nil, b.look == a.look,
                              entry || abs(b.size - a.size) < max(0.6, a.size * (a.font == nil ? 0.2 : 0.05)) else { continue }
                        var score: CGFloat
                        if q > p {
                            score = 20_000 + b.rect.minY + b.rect.minX * 0.1
                        } else if b.rect.minY >= a.rect.maxY - 2, min(a.rect.maxX, b.rect.maxX) - max(a.rect.minX, b.rect.minX) > 0 {
                            guard b.rect.minY - a.rect.maxY < page.size.height * 0.4 else { continue }
                            score = b.rect.minY - a.rect.maxY
                        } else if b.rect.minX > a.rect.minX + a.rect.width * 0.5, b.rect.minY < a.rect.maxY {
                            score = 10_000 + b.rect.minY + (b.rect.minX - a.rect.maxX) * 0.1
                        } else { continue }
                        if best == nil || score < best!.score { best = (first[q] + j, score) }
                    }
                }
                if let best { next[first[p] + i] = best.index; taken.insert(best.index) }
            }
        }
        return next
    }

    /// A first letter in lower case, after any quotes or brackets: the middle of a sentence.
    static func startsLowercase(_ text: String) -> Bool {
        guard let c = text.first(where: { !$0.isWhitespace && !"«\"“‘'(".contains($0) }) else { return false }
        return c.isLetter && c.isLowercase
    }

    /// A translation shared out between the blocks its source came from, in proportion to their lengths, cut between
    /// words (after a comma or a full stop when one is near).
    static func share(_ text: String, lengths: [Int]) -> [String] {
        guard lengths.count > 1 else { return [text] }
        let chars = Array(text)
        let total = max(lengths.reduce(0, +), 1)
        var parts: [String] = []
        var start = 0
        var sum = 0
        for k in 0..<(lengths.count - 1) {
            sum += lengths[k]
            let target = chars.count * sum / total
            // Each part about as long as its source: a line keeps about a line.
            let slack = max(3, min(chars.count / 25, chars.count * min(lengths[k], lengths[k + 1]) / total / 6))
            // Spaces after which a cut is allowed, nearest to the target first; a comma or a full stop before it wins.
            var cut: Int?
            var bestCost = Int.max
            let low = max(start + 1, target - slack * 3), high = min(chars.count, target + slack * 3)
            for s in low..<max(low, high) where chars[s] == " " {
                var cost = abs(s - target)
                if s > 0, ",.;:".contains(chars[s - 1]) { cost -= slack }
                if cost < bestCost { bestCost = cost; cut = s }
            }
            guard let at = cut else { parts.append(""); continue }
            parts.append(String(chars[start..<at]).trimmingCharacters(in: .whitespaces))
            start = at + 1
        }
        parts.append(String(chars[min(start, chars.count)...]).trimmingCharacters(in: .whitespaces))
        return parts
    }

    private static func mainRun(_ runs: [PDFToWord.Run]) -> PDFToWord.Run {
        var lengths: [Int: Int] = [:]
        for (i, run) in runs.enumerated() {
            let key = runs.firstIndex { $0.family == run.family && $0.bold == run.bold && $0.italic == run.italic && abs($0.size - run.size) < 0.3 } ?? i
            lengths[key, default: 0] += run.text.count
        }
        let best = lengths.max { ($0.value, -$0.key) < ($1.value, -$1.key) }?.key ?? 0
        return runs[best]
    }

    /// The colour a line is drawn in (A3): the one most words of its main pieces (`mainRun`'s font) have, not a grey
    /// bullet's before them. Words in another weight or font (names in bold and blue) don't count.
    private static func drawnColor(_ runs: [PDFToWord.Run]) -> NSColor? {
        let main = mainRun(runs)
        let same = runs.filter { $0.family == main.family && $0.bold == main.bold && $0.italic == main.italic && abs($0.size - main.size) < 0.3 }
        guard !entriesOff, let most = mostColor(same) else { return main.color }
        return most.color
    }

    /// The colour most of a line's words are in (nil when the PDF gives none: black). Words, not letters: a few long
    /// names picked out in colour don't make the sentence theirs.
    private static func mostColor(_ runs: [PDFToWord.Run]) -> (key: Int, color: NSColor?)? {
        var counts: [Int: (count: Int, color: NSColor?)] = [:]
        for r in runs {
            let n = r.text.split(whereSeparator: \.isWhitespace).filter { $0.contains { $0.isLetter || $0.isNumber } }.count
            if n > 0 { counts[colorKey(r.color), default: (0, r.color)].count += n }
        }
        return counts.max { ($0.value.count, -$0.key) < ($1.value.count, -$1.key) }.map { ($0.key, $0.value.color) }
    }

    /// The angles a block's text is written at (degrees, 0 for a level line), with how many of the page's pieces
    /// starting in its lines have each.
    static func angles(of block: Block, shown: [PDFToWord.Replay.Shown]) -> [Int: Int] {
        var votes: [Int: Int] = [:]
        for s in shown where block.lineRects.contains(where: { $0.insetBy(dx: -2, dy: -2).contains(s.point) }) {
            votes[Int(s.angle.rounded()), default: 0] += 1
        }
        return votes
    }

    /// How many of the page's pieces starting in a block's lines are in a mathematics font (a formula editor's:
    /// Cambria Math, STIX Math, TeX's symbol fonts).
    static func mathematics(of block: Block, shown: [PDFToWord.Replay.Shown]) -> Int {
        shown.filter { s in
            guard block.lineRects.contains(where: { $0.insetBy(dx: -2, dy: -2).contains(s.point) }) else { return false }
            let name = EmbeddedFonts.cleanName(s.font).lowercased()
            return name.contains("math") || ["cmmi", "cmsy", "cmex", "msam", "msbm"].contains { name.hasPrefix($0) }
        }.count
    }

    /// Where a line's letters are, without the room a font's line leaves above and below them (a mathematics
    /// font's line is several times its letters' height): from the baseline, by the size. A turned line's letters
    /// are anywhere in its box.
    static func letters(_ line: CGRect, of block: Block, above: CGFloat = 0.95, below: CGFloat = 0.3) -> CGRect {
        guard !block.turned else { return line }
        let band = CGRect(x: line.minX, y: baseline(of: line, in: block) - block.size * above, width: line.width,
                          height: block.size * (above + below)).intersection(line)
        return band.isNull || band.height < 1 ? line : band
    }

    /// A line's baseline: above its bottom by its fonts' descent. A line much taller than its text (one mixing
    /// sizes, a large box before the text, a mathematics font's line) has its text in the middle.
    static func baseline(of line: CGRect, in block: Block) -> CGFloat {
        guard line.height > block.size * 1.35 else { return line.maxY - block.descent }
        let f = font(for: block, size: block.size)
        return line.midY + (f.ascender + f.descender) / 2
    }

    /// Mathematics without words: its letters are mostly mathematics letters (𝑃, 𝒀) and no run of three ordinary
    /// letters makes a word.
    static func formula(_ text: String) -> Bool {
        let letters = text.unicodeScalars.filter { $0.properties.isAlphabetic }
        guard !letters.isEmpty else { return false }
        let mathematics = letters.filter { (0x1D400...0x1D7FF).contains($0.value) }.count
        var run = 0, word = false
        for c in text.unicodeScalars {
            if c.properties.isAlphabetic && !(0x1D400...0x1D7FF).contains(c.value) { run += 1; if run >= 3 { word = true } } else { run = 0 }
        }
        return !word && mathematics * 2 >= letters.count
    }

    /// Below this share of its lines' pixels changed by the text, a block is under something the page draws over it.
    static let showsLeast: Float = 0.02

    /// Lines and cells kept apart (`cells`, `apart`), switched off in test builds to count what they change.
    #if DEBUG
    static let rowsApartOff = ProcessInfo.processInfo.environment["RONDELLE_S3_OFF"] != nil
    /// C2's second part: lines in another size and style are items of their own.
    static let looksApartOff = ProcessInfo.processInfo.environment["RONDELLE_C2B_OFF"] != nil
    /// C2's third part: columns, boxes, one size for texts alike, room given and taken.
    static let reflowOff = ProcessInfo.processInfo.environment["RONDELLE_C2C_OFF"] != nil
    /// C2's fourth part, rule by rule: «1» switches them all off, or the rules' names.
    private static let switchedOff = Set((ProcessInfo.processInfo.environment["RONDELLE_C2D_OFF"] ?? "").split(separator: ",").map(String.init))
    static func off(_ rule: Fourth) -> Bool { switchedOff.contains("1") || switchedOff.contains(rule.rawValue) }
    /// C2's fifth part, the same way.
    private static let fifthOff = Set((ProcessInfo.processInfo.environment["RONDELLE_C2E_OFF"] ?? "").split(separator: ",").map(String.init))
    static func off(_ rule: Fifth) -> Bool { fifthOff.contains("1") || fifthOff.contains(rule.rawValue) }
    /// C2's sixth part, the same way.
    private static let sixthOff = Set((ProcessInfo.processInfo.environment["RONDELLE_C2F_OFF"] ?? "").split(separator: ",").map(String.init))
    static func off(_ rule: Sixth) -> Bool { sixthOff.contains("1") || sixthOff.contains(rule.rawValue) }
    #else
    static let rowsApartOff = false
    static let looksApartOff = false
    static let reflowOff = false
    static func off(_ rule: Fourth) -> Bool { false }
    static func off(_ rule: Fifth) -> Bool { false }
    static func off(_ rule: Sixth) -> Bool { false }
    #endif

    /// C2's fourth part: capitals and short months kept, text the translation leaves the same written as text, the
    /// styles of parts of a text, lines in their column.
    enum Fourth: String { case capitals, months, unchanged, styles, column }
    /// C2's fifth part: a picture's place in the text is no line of it, a formula editor's line is where its letters
    /// are, underlines go with their text, a table's rows are kept apart and its cells alike have one size,
    /// what moves takes along the text just over it.
    enum Fifth: String { case pictures, tall, underlines, rows, cells, follow }
    /// C2's sixth part: fonts whose letters go by number are read too, accents no letter of a family has come from the
    /// installed font most like it, figures left as the page has them take the family's installed font, fonts of one
    /// width may take an installed one, a weight the installed family lacks is a lighter one thickened.
    enum Sixth: String { case keyed, accents, figures, mono, weights }

    /// Data and a figure's names left as the page has them, numbers written back as the source has them (N1–N3),
    /// switched off in test builds to count what they change.
    #if DEBUG
    static let numbersOff = ProcessInfo.processInfo.environment["RONDELLE_N_OFF"] != nil
    #else
    static let numbersOff = false
    #endif

    /// Contents entries, opening signs and a line's colour (A1–A3), switched off in test builds to count what they
    /// change.
    #if DEBUG
    static let entriesOff = ProcessInfo.processInfo.environment["RONDELLE_A_OFF"] != nil
    #else
    static let entriesOff = false
    #endif

    /// The document's fonts read in more forms and the closest installed font for missing letters (F1), the family
    /// of a picture's text from its letters (F2): switched off in test builds to count what they change.
    static let fontsOff = EmbeddedFonts.off

    /// A contents entry's line taken apart (A1): «Contexte. ......... 5» is the entry «Contexte», the leader «.» and
    /// the page number «5». A leader is three dots or more before the number, eight or more when the number is set
    /// apart on the row (`ends`). An ellipsis ending a sentence is not one.
    static func leader(_ text: String) -> (head: String, dot: String, number: String?, gap: Bool)? {
        // Control characters left out; a line PDFKit gives with an empty one under it ends in junk after one
        // («46␇6␇6␇»): then only what comes before it.
        let control = { (c: Character) in c.unicodeScalars.contains { $0.properties.generalCategory == .control && !"\t\n\r".unicodeScalars.contains($0) } }
        return entry(String(text.filter { !control($0) })) ?? entry(String(text.prefix { !control($0) }))
    }

    private static func entry(_ text: String) -> (head: String, dot: String, number: String?, gap: Bool)? {
        let chars = Array(text.trimmingCharacters(in: .whitespacesAndNewlines))
        var end = chars.count
        while end > 0, chars[end - 1].isASCII, chars[end - 1].isNumber { end -= 1 }
        guard chars.count - end <= 4 else { return nil }
        let number = end < chars.count ? String(chars[end...]) : nil
        let gap = number != nil && end > 0 && chars[end - 1].isWhitespace
        var start = end
        var dots = 0
        // Dots, spaces between them, now and then a comma typed among them.
        while start > 0, ".·…, ".contains(chars[start - 1]) || chars[start - 1].isWhitespace {
            dots += chars[start - 1] == "…" ? 3 : ".·".contains(chars[start - 1]) ? 1 : 0
            start -= 1
        }
        guard dots >= (number == nil ? 8 : 3) else { return nil }
        let head = String(chars[..<start]).trimmingCharacters(in: .whitespaces)
        guard head.contains(where: \.isLetter) else { return nil }
        let run = String(chars[start..<end])
        let dot: Character = run.contains("·") ? "·" : "."
        let spaced = run.components(separatedBy: "\(dot) ").count - 1 >= max(2, dots / 2)
        return (head, spaced ? "\(dot) " : "\(dot)", number, gap)
    }

    /// The sign opening a line (A2): a first word with no digit and at most one letter, starting with a sign that
    /// isn't a bracket, a quote or a currency («•», «→», «–», or «--E», the text a font gives for its arrow), and text
    /// after it.
    static func signWord(_ text: String) -> String? {
        let t = text.drop { $0.isWhitespace }
        guard let first = t.first, let scalar = first.unicodeScalars.first, !"«»\"“”„‘’'([{¿¡*§#%&@:;,.!?".contains(first),
              [.dashPunctuation, .otherPunctuation, .mathSymbol, .otherSymbol, .modifierSymbol, .privateUse].contains(scalar.properties.generalCategory)
        else { return nil }
        let word = t.prefix { !$0.isWhitespace }
        guard word.count <= 4, word.filter(\.isLetter).count <= 1, !word.contains(where: \.isNumber),
              t.dropFirst(word.count).contains(where: \.isLetter) else { return nil }
        return String(word)
    }

    /// Where a line's opening sign is on the page and where the text after it starts (A2): the letters' pixels (where
    /// the page differs from the page without its text) in the line's band, from its left: the sign's, narrow gaps
    /// inside it, a wider gap, then the text's. Nil if the band doesn't show them so.
    static func signPlace(_ line: CGRect, size: CGFloat, seen: PageBitmap, bare: PageBitmap) -> (from: CGFloat, to: CGFloat, text: CGFloat)? {
        guard let b = seen.box(CGRect(x: line.minX - size * 0.5, y: line.minY, width: size * 4.5, height: line.height)) else { return nil }
        let k = seen.k
        let inked = (b.x0...b.x1).map { x in
            (b.y0...b.y1).contains { y in PageBitmap.distance(seen.get(x, y), bare.get(min(x, bare.width - 1), min(y, bare.height - 1))) > 40 }
        }
        guard let first = inked.firstIndex(of: true), abs(CGFloat(b.x0 + first) / k - line.minX) < size * 0.5 else { return nil }
        let wide = max(2, Int((size * 0.15 * k).rounded()))
        var last = first, x = first
        while x < inked.count {
            if inked[x] { last = x; x += 1; continue }
            let blank = inked[x...].prefix { !$0 }.count
            if blank >= wide { break }
            x += blank
        }
        guard CGFloat(last - first) / k <= size * 1.6, let text = inked[(last + 1)...].firstIndex(of: true) else { return nil }
        return (CGFloat(b.x0 + first) / k, CGFloat(b.x0 + last + 1) / k, CGFloat(b.x0 + text) / k)
    }

    /// The rows of a rectangle where the page shows text: where it differs from the page drawn without its text.
    static func inkSpan(_ r: CGRect, seen: PageBitmap, bare: PageBitmap) -> (top: CGFloat, bottom: CGFloat)? {
        guard let b = seen.box(r) else { return nil }
        let rows = (b.y0...b.y1).filter { y in
            (b.x0...b.x1).contains { x in PageBitmap.distance(seen.get(x, y), bare.get(min(x, bare.width - 1), min(y, bare.height - 1))) > 40 }
        }
        guard let top = rows.first, let bottom = rows.last else { return nil }
        return (CGFloat(top) / seen.k, CGFloat(bottom + 1) / seen.k)
    }

    /// A section's number opening a title («S1.3 Sample», «2.4.1 Winning the Lottery», «1. The Basics»): it stays
    /// before the translated title, where the translator would move it after it («Campione S1.3») (A1).
    static func numbering(_ text: String) -> (label: String, rest: String)? {
        guard !entriesOff else { return nil }
        let t = text.drop { $0.isWhitespace }
        let word = t.prefix { !$0.isWhitespace }
        let rest = t.dropFirst(word.count).drop { $0.isWhitespace }
        guard word.range(of: #"^(?:[A-Z]?[0-9]{1,3}(?:\.[0-9]{1,2})+\.?|[A-Z][0-9]{1,3}\.?|[0-9]{1,3}\.)$"#, options: .regularExpression) != nil,
              rest.first?.isUppercase == true, rest.count > 2 else { return nil }
        return (String(word), String(rest))
    }

    /// A datum, not words: a value or a measure («115.3 km», «+5 % en 2021», «43 km 73 %»), with at least as many
    /// digits as letters and no word of four letters or more. Translated, only its numbers' writing would change.
    /// A short word with a capital and small letters after it («All 148») is a word, not a unit.
    static func datum(_ text: String) -> Bool {
        let digits = text.filter(\.isNumber).count
        guard digits > 0, digits >= text.filter(\.isLetter).count else { return false }
        return !text.split(whereSeparator: { !$0.isLetter }).contains { w in
            w.count >= 4 || (w.count == 3 && w.first!.isUppercase && w.dropFirst().allSatisfy(\.isLowercase))
        }
    }

    /// A number as written: digits with the separators between them («3.97», «4,000», «1'250», «12 500»), and a point
    /// before them that isn't a leader's last dot or a word's end («p < .001»). Plain digits only: a formula's
    /// mathematics digits («𝒔𝟐») come back plain with their letters («s2»), and stay so.
    private static let number = try! NSRegularExpression(pattern: #"(?:(?<![0-9.,\p{L}])[.,])?(?<![0-9])[0-9]+(?:[.,'\u2019][0-9]+|[ \u00A0\u202F][0-9]{3}(?![0-9]))*"#)

    private static func numbers(in text: String) -> [(range: Range<String.Index>, written: String, digits: String)] {
        number.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { m in
            guard let r = Range(m.range, in: text) else { return nil }
            let written = String(text[r])
            return (r, written, written.filter(\.isNumber))
        }
    }

    /// A text's numbers as written, sorted: what a translation must leave as it is, wherever it puts them. A
    /// mathematics digit counts as its plain digit (the translator writes «σ𝟐» as «σ2»: the same value).
    static func writtenNumbers(_ text: String) -> [String] {
        let plain = String(String.UnicodeScalarView(text.unicodeScalars.map { c in
            (0x1D7CE...0x1D7FF).contains(c.value) ? Unicode.Scalar(0x30 + (c.value - 0x1D7CE) % 10)! : c
        }))
        return numbers(in: plain).map(\.written).sorted()
    }

    /// The translation's numbers written as the source writes them: the translator puts its language's separators
    /// in («3.97» → «3,97», «4 000» → «4.000», «.001» → «0,001»), which changes a table's or a figure's values, and
    /// now and then a digit («500.000€» → «€50,000»). Each number of the translation takes the source's first unused
    /// number with the same digits. Those left over, as many on each side, are paired in order where their digits
    /// are about as many (one more or less); any other stays as the translation has it.
    /// An hour written the translator's way («21h» → «21:00») keeps its value and stays.
    static func numbers(as source: String, in translation: String) -> String {
        var free = numbers(in: source)
        guard !free.isEmpty else { return translation }
        var swaps: [(Range<String.Index>, String)] = []
        var left: [(range: Range<String.Index>, written: String, digits: String)] = []
        for n in numbers(in: translation) {
            guard let k = free.firstIndex(where: { $0.digits == n.digits }) else { left.append(n); continue }
            if free[k].written != n.written { swaps.append((n.range, free[k].written)) }
            free.remove(at: k)
        }
        if left.count == free.count, zip(left, free).allSatisfy({ abs($0.digits.count - $1.digits.count) <= 1 }) {
            for (n, s) in zip(left, free) { swaps.append((n.range, s.written)) }
        }
        var out = translation
        for (range, written) in swaps.sorted(by: { $0.0.lowerBound > $1.0.lowerBound }) { out.replaceSubrange(range, with: written) }
        // A contents line's page number, which the translator drops after the leader («Contexte.....26» →
        // «Contesto.....»), goes back at its end.
        if let last = numbers(in: source).last, source[last.range.upperBound...].allSatisfy(\.isWhitespace) {
            let before = source[..<last.range.lowerBound].trimmingCharacters(in: .whitespaces)
            if before.hasSuffix("...") || before.hasSuffix("…"), !numbers(in: out).contains(where: { $0.digits == last.digits }) {
                out = out.trimmingCharacters(in: .whitespaces) + last.written
            }
        }
        return out
    }

    /// The page drawn again without its text, at the size of the page as seen: where the two match, the text there
    /// doesn't show (a picture or a filled shape is drawn over it).
    private static func textless(_ page: CGPDFPage, size: CGSize, like seen: PageBitmap) -> PageBitmap? {
        guard let bare = PDFToWord.Replay(page, size: size, scale: (CGFloat(seen.width) + 0.5) / size.width) else { return nil }
        bare.drawsImages = true
        bare.context.saveGState()
        bare.context.setFillColor(CGColor(gray: 1, alpha: 1))
        bare.context.fill(CGRect(x: -100_000, y: -100_000, width: 200_000, height: 200_000))
        bare.context.restoreGState()
        bare.run(page)
        #if DEBUG
        if let dir = ProcessInfo.processInfo.environment["RONDELLE_BARE_DUMP"], let image = bare.context.makeImage(),
           let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("p\(page.pageNumber).png"))
        }
        #endif
        return bare.context.makeImage().flatMap { PageBitmap($0, pageWidth: size.width) }
    }

    /// The pieces of text the page draws under something else: lines of the usual height, where the page's own
    /// drawing puts them, whose letters change nothing in the page as seen.
    private static func covered(_ segments: [PDFToWord.Segment], seen: PageBitmap, bare: PageBitmap, shown: [PDFToWord.Replay.Shown]) -> Set<Int> {
        let rects = segments.map { CGRect(x: $0.x, y: $0.top, width: $0.right - $0.x, height: $0.bottom - $0.top) }
        let bands = rects.map { $0.insetBy(dx: 0, dy: $0.height * 0.15) }
        var gone = Set<Int>()
        for (k, s) in segments.enumerated() where rects[k].height <= s.size * 1.9 && !blank(s.text) {
            guard shown.contains(where: { rects[k].insetBy(dx: -2, dy: -2).contains($0.point) }) else { continue }
            let others = bands.indices.filter { $0 != k && bands[$0].intersects(bands[k]) }.map { bands[$0] }
            if let v = showing([bands[k]], seen: seen, bare: bare, others: others), v < showsLeast { gone.insert(k) }
        }
        return gone
    }

    /// How much of a block's lines (`lines`, the letters' band) the page shows: the share of their pixels where the
    /// page as seen differs from the page drawn without text. Other blocks' lines are left out, their letters differ
    /// too. Nil when too little is left to tell (lines over each other: a mathematics font's tall lines).
    static func showing(_ lines: [CGRect], seen: PageBitmap, bare: PageBitmap, others: [CGRect]) -> Float? {
        var all = 0, count = 0, differ = 0
        for line in lines {
            guard let b = seen.box(line) else { continue }
            let skip = others.filter { $0.intersects(line) }.compactMap { seen.box($0) }
            for y in b.y0...b.y1 {
                for x in b.x0...b.x1 {
                    all += 1
                    guard !skip.contains(where: { x >= $0.x0 && x <= $0.x1 && y >= $0.y0 && y <= $0.y1 }) else { continue }
                    count += 1
                    if PageBitmap.distance(seen.get(x, y), bare.get(min(x, bare.width - 1), min(y, bare.height - 1))) > 40 { differ += 1 }
                }
            }
        }
        return count >= 12 && count * 10 >= all * 3 ? Float(differ) / Float(count) : nil
    }

    /// Nothing to read and nothing to put back: only objects set in the line (a picture, an equation made a
    /// picture: U+FFFC), spaces, control characters. The page's drawing has them already.
    static func blank(_ text: String) -> Bool {
        text.unicodeScalars.allSatisfy {
            $0 == "\u{FFFC}" || $0.properties.isWhitespace || $0.properties.generalCategory == .control || $0.properties.generalCategory == .format
        }
    }

    /// A line with a picture (a formula's) set among its words.
    static func inset(_ text: String) -> Bool {
        text.contains("\u{FFFC}") && text.range(of: "\\p{L}.*\u{FFFC}.*\\p{L}", options: .regularExpression) != nil
    }

    /// What is left of a rectangle outside another.
    static func minus(_ r: CGRect, _ hole: CGRect) -> [CGRect] {
        let i = r.intersection(hole)
        guard !i.isNull, i.width > 0, i.height > 0 else { return [r] }
        return [CGRect(x: r.minX, y: r.minY, width: r.width, height: i.minY - r.minY),
                CGRect(x: r.minX, y: i.maxY, width: r.width, height: r.maxY - i.maxY),
                CGRect(x: r.minX, y: i.minY, width: i.minX - r.minX, height: i.height),
                CGRect(x: i.maxX, y: i.minY, width: r.maxX - i.maxX, height: i.height)].filter { $0.width > 0.01 && $0.height > 0.01 }
    }

    /// A kept line as it is put back on the page: `rect` of the original page (points, top left), drawn `shift`
    /// lower, without what is in `holes`.
    struct KeptCrop { var block: Int; var rect: CGRect; var holes: [CGRect]; var shift: CGFloat }

    /// The kept lines' cut-outs of the original page. `original` has the blocks where the page has them (replaced
    /// text may since have moved).
    static func keptCrops(_ blocks: [Block], original: [Block]) -> [KeptCrop] {
        // A kept line brings back its own letters only: the replaced lines' letters, where the original page has
        // them, are cut out of it (a tilted label's box, a mathematics font's tall line reach over other lines).
        let replaced = blocks.indices.filter { !blocks[$0].keep }.flatMap { b in original[b].lineRects.map { letters($0, of: original[b]) } }
        // Text with nothing to show (an object set in the line, text not seen) puts nothing back.
        let lines = blocks.indices.filter { blocks[$0].keep && !blocks[$0].unseen && !blank(blocks[$0].text) }
            .flatMap { k in blocks[k].lineRects.map { (block: k, line: $0) } }
        // Each line's own letters (capitals' height, a little under the baseline) stay whole where another line's
        // band grazes them. A turned line's letters can't be told from the rest of its box.
        let own = lines.map { blocks[$0.block].turned ? CGRect.null : letters($0.line, of: blocks[$0.block], above: 0.75, below: 0.22) }
        var crops: [KeptCrop] = []
        for (i, item) in lines.enumerated() {
            let rect = item.line.insetBy(dx: -1, dy: -1), shift = blocks[item.block].shift
            // Nothing is put back twice (twice is darker): the other kept lines' letters come with their own cut-out,
            // and the rest of the page with the first cut-out that has it. A hair's overlap, so that no gap shows.
            var holes = replaced
            holes += own.indices.filter { $0 != i && !own[$0].isNull }.map { own[$0].insetBy(dx: 0.3, dy: 0.3) }
            holes += crops.filter { $0.shift == shift }.map { $0.rect.insetBy(dx: 0.3, dy: 0.3) }
            holes = holes.filter { !$0.isNull && $0.intersects(rect) }.flatMap { own[i].isNull ? [$0] : minus($0, own[i]) }
            crops.append(KeptCrop(block: item.block, rect: rect, holes: holes, shift: shift))
        }
        return crops
    }

    // MARK: Writing

    /// The translated document: `translations` has one text per block, in the order of `pages`.
    /// `places` says where the links' text is in each (C1).
    static func write(_ doc: PDFDocument, pages: [PageText], translations: [String], places: [[PDFLinks.Place]], to out: URL) throws {
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data), let pdf = CGContext(consumer: consumer, mediaBox: nil, nil) else {
            throw OpError.failed(L("creazione del PDF"))
        }
        var next = 0
        // One font for each family of the document (C2): decided once all the translation is known.
        var pages = pages, translations = translations, places = places
        DocumentFonts.apply(&pages, translations: &translations, places: &places)
        // What the translation leaves as it was is written too, when it comes out as the page has it (C2).
        if !off(.unchanged) {
            var flat = 0
            for p in pages.indices {
                for b in pages[p].blocks.indices {
                    if !pages[p].picture { pages[p].blocks[b].again = writtenAgain(pages[p].blocks[b], translations[flat], places[flat]) }
                    flat += 1
                }
            }
        }
        #if DEBUG
        if LayoutCheck.on {
            LayoutCheck.begin(out.deletingPathExtension().lastPathComponent)
            LayoutCheck.links(pages, translations: translations)
        }
        defer { if LayoutCheck.on { LayoutCheck.end() } }
        #endif
        // The annotations whose text is in a translated block, on whichever page; the others stay where they are.
        var linked = Set<[Int]>()
        for (p, text) in pages.enumerated() {
            let first = pages[..<p].reduce(0) { $0 + $1.blocks.count }
            for (b, block) in text.blocks.enumerated() where redrawn(block, translations[first + b], places[first + b]) || !block.keep && (block.again || !same(translations[first + b], block.text)) {
                for place in places[first + b] { for l in (place.link.map { [$0] } ?? []) + place.also { linked.insert([l.page, l.index]) } }
            }
        }
        // The places on each page its document's links go to.
        var marks: [Int: Set<PDFLinks.Target>] = [:]
        for link in pages.flatMap(\.links) { if case .page(let index, _, _) = link.target { marks[index, default: []].insert(link.target) } }
        var underlinedLinks = Set<[Int]>()
        for (i, text) in pages.enumerated() {
            try PDFOps.checkCancelled()
            try autoreleasepool {
                let texts = Array(translations[next..<next + text.blocks.count])
                let here = Array(places[next..<next + text.blocks.count])
                next += text.blocks.count
                var box = CGRect(origin: .zero, size: text.size)
                pdf.beginPage(mediaBox: &box)
                defer { pdf.endPage() }
                guard let cg = doc.page(at: i)?.pageRef else { return }
                var blocks = text.blocks
                // What the translation leaves as it was (names, codes) stays as the page has it.
                for b in blocks.indices where !blocks[b].keep && !blocks[b].again && same(texts[b], blocks[b].text) { blocks[b].keep = true }
                if !PDFLinks.off { for b in blocks.indices where !blocks[b].keep || blocks[b].redraw { blocks[b].places = here[b] } }
                // Links alone, as text again when they take the room they had.
                for b in blocks.indices where redrawn(blocks[b], texts[b]) { blocks[b].keep = false }
                #if DEBUG
                if ProcessInfo.processInfo.environment["RONDELLE_LAYOUT_TRACE"] != nil {
                    for b in blocks.indices {
                        if blocks[b].keep && !text.blocks[b].keep { fputs("uguale\tp\(i + 1)\t\(b)\t\(blocks[b].text.prefix(60).replacingOccurrences(of: "\n", with: " "))\n", stderr) }
                        if !blocks[b].keep { fputs("testo\tp\(i + 1)\t\(b)\t\(blocks[b].text.prefix(60).replacingOccurrences(of: "\n", with: " "))\t\(texts[b].prefix(60).replacingOccurrences(of: "\n", with: " "))\n", stderr) }
                    }
                }
                #endif
                // Underlines the page drew under a line are drawn again under the translated text.
                let (underlined, background) = try drawBackground(cg, size: text.size, blocks: blocks, picture: text.picture, on: pdf)
                #if DEBUG
                // Measuring without the rules: the page without text as it was found (drawn on nothing).
                let room = keepsOffDrawing || text.picture ? background : plainPage(cg, size: text.size, white: false)
                #else
                let room = background
                #endif
                if let room {
                    if keepsOffDrawing { fence(&blocks, background: room, picture: text.picture) }
                    if !reflowOff, !text.picture { SectionLayout.apply(&blocks, texts: texts, size: text.size, background: room) }
                    flow(&blocks, texts: texts, size: text.size, background: room, picture: text.picture)
                }
                // Text of one size shrinks together: no paragraph of that size larger than the middle one needs
                // (each still goes smaller if it must).
                var scales: [CGFloat: [CGFloat]] = [:]
                for (block, translated) in zip(blocks, texts) where !block.keep && !block.again && !block.arranged && block.lines > 1 {
                    scales[(block.size * 2).rounded() / 2, default: []].append(laidOut(translated, in: block).scale)
                }
                for b in blocks.indices where !blocks[b].keep && !blocks[b].again && !blocks[b].arranged && blocks[b].lines > 1 {
                    if let list = scales[(blocks[b].size * 2).rounded() / 2]?.sorted() { blocks[b].cap = list[list.count / 2] }
                }
                if !off(.cells), !text.picture { SectionLayout.evenCells(&blocks, texts: texts) }
                if !text.picture { drawKept(cg, size: text.size, blocks: blocks, original: text.blocks, on: pdf) }
                var line = 0
                for b in blocks.indices {
                    let under = (line..<line + blocks[b].lineRects.count).flatMap { underlined[$0] ?? [] }
                    line += blocks[b].lineRects.count
                    guard !under.isEmpty else { continue }
                    // The underline of a link is its own, not the whole block's (C1).
                    let links = PDFLinks.off ? [] : text.blocks[b].links.filter { $0.fixed && $0.link != nil }
                    let own = under.map { u in
                        links.filter { $0.rect.minX <= u.minX + 3 && $0.rect.maxX >= u.maxX - 3 && u.minY >= $0.rect.minY - 1 && u.minY <= $0.rect.maxY + 3 }.compactMap(\.link)
                    }
                    if own.contains(where: \.isEmpty) { blocks[b].underline = true } else { for n in own.joined() { underlinedLinks.insert([i, n]) } }
                }
                for b in blocks.indices {
                    for k in blocks[b].places.indices {
                        blocks[b].places[k].underline = blocks[b].places[k].link.map { underlinedLinks.contains([$0.page, $0.index]) } ?? false
                    }
                }
                pdf.saveGState()
                pdf.translateBy(x: 0, y: text.size.height)
                pdf.scaleBy(x: 1, y: -1)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: pdf, flipped: true)
                #if DEBUG
                let old = ProcessInfo.processInfo.environment["RONDELLE_OLD"] != nil
                #else
                let old = false
                #endif
                if !old { separate(&blocks, texts: texts, original: text.blocks) }
                #if DEBUG
                if LayoutCheck.on {
                    let original = text.picture ? PDFOps.render(cg, dpi: pictureDPI).flatMap { PageBitmap($0, pageWidth: text.size.width) } : nil
                    LayoutCheck.page(i, blocks: blocks, texts: texts, source: text.blocks, size: text.size, picture: text.picture, background: background, original: original)
                }
                // The page without the translated text: what was painted out, to look at.
                let bare = ProcessInfo.processInfo.environment["RONDELLE_LAYOUT_BARE"] != nil
                #else
                let bare = false
                #endif
                for (block, translated) in zip(blocks, texts) where !block.keep && !bare { draw(translated, in: block) }
                NSGraphicsContext.restoreGraphicsState()
                pdf.restoreGState()
                if !PDFLinks.off { writeLinks(i, pages: pages, blocks: blocks, texts: texts, linked: linked, marks: marks[i] ?? [], on: pdf) }
            }
        }
        pdf.closePDF()
        try (data as Data).write(to: out, options: .atomic)
    }

    /// The page's link annotations (C1): over their text where the translation has it, or where the page has them
    /// (moved with the block they are on); and the places on it links go to.
    private static func writeLinks(_ index: Int, pages: [PageText], blocks: [Block], texts: [String], linked: Set<[Int]>, marks: Set<PDFLinks.Target>,
                                   on pdf: CGContext) {
        let text = pages[index], page = CGRect(origin: .zero, size: text.size)
        func put(_ link: (page: Int, index: Int), _ rect: CGRect, with also: [(page: Int, index: Int)] = []) {
            let r = rect.intersection(page)
            guard !r.isNull, r.width > 0.5, r.height > 0.5 else { return }
            PDFLinks.write(pages[link.page].links[link.index].target, over: r, height: text.size.height, on: pdf)
            #if DEBUG
            if LayoutCheck.on { for l in [link] + also { LayoutCheck.linkWritten(l.page, l.index, on: index, rect: r) } }
            #endif
        }
        for b in blocks.indices where !blocks[b].keep && blocks[b].places.contains(where: { $0.link != nil }) {
            let laid = laidOut(texts[b], in: blocks[b])
            for place in blocks[b].places {
                guard let link = place.link else { continue }
                let rects = linkRects(place, laid, size: blocks[b].size * laid.scale)
                for r in rects { put(link, r, with: place.also) }
                #if DEBUG
                if ProcessInfo.processInfo.environment["RONDELLE_LAYOUT_TRACE"] != nil {
                    let t = Array(texts[b])
                    fputs("link-scritto\tp\(index + 1)\t\(b)\t\(place.fixed ? "fermo" : place.whole ? "intero" : "tradotto")\t«\(String(t[place.range.clamped(to: 0..<t.count)]))»\t\(rects.map { String(format: "%.0f,%.0f %.0fx%.0f", $0.minX, $0.minY, $0.width, $0.height) }.joined(separator: " "))\n", stderr)
                }
                #endif
            }
        }
        // A link's part on a kept block («S1» before a caption).
        for b in blocks.indices where blocks[b].keep {
            for span in text.blocks[b].links {
                if let n = span.link, linked.contains([index, n]), !span.box.isNull { put((index, n), span.box.offsetBy(dx: 0, dy: blocks[b].shift)) }
            }
        }
        for n in text.links.indices where !linked.contains([index, n]) {
            for rect in text.links[n].rects {
                // On a block that moved down: with it.
                let middle = CGPoint(x: rect.midX, y: rect.midY)
                let b = text.blocks.indices.first { b in text.blocks[b].lineRects.contains { $0.insetBy(dx: -2, dy: -2).contains(middle) } }
                let dy = b.map { blocks[$0].keep ? blocks[$0].shift : blocks[$0].rect.minY - text.blocks[$0].rect.minY } ?? 0
                put((index, n), rect.offsetBy(dx: 0, dy: dy))
            }
        }
        for target in marks {
            guard case .page(_, _, let y) = target else { continue }
            let after = text.blocks.indices.filter { text.blocks[$0].rect.minY >= y - 2 }.min { text.blocks[$0].rect.minY < text.blocks[$1].rect.minY }
            let moved = after.map { blocks[$0].keep ? blocks[$0].shift : blocks[$0].rect.minY - text.blocks[$0].rect.minY } ?? 0
            PDFLinks.mark(target, moved: max(0, moved), height: text.size.height, on: pdf)
        }
    }

    /// Where a link's text is drawn: a rectangle for each line it is on, as tall as its letters.
    private static func linkRects(_ place: PDFLinks.Place, _ laid: Laid, size: CGFloat) -> [CGRect] {
        let string = laid.storage.string
        let range = characters([place], in: string)[0]
        let start = range.location, end = place.whole ? (string as NSString).length : range.upperBound
        guard end > start else { return [] }
        let m = laid.manager
        let glyphs = m.glyphRange(forCharacterRange: NSRange(location: start, length: end - start), actualCharacterRange: nil)
        var rects: [CGRect] = []
        m.enumerateLineFragments(forGlyphRange: glyphs) { rect, used, _, line, _ in
            let part = NSIntersectionRange(line, glyphs)
            guard part.length > 0 else { return }
            var box = CGRect.null
            m.enumerateEnclosingRects(forGlyphRange: part, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: laid.container) { r, _ in
                box = box.union(r)
            }
            box = box.intersection(used)
            guard !box.isNull, box.width > 0.5 else { return }
            let baseline = rect.minY + m.location(forGlyphAt: line.location).y + laid.origin.y
            rects.append(CGRect(x: box.minX + laid.origin.x, y: baseline - size * 0.85, width: box.width, height: size * 1.12))
        }
        return rects
    }

    /// The places' ranges of characters, in the units of a laid-out string (whose letters may have their accents apart).
    static func characters(_ places: [PDFLinks.Place], in string: String) -> [NSRange] {
        var result = [NSRange](repeating: NSRange(location: 0, length: 0), count: places.count)
        var index = string.startIndex, count = 0, location = 0
        func go(to k: Int) {
            let next = string.index(index, offsetBy: max(0, k - count), limitedBy: string.endIndex) ?? string.endIndex
            location += string.utf16.distance(from: index, to: next)
            index = next
            count = max(count, k)
        }
        let order = places.indices.flatMap { [(places[$0].range.lowerBound, $0, true), (places[$0].range.upperBound, $0, false)] }
        for (k, n, start) in order.sorted(by: { $0.0 < $1.0 }) {
            go(to: k)
            if start { result[n].location = location } else { result[n].length = location - result[n].location }
        }
        return result
    }

    /// The links' text in a block's translation as the page draws it: its colour, its weight, its font.
    private static func addLinkStyles(_ storage: NSMutableAttributedString, in block: Block, size: CGFloat) {
        guard !block.places.isEmpty else { return }
        for (place, range) in zip(block.places, characters(block.places, in: storage.string)) where (place.fixed || place.part) && range.length > 0 {
            if place.underline { storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range) }
            guard let style = place.style else { continue }
            var b = block
            b.font = place.part ? style.font : style.font ?? block.font
            b.family = style.family
            b.bold = style.bold
            b.italic = style.italic
            b.embedded = style.embedded
            b.pdfFont = style.pdfFont
            b.extra = style.extra
            b.substitute = style.substitute
            let piece = (storage.string as NSString).substring(with: range)
            var face = font(for: b, size: size)
            if place.part, style.embedded == nil, style.substitute == nil, style.font == nil {
                guard block.embedded == nil else { continue }
                let manager = NSFontManager.shared
                face = manager.convert(installedFont(for: block, size: size), toHaveTrait: style.bold ? .boldFontMask : .unboldFontMask)
                face = manager.convert(face, toHaveTrait: style.italic ? .italicFontMask : .unitalicFontMask)
            }
            let own = string(piece, in: b, face: face, size: size, attributes: [.font: face])
            guard own.length == range.length else { continue }
            own.enumerateAttribute(.font, in: NSRange(location: 0, length: own.length)) { value, part, _ in
                if let value { storage.addAttribute(.font, value: value, range: NSRange(location: range.location + part.location, length: part.length)) }
            }
            if let color = style.color { storage.addAttribute(.foregroundColor, value: color, range: range) }
        }
    }

    /// The letters drawn for each block: the translated text's lines, or a kept block's own lines where it now is.
    static func drawn(_ blocks: [Block], texts: [String]) -> [[CGRect]] {
        blocks.indices.map { b in
            let block = blocks[b]
            if block.keep { return keptLetters(block).map { $0.offsetBy(dx: 0, dy: block.shift) } }
            let laid = laidOut(texts[b], in: block)
            return drawnLines(laid, size: block.size * laid.scale)
        }
    }

    /// Where a block's letters are in its lines' boxes: a formula editor's line is several times their height.
    static func keptLetters(_ block: Block) -> [CGRect] {
        block.lineRects.map { r in
            !off(.tall) && !block.turned && r.height > block.size * 1.9 && !blank(block.text) ? letters(r, of: block, above: 0.8, below: 0.2) : r.insetBy(dx: 0, dy: r.height * 0.15)
        }
    }

    /// Whether two blocks' letters cross.
    static func crossing(_ a: [CGRect], _ b: [CGRect]) -> CGRect? {
        for r in a {
            for s in b {
                let i = r.intersection(s)
                if !i.isNull, i.width > 1, i.height > 1 { return i }
            }
        }
        return nil
    }

    /// No translated text touches other text: a block that reaches another one's letters (grown below its own room,
    /// or past its column's end) gets an edge there and is laid out again, narrower or smaller, until it doesn't.
    /// Text the original page already had touching (a figure in a table cell) is left as it was.
    private static func separate(_ blocks: inout [Block], texts: [String], original: [Block]) {
        let before = original.map(keptLetters)
        // The original lines measured as drawn lines are (from the baseline, by the size): a heading set tight over its
        // byline already touched it there.
        let baselines = original.map { b in b.lineRects.map { r in
            CGRect(x: r.minX, y: r.maxY - b.descent - b.size * 0.72, width: r.width, height: b.size * 0.92) } }
        for _ in 0..<6 {
            let lines = drawn(blocks, texts: texts)
            var changed = false
            for a in blocks.indices where !blocks[a].keep && !blocks[a].again {
                for c in blocks.indices where c != a {
                    // A descender grazing the line below (a heading over its byline, set tight on the page) is not
                    // worth halving the heading for: only letters that really cross count.
                    guard let hitRect = crossing(lines[a], lines[c]), crossing(before[a], before[c]) == nil else { continue }
                    // Set tight on the page already (a heading's descenders over its byline): the heading goes up by
                    // as much, when the room above it is free, rather than getting smaller.
                    if crossing(baselines[a], baselines[c]) != nil {
                        let dy = hitRect.height + 1
                        let above = CGRect(x: blocks[a].rect.minX, y: blocks[a].rect.minY - dy, width: blocks[a].rect.width, height: dy)
                        if blocks[c].rect.minY > blocks[a].rect.minY, dy <= blocks[a].size * 0.25, blocks[a].lines == 1,
                           !lines.indices.contains(where: { $0 != a && lines[$0].contains { $0.intersects(above) } }) {
                            blocks[a].rect.origin.y -= dy
                            blocks[a].lineRects = blocks[a].lineRects.map { $0.offsetBy(dx: 0, dy: -dy) }
                            changed = true
                            continue
                        }
                    }
                    let mine = blocks[a].rect, other = original[c].rect.offsetBy(dx: 0, dy: blocks[c].keep ? blocks[c].shift : blocks[c].rect.minY - original[c].rect.minY)
                    // The other block's letters that this one runs into.
                    let hit = lines[c].filter { r in lines[a].contains { !$0.intersection(r).isNull } }
                    guard let top = hit.map(\.minY).min(), let left = hit.map(\.minX).min() else { continue }
                    if other.minY >= mine.minY + 1, top > (lines[a].first?.maxY ?? mine.minY) - 1 {
                        // Below: stop above it.
                        let limit = top - 1
                        if limit < blocks[a].bottomLimit - 0.5 { blocks[a].bottomLimit = limit; changed = true }
                    } else if other.minX >= mine.minX + 1, other.minY < mine.minY + (blocks[a].lineRects.first?.height ?? 0), other.maxY > mine.minY {
                        // Beside it on its first line, to the right: stop before it.
                        let limit = left - 1.5
                        if limit < blocks[a].rightLimit - 0.5 { blocks[a].rightLimit = limit; changed = true }
                    }
                }
            }
            if !changed { break }
        }
    }

    /// Whether a block's font is the PDF's own or one installed under its name, with all the block's letters.
    private static func hasFont(_ block: Block) -> Bool {
        let letters = block.text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }
        if let program = block.embedded {
            let font = CTFontCreateWithGraphicsFont(program, 12, nil, nil)
            return letters.allSatisfy { EmbeddedFonts.usable(font, $0) }
        }
        let name = EmbeddedFonts.cleanName(block.pdfFont)
        guard let font = NSFont(name: name, size: 12), font.fontName == name, installedFont(for: block, size: 12).fontName == name else { return false }
        return letters.allSatisfy { EmbeddedFonts.usable(font as CTFont, $0) }
    }

    /// Drawn as text again, at the size the page has it.
    private static func redrawn(_ block: Block, _ text: String, _ places: [PDFLinks.Place]? = nil) -> Bool {
        guard block.redraw, same(text, block.text) else { return false }
        var b = block
        if let places { b.places = places }
        return laidOut(text, in: b).scale > 0.999
    }

    /// Whether a block the translation leaves as it was can be written as text: every part of it in a font that is
    /// here, at its size, and its lines as long as the page's. A paragraph left in its own language (C3) is written in
    /// the PDF's own font even where the translation would take a substitute.
    private static func writtenAgain(_ block: Block, _ text: String, _ places: [PDFLinks.Place]) -> Bool {
        guard !block.keep, !block.redraw, same(text, block.text), block.leader == nil, !block.tall, !block.turned, block.size >= 4,
              !block.pieces.isEmpty, block.substitute == nil || block.stays,
              block.asPage || (block.embedded == nil || block.stays) && hasFont(block) else { return false }
        let count = block.text.count
        let parts = places.filter { ($0.part || $0.fixed) && $0.style != nil }.map(\.range)
        let family = DocumentFonts.parts(block.pdfFont).family
        let chars = Array(block.text)
        for piece in block.pieces where piece.range.upperBound <= count && chars[piece.range].contains(where: { !$0.isWhitespace }) {
            guard abs(piece.size - block.size) <= block.size * 0.04 else { return false }
            let words = chars[piece.range].contains { $0.isLetter || $0.isNumber }
            let plain = EmbeddedFonts.cleanName(piece.font) == EmbeddedFonts.cleanName(block.pdfFont) && colorKey(piece.color) == colorKey(block.color)
            guard plain || !words && DocumentFonts.parts(piece.font).family == family || parts.contains(where: { $0.lowerBound <= piece.range.lowerBound && $0.upperBound >= piece.range.lowerBound + String(chars[piece.range]).trimmingCharacters(in: .whitespaces).count })
            else { return false }
        }
        var b = block
        b.places = places
        let laid = laidOut(text, in: b)
        guard laid.scale > 0.999 else { return false }
        let lines = drawnLines(laid, size: block.size)
        guard lines.count == block.lineRects.count else { return false }
        return zip(lines, block.lineRects).enumerated().allSatisfy { n, pair in
            let slack = max(1.2, pair.1.width * 0.02)
            // (A justified paragraph's lines end where the block does.)
            return abs(pair.0.maxX - pair.1.maxX) <= slack
        }
    }

    private static func same(_ a: String, _ b: String) -> Bool {
        a.trimmingCharacters(in: .whitespacesAndNewlines) == b.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The page without the text being replaced: redrawn as it is, or a picture with those letters painted out.
    /// Also the page as it now looks without that text, for finding free room.
    private static func drawBackground(_ page: CGPDFPage, size: CGSize, blocks: [Block], picture: Bool, on pdf: CGContext) throws -> ([Int: [CGRect]], PageBitmap?) {
        // Drawn first on a throwaway context: only a page that can be redrawn faithfully is drawn for real.
        if !picture, let probe = probeContext() {
            let replay = PDFToWord.Replay(drawingOn: probe, page: page, size: size)
            replay.run(page)
            #if DEBUG
            if ProcessInfo.processInfo.environment["RONDELLE_LAYOUT_TRACE"] != nil {
                fputs("sfondo-note p\(page.pageNumber): \(Dictionary(grouping: replay.notes, by: { $0 }).map { "\($0.key)×\($0.value.count)" }.sorted().joined(separator: " "))\n", stderr)
                fputs("sfondo p\(page.pageNumber): unsupported=\(replay.unsupported) invisible=\(replay.invisibleText) visible=\(replay.visibleText) \(replay.reason.prefix(80))\n", stderr)
            }
            let redrawn = !replay.unsupported && !replay.invisibleText && replay.visibleText
            if LayoutCheck.on {
                // Blends and transparency groups on the page, and whether it is drawn again or made a picture (B3).
                let blends = replay.notes.filter { $0.hasPrefix("bm:") || $0.hasPrefix("group") }
                if !blends.isEmpty {
                    let counts = Dictionary(grouping: blends, by: { $0 }).map { "\($0.key)×\($0.value.count)" }.sorted().joined(separator: " ")
                    fputs("fusioni\tp\(page.pageNumber)\t\(counts)\t\(redrawn ? "vettori" : "immagine \(replay.reason)")\n", stderr)
                }
                if redrawn { LayoutCheck.blend(page.pageNumber - 1, size: size, missed: replay.missed) }
            }
            #endif
            if !replay.unsupported, !replay.invisibleText, replay.visibleText {
                pdf.saveGState()
                let real = PDFToWord.Replay(drawingOn: pdf, page: page, size: size)
                // Kept text keeps its underline: only the replaced lines' are looked for.
                real.underlineSpots = blocks.flatMap { $0.keep ? Array(repeating: CGRect.null, count: $0.lineRects.count) : $0.lineRects }
                real.run(page)
                pdf.restoreGState()
                // On white paper: drawn on nothing, the page's black lines would be black on black, not there.
                let plain = plainPage(page, size: size, underlined: off(.underlines) ? [] : blocks.filter { !$0.keep }.flatMap(\.lineRects))
                #if DEBUG
                if let dir = ProcessInfo.processInfo.environment["RONDELLE_PLAIN_DUMP"], let image = plain?.context.makeImage(),
                   let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("plain-p\(page.pageNumber).png"))
                }
                #endif
                return (real.underlines, plain)
            }
        }
        guard let bitmap = paintedOver(page, size: size, blocks: blocks), let image = bitmap.context.makeImage(),
              let jpeg = PDFOps.jpegImage(image, quality: 0.88) else { throw OpError.failed(L("creazione del PDF")) }
        pdf.draw(jpeg, in: CGRect(origin: .zero, size: size))
        return ([:], bitmap)
    }

    /// Rules that keep grown or moved text off what the page draws (switched off for measuring with
    /// `RONDELLE_S4_OFF`, test builds only).
    #if DEBUG
    static let keepsOffDrawing = ProcessInfo.processInfo.environment["RONDELLE_S4_OFF"] == nil
    #else
    static let keepsOffDrawing = true
    #endif

    /// The page drawn again without any of its text, small, on white paper: what it draws, to keep text off.
    private static func plainPage(_ page: CGPDFPage, size: CGSize, white: Bool = true, underlined: [CGRect] = []) -> PageBitmap? {
        guard let bare = PDFToWord.Replay(page, size: size, scale: 0.75) else { return nil }
        bare.drawsImages = true
        // (The underlines of the text that is replaced go with it: they aren't the page's.)
        bare.underlineSpots = underlined
        if white {
            bare.context.saveGState()
            bare.context.setFillColor(CGColor(gray: 1, alpha: 1))
            bare.context.fill(CGRect(x: -100_000, y: -100_000, width: 200_000, height: 200_000))
            bare.context.restoreGState()
        }
        bare.run(page)
        return bare.context.makeImage().flatMap { PageBitmap($0, pageWidth: size.width) }
    }

    /// What the page draws in some rectangles (a table's line, a box's edge, a figure), on the page without the
    /// text: pixels far from the ground the text sat on (`ground`, its original place) and at a sharp change of
    /// colour, so that a flat panel the text sits on isn't a drawing but its edge is. Places in `skip` (other text)
    /// don't count. Nil when there are too few to see, or when the ground isn't plain (a photo behind the text,
    /// where anything goes).
    static func drawing(in rects: [CGRect], ground area: CGRect, on page: PageBitmap, skip: [CGRect] = []) -> (rect: CGRect, count: Int)? {
        guard let own = page.box(area.insetBy(dx: -2, dy: -2)) else { return nil }
        let ground = page.commonest(own)
        var near = 0, all = 0
        for y in stride(from: own.y0, through: own.y1, by: 2) {
            for x in stride(from: own.x0, through: own.x1, by: 2) {
                all += 1
                if PageBitmap.distance(page.get(x, y), ground) < 12 { near += 1 }
            }
        }
        guard near * 100 > all * 85 else { return nil }
        let step = max(1, Int(page.k.rounded()))
        func sharp(_ x: Int, _ y: Int, _ c: PageBitmap.RGB) -> Bool {
            for (dx, dy) in [(step, 0), (-step, 0), (0, step), (0, -step)] {
                let u = x + dx, v = y + dy
                guard u >= 0, v >= 0, u < page.width, v < page.height else { continue }
                if PageBitmap.distance(c, page.get(u, v)) > 30 { return true }
            }
            return false
        }
        var n = 0, minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
        for r in rects {
            guard let b = page.box(r) else { continue }
            let out = skip.filter { $0.intersects(r) }.compactMap { page.box($0) }
            for y in b.y0...b.y1 {
                for x in b.x0...b.x1 where !out.contains(where: { x >= $0.x0 && x <= $0.x1 && y >= $0.y0 && y <= $0.y1 }) {
                    let c = page.get(x, y)
                    guard PageBitmap.distance(c, ground) > 40, sharp(x, y, c) else { continue }
                    n += 1
                    minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                }
            }
        }
        guard n >= max(5, Int(page.k * 4)) else { return nil }
        return (CGRect(x: CGFloat(minX) / page.k, y: CGFloat(minY) / page.k, width: CGFloat(maxX - minX + 1) / page.k,
                       height: CGFloat(maxY - minY + 1) / page.k), n)
    }

    /// Whether a rectangle is about the ground a block sat on (its original place), and that ground the page's own
    /// paper: hardly any of its pixels far from that colour (white in a frame on cream paper is near).
    private static func near(_ r: CGRect, like area: CGRect, on page: PageBitmap) -> Bool {
        guard let box = page.box(r), let own = page.box(area.insetBy(dx: -2, dy: -2)) else { return false }
        let ground = page.commonest(own)
        guard PageBitmap.distance(ground, page.pagePaper) <= 25 else { return false }
        var far = 0, all = 0
        for y in box.y0...box.y1 {
            for x in box.x0...box.x1 {
                all += 1
                if PageBitmap.distance(page.get(x, y), ground) > 48 { far += 1 }
            }
        }
        return far * 100 < all * 15
    }

    /// Whether a strip of the page is off the ground a block sat on (a box's fill, which may be nearly the paper's
    /// colour): the ground told only where nearly all of the block's place has it.
    static func leavesGround(_ strip: CGRect, of area: CGRect, on page: PageBitmap) -> Bool {
        guard let own = page.box(area) else { return false }
        let ground = page.commonest(own)
        func share(_ b: PageBitmap.Box, _ y0: Int, _ y1: Int) -> Float {
            var same = 0, all = 0
            for y in y0...y1 { for x in stride(from: b.x0, through: b.x1, by: 2) { all += 1; if PageBitmap.distance(page.get(x, y), ground) <= 5 { same += 1 } } }
            return Float(same) / Float(max(all, 1))
        }
        guard share(own, own.y0, own.y1) > 0.9 else { return false }
        // (Off the page is off its ground too.)
        guard let b = page.box(strip) else { return true }
        return (b.y0...b.y1).contains { share(b, $0, $0) < 0.5 }
    }

    /// Room to grow ends at what the page draws: a block's room below (`room`) stops above the first drawing under
    /// it, and a single line's room on the right (`limit`) before the first drawing beside it (a box's edge, a
    /// table's line, a figure), when its letters stopped short of it on the page.
    private static func fence(_ blocks: inout [Block], background: PageBitmap, picture: Bool) {
        let text = picture ? blocks.flatMap { $0.lineRects.map { $0.insetBy(dx: -1, dy: -1) } } : []
        for b in blocks.indices where !blocks[b].keep {
            let block = blocks[b]
            if block.room > block.rect.height + 1 {
                let below = CGRect(x: block.rect.minX, y: block.rect.maxY + 0.5, width: block.rect.width, height: block.room - block.rect.height - 0.5)
                if let hit = drawing(in: [below], ground: block.rect, on: background, skip: text) {
                    blocks[b].room = max(block.rect.height, hit.rect.minY - block.rect.minY - 1)
                }
            }
            if block.lines == 1, block.limit > block.rect.maxX + 1, let line = block.lineRects.first {
                let band = letters(line, of: block)
                let beside = CGRect(x: block.rect.maxX + 0.5, y: band.minY, width: block.limit - block.rect.maxX - 0.5, height: band.height)
                #if DEBUG
                if ProcessInfo.processInfo.environment["RONDELLE_LAYOUT_TRACE"] != nil, let hit = drawing(in: [beside], ground: block.rect, on: background, skip: text) {
                    let edge = drawing(in: [CGRect(x: hit.rect.minX - 0.5, y: band.minY, width: 3, height: band.height)], ground: block.rect, on: background, skip: text)
                    let after = near(CGRect(x: hit.rect.minX + 2.5, y: band.minY, width: 3.5, height: band.height), like: block.rect, on: background)
                    fputs("recinto\t«\(block.text.prefix(25))»\tx\(Int(hit.rect.minX)) bordo \(edge.map { Int($0.rect.height * 100 / band.height) } ?? 0)% dopo \(after ? "fondo" : "altro")\n", stderr)
                }
                #endif
                // Only a line across the text's height (a box's edge, a table's rule), with nearly the text's own
                // ground again just after it, for text on the page's own paper: a picture beside the text goes on
                // after its edge, and a photo behind the text has lines of its own.
                if let hit = drawing(in: [beside], ground: block.rect, on: background, skip: text),
                   let edge = drawing(in: [CGRect(x: hit.rect.minX - 0.5, y: band.minY, width: 3, height: band.height)], ground: block.rect, on: background, skip: text),
                   edge.rect.height >= band.height * 0.7,
                   block.celled || near(CGRect(x: hit.rect.minX + 2.5, y: band.minY, width: 3.5, height: band.height), like: block.rect, on: background) {
                    blocks[b].limit = max(block.rect.maxX, hit.rect.minX - 1.5)
                }
            }
        }
    }

    /// Translated text longer than the original goes on below it, as a document's would: what follows in its column
    /// moves down by as much, when the room it moves through is empty (no lines, boxes or pictures) and the page
    /// has it. Otherwise the text is made a little smaller where it is.
    private static func flow(_ blocks: inout [Block], texts: [String], size: CGSize, background: PageBitmap, picture: Bool) {
        guard let top = blocks.map(\.rect.minY).min() else { return }
        let bottomLimit = size.height - (picture ? 12 : max(18, min(top, 72)))
        // What each block would like; when the page can't give it all, each gets the same share of its wish.
        var wish = [CGFloat](repeating: 0, count: blocks.count)
        for b in blocks.indices where !blocks[b].keep && !blocks[b].arranged { wish[b] = max(0, (needed(texts[b], in: blocks[b]) - blocks[b].rect.height).rounded(.up)) }
        let free = bottomLimit - (blocks.map(\.rect.maxY).max() ?? bottomLimit)
        let total = wish.reduce(0, +)
        // A line kept from its neighbours by its look (C2) gets the second line it needs, or nothing would: a share of
        // it is no line. The others share the rest.
        let owned = blocks.indices.filter { blocks[$0].own && blocks[$0].lines == 1 }.reduce(0) { $0 + wish[$1] }
        let first = owned <= free ? owned : 0
        if total > free, total > 0 {
            for b in blocks.indices where first == 0 || !(blocks[b].own && blocks[b].lines == 1) {
                wish[b] = (wish[b] * max(0, free - first) / max(total - first, 1)).rounded(.down)
            }
        }
        #if DEBUG
        if ProcessInfo.processInfo.environment["RONDELLE_LAYOUT_TRACE"] != nil {
            fputs("flusso: libero \(Int(free)) chiesto \(Int(total)) \(blocks.indices.filter { wish[$0] > 0 }.map { "\(Int(blocks[$0].rect.minY)):\(Int(wish[$0]))" })\n", stderr)
        }
        #endif
        // Where the text is on the page without it: the ground each block sat on, and, on a picture, other text's
        // places (kept text is still in its pixels; a drawn page is drawn again without any text).
        let start = blocks.map(\.rect)
        let text = picture ? blocks.flatMap { $0.lineRects.map { $0.insetBy(dx: -1, dy: -1) } } : []
        for b in blocks.indices.sorted(by: { blocks[$0].rect.minY < blocks[$1].rect.minY }) where !blocks[b].keep {
            let block = blocks[b]
            let extra = wish[b]
            guard extra > 1 else { continue }
            let band = (block.rect.minX - 1, block.rect.maxX + 1)
            var below = blocks.indices.filter { k in
                k != b && blocks[k].rect.minY + blocks[k].shift >= block.rect.maxY - 1 && min(band.1, blocks[k].rect.maxX) - max(band.0, blocks[k].rect.minX) > 0
            }
            // What shares a row with what moves (a contents entry's label and page number) moves with it; not a column
            // that has rows of its own, on none of the moving text's (a CV's side column).
            let moving = below
            func ownRows(_ k: Int) -> Bool {
                guard !reflowOff else { return false }
                let bottoms = moving.flatMap { blocks[$0].lineRects.map { $0.maxY } }
                return blocks.indices.contains { j in
                    !moving.contains(j) && j != b && blocks[j].rect.minY + blocks[j].shift >= block.rect.maxY - 1
                        && min(blocks[j].rect.maxX, blocks[k].rect.maxX) - max(blocks[j].rect.minX, blocks[k].rect.minX) > 0
                        && !blocks[j].lineRects.contains { r in bottoms.contains { abs($0 - r.maxY - blocks[j].shift) < 2.5 } }
                }
            }
            var grew = true
            while grew {
                grew = false
                for k in blocks.indices where k != b && !below.contains(k) && blocks[k].rect.minY + blocks[k].shift >= block.rect.maxY - 1 {
                    let r = blocks[k].rect.offsetBy(dx: 0, dy: blocks[k].shift)
                    if !ownRows(k), below.contains(where: { j in
                        let o = blocks[j].rect.offsetBy(dx: 0, dy: blocks[j].shift)
                        return min(r.maxY, o.maxY) - max(r.minY, o.minY) > min(r.height, o.height) * 0.5
                    }) { below.append(k); grew = true }
                }
            }
            // The text just over what moves, and under it, in its column or on its rows, goes along (C2): left where it is,
            // there would be a hole between them. When that can't be, what is under the text alone.
            func along(_ list: [Int]) -> [Int] {
                let spots = blocks.map { $0.rect.offsetBy(dx: 0, dy: $0.shift) }
                var list = list, next = 0
                var left = blocks.indices.filter { $0 != b && !list.contains($0) && spots[$0].minY >= block.rect.maxY - 1 }
                while next < list.count {
                    let j = list[next], o = spots[j]
                    next += 1
                    left.removeAll { k in
                        let r = spots[k]
                        let row = min(r.maxY, o.maxY) - max(r.minY, o.minY) > min(r.height, o.height) * 0.5
                        let gap = max(r.minY - o.maxY, o.minY - r.maxY)
                        guard row || min(r.maxX, o.maxX) - max(r.minX, o.minX) > 0 && gap < max(blocks[k].size, blocks[j].size) * 4 else { return false }
                        list.append(k)
                        return true
                    }
                }
                return list
            }
            func room(for list: [Int], wanted: CGFloat) -> CGFloat? {
                let lowest = list.map { blocks[$0].rect.maxY + blocks[$0].shift }.max() ?? block.rect.maxY
                // As much as the page has left: the rest is made up by a slightly smaller size.
                let extra = min(wanted, (bottomLimit - lowest).rounded(.down))
                guard extra > 1 else { return nil }
                // Empty from the block down to where the lowest moved text will end.
                let room = CGRect(x: band.0, y: block.rect.maxY + 1, width: band.1 - band.0, height: lowest + extra - block.rect.maxY - 1)
                // Nothing that moves ends on what the page draws, nor do the block's own new lines: each sweeps down by as
                // much over room that must be free of drawing (a table's line under its last row, a box under a label). The
                // page's drawing doesn't move with the text. On a photo behind the text anything goes.
                let crossed = !keepsOffDrawing ? nil : ([b] + list).first { k in
                    let r = blocks[k].rect.offsetBy(dx: 0, dy: blocks[k].keep ? blocks[k].shift : 0)
                    return drawing(in: [CGRect(x: r.minX, y: r.maxY, width: r.width, height: extra)], ground: start[k], on: background, skip: text) != nil
                }
                #if DEBUG
                if ProcessInfo.processInfo.environment["RONDELLE_LAYOUT_TRACE"] != nil {
                    let ink = background.ink(in: room, threshold: picture ? 30 : 20)
                    fputs("flusso-sposta: y\(Int(block.rect.minY)) +\(Int(extra)) stanza x\(Int(room.minX)) y\(Int(room.minY)) w\(Int(room.width)) h\(Int(room.height)) inchiostro \(ink.map { "x\(Int($0.rect.minX)) y\(Int($0.rect.minY)) w\(Int($0.rect.width)) h\(Int($0.rect.height))" } ?? "no") carta \(background.mostlyPaper(room)) sotto \(list.count) linee \(crossed.map { "«\(blocks[$0].text.prefix(20))» y\(Int(blocks[$0].rect.minY))" } ?? "no") «\(block.text.prefix(30))»\n", stderr)
                }
                #endif
                guard crossed == nil else { return nil }
                // Nor does it leave the box it is in, however light its colour (C2).
                if !reflowOff, !picture, ([b] + list).contains(where: { k in
                    let r = blocks[k].rect.offsetBy(dx: 0, dy: blocks[k].keep ? blocks[k].shift : 0)
                    return leavesGround(CGRect(x: r.minX, y: r.maxY, width: r.width, height: extra), of: start[k], on: background)
                }) { return nil }
                // On a picture the letters are gone from the pixels and what is left is its background (a photo behind
                // slides): only text kept in it stops the move. On a drawn page anything drawn there does.
                if picture {
                    guard !list.contains(where: { blocks[$0].keep || blocks[$0].opened }) else { return nil }
                    // On the page's own paper, what is drawn in the way (an icon, a pill) stays where it is: the text
                    // doesn't move onto it, nor off the pill it sits on.
                    guard room.height <= 1 || !background.mostlyPaper(room) || background.ink(in: room, threshold: 30) == nil else { return nil }
                    guard !list.contains(where: { k in background.box(blocks[k].rect).map { PageBitmap.distance(background.paper($0), background.pagePaper) > 30 } ?? false }) else { return nil }
                } else {
                    guard room.height <= 1 || background.ink(in: room, threshold: 20) == nil else { return nil }
                }
                return extra
            }
            var given: CGFloat?
            if !off(.follow), !picture, !below.isEmpty, blocks.count <= 400, case let all = along(below), all.count > below.count, let extra = room(for: all, wanted: extra) {
                // (Not onto text that stays.)
                let free = !blocks.indices.contains { k in
                    guard k != b, !all.contains(k) else { return false }
                    let r = blocks[k].rect.offsetBy(dx: 0, dy: blocks[k].shift).insetBy(dx: 0, dy: 1)
                    return all.contains { j in
                        let o = blocks[j].rect.offsetBy(dx: 0, dy: blocks[j].shift)
                        return !o.intersects(r) && CGRect(x: o.minX, y: o.minY, width: o.width, height: o.height + extra).intersects(r)
                    }
                }
                if free { below = all; given = extra }
            }
            guard let extra = given ?? room(for: below, wanted: extra) else { continue }
            blocks[b].rect.size.height += extra
            blocks[b].room = max(blocks[b].room, blocks[b].rect.height)
            for k in below {
                if blocks[k].keep { blocks[k].shift += extra; continue }
                blocks[k].rect.origin.y += extra
                blocks[k].lineRects = blocks[k].lineRects.map { $0.offsetBy(dx: 0, dy: extra) }
            }
        }
    }

    private static func string(_ text: String, in block: Block, face: NSFont, size: CGFloat, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        guard block.embedded != nil else { return NSAttributedString(string: text, attributes: attributes) }
        let extra = block.extra.map { CTFontCreateWithGraphicsFont($0.font, size, nil, nil) as NSFont }
        return EmbeddedFonts.styled(text, font: face, extra: extra, first: block.extra?.first ?? [], fallback: installedFont(for: block, size: size), attributes: attributes)
    }

    /// How wide a single line may grow when it goes on to more lines: to the end of its column or box.
    private static func wrapping(_ block: Block) -> CGFloat {
        max(block.rect.width, min(block.limit, max(block.column, block.rect.maxX)) - block.rect.minX)
    }

    /// How tall the text is in the block's width at the original size and spacing (a single line that fits its
    /// line, a little smaller if need be, needs no more). Never narrower than its longest word: a word isn't cut
    /// between two letters to make it taller.
    private static func needed(_ text: String, in block: Block) -> CGFloat {
        if block.lines == 1 {
            let least = block.size * (block.own ? 0.9 : 0.84)
            let face = font(for: block, size: least)
            let width = max(block.limit - block.rect.minX, block.rect.width)
            let line = NSMutableAttributedString(attributedString: string(text, in: block, face: face, size: least, attributes: [.font: face]))
            if block.places.contains(where: \.part) { addLinkStyles(line, in: block, size: least) }
            if line.size().width <= width { return block.rect.height }
        }
        let style = NSMutableParagraphStyle()
        style.alignment = block.alignment
        style.firstLineHeadIndent = block.firstIndent
        style.headIndent = block.headIndent
        style.minimumLineHeight = block.leading
        style.maximumLineHeight = block.leading
        let face = font(for: block, size: block.size)
        let storage = NSTextStorage(attributedString: string(text, in: block, face: face, size: block.size, attributes: [.font: face, .paragraphStyle: style]))
        addLinkStyles(storage, in: block, size: block.size)
        let manager = NSLayoutManager()
        // Lines as far apart as the page's: the space between lines an installed font asks for doesn't count (C2).
        if block.substitute != nil { manager.usesFontLeading = false }
        var width = block.lines == 1 ? wrapping(block) : block.rect.width + 1
        if keepsOffDrawing {
            let longest = text.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.map { self.string(String($0), in: block, face: face, size: block.size, attributes: [.font: face]).size().width }.max() ?? 0
            width = max(width, longest.rounded(.up) + 1)
        }
        let container = NSTextContainer(size: CGSize(width: width, height: 100_000))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        // The last line needs only its own height, not a whole line's spacing below it.
        return manager.usedRect(for: container).height - max(0, block.leading - block.lineRects[0].height)
    }

    /// Text left as it was (figures, names, turned labels): the original page's own drawing of it, as a fine
    /// picture, so that its letters, place and angle don't change. Each line brings its own letters only (see
    /// `keptCrops`); text not seen on the page and objects set in a line draw nothing.
    private static func drawKept(_ page: CGPDFPage, size: CGSize, blocks: [Block], original: [Block], on pdf: CGContext) {
        let kept = keptCrops(blocks, original: original)
        // The signs opening translated lines, as the page draws them, where their text now is (A2). Whole: a kept
        // line's cut-out leaves the translated lines' letters out, the sign with them.
        let signs = blocks.indices.filter { !blocks[$0].keep }.compactMap { b in
            original[b].sign.map { KeptCrop(block: b, rect: $0, holes: [], shift: blocks[b].rect.minY - original[b].rect.minY) }
        }
        for crop in kept + signs {
            let r = crop.rect, shift = crop.shift
            let scale = min(6, 3000 / max(r.width, r.height, 1))
            let w = Int((r.width * scale).rounded(.up)), h = Int((r.height * scale).rounded(.up))
            guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: -r.minX, y: -(size.height - r.maxY))
            // Each hole in turn: what is drawn is inside the cut-out and outside every one of them.
            for hole in crop.holes {
                ctx.addRect(CGRect(x: r.minX - 2, y: size.height - r.maxY - 2, width: r.width + 4, height: r.height + 4))
                ctx.addRect(CGRect(x: hole.minX, y: size.height - hole.maxY, width: hole.width, height: hole.height))
                ctx.clip(using: .evenOdd)
            }
            ctx.concatenate(page.getDrawingTransform(.cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
            ctx.drawPDFPage(page)
            guard let image = ctx.makeImage() else { continue }
            // With its section's size (C2): smaller towards its line's start.
            let k = blocks[crop.block].keep ? blocks[crop.block].keepScale : 1
            let at = CGPoint(x: original[crop.block].rect.minX, y: original[crop.block].rect.minY + original[crop.block].rect.height * 0.78)
            let (x, y) = (at.x + (r.minX - at.x) * k, at.y + (r.minY - at.y) * k)
            pdf.draw(image, in: CGRect(x: x, y: size.height - y - shift - CGFloat(h) / scale * k, width: CGFloat(w) / scale * k, height: CGFloat(h) / scale * k))
        }
    }

    /// The page as a picture, the replaced lines' letters painted out (kept text and figures stay in its pixels).
    private static func paintedOver(_ page: CGPDFPage, size: CGSize, blocks: [Block]) -> PageBitmap? {
        guard let rendered = PDFOps.render(page, dpi: pictureDPI), let bitmap = PageBitmap(rendered, pageWidth: size.width) else { return nil }
        // Top to bottom: a line's edges are read after the line above it is gone.
        #if DEBUG
        if ProcessInfo.processInfo.environment["RONDELLE_OLD"] != nil {
            for rect in blocks.filter({ !$0.keep }).flatMap({ $0.inkRects.isEmpty ? $0.lineRects : $0.inkRects }).sorted(by: { $0.minY < $1.minY }) { bitmap.eraseLine(rect) }
            return bitmap
        }
        #endif
        for block in blocks.filter({ !$0.keep }).sorted(by: { $0.rect.minY < $1.rect.minY }) {
            bitmap.erase(block.inkRects.isEmpty ? block.lineRects : block.inkRects, letter: block.color)
        }
        return bitmap
    }

    // MARK: Text in its box

    static func font(for block: Block, size: CGFloat) -> NSFont {
        let installed = installedFont(for: block, size: size)
        guard let program = block.embedded else { return installed }
        // The document's own letters; what they lack comes from the closest font on this Mac.
        let cascade = CTFontDescriptorCreateWithAttributes([kCTFontCascadeListAttribute: [CTFontCopyFontDescriptor(installed)]] as CFDictionary)
        return CTFontCreateWithGraphicsFont(program, size, nil, cascade) as NSFont
    }

    private static func installedFont(for block: Block, size: CGFloat) -> NSFont {
        // The one font the document's family is set in (C2).
        if let s = block.substitute, let font = NSFont(name: s.face, size: size * s.scale) { return font }
        // For the letters the document's font lacks: the installed font most like it, its small letters as tall.
        if let program = block.embedded, !fontsOff, let near = EmbeddedFonts.closest(to: program, name: block.pdfFont, size: size) { return near }
        let manager = NSFontManager.shared
        var traits: NSFontTraitMask = []
        if block.bold { traits.insert(.boldFontMask) }
        if block.italic { traits.insert(.italicFontMask) }
        // The PDF's own font if this Mac has it (fonts embedded in a PDF often hold only the letters it used).
        if let font = block.font, let installed = NSFont(name: cleanName(font.fontName), size: size), installed.fontName == cleanName(font.fontName) {
            return installed
        }
        let weight = block.bold ? 9 : 5
        if let font = manager.font(withFamily: block.family, traits: traits, weight: weight, size: size) { return font }
        let serif = block.font?.fontDescriptor.symbolicTraits.contains(.classModernSerifs) == true
            || ["times", "serif", "garamond", "georgia", "roman", "cambria", "book"].contains { block.family.lowercased().contains($0) }
        if let font = manager.font(withFamily: serif ? "Times New Roman" : "Helvetica", traits: traits, weight: weight, size: size) { return font }
        return NSFont.systemFont(ofSize: size, weight: block.bold ? .bold : .regular)
    }

    private static func cleanName(_ name: String) -> String {
        name.count > 7 && name[name.index(name.startIndex, offsetBy: 6)] == "+" ? String(name.dropFirst(7)) : name
    }

    /// Text laid out where the original was: the same size if it fits, otherwise a little smaller (down to 60 %),
    /// its first line on the original's baseline.
    struct Laid {
        let manager: NSLayoutManager
        let storage: NSTextStorage
        let container: NSTextContainer
        let origin: CGPoint
        let used: CGRect
        var scale: CGFloat = 1
    }

    static func laidOut(_ text: String, in block: Block) -> Laid {
        let single = block.lines == 1
        let bounded = block.bottomLimit < .infinity || block.rightLimit < .infinity
        let room = block.rightLimit - block.rect.minX
        let width = min(single ? max(block.limit - block.rect.minX, block.rect.width) : block.rect.width + 1, max(room, block.size))
        let wrapWidth = min(wrapping(block), max(room, block.size * 4))
        // First a little smaller in the original's room, then down to 60 % with the room below it as well. A single
        // line that doesn't fit its line goes on to more lines inside its column before getting much smaller.
        let tight = block.rect.height + block.leading * 0.35
        var tries: [(scale: CGFloat, height: CGFloat, wrap: Bool)] = stride(from: 1.0, through: 0.879, by: -0.04).map { ($0, tight, !single) }
        if !single {
            tries += stride(from: 1.0, through: 0.599, by: -0.04).map { ($0, max(block.room, tight), true) }
        } else {
            tries.append((0.84, tight, false))
            if block.alignment != .right, !block.boxed, block.leader == nil { tries += stride(from: 1.0, through: 0.719, by: -0.04).map { ($0, max(block.room, tight), true) } }
            tries += stride(from: 0.8, through: 0.599, by: -0.04).map { ($0, tight, false) }
        }
        // With its section (C2): the section's size, on as many lines as it takes; smaller only for a word too long.
        if block.fixed > 0 {
            let wraps = !single || block.alignment != .right
            tries = single ? [(block.fixed, tight, false)] : []
            if wraps { tries.append((block.fixed, 100_000, true)) }
            tries += stride(from: block.fixed - 0.04, through: 0.499, by: -0.04).map { ($0, 100_000, wraps) }
        }
        // Kept off other text: smaller still, down to half, before touching it.
        if bounded { tries += stride(from: 0.8, through: 0.499, by: -0.04).map { ($0, max(block.room, tight), !single || (block.alignment != .right && block.leader == nil)) } }
        tries = tries.filter { $0.scale <= block.cap + 0.001 }.isEmpty ? [tries.last!] : tries.filter { $0.scale <= block.cap + 0.001 }
        for (n, attempt) in tries.enumerated() {
            let scale = attempt.scale
            let wrapped = single && attempt.wrap
            let size = block.size * scale
            let style = NSMutableParagraphStyle()
            style.alignment = block.alignment
            style.firstLineHeadIndent = block.firstIndent
            style.headIndent = block.headIndent
            if !single || wrapped {
                style.minimumLineHeight = block.leading * scale
                style.maximumLineHeight = block.leading * scale
            }
            let face = font(for: block, size: size)
            // A contents entry's page number ends where the page has it (A1).
            if let leader = block.leader { style.tabStops = [NSTextTab(textAlignment: .right, location: leader.end - block.rect.minX)] }
            var attributes: [NSAttributedString.Key: Any] = [.font: face, .foregroundColor: block.color ?? .black, .paragraphStyle: style]
            // (Outlined in its own colour: a lighter weight as thick as the page's.)
            if let t = block.substitute?.thicken, t > 0, face.fontName == block.substitute?.face { attributes[.strokeWidth] = -t }
            if block.underline { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            let storage = NSTextStorage(attributedString: string(text, in: block, face: face, size: size, attributes: attributes))
            addLinkStyles(storage, in: block, size: size)
            if let leader = block.leader { storage.append(tail(leader, in: block, attributes: attributes)) }
            let manager = NSLayoutManager()
            if block.substitute != nil { manager.usesFontLeading = false }
            let container = NSTextContainer(size: CGSize(width: wrapped ? wrapWidth : single && block.alignment == .left ? 100_000 : width, height: 100_000))
            container.lineFragmentPadding = 0
            manager.addTextContainer(container)
            storage.addLayoutManager(manager)
            manager.ensureLayout(for: container)
            if let leader = block.leader { fillLeader(leader, storage: storage, manager: manager, container: container, block: block) }
            let used = manager.usedRect(for: container)
            // (From the container's left: a first line set in after a sign counts its indent.)
            let fits = wrapped ? used.height <= attempt.height : single ? max(used.width, used.maxX) <= width + 0.5 : used.height <= attempt.height
            // A word cut between two letters («Bianc/o») doesn't fit: smaller, until its longest word fits a line.
            if fits, keepsOffDrawing, n < tries.count - 1, !single || wrapped, brokenWord(manager, in: container, places: block.places) != nil { continue }
            if fits || n == tries.count - 1 {
                let laid = placed(block, manager: manager, storage: storage, container: container, used: used, size: size, scale: scale)
                if bounded, n < tries.count - 1,
                   drawnLines(laid, size: size).contains(where: { $0.maxY > block.bottomLimit + 0.5 || $0.maxX > block.rightLimit + 0.5 }) { continue }
                return laid
            }
        }
        fatalError("unreachable: the last try always returns")
    }

    /// A contents entry's page number after its translation (A1), at the original size whatever the entry's: at a
    /// tab that ends it where the page has it. With the number set apart on the row, nothing at the tab: the leader
    /// alone goes up to where the page's ended.
    private static func tail(_ leader: Leader, in block: Block, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let face = font(for: block, size: block.size)
        var plain = attributes
        plain[.font] = face
        plain[.underlineStyle] = nil
        return string("\t" + (leader.number ?? "\u{200B}"), in: block, face: face, size: block.size, attributes: plain)
    }

    /// The leader's dots put in the room the tab leaves on the entry's last line, as many as fit before the number.
    private static func fillLeader(_ leader: Leader, storage: NSTextStorage, manager: NSLayoutManager, container: NSTextContainer, block: Block) {
        let tab = (storage.string as NSString).range(of: "\t", options: .backwards)
        guard tab.location != NSNotFound, tab.location > 0 else { return }
        let g = manager.glyphIndexForCharacter(at: tab.location)
        guard g + 1 < manager.numberOfGlyphs else { return }
        var line = NSRange()
        _ = manager.lineFragmentRect(forGlyphAt: g, effectiveRange: &line)
        // (The number pushed onto another line: the entry doesn't fit, and is laid out smaller.)
        guard NSLocationInRange(g + 1, line) else { return }
        let room = manager.location(forGlyphAt: g + 1).x - manager.location(forGlyphAt: g).x
        let face = font(for: block, size: block.size)
        func width(_ s: String) -> CGFloat { string(s, in: block, face: face, size: block.size, attributes: [.font: face]).size().width }
        let space = width(" ")
        let after = leader.number == nil ? 0 : leader.gap ? space : space * 0.3
        let spaced = leader.dot.hasSuffix(" ")
        let count = Int((room - after - (spaced ? space : 0)) / max(width(leader.dot), 0.1))
        guard count >= 2 else { return }
        let dots = (spaced ? " " : "") + String(repeating: leader.dot, count: count)
        storage.insert(string(dots, in: block, face: face, size: block.size, attributes: storage.attributes(at: tab.location, effectiveRange: nil)), at: tab.location)
        manager.ensureLayout(for: container)
    }

    private static func placed(_ block: Block, manager: NSLayoutManager, storage: NSTextStorage, container: NSTextContainer, used: CGRect,
                               size: CGFloat, scale: CGFloat) -> Laid {
        do {
            do {
                // The first line's baseline where the original's was.
                let baseline = Self.baseline(of: block.lineRects[0], in: block)
                var firstBaseline: CGFloat = used.minY + size
                if manager.numberOfGlyphs > 0 {
                    let fragment = manager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
                    firstBaseline = fragment.minY + manager.location(forGlyphAt: 0).y
                }
                return Laid(manager: manager, storage: storage, container: container, origin: CGPoint(x: block.rect.minX, y: baseline - firstBaseline), used: used, scale: scale)
            }
        }
    }

    /// The first word a layout cuts between two letters (a word wider than its line), as «start/end»; nil if none.
    /// (Not inside an address, which is cut anywhere, as the page may have it.)
    static func brokenWord(_ manager: NSLayoutManager, in container: NSTextContainer, places: [PDFLinks.Place] = []) -> String? {
        guard let text = manager.textStorage?.string as NSString?, text.length > 1 else { return nil }
        let addresses = characters(places.filter(\.fixed), in: text as String)
        func wordy(_ unit: unichar) -> Bool { Unicode.Scalar(unit).map { CharacterSet.alphanumerics.contains($0) } ?? false }
        var found: String?
        manager.enumerateLineFragments(forGlyphRange: manager.glyphRange(for: container)) { _, _, _, glyphs, stop in
            let chars = manager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            let end = chars.location + chars.length
            guard chars.length > 0, end < text.length, wordy(text.character(at: end - 1)), wordy(text.character(at: end)),
                  !addresses.contains(where: { NSLocationInRange(end - 1, $0) && NSLocationInRange(end, $0) && !text.substring(with: $0).contains(" ") }) else { return }
            var start = end - 1, stop2 = end
            while start > chars.location, wordy(text.character(at: start - 1)) { start -= 1 }
            while stop2 < text.length, wordy(text.character(at: stop2)) { stop2 += 1 }
            found = text.substring(with: NSRange(location: start, length: end - start)) + "/" + text.substring(with: NSRange(location: end, length: stop2 - end))
            stop.pointee = true
        }
        return found
    }

    /// Where each line of laid-out text is drawn: from its capitals' top to its descenders, as wide as its letters.
    static func drawnLines(_ laid: Laid, size: CGFloat) -> [CGRect] {
        var lines: [CGRect] = []
        let m = laid.manager
        m.enumerateLineFragments(forGlyphRange: m.glyphRange(for: laid.container)) { rect, used, _, glyphs, _ in
            guard used.width > 0.5 else { return }
            let baseline = rect.minY + m.location(forGlyphAt: glyphs.location).y + laid.origin.y
            lines.append(CGRect(x: used.minX + laid.origin.x, y: baseline - size * 0.72, width: used.width, height: size * 0.92))
        }
        return lines
    }

    private static func draw(_ text: String, in block: Block) {
        let laid = laidOut(text, in: block)
        let range = laid.manager.glyphRange(for: laid.container)
        laid.manager.drawBackground(forGlyphRange: range, at: laid.origin)
        laid.manager.drawGlyphs(forGlyphRange: range, at: laid.origin)
    }
}
