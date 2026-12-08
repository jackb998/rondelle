import AppKit
import CoreGraphics

/// Letters a PDF's font lacks, made from the same family's own letters (C2): the outlines of another style slanted and
/// thickened to this one's, a letter with the accent of another letter. They exist only in memory, for one document.
enum LetterBuilder {
    /// One letter, in thousandths of the font's size.
    struct Letter {
        var path: CGPath
        var advance: CGFloat
    }

    /// A font of the document: all the programs the PDF carries under one name, and what its letters measure.
    final class Face {
        let name: String
        /// Its name in the document: fonts of other designs under one name («CIDFont+F1») are told apart.
        let id: String
        let family: String
        let weight: String
        let slanted: Bool
        private(set) var programs: [CTFont] = []
        private var graphics: [CGFont] = []
        private var found: [Unicode.Scalar: Letter?] = [:]

        init(name: String, number: Int = 1) {
            self.name = name
            let parts = DocumentFonts.parts(name)
            id = number > 1 ? "\(name)#\(number)" : name
            family = number > 1 ? "\(parts.family)#\(number)" : parts.family
            (weight, slanted) = (parts.weight, parts.slanted)
        }

        /// Whether a program is of the same design: the letters both have are as wide.
        func matches(_ program: CGFont) -> Bool {
            guard !graphics.contains(where: { $0 === program }) else { return true }
            let font = CTFontCreateWithGraphicsFont(program, 1000, nil, nil)
            func width(_ c: UInt16, _ f: CTFont) -> CGFloat? {
                var unit = c, glyph = CGGlyph(0), advance = CGSize.zero
                guard CTFontGetGlyphsForCharacters(f, &unit, &glyph, 1), glyph != 0 else { return nil }
                CTFontGetAdvancesForGlyphs(f, .horizontal, &glyph, &advance, 1)
                return advance.width
            }
            var same = 0, all = 0
            for c in Array("etaoinsrhldcumfpgvbyETAOINSRCDLMPU0123456789.,".utf16) {
                guard let w = width(c, font), let known = programs.prefix(8).lazy.compactMap({ width(c, $0) }).first else { continue }
                all += 1
                if abs(w - known) <= 3 { same += 1 }
            }
            return same * 10 >= all * 8
        }

        func add(_ program: CGFont) {
            guard !graphics.contains(where: { $0 === program }) else { return }
            graphics.append(program)
            programs.append(CTFontCreateWithGraphicsFont(program, 1000, nil, nil))
            found = [:]
        }

        private var pairs: [ObjectIdentifier: Set<Unicode.Scalar>] = [:]

        /// The letters a program draws as two others, a letter and its accent.
        func composites(of program: CGFont) -> Set<Unicode.Scalar> {
            if let known = pairs[ObjectIdentifier(program)] { return known }
            var result = Set<Unicode.Scalar>()
            if let cff = (program.table(for: 0x4346_4620) as Data?).flatMap(CFFFont.init)?.composites, !cff.isEmpty {
                let font = CTFontCreateWithGraphicsFont(program, 12, nil, nil)
                for v in Array(0xC0...0x17F) as [UInt16] {
                    var unit = v, glyph = CGGlyph(0)
                    if CTFontGetGlyphsForCharacters(font, &unit, &glyph, 1), cff.contains(glyph), let c = Unicode.Scalar(v) { result.insert(c) }
                }
            }
            pairs[ObjectIdentifier(program)] = result
            return result
        }

        /// The program with most of the letters asked for.
        func best(for wanted: Set<Unicode.Scalar>) -> CGFont? {
            let counts = programs.map { p in wanted.reduce(0) { $0 + (EmbeddedFonts.usable(p, $1) ? 1 : 0) } }
            return counts.max().flatMap { most in counts.firstIndex(of: most) }.map { graphics[$0] }
        }

        func letter(_ c: Unicode.Scalar) -> Letter? {
            if let known = found[c] { return known }
            let letter = programs.lazy.compactMap { LetterBuilder.letter(c, in: $0) }.first
            found[c] = .some(letter)
            return letter
        }

