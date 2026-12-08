import AppKit
import NaturalLanguage
import PDFKit
import SwiftUI
@_weakLinked import Translation

/// The languages Rondelle translates between.
enum TranslateLanguage: String, CaseIterable, Sendable {
    case italian = "it", english = "en", french = "fr"

    /// As the result's name and the messages say it: «documento (italiano).pdf», «è già in italiano».
    var name: String {
        switch self {
        case .italian: return L("italiano")
        case .english: return L("inglese")
        case .french: return L("francese")
        }
    }

    /// The variant under «Traduci» (the Italian title: WheelAction translates it).
    var wheelTitle: String {
        switch self {
        case .italian: return "In italiano"
        case .english: return "In inglese"
        case .french: return "In francese"
        }
    }

    var recognized: NLLanguage { NLLanguage(rawValue) }
    var locale: Locale.Language { Locale.Language(identifier: rawValue) }
    var source: TranslationSource { TranslationSource(code: rawValue) }
}

/// A language translated from: one of the three, or, in a PDF, any language the system's translator knows (C3).
struct TranslationSource: Hashable, Sendable {
    /// As the recognizer gives it: «de», «pt», «zh-Hans».
    let code: String
    var locale: Locale.Language { Locale.Language(identifier: code) }
    var name: String { TranslateLanguage(rawValue: code)?.name ?? SourceLanguages.name(NLLanguage(code)) }
}

/// «Traduci»: a copy of the file in another language, in the same format, translated by Apple's Translation framework,
/// which according to Apple works on the device (no network entitlement here; macOS itself downloads a missing language).
/// PDFs come back as plain text pages: their layout can't be rebuilt around text of another length.
@available(macOS 15.0, *)
enum TranslateOps {
    /// ≈ 700 pages of text; the system translates a few thousand characters per second.
    static let maxCharacters = 2_000_000

