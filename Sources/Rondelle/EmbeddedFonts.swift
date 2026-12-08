import AppKit
import CoreGraphics

/// The fonts a PDF carries inside itself, for writing translated text in the document's own letters. Read from the
/// page's resources (and the forms it draws), never installed: they exist only for this document, in memory.
enum EmbeddedFonts {
    /// Font programs larger than this are left alone.
    static let maxProgramBytes = 20 * 1024 * 1024

    /// Bare CFF programs, fonts without the PDF's map of codes to letters and the closest installed font (F1),
    /// switched off with `RONDELLE_F_OFF` (test builds only).
    #if DEBUG
    static let off = ProcessInfo.processInfo.environment["RONDELLE_F_OFF"] != nil
    #else
    static let off = false
    #endif

    /// By the font's PDF name («BAAAAA+Carlito-Bold») and by that name without the subset prefix. `unread` gets the
    /// fonts whose program the PDF carries but that can't be used.
    static func programs(of page: CGPDFPage) -> [String: CGFont] {
        var unread = Set<String>()
        return programs(of: page, unread: &unread)
    }

    static func programs(of page: CGPDFPage, unread: inout Set<String>) -> [String: CGFont] {
        var fresh = Set<String>()
        return programs(of: page, unread: &unread, fresh: &fresh)
    }

    /// `fresh` gets the fonts read only by the rules of F1 (a bare CFF program, letters from the encoding).
    static func programs(of page: CGPDFPage, unread: inout Set<String>, fresh: inout Set<String>) -> [String: CGFont] {
        var result: [String: CGFont] = [:]
        var missed = Set<String>()
        var newer = Set<String>()
        var seen = Set<Int>()
        func collect(_ resources: CGPDFDictionaryRef?, depth: Int) {
            guard let resources, depth <= 2 else { return }
            var fonts: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(resources, "Font", &fonts), let fonts {
                CGPDFDictionaryApplyBlock(fonts, { _, object, _ in
                    var font: CGPDFDictionaryRef?
                    if CGPDFObjectGetValue(object, .dictionary, &font), let font, seen.insert(unsafeBitCast(font, to: Int.self)).inserted {
                        load(font, into: &result, missed: &missed, fresh: &newer)
                    }
                    return true
                }, nil)
            }
            var objects: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(resources, "XObject", &objects), let objects {
                CGPDFDictionaryApplyBlock(objects, { _, object, _ in
                    var stream: CGPDFStreamRef?
                    var inner: CGPDFDictionaryRef?
                    if CGPDFObjectGetValue(object, .stream, &stream), let stream, let dictionary = CGPDFStreamGetDictionary(stream),
                       seen.insert(unsafeBitCast(dictionary, to: Int.self)).inserted,
                       CGPDFDictionaryGetDictionary(dictionary, "Resources", &inner) {
                        collect(inner, depth: depth + 1)
                    }
                    return true
                }, nil)
            }
        }
        // Resources may be inherited from the page tree.
        var node = page.dictionary
        while let current = node {
            var resources: CGPDFDictionaryRef?
            if CGPDFDictionaryGetDictionary(current, "Resources", &resources) { collect(resources, depth: 0); break }
            var parent: CGPDFDictionaryRef?
            node = CGPDFDictionaryGetDictionary(current, "Parent", &parent) ? parent : nil
        }
        unread.formUnion(missed.filter { result[$0] == nil })
        fresh.formUnion(newer)
        return result
    }

