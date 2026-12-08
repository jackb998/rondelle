import AppKit

/// A page's pixels for «Traduci» on text that is part of a picture: what colour the letters are, how heavy, and
/// painting them out. RGBA, memory rows top down, so a point from the page's top left times `k` is a pixel.
final class PageBitmap {
    typealias RGB = (r: Float, g: Float, b: Float)

    let context: CGContext
    let width: Int
    let height: Int
    let k: CGFloat
    private let bytes: UnsafeMutablePointer<UInt8>
    private let rowBytes: Int

    init?(_ image: CGImage, pageWidth: CGFloat) {
        guard pageWidth > 0,
              let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let data = context.data else { return nil }
        self.context = context
        width = image.width
        height = image.height
        k = CGFloat(image.width) / pageWidth
        bytes = data.assumingMemoryBound(to: UInt8.self)
        rowBytes = context.bytesPerRow
    }

    func get(_ x: Int, _ y: Int) -> RGB {
        let p = bytes + y * rowBytes + x * 4
        return (Float(p[0]), Float(p[1]), Float(p[2]))
    }

    private func put(_ x: Int, _ y: Int, _ c: RGB) {
        let p = bytes + y * rowBytes + x * 4
        p[0] = UInt8(max(0, min(255, c.r.rounded())))
        p[1] = UInt8(max(0, min(255, c.g.rounded())))
        p[2] = UInt8(max(0, min(255, c.b.rounded())))
    }

    static func distance(_ a: RGB, _ b: RGB) -> Float { max(abs(a.r - b.r), abs(a.g - b.g), abs(a.b - b.b)) }

    /// Rules for the letters' and the ground's colour (the ground read around a line, letters drawn with contrast),
    /// switched off for measuring with `RONDELLE_B_OFF` (test builds only).
    #if DEBUG
    static let colourRules = ProcessInfo.processInfo.environment["RONDELLE_B_OFF"] == nil
    #else
    static let colourRules = true
    #endif

    struct Box { var x0, y0, x1, y1: Int }

    /// A rectangle in points as pixels, inside the picture.
    func box(_ r: CGRect) -> Box? {
        guard !r.isNull, r.width > 0, r.height > 0 else { return nil }
        let b = Box(x0: max(0, Int((r.minX * k).rounded(.down))), y0: max(0, Int((r.minY * k).rounded(.down))),
                    x1: min(width - 1, Int((r.maxX * k).rounded(.up))), y1: min(height - 1, Int((r.maxY * k).rounded(.up))))
        return b.x1 > b.x0 && b.y1 > b.y0 ? b : nil
    }

    /// The commonest shade on the ring just outside a box, averaged within that shade: the paper under the text.
    func paper(_ b: Box) -> RGB {
        var counts: [UInt32: (n: Int, r: Float, g: Float, b: Float)] = [:]
        func sample(_ x: Int, _ y: Int) {
            guard x >= 0, y >= 0, x < width, y < height else { return }
            let c = get(x, y)
            let key = (UInt32(c.r) >> 3) << 10 | (UInt32(c.g) >> 3) << 5 | UInt32(c.b) >> 3
            var v = counts[key] ?? (0, 0, 0, 0)
            v.n += 1; v.r += c.r; v.g += c.g; v.b += c.b
            counts[key] = v
        }
        let x0 = b.x0 - 2, x1 = b.x1 + 2, y0 = b.y0 - 2, y1 = b.y1 + 2
        for x in stride(from: x0, through: x1, by: max(1, (x1 - x0) / 300)) { sample(x, y0); sample(x, y1) }
        for y in stride(from: y0, through: y1, by: max(1, (y1 - y0) / 60)) { sample(x0, y); sample(x1, y) }
        guard let best = counts.max(by: { ($0.value.n, $0.key) < ($1.value.n, $1.key) })?.value, best.n > 0 else { return (255, 255, 255) }
        let n = Float(best.n)
        return (best.r / n, best.g / n, best.b / n)
    }

    /// Letters so tight and heavy that they are most of their own line (condensed bold capitals, a short bold word):
    /// the commonest colour inside is theirs, and the paper shows only between them. Told from a label's pill by those
    /// gaps: between a pill's letters is the pill's colour, here the paper around the line, from top to bottom. The
    /// paper (what the letters stand out from), or nil when the inside's commonest colour is the ground.
    func paperUnderInk(_ core: Box) -> RGB? {
        guard Self.colourRules else { return nil }
        let ring = paper(core)
        let inside = commonest(core)
        guard Self.distance(inside, ring) > 30 else { return nil }
        // The ring mostly of one shade (the paper, not a photo; an icon or a rule may come close on one side).
        var same = 0, all = 0
        let x0 = core.x0 - 2, x1 = core.x1 + 2, y0 = core.y0 - 2, y1 = core.y1 + 2
        func sample(_ x: Int, _ y: Int) {
            guard x >= 0, y >= 0, x < width, y < height else { return }
            all += 1
            if Self.distance(get(x, y), ring) < 15 { same += 1 }
        }
        for x in stride(from: x0, through: x1, by: max(1, (x1 - x0) / 300)) { sample(x, y0); sample(x, y1) }
        for y in stride(from: y0, through: y1, by: max(1, (y1 - y0) / 60)) { sample(x0, y); sample(x1, y) }
        #if DEBUG
        if same * 2 < all, ProcessInfo.processInfo.environment["RONDELLE_ERASE_TRACE"] != nil {
            fputs("inchiostro-pieno y\(Int(CGFloat(core.y0) / k)) x\(Int(CGFloat(core.x0) / k)) anello \(Int(ring.r)),\(Int(ring.g)),\(Int(ring.b)) misto \(same)/\(all)\n", stderr)
        }
        #endif
        guard same * 2 >= all else { return nil }
        // Columns of the ring's colour between the first letter and the last, in two places at least: from the top
        // through the letters' middle, or from their middle to the bottom (a rule may run just under the letters, an
        // icon end just above them). A white letter's stem on a pill doesn't reach the ring: the pill is above and
        // below it. (Closer to the ring than to the letters: between condensed letters the gap keeps some of their
        // colour.)
        let h = core.y1 - core.y0
        let limit = max(40, Self.distance(inside, ring) * 0.6)
        func clearRows(_ x: Int, _ from: Int, _ to: Int) -> Bool { (from...to).allSatisfy { Self.distance(get(x, $0), ring) < limit } }
        let clear = (core.x0...core.x1).map { x in clearRows(x, core.y0, core.y1 - h / 4) || clearRows(x, core.y0 + h / 4, core.y1) }
        guard let first = clear.firstIndex(of: false), let last = clear.lastIndex(of: false), last > first else { return nil }
        var runs = 0
        for i in first...last where clear[i] && !clear[i - 1] { runs += 1 }
        #if DEBUG
        if ProcessInfo.processInfo.environment["RONDELLE_ERASE_TRACE"] != nil {
            fputs("inchiostro-pieno y\(Int(CGFloat(core.y0) / k)) x\(Int(CGFloat(core.x0) / k)) anello \(Int(ring.r)),\(Int(ring.g)),\(Int(ring.b)) varchi \(runs)\n", stderr)
        }
        #endif
        return runs >= 2 ? ring : nil
    }

