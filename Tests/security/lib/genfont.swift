import AppKit
// genfont OUT KIND: a PDF whose text is in a font this Mac doesn't have (Trebuchet MS under another name, embedded by
// CoreGraphics with the letters used only), for «Traduci».
//   famiglia  the bold and the italic lack letters the regular has: the translation stays in the document's font
//   sostituto no style has a «z» or a «q»: the whole translation goes to one installed family
//   stili     the same, with a bold line that would have all its letters: it goes with the others
//   tanti     150 families, each lacking letters
//   righe     a CV's row of dates that reaches the margin, over a smaller italic line; then a paragraph that changes
//             slant at a line's end, all in one size
//   sezione   two sections under headings on rules, paragraphs of different lengths, and a light box beside them with
//             rows of its own down to its bottom
//   parti     a page: headings in capitals, rows of dates with short months, labels in bold, names the translation leaves as
//             they are, a light box whose lines get longer
//   pezzi     sixty lines of ninety letters, one in bold and one not
//   tabella   a table whose rows are parted by rules, one of its cells with a longer translation; a bibliography with its
//             addresses underlined; lines a formula editor gave a tall box; a formula set as a picture under its line; a
//             label beside a drawing that gets one line more
//   griglia   a page that is a table of sixty-five rows and six columns
//   fitto     five columns of sixty short paragraphs
//   accenti   an English page with every letter but no accented one, in one style
//   numeri    the same in a font whose glyphs go by number (CID-keyed, as TeX writes Latin Modern), under another name
//   cifre     the «sostituto» page with a line of figures alone (a telephone number), which the translation leaves as it is
//   mono      the «sostituto» page in a typewriter font (Andale Mono under another name)
//   pesi      the «sostituto» page in a very heavy font (Arial Black under another name), heavier than any installed weight
//   corsivo   the «famiglia» page in a font with serifs (Georgia under another name): its italic lacks a «z» and a «v»
let (out, kind) = (URL(fileURLWithPath: CommandLine.arguments[1]), CommandLine.arguments[2])
func font(_ file: String, _ name: String, _ size: CGFloat, tall: Bool = false) -> CTFont {
    var data = try! Data(contentsOf: URL(fileURLWithPath: "/System/Library/Fonts/Supplemental/\(file).ttf"))
    for coding in [String.Encoding.ascii, .utf16BigEndian] {
        let (from, to) = ("Trebuchet".data(using: coding)!, name.data(using: coding)!)
        while let r = data.range(of: from) { data.replaceSubrange(r, with: to) }
    }
    // (A mathematics font's line is several times its letters' height: the ascent, the descent and the box it declares.)
    if tall {
        func number(_ at: Int, _ n: Int) -> Int { data[at..<at + n].reduce(0) { $0 << 8 | Int($1) } }
        for t in 0..<number(4, 2) {
            let record = 12 + t * 16, tag = String(decoding: data[record..<record + 4], as: UTF8.self), at = number(record + 8, 4)
            for (table, field, value) in [("hhea", 4, 6200), ("hhea", 6, -4600), ("head", 38, -4600), ("head", 42, 6200), ("OS/2", 68, 6200), ("OS/2", 70, -4600)] where table == tag {
                data[at + field] = UInt8(truncatingIfNeeded: value >> 8)
                data[at + field + 1] = UInt8(truncatingIfNeeded: value)
            }
        }
    }
    return CTFontCreateWithGraphicsFont(CGFont(CGDataProvider(data: data as CFData)!)!, size, nil, nil)
}
/// A font of this Mac's under another name, as `font` does with Trebuchet MS.
func renamed(_ path: String, _ from: String, _ to: String, _ size: CGFloat) -> CTFont {
    var data = try! Data(contentsOf: URL(fileURLWithPath: path))
    for coding in [String.Encoding.ascii, .utf16BigEndian] {
        let (a, b) = (from.data(using: coding)!, to.data(using: coding)!)
        while let r = data.range(of: a) { data.replaceSubrange(r, with: b) }
    }
    return CTFontCreateWithGraphicsFont(CGFont(CGDataProvider(data: data as CFData)!)!, size, nil, nil)
}
var box = CGRect(x: 0, y: 0, width: 595, height: 842)
let pdf = CGContext(out as CFURL, mediaBox: &box, nil)!
var y: CGFloat = 780
pdf.beginPDFPage(nil)
func line(_ text: String, _ font: CTFont, gap: CGFloat = 16) {
    if y < 60 { pdf.endPDFPage(); pdf.beginPDFPage(nil); y = 780 }
    let string = NSAttributedString(string: text, attributes: [.font: font as NSFont])
    pdf.textPosition = CGPoint(x: 72, y: y)
    CTLineDraw(CTLineCreateWithAttributedString(string), pdf)
    y -= gap
}
let name = "Xrebuchet"
let accented = ["The quick brown fox jumps over the lazy dog, and the zebra waits by the wide river.",
                "A Bear, Cat, Dog, Elk, Fox, Goat, Hen, Ibis, Jay, Kiwi, Lynx, Mole, Newt, Owl, Pig, Quail,",
                "Rat, Seal, Toad, Urchin, Vole, Wolf, Xerus, Yak and Zebra live in the well-known park.",
                "It's 10 to 9; we have 2, 3, 4, 5, 6, 7 or 8 ideas. Is that enough? Yes: the gate is open!",
                "\"Kind people help each other,\" she said – and the boy's friends agreed 100% / at once."]
