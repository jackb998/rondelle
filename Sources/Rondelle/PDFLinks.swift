import AppKit
import PDFKit

/// Links of a PDF «Traduci» lays out again (C1). Addresses, emails, user names, telephone numbers and the text under a
/// link to the web don't go to the translator and come back as written; the link annotations are written again in the
/// translated PDF, over their text wherever it now is. The text of a link to another page (a contents entry, a
/// reference to a figure) is translated like the rest: only its annotation is written again.
enum PDFLinks {
    /// Switched off in test builds to count what the rules change.
    #if DEBUG
    static let off = ProcessInfo.processInfo.environment["RONDELLE_C1_OFF"] != nil
    #else
    static let off = false
    #endif

    enum Target: Hashable {
        case web(String)
        /// A page by index and a place on it, in points from the top left of the page as shown.
        case page(Int, x: CGFloat, y: CGFloat)
    }

    /// A link annotation: where it goes, and its rectangles on the page, as the PDF has them (`raw`) and in points from
    /// the top left of the page as shown.
    struct Link {
        var target: Target
        var raw: [CGRect]
        var rects: [CGRect]
        var web: Bool { if case .web = target { return true } else { return false } }
    }

    /// A block's text that is a link: under an annotation (`link`, an index in the page's links, and `rect`, its place),
    /// or an address found in the text. `range` counts the characters of the block's text.
    struct Span {
        var range: Range<Int>
        var link: Int?
        var rect = CGRect.null
        /// Where its letters are on the page.
        var box = CGRect.null
        /// Doesn't go to the translator.
        var fixed: Bool
        var style: Style?
    }

    /// How the page draws a link's text, which may be in another colour or weight than its block's.
    struct Style {
        var color: NSColor?
        var font: NSFont?
        var family: String
        var bold: Bool
        var italic: Bool
        var embedded: CGFont?
        var pdfFont: String
        /// The letters its font lacks, or the installed font in its place (C2).
        var extra: DocumentFonts.Extra?
        var substitute: DocumentFonts.Substitute?
    }

    /// Where a link's text is in a block's translation (a range of its characters), and which annotation goes there.
    struct Place {
        var range: Range<Int>
        /// The page and the index of the annotation; nil for an address without one.
        var link: (page: Int, index: Int)?
        var fixed: Bool
        /// The line's end after the text is part of the link (a contents entry's leader and page number).
        var whole = false
        /// Annotations with the same target over the rest of its text.
        var also: [(page: Int, index: Int)] = []
        var style: Style?
        var underline = false
        /// Not a link: a part of the text in a style of its own (C2).
        var part = false
    }

    // MARK: Reading the annotations

    /// More than any document has; a file made to be endless stops here.
    private static let mostPerPage = 2_000
    private static let most = 20_000

    static func read(_ doc: PDFDocument) -> [[Link]] {
        var pages: [CGPDFDictionaryRef: Int] = [:]
        for i in 0..<doc.pageCount { if let d = doc.page(at: i)?.pageRef?.dictionary { pages[d] = i } }
        var names: [Data: CGPDFObjectRef]?
        var total = 0
        return (0..<doc.pageCount).map { i in
            guard total < most, let page = doc.page(at: i), let dictionary = page.pageRef?.dictionary else { return [] }
            var list: CGPDFArrayRef?
            guard CGPDFDictionaryGetArray(dictionary, "Annots", &list), let list else { return [] }
            var result: [Link] = []
            for k in 0..<min(CGPDFArrayGetCount(list), mostPerPage) where total < most {
                var annotation: CGPDFDictionaryRef?
                guard CGPDFArrayGetDictionary(list, k, &annotation), let annotation, name(annotation, "Subtype") == "Link" else { continue }
                var flags: CGPDFInteger = 0
                // Hidden or not shown: nothing to click.
                if CGPDFDictionaryGetInteger(annotation, "F", &flags), flags & 34 != 0 { continue }
                guard let target = target(of: annotation, doc: doc, pages: pages, names: &names) else { continue }
                let raw = rects(of: annotation)
                let shown = raw.map { place($0, on: page) }.filter { $0.width > 0.5 && $0.height > 0.5 }
                guard !raw.isEmpty, shown.count == raw.count else { continue }
                result.append(Link(target: target, raw: raw, rects: shown))
                total += 1
            }
            return result
        }
    }

    private static func name(_ d: CGPDFDictionaryRef, _ key: String) -> String? {
        var p: UnsafePointer<CChar>?
        return CGPDFDictionaryGetName(d, key, &p) ? p.map { String(cString: $0) } : nil
    }

    private static func numbers(_ d: CGPDFDictionaryRef, _ key: String) -> [CGFloat] {
        var a: CGPDFArrayRef?
        guard CGPDFDictionaryGetArray(d, key, &a), let a, CGPDFArrayGetCount(a) <= 8 * 500 else { return [] }
        return (0..<CGPDFArrayGetCount(a)).map { k in
            var v: CGPDFReal = 0
            return CGPDFArrayGetNumber(a, k, &v) && v.isFinite ? v : 0
        }
    }