    static func translate(_ url: URL, to target: TranslateLanguage) async throws -> [URL] {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "pdf" where FormatSettings.translatedPDFKeepsLayout:
            return [try await pdfKeepingLayout(url, to: target)]

        case "pdf":
            let paragraphs = try pdfParagraphs(url)
            var left = LeftParts()
            let translated = try await translatedByLanguage(paragraphs, of: url, to: target, left: &left)
            let body = NSParagraphStyle.default.mutableCopy() as! NSMutableParagraphStyle
            body.paragraphSpacing = 8
            let text = NSAttributedString(string: translated.joined(separator: "\n"),
                                          attributes: [.font: NSFont.systemFont(ofSize: 12), .paragraphStyle: body])
            let result = try DocumentOps.writeNow(text, from: url, to: .pdf, suffix: target.name)
            await tell(left, about: url, in: target)
            return [result]

        case "txt", "md":
            try DocumentOps.checkSize(url)
            return [try await plainText(url, markdown: ext == "md", to: target)]

        case "srt", "vtt":
            return [try await SubtitleOps.translate(url, to: target.name) { try await translated($0, of: url, to: target) }]

        default:
            try DocumentOps.checkSize(url)
            return [try await attributedDocument(url, to: target)]
        }
    }

    // MARK: Formats

    private static func plainText(_ url: URL, markdown: Bool, to target: TranslateLanguage) async throws -> URL {
        var encoding = String.Encoding.utf8
        let raw = try (try? String(contentsOf: url, usedEncoding: &encoding)) ?? String(contentsOf: url, encoding: .isoLatin1)
        // Refused here too: going through the lines of a huge text takes seconds, for nothing.
        guard raw.utf16.count <= maxCharacters else {
            throw OpError.unsupported(L("«%@» è troppo lungo da tradurre (al massimo %@ caratteri)", url.lastPathComponent, maxCharacters))
        }
        let lines = raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")

        // What is translated: the words of a paragraph; list and heading marks and code blocks stay as they are.
        enum Part { case verbatim(String); case words(prefix: String, index: Int) }
        var parts: [Part] = []
        var texts: [String] = []
        var inCode = false
        for line in reflow(lines, wrappedAtMost: 120) {
            if markdown, line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                inCode.toggle()
                parts.append(.verbatim(line))
            } else if inCode {
                parts.append(.verbatim(line))
            } else {
                let mark = line.prefixMatch(of: #/\s*(?:(?:\#{1,6}|[-*+•]|\d+[.)]|>)\s+)*/#).map { String($0.0) } ?? ""
                parts.append(.words(prefix: mark, index: texts.count))
                texts.append(String(line.dropFirst(mark.count)))
            }
        }
        let translated = try await translated(texts, of: url, to: target)
        let result = parts.map { part -> String in
            switch part {
            case .verbatim(let line): return line
            case .words(let prefix, let index): return prefix + translated[index]
            }
        }.joined(separator: "\n")
        let out = FileNaming.output(for: url, ext: url.pathExtension.lowercased(), suffix: target.name)
        try result.write(to: out, atomically: true, encoding: .utf8)
        return out
    }

    /// RTF, Word, ODT, HTML: paragraph by paragraph, keeping each one's style, tables and images.
    private static func attributedDocument(_ url: URL, to target: TranslateLanguage) async throws -> URL {
        let imported = try await DocumentOps.imported(url)
        let document = NSMutableAttributedString(attributedString: imported)
        let whole = document.string as NSString
        var ranges: [NSRange] = []
        whole.enumerateSubstrings(in: NSRange(location: 0, length: whole.length), options: [.byParagraphs, .substringNotRequired]) { _, paragraph, _, _ in
            // An image inside a paragraph splits it: what is around it is translated, the image stays.
            var start = paragraph.location
            let end = paragraph.upperBound
            while start < end {
                let image = whole.range(of: "\u{FFFC}", range: NSRange(location: start, length: end - start))
                let stop = image.location == NSNotFound ? end : image.location
                if stop > start { ranges.append(NSRange(location: start, length: stop - start)) }
                start = stop + 1
            }
        }
        let translated = try await translated(ranges.map { whole.substring(with: $0) }, of: url, to: target)
        // Backwards, so that the ranges still to replace don't move. Text of another length can't follow inline
        // styles word by word: the paragraph takes the style of most of its text.
        for (range, text) in zip(ranges, translated).reversed() {
            var attributes = longestRunAttributes(of: document, in: range)
            var covered = NSRange()
            if document.attribute(.link, at: range.location, effectiveRange: &covered) != nil, NSIntersectionRange(covered, range) != range {
                attributes[.link] = nil
            }
            document.replaceCharacters(in: range, with: NSAttributedString(string: text, attributes: attributes))
        }
        let ext = url.pathExtension.lowercased()
        let format: DocumentOps.Target
        switch ext {
        case "rtf", "rtfd": format = .rtf
        case "odt": format = .odt
        case "html", "htm", "webarchive": format = .html
        default: format = .docx   // .doc too: macOS has no reliable writer for the old Word format
        }
        return try DocumentOps.writeNow(document, from: url, to: format, suffix: target.name)
    }

    private static func longestRunAttributes(of text: NSAttributedString, in range: NSRange) -> [NSAttributedString.Key: Any] {
        var best: [NSAttributedString.Key: Any] = [:]
        var longest = 0
        text.enumerateAttributes(in: range) { attributes, run, _ in
            if run.length > longest { best = attributes; longest = run.length }
        }
        return best
    }

    /// The same pages with the translated text where the original was.
    private static func pdfKeepingLayout(_ url: URL, to target: TranslateLanguage) async throws -> URL {
        guard let doc = PDFDocument(url: url) else { throw OpError.unreadable(url) }
        guard !doc.isLocked else { throw OpError.unsupported(L("PDF protetto da password")) }
        try PDFOps.confirmPages(doc.pageCount, of: url)
        try PDFTextScan.check(url)
        try PDFTextScan.checkForDrawing(url)
        try PDFTextScan.warnHiddenTextOnce()
        var pages = try PDFLayoutTranslate.pages(of: doc)
        // A sentence cut by a column, a box or a page goes to the translator whole, then is shared out again.
        let next = PDFLayoutTranslate.continuations(pages)
        let followers = Set(next.values)
        var flat = 0
        for p in pages.indices {
            for b in pages[p].blocks.indices {
                if followers.contains(flat) { pages[p].blocks[b].continued = true }
                // A formula editor's line that starts mid-sentence and goes on from nothing: translated alone it
                // would be the middle of a sentence. It stays as the page has it.
                let block = pages[p].blocks[b]
                if block.tall, !block.continued, PDFLayoutTranslate.startsLowercase(block.text) { pages[p].blocks[b].keep = true }
                flat += 1
            }
        }
        let blocks = pages.flatMap(\.blocks)
        // A section's number opening a title goes to the translator without it, and back before the translation (A1).
        let labels = blocks.indices.map { blocks[$0].keep || followers.contains($0) ? nil : PDFLayoutTranslate.numbering(blocks[$0].text) }
        let texts = blocks.indices.map { labels[$0]?.rest ?? blocks[$0].text }
        // Figures, turned labels and text not seen on the page stay as they are: they don't go to the translator.
        let wanted = blocks.indices.filter { !blocks[$0].keep }
        guard wanted.contains(where: { texts[$0].contains(where: \.isLetter) }) else { throw OpError.failed(L("nessun testo trovato")) }
        var units: [[Int]] = []
        // A sentence going on from a datum or a name kept as written starts a text of its own.
        let joined = Set(next.filter { !blocks[$0.key].asWritten }.values)
        for i in wanted where !joined.contains(i) {
            var chain = [i]
            while let n = next[chain[chain.count - 1]], !blocks[n].keep, !chain.contains(n) { chain.append(n) }
            units.append(chain)
        }
        #if DEBUG
        if ProcessInfo.processInfo.environment["RONDELLE_LAYOUT_TRACE"] != nil {
            var place: [(Int, Int)] = []
            for (p, page) in pages.enumerated() { for k in page.blocks.indices { place.append((p + 1, k)) } }
            for chain in units where chain.count > 1 {
                fputs("catena\t\(chain.map { "p\(place[$0].0):\(place[$0].1)" }.joined(separator: " "))\t\(chain.map { String(texts[$0].prefix(25)) }.joined(separator: " | "))\n", stderr)
            }
        }
        #endif
        // Links' texts don't go to the translator (C1): a character of their own stands for each, in the unit's order.
        let fixed = blocks.indices.map { PDFLinks.off ? [] : PDFLinks.fixed(blocks[$0], drop: blocks[$0].text.count - texts[$0].count) }
        let linkTexts = units.map { chain in chain.flatMap { i -> [String] in let t = Array(texts[i]); return fixed[i].map { String(t[$0]) } } }
        let sources = units.map { chain in
            var count = 0
            let parts = chain.map { i -> String in
                defer { count += fixed[i].count }
                return PDFLinks.masked(texts[i], fixed[i], from: count).trimmingCharacters(in: .whitespaces)
            }
            // «motori-» and «sée»: one word cut at the end of a column.
            return parts.dropFirst().reduce(parts[0]) { text, more in text.hasSuffix("-") ? String(text.dropLast()) + more : text + " " + more }
        }
        // Where the links' texts are in each block's translation: the block they come from and their place in it.
        var landed = blocks.indices.map { i in fixed[i].indices.map { (block: i, part: $0, range: fixed[i][$0]) } }
        var translations = texts
        // Each text's language, when the document has more than one (C3); in one language, it goes as before.
        let pageOf = pages.enumerated().flatMap { p, page in page.blocks.map { _ in p } }
        let mix = SourceLanguages.off ? nil : SourceLanguages.mix(sources, pages: units.map { pageOf[$0[0]] })
        var languages: [TranslationSource?]?
        var left = LeftParts()
        var skip = false
        #if DEBUG
        if let mix { trace(mix, units: units, sources: sources, pageOf: pageOf) }
        LayoutCheck.target = target.rawValue
        // Layout tests without the translator: the original text, laid out again.
        skip = ProcessInfo.processInfo.environment["RONDELLE_LAYOUT_SAME"] != nil
        #endif
        if !skip {
            let sent = sources.map(PDFLinks.sent)
            var done: [String]
            if let mix, !mix.single {
                var plan = try await plan(mix, of: url, to: target, left: &left)
                done = try await translated(sent, from: &plan, of: url, to: target, left: &left)
                languages = plan
            } else {
                done = try await translatedOnce(sent, of: url, to: target, whole: sent, single: mix?.parts.first?.language)
            }
            // A text whose links didn't all come back goes again piece by piece, between one link and the next.
            let pieces = sources.map(PDFLinks.pieces)
            var lost: [Int] = []
            for u in units.indices {
                if let text = PDFLinks.received(done[u], count: linkTexts[u].count) { done[u] = text } else { lost.append(u) }
            }
            if !lost.isEmpty {
                #if DEBUG
                if ProcessInfo.processInfo.environment["RONDELLE_LAYOUT_TRACE"] != nil {
                    for u in lost { fputs("link-perso\t«\(sent[u].prefix(80))» → «\(done[u].prefix(80))»\n", stderr) }
                }
                #endif
                let words = lost.flatMap { pieces[$0].filter { !PDFLinks.isToken($0) } }
                var from = lost.flatMap { u in pieces[u].filter { !PDFLinks.isToken($0) }.map { _ in languages?[u] } }
                var parts = (languages != nil ? try await translated(words, from: &from, of: url, to: target, left: &left)
                                              : try await translatedOnce(words, of: url, to: target, whole: sent, single: mix?.parts.first?.language))[...]
                for u in lost {
                    done[u] = pieces[u].enumerated().reduce(into: "") { text, item in
                        guard !PDFLinks.isToken(item.element) else { text += item.element; return }
                        let part = parts.removeFirst()
                        text += item.offset > 0 && PDFLayoutTranslate.startsLowercase(item.element) ? lowered(part) : part
                    }
                }
            }
            // A table's or a figure's numbers keep the source's writing («3.97», not «3,97») (N3).
            if !PDFLayoutTranslate.numbersOff { done = zip(sources, done).map { PDFLayoutTranslate.numbers(as: $0, in: $1) } }
            if !PDFLayoutTranslate.off(.months) { done = zip(sources, done).map { WrittenForm.months(as: $0, in: $1, to: target.rawValue) } }
            // Names: words the source writes with a capital («Alessandro»), which keep it in the translation.
            var names = Set<Substring>()
            for text in texts { for word in text.split(whereSeparator: { !$0.isLetter }) where word.first?.isUppercase == true { names.insert(word) } }
            for (u, chain) in units.enumerated() {
                // Already in the target language, or left as it is (C3): its blocks keep their text.
                if let languages, languages[u] == nil { continue }
                let parts = PDFLayoutTranslate.share(PDFLinks.expanded(done[u], linkTexts[u]), lengths: chain.map { texts[$0].count })
                // The unit's links, by number: which block's, and which of that block's.
                let owners = chain.flatMap { i in fixed[i].indices.map { (i, $0) } }
                for (k, i) in chain.enumerated() {
                    let (text, places) = PDFLinks.plain(parts[k])
                    translations[i] = text
                    landed[i] = places.filter { owners.indices.contains($0.link) }.map { (owners[$0.link].0, owners[$0.link].1, $0.range) }
                }
                // The translator starts every text with a capital: a block starting mid-sentence keeps its small letter
                // (not a link's).
                if PDFLayoutTranslate.startsLowercase(texts[chain[0]]), !landed[chain[0]].contains(where: { $0.range.lowerBound <= 1 }) {
                    let low = lowered(translations[chain[0]])
                    if let word = translations[chain[0]].split(whereSeparator: { !$0.isLetter }).first, !names.contains(word) { translations[chain[0]] = low }
                }
            }
            // A name on its own line («Elmwood», «Ann B. Carter») that the translation keeps elsewhere in the text is
            // a name: it stays as written.
            let running = wanted.filter { texts[$0].contains(" ") }.map { translations[$0] }.joined(separator: " ")
            for i in wanted where translations[i] != texts[i] {
                let name = texts[i].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "*†‡,"))
                let words = name.split(separator: " ")
                guard (1...4).contains(words.count), name.count > 2, words.allSatisfy({ $0.first?.isUppercase == true }) else { continue }
                if running.contains(name), fixed[i].isEmpty, landed[i].isEmpty { translations[i] = texts[i] }
            }
            // All in capitals on the page, all in capitals translated: the translator drops them from single words (C2).
            for i in wanted where !PDFLayoutTranslate.off(.capitals) && translations[i] != texts[i] && WrittenForm.capitals(texts[i], outside: fixed[i]) {
                translations[i] = WrittenForm.inCapitals(translations[i], outside: landed[i].map(\.range))
            }
        }
        for i in blocks.indices { if let label = labels[i]?.label { translations[i] = label + " " + translations[i] } }
        if let languages {
            var place: [(Int, Int)] = []
            for (p, page) in pages.enumerated() { for b in page.blocks.indices { place.append((p, b)) } }
            for (u, chain) in units.enumerated() where languages[u] == nil { for i in chain { pages[place[i].0].blocks[place[i].1].stays = true } }
        }
        let places = linkPlaces(pages, blocks: blocks, texts: texts, labels: labels.map { $0?.label }, fixed: fixed, landed: landed, translations: translations)
        #if DEBUG
        if LayoutCheck.on, !skip {
            // What each block was translated from: its text's language (C3), or the document's.
            var from = [String?](repeating: nil, count: blocks.count)
            let whole: String? = { if case .language(let l) = recognize(sources) { return l.rawValue }; return mix?.parts.first?.language.rawValue }()
            for (u, chain) in units.enumerated() { for i in chain { from[i] = languages.map { $0[u]?.code } ?? whole } }
            LayoutCheck.languages(blocks.indices.filter { !blocks[$0].keep }.map {
                (pageOf[$0], blocks[$0].rect, blocks[$0].text, translations[$0], from[$0])
            })
        }
        #endif
        let out = FileNaming.output(for: url, ext: "pdf", suffix: target.name)
        try PDFLayoutTranslate.write(doc, pages: pages, translations: translations, places: places, to: out)
        try PDFOps.neutralizeInfo(out, pages: pages.count)
        await tell(left, about: url, in: target)
        return out
    }

    // MARK: A PDF in more than one language (C3)

    /// What each of a PDF's texts is translated from, when the document is in more than one language: its language, or
    /// nil where it stays as it is (already in `target`; in a language the system can't translate into `target`, or
    /// not on this Mac with nobody to ask about downloading it). `left` gets what the user is told afterwards.
    private static func plan(_ mix: SourceLanguages.Mix, of url: URL, to target: TranslateLanguage, left: inout LeftParts) async throws -> [TranslationSource?] {
        // All that isn't already in the target language (D4), unless the window or a shortcut picks some (C4).
        let others = mix.parts.map(\.language).filter { $0.rawValue != target.rawValue }
        var states: [NLLanguage: LanguageAvailability.Status] = [:]
        for language in others { states[language] = try await TranslationEngine.status(from: TranslationSource(code: language.rawValue), to: target) }
        let wanted = try await chosen(mix, others: others, states: states, of: url, to: target)
        var usable: [NLLanguage: TranslationSource] = [:]
        var cannot: [String] = [], missing: [String] = []
        for language in wanted {
            let source = TranslationSource(code: language.rawValue)
            switch states[language]! {
            case .installed: usable[language] = source
            // macOS asks whether to download it, in the translator's window.
            case .supported where Prompts.allowed || TranslationEngine.forceWindow: usable[language] = source
            case .supported: missing.append(source.name)
            default: cannot.append(source.name)
            }
        }
        let name = url.lastPathComponent
        guard !usable.isEmpty else {
            if wanted.isEmpty { throw OpError.unsupported(L("«%@» è già in %@", name, target.name)) }
            if !cannot.isEmpty { throw LanguagesNotOffered(sources: cannot) }
            throw LanguagesMissing(sources: missing.joined(separator: ", "), target: target.name)
        }
        cannot.forEach { left.add($0, to: \.cannot) }
        missing.forEach { left.add($0, to: \.missing) }
        return mix.decisions.map { $0.language.flatMap { usable[$0] } }
    }

    /// Which of `others` (the document's languages, the target's left out) are translated (C4): those a shortcut or the
    /// command line names; in the app, those picked in the window, when more than one could be translated; otherwise
    /// all (D4). «Annulla» in the window cancels the job.
    private static func chosen(_ mix: SourceLanguages.Mix, others: [NLLanguage], states: [NLLanguage: LanguageAvailability.Status],
                               of url: URL, to target: TranslateLanguage) async throws -> [NLLanguage] {
        guard !LanguageChoice.off else { return others }
        let name = url.lastPathComponent
        if let given = LanguageChoice.given {
            let picked = others.filter { LanguageChoice.names(given, $0.rawValue) }
            choiceTrace("parametro\t\(picked.map(\.rawValue).joined(separator: ","))")
            guard !picked.isEmpty else { throw noParts(in: name, given: given, to: target) }
            return picked
        }
        var answer: String?
        #if DEBUG
        // The window is drawn only in the app: tests answer it with «tutto», «annulla» or language codes.
        answer = ProcessInfo.processInfo.environment["RONDELLE_C4_ANSWER"]
        #endif
        let asking = Prompts.allowed || answer != nil
        // What can be picked: what the system translates into the target, on this Mac or to download (macOS asks).
        let choosable = others.filter { states[$0] == .installed || states[$0] == .supported && (asking || TranslationEngine.forceWindow) }
        guard choosable.count > 1 else { choiceTrace("una sola lingua da tradurre"); return others }
        guard asking else { choiceTrace("nessuno a cui chiedere"); return others }
        let rows = mix.parts.map { part -> LanguageList.Row in
            let code = part.language.rawValue
            var detail = LanguageChoice.detail(share: part.share, pages: part.pages)
            var enabled = true
            if code == target.rawValue {
                detail += " · " + L("già in %@: resta com'è", target.name)
                enabled = false
            } else if states[part.language] == .supported {
                detail += " · " + L("da scaricare: macOS te lo chiederà")
            } else if !choosable.contains(part.language) {
                detail += " · " + L("macOS non sa tradurla in %@", target.name)
                enabled = false
            }
            return LanguageList.Row(code: code, name: LanguageChoice.title(TranslationSource(code: code).name), detail: detail, enabled: enabled, checked: enabled)
        }
        choiceTrace("finestra\t" + mix.parts.map { part in
            let state = part.language.rawValue == target.rawValue ? "arrivo"
                : states[part.language] == .installed ? "installata" : states[part.language] == .supported ? "da scaricare" : "non traducibile"
            return "\(part.language.rawValue):\(state)"
        }.joined(separator: " "))
        let picked: [String]?
        if let answer {
            picked = answer == "annulla" ? nil : answer == "tutto" ? others.map(\.rawValue) : answer.split(separator: ",").map(String.init)
        } else {
            picked = await MainActor.run {
                let (alert, list) = Notice.languageChoiceAlert(of: name, into: target.name, rows: rows)
                #if DEBUG
                if let clicks = ProcessInfo.processInfo.environment["RONDELLE_C4_CLICK"] {
                    list.clickLater(clicks, in: alert, picture: ProcessInfo.processInfo.environment["RONDELLE_C4_SHOT"])
                }
                #endif
                NSApp.activate(ignoringOtherApps: true)
                guard alert.runModal() == .alertFirstButtonReturn else { return nil }
                // «All» is all but the target, those macOS can't translate too: they are told about afterwards.
                return list.everything ? others.map(\.rawValue) : list.picked
            }
        }
        guard let picked else { throw CancellationError() }
        let wanted = others.filter { picked.contains($0.rawValue) }
        choiceTrace("scelte\t\(wanted.map(\.rawValue).joined(separator: ","))")
        guard !wanted.isEmpty else { throw CancellationError() }
        return wanted
    }

    /// «In «x.pdf» non ci sono parti in francese da tradurre in inglese»: what a shortcut names isn't in the file.
    private static func noParts(in name: String, given: Set<String>, to target: TranslateLanguage) -> Error {
        let names = given.sorted().map { TranslationSource(code: $0).name }.joined(separator: ", ")
        return OpError.unsupported(L("In «%@» non ci sono parti in %@ da tradurre in %@", name, names, target.name))
    }

    /// `scelta-lingue`: whether the window was asked, and what was picked (test builds).
    private static func choiceTrace(_ line: String) {
        #if DEBUG
        fputs("scelta-lingue\t\(line)\n", stderr)
        #endif
    }

    /// `texts`, each translated from its language (nil: as it is), one session for each language. A language whose
    /// translation fails (its download refused) leaves its texts as they are, and nil in `languages`, unless nothing
    /// could be translated.
    private static func translated(_ texts: [String], from languages: inout [TranslationSource?], of url: URL, to target: TranslateLanguage,
                                   left: inout LeftParts) async throws -> [String] {
        try checkLength(texts, of: url)
        var out = texts
        var errors: [Error] = []
        let groups = Dictionary(grouping: texts.indices.filter { languages[$0] != nil }, by: { languages[$0]! })
        for (source, indices) in groups.sorted(by: { $0.key.code < $1.key.code }) {
            do {
                let done = try await cached(indices.map { texts[$0] }, key: source.code + "\u{1F}") {
                    try await TranslationEngine.translate($0, from: source, to: target)
                }
                for (k, i) in indices.enumerated() { out[i] = done[k] }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                errors.append(error)
                left.add(source.name, to: error is LanguagesMissing ? \.missing : \.failed)
                for i in indices { languages[i] = nil }
            }
        }
        if let first = errors.first, errors.count == groups.count {
            if errors.allSatisfy({ $0 is LanguagesMissing }) { throw LanguagesMissing(sources: left.missing.joined(separator: ", "), target: target.name) }
            throw first
        }
        return out
    }

    /// A PDF's paragraphs without its layout: each from its language too, when the document has more than one.
    private static func translatedByLanguage(_ texts: [String], of url: URL, to target: TranslateLanguage, left: inout LeftParts) async throws -> [String] {
        let mix = SourceLanguages.off ? nil : SourceLanguages.mix(texts, pages: texts.map { _ in 0 })
        guard let mix, !mix.single else { return try await translated(texts, of: url, to: target, single: mix?.parts.first?.language) }
        var plan = try await plan(mix, of: url, to: target, left: &left)
        return try await translated(texts, from: &plan, of: url, to: target, left: &left)
    }

    /// What a translation left as it was, by reason, for the notice at the end: languages the system doesn't
    /// translate into the target, languages not on this Mac, translations that failed (each language once).
    private struct LeftParts {
        var cannot: [String] = []
        var missing: [String] = []
        var failed: [String] = []

        mutating func add(_ name: String, to list: WritableKeyPath<LeftParts, [String]>) {
            if !self[keyPath: list].contains(name) { self[keyPath: list].append(name) }
        }
    }

    /// After the translation: which parts stayed as they were, and why. A language not on this Mac adds the «i» with
    /// the steps to download it, and a button to its settings.
    private static func tell(_ left: LeftParts, about url: URL, in target: TranslateLanguage) async {
        var lines: [String] = []
        if !left.cannot.isEmpty {
            lines.append(L("Le parti in %@ sono rimaste come nell'originale.", left.cannot.joined(separator: ", "))
                + " " + LanguagesNotOffered.reason(left.cannot.count))
        }
        if !left.missing.isEmpty {
            lines.append(L("Le parti in %@ sono rimaste come nell'originale: la lingua non è scaricata su questo Mac.", left.missing.joined(separator: ", ")))
        }
        if !left.failed.isEmpty {
            lines.append(L("Le parti in %@ sono rimaste come nell'originale: la traduzione non è riuscita.", left.failed.joined(separator: ", ")))
        }
        guard !lines.isEmpty else { return }
        let text = lines.joined(separator: "\n")
        #if DEBUG
        fputs("avviso\t\(text.replacingOccurrences(of: "\n", with: " "))\n", stderr)
        #endif
        guard Prompts.allowed else { return }
        let title = L("Alcune parti di «%@» non sono tradotte", url.lastPathComponent)
        let download = !left.missing.isEmpty
        await MainActor.run {
            let alert = Notice.leftPartsAlert(title: title, text: text, download: download)
            NSApp.activate(ignoringOtherApps: true)
            LanguageDownloadHelp.answer(alert.runModal(), download: download)
        }
    }

    #if DEBUG
    /// `lingue-documento`: the document's languages; `lingua-blocco`: each text's, how sure, and where it comes from.
    private static func trace(_ mix: SourceLanguages.Mix, units: [[Int]], sources: [String], pageOf: [Int]) {
        guard ProcessInfo.processInfo.environment["RONDELLE_LAYOUT_TRACE"] != nil else { return }
        let parts = mix.parts.map { "\($0.language.rawValue)=\($0.letters) \(Int(($0.share * 100).rounded()))% p\(spans($0.pages))" }
        fputs("lingue-documento\t\(parts.joined(separator: "\t"))\n", stderr)
        for (u, d) in mix.decisions.enumerated() {
            let guess = d.guess.map { g in
                "\(g.rawValue) " + String(format: "%.2f", d.share) + (d.second.map { " \($0.rawValue) " + String(format: "%.2f", d.secondShare) } ?? "")
            } ?? "-"
            let text = String(sources[u].prefix(50)).replacingOccurrences(of: "\n", with: " ")
            fputs("lingua-blocco\tp\(pageOf[units[u][0]] + 1)\t\(d.letters)\t\(d.language?.rawValue ?? "-")\t\(d.origin.rawValue)\t\(guess)\t«\(text)»\n", stderr)
        }
    }

    /// «1-3,5»
    private static func spans(_ pages: [Int]) -> String {
        var out: [String] = []
        var start = pages.first ?? 0, last = start
        for p in pages.dropFirst() + [Int.max] {
            if p == last + 1 { last = p; continue }
            out.append(start == last ? "\(start)" : "\(start)-\(last)")
            start = p; last = p
        }
        return pages.isEmpty ? "" : out.joined(separator: ",")
    }
    #endif

    /// Where each block's translation has its links' texts (C1), for their annotations and their look. `landed` has the
    /// texts that didn't go to the translator, wherever they are now; the text of a link to a page is looked for.
    private static func linkPlaces(_ pages: [PDFLayoutTranslate.PageText], blocks: [PDFLayoutTranslate.Block], texts: [String], labels: [String?],
                                   fixed: [[Range<Int>]], landed: [[(block: Int, part: Int, range: Range<Int>)]], translations: [String]) -> [[PDFLinks.Place]] {
        let page = pages.enumerated().flatMap { p, text in text.blocks.map { _ in p } }
        return blocks.indices.map { i in
            var places: [PDFLinks.Place] = [], styled: [PDFLinks.Place] = []
            let shift = labels[i].map { $0.count + 1 } ?? 0
            for item in landed[i] {
                // The annotations (and the style) over the part, each on its share of it.
                let origin = blocks[item.block], part = fixed[item.block][item.part]
                let drop = origin.text.count - texts[item.block].count
                for span in origin.links where span.fixed {
                    let from = max(span.range.lowerBound - drop, part.lowerBound), to = min(span.range.upperBound - drop, part.upperBound)
                    guard from < to, to - part.lowerBound <= item.range.count else { continue }
                    let start = shift + item.range.lowerBound + from - part.lowerBound
                    places.append(.init(range: start..<start + to - from, link: span.link.map { (page[item.block], $0) }, fixed: true, style: span.style))
                }
            }
            // A caption's lines, each with its annotation: their text together.
            var loose: [(span: PDFLinks.Span, also: [Int])] = []
            for span in blocks[i].links.filter({ !$0.fixed && $0.link != nil }).sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
                let links = pages[page[i]].links
                if let last = loose.last, links[last.span.link!].target == links[span.link!].target, span.range.lowerBound <= last.span.range.upperBound + 2 {
                    loose[loose.count - 1].span.range = last.span.range.lowerBound..<max(last.span.range.upperBound, span.range.upperBound)
                    loose[loose.count - 1].span.rect = span.rect
                    loose[loose.count - 1].also.append(span.link!)
                } else { loose.append((span, [])) }
            }
            for (span, also) in loose {
                guard let link = span.link else { continue }
                let found = PDFLinks.place(span.range, of: blocks[i].text, in: translations[i])
                // A contents entry's link up to its page number, or on its title alone.
                let whole = found.whole && (blocks[i].leader.map { span.rect.maxX >= $0.end - 6 } ?? true)
                places.append(.init(range: found.range, link: (page[i], link), fixed: false, whole: whole, also: also.map { (page[i], $0) }))
            }
            // The parts in a style of their own (C2); first, so that a link's look stays its.
            if !blocks[i].keep, !pages[page[i]].picture {
                let fonts = pages[page[i]].fonts
                let parts = translations[i] == blocks[i].text ? (PDFLayoutTranslate.off(.unchanged) ? nil : StyledParts.asWritten(blocks[i], fonts: fonts))
                    : PDFLayoutTranslate.off(.styles) ? nil : StyledParts.places(blocks[i], translations[i], fonts: fonts)
                styled = (parts ?? []).filter { p in !places.contains { $0.fixed && $0.style != nil && $0.range.overlaps(p.range) } }
            }
            // One link over several lines (an annotation for each), or given twice: one, where its text is now.
            var result: [PDFLinks.Place] = []
            for place in places.sorted(by: { ($0.range.lowerBound, $1.range.upperBound) < ($1.range.lowerBound, $0.range.upperBound) }) {
                if let link = place.link, let k = result.indices.last, let last = result[k].link, result[k].fixed == place.fixed,
                   pages[last.page].links[last.index].target == pages[link.page].links[link.index].target,
                   place.range.lowerBound <= result[k].range.upperBound + 1 {
                    result[k].range = result[k].range.lowerBound..<max(result[k].range.upperBound, place.range.upperBound)
                    result[k].whole = result[k].whole || place.whole
                    result[k].also += [link] + place.also
                } else { result.append(place) }
            }
            return styled + result
        }
    }

    /// «Misura sul territorio» → «misura sul territorio»; an acronym («IA») stays.
    static func lowered(_ text: String) -> String {
        guard let i = text.firstIndex(where: \.isLetter), text[i].isUppercase else { return text }
        let after = text.index(after: i)
        if after < text.endIndex, text[after].isUppercase { return text }
        return text.replacingCharacters(in: i...i, with: text[i].lowercased())
    }

    /// The PDF's paragraphs: its own text if it has any, otherwise OCR of the pages (a scan).
    private static func pdfParagraphs(_ url: URL) throws -> [String] {
        guard let doc = PDFDocument(url: url) else { throw OpError.unreadable(url) }
        guard !doc.isLocked else { throw OpError.unsupported(L("PDF protetto da password")) }
        try PDFOps.confirmPages(doc.pageCount, of: url)
        try PDFTextScan.check(url)
        try PDFTextScan.warnHiddenTextOnce()
        var paragraphs: [String] = []
        for i in 0..<doc.pageCount {
            try PDFOps.checkCancelled()
            autoreleasepool {
                guard let text = doc.page(at: i)?.string else { return }
                paragraphs += reflow(text.components(separatedBy: .newlines), wrappedAtMost: .max).filter { !$0.isEmpty }
            }
        }
        if paragraphs.isEmpty, let cg = CGPDFDocument(url as CFURL), cg.numberOfPages > 0 {
            for i in 1...cg.numberOfPages {
                try PDFOps.checkCancelled()
                guard let page = cg.page(at: i), let image = PDFOps.render(page, dpi: 200) else { continue }
                let lines = try TextRecognition.lines(in: image).map(\.text)
                paragraphs += reflow(lines, wrappedAtMost: .max).filter { !$0.isEmpty }
            }
        }
        guard !paragraphs.isEmpty else { throw OpError.failed(L("nessun testo trovato")) }
        return paragraphs
    }

    /// Joins the lines a text was wrapped at (a PDF's, a mail-like TXT), because sentences cut in two translate badly.
    /// A line continues on the next if it nearly reaches the widest one, doesn't end a sentence and the next
    /// isn't a list item. Lines wider than `wrappedAtMost` mean the text isn't wrapped: nothing is joined.
    static func reflow(_ lines: [String], wrappedAtMost limit: Int) -> [String] {
        let widest = lines.map(\.count).max() ?? 0
        guard widest >= 40, widest <= limit else { return lines }
        var result: [String] = []
        var joining = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if joining, !trimmed.isEmpty, trimmed.prefixMatch(of: #/(?:[-*+•]|\d+[.)])\s/#) == nil, var last = result.popLast() {
                if last.hasSuffix("-"), trimmed.first?.isLowercase == true { last.removeLast() } else { last += " " }
                result.append(last + trimmed)
            } else {
                result.append(line)
            }
            let end = trimmed.last.map { ".:;!?»\"”)".contains($0) } ?? true
            joining = !trimmed.isEmpty && !end && Double(line.count) >= 0.75 * Double(widest)
        }
        return result
    }

    // MARK: Language

    /// `whole`: the document's texts the language is recognised from, when `texts` are only some of them. `single`: the
    /// one language a PDF's texts long enough to tell are in (C3), used where the vote over the whole text can't decide.
    private static func translated(_ texts: [String], of url: URL, to target: TranslateLanguage, whole: [String]? = nil,
                                   single: NLLanguage? = nil) async throws -> [String] {
        try checkLength(texts, of: url)
        let source = try await sourceLanguage(of: whole ?? texts, url: url, target: target, single: single)
        return try await TranslationEngine.translate(texts, from: source, to: target)
    }

    private static func checkLength(_ texts: [String], of url: URL) throws {
        let characters = texts.reduce(0) { $0 + $1.utf16.count }
        guard characters <= maxCharacters else {
            throw OpError.unsupported(L("«%@» è troppo lungo da tradurre (al massimo %@ caratteri)", url.lastPathComponent, maxCharacters))
        }
    }

    /// `translated`, in test builds through the file `RONDELLE_TRANSLATE_CACHE` names.
    private static func translatedOnce(_ texts: [String], of url: URL, to target: TranslateLanguage, whole: [String],
                                       single: NLLanguage? = nil) async throws -> [String] {
        try await cached(texts, key: "") { try await translated($0, of: url, to: target, whole: whole, single: single) }
    }

    /// `translate`, in test builds through the file `RONDELLE_TRANSLATE_CACHE` names; `key` tells the same text in two
    /// languages apart (C3: empty for a document in one language, so that the files of earlier rounds still serve).
    private static func cached(_ texts: [String], key: String, _ translate: ([String]) async throws -> [String]) async throws -> [String] {
        #if DEBUG
        // Layout rounds on the same documents: the translations kept in a file, so each round lays out the same text.
        if let path = ProcessInfo.processInfo.environment["RONDELLE_TRANSLATE_CACHE"] {
            let file = URL(fileURLWithPath: path)
            var cache = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: file))) ?? [:]
            let missing = Array(Set(texts.filter { cache[key + $0] == nil }))
            if !missing.isEmpty {
                for (source, result) in zip(missing, try await translate(missing)) { cache[key + source] = result }
                try JSONEncoder().encode(cache).write(to: file)
            }
            return texts.map { cache[key + $0] ?? $0 }
        }
        #endif
        return try await translate(texts)
    }

    enum Recognized: Equatable {
        case language(TranslateLanguage)
        /// Clearly another language: its name, and the language.
        case other(String, NLLanguage)
        /// Too little text, or a mix: `guess` is the most likely of the three.
        case unsure(guess: TranslateLanguage?)
    }

    /// Looks across all languages, not just the three: Spanish must not pass for Italian.
    /// The system's recognizer decides on the first hundred characters or so, whatever follows: an English title on an
    /// Italian text made it all English. So every part of the document votes, in proportion to its length.
    static func recognize(_ texts: [String]) -> Recognized {
        var parts: [(text: String, letters: Int)] = []
        var part = ""
        var letters = 0
        for text in texts {
            let count = text.reduce(0) { $0 + ($1.isLetter ? 1 : 0) }
            guard count > 0 else { continue }
            part += text + "\n"
            letters += count
            if letters >= 150 {
                parts.append((part, letters))
                part = ""
                letters = 0
            }
        }
        if letters > 0 { parts.append((part, letters)) }
        guard parts.reduce(0, { $0 + $1.letters }) >= 25 else {
            return .unsure(guess: nil)
        }
        // 300 parts, spread over the document, are plenty.
        let step = max(1, parts.count / 300)
        var votes: [NLLanguage: Double] = [:]
        let recognizer = NLLanguageRecognizer()
        for index in stride(from: 0, to: parts.count, by: step) {
            recognizer.reset()
            recognizer.processString(parts[index].text)
            for (language, share) in recognizer.languageHypotheses(withMaximum: 4) {
                votes[language, default: 0] += share * Double(parts[index].letters)
            }
        }
        let total = votes.values.reduce(0, +)
        let hypotheses = votes.mapValues { $0 / max(total, 1) }
        let guess = TranslateLanguage.allCases.filter { hypotheses[$0.recognized] != nil }
            .max { hypotheses[$0.recognized]! < hypotheses[$1.recognized]! }
        guard let best = hypotheses.max(by: { $0.value < $1.value }), best.value >= 0.75 else { return .unsure(guess: guess) }
        if let known = TranslateLanguage.allCases.first(where: { $0.recognized == best.key }) { return .language(known) }
        let name = Locale(identifier: Loc.languageCode).localizedString(forLanguageCode: best.key.rawValue) ?? best.key.rawValue
        return .other(name, best.key)
    }

    /// `single` (a PDF's, C3): the language its texts long enough to tell are all in, if any.
    private static func sourceLanguage(of texts: [String], url: URL, target: TranslateLanguage, single: NLLanguage? = nil) async throws -> TranslationSource {
        guard texts.contains(where: { $0.contains(where: \.isLetter) }) else { throw OpError.failed(L("nessun testo trovato")) }
        let source: TranslationSource
        switch recognize(texts) {
        case .language(let language):
            source = language.source
        case .other(_, let language) where single == language:
            // A PDF in one language the system translates, though not one of the three (C3).
            source = TranslationSource(code: language.rawValue)
        case .other(let name, _):
            throw OpError.unsupported(L("«%@» sembra in %@: Rondelle traduce solo italiano, inglese e francese", url.lastPathComponent, name))
        case .unsure where single != nil:
            // Too mixed to vote, but every text long enough to tell is in one language (C3): nothing to ask.
            source = TranslationSource(code: single!.rawValue)
        case .unsure(let guess):
            guard Prompts.allowed else {
                throw OpError.failed(L("non riesco a riconoscere la lingua di «%@»", url.lastPathComponent))
            }
            let name = url.lastPathComponent
            let chosen = await MainActor.run { Notice.askLanguage(of: name, guess: guess ?? (target == .english ? .italian : .english)) }
            guard let chosen else { throw CancellationError() }
            source = chosen.source
        }
        guard source.code != target.rawValue else {
            throw OpError.unsupported(L("«%@» è già in %@", url.lastPathComponent, target.name))
        }
        // A file in one language a shortcut didn't name stays as it is (C4).
        if !LanguageChoice.off, let given = LanguageChoice.given, !LanguageChoice.names(given, source.code) {
            throw noParts(in: url.lastPathComponent, given: given, to: target)
        }
        return source
    }
}

