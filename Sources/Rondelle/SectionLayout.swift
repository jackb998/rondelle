import AppKit

/// A section's texts (C2): what follows in one column with nothing drawn in between, from a heading on a rule, a
/// figure or the page's top to the next. Texts alike have one size in it, the largest they all fit at, and the
/// section's room is shared: a text that gets shorter gives its lines to those that get longer, and no hole is left.
enum SectionLayout {
    typealias Block = PDFLayoutTranslate.Block

    #if DEBUG
    static let trace = ProcessInfo.processInfo.environment["RONDELLE_LAYOUT_TRACE"] != nil
    #endif

    static func apply(_ blocks: inout [Block], texts: [String], size: CGSize, background: PageBitmap) {
        // (A page of hundreds of texts is a table or a drawing.)
        guard blocks.count <= 400, let top = blocks.map(\.rect.minY).min() else { return }
        let bottom = size.height - max(18, min(top, 72))
        for section in sections(blocks, background: background) {
            arrange(section, &blocks, texts: texts, bottom: bottom, background: background)
        }
    }

    private static func across(_ a: CGRect, _ b: CGRect) -> CGFloat { min(a.maxX, b.maxX) - max(a.minX, b.minX) }
    private static func place(_ b: Block) -> CGRect { b.rect.offsetBy(dx: 0, dy: b.keep ? b.shift : 0) }

    // MARK: What makes a section

