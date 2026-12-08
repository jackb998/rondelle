import AppKit
import CoreGraphics

/// «Traduci PDF»: one font for each of the document's font families, the same on every page (C2). The PDF's own font
/// stays if it has every letter the whole translation needs, or if the letters it lacks can be made from the family's
/// (another subset, an accent of another letter, another style's letter: see `LetterBuilder`). Otherwise the whole
/// family, with its bold and its italic, is set in one installed font: the same one if this Mac has it, or the one
/// most like it. Never two fonts in a word, or in two blocks the page has in one font.
enum DocumentFonts {
    /// Switched off with `RONDELLE_C2_OFF` (test builds only); without the rules of F1 there is nothing to decide.
    #if DEBUG
    static let off = EmbeddedFonts.off || ProcessInfo.processInfo.environment["RONDELLE_C2_OFF"] != nil
    #else
    static let off = false
    #endif

    /// An installed font in place of one of the PDF's, at the size that keeps its small letters as tall.
    struct Substitute {
        var family: String
        var face: String
        var scale: CGFloat
        /// How much thicker or thinner its strokes are (traced).
        var off = 0.0
        /// How much its letters are thickened, in hundredths of their size: a family without the face's weight takes a
        /// lighter one, outlined (C2f).
        var thicken: CGFloat = 0
    }

    /// The most a lighter weight is thickened: beyond, letters fill in.
    private static let thickest: CGFloat = 1.45

    /// The letters a font of the PDF's lacks, made from its family's; those in `first` it has, but only as the name of
    /// two others (see `CFFFont.composites`).
    struct Extra {
        var font: CGFont
        var first: Set<Unicode.Scalar>
    }

    /// The end of the name of a font made of the letters another one lacks.
    static let extraSuffix = "-Extra"

    // MARK: Names

    private static let weights: [(String, String)] = [
        ("ultralight", "thin"), ("extralight", "thin"), ("hairline", "thin"), ("thin", "thin"), ("light", "light"),
        ("regular", "regular"), ("roman", "regular"), ("normal", "regular"), ("book", "regular"), ("news", "regular"), ("text", "regular"),
        ("medium", "medium"), ("semibold", "semibold"), ("demibold", "semibold"), ("demi", "semibold"), ("extrabold", "heavy"),
        ("ultrabold", "heavy"), ("bold", "bold"), ("heavy", "heavy"), ("black", "black"), ("ultra", "ultra"), ("fat", "ultra")]
    private static let slants = ["italic", "oblique", "slanted", "inclined", "ital", "obl", "it"]
    private static let widths: [(String, String)] = [
        ("condensed", "Condensed"), ("compressed", "Condensed"), ("narrow", "Condensed"), ("narr", "Condensed"), ("cond", "Condensed"), ("cn", "Condensed"),
        ("extended", "Extended"), ("expanded", "Extended"), ("wide", "Extended")]
    private static let makers = ["LTStd", "LTPro", "PSMT", "LT", "MT", "PS", "Std", "Pro"]
    private static let words: [(word: String, kind: Int, value: String)] =
        (weights.map { ($0.0, 0, $0.1) } + slants.map { ($0, 1, "") } + widths.map { ($0.0, 2, $0.1) } + makers.map { ($0.lowercased(), 3, "") })
        .sorted { $0.0.count > $1.0.count }

    /// A PDF font's name taken apart: «FrutigerLTStd-BoldItalic» is family «Frutiger», bold, slanted. A condensed style
    /// is a family of its own; foundries' marks don't count.
    static func parts(_ name: String) -> (family: String, weight: String, slanted: Bool) {
        var n = String(EmbeddedFonts.cleanName(name).replacingOccurrences(of: " ", with: "").prefix(80))
        for end in [extraSuffix, "-Identity-H", "-Identity-V"] where n.hasSuffix(end) { n = String(n.dropLast(end.count)) }
        let cut = n.firstIndex { $0 == "-" || $0 == "," }
        var head = cut.map { String(n[..<$0]) } ?? n
        var tail = cut.map { String(n[n.index(after: $0)...]) } ?? ""
        var weight = "", width = "", slanted = false, rest = ""
        func take(_ w: (word: String, kind: Int, value: String)) {
            switch w.kind {
            case 0: if weight.isEmpty || weight == "regular" { weight = w.value }
            case 1: slanted = true
            case 2: width = w.value
            default: break
            }
        }
        // «FrutigerLightCn»: no dash; a maker's mark only as the maker writes it («PS», not a word's end).
        var again = true
        while again {
            again = false
            for m in makers where head.hasSuffix(m) && head.count > m.count + 2 { head = String(head.dropLast(m.count)); again = true; break }
            if again { continue }
            for w in words where w.kind != 3 && w.word.count > 2 && !["roman", "book", "text", "news", "normal", "wide"].contains(w.word) {
                // (Capital letter first: «Highlight» is not a light font.)
                guard head.count > w.word.count + 2, head.lowercased().hasSuffix(w.word) else { continue }
                let end = head.suffix(w.word.count)
                guard end.first?.isUppercase == true else { continue }
                take(w)
                head = String(head.dropLast(w.word.count))
                again = true
                break
            }
            if !again, head.hasSuffix("Cn"), head.count > 4 { width = "Condensed"; head = String(head.dropLast(2)); again = true }
        }
        // «LMRoman10», «LMRoman12»: one family, drawn for each size.
        if head.hasPrefix("LM"), head.count > 4, !PDFLayoutTranslate.off(.keyed) {
            let end = head.reversed().prefix { $0.isNumber }.count
            if (1...2).contains(end) { head = String(head.dropLast(end)) }
        }
        while !tail.isEmpty {
            if let w = words.first(where: { tail.lowercased().hasPrefix($0.word) }) {
                take(w)
                tail = String(tail.dropFirst(w.word.count))
            } else {
                if tail.first?.isLetter == true || tail.first?.isNumber == true { rest.append(tail.removeFirst()) } else { tail.removeFirst() }
            }
        }
        return (head + width + rest, weight.isEmpty ? "regular" : weight, slanted)
    }

