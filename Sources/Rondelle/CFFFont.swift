import CoreGraphics
import Foundation

/// A bare CFF font program (the «Type1C» font file of a PDF), read far enough to be wrapped as an OpenType font
/// this Mac can open: its glyphs' names and widths and its own code table. CID-keyed programs are not read.
struct CFFFont {
    let data: Data
    let glyphCount: Int
    /// Each glyph's name, where the program gives one.
    let names: [String?]
    /// A program whose glyphs go by number (CID-keyed): each number's glyph.
    let numbers: [UInt32: UInt16]?
    /// Each glyph's width in font units, where its outline says it.
    let widths: [CGFloat?]
    let defaultWidth: CGFloat
    /// The program's own codes, to glyphs.
    let encoding: [UInt32: UInt16]
    let unitsPerEm: Int
    let bounds: [Int]
    let name: String

    /// Glyphs drawn as two others (see `composite`): a PDF made here takes the letter and loses its accent.
    let composites: Set<UInt16>

    init?(_ data: Data) {
        let b = [UInt8](data)
        guard b.count > 4, b[0] == 1 else { return nil }
        var p = Int(b[2])
        guard let names = Self.index(b, &p), let tops = Self.index(b, &p), let strings = Self.index(b, &p), Self.index(b, &p) != nil,
              let top = tops.first else { return nil }
        let dict = Self.dict(b, top)
        // Another outline format: not read.
        let keyed = dict[1230] != nil
        guard !keyed || !PDFLayoutTranslate.off(.keyed), (dict[1206]?.first ?? 2) == 2, let charStringsAt = dict[17]?.first.map(Self.whole) else { return nil }
        var at = charStringsAt
        guard at > 0, at < b.count, let glyphs = Self.index(b, &at), glyphs.count > 1, glyphs.count <= 65_535 else { return nil }
        glyphCount = glyphs.count
        self.data = data
        self.name = names.first.flatMap { String(bytes: b[$0], encoding: .isoLatin1) } ?? "CFF"
        // Widths: the private dictionary's defaults, and the width an outline gives before its first stem or move.
        func given(_ dict: [Int: [Double]]) -> (usual: CGFloat, nominal: CGFloat) {
            guard let priv = dict[18], priv.count == 2, case let (size, start) = (Self.whole(priv[0]), Self.whole(priv[1])),
                  size >= 0, start > 0, start + size <= b.count else { return (0, 0) }
            let pd = Self.dict(b, start..<start + size)
            return (CGFloat(pd[20]?.first ?? 0), CGFloat(pd[21]?.first ?? 0))
        }
        // A CID-keyed program has several, and a list of the one each glyph goes by.
        var matrix = dict[1207] ?? []
        var part = [Int](repeating: 0, count: glyphs.count)
        var parts = [given(dict)]
        if keyed {
            guard var list = dict[1236]?.first.map(Self.whole), list > 0, list < b.count, let dicts = Self.index(b, &list), (1...256).contains(dicts.count),
                  let select = dict[1237]?.first.map(Self.whole), let chosen = Self.chosen(b, select, count: glyphs.count, of: dicts.count) else { return nil }
            let inner = dicts.map { Self.dict(b, $0) }
            parts = inner.map(given)
            part = chosen
            // (The glyphs' scale: the program's, its parts', or both; parts of different scales are not read.)
            let scales = inner.map { $0[1207] ?? [] }
            guard scales.allSatisfy({ $0 == scales[0] }) else { return nil }
            if matrix.count != 6 { matrix = scales[0] } else if scales[0].count == 6 { matrix[0] *= scales[0][0] }
        }
        self.defaultWidth = parts[0].usual
        widths = glyphs.enumerated().map { g, r in
            switch Self.width(b, r) {
            case .given(let w): return parts[part[g]].nominal + CGFloat(w)
            case .usual: return parts[part[g]].usual
            case .unknown: return nil
            }
        }
        composites = Set(glyphs.indices.filter { Self.composite(b, glyphs[$0]) }.map(UInt16.init))
        // Names, from the character set (standard names below 391, the program's own strings after).
        func name(_ sid: Int) -> String? {
            if sid < Self.standardNames.count { return Self.standardName(sid) }
            let k = sid - Self.standardNames.count
            return k < strings.count ? String(bytes: b[strings[k]], encoding: .isoLatin1) : nil
        }
        var sids = [Int?](repeating: nil, count: glyphs.count)
        sids[0] = 0
        let charset = Self.whole(dict[15]?.first ?? 0)
        if charset == 0 {
            for g in 1..<min(glyphs.count, 229) { sids[g] = g }
        } else if charset > 2, charset < b.count {
            var q = charset + 1, g = 1
            switch b[charset] {
            case 0:
                while g < glyphs.count, q + 1 < b.count { sids[g] = Int(b[q]) << 8 | Int(b[q + 1]); q += 2; g += 1 }
            case 1, 2:
                let wide = b[charset] == 2
                while g < glyphs.count, q + (wide ? 3 : 2) < b.count {
                    let first = Int(b[q]) << 8 | Int(b[q + 1])
                    let left = wide ? Int(b[q + 2]) << 8 | Int(b[q + 3]) : Int(b[q + 2])
                    q += wide ? 4 : 3
                    for n in 0...left where g < glyphs.count { sids[g] = first + n; g += 1 }
                }
            default:
                break
            }
        }
        if keyed {
            // (The predefined sets are of named glyphs.)
            guard charset > 2 else { return nil }
            var map: [UInt32: UInt16] = [:]
            for (g, cid) in sids.enumerated() { if let cid, map[UInt32(cid)] == nil { map[UInt32(cid)] = UInt16(g) } }
            numbers = map
            self.names = [String?](repeating: nil, count: glyphs.count)
        } else {
            numbers = nil
            self.names = sids.map { $0.flatMap(name) }
        }
        var bySID: [Int: UInt16] = [:]
        for (g, sid) in sids.enumerated() { if let sid, bySID[sid] == nil { bySID[sid] = UInt16(g) } }
        // The program's own codes: the standard encoding, or its own table and supplements.
        var encoding: [UInt32: UInt16] = [:]
        let table = Self.whole(dict[16]?.first ?? 0)
        if keyed {
            // (Its codes are the PDF's.)
        } else if table == 0 {
            for (code, sid) in Self.standardEncoding.enumerated() where sid != 0 { if let g = bySID[Int(sid)] { encoding[UInt32(code)] = g } }
        } else if table > 1, table < b.count {
            let format = b[table]
            var q = table + 1
            if format & 0x7F == 0, q < b.count {
                let n = Int(b[q]); q += 1
                for g in 1...max(1, n) where n > 0 && q < b.count && g < glyphs.count { encoding[UInt32(b[q])] = UInt16(g); q += 1 }
            } else if format & 0x7F == 1, q < b.count {
                let n = Int(b[q]); q += 1
                var g = 1
                for _ in 0..<n where q + 1 < b.count {
                    let first = Int(b[q]), left = Int(b[q + 1]); q += 2
                    for c in first...min(255, first + left) where g < glyphs.count { encoding[UInt32(c)] = UInt16(g); g += 1 }
                }
            }
            if format & 0x80 != 0, q < b.count {
                let n = Int(b[q]); q += 1
                for _ in 0..<n where q + 2 < b.count {
                    if let g = bySID[Int(b[q + 1]) << 8 | Int(b[q + 2])] { encoding[UInt32(b[q])] = g }
                    q += 3
                }
            }
        }
        self.encoding = encoding
        unitsPerEm = matrix.count == 6 && matrix[0] > 0.00001 ? max(16, min(16_384, Int((1 / matrix[0]).rounded()))) : 1000
        let box = (dict[5] ?? []).map { Int($0.rounded()) }
        bounds = box.count == 4 ? box : [0, -250, 1000, 900]
    }