extension Notice {
    /// When the language can't be recognized: which one is the file in? Nil if cancelled.
    static func askLanguage(of name: String, guess: TranslateLanguage) -> TranslateLanguage? {
        let alert = languageAlert(of: name, guess: guess)
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn, let menu = alert.accessoryView as? NSPopUpButton else { return nil }
        return TranslateLanguage.allCases[menu.indexOfSelectedItem]
    }

    static func languageAlert(of name: String, guess: TranslateLanguage) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = L("In che lingua è «%@»?", name)
        alert.informativeText = L("Rondelle non è riuscito a riconoscerla: c'è poco testo, o sono più lingue insieme.")
        alert.addButton(withTitle: L("Traduci"))
        alert.addButton(withTitle: L("Annulla"))
        let menu = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 200, height: 26))
        menu.addItems(withTitles: TranslateLanguage.allCases.map { $0.name.capitalized })
        menu.selectItem(at: TranslateLanguage.allCases.firstIndex(of: guess) ?? 0)
        alert.accessoryView = menu
        return alert
    }

    /// The notice after a translation that left some parts as they were; with a language not on this Mac, the «i»
    /// with the steps to download it and «Apri Lingua e zona».
    static func leftPartsAlert(title: String, text: String, download: Bool) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        if download { LanguageDownloadHelp.add(to: alert) }
        return alert
    }
}