    // MARK: The rule

    /// Characters that must all be there for a font to stay: letters, figures and the usual marks. Signs, bullets,
    /// mathematics and letters of a script the family has a few of (a formula's) don't count.
    private static let marks = Set(".,;:!?'\"’‘“”«»()-–—/%&".unicodeScalars)
    private static func script(_ c: Unicode.Scalar) -> Int { c.value < 0x250 || (0x1E00...0x1EFF).contains(c.value) ? 0 : Int(c.value >> 8) }

    private static func counted(_ need: [Unicode.Scalar: Int]) -> Set<Unicode.Scalar> {
        var scripts: [Int: Int] = [:]
        for (c, n) in need where c.properties.isAlphabetic { scripts[script(c), default: 0] += n }
        let all = scripts.values.reduce(0, +)
        return Set(need.keys.filter { c in
            marks.contains(c) || c.properties.numericType == .decimal && c.value < 0x80 ||
                (c.properties.isAlphabetic && !(0xE000...0xF8FF).contains(c.value) && (scripts[script(c)] ?? 0) * 20 >= all)
        })
    }

    /// A letter, a figure or a usual mark, of any script (the check's measure).
    static func counts(_ c: Unicode.Scalar) -> Bool {
        marks.contains(c) || c.properties.numericType == .decimal && c.value < 0x80 || c.properties.isAlphabetic && script(c) == 0 || (0x400...0x52F).contains(c.value)
    }

    /// Families looked for among the installed ones: more than any document has.
    private static let mostReplaced = 40

    private static func asIs(_ name: String) -> Bool {
        let lower = name.lowercased()
        return ["symbol", "dingbat", "wingding", "webding"].contains { lower.contains($0) }
    }