        /// The small letters' height, and the capitals'.
        lazy var x: CGFloat? = "xvzwuysnoea".unicodeScalars.lazy.compactMap { self.letter($0)?.path.boundingBox.maxY }.first
        lazy var lean: CGFloat = LetterBuilder.lean(of: self)
        /// Letters with feet: their slanted style has other small letters.
        lazy var feet: Bool = {
            guard let x, let l = letter("l") ?? letter("i") else { return false }
            return l.path.boundingBox.width - abs(lean) * l.path.boundingBox.height > x * 0.42
        }()
    }

    static func letter(_ c: Unicode.Scalar, in font: CTFont) -> Letter? {
        guard EmbeddedFonts.usable(font, c), !CharacterSet.whitespacesAndNewlines.contains(c) else { return nil }
        var units = Array(String(c).utf16)
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        guard units.count == 1, CTFontGetGlyphsForCharacters(font, &units, &glyphs, 1), let path = CTFontCreatePathForGlyph(font, glyphs[0], nil) else { return nil }
        var advance = CGSize.zero
        CTFontGetAdvancesForGlyphs(font, .horizontal, &glyphs, &advance, 1)
        // A letter far larger than its size, or of thousands of points, is not a letter: nothing is made from it.
        let box = path.boundingBox
        var count = 0
        path.applyWithBlock { _ in count += 1 }
        guard [box.minX, box.minY, box.maxX, box.maxY].allSatisfy({ abs($0) < 6_000 }), (0...6_000).contains(advance.width), count <= 1_500 else { return nil }
        return Letter(path: path, advance: advance.width)
    }

    // MARK: Measures

    /// The first ink of a row of an outline: where it starts and how wide it is.
    private static func firstInk(_ path: CGPath, y: CGFloat) -> (start: CGFloat, width: CGFloat)? {
        let box = path.boundingBox
        var start: CGFloat?
        var x = box.minX - 1
        while x <= box.maxX + 2 {
            let inside = path.contains(CGPoint(x: x, y: y), using: .winding)
            if inside, start == nil { start = x }
            if !inside, let start { return (start, x - start) }
            x += 1
        }
        return nil
    }

    /// How far a face's straight letters lean: across for each unit up.
    private static func lean(of face: Face) -> CGFloat {
        guard face.slanted else { return 0 }
        for c in "IlHLEFTkhbiprmn".unicodeScalars {
            guard let path = face.letter(c)?.path else { continue }
            // (A small letter's stem, below where it may have a shoulder; an «i» without its dot.)
            let top = c.properties.isUppercase || "lkhb".unicodeScalars.contains(c) ? path.boundingBox.maxY : face.x ?? path.boundingBox.maxY
            let (low, high) = (top * 0.25, top * 0.7)
            if let a = firstInk(path, y: low), let b = firstInk(path, y: high), b.start > a.start { return min(0.5, (b.start - a.start) / (high - low)) }
        }
        return tan(12 * .pi / 180)
    }

    /// How thick a face's upright strokes are against another's, on a letter both have.
    static func stems(_ a: Face, _ b: Face) -> (CGFloat, CGFloat)? {
        for c in "lIhidkbnmHrpEFLut".unicodeScalars {
            guard let p = a.letter(c)?.path, let q = b.letter(c)?.path else { continue }
            let up = c.properties.isUppercase || "lhdkb".unicodeScalars.contains(c)
            let y = { (path: CGPath, face: Face) in (up ? path.boundingBox.maxY : face.x ?? path.boundingBox.maxY) * (c == "E" || c == "F" ? 0.3 : 0.4) }
            if let s = firstInk(p, y: y(p, a))?.width, let t = firstInk(q, y: y(q, b))?.width, s > 4, t > 4 { return (s, t) }
        }
        return nil
    }

    /// The advance of one face's letters against another's, over the letters both have.
    static func spread(_ a: Face, _ b: Face) -> CGFloat? {
        var (s, t, n) = (CGFloat(0), CGFloat(0), 0)
        for c in "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ".unicodeScalars {
            guard let p = a.letter(c), let q = b.letter(c) else { continue }
            s += p.advance
            t += q.advance
            n += 1
        }
        return n >= 3 && s > 0 ? t / s : nil
    }