    /// The glyph a name stands for.
    func glyph(named wanted: String) -> UInt16? {
        names.firstIndex { $0 == wanted }.map { UInt16($0) }
    }

    /// The letter a glyph's name says it draws: standard names, «uniXXXX» and «uXXXX».
    static func letter(of name: String) -> Unicode.Scalar? {
        if let v = byName[name] { return Unicode.Scalar(v) }
        let hex: Substring
        if name.hasPrefix("uni"), name.count == 7 { hex = name.dropFirst(3) } else if name.hasPrefix("u"), (5...7).contains(name.count) { hex = name.dropFirst() } else { return nil }
        return UInt32(hex, radix: 16).flatMap(Unicode.Scalar.init)
    }

    private static let byName: [String: UInt32] = {
        var result: [String: UInt32] = [:]
        for entry in standardNames {
            let parts = entry.split(separator: "=")
            if parts.count == 2, let v = UInt32(parts[1], radix: 16) { result[String(parts[0])] = v }
        }
        return result
    }()

    static func standardName(_ sid: Int) -> String? {
        guard sid >= 0, sid < standardNames.count else { return nil }
        return String(standardNames[sid].split(separator: "=").first ?? "")
    }

    /// The same glyphs as an OpenType font: letters reach glyphs through `map`; `extra` widths stand in for those an
    /// outline doesn't give (in font units). Nil when this Mac can't open it.
    func openType(map: [UInt32: UInt16], extra: [UInt16: CGFloat], ascent: CGFloat, descent: CGFloat) -> CGFont? {
        guard let cmap = EmbeddedFonts.cmapTable(map) else { return nil }
        let advances = (0..<glyphCount).map { g in max(0, min(65_535, Int((widths[g] ?? extra[UInt16(g)] ?? defaultWidth).rounded()))) }
        func u16(_ v: Int, _ into: inout [UInt8]) { into += [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
        func u32(_ v: UInt32, _ into: inout [UInt8]) { into += [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
        let up = unitsPerEm
        let asc = Int(ascent * CGFloat(up) / 1000), desc = Int(descent * CGFloat(up) / 1000)
        var head: [UInt8] = []
        u32(0x0001_0000, &head); u32(0x0001_0000, &head); u32(0, &head); u32(0x5F0F_3CF5, &head)
        u16(0x0003, &head); u16(up, &head)
        head += [UInt8](repeating: 0, count: 16)
        for v in bounds { u16(v & 0xFFFF, &head) }
        u16(0, &head); u16(3, &head); u16(2, &head); u16(0, &head); u16(0, &head)
        var hhea: [UInt8] = []
        u32(0x0001_0000, &hhea); u16(asc & 0xFFFF, &hhea); u16(desc & 0xFFFF, &hhea); u16(0, &hhea)
        u16(advances.max() ?? 0, &hhea); u16(0, &hhea); u16(0, &hhea); u16(bounds[2] & 0xFFFF, &hhea)
        u16(1, &hhea); u16(0, &hhea); u16(0, &hhea)
        hhea += [UInt8](repeating: 0, count: 8)
        u16(0, &hhea); u16(glyphCount, &hhea)
        var hmtx: [UInt8] = []
        for a in advances { u16(a, &hmtx); u16(0, &hmtx) }
        var maxp: [UInt8] = []
        u32(0x0000_5000, &maxp); u16(glyphCount, &maxp)
        var post: [UInt8] = []
        u32(0x0003_0000, &post); u32(0, &post); u16(0xFF9C, &post); u16(50, &post)
        post += [UInt8](repeating: 0, count: 20)
        // Names: family, style, full name, PostScript name.
        let clean = String(name.unicodeScalars.filter { $0.isASCII && $0.value > 32 && $0.value < 127 && !"[](){}<>/%".unicodeScalars.contains($0) }.prefix(60))
        let label = clean.isEmpty ? "Embedded" : clean
        let records: [(Int, String)] = [(1, label), (2, "Regular"), (4, label), (6, label)]
        var nameTable: [UInt8] = []
        var storage: [UInt8] = []
        u16(0, &nameTable); u16(records.count, &nameTable); u16(6 + records.count * 12, &nameTable)
        for (id, text) in records {
            let bytes = text.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
            u16(3, &nameTable); u16(1, &nameTable); u16(0x409, &nameTable); u16(id, &nameTable); u16(bytes.count, &nameTable); u16(storage.count, &nameTable)
            storage += bytes
        }
        nameTable += storage
        var os2: [UInt8] = []
        let avg = advances.filter { $0 > 0 }.reduce(0, +) / max(1, advances.filter { $0 > 0 }.count)
        u16(4, &os2); u16(avg, &os2); u16(400, &os2); u16(5, &os2); u16(0, &os2)
        for _ in 0..<10 { u16(0, &os2) }   // sub- and superscripts, strikeout
        u16(0, &os2)                       // family class
        os2 += [UInt8](repeating: 0, count: 10 + 16 + 4)   // panose, unicode ranges, vendor
        u16(0x0040, &os2); u16(Int(map.keys.min() ?? 32) & 0xFFFF, &os2); u16(Int(min(map.keys.max() ?? 0xFFFF, 0xFFFF)), &os2)
        u16(asc & 0xFFFF, &os2); u16(desc & 0xFFFF, &os2); u16(0, &os2); u16(max(0, asc), &os2); u16(max(0, -desc), &os2)
        u32(1, &os2); u32(0, &os2)
        u16(0, &os2); u16(0, &os2); u16(0, &os2); u16(32, &os2); u16(1, &os2)
        let tables: [(UInt32, [UInt8])] = [(0x4346_4620, [UInt8](data)), (0x4F53_2F32, os2), (0x636D_6170, cmap), (0x6865_6164, head),
                                           (0x6868_6561, hhea), (0x686D_7478, hmtx), (0x6D61_7870, maxp), (0x6E61_6D65, nameTable), (0x706F_7374, post)]
        return EmbeddedFonts.fontFile(tables)
    }

    // MARK: Reading

    /// An INDEX: the byte ranges of its items; `at` moves past it.
    private static func index(_ b: [UInt8], _ at: inout Int) -> [Range<Int>]? {
        guard at >= 0, at + 2 <= b.count else { return nil }
        let count = Int(b[at]) << 8 | Int(b[at + 1])
        at += 2
        if count == 0 { return [] }
        guard at < b.count else { return nil }
        let size = Int(b[at])
        at += 1
        guard (1...4).contains(size), at + (count + 1) * size <= b.count else { return nil }
        let start = at
        func offset(_ i: Int) -> Int { (0..<size).reduce(0) { $0 << 8 | Int(b[start + i * size + $1]) } }
        let base = start + (count + 1) * size - 1
        var result: [Range<Int>] = []
        result.reserveCapacity(count)
        var previous = offset(0)
        guard previous >= 1 else { return nil }
        for i in 1...count {
            let next = offset(i)
            guard next >= previous, base + next <= b.count else { return nil }
            result.append(base + previous..<base + next)
            previous = next
        }
        at = base + previous
        return result
    }

    /// An operand that is an offset or a size: one no file has is none.
    private static func whole(_ v: Double) -> Int { v.isFinite && abs(v) < 1e9 ? Int(v) : -1 }

    /// The part each glyph of a CID-keyed program goes by (FDSelect).
    private static func chosen(_ b: [UInt8], _ at: Int, count: Int, of parts: Int) -> [Int]? {
        guard at > 0, at < b.count else { return nil }
        var result: [Int] = []
        if b[at] == 0 {
            guard at + count < b.count else { return nil }
            result = b[(at + 1)...(at + count)].map(Int.init)
        } else if b[at] == 3 {
            guard at + 2 < b.count else { return nil }
            let n = Int(b[at + 1]) << 8 | Int(b[at + 2])
            guard n > 0, at + 4 + n * 3 < b.count else { return nil }
            func first(_ k: Int) -> Int { Int(b[at + 3 + k * 3]) << 8 | Int(b[at + 4 + k * 3]) }
            result = [Int](repeating: 0, count: count)
            for k in 0..<n {
                let (from, to) = (first(k), min(first(k + 1), count))
                guard k > 0 || from == 0 else { return nil }
                if from < to { for g in from..<to { result[g] = Int(b[at + 5 + k * 3]) } }
            }
        } else { return nil }
        return result.allSatisfy { $0 < parts } ? result : nil
    }

    /// A DICT: each operator's operands (two-byte operators as 1200 + the second byte).
    private static func dict(_ b: [UInt8], _ r: Range<Int>) -> [Int: [Double]] {
        var result: [Int: [Double]] = [:]
        var operands: [Double] = []
        var i = r.lowerBound
        let end = min(r.upperBound, b.count)
        while i < end {
            let v = Int(b[i])
            switch v {
            case 0...21:
                var op = v
                i += 1
                if v == 12 {
                    guard i < end else { return result }
                    op = 1200 + Int(b[i])
                    i += 1
                }
                result[op] = operands
                operands = []
            case 28:
                guard i + 2 < end else { return result }
                operands.append(Double(Int16(bitPattern: UInt16(b[i + 1]) << 8 | UInt16(b[i + 2]))))
                i += 3
            case 29:
                guard i + 4 < end else { return result }
                operands.append(Double(Int32(bitPattern: UInt32(b[i + 1]) << 24 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 8 | UInt32(b[i + 4]))))
                i += 5
            case 30:
                var text = ""
                i += 1
                var done = false
                while i < end, !done {
                    for nibble in [b[i] >> 4, b[i] & 0xF] where !done {
                        switch nibble {
                        case 0...9: text += String(nibble)
                        case 0xA: text += "."
                        case 0xB: text += "E"
                        case 0xC: text += "E-"
                        case 0xE: text += "-"
                        case 0xF: done = true
                        default: break
                        }
                    }
                    i += 1
                }
                operands.append(Double(text) ?? 0)
            case 32...246:
                operands.append(Double(v - 139))
                i += 1
            case 247...250:
                guard i + 1 < end else { return result }
                operands.append(Double((v - 247) * 256 + Int(b[i + 1]) + 108))
                i += 2
            case 251...254:
                guard i + 1 < end else { return result }
                operands.append(Double(-(v - 251) * 256 - Int(b[i + 1]) - 108))
                i += 2
            default:
                i += 1
            }
            if operands.count > 48 { return result }
        }
        return result
    }

    /// An outline that is only the name of two others, a letter and its accent.
    private static func composite(_ b: [UInt8], _ r: Range<Int>) -> Bool {
        var count = 0
        var i = r.lowerBound
        while i < r.upperBound {
            switch Int(b[i]) {
            case 28: i += 3
            case 32...246: i += 1
            case 247...254: i += 2
            case 255: i += 5
            case 14: return count == 4 || count == 5
            default: return false
            }
            count += 1
        }
        return false
    }

    private enum Width { case given(Double), usual, unknown }

    /// The width a Type 2 outline gives: an extra first operand before its first stem, hint mask, move or end.
    private static func width(_ b: [UInt8], _ r: Range<Int>) -> Width {
        var count = 0
        var first = 0.0
        var i = r.lowerBound
        while i < r.upperBound {
            let v = Int(b[i])
            var value = 0.0
            switch v {
            case 28:
                guard i + 2 < r.upperBound else { return .unknown }
                value = Double(Int16(bitPattern: UInt16(b[i + 1]) << 8 | UInt16(b[i + 2])))
                i += 3
            case 32...246:
                value = Double(v - 139)
                i += 1
            case 247...250:
                guard i + 1 < r.upperBound else { return .unknown }
                value = Double((v - 247) * 256 + Int(b[i + 1]) + 108)
                i += 2
            case 251...254:
                guard i + 1 < r.upperBound else { return .unknown }
                value = Double(-(v - 251) * 256 - Int(b[i + 1]) - 108)
                i += 2
            case 255:
                guard i + 4 < r.upperBound else { return .unknown }
                value = Double(Int32(bitPattern: UInt32(b[i + 1]) << 24 | UInt32(b[i + 2]) << 16 | UInt32(b[i + 3]) << 8 | UInt32(b[i + 4]))) / 65_536
                i += 5
            case 1, 3, 18, 23, 19, 20:
                return count % 2 == 1 ? .given(first) : .usual
            case 21:
                return count > 2 ? .given(first) : .usual
            case 4, 22:
                return count > 1 ? .given(first) : .usual
            case 14:
                return count == 1 || count == 5 ? .given(first) : .usual
            default:
                return .unknown
            }
            if count == 0 { first = value }
            count += 1
        }
        return .unknown
    }

    // MARK: Tables

    /// The 391 standard names of CFF fonts in their order, each with «=» and the letter it draws where it is one.
    static let standardNames: [String] = (
        ".notdef space=20 exclam=21 quotedbl=22 numbersign=23 dollar=24 percent=25 ampersand=26 quoteright=2019 " +
        "parenleft=28 parenright=29 asterisk=2A plus=2B comma=2C hyphen=2D period=2E slash=2F zero=30 one=31 two=32 " +
        "three=33 four=34 five=35 six=36 seven=37 eight=38 nine=39 colon=3A semicolon=3B less=3C equal=3D greater=3E " +
        "question=3F at=40 A=41 B=42 C=43 D=44 E=45 F=46 G=47 H=48 I=49 J=4A K=4B L=4C M=4D N=4E O=4F P=50 Q=51 R=52 " +
        "S=53 T=54 U=55 V=56 W=57 X=58 Y=59 Z=5A bracketleft=5B backslash=5C bracketright=5D asciicircum=5E " +
        "underscore=5F quoteleft=2018 a=61 b=62 c=63 d=64 e=65 f=66 g=67 h=68 i=69 j=6A k=6B l=6C m=6D n=6E o=6F p=70 " +
        "q=71 r=72 s=73 t=74 u=75 v=76 w=77 x=78 y=79 z=7A braceleft=7B bar=7C braceright=7D asciitilde=7E " +
        "exclamdown=A1 cent=A2 sterling=A3 fraction=2044 yen=A5 florin=192 section=A7 currency=A4 quotesingle=27 " +
        "quotedblleft=201C guillemotleft=AB guilsinglleft=2039 guilsinglright=203A fi=FB01 fl=FB02 endash=2013 " +
        "dagger=2020 daggerdbl=2021 periodcentered=B7 paragraph=B6 bullet=2022 quotesinglbase=201A quotedblbase=201E " +
        "quotedblright=201D guillemotright=BB ellipsis=2026 perthousand=2030 questiondown=BF grave=60 acute=B4 " +
        "circumflex=2C6 tilde=2DC macron=AF breve=2D8 dotaccent=2D9 dieresis=A8 ring=2DA cedilla=B8 hungarumlaut=2DD " +
        "ogonek=2DB caron=2C7 emdash=2014 AE=C6 ordfeminine=AA Lslash=141 Oslash=D8 OE=152 ordmasculine=BA ae=E6 " +
        "dotlessi=131 lslash=142 oslash=F8 oe=153 germandbls=DF onesuperior=B9 logicalnot=AC mu=B5 trademark=2122 " +
        "Eth=D0 onehalf=BD plusminus=B1 Thorn=DE onequarter=BC divide=F7 brokenbar=A6 degree=B0 thorn=FE " +
        "threequarters=BE twosuperior=B2 registered=AE minus=2212 eth=F0 multiply=D7 threesuperior=B3 copyright=A9 " +
        "Aacute=C1 Acircumflex=C2 Adieresis=C4 Agrave=C0 Aring=C5 Atilde=C3 Ccedilla=C7 Eacute=C9 Ecircumflex=CA " +
        "Edieresis=CB Egrave=C8 Iacute=CD Icircumflex=CE Idieresis=CF Igrave=CC Ntilde=D1 Oacute=D3 Ocircumflex=D4 " +
        "Odieresis=D6 Ograve=D2 Otilde=D5 Scaron=160 Uacute=DA Ucircumflex=DB Udieresis=DC Ugrave=D9 Yacute=DD " +
        "Ydieresis=178 Zcaron=17D aacute=E1 acircumflex=E2 adieresis=E4 agrave=E0 aring=E5 atilde=E3 ccedilla=E7 " +
        "eacute=E9 ecircumflex=EA edieresis=EB egrave=E8 iacute=ED icircumflex=EE idieresis=EF igrave=EC ntilde=F1 " +
        "oacute=F3 ocircumflex=F4 odieresis=F6 ograve=F2 otilde=F5 scaron=161 uacute=FA ucircumflex=FB udieresis=FC " +
        "ugrave=F9 yacute=FD ydieresis=FF zcaron=17E exclamsmall=F721 Hungarumlautsmall=F6F8 dollaroldstyle=F724 " +
        "dollarsuperior=F6E4 ampersandsmall=F726 Acutesmall=F7B4 parenleftsuperior=207D parenrightsuperior=207E " +
        "twodotenleader=2025 onedotenleader=2024 zerooldstyle=F730 oneoldstyle=F731 twooldstyle=F732 " +
        "threeoldstyle=F733 fouroldstyle=F734 fiveoldstyle=F735 sixoldstyle=F736 sevenoldstyle=F737 " +
        "eightoldstyle=F738 nineoldstyle=F739 commasuperior=F6E2 threequartersemdash=F6DE periodsuperior=F6E8 " +
        "questionsmall=F73F asuperior=F6E9 bsuperior=F6EA centsuperior=F6E0 dsuperior=F6EB esuperior=F6EC " +
        "isuperior=F6ED lsuperior=F6EE msuperior=F6EF nsuperior=207F osuperior=F6F0 rsuperior=F6F1 ssuperior=F6F2 " +
        "tsuperior=F6F3 ff=FB00 ffi=FB03 ffl=FB04 parenleftinferior=208D parenrightinferior=208E Circumflexsmall=F6F6 " +
        "hyphensuperior=F6E6 Gravesmall=F760 Asmall=F761 Bsmall=F762 Csmall=F763 Dsmall=F764 Esmall=F765 Fsmall=F766 " +
        "Gsmall=F767 Hsmall=F768 Ismall=F769 Jsmall=F76A Ksmall=F76B Lsmall=F76C Msmall=F76D Nsmall=F76E Osmall=F76F " +
        "Psmall=F770 Qsmall=F771 Rsmall=F772 Ssmall=F773 Tsmall=F774 Usmall=F775 Vsmall=F776 Wsmall=F777 Xsmall=F778 " +
        "Ysmall=F779 Zsmall=F77A colonmonetary=20A1 onefitted=F6DC rupiah=F6DD Tildesmall=F6FE exclamdownsmall=F7A1 " +
        "centoldstyle=F7A2 Lslashsmall=F6F9 Scaronsmall=F6FD Zcaronsmall=F6FF Dieresissmall=F7A8 Brevesmall=F6F4 " +
        "Caronsmall=F6F5 Dotaccentsmall=F6F7 Macronsmall=F7AF figuredash=2012 hypheninferior=F6E5 Ogoneksmall=F6FB " +
        "Ringsmall=F6FC Cedillasmall=F7B8 questiondownsmall=F7BF oneeighth=215B threeeighths=215C fiveeighths=215D " +
        "seveneighths=215E onethird=2153 twothirds=2154 zerosuperior=2070 foursuperior=2074 fivesuperior=2075 " +
        "sixsuperior=2076 sevensuperior=2077 eightsuperior=2078 ninesuperior=2079 zeroinferior=2080 oneinferior=2081 " +
        "twoinferior=2082 threeinferior=2083 fourinferior=2084 fiveinferior=2085 sixinferior=2086 seveninferior=2087 " +
        "eightinferior=2088 nineinferior=2089 centinferior=F6DF dollarinferior=F6E3 periodinferior=F6E7 " +
        "commainferior=F6E1 Agravesmall=F7E0 Aacutesmall=F7E1 Acircumflexsmall=F7E2 Atildesmall=F7E3 " +
        "Adieresissmall=F7E4 Aringsmall=F7E5 AEsmall=F7E6 Ccedillasmall=F7E7 Egravesmall=F7E8 Eacutesmall=F7E9 " +
        "Ecircumflexsmall=F7EA Edieresissmall=F7EB Igravesmall=F7EC Iacutesmall=F7ED Icircumflexsmall=F7EE " +
        "Idieresissmall=F7EF Ethsmall=F7F0 Ntildesmall=F7F1 Ogravesmall=F7F2 Oacutesmall=F7F3 Ocircumflexsmall=F7F4 " +
        "Otildesmall=F7F5 Odieresissmall=F7F6 OEsmall=F6FA Oslashsmall=F7F8 Ugravesmall=F7F9 Uacutesmall=F7FA " +
        "Ucircumflexsmall=F7FB Udieresissmall=F7FC Yacutesmall=F7FD Thornsmall=F7FE Ydieresissmall=F7FF 001.000 " +
        "001.001 001.002 001.003 Black Bold Book Light Medium Regular Roman Semibold " +
        "").split(separator: " ").map(String.init)
    /// Adobe standard encoding: code to standard name number.
    static let standardEncoding: [UInt16] = [
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 2, 3, 4,
        5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32,
        33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 58, 59,
        60, 61, 62, 63, 64, 65, 66, 67, 68, 69, 70, 71, 72, 73, 74, 75, 76, 77, 78, 79, 80, 81, 82, 83, 84, 85, 86,
        87, 88, 89, 90, 91, 92, 93, 94, 95, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 96, 97, 98, 99, 100, 101, 102, 103, 104, 105, 106, 107, 108, 109, 110, 0, 111,
        112, 113, 114, 0, 115, 116, 117, 118, 119, 120, 121, 122, 0, 123, 0, 124, 125, 126, 127, 128, 129, 130, 131,
        0, 132, 133, 0, 134, 135, 136, 137, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 138, 0, 139, 0, 0, 0, 0,
        140, 141, 142, 143, 0, 0, 0, 0, 0, 144, 0, 0, 0, 145, 0, 0, 146, 147, 148, 149, 0, 0, 0, 0
    ]
    /// WinAnsi (Windows code page 1252): code to letter.
    static let winAnsi: [UInt16] = [
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 32, 33, 34,
        35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 58, 59, 60, 61,
        62, 63, 64, 65, 66, 67, 68, 69, 70, 71, 72, 73, 74, 75, 76, 77, 78, 79, 80, 81, 82, 83, 84, 85, 86, 87, 88,
        89, 90, 91, 92, 93, 94, 95, 96, 97, 98, 99, 100, 101, 102, 103, 104, 105, 106, 107, 108, 109, 110, 111, 112,
        113, 114, 115, 116, 117, 118, 119, 120, 121, 122, 123, 124, 125, 126, 127, 8364, 0, 8218, 402, 8222, 8230,
        8224, 8225, 710, 8240, 352, 8249, 338, 0, 381, 0, 0, 8216, 8217, 8220, 8221, 8226, 8211, 8212, 732, 8482,
        353, 8250, 339, 0, 382, 376, 160, 161, 162, 163, 164, 165, 166, 167, 168, 169, 170, 171, 172, 173, 174, 175,
        176, 177, 178, 179, 180, 181, 182, 183, 184, 185, 186, 187, 188, 189, 190, 191, 192, 193, 194, 195, 196, 197,
        198, 199, 200, 201, 202, 203, 204, 205, 206, 207, 208, 209, 210, 211, 212, 213, 214, 215, 216, 217, 218, 219,
        220, 221, 222, 223, 224, 225, 226, 227, 228, 229, 230, 231, 232, 233, 234, 235, 236, 237, 238, 239, 240, 241,
        242, 243, 244, 245, 246, 247, 248, 249, 250, 251, 252, 253, 254, 255
    ]
    /// Mac Roman: code to letter.
    static let macRoman: [UInt16] = [
        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 32, 33, 34,
        35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55, 56, 57, 58, 59, 60, 61,
        62, 63, 64, 65, 66, 67, 68, 69, 70, 71, 72, 73, 74, 75, 76, 77, 78, 79, 80, 81, 82, 83, 84, 85, 86, 87, 88,
        89, 90, 91, 92, 93, 94, 95, 96, 97, 98, 99, 100, 101, 102, 103, 104, 105, 106, 107, 108, 109, 110, 111, 112,
        113, 114, 115, 116, 117, 118, 119, 120, 121, 122, 123, 124, 125, 126, 127, 196, 197, 199, 201, 209, 214, 220,
        225, 224, 226, 228, 227, 229, 231, 233, 232, 234, 235, 237, 236, 238, 239, 241, 243, 242, 244, 246, 245, 250,
        249, 251, 252, 8224, 176, 162, 163, 167, 8226, 182, 223, 174, 169, 8482, 180, 168, 8800, 198, 216, 8734, 177,
        8804, 8805, 165, 181, 8706, 8721, 8719, 960, 8747, 170, 186, 937, 230, 248, 191, 161, 172, 8730, 402, 8776,
        8710, 171, 187, 8230, 160, 192, 195, 213, 338, 339, 8211, 8212, 8220, 8221, 8216, 8217, 247, 9674, 255, 376,
        8260, 8364, 8249, 8250, 64257, 64258, 8225, 183, 8218, 8222, 8240, 194, 202, 193, 203, 200, 205, 206, 207,
        204, 211, 212, 63743, 210, 218, 219, 217, 305, 710, 732, 175, 728, 729, 730, 184, 733, 731, 711
    ]
}