    /// The characters of a block's translation in the block's own font (a link's text may have its own).
    private static func own(_ text: String, _ places: [PDFLinks.Place]) -> [Character] {
        var list = Array(text)
        for p in places.filter({ ($0.fixed || $0.part) && $0.style != nil }).sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) where p.range.upperBound <= list.count {
            list.removeSubrange(p.range)
        }
        return list
    }

    static func apply(_ pages: inout [PDFLayoutTranslate.PageText], translations: inout [String], places: inout [[PDFLinks.Place]]) {
        guard !off else { return }
        // Faces by name, and by name and number where one name stands for several designs.
        var faces: [String: LetterBuilder.Face] = [:]
        var numbers: [String: Int] = [:]
        var owner: [ObjectIdentifier: String] = [:]
        for page in pages {
            for (full, program) in page.fonts.sorted(by: { $0.key < $1.key }) where owner[ObjectIdentifier(program)] == nil {
                let name = EmbeddedFonts.cleanName(full)
                let count = numbers[name] ?? 0
                var number = 1
                while number <= count, let face = faces[number > 1 ? "\(name)#\(number)" : name], !face.matches(program) { number += 1 }
                if number > 8 { continue }
                let face = number > count ? LetterBuilder.Face(name: name, number: number) : faces[number > 1 ? "\(name)#\(number)" : name]!
                numbers[name] = max(count, number)
                faces[face.id] = face
                owner[ObjectIdentifier(program)] = face.id
                face.add(program)
            }
        }
        guard !faces.isEmpty else { return }
        // Where each font is written: a block (place -1) or a link's text in it. A part of a text in a style of its own is
        // apart: it takes what the family has, and decides nothing.
        struct Use { var page: Int, block: Int, flat: Int, place: Int, name: String }
        var uses: [Use] = [], styled: [Use] = []
        var flat = 0
        for (p, page) in pages.enumerated() {
            for (b, block) in page.blocks.enumerated() {
                defer { flat += 1 }
                guard !page.picture, !block.keep || block.redraw else { continue }
                let name = block.embedded.flatMap { owner[ObjectIdentifier($0)] } ?? EmbeddedFonts.cleanName(block.pdfFont)
                if let face = faces[name], block.embedded != nil || block.fontUnused, !asIs(name), !face.programs.isEmpty {
                    uses.append(Use(page: p, block: b, flat: flat, place: -1, name: name))
                }
                for (k, place) in places[flat].enumerated() where place.fixed || place.part {
                    guard let style = place.style else { continue }
                    let name = style.embedded.flatMap { owner[ObjectIdentifier($0)] } ?? EmbeddedFonts.cleanName(style.pdfFont)
                    if faces[name] != nil, style.embedded != nil, !asIs(name) {
                        if place.part { styled.append(Use(page: p, block: b, flat: flat, place: k, name: name)) } else { uses.append(Use(page: p, block: b, flat: flat, place: k, name: name)) }
                    }
                }
            }
        }
        /// Drawn as text: not left as the page has it.
        func written(_ u: Use) -> Bool {
            let block = pages[u.page].blocks[u.block]
            return block.redraw || translations[u.flat].trimmingCharacters(in: .whitespacesAndNewlines) != block.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Blocks in a font the PDF carries but that can't be read, by its family.
        var strays: [String: [(page: Int, block: Int, name: String)]] = [:]
        var known: [String: String] = [:]
        for (p, page) in pages.enumerated() where !page.picture {
            for (b, block) in page.blocks.enumerated() where block.fontUnused && block.embedded == nil && !block.keep {
                let name = EmbeddedFonts.cleanName(block.pdfFont)
                guard faces[name] == nil else { continue }
                let family = known[name] ?? parts(name).family
                known[name] = family
                strays[family, default: []].append((p, b, name))
            }
        }
        // Figures left as the page has them (a telephone number), in a font of the document: written again with the
        // family's. (Not a label, a table's or a small drawing's figures, nor a font whose name stands for several designs.)
        var held: [String: [(page: Int, block: Int, name: String)]] = [:]
        if !PDFLayoutTranslate.off(.figures) {
            for (p, page) in pages.enumerated() where !page.picture {
                for (b, block) in page.blocks.enumerated() where block.keep && !block.redraw && !block.turned && !block.unseen && !block.tall {
                    guard block.lines == 1, block.size >= 8, block.text.contains(where: \.isNumber), !block.text.contains(where: \.isLetter),
                          let name = block.embedded.flatMap({ owner[ObjectIdentifier($0)] }), let face = faces[name], !asIs(name), numbers[face.name] == 1 else { continue }
                    held[face.family, default: []].append((p, b, name))
                }
            }
        }
        /// The letters of a text a font of the PDF's lacks, or has only as the name of two others.
        func missing(_ text: String, in program: CGFont, of face: LetterBuilder.Face) -> [Unicode.Scalar] {
            let font = CTFontCreateWithGraphicsFont(program, 12, nil, nil), composites = face.composites(of: program)
            return Set(text.unicodeScalars).sorted().filter { c in
                c.value > 0x20 && c != "\u{FFFC}" && !CharacterSet.whitespacesAndNewlines.contains(c) && !CharacterSet.controlCharacters.contains(c)
                    && (!EmbeddedFonts.usable(font, c) || c.value > 0x7F && composites.contains(c))
            }
        }
        /// The family's font stays: the parts in a style of their own take the letters made for it, or lose the style; the
        /// blocks the translation leaves as they were can be written again if their font has their letters. (`quoted`: the
        /// texts as they will be written, with the font's quotation marks.)
        func left(_ all: [Use], _ pieces: [Use], _ extra: [String: Extra], _ quoted: [Int: String] = [:]) {
            /// (`signs`: a sign it lacks («°») may come from another font, as in the rest of the text.)
            func has(_ text: String, _ program: CGFont?, _ name: String, signs: Bool = false) -> (good: Bool, extra: Extra?) {
                guard let program else { return (false, nil) }
                let lacks = missing(text, in: program, of: faces[name]!).filter { !signs || counts($0) }
                guard !lacks.isEmpty else { return (true, nil) }
                guard let more = extra[name], case let font = CTFontCreateWithGraphicsFont(more.font, 12, nil, nil),
                      lacks.allSatisfy({ EmbeddedFonts.usable(font, $0) && (more.first.contains($0) || !EmbeddedFonts.usable(CTFontCreateWithGraphicsFont(program, 12, nil, nil), $0)) }) else { return (false, nil) }
                return (true, more)
            }
            for u in all where u.place < 0 && !written(u) {
                let block = pages[u.page].blocks[u.block]
                let (good, more) = has(String(own(translations[u.flat], places[u.flat])), block.embedded, u.name)
                pages[u.page].blocks[u.block].asPage = good
                if good { pages[u.page].blocks[u.block].extra = more }
            }
            for u in pieces {
                let list = Array(quoted[u.flat] ?? translations[u.flat]), range = places[u.flat][u.place].range
                let (good, more) = has(range.upperBound <= list.count ? String(list[range]) : "", places[u.flat][u.place].style?.embedded, u.name, signs: !pages[u.page].blocks[u.block].asPage)
                if good { places[u.flat][u.place].style?.extra = more } else { places[u.flat][u.place].style = nil }
            }
        }
        var replaced = 0
        let families = Dictionary(grouping: uses, by: { faces[$0.name]!.family })
        for u in uses where u.place < 0 { pages[u.page].blocks[u.block].pdfFamily = faces[u.name]!.family }
        for (family, all) in families.sorted(by: { $0.key < $1.key }) {
            let drawn = all.filter(written)
            let kin = faces.values.filter { $0.family == family }.sorted { $0.name < $1.name }
            let pieces = styled.filter { faces[$0.name]!.family == family }
            guard !drawn.isEmpty else { left(all, pieces, [:]); continue }
            // Quotation marks as the document's font has them.
            var curly: [String: [Character: (Character, Character)]] = [:]
            for name in Set(drawn.map(\.name)) { curly[name] = quotes(faces[name]!, kin: kin) }
            let straight = kin.contains { $0.letter("'") != nil }
            var texts: [Int: String] = [:]
            for u in drawn where u.place < 0 {
                let set = curly[u.name] ?? [:]
                texts[u.flat] = set.isEmpty ? translations[u.flat] : quoted(translations[u.flat], set, outside: places[u.flat].filter(\.fixed).map(\.range), straight: straight)
            }
            var need: [String: [Unicode.Scalar: Int]] = [:]
            var lacking: [String: Set<Unicode.Scalar>] = [:]
            var composed: [String: Set<Unicode.Scalar>] = [:]
            for u in drawn {
                let block = pages[u.page].blocks[u.block]
                let characters: [Character]
                if u.place < 0 {
                    characters = own(texts[u.flat]!, places[u.flat]) + Array(block.leader.map { $0.dot + ($0.number ?? "") } ?? "")
                } else {
                    let list = Array(translations[u.flat]), range = places[u.flat][u.place].range
                    characters = range.upperBound <= list.count ? Array(list[range]) : []
                }
                let program = (u.place < 0 ? block.embedded : places[u.flat][u.place].style?.embedded).map { CTFontCreateWithGraphicsFont($0, 12, nil, nil) }
                var here = Set<Unicode.Scalar>()
                for character in characters where !character.isWhitespace {
                    for c in character.unicodeScalars where c.value > 0x20 && c != "\u{FFFC}" && !CharacterSet.whitespacesAndNewlines.contains(c) && !CharacterSet.controlCharacters.contains(c) {
                        need[u.name, default: [:]][c, default: 0] += 1
                        here.insert(c)
                    }
                }
                guard let program else { continue }
                lacking[u.name, default: []].formUnion(here.filter { !EmbeddedFonts.usable(program, $0) })
                let paired = u.place < 0 ? block.embedded : places[u.flat][u.place].style?.embedded
                composed[u.name, default: []].formUnion(here.filter { $0.value > 0x7F && paired.map { faces[u.name]!.composites(of: $0) }?.contains($0) == true })
            }
            let counts = counted(need.values.reduce(into: [:]) { $0.merge($1) { $0 + $1 } })
            // The font a block is given when its own page's has too few of its letters: the one with most of them.
            var best: [String: CGFont] = [:]
            for (name, letters) in need {
                best[name] = faces[name]!.best(for: Set(letters.keys))
                if let program = best[name], drawn.contains(where: { $0.name == name && $0.place < 0 && pages[$0.page].blocks[$0.block].embedded == nil }) {
                    let font = CTFontCreateWithGraphicsFont(program, 12, nil, nil)
                    lacking[name, default: []].formUnion(letters.keys.filter { !EmbeddedFonts.usable(font, $0) })
                    composed[name, default: []].formUnion(faces[name]!.composites(of: program).intersection(letters.keys))
                }
            }
            var made: [String: [(Unicode.Scalar, LetterBuilder.Letter)]] = [:]
            var refused: [String] = []
            var bare: [(name: String, letter: Unicode.Scalar)] = [], missed: [(name: String, letter: Unicode.Scalar)] = []
            for name in Set(lacking.keys).union(composed.keys).sorted() {
                for c in (lacking[name] ?? []).union(composed[name] ?? []).sorted() {
                    if let (letter, from) = build(c, for: faces[name]!, kin: kin) {
                        made[name, default: []].append((c, letter))
                        trace("c2-lettera\t\(name)\t\(c)×\(need[name]?[c] ?? 0)\t\(from)")
                    } else if counts.contains(c) {
                        refused.append("\(name) \(c)×\(need[name]?[c] ?? 0)")
                        missed.append((name, c))
                        if LetterBuilder.accented(c) != nil { bare.append((name, c)) }
                    } else { trace("c2-simbolo\t\(name)\t\(c)×\(need[name]?[c] ?? 0)") }
                }
            }
            let amounts = need.mapValues { $0.values.reduce(0, +) }
            let usedFaces = Set(all.map(\.name)).sorted().map { faces[$0]! }
            // Up to three letters no style of the family has in its slant: the other slant's, slanted as this one and as
            // thick (C2g), rather than another font for all of the family. (Not when this Mac has the family itself.)
            if !refused.isEmpty, !PDFLayoutTranslate.off(.slanted), missed.count == refused.count, Set(missed.map(\.letter)).count <= 3,
               installed(for: usedFaces, amounts: amounts)?.same != true {
                var lent: [String: [(Unicode.Scalar, LetterBuilder.Letter)]] = [:]
                for (name, c) in missed {
                    guard let (letter, from) = build(c, for: faces[name]!, kin: kin, across: true) else { break }
                    lent[name, default: []].append((c, letter))
                    trace("c2-lettera\t\(name)\t\(c)×\(need[name]?[c] ?? 0)\t\(from) (inclinata)")
                }
                if lent.values.reduce(0, { $0 + $1.count }) == missed.count {
                    made.merge(lent) { $0 + $1 }
                    refused = []
                }
            }
            // The letters a part in another style needs, if they can be made; the family's font doesn't change for them.
            if refused.isEmpty {
                for u in pieces where written(Use(page: u.page, block: u.block, flat: u.flat, place: -1, name: u.name)) {
                    let list = Array(texts[u.flat] ?? translations[u.flat]), range = places[u.flat][u.place].range
                    guard range.upperBound <= list.count, let program = places[u.flat][u.place].style?.embedded else { continue }
                    for c in missing(String(list[range]), in: program, of: faces[u.name]!) where made[u.name]?.contains(where: { $0.0 == c }) != true {
                        guard let (letter, from) = build(c, for: faces[u.name]!, kin: kin) else { continue }
                        made[u.name, default: []].append((c, letter))
                        if EmbeddedFonts.usable(CTFontCreateWithGraphicsFont(program, 12, nil, nil), c) { composed[u.name, default: []].insert(c) }
                        trace("c2-lettera\t\(u.name)\t\(c)\t\(from) (parte)")
                    }
                }
            }
            // Only accents, which no letter of the family has: on its own letters, from the installed font most like it.
            if !refused.isEmpty, !PDFLayoutTranslate.off(.accents), bare.count == refused.count, let pick = installed(for: usedFaces, amounts: amounts), !pick.same {
                var lent: [String: [(Unicode.Scalar, LetterBuilder.Letter)]] = [:]
                for (name, c) in bare {
                    guard let face = pick.faces[name]?.face, let letter = borrowed(c, for: faces[name]!, kin: kin, from: face) else { break }
                    lent[name, default: []].append((c, letter))
                }
                if lent.values.reduce(0, { $0 + $1.count }) == bare.count {
                    made.merge(lent) { $0 + $1 }
                    trace("c2-accenti\t\(family)\tda \(pick.family)\tblocchi \(drawn.count)\tlettere \(refused.joined(separator: ", "))")
                    refused = []
                }
            }
            if refused.isEmpty {
                var extra: [String: Extra] = [:]
                for (name, letters) in made {
                    let metrics = (best[name] ?? faces[name]!.best(for: [])).map { CTFontCreateWithGraphicsFont($0, 1000, nil, nil) }
                    extra[name] = LetterBuilder.font(faces[name]!.name + extraSuffix, letters, ascent: min(3_000, metrics.map(CTFontGetAscent) ?? 800), descent: -min(3_000, metrics.map(CTFontGetDescent) ?? 200))
                        .map { Extra(font: $0, first: composed[name] ?? []) }
                    if extra[name] == nil { refused.append("\(name): font non scritto") }
                }
                if refused.isEmpty {
                    left(all, pieces, extra, PDFLayoutTranslate.off(.slanted) ? [:] : texts)
                    trace("c2-famiglia\t\(family)\tresta\tblocchi \(drawn.count)\tlettere fatte \(made.values.reduce(0) { $0 + $1.count })")
                    for u in drawn {
                        if u.place >= 0 { places[u.flat][u.place].style?.extra = extra[u.name]; continue }
                        translations[u.flat] = texts[u.flat]!
                        pages[u.page].blocks[u.block].extra = extra[u.name]
                        if pages[u.page].blocks[u.block].embedded == nil, let program = best[u.name] {
                            pages[u.page].blocks[u.block].embedded = program
                            pages[u.page].blocks[u.block].fontUnused = false
                            let face = faces[u.name]!
                            pages[u.page].blocks[u.block].bold = ["semibold", "bold", "heavy", "black", "ultra"].contains(face.weight)
                            pages[u.page].blocks[u.block].italic = face.slanted
                        }
                    }
                    continue
                }
            }
            // One installed font for the whole family, the blocks the translation leaves as they were too.
            replaced += 1
            guard replaced <= mostReplaced, let pick = installed(for: usedFaces, amounts: amounts) else {
                trace("c2-famiglia\t\(family)\tnessun sostituto\tblocchi \(drawn.count)\tmancano \(refused.joined(separator: ", "))")
                left([], pieces, [:])
                continue
            }
            trace("c2-famiglia\t\(family)\t\(pick.same ? "installato" : "sostituto") \(pick.family) \(String(format: "%.3f", pick.likeness))\tblocchi \(drawn.count)\tmancano \(refused.joined(separator: ", "))")
            for (name, s) in pick.faces.sorted(by: { $0.key < $1.key }) { trace("c2-stile\t\(name)\t\(s.face)\t\(String(format: "%.3f spessore %.2f", s.scale, s.off))\(s.thicken > 0 ? String(format: " tratto %.1f", s.thicken) : "")") }
            for u in strays[family] ?? [] {
                let (_, weight, slanted) = parts(u.name)
                let near = usedFaces.first { $0.weight == weight && $0.slanted == slanted } ?? usedFaces[0]
                pages[u.page].blocks[u.block].substitute = pick.faces[near.id]
            }
            // (Drawn as text only where it takes the room it had; otherwise as the page has it.)
            if !pick.same {
                for u in held[family] ?? [] {
                    let face = faces[u.name]!
                    let near = pick.faces[u.name].map { _ in face } ?? usedFaces.first { $0.weight == face.weight && $0.slanted == face.slanted } ?? usedFaces[0]
                    guard let substitute = pick.faces[near.id] else { continue }
                    pages[u.page].blocks[u.block].redraw = true
                    pages[u.page].blocks[u.block].embedded = nil
                    pages[u.page].blocks[u.block].substitute = substitute
                }
                if let n = held[family]?.count, n > 0 { trace("c2-cifre\t\(family)\tblocchi \(n)") }
            }
            for u in pieces {
                // Its own style's, or the family's made bold or slanted as it is.
                var face = pick.faces[u.name]
                if face == nil, let style = places[u.flat][u.place].style, let near = pick.faces.sorted(by: { $0.key < $1.key }).first?.value, let font = NSFont(name: near.face, size: 12) {
                    let manager = NSFontManager.shared
                    var other = manager.convert(font, toHaveTrait: style.bold ? .boldFontMask : .unboldFontMask)
                    other = manager.convert(other, toHaveTrait: style.italic ? .italicFontMask : .unitalicFontMask)
                    face = Substitute(family: near.family, face: other.fontName, scale: near.scale)
                }
                places[u.flat][u.place].style?.embedded = nil
                places[u.flat][u.place].style?.substitute = face
            }
            for u in all {
                guard let substitute = pick.faces[u.name] else { continue }
                if u.place >= 0 {
                    places[u.flat][u.place].style?.embedded = nil
                    places[u.flat][u.place].style?.substitute = substitute
                } else {
                    // What the translation leaves as it was is written too, rather than left in the other font.
                    // (The same font installed looks like the page's: no need.)
                    if !pick.same, !written(u) { pages[u.page].blocks[u.block].redraw = true }
                    pages[u.page].blocks[u.block].embedded = nil
                    pages[u.page].blocks[u.block].substitute = substitute
                }
            }
        }
    }

    private static func trace(_ line: @autoclosure () -> String) {
        #if DEBUG
        if ProcessInfo.processInfo.environment["RONDELLE_LAYOUT_TRACE"] != nil { fputs(line() + "\n", stderr) }
        #endif
    }

    // MARK: Letters

    /// A letter a face lacks, from the family: another of its programs, the same style under another name, its base
    /// letter with an accent of the face's, the nearest style's letter, an accent of another style's.
    /// (`across`: a small letter of the other slant too, but for those whose slanted shape is another, «a», «g».)
    private static func build(_ c: Unicode.Scalar, for face: LetterBuilder.Face, kin: [LetterBuilder.Face], across: Bool = false) -> (LetterBuilder.Letter, String)? {
        if let letter = face.letter(c) { return (letter, "altro sottoinsieme") }
        let mates = kin.filter { $0 !== face && $0.weight == face.weight && $0.slanted == face.slanted }
        for mate in mates { if let l = mate.letter(c), let x = face.x, let y = mate.x, x > 0, y > 0, (0.4...2.5).contains(x / y) {
            var t = CGAffineTransform(scaleX: x / y, y: x / y)
            if let p = l.path.copy(using: &t) { return (.init(path: p, advance: l.advance * x / y), "stesso stile \(mate.name)") }
        } }
        let order = ["thin", "light", "regular", "medium", "semibold", "bold", "heavy", "black", "ultra"]
        func far(_ f: LetterBuilder.Face) -> Int {
            abs((order.firstIndex(of: f.weight) ?? 2) - (order.firstIndex(of: face.weight) ?? 2)) * 2 + (f.slanted == face.slanted ? 0 : 1)
        }
        let others = kin.filter { f in f !== face && !mates.contains { $0 === f } }.sorted { (far($0), $0.name) < (far($1), $1.name) }
        /// Another style's letter as this one draws it. A slanted style's small letters may have other shapes.
        func carried(_ c: Unicode.Scalar) -> (LetterBuilder.Letter, String)? {
            for other in others {
                if other.slanted != face.slanted, c.properties.isLowercase, !across && (other.feet || face.feet) || "aefgk".unicodeScalars.contains(c) { continue }
                if let l = other.letter(c), let made = LetterBuilder.carried(l, from: other, to: face) { return (made, "da \(other.name)") }
            }
            return nil
        }
        if let (base, mark) = LetterBuilder.accented(c) {
            let plain = face.letter(base).map { ($0, "") } ?? mates.lazy.compactMap { $0.letter(base) }.first.map { ($0, "") } ?? carried(base).map { ($0.0, " con base \($0.1)") }
            if let (letter, from) = plain {
                for f in [face] + mates {
                    for turned in [false, true] {
                        if let a = LetterBuilder.accent(mark, of: f, turned: turned), let l = LetterBuilder.composed(letter, of: base, accent: a, face: face) {
                            return (l, "accento\(turned ? " specchiato" : "")\(f === face ? "" : " di \(f.name)")\(from)")
                        }
                    }
                }
            }
            if let whole = carried(c) { return whole }
            if let (letter, from) = plain {
                for f in others {
                    for turned in [false, true] {
                        guard let a = LetterBuilder.accent(mark, of: f, turned: turned),
                              let moved = LetterBuilder.carried(.init(path: a.path, advance: 0), from: f, to: face), let x = face.x, let y = f.x,
                              let l = LetterBuilder.composed(letter, of: base, accent: (moved.path, a.dx * x / y, a.dy * x / y), face: face) else { continue }
                        return (l, "accento\(turned ? " specchiato" : "") da \(f.name)\(from)")
                    }
                }
            }
            return nil
        }
        if let whole = carried(c) { return whole }
        for (a, b) in [("‘", "’"), ("’", "‘"), ("“", "”"), ("”", "“")] as [(Unicode.Scalar, Unicode.Scalar)] where a == c {
            if let l = face.letter(b) ?? mates.lazy.compactMap({ $0.letter(b) }).first ?? carried(b)?.0, let turned = LetterBuilder.halfTurn(l) { return (turned, "virgoletta girata") }
        }
        return nil
    }

    /// A letter of the family's with an installed font's accent, as high as this one's small letters ask.
    private static func borrowed(_ c: Unicode.Scalar, for face: LetterBuilder.Face, kin: [LetterBuilder.Face], from name: String) -> LetterBuilder.Letter? {
        guard let (base, mark) = LetterBuilder.accented(c), let plain = face.letter(base) ?? build(base, for: face, kin: kin)?.0,
              let font = NSFont(name: name, size: 1000) else { return nil }
        let other = LetterBuilder.Face(name: name)
        other.add(CTFontCopyGraphicsFont(font as CTFont, nil))
        guard let a = LetterBuilder.accent(mark, of: other), let x = face.x, let y = other.x, x > 0, y > 0, (0.4...2.5).contains(x / y) else { return nil }
        var t = CGAffineTransform(scaleX: x / y, y: x / y)
        guard let path = a.path.copy(using: &t) else { return nil }
        return LetterBuilder.composed(plain, of: base, accent: (path, a.dx * x / y, a.dy * x / y), face: face)
    }

    // MARK: Quotation marks

    /// The translator writes «'» and «"»: as the font's curly marks where it only has those.
    private static func quotes(_ face: LetterBuilder.Face, kin: [LetterBuilder.Face]) -> [Character: (Character, Character)] {
        var result: [Character: (Character, Character)] = [:]
        func pick(_ straight: Unicode.Scalar, _ pairs: [(Unicode.Scalar, Unicode.Scalar)]) -> (Character, Character)? {
            let mates = kin.filter { $0.weight == face.weight && $0.slanted == face.slanted }
            for group in [[face], mates, kin] {
                if group.contains(where: { $0.letter(straight) != nil }) { return nil }
                for (a, b) in pairs where group.contains(where: { $0.letter(a) != nil || $0.letter(b) != nil }) { return (Character(a), Character(b)) }
            }
            return nil
        }
        result["'"] = pick("'", [("‘", "’")])
        result["\""] = pick("\"", [("“", "”"), ("«", "»")])
        return result
    }

    private static func quoted(_ text: String, _ set: [Character: (Character, Character)], outside: [Range<Int>], straight: Bool) -> String {
        var list = Array(text)
        var open = false
        for k in list.indices {
            guard let (first, last) = set[list[k]], !outside.contains(where: { $0.contains(k) }) else { continue }
            let before = k > 0 ? list[k - 1] : " ", after = k + 1 < list.count ? list[k + 1] : " "
            let starts = before.isWhitespace || "([{«“‘—–/".contains(before)
            if list[k] == "'" {
                // A number's («8'30», «1'000») stays as written.
                if before.isNumber, after.isNumber, straight { continue }
                // «'90», «po'»: an apostrophe, unless it opens a word and another one closes.
                let closes = starts && after.isLetter && list[(k + 1)...].contains("'")
                list[k] = closes ? first : last
            } else {
                list[k] = starts && !after.isWhitespace || !open && !after.isWhitespace && before.isWhitespace ? first : last
                open = list[k] == first
            }
        }
        return String(list)
    }

    // MARK: An installed font

    /// Families that come with macOS.
    private static let candidates = EmbeddedFonts.candidates + ["PT Sans", "PT Serif", "Tahoma", "Lucida Grande", "Avenir Next Condensed", "Arial Narrow"]
        + (PDFLayoutTranslate.off(.mono) ? [] : ["Courier New", "Menlo"])
    /// How often letters occur, roughly.
    private static let usual: [(Unicode.Scalar, Double)] = zip("eaionrtlscdupmgvhbfzqAEISCPRMTDL0125".unicodeScalars,
        [12, 11, 10, 9, 7, 6, 6, 6, 5, 4.5, 4, 3, 3, 2.5, 1.6, 2, 1.5, 1, 1, 1, 0.5, 0.6, 0.5, 0.6, 0.6, 0.6, 0.6, 0.5, 0.4, 0.4, 0.4, 0.3, 0.3, 0.3, 0.3, 0.2]).map { ($0, $1) }

    /// One family for the faces: the same one if this Mac has it, or the one whose letters cover the faces' best. Of
    /// each family, for each face, the member whose strokes are as thick.
    private static func installed(for faces: [LetterBuilder.Face], amounts: [String: Int]) -> (family: String, faces: [String: Substitute], same: Bool, likeness: Double)? {
        let key = parts(faces[0].name).family
        var best: (family: String, faces: [String: Substitute], same: Bool, likeness: Double)?
        for family in Set(NSFontManager.shared.availableFontFamilies.filter { !$0.hasPrefix(".") && parts($0).family == key }).sorted() + candidates {
            let same = parts(family).family == key
            let members = (NSFontManager.shared.availableMembers(ofFontFamily: family) ?? []).compactMap { m -> (face: LetterBuilder.Face, slanted: Bool)? in
                guard m.count > 3, let name = m[0] as? String, let bits = m[3] as? NSNumber, let font = NSFont(name: name, size: 1000) else { return nil }
                let traits = NSFontTraitMask(rawValue: bits.uintValue)
                if traits.contains(.condensedFontMask), !key.hasSuffix("Condensed"), !parts(family).family.hasSuffix("Condensed") { return nil }
                let face = LetterBuilder.Face(name: name)
                face.add(CTFontCopyGraphicsFont(font as CTFont, nil))
                return (face, traits.contains(.italicFontMask))
            }
            var sum = 0.0, all = 0.0
            var result: [String: Substitute] = [:]
            for face in faces {
                /// How much thicker its strokes are than the face's, at the same height.
                func thicker(_ m: LetterBuilder.Face) -> Double {
                    guard let k = scale(face, m), let (a, b) = LetterBuilder.stems(face, m) else { return 9 }
                    return abs(log(Double(b * k / a)))
                }
                // (A family without the slanted style the document has would lose it.)
                guard var (member, off) = members.filter({ $0.slanted == face.slanted }).map({ ($0.face, thicker($0.face)) }).min(by: { $0.1 < $1.1 }),
                      var scale = scale(face, member) else { result = [:]; sum = 0; all = 0; break }
                // Strokes much thicker or thinner than the face's: a lighter weight thickened, if that comes nearer.
                var thicken: CGFloat = 0
                if !PDFLayoutTranslate.off(.weights), off > 0.12 {
                    let lighter = members.filter { $0.slanted == face.slanted }.compactMap { m -> (face: LetterBuilder.Face, scale: CGFloat, thicken: CGFloat, left: Double)? in
                        guard let k = DocumentFonts.scale(face, m.face), let (a, b) = LetterBuilder.stems(face, m.face), b * k < a else { return nil }
                        let ratio = min(a / (b * k), thickest)
                        return (m.face, k, (ratio - 1) * b / 10, abs(log(Double(a / (b * k * ratio)))))
                    }
                    if let best = lighter.min(by: { $0.left < $1.left }), best.left < off - 0.05 {
                        (member, scale, thicken) = (best.face, best.scale, best.thicken)
                        off = best.left
                    }
                }
                result[face.id] = Substitute(family: family, face: member.name, scale: scale, off: off, thicken: thicken)
                // (A style with too few letters to compare, capitals only, goes with the others.)
                guard let (like, width) = likeness(face, member) else { continue }
                let n = Double(amounts[face.id] ?? 1)
                sum += (like - 1.5 * abs(log(width)) - 0.5 * off) * n
                all += n
            }
            guard all > 0 else { continue }
            let score = sum / all
            if same, score > 0.6 { return (family, result, true, score) }
            if !same, score > best?.likeness ?? -.infinity { best = (family, result, false, score) }
        }
        return best
    }

    /// The size that gives an installed face's small letters the document's height.
    private static func scale(_ face: LetterBuilder.Face, _ other: LetterBuilder.Face) -> CGFloat? {
        for c in "xvzwuysnoeaHEITLNAOFPRDBUS".unicodeScalars {
            if let a = face.letter(c)?.path.boundingBox.maxY, let b = other.letter(c)?.path.boundingBox.maxY, a > 0, b > 0 { return a / b }
        }
        return nil
    }

    /// How much of the face's letters an installed font's cover, at the same small letters' height (1 = the same), and
    /// its width against theirs.
    private static func likeness(_ face: LetterBuilder.Face, _ other: LetterBuilder.Face) -> (Double, Double)? {
        guard let x = face.x, let y = other.x, x > 0, y > 0 else { return nil }
        let side = 96
        func picture(_ letter: LetterBuilder.Letter, _ scale: CGFloat) -> [UInt8] {
            var pixels = [UInt8](repeating: 0, count: side * side)
            pixels.withUnsafeMutableBytes { raw in
                guard let ctx = CGContext(data: raw.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
                ctx.setFillColor(gray: 1, alpha: 1)
                ctx.translateBy(x: CGFloat(side) / 2 - letter.advance * scale / 2, y: 28)
                ctx.scaleBy(x: scale, y: scale)
                ctx.addPath(letter.path)
                ctx.fillPath()
            }
            return pixels
        }
        var (common, either, ours, theirs, all) = (0.0, 0.0, 0.0, 0.0, 0.0)
        for (c, n) in usual {
            guard let a = face.letter(c), let b = other.letter(c) else { continue }
            let p = picture(a, 40 / x), q = picture(b, 40 / y)
            var (i, u) = (0, 0)
            for k in p.indices { i += Int(min(p[k], q[k])); u += Int(max(p[k], q[k])) }
            common += n * Double(i)
            either += n * Double(u)
            ours += n * Double(a.advance / x)
            theirs += n * Double(b.advance / y)
            all += n
        }
        return all >= 20 && either > 0 && ours > 0 ? (common / either, theirs / ours) : nil
    }
}