    // MARK: Another style's letter

    /// A letter of `source` as `target` would draw it: its size, its strokes' thickness, its slant.
    static func carried(_ letter: Letter, from source: Face, to target: Face) -> Letter? {
        guard let sx = source.x, let tx = target.x, sx > 0, let (thin, thick) = stems(source, target), let across = spread(source, target),
              (0.4...2.5).contains(tx / sx), (0.4...2.5).contains(across), (0.25...4).contains(thick / thin) else { return nil }
        var straight = CGAffineTransform(a: across, b: 0, c: -source.lean * across, d: tx / sx, tx: 0, ty: 0)
        guard let plain = letter.path.copy(using: &straight) else { return nil }
        let box = plain.boundingBox
        guard box.width > 1, box.height > 1 else { return nil }
        // Thicker or thinner all round, then back to the room it had: so a little more than the difference.
        var delta = thick - thin * across
        var path = plain
        if abs(delta) > 3 {
            // A straight stroke («I») grows by the whole of it, a wide letter («z») mostly towards its own middle.
            let strokes = box.width / max(1, thin * across)
            let width = max(box.width * 0.5, box.width + delta * max(0.3, min(1, 1 - (strokes - 1) / 6)))
            delta *= min(1.35, max(1, (box.width + abs(delta)) / width))
            delta = min(delta, min(box.width, box.height) * 1.6)
            let edge = plain.copy(strokingWithWidth: abs(delta), lineCap: .butt, lineJoin: .miter, miterLimit: 4)
            path = delta > 0 ? plain.union(edge, using: .winding) : plain.subtracting(edge, using: .winding)
            let now = path.boundingBox
            guard now.width > 1, now.height > 1 else { return nil }
            var back = CGAffineTransform(translationX: box.midX - width / 2, y: box.minY).scaledBy(x: width / now.width, y: box.height / now.height).translatedBy(x: -now.minX, y: -now.minY)
            path = path.copy(using: &back) ?? path
        }
        var slant = CGAffineTransform(a: 1, b: 0, c: target.lean, d: 1, tx: 0, ty: 0)
        guard let done = path.copy(using: &slant) else { return nil }
        return Letter(path: done, advance: letter.advance * across)
    }

    // MARK: Accents

    /// The accents that stand above a letter, by their combining character, and their mirror images.
    private static let above: Set<UInt32> = [0x300, 0x301, 0x302, 0x303, 0x304, 0x306, 0x307, 0x308, 0x30A, 0x30B, 0x30C]
    private static let mirror: [UInt32: UInt32] = [0x300: 0x301, 0x301: 0x300]

    static func accented(_ c: Unicode.Scalar) -> (base: Unicode.Scalar, mark: UInt32)? {
        let parts = Array(String(c).decomposedStringWithCanonicalMapping.unicodeScalars)
        guard parts.count == 2, above.contains(parts[1].value) else { return nil }
        return (parts[0], parts[1].value)
    }

    private static let accents: [UInt32: [(letter: Unicode.Scalar, base: Unicode.Scalar)]] = {
        var result: [UInt32: [(Unicode.Scalar, Unicode.Scalar)]] = [:]
        for v in Array(0xC0...0x17F) {
            guard let c = Unicode.Scalar(UInt32(v)), let (base, mark) = accented(c) else { continue }
            result[mark, default: []].append((c, base))
        }
        // Small letters first: their accents are the usual ones.
        return result.mapValues { $0.sorted { ($0.0.properties.isLowercase ? 0 : 1, $0.0.value) < ($1.0.properties.isLowercase ? 0 : 1, $1.0.value) } }
    }()

    /// A letter's separate outlines.
    private static func pieces(_ path: CGPath) -> [CGPath] {
        var result: [CGMutablePath] = []
        path.applyWithBlock { e in
            let p = e.pointee.points
            switch e.pointee.type {
            case .moveToPoint: result.append(CGMutablePath()); result.last?.move(to: p[0])
            case .addLineToPoint: result.last?.addLine(to: p[0])
            case .addQuadCurveToPoint: result.last?.addQuadCurve(to: p[1], control: p[0])
            case .addCurveToPoint: result.last?.addCurve(to: p[2], control1: p[0], control2: p[1])
            case .closeSubpath: result.last?.closeSubpath()
            @unknown default: break
            }
        }
        return result.filter { !$0.boundingBox.isNull && $0.boundingBox.width > 0 }
    }

