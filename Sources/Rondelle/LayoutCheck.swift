#if DEBUG
import AppKit
import NaturalLanguage

/// «Traduci» with the layout kept, measured (`RONDELLE_LAYOUT_CHECK=1`, test builds only): for each page, translated
/// text over other text, text past its column, box or page, letters left in the picture, stains where letters were
/// painted out, text drawn much smaller than the original, the original's letters put back under the translation.
/// One line per defect on stderr, then the totals.
enum LayoutCheck {
    static let on = ProcessInfo.processInfo.environment["RONDELLE_LAYOUT_CHECK"] != nil
    private static var totals: [String: Int] = [:]
    private static var document = ""
    /// Pages made pictures: each block's size drawn and its letters' size measured on the original, judged at the end
    /// against the document's usual ratio (the measure has its own bias; a line far from the others' ratio is wrong).
    private static var sizes: [(page: Int, rect: CGRect, drawn: CGFloat, measured: CGFloat, text: String)] = []
    /// The numbers of the translated blocks, as the original and as the translation write them, judged at the end
    /// over the whole document: a sentence shared out again over its blocks may move a number to the next one.
    private static var numbersIn: [String: [(page: Int, rect: CGRect, text: String)]] = [:]
    private static var numbersOut: [String: [(page: Int, rect: CGRect, text: String)]] = [:]

    /// The link annotations (page and index), where they are, and those written again; the texts of the blocks, to look
    /// for the links' texts in the translation (C1).
    private static var annotations: [(page: Int, index: Int, rect: CGRect, target: String)] = []
    private static var written = Set<[Int]>()
    private static var fixedIn: [String: (count: Int, page: Int, rect: CGRect)] = [:]
    private static var outText = ""
    /// The language translated into (C2).
    static var target = ""

    /// The blocks translated: page, place, text, translation and the language translated from (C3), judged at the end.
    private static var languageBlocks: [(page: Int, rect: CGRect, text: String, out: String, from: String?)] = []
    static func languages(_ blocks: [(page: Int, rect: CGRect, text: String, out: String, from: String?)]) { languageBlocks = blocks }

    /// The translated blocks by their font family in the PDF and the family they are drawn in (C2).
    private static var families: [String: [String: [(page: Int, rect: CGRect, text: String)]]] = [:]

    static func linkWritten(_ page: Int, _ index: Int, on: Int, rect: CGRect) { written.insert([page, index]) }

    /// The document's links before they are written, and the text that must come back as it is.
    static func links(_ pages: [PDFLayoutTranslate.PageText], translations: [String]) {
        annotations = pages.enumerated().flatMap { p, page in
            page.links.enumerated().map { n, l in (p, n, l.rects.first ?? .zero, "\(l.target)") }
        }
        written = []
        fixedIn = [:]
        let tight = { (s: String) in s.filter { !$0.isWhitespace } }
        for (p, page) in pages.enumerated() {
            for b in page.blocks {
                let t = Array(b.text)
                for r in PDFLinks.fixed(b) { fixedIn[tight(String(t[r])), default: (0, p, b.rect)].count += 1 }
            }
        }
        outText = translations.map(tight).joined(separator: "\n")
    }

    static func begin(_ name: String) {
        document = name
        totals = ["sovrapposto": 0, "fuori": 0, "resti": 0, "macchie": 0, "piccolo": 0, "dimensione": 0, "spezzato": 0, "doppio": 0, "unito": 0, "disegno": 0, "acapo": 0,
                  "contrasto": 0, "fusione": 0, "dato": 0, "numeri": 0, "indice": 0, "segno": 0, "pezzi": 0, "font": 0, "link": 0, "fontmisto": 0,
                  "misura": 0, "vuoto": 0, "riquadro": 0, "maiuscole": 0, "mesi": 0, "colonna": 0, "ritaglio": 0, "stile": 0, "alta": 0, "lingua": 0]
        families = [:]
    }