var numbered: CTFont?
let (regular, bold, italic) = (font("Trebuchet MS", name, 12), font("Trebuchet MS Bold", name, 18), font("Trebuchet MS Italic", name, 12))
switch kind {
case "famiglia":
    line("The history of the station", bold, gap: 40)
    line("The gardens of the town are very beautiful in spring, and the children play outside until", regular)
    line("the sun goes down behind the hills, while the birds sing all day long in the old trees.", regular)
    line("It was quite early when we went out to look for the owner’s house near the Little Valley, and", regular)
    line("the people that we met on the way told us that the zoo and the café were already open.", regular)
    line("Anna, Bruno, Carla, David, Elena, Fabio, Gina, Hugo, Irene, Luca and Marta were there with us,", regular)
    line("and so were Nora, Oscar, Paul, Quinn, Rosa, Sara, Tina, Ugo, Vera and Zoe; it was a nice day.", regular, gap: 40)
    line("The information about the situation of the transport is on the wall near the door.", italic)
case "sostituto", "stili", "cifre", "mono", "pesi":
    let text = kind == "mono" ? renamed("/System/Library/Fonts/Supplemental/Andale Mono.ttf", "Andale", "Xndale", 11)
        : kind == "pesi" ? renamed("/System/Library/Fonts/Supplemental/Arial Black.ttf", "Arial", "Xrial", 12) : regular
    if kind == "stili" { line("The garden in spring", bold, gap: 40) }
    line("The information about the situation of the transport is on the wall near the door,", text)
    line("and the attention of the children was on the birds that sang behind the old houses.", text, gap: 40)
    line("The position of the stations has changed since the administration of the town moved.", text, gap: 40)
    if kind == "cifre" { line("0123 456 789", text) }
case "sezione", "fitto":
    func text(_ s: String, _ f: CTFont, _ x: CGFloat, _ y: CGFloat) {
        pdf.setFillColor(CGColor(gray: 0, alpha: 1))
        pdf.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: f as NSFont])), pdf)
    }
    if kind == "fitto" {
        let tiny = font("Trebuchet MS", name, 4.5)
        for c in 0..<5 { for r in 0..<60 {
            let (x, y) = (CGFloat(30 + c * 110) + CGFloat(c) * 0.5, CGFloat(815 - r * 13) - CGFloat(c) * 2.3)
            text("The gardens of the town are very beautiful in spring", tiny, x, y)
            text("and the children play outside until the evening.", tiny, x, y - 5)
        } }
        break
    }
    let (small, title) = (font("Trebuchet MS", name, 9), font("Trebuchet MS Bold", name, 12))
    let slanted = font("Trebuchet MS Italic", name, 8.5)
    func rule(_ y: CGFloat) { pdf.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.7, alpha: 1)); pdf.fill(CGRect(x: 40, y: y, width: 300, height: 0.8)) }
    pdf.setFillColor(CGColor(red: 0.941, green: 0.953, blue: 0.976, alpha: 1))
    pdf.fill(CGRect(x: 356, y: 300, width: 200, height: 500))
    text("The history of the gardens", title, 40, 780); rule(774)
    var at: CGFloat = 758
    for paragraph in [["The office wall map was drawn by hand to show which of the old", "gardens are still open to everybody."],
                      ["She set up a tool that checks spare keys, shifts and weekly tasks,", "so staff get to work on time and all is well."],
                      ["The people of the town keep their old houses with such great care", "that they paint all of the doors and all of the windows every year", "in spring."],
                      ["We get new maps, checks and lists from the town hall each week,", "and share them at once with our crew and staff."]] {
        for l in paragraph { text(l, small, 40, at); at -= 11 }
        at -= 4
    }
    text("The houses of the town", title, 40, at - 14); rule(at - 20)
    at -= 36
    text("The School of the Gardens │ September 1987 – August 1991 │ Verona", small, 40, at)
    text("Thesis: “How we set up the new office of the town and why we did it so”", slanted, 40, at - 11.5)
    text("The House of the Birds", title, 40, at - 29)
    text("Thesis: “The history of the birds”", slanted, 40, at - 41)
    // The box's own rows: not on the left column's, down to the box's bottom.
    for (n, t) in ["The station of the town", "The river and the bridge", "The market in the square", "The church on the hill", "The school of music",
                   "The wall of the garden", "The old theatre", "The road to the lake"].enumerated() { text(t, small, 366, at + 45.3 - CGFloat(n) * 13.7) }
    pdf.setFillColor(CGColor(gray: 1, alpha: 1))
    pdf.fill(CGRect(x: 350, y: 290, width: 220, height: at + 45.3 - 7 * 13.7 - 6 - 290))
