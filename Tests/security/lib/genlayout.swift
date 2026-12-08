import AppKit
// genlayout OUT.pdf: four pages in French. 1: a heading underlined by a drawn line, two columns of text, a frame, a
// figure alone; 2: text on a gradient (redrawn as a picture); 3: a scan (only a picture of text); 4: white text inside a
// dark picture (slides saved as images); 5: a contents list, each entry ending in leader dots and its page number.
let out = URL(fileURLWithPath: CommandLine.arguments[1])
let left = "Le jardin est très beau au printemps, et les oiseaux chantent toute la journée dans les arbres du parc."
let right = "Nous sommes partis tôt le matin pour voir le lever du soleil sur la montagne avec nos amis."
func text(_ ctx: CGContext, _ string: String, _ rect: CGRect, size: CGFloat = 12, bold: Bool = false, color: NSColor = .black) {
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    let font = bold ? NSFont(name: "Helvetica-Bold", size: size)! : NSFont(name: "Helvetica", size: size)!
    NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color]).draw(in: rect)
    NSGraphicsContext.restoreGraphicsState()
}
var box = CGRect(x: 0, y: 0, width: 595, height: 842)
let ctx = CGContext(out as CFURL, mediaBox: &box, nil)!
ctx.beginPage(mediaBox: &box)
text(ctx, "Rapport de la semaine", CGRect(x: 60, y: 760, width: 300, height: 24), size: 16, bold: true)
ctx.setStrokeColor(gray: 0, alpha: 1); ctx.setLineWidth(0.8)
ctx.move(to: CGPoint(x: 60, y: 763)); ctx.addLine(to: CGPoint(x: 245, y: 763)); ctx.strokePath()
text(ctx, left, CGRect(x: 60, y: 600, width: 220, height: 140))
text(ctx, right, CGRect(x: 320, y: 600, width: 220, height: 140))
ctx.stroke(CGRect(x: 50, y: 590, width: 500, height: 160))
text(ctx, "2 450,75", CGRect(x: 60, y: 540, width: 200, height: 20))
ctx.endPage()
ctx.beginPage(mediaBox: &box)
let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [CGColor(srgbRed: 0.8, green: 0.9, blue: 1, alpha: 1),
                          CGColor(srgbRed: 1, green: 0.95, blue: 0.8, alpha: 1)] as CFArray, locations: nil)!
ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 842), end: CGPoint(x: 595, y: 0), options: [])
text(ctx, left, CGRect(x: 60, y: 600, width: 470, height: 140), size: 14)
ctx.endPage()
let bmp = CGContext(data: nil, width: 1240, height: 1754, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
bmp.setFillColor(CGColor(gray: 1, alpha: 1)); bmp.fill(CGRect(x: 0, y: 0, width: 1240, height: 1754))
bmp.scaleBy(x: 1240 / 595, y: 1754 / 842)
text(bmp, right, CGRect(x: 60, y: 600, width: 470, height: 140), size: 16)
let scan = bmp.makeImage()!
ctx.beginPage(mediaBox: &box)
ctx.draw(scan, in: box)
ctx.endPage()
bmp.setFillColor(CGColor(srgbRed: 0.12, green: 0.1, blue: 0.08, alpha: 1)); bmp.fill(CGRect(x: 0, y: 0, width: 595, height: 842))
text(bmp, left, CGRect(x: 60, y: 600, width: 470, height: 140), size: 16, color: .white)
let slide = bmp.makeImage()!
ctx.beginPage(mediaBox: &box)
ctx.draw(slide, in: box)
ctx.endPage()
ctx.beginPage(mediaBox: &box)
text(ctx, "Sommaire", CGRect(x: 60, y: 760, width: 300, height: 24), size: 16, bold: true)
for (n, entry) in ["Introduction . . . . . . . . . . . . . . . . 3", "Le jardin au printemps . . . . . . . . . 7",
                   "La montagne en hiver . . . . . . . . . . 12"].enumerated() {
    text(ctx, entry, CGRect(x: 60, y: 720 - CGFloat(n) * 15, width: 300, height: 16))
}
ctx.endPage()
ctx.closePDF()