    private static func load(_ font: CGPDFDictionaryRef, into result: inout [String: CGFont], missed: inout Set<String>, fresh: inout Set<String>) {
        var base: UnsafePointer<CChar>?
        guard CGPDFDictionaryGetName(font, "BaseFont", &base), let base else { return }
        let name = String(cString: base)
        var descriptor: CGPDFDictionaryRef?
        if !CGPDFDictionaryGetDictionary(font, "FontDescriptor", &descriptor) {
            var descendants: CGPDFArrayRef?
            var first: CGPDFDictionaryRef?
            if CGPDFDictionaryGetArray(font, "DescendantFonts", &descendants), let descendants, CGPDFArrayGetDictionary(descendants, 0, &first), let first {
                CGPDFDictionaryGetDictionary(first, "FontDescriptor", &descriptor)
            }
        }
        guard let descriptor else { return }
        var stream: CGPDFStreamRef?
        var key = ""
        for k in ["FontFile2", "FontFile3", "FontFile"] where stream == nil {
            if CGPDFDictionaryGetStream(descriptor, k, &stream) { key = k }
        }
        guard let stream else { return }
        // (A program that turns out unusable is counted as not read.)
        missed.insert(name)
        missed.insert(cleanName(name))
        var format = CGPDFDataFormat.raw
        guard let data = CGPDFStreamCopyData(stream, &format), format == .raw,
              CFDataGetLength(data) > 0, CFDataGetLength(data) <= maxProgramBytes, let widths = widths(font) else { return }
        // Used only when its letters prove to be the PDF's: each letter's width in the program must be the width the
        // PDF gives for it. Some subsets reach their letters only through the PDF's codes, or carry a letter table
        // that points at other glyphs: they get a table built from the PDF's own map of codes to letters, checked
        // the same way. A font that can't be checked is not used. Without that map, the letters come from the
        // font's encoding.
        var program: CGFont
        var subtype: UnsafePointer<CChar>?
        if !off, key == "FontFile3", let info = CGPDFStreamGetDictionary(stream), CGPDFDictionaryGetName(info, "Subtype", &subtype), let subtype,
           strcmp(subtype, "Type1C") == 0 || strcmp(subtype, "CIDFontType0C") == 0 && !PDFLayoutTranslate.off(.keyed) {
            // A bare CFF program, which this Mac can't open as it is: wrapped as an OpenType font.
            guard let cff = CFFFont(data as Data), let wrapped = wrapped(cff, font: font, descriptor: descriptor, widths: widths) else { return }
            program = wrapped
            fresh.insert(name)
        } else {
            let own = toUnicode(font)
            guard let provider = CGDataProvider(data: data), let opened = CGFont(provider),
                  let letters = own ?? (off ? nil : encodingLetters(font, cff: nil)), !letters.isEmpty else { return }
            program = opened
            if own == nil { fresh.insert(name) }
            if !matches(program, letters: letters, widths: widths) {
                guard let glyphs = glyphsByCode(font, program: program) else { return }
                var map: [UInt32: UInt16] = [:]
                for (code, letter) in letters.sorted(by: { $0.key < $1.key }) where letter.value <= 0xFFFF {
                    if let glyph = glyphs(code), glyph != 0, map[letter.value] == nil { map[letter.value] = glyph }
                }
                guard let rebuilt = withLetterMap(program, map), matches(rebuilt, letters: letters, widths: widths) else { return }
                program = rebuilt
            }
        }
        result[name] = program
        let clean = cleanName(name)
        if result[clean] == nil { result[clean] = program }
    }

    /// A CFF program as an OpenType font: each letter reaches the glyph the PDF draws for it (by the glyph's name in
    /// the PDF's encoding, or by the program's own codes), and the glyphs no code reaches by their names.
    private static func wrapped(_ cff: CFFFont, font: CGPDFDictionaryRef, descriptor: CGPDFDictionaryRef, widths: [UInt32: CGFloat]) -> CGFont? {
        // Two-byte codes: the letters' numbers, which the program gives a glyph each (or are the glyphs' own).
        var subtype: UnsafePointer<CChar>?
        let twoBytes = CGPDFDictionaryGetName(font, "Subtype", &subtype) && subtype.map { strcmp($0, "Type0") == 0 } == true
        if twoBytes {
            var coding: UnsafePointer<CChar>?
            guard CGPDFDictionaryGetName(font, "Encoding", &coding), let coding, strcmp(coding, "Identity-H") == 0 else { return nil }
        } else if cff.numbers != nil { return nil }
        guard let letters = toUnicode(font) ?? (twoBytes ? nil : encodingLetters(font, cff: cff)), !letters.isEmpty else { return nil }
        let differences = twoBytes ? [:] : differenceNames(font)
        let named = !twoBytes && baseEncoding(font) != nil
        func glyph(_ code: UInt32) -> UInt16? {
            if twoBytes { return cff.numbers.map { $0[code] } ?? (code <= 0xFFFF ? UInt16(code) : nil) }
            if let name = differences[code] { return cff.glyph(named: name) }
            return named ? nil : cff.encoding[code]
        }
        var map: [UInt32: UInt16] = [:]
        var extra: [UInt16: CGFloat] = [:]
        let scale = CGFloat(cff.unitsPerEm) / 1000
        for (code, letter) in letters.sorted(by: { $0.key < $1.key }) {
            guard let g = glyph(code), g != 0, Int(g) < cff.glyphCount else { continue }
            if map[letter.value] == nil { map[letter.value] = g }
            if extra[g] == nil, let w = widths[code] { extra[g] = w * scale }
        }
        for (g, glyphName) in cff.names.enumerated() where g > 0 {
            guard let glyphName, let letter = CFFFont.letter(of: glyphName), map[letter.value] == nil else { continue }
            map[letter.value] = UInt16(g)
        }
        for (code, letter) in letters { if let g = map[letter.value], extra[g] == nil, let w = widths[code] { extra[g] = w * scale } }
        var ascent: CGFloat = 0, descent: CGFloat = 0
        CGPDFDictionaryGetNumber(descriptor, "Ascent", &ascent)
        CGPDFDictionaryGetNumber(descriptor, "Descent", &descent)
        if ascent <= 0 { ascent = CGFloat(cff.bounds[3]) / scale }
        if descent >= 0 { descent = CGFloat(cff.bounds[1]) / scale }
        guard let program = cff.openType(map: map, extra: extra, ascent: ascent, descent: descent),
              matches(program, letters: letters, widths: widths) else { return nil }
        return program
    }

