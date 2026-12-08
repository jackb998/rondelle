import PDFKit
// pdftxt PDF: "pages N", each page's size, then its text (PDFKit), page by page.
let doc = PDFDocument(url: URL(fileURLWithPath: CommandLine.arguments[1]))!
print("pages \(doc.pageCount)")
for i in 0..<doc.pageCount {
    let page = doc.page(at: i)!
    let box = page.bounds(for: .cropBox)
    print("== page \(i + 1) \(Int(box.width))x\(Int(box.height))")
    print(page.string ?? "")
}