    /// Columns of texts that may move: each the nearest under the one before, with nothing drawn between them.
    static func sections(_ blocks: [Block], background: PageBitmap) -> [[Int]] {
        // A text stays where it is when something is drawn in it, just under it or just before it: a pill, a heading's
        // rule, a drawn bullet.
        let movable = blocks.map { b -> Bool in
            guard b.size >= 4, !b.boxed, b.leader == nil, let first = b.lineRects.first, first.height <= b.size * 2.2, b.rect.width > b.size else { return false }
            #if DEBUG
            if trace {
                for (what, r) in [("dentro", b.rect.insetBy(dx: 0.5, dy: min(1, b.rect.height * 0.1))), ("sotto", CGRect(x: b.rect.minX, y: b.rect.maxY - 0.5, width: b.rect.width, height: b.size * 0.9)),
                                  ("prima", CGRect(x: max(0, b.rect.minX - b.size * 1.4), y: first.minY + 1, width: b.size * 1.4 - 1, height: max(1, first.height - 2)))]
                    where PDFLayoutTranslate.drawing(in: [r], ground: b.rect, on: background) != nil { fputs("fermo\t\(what)\t\(b.text.prefix(40))\n", stderr) }
            }
            #endif
            let around = [b.rect.insetBy(dx: 0.5, dy: min(1, b.rect.height * 0.1)),
                          CGRect(x: b.rect.minX, y: b.rect.maxY - 0.5, width: b.rect.width, height: b.size * 0.9)]
            guard PDFLayoutTranslate.drawing(in: around, ground: b.rect, on: background) == nil else { return false }
            // (A frame's side is no bullet.)
            let before = CGRect(x: max(0, b.rect.minX - b.size * 1.4), y: first.minY + 1, width: b.size * 1.4 - 1, height: max(1, first.height - 2))
            guard let hit = PDFLayoutTranslate.drawing(in: [before], ground: b.rect, on: background) else { return true }
            return hit.rect.width <= 2.5 && hit.rect.height >= before.height * 0.9
        }
        let order = blocks.indices.sorted { blocks[$0].rect.minY < blocks[$1].rect.minY }
        func under(_ b: Int) -> Int? {
            order.first { $0 != b && blocks[$0].rect.minY >= blocks[b].rect.maxY - blocks[b].size * 0.35 && across(blocks[$0].rect, blocks[b].rect) > 0 }
        }
        func over(_ b: Int) -> Int? {
            blocks.indices.filter { $0 != b && blocks[b].rect.minY >= blocks[$0].rect.maxY - blocks[$0].size * 0.35 && across(blocks[$0].rect, blocks[b].rect) > 0 }
                .max { blocks[$0].rect.maxY < blocks[$1].rect.maxY }
        }
        var next: [Int: Int] = [:]
        for b in blocks.indices where movable[b] {
            guard let c = under(b), movable[c], over(c) == b else {
                #if DEBUG
                if trace, let c = under(b) { fputs("slegato\t\(movable[c] ? "altro sopra" : "fermo sotto")\t\(blocks[b].text.prefix(40))\n", stderr) }
                #endif
                continue
            }
            let (a, z) = (blocks[b].rect, blocks[c].rect)
            guard z.minY - a.maxY < max(blocks[b].size, blocks[c].size) * 4, across(a, z) >= min(a.width, z.width) * 0.5 else {
                #if DEBUG
                if trace { fputs("slegato\tlontano \(Int(z.minY - a.maxY)) su \(Int(blocks[b].size))\t\(blocks[b].text.prefix(40))\n", stderr) }
                #endif
                continue
            }
            let gap = CGRect(x: min(a.minX, z.minX), y: a.maxY, width: max(a.maxX, z.maxX) - min(a.minX, z.minX), height: max(1, z.minY - a.maxY))
            guard PDFLayoutTranslate.drawing(in: [gap], ground: a, on: background) == nil,
                  !PDFLayoutTranslate.leavesGround(CGRect(x: z.minX, y: z.minY + 1, width: z.width, height: max(1, z.height - 2)), of: a, on: background),
                  // (A table's rule, however light.)
                  PDFLayoutTranslate.off(.rows) || !PDFLayoutTranslate.ruled(blocks[b].lineRects.last ?? a, blocks[c].lineRects.first ?? z, size: blocks[b].size, on: background) else {
                #if DEBUG
                if trace { fputs("slegato\tdisegno o fondo\t\(blocks[b].text.prefix(40))\n", stderr) }
                #endif
                continue
            }
            next[b] = c
        }
        var all: [[Int]] = []
        let inner = Set(next.values)
        for b in order where !inner.contains(b) && next[b] != nil {
            var list = [b]
            while let c = next[list.last!], !list.contains(c) { list.append(c) }
            all.append(list)
        }
        // A text on one line with another that no section has (a date at the margin, a cell, a page number) stays with
        // it: the section is cut there. Columns whose lines are side by side all the way are a table's.
        let owner = Dictionary(all.enumerated().flatMap { n, list in list.map { ($0, n) } }, uniquingKeysWith: { a, _ in a })
        func mates(_ b: Int) -> [Int] {
            blocks.indices.filter { c in
                // (By their first lines: two columns of paragraphs may well have all their lines on one grid.)
                guard c != b, across(blocks[c].rect, blocks[b].rect) <= 0, let r = blocks[c].lineRects.first, let own = blocks[b].lineRects.first else { return false }
                return abs(own.maxY - r.maxY) < 1.5 && abs(own.minY - r.minY) < 4
            }
        }
        var kept: [[Int]] = []
        for (n, list) in all.enumerated() {
            // (Not a column beside that has rows of its own, a few of them on this one's by chance.)
            let span = list.reduce(CGRect.null) { $0.union(blocks[$1].rect) }
            let side = blocks.indices.filter { across(blocks[$0].rect, span) <= 0 && blocks[$0].rect.maxY > span.minY && blocks[$0].rect.minY < span.maxY }
            let together = Set(list.flatMap(mates))
            func apart(_ c: Int) -> Bool {
                let column = side.filter { across(blocks[$0].rect, blocks[c].rect) > 0 }
                return column.count >= 3 && column.filter(together.contains).count * 10 < column.count * 6
            }
            let rows = list.map { b in mates(b).filter { !apart($0) } }
            let beside = rows.filter { $0.contains { owner[$0] != n } }.count
            let tabled = Dictionary(grouping: rows.flatMap { r in Set(r.compactMap { owner[$0] }.filter { $0 != n }) }, by: { $0 }).values.map(\.count).max() ?? 0
            guard beside * 10 < list.count * 7 || list.count < 3 && beside == 0, tabled * 10 < list.count * 7 else {
                #if DEBUG
                if trace { for b in list { fputs("slegato\ttabella \(beside)/\(tabled)/\(list.count)\t\(blocks[b].text.prefix(40))\n", stderr) } }
                #endif
                continue
            }
            var part: [Int] = []
            for (k, b) in list.enumerated() {
                if rows[k].contains(where: { owner[$0] == nil }) {
                    #if DEBUG
                    if trace { fputs("slegato\taccanto\t\(blocks[b].text.prefix(40))\n", stderr) }
                    #endif
                    kept.append(part)
                    part = []
                } else { part.append(b) }
            }
            kept.append(part)
        }
        return kept.filter { part in part.count > 1 && part.contains { !blocks[$0].keep && blocks[$0].lines > 1 } || part.contains { !blocks[$0].keep && blocks[$0].own } }
    }