/// A translation that needs a language this Mac hasn't downloaded (and nobody said yes to downloading it). Its alert
/// gets the «i» with the steps.
struct LanguagesMissing: LocalizedError {
    let sources: String
    let target: String

    var errorDescription: String? {
        OpError.failed(L("mancano le lingue %@ e %@: scaricale in Impostazioni di Sistema → Generali → Lingua e zona → Lingue per la traduzione",
                         sources, target)).errorDescription
    }
}

/// A translation from languages that macOS doesn't offer at all, not even to download: no «i», since there are no
/// steps to follow. The reason names no target language, so nobody thinks another target would work.
struct LanguagesNotOffered: LocalizedError {
    let sources: [String]

    var errorDescription: String? {
        L("Le parti da tradurre sono in %@.", sources.joined(separator: ", ")) + " " + Self.reason(sources.count)
    }

    /// Why parts in these languages stay as they were: said in the error and in the notice after a translation.
    static func reason(_ count: Int) -> String {
        count == 1 ? L("Rondelle traduce con le lingue di macOS, e questa lingua per ora non è tra quelle che si possono scaricare.")
            : L("Rondelle traduce con le lingue di macOS, e queste lingue per ora non sono tra quelle che si possono scaricare.")
    }
}

/// «ⓘ Come scaricare una lingua» under an alert's text: the steps to download a translation language, in a popover.
final class LanguageDownloadHelp: NSView {
    private let popover = NSPopover()
    private let button = NSButton()

