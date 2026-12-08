import PDFKit
// findpos PDF TEXT: where TEXT is first found (PDFKit): its page (from 1), its box rounded to points and the font of
// its first letter, or «assente». For «Traduci» (C4): a part left out is where it was and as it looked.
let doc = PDFDocument(url: URL(fileURLWithPath: CommandLine.arguments[1]))!
let wanted = CommandLine.arguments[2]
guard let found = doc.findString(wanted, withOptions: []).first, let page = found.pages.first else { print("assente"); exit(0) }
let box = found.bounds(for: page)
let font = (found.attributedString?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.fontName ?? "-"
print("p\(doc.index(for: page) + 1) \(Int(box.minX.rounded())) \(Int(box.minY.rounded())) \(Int(box.width.rounded())) \(Int(box.height.rounded())) \(font)")
