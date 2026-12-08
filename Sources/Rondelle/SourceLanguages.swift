import Foundation
import NaturalLanguage

/// «Traduci» on a document written in more than one language (C3): each text the translator gets (a block, or a
/// sentence across the blocks it runs over) has a language of its own, instead of one for the whole document. A text
/// too short or too mixed to tell (a name, an acronym, a number, a heading of two words) takes the language of the
/// texts next to it, then its page's, then the document's. A foreign word inside a paragraph doesn't change the
/// paragraph's language: the recognizer reads the whole text.
enum SourceLanguages {
    /// Switched off with `RONDELLE_C3_OFF` (test builds only): one language for the whole document, as before.
    static let off: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.environment["RONDELLE_C3_OFF"] != nil
        #else
        return false
        #endif
    }()

    /// What a text needs for a language of its own: letters, and the recognizer's share for its first guess.
    static let ownLetters = tuned("RONDELLE_C3_LETTERS", 40)
    /// A shorter text needs a surer guess, in one of the document's languages.
    static let shortLetters = tuned("RONDELLE_C3_SHORT", 20)
    static let shortShare = Double(tuned("RONDELLE_C3_SHORT_SHARE", 95)) / 100
    /// Shorter texts aren't measured at all (their guess is only shown in the trace).
    static let measuredLetters = tuned("RONDELLE_C3_MIN", 10)
    static let ownShare = Double(tuned("RONDELLE_C3_SHARE", 90)) / 100
    /// What a language needs to be one of the document's: letters in texts of its own, or fewer letters that are a
    /// good share of the document's (a paragraph on a page of three). Below that, its texts are taken as quotes,
    /// titles or names in the language around them, as before C3: the German titles in a French bibliography.
    static let presentLetters = tuned("RONDELLE_C3_PRESENT", 300)
    static let presentFewest = tuned("RONDELLE_C3_FEWEST", 100)
    static let presentShare = Double(tuned("RONDELLE_C3_PRESENT_SHARE", 5)) / 100
    /// Caps, because a PDF's text is hostile: texts measured (spread over the document), letters read in each, and
    /// languages kept (the others' texts take their neighbours' language).
    static let maxMeasured = 20_000
    static let maxLetters = 600
    static let maxLanguages = 8

    /// Where a text's language comes from.
    enum Origin: String { case own = "proprio", neighbour = "vicino", page = "pagina", document = "documento" }

    struct Decision {
        var language: NLLanguage?
        /// The recognizer's share for the text's own first guess (0 when not measured).
        var share: Double = 0
        var letters = 0
        var origin: Origin = .document
        /// The text's own first and second guesses, measured (for the trace and the layout check).
        var guess: NLLanguage?
        var second: NLLanguage?
        var secondShare: Double = 0
    }

    /// One of the document's languages: how many of its letters, their share, and the pages (from 1) it is on.
    struct Part {
        var language: NLLanguage
        var letters: Int
        var share: Double
        var pages: [Int]
    }

    /// What C4's question needs: the document's languages, most letters first, and each text's.
    struct Mix {
        var decisions: [Decision]
        var parts: [Part]
        var single: Bool { parts.count <= 1 }
    }

    /// The languages of `texts`; `pages` has each text's page (from 0), in reading order.
    static func mix(_ texts: [String], pages: [Int]) -> Mix {
        var decisions = texts.map { _ in Decision() }
        let recognizer = NLLanguageRecognizer()
        // Texts long enough to tell, spread over the document when there are too many.
        let measurable = texts.indices.filter { letterCount(texts[$0], upTo: measuredLetters) >= measuredLetters }
        let step = max(1, (measurable.count + maxMeasured - 1) / maxMeasured)
        for i in texts.indices { decisions[i].letters = letterCount(texts[i], upTo: .max) }
        for k in stride(from: 0, to: measurable.count, by: step) {
            let i = measurable[k]
            recognizer.reset()
            recognizer.processString(prefix(texts[i], letters: maxLetters))
            let guesses = recognizer.languageHypotheses(withMaximum: 2).sorted { ($0.value, $1.key.rawValue) > ($1.value, $0.key.rawValue) }
            guard let first = guesses.first else { continue }
            decisions[i].guess = first.key
            decisions[i].share = first.value
            if guesses.count > 1 { decisions[i].second = guesses[1].key; decisions[i].secondShare = guesses[1].value }
            if first.value >= ownShare, decisions[i].letters >= ownLetters { decisions[i].language = first.key; decisions[i].origin = .own }
        }
        // The document's languages: enough letters in texts of their own.
        var letters: [NLLanguage: Int] = [:]
        for d in decisions where d.origin == .own { letters[d.language!, default: 0] += d.letters }
        let ownTotal = Double(letters.values.reduce(0, +))
        let present = Set(letters.filter { $0.value >= presentLetters || $0.value >= presentFewest && Double($0.value) >= presentShare * ownTotal }
            .sorted { ($0.value, $1.key.rawValue) > ($1.value, $0.key.rawValue) }.prefix(maxLanguages).map(\.key))
        // Without any, the most letters of its own (a short document), or none at all.
        let main = letters.max { ($0.value, $1.key.rawValue) < ($1.value, $0.key.rawValue) }?.key
        for i in decisions.indices where decisions[i].origin == .own && !present.contains(decisions[i].language!) {
            decisions[i].language = nil
            decisions[i].origin = .document
        }
        // A short text (a heading, a label) keeps its own guess only when it is sure and one of the document's
        // languages: under 40 letters the recognizer's first guess is wrong for one text in 25–50 (see the report).
        for i in decisions.indices where decisions[i].origin != .own && decisions[i].letters >= shortLetters && decisions[i].share >= shortShare {
            guard let guess = decisions[i].guess, present.contains(guess) else { continue }
            decisions[i].language = guess
            decisions[i].origin = .own
        }
        let documentLanguage: NLLanguage? = present.isEmpty ? main : letters.filter { present.contains($0.key) }
            .max { ($0.value, $1.key.rawValue) < ($1.value, $0.key.rawValue) }?.key
        // The page's language: most letters of its own texts.
        var byPage: [Int: [NLLanguage: Int]] = [:]
        for (i, d) in decisions.enumerated() where d.origin == .own { byPage[pages[i], default: [:]][d.language!, default: 0] += d.letters }
        let pageLanguage = byPage.mapValues { $0.max { ($0.value, $1.key.rawValue) < ($1.value, $0.key.rawValue) }!.key }
        // The others: the nearest text of its own on the page before and after it (two texts away at most). When they
        // differ, the one after: a heading belongs to the text under it.
        let own = decisions.indices.filter { decisions[$0].origin == .own }
        var cursor = 0
        for i in decisions.indices where decisions[i].origin != .own {
            while cursor < own.count, own[cursor] < i { cursor += 1 }
            let before = cursor > 0 ? own[cursor - 1] : nil
            let after = cursor < own.count ? own[cursor] : nil
            let near = { (j: Int?) -> NLLanguage? in
                guard let j, pages[j] == pages[i], abs(j - i) <= 2 else { return nil }
                return decisions[j].language
            }
            if let language = near(after) ?? near(before) {
                decisions[i].language = language
                decisions[i].origin = .neighbour
            } else if let language = pageLanguage[pages[i]] {
                decisions[i].language = language
                decisions[i].origin = .page
            } else {
                decisions[i].language = documentLanguage
                decisions[i].origin = .document
            }
        }
        // What each language has in the end, neighbours' texts included.
        var total = 0
        var counted: [NLLanguage: (letters: Int, pages: Set<Int>)] = [:]
        for (i, d) in decisions.enumerated() {
            guard let language = d.language, d.letters > 0 else { continue }
            total += d.letters
            counted[language, default: (0, [])].letters += d.letters
            counted[language]!.pages.insert(pages[i] + 1)
        }
        let parts = counted.map { Part(language: $0.key, letters: $0.value.letters, share: Double($0.value.letters) / Double(max(total, 1)),
                                       pages: $0.value.pages.sorted()) }
            .sorted { ($0.letters, $1.language.rawValue) > ($1.letters, $0.language.rawValue) }
        return Mix(decisions: decisions, parts: parts)
    }

    /// Letters in `text`, counting up to `limit` (linear, stops early).
    static func letterCount(_ text: String, upTo limit: Int) -> Int {
        var n = 0
        for c in text where c.isLetter {
            n += 1
            if n >= limit { break }
        }
        return n
    }

    /// The start of `text` with `letters` letters in it: what the recognizer reads.
    private static func prefix(_ text: String, letters: Int) -> String {
        var n = 0
        var end = text.endIndex
        for i in text.indices where text[i].isLetter {
            n += 1
            if n > letters { end = i; break }
        }
        return String(text[..<end])
    }

    /// A language's name in the app's language: «tedesco», «German».
    static func name(_ language: NLLanguage) -> String {
        Locale(identifier: Loc.languageCode).localizedString(forIdentifier: language.rawValue) ?? language.rawValue
    }

    private static func tuned(_ key: String, _ value: Int) -> Int {
        #if DEBUG
        if let text = ProcessInfo.processInfo.environment[key], let number = Int(text) { return number }
        #endif
        return value
    }
}