    /// The «i», and «Apri Lingua e zona» as the alert's second button (a button inside a popover may not answer
    /// while the alert is modal).
    static func add(to alert: NSAlert) {
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: L("Apri Lingua e zona"))
        alert.accessoryView = LanguageDownloadHelp()
    }

    /// What the alert's answer asks for: the second button opens Language & Region in System Settings.
    static func answer(_ response: NSApplication.ModalResponse, download: Bool) {
        guard download, response == .alertSecondButtonReturn,
              let url = URL(string: "x-apple.systempreferences:com.apple.Localization-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    /// The popover's text.
    static func steps() -> NSView {
        let title = NSTextField(labelWithString: L("Scaricare una lingua per la traduzione"))
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        let body = NSTextField(wrappingLabelWithString: L("Rondelle traduce con il servizio di traduzione di macOS: ogni lingua va scaricata una volta sul Mac.\n\n1. Apri Impostazioni di Sistema → Generali → Lingua e zona (il pulsante «Apri Lingua e zona» ti porta lì).\n2. In fondo alla pagina, clicca «Lingue per la traduzione…».\n3. Accanto alla lingua che manca, clicca il pulsante per scaricarla (la nuvola con la freccia). Serve anche la lingua in cui traduci.\n4. Quando lo scaricamento è finito, rifai «Traduci» sul file."))
        body.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        body.preferredMaxLayoutWidth = 300
        let size = body.fittingSize
        let titleHeight = ceil(title.fittingSize.height)
        let view = NSView(frame: NSRect(x: 0, y: 0, width: size.width + 28, height: size.height + titleHeight + 32))
        title.frame = NSRect(x: 14, y: size.height + 18, width: size.width, height: titleHeight)
        body.frame = NSRect(x: 14, y: 12, width: size.width, height: size.height)
        view.addSubview(title)
        view.addSubview(body)
        return view
    }

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 300, height: 22))
        let help = L("Come scaricare una lingua")
        button.image = NSImage(systemSymbolName: "info.circle", accessibilityDescription: help)
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.contentTintColor = .controlAccentColor
        button.toolTip = help
        button.setAccessibilityLabel(help)
        button.target = self
        button.action = #selector(show)
        button.frame = NSRect(x: 0, y: 1, width: 20, height: 20)
        let caption = NSTextField(labelWithString: help)
        caption.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        caption.textColor = .controlAccentColor
        caption.frame = NSRect(x: 22, y: 2, width: 278, height: 17)
        caption.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(show)))
        let content = NSViewController()
        content.view = Self.steps()
        popover.contentViewController = content
        popover.behavior = .transient
        addSubview(button)
        addSubview(caption)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func show() {
        if popover.isShown { popover.close() } else { popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxX) }
    }
}