    /// A simple font's letters from its encoding, for a font without the PDF's own map: a named encoding and its
    /// differences (by glyph name), or a CFF program's own codes.
    private static func encodingLetters(_ font: CGPDFDictionaryRef, cff: CFFFont?) -> [UInt32: Unicode.Scalar]? {
        var result: [UInt32: Unicode.Scalar] = [:]
        if let table = baseEncoding(font) {
            for (code, v) in table.enumerated() where v != 0 { if let l = Unicode.Scalar(UInt32(v)) { result[UInt32(code)] = l } }
        } else if let cff {
            for (code, g) in cff.encoding { if let n = cff.names[Int(g)], let l = CFFFont.letter(of: n) { result[code] = l } }
        }
        for (code, name) in differenceNames(font) { result[code] = CFFFont.letter(of: name) }
        return result.isEmpty ? nil : result
    }

    /// The font's named encoding (or its differences' base), code to letter.
    private static func baseEncoding(_ font: CGPDFDictionaryRef) -> [UInt16]? {
        var name: UnsafePointer<CChar>?
        var dict: CGPDFDictionaryRef?
        if !CGPDFDictionaryGetName(font, "Encoding", &name), CGPDFDictionaryGetDictionary(font, "Encoding", &dict), let dict {
            CGPDFDictionaryGetName(dict, "BaseEncoding", &name)
        }
        guard let name else { return nil }
        switch String(cString: name) {
        case "WinAnsiEncoding": return CFFFont.winAnsi
        case "MacRomanEncoding": return CFFFont.macRoman
        case "StandardEncoding": return CFFFont.standardEncoding.map { sid in CFFFont.standardName(Int(sid)).flatMap(CFFFont.letter).map { UInt16(truncatingIfNeeded: $0.value) } ?? 0 }
        default: return nil
        }
    }

    /// The glyph names an encoding's differences give codes.
    private static func differenceNames(_ font: CGPDFDictionaryRef) -> [UInt32: String] {
        var dict: CGPDFDictionaryRef?
        var array: CGPDFArrayRef?
        guard CGPDFDictionaryGetDictionary(font, "Encoding", &dict), let dict, CGPDFDictionaryGetArray(dict, "Differences", &array), let array else { return [:] }
        var result: [UInt32: String] = [:]
        var code: UInt32 = 0
        for i in 0..<min(CGPDFArrayGetCount(array), 4096) {
            var n: CGPDFInteger = 0
            var name: UnsafePointer<CChar>?
            if CGPDFArrayGetInteger(array, i, &n), n >= 0, n < 256 { code = UInt32(n) } else if CGPDFArrayGetName(array, i, &name), let name {
                if code < 256 { result[code] = String(cString: name) }
                code += 1
            }
        }
        return result
    }

