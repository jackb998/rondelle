import Foundation

/// «Traduci PDF»: how the page writes a text, where the translator doesn't keep it (C2): all in capitals, months cut
/// short.
enum WrittenForm {
    // MARK: Capitals

    /// Two letters or more and none small, what is in `outside` (the links' text) left out.
    static func capitals(_ text: String, outside: [Range<Int>] = []) -> Bool {
        var large = 0
        for (c, left) in marked(text, outside) where c.isLetter && !left {
            if c.isLowercase { return false }
            if c.isUppercase { large += 1 }
        }
        return large >= 2
    }

    /// The same characters, in capitals but for those in `outside`: the ranges of a text's characters stay good.
    static func inCapitals(_ text: String, outside: [Range<Int>] = []) -> String {
        String(marked(text, outside).map { c, left in
            let large = c.uppercased()
            return large.count == 1 && !left ? Character(large) : c
        })
    }

    /// Each character, and whether one of the ranges has it.
    private static func marked(_ text: String, _ outside: [Range<Int>]) -> [(Character, Bool)] {
        let ranges = outside.sorted { $0.lowerBound < $1.lowerBound }
        var n = 0
        return text.enumerated().map { k, c in
            while n < ranges.count, k >= ranges[n].upperBound { n += 1 }
            return (c, n < ranges.count && ranges[n].contains(k))
        }
    }

    // MARK: Months

    private enum Kind { case short, full, either }
    private struct Word { var month: Int, kind: Kind }
    private struct Month { var range: Range<String.Index>, word: String, month: Int, kind: Kind, joined = false }

    private static func folded(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en")).trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }

    private static func symbols(_ language: String) -> (full: [String], short: [String]) {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: language)
        return (f.standaloneMonthSymbols ?? [], f.shortStandaloneMonthSymbols ?? [])
    }

    private static let languages = ["it", "en", "fr"]
    private static let names = Dictionary(uniqueKeysWithValues: languages.map { ($0, symbols($0)) })

    /// The months' names in the languages Rondelle translates, whole or cut after three letters or more («Sept», «Juil»),
    /// as folded. A name that is its own abbreviation («May», «mars») may be either.
    private static let words: [String: Word] = {
        var result: [String: Word] = [:]
        for language in languages {
            let full = names[language]!.full.map(folded), short = names[language]!.short.map(folded)
            guard full.count == 12, short.count == 12 else { continue }
            for m in 0..<12 {
                for n in stride(from: 3, to: full[m].count, by: 1) {
                    let cut = String(full[m].prefix(n))
                    if result[cut] == nil, !full.contains(where: { $0 != full[m] && $0.hasPrefix(cut) }) { result[cut] = Word(month: m, kind: .short) }
                }
            }
        }
        for language in languages {
            let full = names[language]!.full.map(folded), short = names[language]!.short.map(folded)
            guard full.count == 12, short.count == 12 else { continue }
            for m in 0..<12 { result[full[m]] = Word(month: m, kind: short[m] == full[m] ? .either : .full) }
        }
        return result
    }()

    private static let word = try! NSRegularExpression(pattern: #"(?<![\p{L}\p{N}])\p{L}{3,10}(?![\p{L}\p{N}])"#)
    /// The year after a month («Mar 1987», «Sept. ’64», «Mar 5, 1987»).
    private static let year = try! NSRegularExpression(pattern: #"^\.?(?:\s+[0-9]{1,2}(?:st|nd|rd|th|er)?,?)?,?\s{0,3}(?:(?:19|20)[0-9]{2}|['’][0-9]{2})(?![0-9])"#)
    /// What joins it to the month that has the year («Oct – Nov 1987»).
    private static let joint = try! NSRegularExpression(pattern: #"^\.?\s{0,3}(?:[–—/&-]|(?:to|and|a|ad|al|e|ed|à|et)(?=\s))\s{0,3}"#)

    /// The months a text dates: those with their year after them, or joined to one that has it.
    private static func months(in text: String) -> [Month] {
        guard text.contains(where: \.isNumber) else { return [] }
        let found = word.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { m -> Month? in
            guard let r = Range(m.range, in: text), let w = words[folded(String(text[r]))] else { return nil }
            return Month(range: r, word: String(text[r]), month: w.month, kind: w.kind)
        }
        // From the last one back.
        var dated: [Month] = []
        for m in found.reversed() {
            let rest = String(text[m.range.upperBound...].prefix(40)), all = NSRange(rest.startIndex..., in: rest)
            var good = year.firstMatch(in: rest, range: all) != nil
            if !good, let j = joint.firstMatch(in: rest, range: all), let next = dated.last {
                good = text.utf16.distance(from: m.range.upperBound, to: next.range.lowerBound) == j.range.length
                if good { dated[dated.count - 1].joined = true }
            }
            if good { dated.append(m) }
        }
        return dated.reversed()
    }

    /// The translation's months cut short, as its language does, where the source's are («Oct 1987» → «Ott 1987», not
    /// «Ottobre 1987», nor «Jun 1987» left as it was).
    static func months(as source: String, in translation: String, to language: String) -> String {
        guard let target = names[language], target.full.count == 12, target.short.count == 12 else { return translation }
        let from = months(in: source)
        let whole = Set(from.filter { $0.kind == .full }.map(\.month))
        guard from.contains(where: { $0.kind == .short }) else { return translation }
        let short = Dictionary(from.filter { $0.kind == .short || $0.kind == .either && whole.isEmpty }.map { ($0.month, $0) }, uniquingKeysWith: { a, _ in a })
        var out = "", at = translation.startIndex
        // After a word it is in a sentence, and as the translator writes it; opening an item, as the page does. Joined to
        // another, as that one is.
        let list = months(in: translation)
        var inside: [Bool] = []
        for m in list {
            let before = translation[..<m.range.lowerBound].last { !$0.isWhitespace }
            inside.append(m.joined ? inside.last ?? false : before.map { $0.isLetter || $0.isNumber } ?? false)
        }
        for (m, sentence) in zip(list, inside) where !whole.contains(m.month) {
            guard let origin = short[m.month] else { continue }
            let written = folded(m.word), full = folded(target.full[m.month])
            // (Cut short already, in the language it is translated into: «Set», «Sett».)
            guard written == full || !full.hasPrefix(written) else { continue }
            var symbol = target.short[m.month]
            let large = (sentence ? m.word : origin.word).first?.isUppercase == true
            if large, let first = symbol.first { symbol = first.uppercased() + symbol.dropFirst() }
            out += translation[at..<m.range.lowerBound] + symbol
            at = m.range.upperBound
            if at < translation.endIndex, translation[at] == "." { at = translation.index(after: at) }
        }
        out += translation[at...]
        return out
    }
}