// MARK: - The system's translator

@available(macOS 15.0, *)
private enum TranslationEngine {
    /// What goes to the translator in one call: «Annulla» is checked between calls.
    private static let batchCharacters = 6_000
    private static let batchTexts = 40
    /// A paragraph longer than this goes sentence by sentence.
    private static let longestText = 4_000

    /// One translation per text, in the same order. Spaces around a text and texts without letters stay as they are.
    static func translate(_ texts: [String], from source: TranslationSource, to target: TranslateLanguage) async throws -> [String] {
        // Each text → its pieces (a long paragraph: several), each piece → one request.
        var pieces: [String] = []
        var owners: [Int] = []
        var output = texts
        for (i, text) in texts.enumerated() where text.contains(where: \.isLetter) {
            let core = text.trimmingCharacters(in: .whitespacesAndNewlines)
            for piece in split(core) {
                pieces.append(piece)
                owners.append(i)
            }
        }
        guard !pieces.isEmpty else { return output }
        // The same text once: a PDF's header and footer on every page, a form's labels. The translator takes as long
        // per character whatever is done (tried: several sessions at once, larger batches), so this is what saves time.
        var unique: [String] = []
        var slot: [String: Int] = [:]
        let order = pieces.map { piece -> Int in
            if let known = slot[piece] { return known }
            slot[piece] = unique.count
            unique.append(piece)
            return unique.count - 1
        }

        let status = try await self.status(from: source, to: target)
        guard status != .unsupported else {
            throw LanguagesNotOffered(sources: [source.name])
        }
        #if DEBUG
        let started = Date()
        defer {
            if ProcessInfo.processInfo.environment["RONDELLE_TRANSLATION_TRACE"] != nil {
                fputs(String(format: "traduzione: %d pezzi, %d diversi, %.2f s\n", pieces.count, unique.count, Date().timeIntervalSince(started)), stderr)
            }
        }
        #endif
        let translated: [String]
        if #available(macOS 26.0, *), status == .installed, !forceWindow {
            // Nothing to download: no window needed, and it also works where nobody can answer (Shortcuts).
            translated = try await withSecondAttempt {
                try await run(TranslationSession(installedSource: source.locale, target: target.locale), unique) { Task.isCancelled }
            }
        } else if Prompts.allowed || forceWindow {
            do {
                translated = try await TranslationHost.translate(unique, from: source, to: target)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // The download question answered «no»: the language is still not on this Mac.
                if (try? await self.status(from: source, to: target)) == .supported { throw LanguagesMissing(sources: source.name, target: target.name) }
                throw error
            }
        } else {
            throw LanguagesMissing(sources: source.name, target: target.name)
        }