case "parti", "pezzi":
    let (small, strong, slanted) = (font("Trebuchet MS", name, 8), font("Trebuchet MS Bold", name, 8), font("Trebuchet MS Italic", name, 8))
    func row(_ pieces: [(String, CTFont)], _ x: CGFloat, _ y: CGFloat) {
        pdf.setFillColor(CGColor(gray: 0, alpha: 1))
        var at = x
        for (t, f) in pieces {
            let l = CTLineCreateWithAttributedString(NSAttributedString(string: t, attributes: [.font: f as NSFont]))
            pdf.textPosition = CGPoint(x: at, y: y)
            CTLineDraw(l, pdf)
            at += CTLineGetTypographicBounds(l, nil, nil, nil)
        }
    }
    if kind == "pezzi" {
        for r in 0..<60 { row((0..<90).map { (String("the garden of the house and the birds that sing all day long in the old trees near the river bank ".dropFirst($0 + r % 7).first!), $0 % 2 == 0 ? strong : small) }, 40, 800 - CGFloat(r) * 12) }
        break
    }
    let (title, large) = (font("Trebuchet MS Bold", name, 12), font("Trebuchet MS Bold", name, 10))
    pdf.setFillColor(CGColor(red: 0.941, green: 0.953, blue: 0.976, alpha: 1))
    pdf.fill(CGRect(x: 346, y: 400, width: 220, height: 400))
    func heading(_ s: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat) {
        row([(s, title)], x, y)
        pdf.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.7, alpha: 1))
        pdf.fill(CGRect(x: x, y: y - 6, width: w, height: 0.8))
    }
    heading("INTRODUCTION", 40, 780, 290)
    row([("Marta Bianchi", large)], 40, 758)
    row([("The School of the Gardens", slanted), (" │ Oct 1987 – Jun 1991 │ Oslo", small)], 40, 745)
    row([("The House of the Birds", slanted), (" │ Mar – Jun 1989 │ Oslo", small)], 40, 725)
    row([("Line 12", strong), (" │ The station of the old hills, 1994", small)], 40, 705)
    row([("Great care. ", strong), ("The people keep their houses.", small)], 40, 685)
    // (Each style with the letters and the accents the translation needs: the family stays.)
    for (n, f) in [small, strong, slanted].enumerated() { row([("It’s the café’s: it packed five dozen quiet jugs of wine: QUICK BROWN FOXES JUMP OVER THE LAZY DOG, VERY GOOD.", f)], 40, 200 - CGFloat(n) * 30) }
    for (n, t) in ["The gardens of the town are very beautiful in spring, and the children", "play outside until the sun goes down behind the hills, while the birds sing.",
                   "It was quite early when we went out to look for the house near the Little", "Valley, and the people that we met on the way told us that it was open."].enumerated() {
        row([(t, small)], 40, 540 - CGFloat(n) * 11)
    }
    heading("CONCLUSION", 356, 780, 200)
    row([("Height: ", strong), ("12.75", small)], 356, 760)
    row([("Ingredients: ", strong), ("salt", small)], 356, 744)
    row([("Opening: ", strong), ("every day in the summer", slanted)], 356, 728)
    heading("DISCUSSION", 356, 700, 190)
    for (n, r) in [("Linux: ", "Debian, Fedora"), ("Book: ", "notes and lists"), ("Sun: ", "lamps (AI-generated drawings)"), ("Art: ", "old houses"), ("Tea: ", "green and black"),
                   ("Sea: ", "the old boats"), ("Zoo: ", "birds"), ("Other: ", "old houses, drawing and music, old trees")].enumerated() {
        row([(r.0, strong), (r.1, small)], 356, 682 - CGFloat(n) * 10.7)
    }
    row([("and the old garden", small)], 356, 682 - 8 * 10.7)
    heading("ANIMALS", 356, 579.2, 190)
    row([("The birds and the old trees of the town", small)], 356, 563)