    static func end() {
        let ratios = sizes.map { $0.drawn / $0.measured }.sorted()
        if !ratios.isEmpty {
            let usual = ratios[ratios.count / 2]
            for s in sizes where s.drawn / s.measured < usual * 0.8 || s.drawn / s.measured > usual * 1.25 {
                report(s.page, "dimensione", s.rect, "larghezza \(Int(s.drawn)) invece di \(Int(s.measured * usual)) «\(s.text)»")
            }
        }
        sizes = []
        // Numbers written otherwise than the original («3.97» → «3,97»), changed, missing or added (N3).
        for n in Set(numbersIn.keys).union(numbersOut.keys).sorted() {
            let a = numbersIn[n] ?? [], b = numbersOut[n] ?? []
            for s in a.dropFirst(b.count) { report(s.page, "numeri", s.rect, "manca «\(n)» «\(s.text)»") }
            for s in b.dropFirst(a.count) { report(s.page, "numeri", s.rect, "in più «\(n)» «\(s.text)»") }
        }
        numbersIn = [:]
        numbersOut = [:]
        // A link's text not as written in the translation, and an annotation not written again (C1).
        for (text, s) in fixedIn.sorted(by: { $0.key < $1.key }) where outText.components(separatedBy: text).count - 1 < s.count {
            report(s.page, "link", s.rect, "testo «\(short(text))» \(outText.components(separatedBy: text).count - 1) volte invece di \(s.count)")
        }
        for a in annotations where !written.contains([a.page, a.index]) { report(a.page, "link", a.rect, "annotazione persa \(a.target.prefix(80))") }
        annotations = []
        // Blocks the page has in one font, drawn in more than one: those in the less used (C2).
        for (family, drawn) in families.sorted(by: { $0.key < $1.key }) where drawn.count > 1 {
            let most = drawn.max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }!.key
            for (other, blocks) in drawn.sorted(by: { $0.key < $1.key }) where other != most {
                for b in blocks { report(b.page, "fontmisto", b.rect, "\(family) in \(other) invece che in \(most) «\(b.text)»") }
            }
        }
        families = [:]
        // A block that the recognizer, reading it alone, finds clearly in one language: translated from another, or
        // already in the target language and changed (C3).
        let recognizer = NLLanguageRecognizer()
        let letters = Int(ProcessInfo.processInfo.environment["RONDELLE_C3_CHECK"] ?? "") ?? 80
        for b in languageBlocks where b.out != b.text && SourceLanguages.letterCount(b.text, upTo: letters) >= letters {
            recognizer.reset()
            recognizer.processString(b.text)
            guard let (language, share) = recognizer.languageHypotheses(withMaximum: 1).first, share >= 0.95 else { continue }
            if language.rawValue == target {
                report(b.page, "lingua", b.rect, "già in \(target), cambiato «\(short(b.text))»")
            } else if let from = b.from, from != language.rawValue {
                report(b.page, "lingua", b.rect, "tradotto da \(from), ma è \(language.rawValue) «\(short(b.text))»")
            }
        }
        languageBlocks = []
        let list = totals.keys.sorted().map { "\($0)=\(totals[$0]!)" }.joined(separator: " ")
        fputs("CHECK-TOTALE\t\(document)\t\(list)\n", stderr)
    }

    private static func report(_ page: Int, _ kind: String, _ rect: CGRect, _ detail: String) {
        totals[kind, default: 0] += 1
        fputs("CHECK\t\(document)\tp\(page + 1)\t\(kind)\tx\(Int(rect.minX)) y\(Int(rect.minY)) w\(Int(rect.width)) h\(Int(rect.height))\t\(detail)\n", stderr)
    }

    /// A page drawn again as it is although it blends or fades something the redraw paints plainly (a blend mode, a
    /// faded group drawn object by object): its colours, or shapes the original hides, change.
    static func blend(_ index: Int, size: CGSize, missed: [String]) {
        guard !missed.isEmpty else { return }
        let counts = Dictionary(grouping: missed, by: { $0 }).map { "\($0.key)×\($0.value.count)" }.sorted().joined(separator: " ")
        report(index, "fusione", CGRect(origin: .zero, size: size), counts)
    }

    private static func short(_ s: String) -> String { String(s.replacingOccurrences(of: "\n", with: " ").prefix(40)) }

    /// The page as it will be written: `blocks` laid out with `texts`, over `background` (the page without the
    /// replaced text). `original` is the page's own picture at the same resolution, for a page made a picture.
    /// `source` has the blocks where the original page has them.
    static func page(_ index: Int, blocks: [PDFLayoutTranslate.Block], texts: [String], source: [PDFLayoutTranslate.Block], size: CGSize, picture: Bool,
                     background: PageBitmap?, original: PageBitmap?) {
        // What is drawn: each line's letters, by block.
        var drawn: [[CGRect]] = []
        var before: [[CGRect]] = []
        var scales = [CGFloat](repeating: 1, count: blocks.count)
        for (b, block) in blocks.enumerated() {
            let shrunk = PDFLayoutTranslate.keptLetters(block)
            before.append(shrunk)
            if block.keep {
                drawn.append(shrunk.map { $0.offsetBy(dx: 0, dy: block.shift) })
                continue
            }
            // A block starting mid-sentence, translated without the start of its sentence.
            // (An item after a sign may start in lower case.)
            // (Not where the translation leaves the text as it was, which is written again: C2.)
            if !block.again, PDFLayoutTranslate.startsLowercase(block.text), !block.continued, block.sign == nil, !block.redraw {
                report(index, "spezzato", block.rect, "«\(short(block.text))» → «\(short(texts[b]))»")
            }
            // Lines or a row's cells that are items of their own (a legend's lines, a table's labels or cells),
            // joined and translated as one sentence. Lines joined far apart are only traced.
            for why in block.joinedApart where !block.again {
                if why.hasPrefix("largo") { fputs("unione-larga\t\(document)\tp\(index + 1)\t\(why)\n", stderr) } else { report(index, "unito", block.rect, why) }
            }
            // Text the original doesn't show (under a picture or a shape), translated and written over it.
            if let v = block.shows, v < PDFLayoutTranslate.showsLeast {
                report(index, "nascosto", block.rect, "\(String(format: "%.3f", v)) «\(short(block.text))»")
            }
            // A datum (a value, a measure: no word) translated, which only changes its numbers' writing (N1).
            if PDFLayoutTranslate.datum(block.text), !block.redraw, !block.again {
                report(index, "dato", block.rect, "«\(short(block.text))» → «\(short(texts[b]))»")
            }
            // A text all in capitals that isn't any more, and a month written in full, or in the other language, where
            // the page has it short (C2).
            if WrittenForm.capitals(block.text, outside: PDFLinks.fixed(block)),
               !WrittenForm.capitals(texts[b], outside: block.places.filter(\.fixed).map(\.range)), texts[b].contains(where: \.isLowercase) {
                report(index, "maiuscole", block.rect, "«\(short(block.text))» → «\(short(texts[b]))»")
            }
            if WrittenForm.months(as: block.text, in: texts[b], to: target) != texts[b] {
                report(index, "mesi", block.rect, "«\(short(block.text))» → «\(short(texts[b]))»")
            }
            // A part in bold or italic on the page, whose place in the translation is sure, drawn as the rest (C2).
            if !picture, !block.again {
                for p in StyledParts.spans(block, texts[b]) where !block.places.contains(where: { ($0.fixed || $0.part) && $0.style != nil && $0.range.overlaps(p.range) }) {
                    let t = Array(texts[b])
                    report(index, "stile", block.rect, "\(p.piece.font) «\(short(String(t[p.range])))» in «\(short(texts[b]))»")
                }
            }
            // A formula editor's line with words, in a box several times its letters' height (C2).
            if !picture, block.tall, block.text.range(of: "\u{FFFC}") == nil, block.lineRects[0].height > block.size * 1.9 {
                report(index, "alta", block.rect, "«\(short(block.text))»")
            }
            // A contents entry's leader sent to the translator (A1), a line's opening sign too (A2), a colour that
            // isn't the one most of the first line's letters have (A3).
            if !block.again, block.text.range(of: #"(\.\s?){4,}"#, options: .regularExpression) != nil || texts[b].range(of: #"(\.\s?){4,}"#, options: .regularExpression) != nil {
                report(index, "indice", block.rect, "«\(short(block.text))» → «\(short(texts[b]))»")
            }
            if !picture, !block.again, PDFLayoutTranslate.signWord(block.text) != nil, block.lineRects[0].height <= block.size * 1.9, !block.flat {
                report(index, "segno", block.rect, "«\(short(block.text))» → «\(short(texts[b]))»")
            }
            if let most = block.letterColor, most != PDFLayoutTranslate.colorKey(block.color) {
                report(index, "pezzi", block.rect, "colore \(PDFLayoutTranslate.colorKey(block.color)) invece di \(most) «\(short(block.text))»")
            }
            // Set in an installed font although the PDF carries its own (F1): a font not read, or one without the
            // text's letters.
            if !picture, block.fontUnused {
                report(index, "font", block.rect, "\(block.pdfFont) «\(short(block.text))»")
            }
            // The block's numbers, for the document's count (see `end`); a block whose own differ is traced.
            let (inside, outside) = (PDFLayoutTranslate.writtenNumbers(block.text), PDFLayoutTranslate.writtenNumbers(texts[b]))
            for n in inside { numbersIn[n, default: []].append((index, block.rect, short(block.text))) }
            for n in outside { numbersOut[n, default: []].append((index, block.rect, short(texts[b]))) }
            if inside != outside { fputs("numeri-blocco\t\(document)\tp\(index + 1)\t«\(short(block.text))» → «\(short(texts[b]))»\n", stderr) }
            let laid = PDFLayoutTranslate.laidOut(texts[b], in: block)
            scales[b] = laid.scale
            let lines = PDFLayoutTranslate.drawnLines(laid, size: block.size * laid.scale)
            drawn.append(lines)
            let all = lines.reduce(CGRect.null) { $0.union($1) }
            if laid.scale < 0.75 { report(index, "piccolo", all, "\(Int(laid.scale * 100))% «\(short(texts[b]))»") }
            if !picture { oneFont(index, block, laid, text: texts[b]) }
            // A word cut between two letters at a line's end («Bianc/o»).
            if let word = PDFLayoutTranslate.brokenWord(laid.manager, in: laid.container, places: block.places) {
                report(index, "acapo", all, "«\(word)» «\(short(texts[b]))»")
            }
            // Letters on what the page draws (a table's lines, a box's edge, a figure) where the original's weren't:
            // text grown or moved over the drawing.
            if let background {
                // Not where the original's letters were (what they already stood on). A page drawn again has none
                // of its text in it: only the letters' own height, so that a rule just under a line counts; a picture
                // keeps the text left as it was, around it too.
                let text = source.flatMap { $0.lineRects.map { picture ? $0.insetBy(dx: -1, dy: -1) : $0.insetBy(dx: 0, dy: $0.height * 0.15) } }
                if let (hit, n) = onDrawing(lines, own: source[b].rect, background: background, text: text) {
                    let moved = Int(block.rect.minY - source[b].rect.minY)
                    report(index, "disegno", hit, "\(n) px, spostato \(moved), largo \(Int(all.width)) su \(Int(source[b].rect.width)) «\(short(texts[b]))»")
                }
            }
            // Its room on the right: a single line up to what comes next on its row, more lines in their width.
            let right = (block.lines == 1 ? max(block.rect.maxX, block.limit) : block.rect.maxX) + 1.5
            if let past = lines.first(where: { $0.maxX > right || $0.maxX > size.width - 2 || $0.minX < 2 || $0.maxY > size.height - 2 || $0.minY < 2 }) {
                report(index, "fuori", past, "dx \(Int(past.maxX)) > \(Int(right)) «\(short(texts[b]))»")
            }
        }
        if !picture { section(index, blocks: blocks, texts: texts, source: source, drawn: drawn, scales: scales, background: background) }
        // Single lines past their column's end (C2).
        if !picture, let background {
            let placed = source.indices.map { b -> PDFLayoutTranslate.Block in var s = source[b]; s.keep = blocks[b].keep; return s }
            for list in SectionLayout.sections(placed, background: background) {
                for b in list where !blocks[b].keep && source[b].lines == 1 && list.contains(where: { $0 != b && abs(source[$0].rect.minX - source[b].rect.minX) < 3 }) {
                    let edge = SectionLayout.edge(of: b, in: list, source)
                    if let past = drawn[b].first(where: { $0.maxX > edge + 1.5 }) { report(index, "colonna", past, "dx \(Int(past.maxX)) > \(Int(edge)) «\(short(texts[b]))»") }
                }
            }
            for (b, block) in blocks.enumerated() where block.keep && !source[b].keep {
                report(index, "ritaglio", block.rect, "«\(short(block.text))»")
            }
        }
        // Over other text: two blocks' letters crossing where the original's didn't.
        for a in blocks.indices where !blocks[a].keep {
            for c in blocks.indices where c != a && (blocks[c].keep || c > a) {
                guard let hit = PDFLayoutTranslate.crossing(drawn[a], drawn[c]), PDFLayoutTranslate.crossing(before[a], before[c]) == nil else { continue }
                report(index, "sovrapposto", hit, "«\(short(texts[a]))» / «\(short(texts[c]))»")
            }
        }
        // The original under the translation: a kept line is put back as a cut-out of the original page, and a
        // replaced line's letters inside that cut-out are on the page twice, in both languages.
        if !picture {
            let crops = PDFLayoutTranslate.keptCrops(blocks, original: source)
            for b in blocks.indices where !blocks[b].keep {
                search: for line in source[b].lineRects {
                    let band = PDFLayoutTranslate.letters(line, of: source[b])
                    for crop in crops {
                        var left = [band.intersection(crop.rect)].filter { !$0.isNull }
                        for hole in crop.holes { left = left.flatMap { PDFLayoutTranslate.minus($0, hole) } }
                        guard left.contains(where: { $0.width > 3 && $0.height > band.height * 0.3 }) else { continue }
                        report(index, "doppio", band, "«\(short(blocks[b].text))» nel ritaglio di «\(short(blocks[crop.block].text))»")
                        break search
                    }
                }
            }
        }
        guard picture, let background, let original else { return }
        // A page made a picture: the size drawn against the letters' size measured again on the original's pixels
        // (a line given another line's size, a size snapped to the wrong one).
        for (b, block) in blocks.enumerated() where !block.keep {
            // The text's width at its size against its letters' width on the page.
            guard block.inkWidth > block.size * 1.5 else { continue }
            let drawnHeight = PDFLayoutTranslate.textWidth(block, size: block.size)
            let measured = [block.inkWidth]
            sizes.append((index, block.rect, drawnHeight, measured[measured.count / 2], short(texts[b])))
        }
        // Translated text drawn in a colour close to what it is drawn on (letters read as the paper, a title given
        // the ground's colour): hardly seen. The ground is the painted page's commonest colour under the lines.
        for (b, block) in blocks.enumerated() where !block.keep {
            guard let color = block.color?.usingColorSpace(.sRGB),
                  let box = background.box(block.lineRects.reduce(CGRect.null) { $0.union($1) }) else { continue }
            let c: PageBitmap.RGB = (Float(color.redComponent * 255), Float(color.greenComponent * 255), Float(color.blueComponent * 255))
            let ground = background.commonest(box)
            guard PageBitmap.distance(c, ground) < 40 else { continue }
            report(index, "contrasto", block.rect, "lettere \(Int(c.r)),\(Int(c.g)),\(Int(c.b)) fondo \(Int(ground.r)),\(Int(ground.g)),\(Int(ground.b)) «\(short(texts[b]))»")
        }
        let kept = blocks.filter(\.keep).flatMap(\.lineRects).compactMap { background.box($0.insetBy(dx: -3, dy: -3)) }
        let erased = blocks.filter { !$0.keep }.flatMap { $0.inkRects.isEmpty ? $0.lineRects : $0.inkRects }.compactMap { r -> PageBitmap.Box? in
            let pad = max(2, r.height * background.k * 0.16) / background.k
            return background.box(r.insetBy(dx: -pad * 1.4 - 2, dy: -pad - 2))
        }
        for block in blocks where !block.keep {
            for r in (block.inkRects.isEmpty ? block.lineRects : block.inkRects) {
                guard let box = background.eraseBox(r) else { continue }
                let (left, stain, expected, area) = residue(box, after: background, before: original, kept: kept, erased: erased)
                let where_ = CGRect(x: CGFloat(box.x0) / background.k, y: CGFloat(box.y0) / background.k,
                                    width: CGFloat(box.x1 - box.x0 + 1) / background.k, height: CGFloat(box.y1 - box.y0 + 1) / background.k)
                guard left + stain > expected + max(40, area / 60) else { continue }
                report(index, left > stain ? "resti" : "macchie", where_, "\(left)+\(stain) vs \(expected) su \(area) px «\(short(block.text))»")
            }
        }
    }

    /// What the page has alike and the translation doesn't (C2): texts of one size and style in a column at different
    /// sizes; a hole between two texts that followed each other; text out of the box it was in.
    private static func section(_ index: Int, blocks: [PDFLayoutTranslate.Block], texts: [String], source: [PDFLayoutTranslate.Block], drawn: [[CGRect]],
                                scales: [CGFloat], background: PageBitmap?) {
        // (In one section: two sections of a page may have two sizes.)
        var part: [Int: Int] = [:]
        if let background {
            let placed = source.indices.map { b -> PDFLayoutTranslate.Block in var s = source[b]; s.keep = blocks[b].keep; return s }
            for (n, list) in SectionLayout.sections(placed, background: background).enumerated() { for b in list { part[b] = n } }
        }
        let before = source.map(PDFLayoutTranslate.keptLetters)
        var roles: [String: [Int]] = [:]
        for (b, block) in source.enumerated() where !blocks[b].keep {
            roles["\(part[b] ?? -1) \(SectionLayout.role(block, parts: true))", default: []].append(b)
        }
        for (_, role) in roles where role.count > 1 {
            let counts = Dictionary(grouping: role) { Int((scales[$0] * 50).rounded()) }
            let most = counts.max { ($0.value.count, $0.key) < ($1.value.count, $1.key) }!.key
            for b in role where Int((scales[b] * 50).rounded()) != most {
                report(index, "misura", blocks[b].rect, "\(Int((scales[b] * 100).rounded()))% invece di \(most * 2)% (\(role.count)) «\(short(texts[b]))»")
            }
        }
        for b in blocks.indices {
            let reach = before[b].reduce(CGRect.null) { $0.union($1) }
            let next = blocks.indices.filter { c in
                c != b && (before[c].first?.minY ?? 0) >= reach.maxY - 1 && min(reach.maxX, source[c].rect.maxX) - max(reach.minX, source[c].rect.minX) > 0
            }.min { before[$0][0].minY < before[$1][0].minY }
            guard let c = next, let top = drawn[c].first?.minY, let bottom = drawn[b].map(\.maxY).max(), !blocks[b].keep else { continue }
            let was = before[c][0].minY - reach.maxY, now = top - bottom
            guard was < source[b].size * 3, now - was > source[b].leading * 0.7 else { continue }
            report(index, "vuoto", blocks[b].rect, "\(Int(now)) invece di \(Int(was)) «\(short(texts[b]))» / «\(short(texts[c]))»")
        }
        guard let background else { return }
        for b in blocks.indices {
            let all = drawn[b].reduce(CGRect.null) { $0.union($1) }
            guard !all.isNull, all.height > 2 else { continue }
            // (And past it too: a rule just under a title is on the title's ground.)
            let edges: [(at: CGFloat, past: CGFloat)] = [(all.maxY - 1, all.maxY + 2), (all.minY, all.minY - 3)]
            let strip = { (y: CGFloat) in CGRect(x: all.minX, y: y, width: all.width, height: 1) }
            guard let edge = edges.first(where: { [$0.at, $0.past].allSatisfy { PDFLayoutTranslate.leavesGround(strip($0), of: source[b].rect, on: background) } }) else { continue }
            let out = strip(edge.at)
            // (As the page has it.)
            if abs(blocks[b].rect.minY + blocks[b].shift - source[b].rect.minY) < 0.5, all.height < source[b].rect.height * 1.5 { continue }
            report(index, "riquadro", all, "y\(Int(out.minY)) spostato \(Int(blocks[b].rect.minY + blocks[b].shift - source[b].rect.minY)) «\(short(texts[b]))»")
        }
    }

    /// A block's letters all in one font family (C2), but for a link's text, which may have its own, and for signs the
    /// font lacks; and that family against the other blocks' the page has in the same font.
    private static func oneFont(_ index: Int, _ block: PDFLayoutTranslate.Block, _ laid: PDFLayoutTranslate.Laid, text: String) {
        let string = laid.storage.string as NSString
        let links = zip(block.places, PDFLayoutTranslate.characters(block.places, in: laid.storage.string)).filter { ($0.0.fixed || $0.0.part) && $0.0.style != nil }.map(\.1)
        func key(_ font: NSFont) -> String {
            if let s = block.substitute, font.familyName == s.family { return s.family }
            return DocumentFonts.parts(font.fontName).family
        }
        let face = PDFLayoutTranslate.font(for: block, size: block.size)
        let extra = block.extra.flatMap { CTFontCreateWithGraphicsFont($0.font, 12, nil, nil) as NSFont }
        var own: [String: String] = [:], linked: [[String: String]] = links.map { _ in [:] }
        laid.storage.enumerateAttribute(.font, in: NSRange(location: 0, length: string.length)) { value, range, _ in
            guard let font = value as? NSFont else { return }
            let name = font.fontName == face.fontName || font.fontName == extra?.fontName ? key(face) : key(font)
            string.enumerateSubstrings(in: range, options: .byComposedCharacterSequences) { piece, at, _, _ in
                guard let piece, let c = piece.unicodeScalars.first, !piece.allSatisfy(\.isWhitespace), c != "\u{FFFC}" else { return }
                guard DocumentFonts.counts(c) else {
                    if name != key(face) { fputs("fontmisto-segno\t\(document)\tp\(index + 1)\t\(piece)\t\(font.fontName)\t«\(short(text))»\n", stderr) }
                    return
                }
                if let k = links.firstIndex(where: { NSLocationInRange(at.location, $0) }) { linked[k][name, default: ""] += piece } else { own[name, default: ""] += piece }
            }
        }
        for part in [own] + linked where part.count > 1 {
            let most = part.max { ($0.value.count, $1.key) < ($1.value.count, $0.key) }!.key
            let other = part.filter { $0.key != most }.sorted { $0.key < $1.key }.map { "«\($0.value.prefix(12))» in \($0.key)" }.joined(separator: " ")
            report(index, "fontmisto", block.rect, "\(most): \(other) «\(short(text))»")
        }
        guard let most = own.max(by: { ($0.value.count, $1.key) < ($1.value.count, $0.key) })?.key, !block.pdfFont.isEmpty else { return }
        families[block.pdfFamily ?? DocumentFonts.parts(block.pdfFont).family, default: [:]][most, default: []].append((index, block.rect, short(text)))
    }

    /// What the page draws (see `PDFLayoutTranslate.drawing`) under the drawn `lines`, outside every original line
    /// of text (`text`: other text over it is `sovrapposto`).
    private static func onDrawing(_ lines: [CGRect], own: CGRect, background: PageBitmap, text: [CGRect]) -> (CGRect, Int)? {
        PDFLayoutTranslate.drawing(in: lines, ground: own, on: background, skip: text).map { ($0.rect, $0.count) }
    }

    private static func cross(_ a: [CGRect], _ b: [CGRect]) -> CGRect? {
        for r in a {
            for s in b {
                let i = r.intersection(s)
                if !i.isNull, i.width > 1, i.height > 1 { return i }
            }
        }
        return nil
    }

    /// Inside a painted-out box, the pixels at a sharp change of colour (letters, a stain's edge, a streak), unchanged
    /// from the original and changed by the painting, against how many the plain page around it has.
    private static func residue(_ box: PageBitmap.Box, after: PageBitmap, before: PageBitmap, kept: [PageBitmap.Box], erased: [PageBitmap.Box]) -> (Int, Int, Int, Int) {
        func rough(_ x: Int, _ y: Int, in m: PageBitmap) -> Bool {
            // Three pixels apart (a point at 220 dpi): soft edges of a blurred picture count too.
            guard x >= 0, y >= 0, x + 3 < m.width, y + 3 < m.height else { return false }
            let c = m.get(x, y)
            return PageBitmap.distance(c, m.get(x + 3, y)) > 30 || PageBitmap.distance(c, m.get(x, y + 3)) > 30
        }
        func inErased(_ x: Int, _ y: Int) -> Bool { erased.contains { x >= $0.x0 && x <= $0.x1 && y >= $0.y0 && y <= $0.y1 } }
        func inKept(_ x: Int, _ y: Int) -> Bool { kept.contains { x >= $0.x0 && x <= $0.x1 && y >= $0.y0 && y <= $0.y1 } }
        // The band around the box, away from any text: the page's own look. Plain paper: any pixel a little off its
        // colour is dirt (a faint ghost of the letters shows on white). A photo or a gradient: only sharp changes.
        var ringColors: [PageBitmap.RGB] = []
        for y in stride(from: box.y0 - 24, through: box.y1 + 24, by: 2) {
            for x in stride(from: box.x0 - 24, through: box.x1 + 24, by: 2) where (y < box.y0 || y > box.y1 || x < box.x0 || x > box.x1) {
                guard x >= 0, y >= 0, x < after.width, y < after.height, !inKept(x, y), !inErased(x, y) else { continue }
                ringColors.append(before.get(x, y))
            }
        }
        var counts: [Int: (n: Int, c: PageBitmap.RGB)] = [:]
        for c in ringColors { let key = Int(c.r) / 8 << 10 | Int(c.g) / 8 << 5 | Int(c.b) / 8; counts[key] = ((counts[key]?.n ?? 0) + 1, c) }
        let ground = counts.max { ($0.value.n, $0.key) < ($1.value.n, $1.key) }?.value.c ?? before.get(box.x0, box.y0)
        let uniform = !ringColors.isEmpty && ringColors.filter { PageBitmap.distance($0, ground) <= 12 }.count * 10 >= ringColors.count * 9
        func dirty(_ x: Int, _ y: Int, in m: PageBitmap) -> Bool { uniform ? PageBitmap.distance(m.get(x, y), ground) > 10 : rough(x, y, in: m) }
        var ring = 0, sharp = 0
        for y in stride(from: box.y0 - 24, through: box.y1 + 24, by: 2) {
            for x in stride(from: box.x0 - 24, through: box.x1 + 24, by: 2) where (y < box.y0 || y > box.y1 || x < box.x0 || x > box.x1) {
                guard x >= 0, y >= 0, x < after.width, y < after.height, !inKept(x, y), !inErased(x, y) else { continue }
                ring += 1
                if dirty(x, y, in: before) { sharp += 1 }
            }
        }
        // A pixel left as it was is a letter's only if it goes from the box's own ground (a label's colour) towards
        // the letters' colour (the box's pixels farthest from that ground): a label kept, or the page beyond it, isn't.
        let boxGround = before.commonest(box)
        var far: [(Float, PageBitmap.RGB)] = []
        for y in stride(from: box.y0, through: box.y1, by: 2) {
            for x in stride(from: box.x0, through: box.x1, by: 2) { let c = before.get(x, y); far.append((PageBitmap.distance(c, boxGround), c)) }
        }
        far.sort { $0.0 > $1.0 }
        let top = far.prefix(max(1, far.count / 12))
        let n = Float(top.count)
        let ink: PageBitmap.RGB = (top.reduce(0) { $0 + $1.1.r } / n, top.reduce(0) { $0 + $1.1.g } / n, top.reduce(0) { $0 + $1.1.b } / n)
        let dr = ink.r - boxGround.r, dg = ink.g - boxGround.g, db = ink.b - boxGround.b
        let span = max(1, dr * dr + dg * dg + db * db)
        func letterLike(_ c: PageBitmap.RGB) -> Bool {
            ((c.r - boxGround.r) * dr + (c.g - boxGround.g) * dg + (c.b - boxGround.b) * db) / span > 0.4
        }
        var left = 0, stain = 0, area = 0
        for y in box.y0...box.y1 {
            for x in box.x0...box.x1 where !inKept(x, y) {
                area += 1
                // Plain: off the box's own ground (a label's colour, or the paper).
                let c = after.get(x, y)
                guard uniform ? PageBitmap.distance(c, boxGround) > 10 : rough(x, y, in: after) else { continue }
                if PageBitmap.distance(c, before.get(x, y)) > 10 { stain += 1 } else if letterLike(c) { left += 1 }
            }
        }
        let expected = ring > 0 ? sharp * area / ring : 0
        return (left, stain, expected, area)
    }
}
#endif