    /// A colour for the letters that can be seen on what they sit on: one within 40 of that ground (letters read as
    /// the paper, a title's halo or outline taken for its letters) gives way to the letters' dark or light extreme,
    /// when that one stands out clearly in lightness (white letters on a pastel pill, by some 40, stand out little by
    /// design, and stay).
    func readable(_ color: NSColor, in r: CGRect) -> NSColor {
        guard Self.colourRules, let inner = box(r), let c = color.usingColorSpace(.sRGB) else { return color }
        let rgb: RGB = (Float(c.redComponent * 255), Float(c.greenComponent * 255), Float(c.blueComponent * 255))
        let ground = paperUnderInk(inner) ?? commonest(inner)
        guard Self.distance(rgb, ground) < 40, let ink = extremeInk(in: inner, ground: ground), abs(Self.lum(ink) - Self.lum(ground)) >= 60 else { return color }
        #if DEBUG
        if ProcessInfo.processInfo.environment["RONDELLE_SIZE_TRACE"] != nil {
            fputs("contrasto y\(Int(r.minY)) da \(Int(rgb.r)),\(Int(rgb.g)),\(Int(rgb.b)) a \(Int(ink.r)),\(Int(ink.g)),\(Int(ink.b)) fondo \(Int(ground.r)),\(Int(ground.g)),\(Int(ground.b))\n", stderr)
        }
        #endif
        return NSColor(srgbRed: CGFloat(ink.r / 255), green: CGFloat(ink.g / 255), blue: CGFloat(ink.b / 255), alpha: 1)
    }

    /// The commonest shade inside a box, averaged within that shade; leaving out one colour (the page around a pill)
    /// when asked.
    func commonest(_ b: Box, off excluded: RGB? = nil) -> RGB {
        var counts: [UInt32: (n: Int, r: Float, g: Float, b: Float)] = [:]
        for y in stride(from: b.y0, through: b.y1, by: 2) {
            for x in stride(from: b.x0, through: b.x1, by: 2) {
                let c = get(x, y)
                if let excluded, Self.distance(c, excluded) < 15 { continue }
                let key = (UInt32(c.r) >> 3) << 10 | (UInt32(c.g) >> 3) << 5 | UInt32(c.b) >> 3
                var v = counts[key] ?? (0, 0, 0, 0)
                v.n += 1; v.r += c.r; v.g += c.g; v.b += c.b
                counts[key] = v
            }
        }
        guard let best = counts.max(by: { ($0.value.n, $0.key) < ($1.value.n, $1.key) })?.value, best.n > 0 else { return (255, 255, 255) }
        let n = Float(best.n)
        return (best.r / n, best.g / n, best.b / n)
    }

    struct Ink {
        var color: NSColor
        /// Where the letters are, in points.
        var rect: CGRect
        /// The share of the letters' rectangle they cover: bold letters cover more.
        var density: CGFloat
    }

    /// The letters inside a rectangle: the pixels far from the paper around it. Nil when nothing stands out (text
    /// that isn't seen: hidden, white on white, clipped away).
    static func lum(_ c: RGB) -> Float { 0.3 * c.r + 0.59 * c.g + 0.11 * c.b }

    /// What letters in a box stand out from: the paper around it, or, for text on a box drawn tightly around it (a
    /// coloured label), the box's own commonest colour, as what stands out from the page is the whole box. On a
    /// light page the letters on such a box are then only what goes the letters' way in lightness (`side` -1 darker,
    /// 1 lighter, 0 either way), and by a tenth of the letters' own difference in lightness, at least 12 (`lift`): a yellow
    /// label is as far from the white page around it as from its black letters, and its outline a little darker.
    private func ground(_ b: Box, threshold: Float) -> (paper: RGB, side: Float, lift: Float) {
        let paper = paper(b)
        var far = 0
        for y in stride(from: b.y0, through: b.y1, by: 2) {
            for x in stride(from: b.x0, through: b.x1, by: 2) where Self.distance(get(x, y), paper) > threshold { far += 1 }
        }
        guard far * 4 * 2 > (b.x1 - b.x0 + 1) * (b.y1 - b.y0 + 1) else { return (paper, 0, 0) }
        let own = commonest(b)
        // (Only on a label of its own colour: bold letters on the paper keep their soft edges.)
        guard lightPage, Self.distance(own, pagePaper) > 30, let letters = extremeInk(in: b, ground: own) else { return (own, 0, 0) }
        return (own, Self.lum(letters) < Self.lum(own) ? -1 : 1, max(12, abs(Self.lum(letters) - Self.lum(own)) * 0.1))
    }

    /// A letter's pixel against what the letters stand out from (see `ground`).
    private func isInk(_ c: RGB, _ g: (paper: RGB, side: Float, lift: Float), threshold: Float) -> Bool {
        Self.distance(c, g.paper) > threshold && (g.side == 0 || (Self.lum(c) - Self.lum(g.paper)) * g.side > g.lift)
    }