case "griglia":
    let cell = font("Trebuchet MS", name, 7)
    let words = ["Garden", "The old house", "River", "The birds", "Station", "The old trees"]
    for r in 0..<65 {
        let top = 826 - CGFloat(r) * 12.4
        for c in 0..<6 {
            pdf.setFillColor(CGColor(gray: r % 2 == 0 ? 0.88 : 0.95, alpha: 1))
            pdf.fill(CGRect(x: 20 + CGFloat(c) * 92, y: top - 12, width: 91.4, height: 12))
            pdf.setFillColor(CGColor(gray: 0, alpha: 1))
            pdf.textPosition = CGPoint(x: 24 + CGFloat(c) * 92, y: top - 9)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: words[(r * 5 + c) % 6] + (r % 3 == 0 ? " in the town" : ""), attributes: [.font: cell as NSFont])), pdf)
        }
    }
case "tabella":
    let (text, math) = (font("Trebuchet MS", name, 9), font("Trebuchet MS Italic", "MathBuche", 9, tall: true))
    func put(_ s: String, _ x: CGFloat, _ y: CGFloat, _ f: CTFont? = nil) -> CGFloat {
        pdf.setFillColor(CGColor(gray: 0, alpha: 1))
        let l = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: (f ?? text) as NSFont]))
        pdf.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(l, pdf)
        return x + CTLineGetTypographicBounds(l, nil, nil, nil)
    }
    func fill(_ r: CGRect, _ gray: CGFloat) { pdf.setFillColor(CGColor(gray: gray, alpha: 1)); pdf.fill(r) }
    // A table: light rows, white rules.
    let rows = [("The old town", "The gardens and the woods"), ("The house of the birds", "The old trees"), ("Garden", "The children and their houses"),
                ("The station", "The people of the town"), ("Always open on Sunday", "The boats"), ("The river", "The bridge")]
    for (n, r) in rows.enumerated() {
        let top = 780 - CGFloat(n) * 14
        fill(CGRect(x: 60, y: top - 13.4, width: 112, height: 13.4), 0.88)
        fill(CGRect(x: 173, y: top - 13.4, width: 134, height: 13.4), 0.88)
        _ = put(r.0, 64, top - 10)
        _ = put(r.1, 177, top - 10)
    }
    // A bibliography, its addresses underlined.
    let books = [("The people of the town tell us how they lived near the", "river when the old station was open. House, 12, "), ("The gardens of the old houses, and the birds that sing in", "spring. The Garden, page 40, "),
                 ("The children play outside until the sun goes down behind the", "hills. The Story, page 8, "), ("The old trees near the station, and what the people think of", "them. The Town, page 31, ")]
    for (n, b) in books.enumerated() {
        let top = 660 - CGFloat(n) * 24
        _ = put(b.0, 60, top)
        let x = put(b.1, 76, top - 11)
        let end = put("example.org/\(n)23", x, top - 11)
        fill(CGRect(x: x, y: top - 12.6, width: end - x, height: 0.6), 0)
    }
    // Lines a formula editor gave a tall box: read out of their order.
    for (n, l) in ["The people of the town and the birds that sing in the old trees are", "always together in the gardens, and the value of ", "that we have seen is the one we know."].enumerated() {
        let x = put(l, 60, 530 - CGFloat(n) * 12)
        if n == 1 { _ = put(" is the one", put("x and y", x, 530 - CGFloat(n) * 12, math), 530 - CGFloat(n) * 12) }
    }
    // A formula set as a picture under its line.
    let image = { () -> CGImage in
        let c = CGContext(data: nil, width: 60, height: 60, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(CGColor(gray: 0.2, alpha: 1)); c.fill(CGRect(x: 5, y: 5, width: 50, height: 50)); return c.makeImage()!
    }()
    // (In a page whose parts are told, a picture has its place in the text.)
    CGPDFContextBeginTag(pdf, .document, [:] as CFDictionary)
    _ = put("The sun goes down, and the night begins like this:", 60, 460)
    pdf.draw(image, in: CGRect(x: 60, y: 396, width: 240, height: 56))
    _ = put("The birds sing in the old trees.", 60, 376)
    // A label over a wide line; that line's heading isn't under the label.
    _ = put("A garden for those", 400, 340)
    _ = put("who sing at night", 400, 329)
    _ = put("Example:", 60, 300)
    _ = put("The people of the town and the birds that sing in the old trees are always together in the old gardens.", 60, 287)
    CGPDFContextEndTag(pdf)
case "corsivo":
    let (upright, slanted) = (renamed("/System/Library/Fonts/Supplemental/Georgia.ttf", "Georgia", "Xeorgia", 12),
                              renamed("/System/Library/Fonts/Supplemental/Georgia Italic.ttf", "Georgia", "Xeorgia", 12))
    line("The gardens of the town are very beautiful in spring, and the children play outside until", upright)
    line("the sun goes down behind the hills, while the birds sing all day long in the old trees.", upright)
    line("It was quite early when we went out to look for the owner’s house near the Little Valley, and", upright)
    line("the people that we met on the way told us that the zoo and the café were already open.", upright)
    line("Anna, Bruno, Carla, David, Elena, Fabio, Gina, Hugo, Irene, Luca and Marta were there with us,", upright)
    line("and so were Nora, Oscar, Paul, Quinn, Rosa, Sara, Tina, Ugo, Vera and Zoe; it was a nice day.", upright, gap: 40)
    line("The information about the situation of the transport is on the wall, close to the door.", slanted)
case "righe":
    let (small, slanted) = (font("Trebuchet MS", name, 10), font("Trebuchet MS Italic", name, 9.5))
    let (text, turned) = (font("Trebuchet MS", name, 10), font("Trebuchet MS Italic", name, 10))
    for t in ["The gardens of the town are very beautiful in spring, and the children play outside until",
              "the sun goes down behind the hills, while the birds sing all day long in the old woods,"] { line(t, small, gap: 13) }
    y -= 20
    line("The School of the Gardens │ September 1987 – August 1991 │ The Little Town of Verona", small, gap: 12.5)
    line("Thesis: “The history of the gardens of the town and of the old houses”", slanted, gap: 40)
    line("The people that we met on the way told us that the zoo was open and that we had to see", text, gap: 13)
    line("Queen Street and the house of the birds, where the children play all day long in spring.", turned)
case "accenti":
    for t in accented { line(t, regular) }
case "numeri":
    // (Hiragino's glyphs go by number: CoreGraphics writes them so, without the map of its numbers to letters, which
    // is added after.)
    var data = try! Data(contentsOf: URL(fileURLWithPath: "/System/Library/Fonts/ヒラギノ角ゴシック W3.ttc"))
    for coding in [String.Encoding.ascii, .utf16BigEndian] {
        let (from, to) = ("Hiragino".data(using: coding)!, "Hiroxino".data(using: coding)!)
        while let r = data.range(of: from) { data.replaceSubrange(r, with: to) }
    }
    numbered = CTFontCreateWithGraphicsFont(CGFont(CGDataProvider(data: data as CFData)!)!, 12, nil, nil)
    for t in accented { line(t, numbered!) }
default:
    for k in 0..<150 { line("The information about the situation of station number \(k) is on the wall.", font("Trebuchet MS", String(format: "Xreb%05d", k), 11), gap: 24) }
}
pdf.endPDFPage()
pdf.closePDF()
// The map of the numbers to letters, as an update at the end of the file: a new version of the font's object.
if let numbered {
    var file = try! Data(contentsOf: out)
    let text = String(decoding: file, as: UTF8.self)
    var pairs: [(UInt16, UInt16)] = []
    for u in Set(accented.joined().utf16).sorted() {
        var c = [u], g: [CGGlyph] = [0]
        if CTFontGetGlyphsForCharacters(numbered, &c, &g, 1), g[0] != 0 { pairs.append((g[0], u)) }
    }
    let map = "/CIDInit /ProcSet findresource begin 12 dict begin begincmap /CMapName /Adobe-Identity-UCS def /CMapType 2 def\n"
        + "1 begincodespacerange <0000> <FFFF> endcodespacerange\n\(pairs.count) beginbfchar\n"
        + pairs.map { String(format: "<%04X> <%04X>", $0.0, $0.1) }.joined(separator: "\n") + "\nendbfchar endcmap CMapName currentdict /CMap defineresource pop end end\n"
    let object = text.range(of: #"(\d+) 0 obj\s*<<\s*/Type /Font /Subtype /Type0[^>]*>>"#, options: .regularExpression)!
    let whole = String(text[object])
    let number = Int(whole.prefix { $0.isNumber })!
    let size = Int(text.range(of: #"/Size (\d+)"#, options: .regularExpression).map { text[$0].dropFirst(6) } ?? "0")!
    let root = String(text[text.range(of: #"/Root \d+ 0 R"#, options: .regularExpression)!])
    let previous = text.components(separatedBy: "startxref").last!.trimmingCharacters(in: .whitespacesAndNewlines).prefix { $0.isNumber }
    var added = "\n"
    var places: [Int] = []
    places.append(file.count + added.utf8.count)
    added += "\(number) 0 obj\n" + whole.dropFirst("\(number) 0 obj".count).dropLast(2).trimmingCharacters(in: .whitespacesAndNewlines) + " /ToUnicode \(size) 0 R >>\nendobj\n"
    places.append(file.count + added.utf8.count)
    added += "\(size) 0 obj\n<< /Length \(map.utf8.count) >>\nstream\n\(map)endstream\nendobj\n"
    let table = file.count + added.utf8.count
    added += "xref\n\(number) 1\n" + String(format: "%010d 00000 n \n", places[0]) + "\(size) 1\n" + String(format: "%010d 00000 n \n", places[1])
    added += "trailer\n<< /Size \(size + 1) \(root) /Prev \(previous) >>\nstartxref\n\(table)\n%%EOF\n"
    file.append(added.data(using: .utf8)!)
    try! file.write(to: out)
}