    /// The annotation's places: its quadrilaterals (a link over two lines), inside its rectangle, or its rectangle.
    private static func rects(of annotation: CGPDFDictionaryRef) -> [CGRect] {
        let r = numbers(annotation, "Rect")
        guard r.count == 4 else { return [] }
        let whole = CGRect(x: min(r[0], r[2]), y: min(r[1], r[3]), width: abs(r[2] - r[0]), height: abs(r[3] - r[1]))
        let q = numbers(annotation, "QuadPoints")
        guard q.count >= 8, q.count % 8 == 0 else { return [whole] }
        let quads = stride(from: 0, to: q.count, by: 8).map { k -> CGRect in
            let xs = (0..<4).map { q[k + $0 * 2] }, ys = (0..<4).map { q[k + $0 * 2 + 1] }
            return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        }
        return quads.allSatisfy { whole.insetBy(dx: -2, dy: -2).contains($0) && $0.width > 0.5 && $0.height > 0.5 } ? quads : [whole]
    }

    /// A rectangle of the page, in points from the top left of the page as shown.
    private static func place(_ rect: CGRect, on page: PDFPage) -> CGRect {
        let transform = page.transform(for: .cropBox)
        let shown = page.bounds(for: .cropBox).applying(transform)
        let r = rect.applying(transform)
        return CGRect(x: r.minX - shown.minX, y: shown.maxY - r.maxY, width: r.width, height: r.height)
            .intersection(CGRect(origin: .zero, size: shown.size))
    }

    private static func target(of annotation: CGPDFDictionaryRef, doc: PDFDocument, pages: [CGPDFDictionaryRef: Int],
                               names: inout [Data: CGPDFObjectRef]?) -> Target? {
        var object: CGPDFObjectRef?
        var action: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(annotation, "A", &action), let action {
            switch name(action, "S") {
            case "URI":
                var s: CGPDFStringRef?
                guard CGPDFDictionaryGetString(action, "URI", &s), let s, let text = CGPDFStringCopyTextString(s) as String? else { return nil }
                return safe(text) ? .web(text) : nil
            case "GoTo":
                guard CGPDFDictionaryGetObject(action, "D", &object) else { return nil }
            // Another file, a program, a script: never written again.
            default: return nil
            }
        } else if !CGPDFDictionaryGetObject(annotation, "Dest", &object) { return nil }
        guard let object else { return nil }
        return destination(object, doc: doc, pages: pages, names: &names, depth: 0)
    }

    /// Addresses a reader opens in the browser, the mail program or the telephone; nothing that opens a file or runs.
    static func safe(_ uri: String) -> Bool {
        let t = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.utf16.count <= 8_192, !t.unicodeScalars.contains(where: { $0.value < 32 }) else { return false }
        guard let colon = t.firstIndex(of: ":"), !t[..<colon].contains(where: { "/?#".contains($0) }) else { return true }
        return ["http", "https", "ftp", "mailto", "tel", "sms", "doi"].contains(t[..<colon].lowercased())
    }

    private static func destination(_ object: CGPDFObjectRef, doc: PDFDocument, pages: [CGPDFDictionaryRef: Int],
                                    names: inout [Data: CGPDFObjectRef]?, depth: Int) -> Target? {
        guard depth < 4 else { return nil }
        var array: CGPDFArrayRef?
        if CGPDFObjectGetValue(object, .array, &array), let array { return place(array, doc: doc, pages: pages) }
        var dictionary: CGPDFDictionaryRef?
        if CGPDFObjectGetValue(object, .dictionary, &dictionary), let dictionary {
            var inner: CGPDFObjectRef?
            guard CGPDFDictionaryGetObject(dictionary, "D", &inner), let inner else { return nil }
            return destination(inner, doc: doc, pages: pages, names: &names, depth: depth + 1)
        }
        // A destination by name: the document's table of names.
        var key: Data?
        var string: CGPDFStringRef?
        var symbol: UnsafePointer<CChar>?
        if CGPDFObjectGetValue(object, .string, &string), let string { key = bytes(string) }
        else if CGPDFObjectGetValue(object, .name, &symbol), let symbol { key = Data(String(cString: symbol).utf8) }
        guard let key else { return nil }
        if names == nil { names = self.names(of: doc) }
        guard let found = names?[key] else { return nil }
        return destination(found, doc: doc, pages: pages, names: &names, depth: depth + 1)
    }

    private static func bytes(_ s: CGPDFStringRef) -> Data {
        guard let p = CGPDFStringGetBytePtr(s) else { return Data() }
        return Data(bytes: p, count: CGPDFStringGetLength(s))
    }