    // MARK: A table's cells

    /// A table's cells that are alike have one size, the smallest of them, when that is at most 8 % less than the largest:
    /// all of the table's, or else a column's, or a row's (a heading's). One that needs to be much smaller stays alone, the
    /// others don't follow it. Those the page's own drawing is kept of get as much smaller.
    static func evenCells(_ blocks: inout [Block], texts: [String]) {
        guard blocks.count <= 400 else { return }
        func mates(_ b: Int, _ c: Int) -> Bool {
            guard c != b, across(blocks[c].rect, blocks[b].rect) <= 0, let r = blocks[c].lineRects.first, let own = blocks[b].lineRects.first else { return false }
            return abs(own.maxY - r.maxY) < 1.5 && abs(own.minY - r.minY) < 4
        }
        // (Not paragraphs side by side.)
        let some = blocks.indices.filter { !blocks[$0].keep && blocks[$0].leader == nil && blocks[$0].size >= 4 && blocks[$0].lines <= 8 }
            .sorted { blocks[$0].rect.minY < blocks[$1].rect.minY }
        // (A row's cells may be light on dark, and dark on light the next.)
        let columns = Dictionary(uniqueKeysWithValues: some.map { b in
            (b, "\((blocks[b].size * 4).rounded() / 4) \(blocks[b].pdfFont) \(Int((blocks[b].rect.minX / 6).rounded()))")
        })
        let kinds = columns.mapValues { $0.split(separator: " ").dropLast().joined(separator: " ") }
        // (A table ends where the next one's first row is far below.)
        func follows(_ b: Int, _ c: Int) -> Bool { columns[b] == columns[c] && blocks[c].rect.minY - blocks[b].rect.maxY < blocks[b].size * 16 }
        // A cell is on one row with another, or under or over one that is (a cell's second item).
        // Text laid out with its section only when it is between two cells of its column.
        var second = Set<Int>()
        var cells = Set(some.filter { b in !blocks[b].arranged && blocks.indices.contains { mates(b, $0) && !PDFLayoutTranslate.blank(blocks[$0].text) } })
        for b in some where !cells.contains(b) {
            let near = cells.filter { columns[$0] == columns[b] && follows($0, b) && follows(b, $0) }
            let over = near.contains { blocks[$0].rect.minY < blocks[b].rect.minY }, under = near.contains { blocks[$0].rect.minY > blocks[b].rect.minY }
            if blocks[b].arranged ? over && under : over || under { cells.insert(b); continue }
            // (A cell's second line, given as a text of its own.)
            if !blocks[b].arranged, cells.contains(where: { c in
                kinds[c] == kinds[b] && blocks[b].rect.minY - blocks[c].rect.maxY > -2 && blocks[b].rect.minY - blocks[c].rect.maxY < blocks[b].size * 0.6
                    && across(blocks[b].rect, blocks[c].rect) >= min(blocks[b].rect.width, blocks[c].rect.width) * 0.5
            }) { cells.insert(b); second.insert(b) }
        }
        let live = some.filter(cells.contains)
        guard live.count > 1 else { return }
        let scales = Dictionary(uniqueKeysWithValues: live.map { ($0, PDFLayoutTranslate.laidOut(texts[$0], in: blocks[$0]).scale) })
        var tables: [[Int]] = []
        for b in live {
            let near = tables.indices.filter { t in tables[t].contains { kinds[$0] == kinds[b] && (mates($0, b) || follows($0, b) || second.contains(b) && across(blocks[$0].rect, blocks[b].rect) > 0 && abs(blocks[b].rect.minY - blocks[$0].rect.maxY) < blocks[b].size * 0.6) } }
            tables = tables.indices.filter { !near.contains($0) }.map { tables[$0] } + [near.flatMap { tables[$0] } + [b]]
        }
        func even(_ list: [Int]) -> Bool {
            let all = list.map { scales[$0]! }
            guard list.count > 1, let low = all.min(), let high = all.max(), high - low <= 0.081 else { return false }
            guard high - low > 0.001 else { return true }
            for b in list {
                if blocks[b].arranged { blocks[b].fixed = min(blocks[b].fixed, low) } else { blocks[b].cap = min(blocks[b].cap, low) }
                for c in blocks.indices where blocks[c].keep && !blocks[c].arranged && blocks[c].text.contains(where: \.isLetter) && !PDFLayoutTranslate.datum(blocks[c].text)
                    && abs(blocks[c].rect.minX - blocks[b].rect.minX) < 1.5 && abs(blocks[c].size - blocks[b].size) < 0.3 && list.contains(where: { blocks[$0].rect.minY > blocks[c].rect.minY })
                    && list.contains(where: { blocks[$0].rect.minY < blocks[c].rect.minY }) {
                    blocks[c].keepScale = min(blocks[c].keepScale, low)
                }
            }
            #if DEBUG
            if trace { fputs("celle\t\(list.count)\t\(Int(high * 100))>\(Int(low * 100))\t\(texts[list[0]].prefix(40))\n", stderr) }
            #endif
            return true
        }
        for table in tables where !even(table) {
            let parts = Dictionary(grouping: table) { columns[$0]! }.values
            for column in parts { _ = even(column) }
            let lone = Set(parts.filter { $0.count == 1 }.joined())
            for row in Dictionary(grouping: table, by: { Int((blocks[$0].lineRects[0].maxY / 1.5).rounded()) }).values where row.allSatisfy(lone.contains) { _ = even(row) }
        }
    }