        // Back together, with the spaces each text had around it.
        var joined: [Int: [String]] = [:]
        for (index, owner) in zip(order, owners) { joined[owner, default: []].append(translated[index]) }
        for (i, parts) in joined {
            let text = texts[i]
            let lead = text.prefix { $0.isWhitespace || $0.isNewline }
            let trail = String(text.reversed().prefix { $0.isWhitespace || $0.isNewline }.reversed())
            output[i] = String(lead) + parts.joined(separator: " ") + trail
        }
        return output
    }

    /// Whether the system translates from `source` to `target`, and whether both languages are on the Mac. Just after
    /// the system's service starts, an installed language can read as «to download» for a moment.
    static func status(from source: TranslationSource, to target: TranslateLanguage) async throws -> LanguageAvailability.Status {
        var status = await LanguageAvailability().status(from: source.locale, to: target.locale)
        for _ in 0..<3 where status == .supported {
            try await Task.sleep(nanoseconds: 700_000_000)
            status = await LanguageAvailability().status(from: source.locale, to: target.locale)
        }
        return status
    }

    #if DEBUG
    static let forceWindow = ProcessInfo.processInfo.environment["RONDELLE_TRANSLATION_WINDOW"] != nil
    #else
    static let forceWindow = false
    #endif

    /// Right after the system's service starts, the first request can fail: at most two attempts, each with a new
    /// session, then the error is reported.
    private static func withSecondAttempt(_ attempt: () async throws -> [String]) async throws -> [String] {
        for number in 1...2 {
            do {
                #if DEBUG
                if let failing = ProcessInfo.processInfo.environment["RONDELLE_TRANSLATION_FAIL"].flatMap({ Int($0) }), number <= failing {
                    throw OpError.failed("errore simulato")
                }
                #endif
                return try await attempt()
            } catch is CancellationError {
                throw CancellationError()
            } catch where number == 1 {
                #if DEBUG
                if ProcessInfo.processInfo.environment["RONDELLE_TRANSLATION_TRACE"] != nil { fputs("secondo tentativo: \(error.localizedDescription)\n", stderr) }
                #endif
                try await Task.sleep(nanoseconds: 1_000_000_000)
            } catch {
                let reason = error.localizedDescription.trimmingCharacters(in: CharacterSet(charactersIn: "."))
                throw OpError.failed(L("la traduzione non è riuscita (%@)", reason))
            }
        }
        throw OpError.failed(L("traduzione incompleta"))
    }

    /// Asks in batches; `cancelled` is looked at between them.
    static func run(_ session: TranslationSession, _ pieces: [String], cancelled: () -> Bool) async throws -> [String] {
        var result = [String?](repeating: nil, count: pieces.count)
        var start = 0
        while start < pieces.count {
            if cancelled() { throw CancellationError() }
            var end = start, size = 0
            while end < pieces.count, end - start < batchTexts, size + pieces[end].utf16.count <= batchCharacters || end == start {
                size += pieces[end].utf16.count
                end += 1
            }
            let requests = (start..<end).map { TranslationSession.Request(sourceText: pieces[$0], clientIdentifier: String($0)) }
            for response in try await session.translations(from: requests) {
                if let id = response.clientIdentifier.flatMap({ Int($0) }), result.indices.contains(id) { result[id] = response.targetText }
            }
            start = end
        }
        // A missing piece must not become a gap in the document nobody notices.
        let complete = result.compactMap { $0 }
        guard complete.count == pieces.count else { throw OpError.failed(L("traduzione incompleta")) }
        return complete
    }

    private static func split(_ text: String) -> [String] {
        guard text.utf16.count > longestText else { return [text] }
        var pieces: [String] = []
        var current = ""
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sentence, _, _, _ in
            guard let sentence else { return }
            if current.utf16.count + sentence.utf16.count > longestText, !current.isEmpty {
                pieces.append(current)
                current = ""
            }
            current += sentence
        }
        if !current.isEmpty { pieces.append(current) }
        return pieces.flatMap { piece -> [String] in
            // A «sentence» that long has no full stops: cut it, rather than ask the translator for all of it at once.
            guard piece.utf16.count > longestText else { return [piece.trimmingCharacters(in: .whitespacesAndNewlines)] }
            return stride(from: 0, to: piece.count, by: longestText).map {
                let from = piece.index(piece.startIndex, offsetBy: $0)
                return String(piece[from..<(piece.index(from, offsetBy: longestText, limitedBy: piece.endIndex) ?? piece.endIndex)])
            }
        }
    }
}