    private static func place(_ array: CGPDFArrayRef, doc: PDFDocument, pages: [CGPDFDictionaryRef: Int]) -> Target? {
        var dictionary: CGPDFDictionaryRef?
        guard CGPDFArrayGetDictionary(array, 0, &dictionary), let dictionary, let index = pages[dictionary], let page = doc.page(at: index) else { return nil }
        var kind: UnsafePointer<CChar>?
        let fit = CGPDFArrayGetName(array, 1, &kind) ? kind.map { String(cString: $0) } ?? "" : ""
        let box = page.bounds(for: .cropBox)
        func number(_ k: Int) -> CGFloat? {
            var v: CGPDFReal = 0
            return k < CGPDFArrayGetCount(array) && CGPDFArrayGetNumber(array, k, &v) && v.isFinite ? v : nil
        }
        var point = CGPoint(x: box.minX, y: box.maxY)
        switch fit {
        case "XYZ": point = CGPoint(x: number(2) ?? box.minX, y: number(3) ?? box.maxY)
        case "FitH", "FitBH": point.y = number(2) ?? box.maxY
        case "FitV", "FitBV": point.x = number(2) ?? box.minX
        case "FitR": point = CGPoint(x: number(2) ?? box.minX, y: number(5) ?? box.maxY)
        default: break
        }
        point.x = min(max(point.x, box.minX), box.maxX)
        point.y = min(max(point.y, box.minY), box.maxY)
        let transform = page.transform(for: .cropBox)
        let shown = box.applying(transform)
        let p = point.applying(transform)
        return .page(index, x: (p.x - shown.minX).rounded(), y: (shown.maxY - p.y).rounded())
    }

    /// The document's named destinations, from the catalogue's old dictionary and its tree of names.
    private static func names(of doc: PDFDocument) -> [Data: CGPDFObjectRef] {
        var result: [Data: CGPDFObjectRef] = [:]
        guard let catalog = doc.documentRef?.catalog else { return result }
        var old: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(catalog, "Dests", &old), let old {
            CGPDFDictionaryApplyBlock(old, { key, object, _ in
                result[Data(String(cString: key).utf8)] = object
                return result.count < 50_000
            }, nil)
        }
        var nodes = 0
        func walk(_ node: CGPDFDictionaryRef, depth: Int) {
            nodes += 1
            guard depth < 32, nodes < 20_000, result.count < 50_000 else { return }
            var list: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(node, "Names", &list), let list {
                for k in stride(from: 0, to: CGPDFArrayGetCount(list) - 1, by: 2) where result.count < 50_000 {
                    var key: CGPDFStringRef?, object: CGPDFObjectRef?
                    if CGPDFArrayGetString(list, k, &key), let key, CGPDFArrayGetObject(list, k + 1, &object), let object { result[bytes(key)] = object }
                }
            }
            var kids: CGPDFArrayRef?
            if CGPDFDictionaryGetArray(node, "Kids", &kids), let kids {
                for k in 0..<CGPDFArrayGetCount(kids) where nodes < 20_000 {
                    var kid: CGPDFDictionaryRef?
                    if CGPDFArrayGetDictionary(kids, k, &kid), let kid { walk(kid, depth: depth + 1) }
                }
            }
        }
        var tables: CGPDFDictionaryRef?, tree: CGPDFDictionaryRef?
        if CGPDFDictionaryGetDictionary(catalog, "Names", &tables), let tables, CGPDFDictionaryGetDictionary(tables, "Dests", &tree), let tree {
            walk(tree, depth: 0)
        }
        return result
    }

    // MARK: The text of the links

    /// An address, an email, a user name or a telephone number in a text.
    private static let patterns: [NSRegularExpression] = [
        #"(?:https?|ftp)://[^\s<>«»“”"]{1,2000}"#,
        #"(?<![\p{L}\p{N}@./-])www\.[^\s<>«»“”"]{1,2000}"#,
        #"(?<![\p{L}\p{N}._%+-])(?:mailto:)?[\p{L}\p{N}][\p{L}\p{N}._%+-]{0,200}+@[\p{L}\p{N}][\p{L}\p{N}-]{0,100}+(?:\.[\p{L}\p{N}-]{1,100}+){1,10}"#,
        // A user name: not an email's end.
        #"(?<![\p{L}\p{N}._%+/@-])@(?=[0-9_.]{0,30}[A-Za-z])[A-Za-z0-9_][A-Za-z0-9_.]{1,29}"#,
        // A site without «www» («example.com/page»); endings that are words too only with a path after them.
        #"(?<![\p{L}\p{N}@./_-])(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.){1,10}(?:(?:com|org|net|edu|gov|io|ai|app|dev|eu|it|ch|fr|de|uk|nl|lu|info|biz)(?:/[^\s<>«»“”"]{0,2000})?|(?:co|me|tv|ly|to|us|at|be|es|li)/[^\s<>«»“”"]{1,2000})(?![\p{L}\p{N}])"#,
        // What an address asks for, on a line of its own («=europe&type=G»).
        #"(?<!\S)(?=[^\s=]{0,200}=)\S{0,500}[\p{L}\p{N}]&[\p{L}\p{N}]\S{0,500}"#,
        // With its international prefix; without one it is a number, which comes back as written anyway (N3).
        #"(?<![\p{L}\p{N}+])(?:\+|00)[1-9][0-9]{0,2}[   ./()-]{0,2}(?:[0-9][   ./()-]{0,2}){6,12}[0-9](?![\p{L}\p{N}])"#,
    ].map { try! NSRegularExpression(pattern: $0) }