    /// The width the PDF gives each code, in thousandths of the size.
    private static func widths(_ font: CGPDFDictionaryRef) -> [UInt32: CGFloat]? {
        var result: [UInt32: CGFloat] = [:]
        var array: CGPDFArrayRef?
        var first: CGPDFInteger = 0
        if CGPDFDictionaryGetInteger(font, "FirstChar", &first), CGPDFDictionaryGetArray(font, "Widths", &array), let array {
            for i in 0..<min(CGPDFArrayGetCount(array), 65_536) {
                var w: CGPDFReal = 0
                if CGPDFArrayGetNumber(array, i, &w) { result[UInt32(first) + UInt32(i)] = w }
            }
            return result.isEmpty ? nil : result
        }
        var descendants: CGPDFArrayRef?
        var cid: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetArray(font, "DescendantFonts", &descendants), let descendants, CGPDFArrayGetDictionary(descendants, 0, &cid), let cid,
              CGPDFDictionaryGetArray(cid, "W", &array), let array else { return nil }
        // «c [w1 w2 …]» or «c1 c2 w».
        var i = 0
        let count = min(CGPDFArrayGetCount(array), 200_000)
        while i < count {
            var start: CGPDFInteger = 0
            guard CGPDFArrayGetInteger(array, i, &start) else { break }
            var list: CGPDFArrayRef?
            if CGPDFArrayGetArray(array, i + 1, &list), let list {
                for k in 0..<min(CGPDFArrayGetCount(list), 65_536) {
                    var w: CGPDFReal = 0
                    if CGPDFArrayGetNumber(list, k, &w) { result[UInt32(start) + UInt32(k)] = w }
                }
                i += 2
            } else {
                var end: CGPDFInteger = 0
                var w: CGPDFReal = 0
                guard CGPDFArrayGetInteger(array, i + 1, &end), CGPDFArrayGetNumber(array, i + 2, &w), end >= start, end - start < 65_536 else { break }
                for c in start...end { result[UInt32(c)] = w }
                i += 3
            }
        }
        return result.isEmpty ? nil : result
    }

    /// Whether the program draws each letter with the width the PDF gives it: a wrong letter table shows at once.
    private static func matches(_ program: CGFont, letters: [UInt32: Unicode.Scalar], widths: [UInt32: CGFloat]) -> Bool {
        let font = CTFontCreateWithGraphicsFont(program, 1000, nil, nil)
        var checked = 0, wrong = 0
        for (code, letter) in letters where letter.properties.isAlphabetic || letter.properties.numericType != nil {
            guard let expected = widths[code], expected > 0 else { continue }
            var units = Array(String(letter).utf16)
            var glyphs = [CGGlyph](repeating: 0, count: units.count)
            checked += 1
            guard units.count == 1, CTFontGetGlyphsForCharacters(font, &units, &glyphs, 1), glyphs[0] != 0 else { wrong += 1; continue }
            var advance = CGSize.zero
            CTFontGetAdvancesForGlyphs(font, .horizontal, &glyphs, &advance, 1)
            if abs(advance.width - expected) > max(12, expected * 0.04) { wrong += 1 }
        }
        return checked >= 3 && wrong * 20 <= checked
    }

    /// The PDF's own map from a font's codes to letters (single letters only).
    private static func toUnicode(_ font: CGPDFDictionaryRef) -> [UInt32: Unicode.Scalar]? {
        var stream: CGPDFStreamRef?
        var format = CGPDFDataFormat.raw
        guard CGPDFDictionaryGetStream(font, "ToUnicode", &stream), let stream, let data = CGPDFStreamCopyData(stream, &format),
              format == .raw, CFDataGetLength(data) < 2_000_000, let text = String(data: data as Data, encoding: .isoLatin1) else { return nil }
        var result: [UInt32: Unicode.Scalar] = [:]
        func hex(_ s: Substring) -> UInt32? { UInt32(s.filter(\.isHexDigit), radix: 16) }
        func letter(_ s: Substring) -> Unicode.Scalar? {
            let digits = s.filter(\.isHexDigit)
            guard digits.count == 4, let v = UInt32(digits, radix: 16) else { return nil }
            return Unicode.Scalar(v)
        }
        func sections(_ begin: String, _ end: String) -> [Substring] {
            var found: [Substring] = []
            var rest = text[...]
            while let a = rest.range(of: begin), let b = rest[a.upperBound...].range(of: end) {
                found.append(rest[a.upperBound..<b.lowerBound])
                rest = rest[b.upperBound...]
            }
            return found
        }
        func tokens(_ s: Substring) -> [Substring] {
            var out: [Substring] = []
            var rest = s
            while let open = rest.firstIndex(where: { $0 == "<" || $0 == "[" }) {
                if rest[open] == "[" {
                    guard let close = rest[open...].firstIndex(of: "]") else { break }
                    out.append(rest[open...close])
                    rest = rest[rest.index(after: close)...]
                } else {
                    guard let close = rest[open...].firstIndex(of: ">") else { break }
                    out.append(rest[rest.index(after: open)..<close])
                    rest = rest[rest.index(after: close)...]
                }
            }
            return out
        }
        for section in sections("beginbfchar", "endbfchar") {
            let t = tokens(section)
            for k in stride(from: 0, to: t.count - 1, by: 2) {
                if let code = hex(t[k]), let l = letter(t[k + 1]) { result[code] = l }
            }
        }
        for section in sections("beginbfrange", "endbfrange") {
            let t = tokens(section)
            for k in stride(from: 0, to: t.count - 2, by: 3) {
                guard let low = hex(t[k]), let high = hex(t[k + 1]), high >= low, high - low < 0x10000 else { continue }
                if t[k + 2].hasPrefix("[") {
                    let items = t[k + 2].dropFirst().dropLast().split(separator: ">").map { $0.drop { $0 != "<" }.dropFirst() }
                    for (n, item) in items.enumerated() where low + UInt32(n) <= high { if let l = letter(item) { result[low + UInt32(n)] = l } }
                } else if let first = letter(t[k + 2]) {
                    for n in 0...(high - low) { if let l = Unicode.Scalar(first.value + n) { result[low + n] = l } }
                }
            }
        }
        return result
    }