/// Before macOS 26, and when a language has to be downloaded, a translation session exists only inside a SwiftUI
/// view: a small window hosts it, and macOS shows its own download question there.
@available(macOS 15.0, *)
@MainActor
private enum TranslationHost {
    /// Resumes the job once: with the translation, the error, or «Annulla» from the progress card.
    private final class Outcome: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<[String], Error>?
        private var isCancelled = false
        var cancelled: Bool { lock.withLock { isCancelled } }

        func start(_ continuation: CheckedContinuation<[String], Error>) { lock.withLock { self.continuation = continuation } }

        func finish(_ result: Result<[String], Error>) {
            let waiting = lock.withLock { () -> CheckedContinuation<[String], Error>? in
                defer { continuation = nil }
                return continuation
            }
            waiting?.resume(with: result)
        }

        func cancel() {
            lock.withLock { isCancelled = true }
            finish(.failure(CancellationError()))
        }
    }

    private struct Host: View {
        let configuration: TranslationSession.Configuration
        let work: @Sendable (TranslationSession) async -> Void
        @State private var active: TranslationSession.Configuration?

        var body: some View {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(L("Traduzione in corso…"))
            }
            .frame(width: 280, height: 64)
            .translationTask(active) { session in await work(session) }
            .onAppear { active = configuration }
        }
    }

    static func translate(_ pieces: [String], from source: TranslationSource, to target: TranslateLanguage) async throws -> [String] {
        let outcome = Outcome()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 280, height: 64), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = L("Rondelle")
        window.level = .floating
        window.contentView = NSHostingView(rootView: Host(
            configuration: .init(source: source.locale, target: target.locale),
            work: { session in
                do {
                    try await session.prepareTranslation()   // the download question, if a language is missing
                    outcome.finish(.success(try await TranslationEngine.run(session, pieces) { outcome.cancelled }))
                } catch is CancellationError where !outcome.cancelled {
                    // Not the job's «Annulla»: the system's own (its download question closed), a failure for the job.
                    outcome.finish(.failure(OpError.failed(L("traduzione incompleta"))))
                } catch {
                    outcome.finish(.failure(error))
                }
            }))
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                outcome.start(continuation)
                if Task.isCancelled { outcome.cancel() }
            }
        } onCancel: {
            outcome.cancel()
        }
    }
}