    /// The links a text shows, as ranges of its characters.
    static func found(in text: String) -> [Range<Int>] {
        guard text.contains(where: { "@.+/0&".contains($0) }) else { return [] }
        let whole = NSRange(text.startIndex..., in: text)
        var result: [Range<Int>] = []
        for (n, pattern) in patterns.enumerated() {
            // The matches come in order: each is counted from the one before.
            var index = text.startIndex, count = 0
            for match in pattern.matches(in: text, range: whole).prefix(mostTokens) {
                guard let r = Range(match.range, in: text), r.lowerBound >= index else { continue }
                count += text.distance(from: index, to: r.lowerBound)
                index = r.lowerBound
                var piece = Array(text[r])
                // The sentence's full stop or comma after an address, and the bracket around it, aren't part of it.
                var left: [Character: Int] = [:]
                for c in piece where "()[]{}".contains(c) { left[c, default: 0] += 1 }
                while n < 6, let c = piece.last {
                    let closing: Character? = c == ")" ? "(" : c == "]" ? "[" : c == "}" ? "{" : nil
                    guard ".,;:!?'’…*".contains(c) || closing.map({ left[c, default: 0] > left[$0, default: 0] }) == true else { break }
                    if closing != nil { left[c, default: 0] -= 1 }
                    piece.removeLast()
                }
                if piece.count > 2 { result.append(count..<count + piece.count) }
            }
        }
        return Array(merged(result).prefix(mostTokens))
    }