    private static func joined(_ list: [CGPath]) -> CGPath {
        let path = CGMutablePath()
        for p in list { path.addPath(p) }
        return path
    }

    /// An accent of a face, cut from a letter that has it: its outlines, how far they are from the letter's middle and
    /// above its top. `turned`: the other way round («´» from «`»).
    static func accent(_ mark: UInt32, of face: Face, turned: Bool = false) -> (path: CGPath, dx: CGFloat, dy: CGFloat)? {
        for (c, base) in accents[turned ? mirror[mark] ?? 0 : mark] ?? [] {
            guard let whole = face.letter(c)?.path, let x = face.x else { continue }
            let plain = base == "i" || base == "j" ? nil : face.letter(base)?.path.boundingBox.maxY
            guard let top = plain ?? (base.properties.isLowercase && !"bdfhklt".unicodeScalars.contains(base) ? x : nil) else { continue }
            let parts = pieces(whole)
            let up = parts.filter { $0.boundingBox.minY > top * 0.98 }, body = parts.filter { $0.boundingBox.minY <= top * 0.98 }
            guard !up.isEmpty, !body.isEmpty else { continue }
            var path: CGPath = joined(up)
            let box = path.boundingBox, under = joined(body).boundingBox
            // Measured upright, so that it goes on any letter of a slanted face.
            let lean = face.lean
            var dx = (box.midX - lean * box.midY) - (under.midX - lean * under.midY)
            if turned {
                var flip = CGAffineTransform(a: 1, b: 0, c: -lean, d: 1, tx: lean * box.midY, ty: 0)
                    .concatenating(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: box.midX * 2, ty: 0))
                    .concatenating(CGAffineTransform(a: 1, b: 0, c: lean, d: 1, tx: -lean * box.midY, ty: 0))
                path = path.copy(using: &flip) ?? path
                dx = -dx
            }
            return (path, dx, box.minY - top)
        }
        return nil
    }

    /// A letter with an accent: the plain letter (an «i» without its dot) and the accent of another one.
    static func composed(_ base: Letter, of character: Unicode.Scalar, accent: (path: CGPath, dx: CGFloat, dy: CGFloat), face: Face) -> Letter? {
        guard let x = face.x else { return nil }
        var parts = pieces(base.path)
        if character == "i" || character == "j" { parts = parts.filter { $0.boundingBox.minY < x * 0.98 } }
        guard !parts.isEmpty else { return nil }
        let body = joined(parts), under = body.boundingBox, box = accent.path.boundingBox
        let y = under.maxY + accent.dy
        let lean = face.lean
        let middle = under.midX + accent.dx + lean * (y + box.height / 2 - under.midY)
        var move = CGAffineTransform(translationX: middle - box.midX, y: y - box.minY)
        guard let mark = accent.path.copy(using: &move) else { return nil }
        return Letter(path: joined([body, mark]), advance: base.advance)
    }

    /// A quotation mark from the one that closes («‘» from «’»): turned half round, at the same height.
    static func halfTurn(_ letter: Letter) -> Letter? {
        let box = letter.path.boundingBox
        var turn = CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: box.midX * 2, ty: box.midY * 2)
        return letter.path.copy(using: &turn).map { Letter(path: $0, advance: letter.advance) }
    }

    // MARK: The font

    /// A font with these letters only, at a thousand units to the size.
    static func font(_ name: String, _ letters: [(Unicode.Scalar, Letter)], ascent: CGFloat, descent: CGFloat) -> CGFont? {
        let list = letters.filter { $0.0.value < 0xFFFF }.sorted { $0.0.value < $1.0.value }
        guard !list.isEmpty, list.count < 2_000 else { return nil }
        func u16(_ v: Int) -> [UInt8] { [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
        func number(_ v: Int) -> [UInt8] {
            switch v {
            case -107...107: return [UInt8(v + 139)]
            case 108...1131: return [UInt8((v - 108) / 256 + 247), UInt8((v - 108) % 256)]
            case -1131 ... -108: return [UInt8((-v - 108) / 256 + 251), UInt8((-v - 108) % 256)]
            default: return [28] + u16(max(-32_768, min(32_767, v)))
            }
        }
        func long(_ v: Int) -> [UInt8] { [29, UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
        func index(_ items: [[UInt8]]) -> [UInt8] {
            guard !items.isEmpty else { return [0, 0] }
            var out = u16(items.count) + [4]
            var offset = 1
            for item in items + [[]] {
                out += [UInt8((offset >> 24) & 0xFF), UInt8((offset >> 16) & 0xFF), UInt8((offset >> 8) & 0xFF), UInt8(offset & 0xFF)]
                offset += item.count
            }
            return out + items.joined()
        }
        func outline(_ letter: Letter?) -> [UInt8] {
            var out = number(Int((letter?.advance ?? 500).rounded()))
            var (px, py) = (0, 0)
            func step(_ p: CGPoint) -> [UInt8] {
                let (x, y) = (Int(p.x.rounded()), Int(p.y.rounded()))
                defer { (px, py) = (x, y) }
                return number(x - px) + number(y - py)
            }
            var at = CGPoint.zero
            letter?.path.applyWithBlock { e in
                let p = e.pointee.points
                switch e.pointee.type {
                case .moveToPoint: out += step(p[0]) + [21]; at = p[0]
                case .addLineToPoint: out += step(p[0]) + [5]; at = p[0]
                case .addQuadCurveToPoint:
                    let a = CGPoint(x: at.x + (p[0].x - at.x) * 2 / 3, y: at.y + (p[0].y - at.y) * 2 / 3)
                    let b = CGPoint(x: p[1].x + (p[0].x - p[1].x) * 2 / 3, y: p[1].y + (p[0].y - p[1].y) * 2 / 3)
                    out += step(a) + step(b) + step(p[1]) + [8]; at = p[1]
                case .addCurveToPoint: out += step(p[0]) + step(p[1]) + step(p[2]) + [8]; at = p[2]
                default: break
                }
            }
            return out + [14]
        }
        let clean = String(name.unicodeScalars.filter { $0.isASCII && CharacterSet.alphanumerics.contains($0) || $0 == "-" }.prefix(60))
        let strings = list.map { Array(String(format: "uni%04X", $0.0.value).utf8) }
        let outlines = index([outline(nil)] + list.map { outline($0.1) })
        var charset: [UInt8] = [0]
        for k in list.indices { charset += u16(CFFFont.standardNames.count + k) }
        var privateDict = number(0)
        privateDict += [20]
        privateDict += number(0)
        privateDict += [21]
        let box = list.reduce(CGRect.null) { $0.union($1.1.path.boundingBox) }
        var bounds: [UInt8] = []
        for v: CGFloat in [box.minX, box.minY, box.maxX, box.maxY] { bounds += number(Int(v.rounded())) }
        bounds += [5]
        var head: [UInt8] = [1, 0, 4, 4]
        head += index([Array(clean.utf8)])
        func top(_ charsetAt: Int, _ outlinesAt: Int, _ privateAt: Int) -> [UInt8] {
            var out = bounds
            out += long(charsetAt); out += [15]
            out += long(outlinesAt); out += [17]
            out += long(privateDict.count); out += long(privateAt); out += [18]
            return out
        }
        var tail = index(strings)
        tail += index([])
        let start = head.count + index([top(0, 0, 0)]).count + tail.count
        var cff = head
        cff += index([top(start, start + charset.count, start + charset.count + outlines.count)])
        for part in [tail, charset, outlines, privateDict] { cff += part }
        guard let font = CFFFont(Data(cff)) else { return nil }
        return font.openType(map: Dictionary(uniqueKeysWithValues: list.enumerated().map { ($1.0.value, UInt16($0 + 1)) }), extra: [:], ascent: ascent, descent: descent)
    }
}