    func ink(in r: CGRect, threshold: Float = 48) -> Ink? {
        guard let b = box(r) else { return nil }
        let g = ground(b, threshold: threshold)
        let paper = g.paper
        var n = 0, strongest: Float = 0
        var minX = Int.max, minY = Int.max, maxX = -1, maxY = -1
        for y in b.y0...b.y1 {
            for x in b.x0...b.x1 {
                let c = get(x, y)
                guard isInk(c, g, threshold: threshold) else { continue }
                let d = Self.distance(c, paper)
                n += 1
                strongest = max(strongest, d)
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard n >= 3 else { return nil }
        // The colour of the letters' cores, not of their soft edges.
        var sum: RGB = (0, 0, 0)
        var m: Float = 0
        for y in minY...maxY {
            for x in minX...maxX {
                let c = get(x, y)
                guard Self.distance(c, paper) >= strongest * 0.75, isInk(c, g, threshold: threshold) else { continue }
                sum.r += c.r; sum.g += c.g; sum.b += c.b; m += 1
            }
        }
        let color = NSColor(srgbRed: CGFloat(sum.r / m / 255), green: CGFloat(sum.g / m / 255), blue: CGFloat(sum.b / m / 255), alpha: 1)
        let rect = CGRect(x: CGFloat(minX) / k, y: CGFloat(minY) / k, width: CGFloat(maxX - minX + 1) / k, height: CGFloat(maxY - minY + 1) / k)
        return Ink(color: color, rect: rect, density: CGFloat(n) / CGFloat((maxX - minX + 1) * (maxY - minY + 1)))
    }

    /// The band of rows where the letters are densest (their x-height, or capitals' height), in points: steadier
    /// than the letters' full height, which a slash, an accent or a bracket changes.
    func core(of ink: Ink, threshold: Float = 48) -> (top: CGFloat, bottom: CGFloat, stroke: CGFloat, slant: CGFloat)? {
        guard let b = box(ink.rect) else { return nil }
        let g = ground(b, threshold: threshold)
        func inked(_ x: Int, _ y: Int) -> Bool { isInk(get(x, y), g, threshold: threshold) }
        let rows = (b.y0...b.y1).map { y in (b.x0...b.x1).reduce(0) { $0 + (inked($1, y) ? 1 : 0) } }
        guard rows.count > 2, let most = rows.max(), most > 0 else { return nil }
        // Where the ink grows most going down (the small letters' top) and where it drops most (the baseline):
        // capitals and ascenders above, descenders below, add only small steps.
        let first = rows.indices.max { (rows[$0] - ($0 > 0 ? rows[$0 - 1] : 0)) < (rows[$1] - ($1 > 0 ? rows[$1 - 1] : 0)) } ?? 0
        // The baseline: the lowest row still about half as dense as the densest (descenders are sparse).
        let last = rows.indices.last { Double(rows[$0]) >= Double(most) * 0.45 } ?? rows.count - 1
        #if DEBUG
        if last <= first, ProcessInfo.processInfo.environment["RONDELLE_SIZE_TRACE"] != nil {
            fputs("banda y\(Int(ink.rect.minY)) fondo \(Int(g.paper.r)),\(Int(g.paper.g)),\(Int(g.paper.b)) lato \(Int(g.side)) righe \(rows.map(String.init).joined(separator: ","))\n", stderr)
        }
        #endif
        guard last > first else { return nil }
        // How thick the strokes are against the band's height: bold letters' are thicker, whatever the letters.
        var runs: [Int] = []
        for j in first...last {
            var run = 0
            for x in b.x0...b.x1 {
                if inked(x, b.y0 + j) { run += 1 } else if run > 0 { runs.append(run); run = 0 }
            }
            if run > 0 { runs.append(run) }
        }
        runs.sort()
        let stroke = runs.isEmpty ? 0 : CGFloat(runs[runs.count / 2]) / CGFloat(last - first + 1)
        // Slant: how far right the band's top third sits against its bottom third, letters averaging out over a line.
        let band = last - first + 1
        func meanX(_ from: Int, _ to: Int) -> CGFloat? {
            var sum = 0, n = 0
            for j in from..<to { for x in b.x0...b.x1 where inked(x, b.y0 + j) { sum += x; n += 1 } }
            return n > 0 ? CGFloat(sum) / CGFloat(n) : nil
        }
        var slant: CGFloat = 0
        if band >= 6, let top = meanX(first, first + band / 3), let low = meanX(last + 1 - band / 3, last + 1) { slant = (top - low) / CGFloat(band) }
        return (CGFloat(b.y0 + first) / k, CGFloat(b.y0 + last + 1) / k, stroke, slant)
    }

    /// How a line's ink spreads over its rows (F2): the share of it in each tenth of `unit` (the small letters' or
    /// the capitals' height, points) from two units above `baseline` to 0.6 below it.
    func profile(of ink: Ink, baseline: CGFloat, unit: CGFloat, threshold: Float = 48) -> [Float]? {
        guard unit > 0, let b = box(ink.rect) else { return nil }
        let g = ground(b, threshold: threshold)
        var bins = [Float](repeating: 0, count: 26)
        for y in b.y0...b.y1 {
            let t = (baseline * k - (CGFloat(y) + 0.5)) / (unit * k)
            let bin = Int(((2 - t) * 10).rounded(.down))
            guard bin >= 0, bin < 26 else { continue }
            var n = 0
            for x in b.x0...b.x1 where isInk(get(x, y), g, threshold: threshold) { n += 1 }
            bins[bin] += Float(n)
        }
        let total = bins.reduce(0, +)
        return total > 0 ? bins.map { $0 / total } : nil
    }

    /// What each pixel of a box would be without what is drawn inside it: the edges just outside, smoothed along
    /// themselves and blended across.
    func estimate(_ b: Box) -> [RGB] {
        let w = b.x1 - b.x0 + 1, h = b.y1 - b.y0 + 1
        // Along each edge, the pixel nearby closest to the area's own background: an edge crossing the letters of
        // the next line doesn't carry them in.
        let ground = commonest(b)
        let paperOfPage = pagePaper
        func edge(_ count: Int, _ at: (Int) -> RGB) -> [RGB] {
            let raw = (0..<count).map(at)
            return (0..<count).map { i in
                let nearest = raw[max(0, i - 7)...min(count - 1, i + 7)].min { Self.distance($0, ground) < Self.distance($1, ground) }!
                // An edge outside a tight coloured label: the label's colour, not the page beyond it.
                return Self.distance(nearest, ground) > 40 && Self.distance(nearest, paperOfPage) < 25 ? ground : nearest
            }
        }
        let top = edge(w) { self.get(b.x0 + $0, max(0, b.y0 - 1)) }
        let bottom = edge(w) { self.get(b.x0 + $0, min(self.height - 1, b.y1 + 1)) }
        let left = edge(h) { self.get(max(0, b.x0 - 1), b.y0 + $0) }
        let right = edge(h) { self.get(min(self.width - 1, b.x1 + 1), b.y0 + $0) }
        var out = [RGB](repeating: (0, 0, 0), count: w * h)
        for j in 0..<h {
            for i in 0..<w {
                let wt = 1 / Float(j + 1), wb = 1 / Float(h - j), wl = 1 / Float(i + 1), wr = 1 / Float(w - i)
                let t = top[i], bo = bottom[i], l = left[j], ri = right[j]
                let sum = wt + wb + wl + wr
                out[j * w + i] = ((t.r * wt + bo.r * wb + l.r * wl + ri.r * wr) / sum,
                                  (t.g * wt + bo.g * wb + l.g * wl + ri.g * wr) / sum,
                                  (t.b * wt + bo.b * wb + l.b * wl + ri.b * wr) / sum)
            }
        }
        return out
    }

    /// The share of a box that isn't the page's paper.
    func offPaper(_ b: Box) -> Float {
        var off = 0, all = 0
        for y in stride(from: b.y0, through: b.y1, by: 2) {
            for x in stride(from: b.x0, through: b.x1, by: 2) { all += 1; if Self.distance(get(x, y), pagePaper) >= 15 { off += 1 } }
        }
        return all > 0 ? Float(off) / Float(all) : 0
    }

    /// One column of a pill: the pill's own colour just inside its outline above the letters (`a`, on row `ya`) and
    /// below them (`z`, on row `yz`).
    struct PillColumn { var x: Int; var ya: Int; var a: RGB; var yz: Int; var z: RGB }

    /// The pill around a line, column by column; nil when the line isn't on a pill (the paper isn't reached a little
    /// above and below it, or the outline isn't one closed shape). `ground` is the pill's commonest colour; `closest`
    /// picks, above and below the letters, the pixel closest to it (dark letters may reach in) rather than fixed rows
    /// (a pastel gradient under white letters, far from its commonest colour at one end).
    func pill(_ core: Box, ground: RGB, closest: Bool = true) -> [PillColumn]? {
        let h = core.y1 - core.y0 + 1
        let reach = max(3, h / 2)
        var spans: [(x: Int, top: Int, bottom: Int)] = []
        let middle = (core.y0 + core.y1) / 2
        func paper(_ x: Int, _ y: Int) -> Bool { Self.distance(get(x, y), pagePaper) < 15 }
        // Rules of a light page (labels as pills there); a slide's dark ground keeps the plain ones.
        let light = lightPage
        // A band of paper, not a table's thin rule between two cells.
        let thick = max(3, h / 8)
        func clear(_ x: Int, _ from: Int, _ step: Int) -> Bool {
            (0..<thick).allSatisfy { let y = from + $0 * step; return y >= 0 && y < height && paper(x, y) }
        }
        for x in core.x0...core.x1 {
            // From the paper outside towards the line: the pill's edge (white letters inside look like the paper). On a
            // light page the paper nearest the line, as more text or another pill may come soon after.
            var above = max(0, core.y0 - reach), below = min(height - 1, core.y1 + reach)
            if light {
                guard let a = stride(from: core.y0 - 1, through: max(0, core.y0 - reach), by: -1).first(where: { clear(x, $0, -1) }),
                      let b = stride(from: core.y1 + 1, through: min(height - 1, core.y1 + reach), by: 1).first(where: { clear(x, $0, 1) }) else { continue }
                above = a; below = b
            } else {
                guard paper(x, above), paper(x, below) else { continue }
            }
            var top = above, bottom = below
            while top < middle, paper(x, top) { top += 1 }
            while bottom > middle, paper(x, bottom) { bottom -= 1 }
            if top < middle, bottom > middle { spans.append((x, top, bottom)) }
        }
        // Most columns closed above and below by the paper, along two straight edges: a pill. Otherwise a panel, a
        // photo or plain letters, painted the usual way.
        #if DEBUG
        if spans.count * 10 < (core.x1 - core.x0 + 1) * 7, ProcessInfo.processInfo.environment["RONDELLE_ERASE_TRACE"] != nil {
            fputs("pillola y\(Int(CGFloat(core.y0) / k)) x\(Int(CGFloat(core.x0) / k)) colonne \(spans.count)/\(core.x1 - core.x0 + 1)\n", stderr)
        }
        #endif
        guard spans.count * 10 >= (core.x1 - core.x0 + 1) * 7, let first = spans.first, let last = spans.last else { return nil }
        let tops = spans.map(\.top).sorted(), bottoms = spans.map(\.bottom).sorted()
        let top = tops[tops.count / 2], bottom = bottoms[bottoms.count / 2]
        let straight = spans.filter { abs($0.top - top) <= 3 && abs($0.bottom - bottom) <= 3 }.count
        // One shape: every column between its ends closed (dark bold letters on the paper close most columns too,
        // but not the gaps between words and letters).
        let holes = (last.x - first.x + 1) - spans.count
        #if DEBUG
        if ProcessInfo.processInfo.environment["RONDELLE_ERASE_TRACE"] != nil {
            fputs("pillola y\(Int(CGFloat(core.y0) / k)) x\(Int(CGFloat(core.x0) / k)) colonne \(spans.count)/\(core.x1 - core.x0 + 1) dritte \(straight) buchi \(holes)\n", stderr)
        }
        #endif
        guard straight * 10 >= (core.x1 - core.x0 + 1) * 6, bottom - top >= h / 2, !light || holes * 25 <= last.x - first.x + 1 else { return nil }
        return spans.compactMap { s in
            // Inside the pill's outline, above and below the letters: on a light page in each band the pixel closest
            // to the pill's colour (letters reaching into the band, or the outline's soft edge, are not the pill).
            let margin = max(2, (s.bottom - s.top) / 6)
            guard light, closest else {
                let ya = min(s.top + margin, s.bottom), yz = max(s.bottom - margin, s.top)
                return yz - ya >= 2 ? PillColumn(x: s.x, ya: ya, a: get(s.x, ya), yz: yz, z: get(s.x, yz)) : nil
            }
            guard s.bottom - s.top - 2 * margin >= 2 else { return nil }
            let ya = (s.top + 1...s.top + margin).min { Self.distance(get(s.x, $0), ground) < Self.distance(get(s.x, $1), ground) }!
            let yz = (s.bottom - margin...s.bottom - 1).min { Self.distance(get(s.x, $0), ground) < Self.distance(get(s.x, $1), ground) }!
            return PillColumn(x: s.x, ya: ya, a: get(s.x, ya), yz: yz, z: get(s.x, yz))
        }
    }

    /// See `erase`: the pill around a line, repainted column by column from its colour above the letters to its
    /// colour below them. False when the line isn't on a pill.
    func paintPill(_ core: Box, ground: RGB, closest: Bool) -> Bool {
        guard let columns = pill(core, ground: ground, closest: closest) else { return false }
        for c in columns {
            for y in c.ya...c.yz {
                let f = Float(y - c.ya) / Float(c.yz - c.ya)
                put(c.x, y, (c.a.r + (c.z.r - c.a.r) * f, c.a.g + (c.z.g - c.a.g) * f, c.a.b + (c.z.b - c.a.b) * f))
            }
        }
        return true
    }

    /// The letters' colour on a ground: the lightest or the darkest pixels, whichever stand out more in lightness
    /// (white letters on a pastel gradient: the gradient's far end differs more in hue, the letters in lightness).
    func extremeInk(in b: Box, ground: RGB) -> RGB? {
        func lum(_ c: RGB) -> Float { 0.3 * c.r + 0.59 * c.g + 0.11 * c.b }
        var pixels: [RGB] = []
        for y in b.y0...b.y1 { for x in b.x0...b.x1 { pixels.append(get(x, y)) } }
        guard pixels.count >= 12 else { return nil }
        pixels.sort { lum($0) < lum($1) }
        let n = max(1, pixels.count / 12)
        func mean(_ s: ArraySlice<RGB>) -> RGB {
            let c = Float(s.count)
            return (s.reduce(0) { $0 + $1.r } / c, s.reduce(0) { $0 + $1.g } / c, s.reduce(0) { $0 + $1.b } / c)
        }
        let dark = mean(pixels.prefix(n)), light = mean(pixels.suffix(n))
        let g = lum(ground)
        let best = g - lum(dark) >= lum(light) - g ? dark : light
        return abs(lum(best) - g) >= 12 ? best : nil
    }

    /// The letters' colour against what is right around them (white text on a gradient bar).
    func letterColor(in r: CGRect) -> NSColor? {
        let pad = max(2, r.height * k * 0.2) / k
        guard var b = box(r.insetBy(dx: -pad, dy: -pad)) else { return nil }
        #if DEBUG
        func trace(_ s: String, _ c: RGB) {
            if ProcessInfo.processInfo.environment["RONDELLE_COLOR_TRACE"] != nil { fputs("lettere y\(Int(r.minY)) \(s) \(Int(c.r)),\(Int(c.g)),\(Int(c.b))\n", stderr) }
        }
        #else
        func trace(_ s: String, _ c: RGB) {}
        #endif
        // Tight heavy letters on the paper: the letters are what stands out from the paper around the line.
        if let inner = box(r), let paper = paperUnderInk(inner), let ink = extremeInk(in: inner, ground: paper) {
            trace("pieno", ink)
            return NSColor(srgbRed: CGFloat(ink.r / 255), green: CGFloat(ink.g / 255), blue: CGFloat(ink.b / 255), alpha: 1)
        }
        // On a light page, a pill around the line: the letters against the pill's own colour in each column, between
        // its colour above them and below them (white letters would count as the paper, a gradient's far end or the
        // white page around a yellow pill as the letters).
        if lightPage, let inner = box(r), let columns = pill(inner, ground: commonest(inner, off: pagePaper)) {
            func fill(_ c: PillColumn, _ y: Int) -> RGB {
                let f = Float(y - c.ya) / Float(c.yz - c.ya)
                return (c.a.r + (c.z.r - c.a.r) * f, c.a.g + (c.z.g - c.a.g) * f, c.a.b + (c.z.b - c.a.b) * f)
            }
            var strongest: Float = 0
            for c in columns { for y in c.ya...c.yz { strongest = max(strongest, Self.distance(get(c.x, y), fill(c, y))) } }
            if strongest > 25 {
                var sum: RGB = (0, 0, 0)
                var n: Float = 0
                for c in columns {
                    // (Their cores only: white letters' soft edges take the pill's tint.)
                    for y in c.ya...c.yz where Self.distance(get(c.x, y), fill(c, y)) >= strongest * 0.9 {
                        let p = get(c.x, y); sum.r += p.r; sum.g += p.g; sum.b += p.b; n += 1
                    }
                }
                trace("pillola", (sum.r / n, sum.g / n, sum.b / n))
                return NSColor(srgbRed: CGFloat(sum.r / n / 255), green: CGFloat(sum.g / n / 255), blue: CGFloat(sum.b / n / 255), alpha: 1)
            }
        }
        var local: [RGB]
        // On a pill just larger than its text, the ring around the line is the page: the pill would be the «letters».
        // There the ground is the pill's own colour.
        // A pill a little larger than its letters: just around them not the paper, further out the paper.
        let near = box(r.insetBy(dx: -r.height * 0.15, dy: -r.height * 0.15)).map { paper($0) }
        let farther = box(r.insetBy(dx: -r.height * 0.9, dy: -r.height * 0.9)).map { paper($0) }
        let roomy = near.map { Self.distance($0, pagePaper) > 15 } == true && farther.map { Self.distance($0, pagePaper) < 20 } == true
        // (Or a box read as the letters' own: mostly not the paper, the pill itself.)
        if let inner = box(r), case let ground = commonest(inner, off: roomy || offPaper(inner) > 0.5 ? pagePaper : nil),
           Self.distance(ground, pagePaper) > 30, roomy || Self.distance(paper(b), pagePaper) < 20 {
            if let ink = extremeInk(in: inner, ground: ground) {
                trace("riquadro fondo \(Int(ground.r)),\(Int(ground.g)),\(Int(ground.b))", ink)
                return NSColor(srgbRed: CGFloat(ink.r / 255), green: CGFloat(ink.g / 255), blue: CGFloat(ink.b / 255), alpha: 1)
            }
            b = inner
            local = [RGB](repeating: ground, count: (b.x1 - b.x0 + 1) * (b.y1 - b.y0 + 1))
        } else {
            local = estimate(b)
        }
        let w = b.x1 - b.x0 + 1
        var strongest: Float = 0
        for j in 0...(b.y1 - b.y0) { for i in 0..<w { strongest = max(strongest, Self.distance(get(b.x0 + i, b.y0 + j), local[j * w + i])) } }
        guard strongest > 40 else { return nil }
        var sum: RGB = (0, 0, 0)
        var n: Float = 0
        for j in 0...(b.y1 - b.y0) {
            for i in 0..<w {
                let c = get(b.x0 + i, b.y0 + j)
                guard Self.distance(c, local[j * w + i]) >= strongest * 0.75 else { continue }
                sum.r += c.r; sum.g += c.g; sum.b += c.b; n += 1
            }
        }
        trace("stima forte \(Int(strongest)) n \(Int(n)) attorno \(Int(local[0].r)),\(Int(local[0].g)),\(Int(local[0].b))", (sum.r / n, sum.g / n, sum.b / n))
        return NSColor(srgbRed: CGFloat(sum.r / n / 255), green: CGFloat(sum.g / n / 255), blue: CGFloat(sum.b / n / 255), alpha: 1)
    }

    /// Where the text starts when the line begins with something set apart (an icon, a check mark): the first ink
    /// after a clear gap within `reach` points of the line's start. Nil when there is none.
    func startAfterMark(of ink: Ink, gap: CGFloat, reach: CGFloat) -> CGFloat? {
        guard let b = box(ink.rect) else { return nil }
        let paper = commonest(Box(x0: max(0, b.x0 - 4), y0: b.y0, x1: min(width - 1, b.x1 + 4), y1: b.y1))
        let columns = (b.x0...b.x1).map { x in (b.y0...b.y1).contains { Self.distance(get(x, $0), paper) > 60 } }
        let need = max(2, Int(gap * k)), limit = min(columns.count, Int(reach * k))
        var empty = 0, seenInk = false
        // The mean colour of the ink in some columns.
        func color(_ from: Int, _ to: Int) -> RGB? {
            var sum: RGB = (0, 0, 0)
            var n: Float = 0
            for x in (b.x0 + from)..<(b.x0 + to) {
                for y in b.y0...b.y1 {
                    let c = get(x, y)
                    if Self.distance(c, paper) > 60 { sum.r += c.r; sum.g += c.g; sum.b += c.b; n += 1 }
                }
            }
            return n > 0 ? (sum.r / n, sum.g / n, sum.b / n) : nil
        }
        for i in 0..<limit {
            if columns[i] {
                // Set apart and of another colour than the text after it: not a short first word.
                if seenInk && empty >= need {
                    guard let mark = color(0, i - empty), let text = color(i, columns.count), Self.distance(mark, text) > 60 else { return nil }
                    return CGFloat(b.x0 + i) / k
                }
                seenInk = true
                empty = 0
            } else if seenInk {
                empty += 1
            }
        }
        return nil
    }

    /// Whether a rectangle is mostly the page's paper (not a photo or a coloured panel).
    func mostlyPaper(_ r: CGRect) -> Bool {
        guard let b = box(r) else { return false }
        var near = 0, all = 0
        for y in stride(from: b.y0, through: b.y1, by: 2) {
            for x in stride(from: b.x0, through: b.x1, by: 2) {
                all += 1
                if Self.distance(get(x, y), pagePaper) < 12 { near += 1 }
            }
        }
        return near * 100 > all * 85
    }

    /// The colour the page has most: its paper.
    lazy var pagePaper: RGB = commonest(Box(x0: 0, y0: 0, x1: width - 1, y1: height - 1))

    /// A page mostly of its paper (a document's page with figures on it), not a slide of photos and panels.
    lazy var paperPage: Bool = offPaper(Box(x0: 0, y0: 0, x1: width - 1, y1: height - 1)) < 0.45

    /// A page on light paper (not a slide's dark ground or a photo): where labels are coloured pills.
    var lightPage: Bool { min(pagePaper.r, pagePaper.g, pagePaper.b) > 235 }

    /// The right edge of a coloured box a line sits in, or nil when it sits on the page's paper.
    func boxEdge(of ink: Ink, baseline: CGFloat, size: CGFloat) -> CGFloat? {
        guard let b = box(ink.rect.insetBy(dx: -2, dy: -2)) else { return nil }
        var ground = paper(b)
        let y = min(height - 1, max(0, Int((baseline - size * 0.3) * k)))
        // A pill only a little larger than its letters: the ring around them reaches the page, but what the letters
        // sit on, and what follows them on the line, is the pill.
        if Self.distance(ground, pagePaper) <= 30, min(pagePaper.r, pagePaper.g, pagePaper.b) > 235, let inner = box(ink.rect) {
            let inside = commonest(inner, off: pagePaper)
            guard Self.distance(inside, pagePaper) > 30, Self.distance(get(min(width - 1, b.x1), y), inside) < 30 else { return nil }
            ground = inside
        }
        guard Self.distance(ground, pagePaper) > 30 else { return nil }
        // A sharp change against the colour just before (a gradient changes slowly and is no edge).
        var x = b.x1, off = 0
        var ref = ground
        while x < width - 1 {
            x += 1
            let c = get(x, y)
            if Self.distance(c, ref) > 30 { off += 1; if off >= 3 { return CGFloat(x - 3) / k } } else {
                off = 0
                ref = (ref.r * 0.8 + c.r * 0.2, ref.g * 0.8 + c.g * 0.2, ref.b * 0.8 + c.b * 0.2)
            }
        }
        return CGFloat(width) / k
    }

    /// Where a label's pill ends when a line starts inside one and goes on outside it on the page («Capitolo 2» then
    /// the chapter's title): the pill's right end, read on a row above the letters. Nil when the line doesn't start on
    /// a pill or doesn't leave it.
    func pillEnd(of ink: Ink, baseline: CGFloat, size: CGFloat) -> CGFloat? {
        // Pills on a light page (a slide's photo or dark ground has no such labels to tell from).
        guard min(pagePaper.r, pagePaper.g, pagePaper.b) > 235 else { return nil }
        let y = min(height - 1, max(0, Int((baseline - size * 0.85) * k)))
        var x = max(0, Int(ink.rect.minX * k) + 2)
        guard Self.distance(get(x, y), pagePaper) >= 15 else { return nil }
        let last = min(width - 1, Int(ink.rect.maxX * k))
        while x < last, Self.distance(get(x, y), pagePaper) >= 15 { x += 1 }
        let end = CGFloat(x) / k
        return end < ink.rect.maxX - size * 2 && end > ink.rect.minX + size * 2 ? end : nil
    }

    /// Whether something is drawn in a rectangle (an icon before a line).
    /// A sign drawn just before a line (a legend's coloured square, a drawn bullet): on this page drawn without its
    /// text, a solid shape about the letters' size, apart from the line, with paper all around it. A rule, a cell's
    /// edge or a larger shape reaches the edges of the place looked at, and isn't one.
    func sign(before x: CGFloat, top: CGFloat, bottom: CGFloat, size: CGFloat) -> Bool {
        guard let b = box(CGRect(x: x - size * 2.4, y: top - size * 0.2, width: size * 2.25, height: bottom - top + size * 0.4)) else { return false }
        let paper = paper(b)
        func ink(_ x: Int, _ y: Int) -> Bool { Self.distance(get(x, y), paper) > 40 }
        let columns = (b.x0...b.x1).map { x in (b.y0...b.y1).contains { ink(x, $0) } }
        // The shape nearest the line: the last run of columns with ink.
        guard let last = columns.lastIndex(of: true) else { return false }
        let first = (columns[..<last].lastIndex(of: false) ?? -1) + 1
        guard first > 0 else { return false }
        let x0 = b.x0 + first, x1 = b.x0 + last
        // The rows of ink around the line's middle (the signs of the lines above and below may come close).
        let inked = (b.y0...b.y1).map { y in (x0...x1).contains { ink($0, y) } }
        let middle = min(inked.count - 1, max(0, Int(((top + bottom) / 2 * k).rounded()) - b.y0))
        guard let centre = (0..<inked.count).filter({ inked[$0] }).min(by: { abs($0 - middle) < abs($1 - middle) }) else { return false }
        let up = (inked[..<centre].lastIndex(of: false) ?? -1) + 1
        let down = (inked[centre...].firstIndex(of: false) ?? inked.count) - 1
        let y0 = b.y0 + up, y1 = b.y0 + down
        guard y0 > b.y0, y1 < b.y1 else { return false }
        let w = CGFloat(x1 - x0 + 1) / k, h = CGFloat(y1 - y0 + 1) / k
        guard w >= size * 0.25, w <= size * 1.6, h >= size * 0.25, h <= size * 1.4 else { return false }
        var n = 0
        for y in y0...y1 { for x in x0...x1 where ink(x, y) { n += 1 } }
        return n * 100 >= (x1 - x0 + 1) * (y1 - y0 + 1) * 55
    }

    func marked(_ r: CGRect) -> Bool {
        guard let b = box(r) else { return false }
        let paper = paper(b)
        var n = 0
        // A pale icon (a pink star on white) stands out by little more than 40; on a dark or textured ground only
        // something clearly drawn counts.
        let light = min(paper.r, paper.g, paper.b) > 235
        for y in b.y0...b.y1 { for x in b.x0...b.x1 where Self.distance(get(x, y), paper) > (light ? 30 : 60) { n += 1 } }
        return n * 40 > (b.x1 - b.x0 + 1) * (b.y1 - b.y0 + 1)
    }

    /// The rectangle around a line that is painted out: wider at the ends, as OCR boxes often stop short of the
    /// last letters.
    func eraseBox(_ r: CGRect) -> Box? {
        let pad = max(2, r.height * k * 0.16) / k
        return box(r.insetBy(dx: -pad * 1.4, dy: -pad))
    }

    /// Paints a block's letters out of its lines. What the page would be without them is guessed from the edges
    /// around the whole block (clear of its other lines), and the letters are those pixels far from that guess or
    /// close to the letters' colour; they are then filled from the plain pixels next to them, so a photo or a
    /// gradient keeps its look and nothing of the letters is carried into the fill.
    func erase(_ lines: [CGRect], letter: NSColor? = nil) {
        let boxes = lines.compactMap(eraseBox)
        guard let first = boxes.first else { return }
        let b = boxes.dropFirst().reduce(first) { Box(x0: min($0.x0, $1.x0), y0: min($0.y0, $1.y0), x1: max($0.x1, $1.x1), y1: max($0.y1, $1.y1)) }
        let w = b.x1 - b.x0 + 1, h = b.y1 - b.y0 + 1
        let guess = estimate(b)
        let blockInk: RGB? = letter?.usingColorSpace(.sRGB).map { (Float($0.redComponent * 255), Float($0.greenComponent * 255), Float($0.blueComponent * 255)) }
        var mask = [Bool](repeating: false, count: w * h)
        var inside = [Bool](repeating: false, count: w * h)
        // Where the mask may grow (not towards what is off the ground away from the letters), and where filling starts.
        var growable = [Bool](repeating: true, count: w * h)
        var start = guess
        var alien = [Bool](repeating: false, count: w * h)
        // Lines on the page's own paper: painted out with that paper exactly (a fill from the neighbours leaves a grey
        // shadow of the letters' halo there).
        var flat = [RGB?](repeating: nil, count: w * h)
        for (rect, line) in zip(lines.filter { eraseBox($0) != nil }, boxes) {
            // What the letters sit on: the commonest colour inside the line itself (a label's own colour, the paper,
            // a photo's main tone), not in the wider area painted out, which may reach the page around a label.
            let core = box(rect) ?? line
            // (Tight heavy letters, most of their line: what they sit on is the paper around it, and no pill. So too
            // when the line's commonest colour is the block's letters' own and the paper around is far from it.)
            var underInk = paperUnderInk(core)
            if underInk == nil, Self.colourRules, let blockInk, Self.distance(commonest(core), blockInk) < 40,
               case let ring = paper(core), Self.distance(ring, blockInk) > 60 { underInk = ring }
            let ground = underInk ?? commonest(core)
            // A label: a pill of its own colour (or a gradient) on the page's paper, just around the line. Its inside is
            // painted again column by column, from the pill's colour above the letters to its colour below them:
            // exact on a flat or sideways gradient pill, where filling from around would bring the page in.
            // (Dark letters too on a coloured pill on a light page: filled from around, it lightens in the middle. A
            // grey ground is a table's row between its rules, and a dark slide keeps the usual way for them.)
            func lum(_ c: RGB) -> Float { 0.3 * c.r + 0.59 * c.g + 0.11 * c.b }
            let pillGround = commonest(core, off: pagePaper)
            let coloured = max(pillGround.r, pillGround.g, pillGround.b) - min(pillGround.r, pillGround.g, pillGround.b) > 25
            // (Not when the «pill» has the block's letters' own colour and what stands out on it doesn't: that is their
            // ink, capitals' straight tops and bottoms, and the paper between them.)
            func inkAsPill(_ letters: RGB) -> Bool {
                guard Self.colourRules, let blockInk else { return false }
                return Self.distance(blockInk, pillGround) < 40 && Self.distance(blockInk, pillGround) < Self.distance(blockInk, letters)
            }
            if underInk == nil, Self.distance(ground, pagePaper) > 30 || offPaper(core) > 0.3,
               let letters = extremeInk(in: core, ground: pillGround), !inkAsPill(letters), lum(letters) > lum(pillGround) || (lightPage && coloured),
               paintPill(core, ground: pillGround, closest: lum(letters) < lum(pillGround)) { continue }
            var plain = 0, seen = 0
            for y in stride(from: line.y0, through: line.y1, by: 2) {
                for x in stride(from: line.x0, through: line.x1, by: 2) { seen += 1; if Self.distance(get(x, y), ground) <= 12 { plain += 1 } }
            }
            // On plain paper the letters' faint halo counts too (left there, it would grey the fill); on a photo only
            // what stands out from its grain.
            // (Or on any ground of one shade all around: a table's grey cell.)
            let onPaper = underInk != nil || plain * 2 > seen && (Self.distance(ground, pagePaper) < 6 || Self.distance(paper(line), ground) < 6)
            // The paper's own shade, exactly (the commonest colour is an average of near shades, a little darker).
            var shades: [UInt32: Int] = [:]
            if onPaper {
                for y in stride(from: line.y0, through: line.y1, by: 2) {
                    for x in stride(from: line.x0, through: line.x1, by: 2) {
                        let c = get(x, y)
                        guard Self.distance(c, ground) <= 6 else { continue }
                        shades[UInt32(c.r) << 16 | UInt32(c.g) << 8 | UInt32(c.b), default: 0] += 1
                    }
                }
            }
            let paperExact: RGB = shades.max { ($0.value, $0.key) < ($1.value, $1.key) }.map { (Float($0.key >> 16), Float(($0.key >> 8) & 255), Float($0.key & 255)) } ?? ground
            let threshold: Float = onPaper ? 5 : plain * 2 > seen ? 9 : 22
            // The letters' colour on this line: the pixels farthest from the ground (a label's dark letters inside a
            // paragraph of white ones), or the block's colour if nothing stands out.
            var far: [(Float, RGB)] = []
            for y in core.y0...core.y1 { for x in core.x0...core.x1 { let c = get(x, y); far.append((Self.distance(c, ground), c)) } }
            far.sort { $0.0 > $1.0 }
            let top = far.prefix(max(1, far.count / 12)).filter { $0.0 > 50 }
            var ink: RGB? = top.isEmpty ? blockInk : (top.reduce(0) { $0 + $1.1.r } / Float(top.count), top.reduce(0) { $0 + $1.1.g } / Float(top.count),
                                                     top.reduce(0) { $0 + $1.1.b } / Float(top.count))
            // On a gradient (little of the line is one shade) the letters are what stands out in lightness.
            var light = false
            if plain * 2 <= seen, let extreme = extremeInk(in: core, ground: ground) { ink = extreme; light = true }
            let contrast = ink.map { Self.distance($0, ground) } ?? 0
            // A light label inside a figure's darker filled shape (a circle, a box) on a page of paper: the dark ring
            // a JPEG leaves around light letters, left out, darkens the fill and stays as dots. There what is darker
            // than the ground, by less than the shape's own edge, is painted too. (Dark letters on a light box are
            // left as they were: their light ring changes the fill little.)
            let inShape = Self.colourRules && !onPaper && paperPage && Self.distance(ground, pagePaper) > 30
                && ink.map { Self.lum($0) > Self.lum(ground) } == true
            #if DEBUG
            if ProcessInfo.processInfo.environment["RONDELLE_ERASE_TRACE"] != nil {
                fputs("cancella y\(Int(CGFloat(line.y0) / k)) x\(Int(CGFloat(line.x0) / k)) fondo \(Int(ground.r)),\(Int(ground.g)),\(Int(ground.b)) inchiostro \(ink.map { "\(Int($0.r)),\(Int($0.g)),\(Int($0.b))" } ?? "-") contrasto \(Int(contrast)) liscio \(plain)/\(seen)\n", stderr)
            }
            #endif
            for y in line.y0...line.y1 {
                for x in line.x0...line.x1 {
                    let i = (y - b.y0) * w + (x - b.x0)
                    inside[i] = true
                    let c = get(x, y)
                    if let ink, contrast > (light ? 25 : 50) {
                        // How far the pixel goes from the ground towards the letters' colour (0 the ground, 1 the letters).
                        let dr = ink.r - ground.r, dg = ink.g - ground.g, db = ink.b - ground.b
                        let t = ((c.r - ground.r) * dr + (c.g - ground.g) * dg + (c.b - ground.b) * db) / max(1, dr * dr + dg * dg + db * db)
                        let ring = inShape && Self.lum(c) < Self.lum(ground) - 10 && (18...60).contains(Self.distance(c, ground))
                        mask[i] = mask[i] || (Self.distance(c, ground) > threshold && t > 0.2) || ring
                        growable[i] = t > -0.1 || ring
                        // Off the ground another way (the page around a label, a box's border line): not used to fill.
                        if !mask[i], Self.distance(c, ground) > max(30, threshold * 2) { alien[i] = true }
                        if plain * 3 > seen { start[i] = ground }
                        if onPaper { flat[i] = paperExact }
                    } else {
                        mask[i] = mask[i] || Self.distance(c, guess[i]) > threshold
                    }
                }
            }
        }
        // The letters' soft edges too, within the lines.
        let grow = max(1, Int(Float(boxes.map { $0.y1 - $0.y0 + 1 }.min() ?? h) * 0.14))
        var wide = mask
        for j in 0..<h {
            for i in 0..<w where mask[j * w + i] {
                for dj in -grow...grow {
                    for di in -grow...grow {
                        let jj = j + dj, ii = i + di
                        if jj >= 0, jj < h, ii >= 0, ii < w, inside[jj * w + ii], growable[jj * w + ii] { wide[jj * w + ii] = true }
                    }
                }
            }
        }
        // Filled from the pixels around: each painted pixel the mean of its neighbours, over and over,
        // starting from the guess (a pixel outside the lines or not a letter keeps its own colour).
        var value = [RGB](repeating: (0, 0, 0), count: w * h)
        for j in 0..<h { for i in 0..<w { value[j * w + i] = wide[j * w + i] ? start[j * w + i] : get(b.x0 + i, b.y0 + j) } }
        let painted = (0..<(w * h)).filter { wide[$0] }
        guard !painted.isEmpty else { return }
        // Past the area's edge, its own edge pixel: what lies beyond (the page around a tight label) doesn't flow in;
        // nor does what is off the line's ground another way.
        func index(_ i: Int, _ j: Int) -> Int { min(h - 1, max(0, j)) * w + min(w - 1, max(0, i)) }
        // In place and over-relaxed: the plain pixels' colours reach the middle of a letter in a few dozen rounds.
        for _ in 0..<80 {
            for p in painted {
                let i = p % w, j = p / w
                var sum: RGB = (0, 0, 0)
                var n: Float = 0
                for q in [index(i - 1, j), index(i + 1, j), index(i, j - 1), index(i, j + 1)] where !alien[q] {
                    let c = value[q]; sum.r += c.r; sum.g += c.g; sum.b += c.b; n += 1
                }
                guard n > 0 else { continue }
                let v = value[p], omega: Float = 1.75
                value[p] = (v.r + omega * (sum.r / n - v.r), v.g + omega * (sum.g / n - v.g), v.b + omega * (sum.b / n - v.b))
            }
        }
        for p in painted { put(b.x0 + p % w, b.y0 + p / w, flat[p] ?? value[p]) }
    }
    #if DEBUG
    /// Before 1.1.x (for measuring against): paints the letters out of one line's rectangle. What each pixel would be without them comes from the edges around the
    /// rectangle, blended across it; only the pixels far from that change, so a photo or a gradient keeps its grain.
    func eraseLine(_ r: CGRect) {
        // Wider at the ends of the line: OCR boxes often stop short of the last letters.
        let pad = max(2, r.height * k * 0.16) / k
        guard let b = box(r.insetBy(dx: -pad * 1.4, dy: -pad)) else { return }
        let w = b.x1 - b.x0 + 1, h = b.y1 - b.y0 + 1
        let estimate = self.estimate(b)
        var mask = [Bool](repeating: false, count: w * h)
        for j in 0..<h {
            for i in 0..<w { mask[j * w + i] = Self.distance(get(b.x0 + i, b.y0 + j), estimate[j * w + i]) > 22 }
        }
        // The letters' soft edges too.
        let grow = max(1, Int(Float(h) * 0.09))
        var wide = mask
        for j in 0..<h {
            for i in 0..<w where mask[j * w + i] {
                for dj in -grow...grow {
                    for di in -grow...grow {
                        let jj = j + dj, ii = i + di
                        if jj >= 0, jj < h, ii >= 0, ii < w { wide[jj * w + ii] = true }
                    }
                }
            }
        }
        for j in 0..<h {
            for i in 0..<w where wide[j * w + i] { put(b.x0 + i, b.y0 + j, estimate[j * w + i]) }
        }
    }
    #endif
}