    /// How the PDF reaches a glyph from one of its codes: the code itself for fonts with two-byte codes (glyph
    /// numbers), otherwise through the program's own code tables.
    private static func glyphsByCode(_ font: CGPDFDictionaryRef, program: CGFont) -> ((UInt32) -> UInt16?)? {
        var subtype: UnsafePointer<CChar>?
        if CGPDFDictionaryGetName(font, "Subtype", &subtype), let subtype, strcmp(subtype, "Type0") == 0 {
            var descendants: CGPDFArrayRef?
            var first: CGPDFDictionaryRef?
            var map: UnsafePointer<CChar>?
            var stream: CGPDFStreamRef?
            if CGPDFDictionaryGetArray(font, "DescendantFonts", &descendants), let descendants, CGPDFArrayGetDictionary(descendants, 0, &first), let first,
               CGPDFDictionaryGetStream(first, "CIDToGIDMap", &stream), let stream {
                var format = CGPDFDataFormat.raw
                guard let data = CGPDFStreamCopyData(stream, &format) as Data?, format == .raw else { return nil }
                return { code in
                    let i = Int(code) * 2
                    return i + 1 < data.count ? UInt16(data[data.startIndex + i]) << 8 | UInt16(data[data.startIndex + i + 1]) : nil
                }
            }
            _ = map
            return { code in code <= 0xFFFF ? UInt16(code) : nil }
        }
        guard let table = program.table(for: 0x636D_6170) as Data? else { return nil }   // 'cmap'
        let subtables = codeTables(table)
        return { code in
            for (platform, encoding, lookup) in subtables {
                if platform == 3, encoding == 0, let g = lookup(0xF000 + code) ?? lookup(code) { return g }
                if platform == 1, encoding == 0, let g = lookup(code) { return g }
                if platform == 3, encoding == 1, let g = lookup(code) { return g }
            }
            return nil
        }
    }

    /// A program's code tables (formats 0, 4 and 6).
    private static func codeTables(_ d: Data) -> [(Int, Int, (UInt32) -> UInt16?)] {
        let b = [UInt8](d)
        func u16(_ o: Int) -> Int { o + 1 < b.count ? Int(b[o]) << 8 | Int(b[o + 1]) : 0 }
        func u32(_ o: Int) -> Int { u16(o) << 16 | u16(o + 2) }
        var result: [(Int, Int, (UInt32) -> UInt16?)] = []
        let count = min(u16(2), 64)
        for k in 0..<count {
            let entry = 4 + k * 8
            let platform = u16(entry), encoding = u16(entry + 2), at = u32(entry + 4)
            guard at < b.count else { continue }
            switch u16(at) {
            case 0:
                result.append((platform, encoding, { c in c < 256 && at + 6 + Int(c) < b.count ? UInt16(b[at + 6 + Int(c)]) : nil }))
            case 6:
                let first = u16(at + 6), n = u16(at + 8)
                result.append((platform, encoding, { c in
                    let i = Int(c) - first
                    return i >= 0 && i < n ? UInt16(u16(at + 10 + i * 2)) : nil
                }))
            case 4:
                let segs = u16(at + 6) / 2
                let ends = at + 14, starts = ends + segs * 2 + 2, deltas = starts + segs * 2, offsets = deltas + segs * 2
                result.append((platform, encoding, { c in
                    let c = Int(c)
                    for s in 0..<segs where c <= u16(ends + s * 2) {
                        guard c >= u16(starts + s * 2) else { return nil }
                        let offset = u16(offsets + s * 2)
                        if offset == 0 { return UInt16((c + u16(deltas + s * 2)) & 0xFFFF) }
                        let g = u16(offsets + s * 2 + offset + (c - u16(starts + s * 2)) * 2)
                        return g == 0 ? nil : UInt16((g + u16(deltas + s * 2)) & 0xFFFF)
                    }
                    return nil
                }))
            default:
                continue
            }
        }
        return result
    }