    // MARK: One size, shared room

    /// Texts alike: the same size, font, colour and place in the column.
    static func role(_ b: Block, parts: Bool = !PDFLayoutTranslate.off(.styles)) -> String {
        // (A label in bold before its text: the text's font, however short it is beside its label.)
        let text = parts ? StyledParts.afterLabel(b) : nil
        let font = text?.font ?? b.pdfFont, color = text.map { $0.color } ?? b.color
        return "\((b.size * 4).rounded() / 4) \(font) \(PDFLayoutTranslate.colorKey(color)) \(b.sign != nil) \(Int((b.rect.minX / 6).rounded()))"
    }

    /// Where a single line's column ends; a heading's is also that of the list set in under it.
    static func edge(of b: Int, in section: [Int], _ blocks: [Block]) -> CGFloat {
        let left = blocks[b].rect.minX + 3
        let inner = PDFLayoutTranslate.off(.follow) ? [] : section.filter { blocks[$0].rect.minX > left && blocks[$0].rect.minX < left + 37 }
        return max(blocks[b].rect.maxX, min(blocks[b].limit, max(blocks[b].column, inner.map { blocks[$0].rect.maxX }.max() ?? 0)))
    }

    private static func arrange(_ section: [Int], _ blocks: inout [Block], texts: [String], bottom pageBottom: CGFloat, background: PageBitmap) {
        let before = blocks
        let places = section.map { place(before[$0]) }
        let gaps = (1..<section.count).map { places[$0].minY - places[$0 - 1].maxY }
        let inside = Set(section)
        let span = places.reduce(CGRect.null) { $0.union($1) }
        let others = before.indices.filter { !inside.contains($0) }
        // Down to what comes next in the column, keeping most of the space before it; to what is drawn; or to the
        // page's end.
        let end = places.last!.maxY
        var limit = pageBottom
        let after = others.map({ place(before[$0]) }).filter({ $0.minY >= end - 2 && across($0, span) > 0 }).map(\.minY).min()
        if let after {
            limit = min(limit, after - max((after - end) * 0.7, min(after - end, before[section.last!].size * 0.4)))
        }
        if limit > end + 1, let hit = PDFLayoutTranslate.drawing(in: [CGRect(x: span.minX, y: end + 0.5, width: span.width, height: limit - end)], ground: places.last!, on: background) {
            limit = min(limit, hit.rect.minY - 2)
        }
        limit = max(limit, end)

        // Single lines end where the column does; a little past it, never at its box's edge, when all of the section
        // would be much smaller otherwise.
        // (A column of at least two texts: one alone has its own width only, a figure's label.)
        let tight = Dictionary(uniqueKeysWithValues: section.map { b in
            let lined = section.contains { $0 != b && abs(before[$0].rect.minX - before[b].rect.minX) < 3 }
            return (b, lined ? edge(of: b, in: section, before) : before[b].limit)
        })
        var loose = tight
        for b in section where !before[b].keep && before[b].lines == 1 {
            let r = before[b].rect
            let edge = stride(from: r.maxX + 1, through: before[b].limit + before[b].size, by: 1).first {
                PDFLayoutTranslate.leavesGround(CGRect(x: $0, y: r.minY + 1, width: 1, height: max(1, r.height - 2)), of: r, on: background)
            }
            loose[b] = max(r.maxX, min(before[b].limit, (edge ?? .infinity) - before[b].size * 0.5))
        }
        var limits = tight
        // Lines as close together as they are smaller: room for one more before a line leaves its column (C2).
        var closer = false
        // A hanging paragraph's first line, given as a text of its own (a bibliography's): it stays one line, smaller if
        // need be, or a word of it would be left alone over the rest.
        let opening = Set(section.indices.dropLast().filter { n in
            let (a, z) = (before[section[n]], before[section[n + 1]])
            return !a.keep && a.lines == 1 && z.rect.minX - a.rect.minX > 3 && z.rect.minX - a.rect.minX < 40
                && z.lineRects[0].minY - a.lineRects[0].minY < a.size * 1.5 && a.rect.width > (span.width) * 0.7
        }.map { section[$0] })
        var known: [String: (height: CGFloat, lines: Int, scale: CGFloat)] = [:]
        func set(_ b: Int, _ scale: CGFloat) -> (height: CGFloat, lines: Int, scale: CGFloat) {
            let key = "\(b) \(Int((scale * 100).rounded()))"
            if let k = known[key] { return k }
            var block = before[b]
            block.limit = opening.contains(b) ? block.limit : limits[b] ?? block.limit
            var s = scale
            while true {
                block.fixed = s
                let laid = PDFLayoutTranslate.laidOut(texts[b], in: block)
                var lines = 0
                laid.manager.enumerateLineFragments(forGlyphRange: laid.manager.glyphRange(for: laid.container)) { _, _, _, _, _ in lines += 1 }
                if lines > 1, opening.contains(b), s > 0.72 { s -= 0.04; continue }
                let first = block.lineRects[0].height * (closer ? laid.scale : 1)
                let height = lines <= 1 ? min(first, block.rect.height) : first + CGFloat(lines - 1) * block.leading * laid.scale
                known[key] = (height, lines, s)
                return (height, lines, s)
            }
        }
        // Single lines that stay so have a size of their own: the one at which they all fit their line.
        var own: [String: CGFloat] = [:]
        func sizeLines() {
            known = [:]
            own = [:]
            for (name, list) in Dictionary(grouping: section, by: { role(before[$0]) }) {
                let live = list.filter { !before[$0].keep && !opening.contains($0) }
                guard !live.contains(where: { before[$0].lines > 1 }) else { continue }
                own[name] = stride(from: CGFloat(1), through: 0.899, by: -0.02).first { s in live.allSatisfy { set($0, s).lines <= 1 } }
            }
        }
        let roles = Dictionary(uniqueKeysWithValues: section.map { ($0, role(before[$0])) })
        typealias Scales = [String: CGFloat]
        func all(_ t: CGFloat) -> Scales { Dictionary(roles.values.map { ($0, own[$0] ?? t) }, uniquingKeysWith: { a, _ in a }) }
        func tops(_ s: Scales) -> (tops: [CGFloat], heights: [CGFloat], end: CGFloat) {
            var y = places[0].minY, list: [CGFloat] = [], heights: [CGFloat] = []
            for (n, b) in section.enumerated() {
                let h = before[b].keep ? places[n].height : set(b, s[roles[b]!] ?? 1).height
                list.append(y)
                heights.append(h)
                y += h + (n < gaps.count ? gaps[n] * (closer ? min(1, s[roles[b]!] ?? 1) : 1) : 0)
            }
            // (The last one's letters are as low in its line as at full size.)
            let last = section.last!
            let low = closer && !before[last].keep ? before[last].lineRects[0].height * (1 - (s[roles[last]!] ?? 1)) : 0
            return (list, heights, list.last! + heights.last! + low)
        }
        // Where a text would be: on nothing else, on nothing drawn, on its own ground.
        func clear(_ plan: (tops: [CGFloat], heights: [CGFloat], end: CGFloat)) -> Bool {
            for n in section.indices {
                let old = places[n]
                let r = CGRect(x: old.minX, y: plan.tops[n], width: old.width, height: plan.heights[n])
                guard abs(r.minY - old.minY) > 0.5 || r.maxY > old.maxY + 0.5 else { continue }
                let letters = r.insetBy(dx: 0.5, dy: min(1.5, r.height * 0.15))
                if others.contains(where: { place(before[$0]).insetBy(dx: 0, dy: 1).intersects(letters) && !place(before[$0]).insetBy(dx: 0, dy: 1).intersects(old) }) { return false }
                if PDFLayoutTranslate.drawing(in: [letters], ground: old, on: background) != nil { return false }
                if PDFLayoutTranslate.leavesGround(CGRect(x: r.minX, y: r.maxY - 1, width: r.width, height: 1), of: old, on: background) { return false }
            }
            return true
        }
        // How large the section's letters are, all told.
        let letters = Dictionary(grouping: section.filter { !before[$0].keep }, by: { roles[$0]! }).mapValues { $0.reduce(0) { $0 + texts[$1].count } }
        func mean(_ s: Scales) -> CGFloat {
            letters.reduce(0) { $0 + (s[$1.key] ?? 1) * CGFloat($1.value) } / CGFloat(max(letters.values.reduce(0, +), 1))
        }
        func fits(_ s: Scales) -> Bool { let plan = tops(s); return plan.end <= limit + 0.5 && clear(plan) }
        let steps = Array(stride(from: CGFloat(1), through: 0.779, by: -0.02))
        // Each kind of text as large as it can be on the lines it had. Where that is much smaller, larger with the room
        // there is, the commonest kind first (a long title doesn't make its paragraphs small); or all of the section at
        // one scale, if its letters are larger that way.
        func largest() -> Scales? {
            var each = all(1)
            let free = letters.keys.filter { own[$0] == nil }.sorted { (letters[$0]!, $0) > (letters[$1]!, $1) }
            for name in free {
                let list = section.filter { roles[$0] == name && !before[$0].keep && !opening.contains($0) }
                each[name] = steps.first { s in list.allSatisfy { set($0, s).lines <= max(1, before[$0].lines) } } ?? steps.last!
            }
            let small = free.filter { each[$0]! < 0.879 }
            let fit = fits(each)
            if fit, small.isEmpty { return each }
            var (low, high) = (0, steps.count)
            while low < high {
                let mid = (low + high) / 2
                if tops(all(steps[mid])).end <= limit + 0.5 { high = mid } else { low = mid + 1 }
            }
            let one = steps.indices.dropFirst(low).map { all(steps[$0]) }.first(where: fits)
            guard fit else { return one }
            for name in small {
                for s in steps where s > each[name]! + 0.001 {
                    var larger = each
                    larger[name] = s
                    if fits(larger) { each = larger; break }
                }
            }
            return one.map { mean($0) >= mean(each) + 0.02 ? $0 : each } ?? each
        }
        sizeLines()
        var best = largest()
        if !PDFLayoutTranslate.off(.column), best.map({ mean($0) < 0.879 }) ?? true, loose != tight {
            closer = true
            sizeLines()
            if let other = largest(), other.values.allSatisfy({ $0 > 0.879 }) { best = other } else { closer = false; sizeLines() }
        }
        if !closer, best.map({ mean($0) < 0.879 }) ?? true, loose != tight {
            limits = loose
            sizeLines()
            if let other = largest(), best.map({ mean(other) - mean($0) > 0.039 }) ?? true { best = other } else { limits = tight; sizeLines() }
        }
        guard let scales = best else {
            #if DEBUG
            if trace { fputs("sezione\tnon entra\t\(section.count) testi y\(Int(span.minY))-\(Int(end)) limite \(Int(limit))\t\(texts[section[0]].prefix(30))\n", stderr) }
            #endif
            return
        }
        var plan = tops(scales)
        // What is left over goes to the spaces between the texts, as the page has them, up to where the section ended.
        let spaces = gaps.map { max($0, 0.5) }
        var left = end - plan.end
        if left > 0.5 {
            // Right over what follows it in its column, so close that room left at its end would show as a hole, a
            // space may grow by up to two thirds of its line: still the same space to the eye (C2g).
            let close = !PDFLayoutTranslate.off(.ends) && after.map { $0 - end < before[section.last!].leading } == true
            let most = spaces.indices.map { n in min(close ? max(5, before[section[n]].leading * 0.65) : 5, spaces[n] * 0.7 + 0.5) }
            let share = min(1, left / max(most.reduce(0, +), 0.1))
            var moved: CGFloat = 0
            for n in section.indices.dropFirst() { moved += most[n - 1] * share; plan.tops[n] += moved }
            left -= moved
        }
        #if DEBUG
        if trace { fputs("sezione\t\(Int((mean(scales) * 100).rounded()))%\t\(section.count) testi y\(Int(span.minY))-\(Int(end)) limite \(Int(limit)) finisce \(Int(plan.tops.last! + plan.heights.last!)) grandezze \(scales.values.map { Int(($0 * 100).rounded()) }.sorted())\t\(texts[section[0]].prefix(30))\n", stderr) }
        #endif
        for (n, b) in section.enumerated() {
            let dy = plan.tops[n] - places[n].minY
            blocks[b].arranged = true
            if blocks[b].keep {
                blocks[b].shift += dy
                blocks[b].keepScale = scales[roles[b]!] ?? 1
                continue
            }
            blocks[b].fixed = set(b, scales[roles[b]!] ?? 1).scale
            if !opening.contains(b) { blocks[b].limit = limits[b] ?? blocks[b].limit }
            blocks[b].rect = CGRect(x: blocks[b].rect.minX, y: blocks[b].rect.minY + dy, width: blocks[b].rect.width, height: plan.heights[n])
            blocks[b].room = max(blocks[b].rect.height, plan.heights[n])
            blocks[b].lineRects = blocks[b].lineRects.map { $0.offsetBy(dx: 0, dy: dy) }
        }
    }
}

extension PDFLayoutTranslate {
    /// C2's seventh part (C2g): a section right over what follows it in its column ends where it did; up to three small
    /// letters no style of a family has in its slant come from the other slant. Switched off in test builds like the
    /// others: RONDELLE_C2G_OFF, «1» or the rules' names.
    enum Seventh: String { case ends, slanted }
    #if DEBUG
    private static let seventhOff = Set((ProcessInfo.processInfo.environment["RONDELLE_C2G_OFF"] ?? "").split(separator: ",").map(String.init))
    static func off(_ rule: Seventh) -> Bool { seventhOff.contains("1") || seventhOff.contains(rule.rawValue) }
    #else
    static func off(_ rule: Seventh) -> Bool { false }
    #endif
}