    private static func merged(_ ranges: [Range<Int>]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        for r in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = result.last, r.lowerBound <= last.upperBound {
                result[result.count - 1] = last.lowerBound..<max(last.upperBound, r.upperBound)
            } else { result.append(r) }
        }
        return result
    }

    /// Whether a line goes on with the address the text before it ends in: cut at a line's end, it is joined without
    /// the space two words would have.
    static func goesOn(_ text: String, _ line: String) -> Bool {
        guard !off, let last = text.last, !last.isWhitespace else { return false }
        let tail = String(text.suffix(600).reversed().prefix { !$0.isWhitespace }.reversed())
        guard let start = patterns[0...1].lazy.compactMap({ $0.firstMatch(in: tail, range: NSRange(tail.startIndex..., in: tail)) }).first,
              start.range.upperBound == (tail as NSString).length else { return false }
        let word = line.drop { $0.isWhitespace }.prefix { !$0.isWhitespace }
        guard let first = word.first, first.isLetter || first.isNumber || "/?=&#%_-.~+".contains(first) else { return false }
        let pathy = word.contains { "=&%_?#~".contains($0) } || word.filter { $0 == "/" }.count > 1
        let digits = word.contains(where: \.isNumber)
        if "/?=&#%_~".contains(last) { return pathy || digits || word.contains { "/.-".contains($0) && $0 != word.last } }
        if last == "." { return pathy || (digits && word.contains { ".-/".contains($0) } && first.isNumber) }
        return pathy
    }

    /// What is measured once for a page's links: its letters' places (and the blocks with a line there) and its blocks'
    /// letters, spaces apart. A page made to take forever runs out of `budget`: the links left keep their rectangles.
    private struct Reading {
        var budget = 50_000_000
        private var places: [Int: (box: CGRect, at: CGRect, owners: [Int])] = [:]
        private var texts: [Int: (at: [Int], letters: [Character])] = [:]

        mutating func letter(_ i: Int, on page: PDFPage, _ blocks: [PDFLayoutTranslate.Block]) -> (box: CGRect, at: CGRect, owners: [Int])? {
            if let known = places[i] { budget -= 1; return budget > 0 ? known : nil }
            guard places.count < 30_000, budget > 0 else { return nil }
            let box = page.selection(for: NSRange(location: i, length: 1))?.bounds(for: page) ?? .null
            let at = box.isNull ? CGRect.null : PDFLinks.place(box, on: page)
            let point = CGPoint(x: at.midX, y: at.midY)
            let owners = at.isNull ? [] : blocks.indices.filter { b in
                blocks[b].rect.insetBy(dx: -4, dy: -4).contains(point) && blocks[b].lineRects.contains { $0.insetBy(dx: -2, dy: -1).contains(point) }
            }
            places[i] = (box, at, owners)
            return (box, at, owners)
        }

        mutating func letters(of b: Int, _ blocks: [PDFLayoutTranslate.Block]) -> (at: [Int], letters: [Character]) {
            if let known = texts[b] { return known }
            let all = Array(blocks[b].text)
            let at = all.indices.filter { !all[$0].isWhitespace }
            texts[b] = (at, at.map { all[$0] })
            return texts[b]!
        }
    }

    /// The page's links found in its blocks' texts, and the addresses the texts show. Two annotations with the same
    /// target one after the other, over an address cut at a line's end, become one address.
    static func attach(_ links: [Link], to blocks: inout [PDFLayoutTranslate.Block], page: PDFPage, shown: [PDFToWord.Replay.Shown],
                       fonts: [String: CGFont], picture: Bool) throws {
        var reading = Reading()
        for (n, link) in links.enumerated() {
            try PDFOps.checkCancelled()
            for (raw, rect) in zip(link.raw, link.rects) {
                if picture {
                    // Read from pixels: only a link over the whole of a block can be told from the rest of its text.
                    guard let b = blocks.indices.first(where: { b in blocks[b].lineRects.contains { rect.contains(CGPoint(x: $0.midX, y: $0.midY)) } }) else { continue }
                    let lines = blocks[b].lineRects
                    guard lines.allSatisfy({ line in links.contains { $0.target == link.target && $0.rects.contains { $0.contains(CGPoint(x: line.midX, y: line.midY)) && $0.width >= line.width * 0.8 } } }),
                          !blocks[b].links.contains(where: { $0.link != nil }) else { continue }
                    blocks[b].links.append(Span(range: 0..<blocks[b].text.count, link: n, rect: rect, fixed: link.web))
                } else {
                    attach(n, link, raw: raw, rect: rect, to: &blocks, page: page, shown: shown, fonts: fonts, reading: &reading)
                }
            }
        }
        for b in blocks.indices {
            if !off { joinAddresses(&blocks[b], links) }
            for r in found(in: blocks[b].text) where !blocks[b].links.contains(where: { $0.fixed && $0.range.lowerBound <= r.lowerBound && $0.range.upperBound >= r.upperBound }) {
                blocks[b].links.append(Span(range: r, link: nil, fixed: true))
            }
        }
    }

    private static func attach(_ n: Int, _ link: Link, raw: CGRect, rect: CGRect, to blocks: inout [PDFLayoutTranslate.Block], page: PDFPage,
                               shown: [PDFToWord.Replay.Shown], fonts: [String: CGFont], reading: inout Reading) {
        guard let string = page.string as NSString?, let selection = page.selection(for: raw.insetBy(dx: 0, dy: raw.height * 0.25)) else { return }
        // The characters in the rectangle: their middles, since a selection takes the letters it touches. Those of one
        // block together (a figure's number and its caption may be two blocks).
        var pieces: [(range: NSRange, owners: [Int], box: CGRect)] = []
        var near = IndexSet()
        for r in 0..<selection.numberOfTextRanges(on: page) {
            let range = selection.range(at: r, on: page)
            guard range.location != NSNotFound, range.length < 2_000 else { continue }
            near.insert(integersIn: max(0, range.location - 2)..<min(string.length, range.upperBound + 2))
        }
        var previous = -2
        for i in near {
            if CharacterSet.whitespacesAndNewlines.contains(Unicode.Scalar(string.character(at: i)) ?? "a") { if previous == i - 1 { previous = i }; continue }
            guard let (box, at, mine) = reading.letter(i, on: page, blocks) else { break }
            // (A small raised figure's rectangle is in the upper part of its line.)
            let tall = min(box.maxY, raw.maxY) - max(box.minY, raw.minY)
            guard !box.isNull, box.width > 0.01, box.midX > raw.minX - 0.5, box.midX < raw.maxX + 0.5, tall * 2 >= min(box.height, raw.height) else { continue }
            if previous == i - 1, let last = pieces.last, case let both = last.owners.filter(mine.contains), !both.isEmpty || (mine.isEmpty && last.owners.isEmpty) {
                pieces[pieces.count - 1] = (NSRange(location: last.range.location, length: i + 1 - last.range.location), both, last.box.union(at))
            } else {
                pieces.append((NSRange(location: i, length: 1), mine, at))
            }
            previous = i
        }
        // An area of the page made a link (a whole panel), not a link's text: its text is translated.
        guard pieces.reduce(0, { $0 + $1.range.length }) <= 400 else { return }
        for piece in pieces {
            let text = string.substring(with: piece.range)
            guard text.contains(where: { $0.isLetter || $0.isNumber }), let selected = page.selection(for: piece.range) else { continue }
            let from = max(0, piece.range.location - 40)
            let before = string.substring(with: NSRange(location: from, length: piece.range.location - from))
            let after = string.substring(with: NSRange(location: piece.range.upperBound, length: min(40, string.length - piece.range.upperBound)))
            // The block there whose text has it.
            // (A contents entry's text has lost the full stop before its leader.)
            let bare = text.trimmingCharacters(in: CharacterSet(charactersIn: ". …·").union(.whitespacesAndNewlines))
            for b in piece.owners {
                guard let range = locate(text, in: b, blocks, before: before, after: after, &reading)
                        ?? (blocks[b].leader == nil || bare.isEmpty ? nil : locate(bare, in: b, blocks, before: before, after: "", &reading)) else { continue }
                blocks[b].links.append(Span(range: range, link: n, rect: rect, box: piece.box, fixed: link.web,
                                            style: link.web ? style(of: selected, rect: piece.box, shown: shown, fonts: fonts) : nil))
                break
            }
        }
    }

    private static func style(of selection: PDFSelection, rect: CGRect, shown: [PDFToWord.Replay.Shown], fonts: [String: CGFont]) -> Style? {
        guard let text = selection.attributedString, text.length > 0 else { return nil }
        let attributes = text.attributes(at: 0, effectiveRange: nil)
        let font = attributes[.font] as? NSFont
        let traits = font?.fontDescriptor.symbolicTraits ?? []
        // The font the text is said to be in, if the PDF has it; or the first piece's drawn there (pieces written one
        // after the other are all noted where the first starts).
        let said = font?.fontName ?? ""
        let known = fonts.keys.first { EmbeddedFonts.cleanName($0) == EmbeddedFonts.cleanName(said) }
        let name = known ?? shown.first { rect.insetBy(dx: -1, dy: -2).contains($0.point) }?.font ?? said
        let lower = name.lowercased()
        var program = fonts[name] ?? fonts[EmbeddedFonts.cleanName(name)]
        if let p = program, !EmbeddedFonts.covers(p, text.string, strict: true) { program = nil }
        return Style(color: attributes[.foregroundColor] as? NSColor, font: font, family: font?.familyName ?? "Helvetica",
                     bold: traits.contains(.bold) || ["bold", "black", "heavy", "semibold", "demi"].contains { lower.contains($0) },
                     italic: traits.contains(.italic) || lower.contains("italic") || lower.contains("oblique"), embedded: program, pdfFont: name)
    }

    /// Where a piece of the page's text is in a block's, spaces apart: of the places that match, the one with the same
    /// letters before and after it.
    private static func locate(_ text: String, in block: Int, _ blocks: [PDFLayoutTranslate.Block], before: String, after: String, _ reading: inout Reading) -> Range<Int>? {
        let (at, hay) = reading.letters(of: block, blocks)
        let needle = text.filter { !$0.isWhitespace }.map { $0 }
        guard !needle.isEmpty, hay.count >= needle.count else { return nil }
        let left = Array(before.filter { !$0.isWhitespace }.reversed()), right = Array(after.filter { !$0.isWhitespace })
        var best: (start: Int, score: Int)?
        for s in 0...(hay.count - needle.count) where hay[s] == needle[0] {
            reading.budget -= needle.count
            guard reading.budget > 0 else { return nil }
            guard hay[s..<s + needle.count].elementsEqual(needle) else { continue }
            var score = 0
            for (k, c) in left.enumerated() { if s - 1 - k >= 0, hay[s - 1 - k] == c { score += 1 } else { break } }
            for (k, c) in right.enumerated() { if s + needle.count + k < hay.count, hay[s + needle.count + k] == c { score += 1 } else { break } }
            if best == nil || score > best!.score { best = (s, score) }
        }
        return best.map { at[$0.start]..<at[$0.start + needle.count - 1] + 1 }
    }

    /// An address cut at a line's end under two annotations with the same target: without the space between.
    private static func joinAddresses(_ block: inout PDFLayoutTranslate.Block, _ links: [Link]) {
        var chars = Array(block.text)
        var changed = false
        block.links.sort { $0.range.lowerBound < $1.range.lowerBound }
        var k = 0
        while k + 1 < block.links.count {
            let a = block.links[k], b = block.links[k + 1]
            k += 1
            guard a.fixed, b.fixed, let m = a.link, let n = b.link, links[m].target == links[n].target, b.range.lowerBound == a.range.upperBound + 1,
                  chars[a.range.upperBound] == " " else { continue }
            let tail = String(chars[a.range])
            guard let address = found(in: tail + "x").last, address.upperBound == tail.count + 1 else { continue }
            chars.remove(at: a.range.upperBound)
            let gone = a.range.upperBound
            for j in block.pieces.indices {
                let r = block.pieces[j].range
                block.pieces[j].range = (r.lowerBound > gone ? r.lowerBound - 1 : r.lowerBound)..<(r.upperBound > gone ? r.upperBound - 1 : r.upperBound)
            }
            for j in k..<block.links.count { block.links[j].range = block.links[j].range.lowerBound - 1..<block.links[j].range.upperBound - 1 }
            changed = true
        }
        if changed { block.text = String(chars) }
    }

    /// The parts of a block's text that don't go to the translator, `drop` characters of its start left out.
    static func fixed(_ block: PDFLayoutTranslate.Block, drop: Int = 0) -> [Range<Int>] {
        merged(block.links.filter(\.fixed).map(\.range)).compactMap { r in
            r.lowerBound >= drop ? r.lowerBound - drop..<r.upperBound - drop : nil
        }
    }

    /// Only links, and signs around them: there is nothing to translate.
    static func only(_ block: PDFLayoutTranslate.Block) -> Bool {
        let ranges = fixed(block)
        guard !off, !ranges.isEmpty else { return false }
        var k = 0
        for (i, c) in block.text.enumerated() {
            while k < ranges.count, i >= ranges[k].upperBound { k += 1 }
            if c.isLetter, !(k < ranges.count && ranges[k].contains(i)) { return false }
        }
        return true
    }

    // MARK: Around the translator

    /// A link in the text that goes to the translator and comes back, as one character no text has. The translator
    /// gets «[[1]]» in its place, which it leaves as it is.
    private static func token(_ k: Int) -> Character { Character(Unicode.Scalar(0xF0000 + k)!) }
    private static func opening(_ k: Int) -> Character { Character(Unicode.Scalar(0xF4000 + k)!) }
    private static let closing = Character(Unicode.Scalar(0xF9000)!)
    private static let space = Character(Unicode.Scalar(0xF9001)!)
    /// More links than this in one text: the rest goes to the translator.
    private static let mostTokens = 4_000

    static func masked(_ text: String, _ ranges: [Range<Int>], from first: Int) -> String {
        guard !ranges.isEmpty else { return text }
        var out = "", k = 0
        for (i, c) in text.enumerated() {
            while k < ranges.count, i >= ranges[k].upperBound { k += 1 }
            if k < ranges.count, ranges[k].contains(i), first + k < mostTokens {
                if i == ranges[k].lowerBound { out.append(token(first + k)) }
            } else { out.append(c) }
        }
        return out
    }

    /// What the translator is given.
    static func sent(_ masked: String) -> String {
        guard masked.unicodeScalars.contains(where: { (0xF0000..<0xF0000 + UInt32(mostTokens)).contains($0.value) }) else { return masked }
        return masked.reduce(into: "") { out, c in
            if let n = number(of: c) { out += "[[\(n + 1)]]" } else { out.append(c) }
        }
    }

    private static func number(of c: Character) -> Int? {
        guard let v = c.unicodeScalars.first?.value, v >= 0xF0000, v < 0xF0000 + UInt32(mostTokens) else { return nil }
        return Int(v - 0xF0000)
    }

    private static let mark = try! NSRegularExpression(pattern: #"\[\s*\[\s*([0-9]{1,4})\s*\]\s*\]"#)

    /// What came back, with the links' characters again; nil if one is missing or there twice.
    static func received(_ text: String, count: Int) -> String? {
        guard count > 0 else { return text }
        #if DEBUG
        // The way back when the translator loses a link, tried on purpose.
        if ProcessInfo.processInfo.environment["RONDELLE_C1_LOSE"] != nil { return nil }
        #endif
        var out = text
        var seen = Set<Int>()
        for m in mark.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let r = Range(m.range, in: text), let d = Range(m.range(at: 1), in: text), let n = Int(text[d]), (1...count).contains(n),
                  seen.insert(n).inserted else { return nil }
            out.replaceSubrange(r, with: String(token(n - 1)))
        }
        return seen.count == count ? out : nil
    }

    /// A text cut at its links, which the translator gets piece by piece when it lost one of them.
    static func pieces(_ masked: String) -> [String] {
        var out: [String] = [""]
        for c in masked {
            if number(of: c) != nil { out += [String(c), ""] } else { out[out.count - 1].append(c) }
        }
        return out.filter { !$0.isEmpty }
    }

    static func isToken(_ piece: String) -> Bool { piece.count == 1 && number(of: piece.first!) != nil }

    /// The translation with the links' own text in it again, marked so that it isn't cut between blocks.
    static func expanded(_ masked: String, _ texts: [String]) -> String {
        guard !texts.isEmpty else { return masked }
        return masked.reduce(into: "") { out, c in
            guard let n = number(of: c), n < texts.count else { out.append(c); return }
            out.append(opening(n))
            for t in texts[n] { out.append(t == " " ? space : t) }
            out.append(closing)
        }
    }

    /// A text without those marks, and where each link is in it.
    static func plain(_ text: String) -> (text: String, places: [(link: Int, range: Range<Int>)]) {
        guard text.contains(closing) else { return (text, []) }
        var out: [Character] = []
        var places: [(link: Int, range: Range<Int>)] = []
        var open: (Int, Int)?
        for c in text {
            if c == closing { if let o = open { places.append((o.0, o.1..<out.count)) }; open = nil; continue }
            if let v = c.unicodeScalars.first?.value, v >= 0xF4000, v < 0xF4000 + UInt32(mostTokens) { open = (Int(v - 0xF4000), out.count); continue }
            out.append(c == space ? " " : c)
        }
        return (String(out), places)
    }

    /// Where the text of a link to a page is in its block's translation: the whole of it (a contents entry), the same
    /// text («S15»), its last number and as many words before it («Figure 3» → «Figura 3»), or the words in its place.
    static func place(_ range: Range<Int>, of source: String, in translation: String) -> (range: Range<Int>, whole: Bool) {
        let a = Array(source), t = Array(translation)
        guard !t.isEmpty, range.upperBound <= a.count, !range.isEmpty else { return (0..<t.count, true) }
        let letters = { (s: ArraySlice<Character>) in s.filter { !$0.isWhitespace }.count }
        if letters(a[range]) * 10 >= letters(a[...]) * 8 { return (0..<t.count, true) }
        let expected = CGFloat(range.lowerBound) / CGFloat(a.count) * CGFloat(t.count)
        // Not inside a longer word or number; a figure right after a word («word1», a note's mark) is whole.
        func same(_ x: Character, _ y: Character) -> Bool { (x.isLetter && y.isLetter) || (x.isNumber && y.isNumber) }
        func all(_ needle: [Character]) -> [Int] {
            guard let first = needle.first, let last = needle.last, t.count >= needle.count else { return [] }
            return (0...(t.count - needle.count)).filter { s in
                t[s] == first && t[s..<s + needle.count].elementsEqual(needle) && !(s > 0 && same(t[s - 1], first))
                    && !(s + needle.count < t.count && same(last, t[s + needle.count]))
            }
        }
        // The nearest to its place in the source, one after a letter if it was after one there.
        let glued = range.lowerBound > 0 && a[range.lowerBound - 1].isLetter
        func nearest(_ list: [Int]) -> Int? {
            let alike = list.filter { ($0 > 0 && t[$0 - 1].isLetter) == glued }
            return (alike.isEmpty ? list : alike).min { abs(CGFloat($0) - expected) < abs(CGFloat($1) - expected) }
        }
        let text = Array(String(a[range]).trimmingCharacters(in: .whitespaces))
        if let s = nearest(all(text)) { return (s..<s + text.count, false) }
        let words = String(text).split(whereSeparator: \.isWhitespace)
        // As long as in the source, in proportion, up to the end of a word.
        let length = max(1, Int(CGFloat(range.count) / CGFloat(a.count) * CGFloat(t.count)))
        func wordEnd(_ k: Int) -> Int { var e = min(max(k, 1), t.count); while e < t.count, !t[e].isWhitespace { e += 1 }; return e }
        if let k = words.lastIndex(where: { $0.contains(where: \.isNumber) }) {
            let core = Array(String(words[k]).trimmingCharacters(in: CharacterSet(charactersIn: "()[].,;:")))
            if let s = nearest(all(core)) {
                if k == 0, words.count > 1 { return (s..<wordEnd(s + length), false) }
                var from = s
                for _ in 0..<min(k, 3) {
                    guard let gap = t[..<from].lastIndex(where: { !$0.isWhitespace }), gap < from else { break }
                    from = (t[..<gap].lastIndex(where: \.isWhitespace) ?? -1) + 1
                }
                return (from..<s + core.count, false)
            }
        }
        var from = min(Int(expected), t.count - 1)
        while from > 0, !t[from - 1].isWhitespace { from -= 1 }
        return (from..<max(wordEnd(from + length), from + 1), false)
    }

    // MARK: Writing

    /// Writes a link over a rectangle (points, top left) of the page being written.
    static func write(_ target: Target, over rect: CGRect, height: CGFloat, on pdf: CGContext) {
        let r = CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
        switch target {
        case .web(let uri):
            let bytes = Array(uri.utf8)
            guard let url = CFURLCreateWithBytes(nil, bytes, bytes.count, CFStringBuiltInEncodings.UTF8.rawValue, nil) ?? URL(string: uri) as CFURL? else { return }
            pdf.setURL(url, for: r)
        case .page:
            pdf.setDestination(name(target) as CFString, for: r)
        }
    }

    private static func name(_ target: Target) -> String {
        guard case .page(let index, let x, let y) = target else { return "" }
        return "p\(index)-\(Int(x))-\(Int(y))"
    }

    /// Marks, on the page being written, the place its links go to; `moved` lower than on the original page.
    static func mark(_ target: Target, moved: CGFloat, height: CGFloat, on pdf: CGContext) {
        guard case .page(_, let x, let y) = target else { return }
        pdf.addDestination(name(target) as CFString, at: CGPoint(x: x, y: height - min(height, y + moved)))
    }
}