    /// The same program with a Unicode code table of its own (the others dropped), ready for ordinary text.
    private static func withLetterMap(_ program: CGFont, _ map: [UInt32: UInt16]) -> CGFont? {
        guard let cmap = cmapTable(map), let tags = program.tableTags else { return nil }
        let cmapTag: UInt32 = 0x636D_6170
        var tables: [(UInt32, [UInt8])] = []
        for k in 0..<CFArrayGetCount(tags as CFArray) {
            let tag = UInt32(UInt(bitPattern: CFArrayGetValueAtIndex(tags as CFArray, k)))
            if tag != cmapTag, let data = program.table(for: tag) as Data? { tables.append((tag, [UInt8](data))) }
        }
        tables.append((cmapTag, cmap))
        return fontFile(tables)
    }

    /// A code table from letters to glyphs (format 4, one segment per letter, letters up to U+FFFF).
    static func cmapTable(_ map: [UInt32: UInt16]) -> [UInt8]? {
        let codes = map.keys.filter { $0 < 0xFFFF }.sorted()
        guard !codes.isEmpty else { return nil }
        var cmap: [UInt8] = []
        func put16(_ v: Int, _ into: inout [UInt8]) { into += [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
        let segs = codes.count + 1
        var sub: [UInt8] = []
        put16(4, &sub); put16(16 + segs * 8, &sub); put16(0, &sub); put16(segs * 2, &sub)
        var power = 1, exponent = 0
        while power * 2 <= segs { power *= 2; exponent += 1 }
        put16(power * 2, &sub); put16(exponent, &sub); put16(segs * 2 - power * 2, &sub)
        for c in codes { put16(Int(c), &sub) }
        put16(0xFFFF, &sub); put16(0, &sub)
        for c in codes { put16(Int(c), &sub) }
        put16(0xFFFF, &sub)
        for c in codes { put16((Int(map[c]!) - Int(c)) & 0xFFFF, &sub) }
        put16(1, &sub)
        for _ in 0..<segs { put16(0, &sub) }
        guard sub.count < 65_536 else { return nil }
        put16(0, &cmap); put16(1, &cmap); put16(3, &cmap); put16(1, &cmap)
        cmap += [0, 0, 0, 12] + sub
        return cmap
    }

    /// A font file from its tables: header, table list, tables on four-byte boundaries.
    static func fontFile(_ list: [(UInt32, [UInt8])]) -> CGFont? {
        let tables = list.sorted { $0.0 < $1.0 }
        var out: [UInt8] = []
        func put16(_ v: Int) { out += [UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
        func put32(_ v: UInt32) { out += [UInt8(v >> 24), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)] }
        let cff = tables.contains { $0.0 == 0x4346_4620 }
        put32(cff ? 0x4F54_544F : 0x0001_0000)
        var p = 1, e = 0
        while p * 2 <= tables.count { p *= 2; e += 1 }
        put16(tables.count); put16(p * 16); put16(e); put16(tables.count * 16 - p * 16)
        var offset = 12 + tables.count * 16
        for (tag, data) in tables {
            var sum: UInt32 = 0
            var padded = data
            while padded.count % 4 != 0 { padded.append(0) }
            for i in stride(from: 0, to: padded.count, by: 4) {
                sum = sum &+ (UInt32(padded[i]) << 24 | UInt32(padded[i + 1]) << 16 | UInt32(padded[i + 2]) << 8 | UInt32(padded[i + 3]))
            }
            put32(tag); put32(sum); put32(UInt32(offset)); put32(UInt32(data.count))
            offset += padded.count
        }
        for (_, data) in tables {
            out += data
            while out.count % 4 != 0 { out.append(0) }
        }
        guard let provider = CGDataProvider(data: Data(out) as CFData) else { return nil }
        return CGFont(provider)
    }

    // MARK: The closest installed font

    private static let lock = NSLock()
    private static var nearest: [String: (family: String, scale: CGFloat)?] = [:]
    /// Families installed with macOS, sans serif and serif.
    static let candidates = ["Helvetica Neue", "Avenir Next", "Gill Sans", "Verdana", "Arial", "Futura", "Optima", "Trebuchet MS",
                             "Times New Roman", "Georgia", "Palatino", "Charter", "Baskerville"]

    /// For the letters an embedded program lacks: the installed family whose small letters are most like the
    /// program's (their height and width, and the foot of an «l», which serifs widen), at the size that gives its
    /// small letters the program's height. Weight and slant from the font's name.
    static func closest(to program: CGFont, name: String, size: CGFloat) -> NSFont? {
        let key = "\((program.postScriptName as String?) ?? "")-\(program.numberOfGlyphs)-\(name)"
        lock.lock()
        let cached = nearest[key]
        lock.unlock()
        let pick: (family: String, scale: CGFloat)?
        if let cached {
            pick = cached
        } else {
            pick = measureClosest(program, name: name)
            lock.lock()
            nearest[key] = .some(pick)
            lock.unlock()
        }
        guard let pick else { return nil }
        return face(pick.family, name: name, size: size * pick.scale)
    }

    private static func measureClosest(_ program: CGFont, name: String) -> (family: String, scale: CGFloat)? {
        guard let own = shape(CTFontCreateWithGraphicsFont(program, 1000, nil, nil)) else { return nil }
        var best: (family: String, scale: CGFloat, score: CGFloat)?
        for family in candidates {
            guard let font = face(family, name: name, size: 1000), let other = shape(font as CTFont) else { continue }
            let score = abs(log(other.width / own.width)) + abs(log(other.x / own.x)) + 0.7 * abs(log(other.foot / own.foot))
            if score < best?.score ?? .infinity { best = (family, own.x / other.x, score) }
        }
        return best.map { ($0.family, $0.scale) }
    }

    /// A font's small letters at size 1000: the height of an «x», the mean width of round and straight letters,
    /// the width of an «l» (or «i», «I») against that height.
    private static func shape(_ font: CTFont) -> (x: CGFloat, width: CGFloat, foot: CGFloat)? {
        func glyph(_ c: Unicode.Scalar) -> CGGlyph? {
            guard usable(font, c) else { return nil }
            var units = Array(String(c).utf16)
            var glyphs = [CGGlyph](repeating: 0, count: units.count)
            guard units.count == 1, CTFontGetGlyphsForCharacters(font, &units, &glyphs, 1) else { return nil }
            return glyphs[0]
        }
        func bounds(_ g: CGGlyph) -> CGRect {
            var g = g
            var r = CGRect.zero
            CTFontGetBoundingRectsForGlyphs(font, .horizontal, &g, &r, 1)
            return r
        }
        guard let x = "xvzwu".unicodeScalars.lazy.compactMap(glyph).first.map({ bounds($0).maxY }), x > 100,
              let foot = "liI".unicodeScalars.lazy.compactMap(glyph).first.map({ bounds($0).width / x }), foot > 0 else { return nil }
        var widths: [CGFloat] = []
        for c in "aenorsu".unicodeScalars {
            guard var g = glyph(c) else { continue }
            var advance = CGSize.zero
            CTFontGetAdvancesForGlyphs(font, .horizontal, &g, &advance, 1)
            widths.append(advance.width)
        }
        guard widths.count >= 3 else { return nil }
        return (x, widths.reduce(0, +) / CGFloat(widths.count), foot)
    }

    /// A family's face with the weight and slant a PDF font's name gives («-Light», «SemiBold», «-It»).
    static func face(_ family: String, name: String, size: CGFloat) -> NSFont? {
        let lower = cleanName(name).lowercased()
        var traits: NSFontTraitMask = []
        var weight = 5
        if ["black", "heavy", "ultra"].contains(where: { lower.contains($0) }) { weight = 11 } else if ["semibold", "demibold", "demi"].contains(where: { lower.contains($0) }) {
            weight = 8
        } else if lower.contains("bold") { weight = 9 } else if lower.contains("medium") { weight = 6 } else if ["light", "thin"].contains(where: { lower.contains($0) }) { weight = 3 }
        if weight >= 8 { traits.insert(.boldFontMask) }
        if lower.contains("italic") || lower.contains("oblique") || lower.hasSuffix("-it") { traits.insert(.italicFontMask) }
        return NSFontManager.shared.font(withFamily: family, traits: traits, weight: weight, size: size)
    }

    static func cleanName(_ name: String) -> String {
        name.count > 7 && name[name.index(name.startIndex, offsetBy: 6)] == "+" ? String(name.dropFirst(7)) : name
    }

    /// Whether the program has letters for most of a text: some embedded fonts can't be used for new text (their
    /// letters are reached only through the PDF's own codes). The letters it lacks come from the closest installed
    /// font (see `closest`): a «,» or a «%» missing from a short label doesn't set it all in another font.
    /// `strict`: nearly all of them, as before F1.
    static func covers(_ program: CGFont, _ text: String, strict: Bool = off) -> Bool {
        let font = CTFontCreateWithGraphicsFont(program, 12, nil, nil)
        let wanted = text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) && (strict || $0 != "\u{FFFC}") }
        guard !wanted.isEmpty else { return false }
        let missing = wanted.filter { !usable(font, $0) }.count
        return Double(missing) <= Double(wanted.count) * (strict ? 0.05 : 0.4)
    }

    static func has(_ font: CTFont, _ scalar: Unicode.Scalar) -> Bool {
        var units = Array(String(scalar).utf16)
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        return CTFontGetGlyphsForCharacters(font, &units, &glyphs, units.count) && glyphs.allSatisfy { $0 != 0 }
    }

    /// Mapped to a glyph that draws something: some subsets keep every letter's place but empty the unused ones.
    static func usable(_ font: CTFont, _ scalar: Unicode.Scalar) -> Bool {
        var units = Array(String(scalar).utf16)
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        guard CTFontGetGlyphsForCharacters(font, &units, &glyphs, units.count), glyphs.allSatisfy({ $0 != 0 }) else { return false }
        if CharacterSet.whitespacesAndNewlines.contains(scalar) { return true }
        var bounds = [CGRect](repeating: .zero, count: glyphs.count)
        CTFontGetBoundingRectsForGlyphs(font, .horizontal, &glyphs, &bounds, glyphs.count)
        return bounds.allSatisfy { !$0.isEmpty }
    }

    /// Text in the document's font, each letter it can't draw in `extra` (see `DocumentFonts`; always those in `first`)
    /// or in `fallback`.
    static func styled(_ text: String, font: NSFont, extra: NSFont? = nil, first always: Set<Unicode.Scalar> = [], fallback: NSFont, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let ct = font as CTFont, more = extra.map { $0 as CTFont }
        let result = NSMutableAttributedString(string: prepared(text, for: ct, or: more), attributes: attributes)
        let string = result.string as NSString
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: .byComposedCharacterSequences) { piece, range, _, _ in
            guard let piece, let first = piece.unicodeScalars.first,
                  always.contains(first) || !(usable(ct, first) || CharacterSet.whitespacesAndNewlines.contains(first) || first.properties.generalCategory == .nonspacingMark) else { return }
            if let more, let extra, piece.unicodeScalars.allSatisfy({ usable(more, $0) }) { return result.addAttribute(.font, value: extra, range: range) }
            result.addAttribute(.font, value: fallback, range: range)
        }
        return result
    }

    /// A letter the font lacks but whose plain letter it has («è» from «e»): written as the plain letter and its
    /// accent, so that only the accent comes from another font.
    static func prepared(_ text: String, for font: CTFont, or more: CTFont? = nil) -> String {
        var out = ""
        for character in text {
            if let more, character.unicodeScalars.allSatisfy({ usable(more, $0) }) {
                out.append(character)
                continue
            }
            if character.unicodeScalars.allSatisfy({ usable(font, $0) || CharacterSet.whitespacesAndNewlines.contains($0) }) {
                out.append(character)
                continue
            }
            let parts = String(character).decomposedStringWithCanonicalMapping
            if let first = parts.unicodeScalars.first, parts.unicodeScalars.count > 1, usable(font, first) { out += parts } else { out.append(character) }
        }
        return out
    }
}
