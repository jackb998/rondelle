import AppKit
import NaturalLanguage

/// «Traduci» on a PDF in more than one language (C4): which of its languages are translated. In the app a window asks,
/// when more than one language could be translated; without anybody to ask (Shortcuts, the command line) it is all
/// that isn't already in the target language (D4), or the languages a shortcut's «Lingue da tradurre» names. The parts
/// left out stay as in the original, where they were and as they looked.
enum LanguageChoice {
    /// Switched off with `RONDELLE_C4_OFF` (test builds only): no window and no parameter, as before C4.
    static let off: Bool = {
        #if DEBUG
        return ProcessInfo.processInfo.environment["RONDELLE_C4_OFF"] != nil
        #else
        return false
        #endif
    }()

    /// The languages a shortcut or the command line names, as language codes («de», «zh»); nil: all that isn't already
    /// in the target language (D4).
    @TaskLocal static var given: Set<String>?

    /// Words read from a parameter at most: a list of languages is short, the text is the user's.
    static let maxWords = 64

    /// «de, es», «tedesco; spagnolo», «German»: the language codes named. Empty, «tutto», «all» or «tout»: nil (D4).
    /// A word that names no language is refused, so that a typo doesn't quietly leave everything as it is.
    static func codes(in text: String) throws -> Set<String>? {
        let words = text.split(whereSeparator: { ",;/\n".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty }
        guard words.count <= maxWords else { throw OpError.unsupported(L("Troppe lingue: al massimo %@", maxWords)) }
        if words.isEmpty || words.allSatisfy({ ["tutto", "tutte", "all", "tout", "toutes"].contains($0) }) { return nil }
        var codes = Set<String>()
        for word in words {
            guard let code = code(of: word) else {
                throw OpError.unsupported(L("«%@» non è una lingua: scrivi per esempio «tedesco, spagnolo» oppure «de, es»", String(word.prefix(40))))
            }
            codes.insert(code)
        }
        return codes
    }

    /// Whether `given` names `language` (a recognizer's code: «de», «zh-Hans»).
    static func names(_ given: Set<String>, _ language: String) -> Bool { given.contains(base(language)) }

    /// «zh-Hans» → «zh».
    static func base(_ code: String) -> String {
        (Locale.Language(identifier: code).languageCode?.identifier ?? code).lowercased()
    }

    /// A word's language code: a code itself («de», «pt-BR»), or a language's name in Italian, English, French or the
    /// app's language. The names come from the system, not from a list here.
    private static func code(of word: String) -> String? {
        let known = Set(Locale.LanguageCode.isoLanguageCodes.map { $0.identifier.lowercased() })
        let asCode = base(word)
        if word.count <= 8, word.allSatisfy({ $0.isLetter || $0 == "-" || $0 == "_" }), known.contains(asCode) { return asCode }
        return byName[word]
    }

    private static let byName: [String: String] = {
        var names: [String: String] = [:]
        for locale in Set([Loc.languageCode, "it", "en", "fr"]).map({ Locale(identifier: $0) }) {
            for code in Locale.LanguageCode.isoLanguageCodes {
                guard let name = locale.localizedString(forLanguageCode: code.identifier)?.lowercased(), names[name] == nil else { continue }
                names[name] = code.identifier.lowercased()
            }
        }
        return names
    }()

    /// «1–3, 5, 8»; past five spans, «…».
    static func pages(_ pages: [Int]) -> String {
        var spans: [String] = []
        var start = pages.first ?? 0, last = start
        for p in pages.dropFirst() + [Int.max] {
            if p == last + 1 { last = p; continue }
            spans.append(start == last ? "\(start)" : "\(start)–\(last)")
            start = p; last = p
        }
        return spans.prefix(5).joined(separator: ", ") + (spans.count > 5 ? "…" : "")
    }

    /// A language's name as a row's title: «Cinese semplificato», not «Cinese Semplificato».
    static func title(_ name: String) -> String { name.prefix(1).uppercased() + name.dropFirst() }

    /// «34% del testo · pagine 1–2».
    static func detail(share: Double, pages: [Int]) -> String {
        let percent = share < 0.005 ? "<1%" : "\(Int((share * 100).rounded()))%"
        return pages.count == 1 ? L("%@ del testo · pagina %@", percent, self.pages(pages))
                                : L("%@ del testo · pagine %@", percent, self.pages(pages))
    }
}

/// The languages to choose from, under an alert's text: «all» or «only», with a box for each language (C4), or one
/// language out of a list (`single`; for choosing the language to translate into). Rows that can't be picked are shown
/// greyed, with why.
final class LanguageList: NSView {
    struct Row {
        var code: String
        var name: String
        /// Under the name: the language's share and pages, and why it can't be picked, if so.
        var detail: String
        var enabled = true
        var checked = true
    }

    let rows: [Row]
    private var boxes: [NSButton] = []
    private var all: NSButton?
    private var only: NSButton?
    private let single: Bool
    /// Called when what is picked changes: the alert's first button is enabled only when something is.
    var changed: ((LanguageList) -> Void)?

    /// `allTitle`: the «all» choice above the boxes (nil: the boxes alone). `single`: one row at most, as radio buttons.
    init(rows: [Row], allTitle: String?, onlyTitle: String = L("Solo:"), single: Bool = false) {
        self.rows = rows
        self.single = single
        super.init(frame: .zero)
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        var indent: CGFloat = 0
        if let allTitle, !single {
            let all = NSButton(radioButtonWithTitle: allTitle, target: self, action: #selector(pickAll))
            let only = NSButton(radioButtonWithTitle: onlyTitle, target: self, action: #selector(pickOnly))
            all.state = .on
            stack.addArrangedSubview(all)
            stack.addArrangedSubview(only)
            self.all = all
            self.only = only
            indent = 20
        }
        for (k, row) in rows.enumerated() {
            let box = single ? NSButton(radioButtonWithTitle: row.name, target: self, action: #selector(toggled(_:)))
                             : NSButton(checkboxWithTitle: row.name, target: self, action: #selector(toggled(_:)))
            box.tag = k
            box.isEnabled = row.enabled
            box.state = row.enabled && row.checked ? .on : .off
            let detail = NSTextField(labelWithString: row.detail)
            detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            detail.textColor = .secondaryLabelColor
            // The detail under the box's title, each row indented under «only»: insets, no constraints of our own.
            let under = NSStackView(views: [detail])
            under.edgeInsets = NSEdgeInsets(top: 0, left: 18, bottom: 0, right: 0)
            let item = NSStackView(views: [box, under])
            item.orientation = .vertical
            item.alignment = .leading
            item.spacing = 1
            item.edgeInsets = NSEdgeInsets(top: 0, left: indent, bottom: 0, right: 0)
            stack.addArrangedSubview(item)
            boxes.append(box)
        }
        if single, let first = boxes.firstIndex(where: { $0.state == .on }) {
            for (k, box) in boxes.enumerated() where k != first { box.state = .off }
        }
        stack.layoutSubtreeIfNeeded()
        let size = stack.fittingSize
        // A long list (every language the system translates) scrolls.
        let height = min(size.height, 320)
        let width = max(size.width, 300)
        frame = NSRect(x: 0, y: 0, width: width + (height < size.height ? 16 : 0), height: height)
        if height < size.height {
            let scroll = NSScrollView(frame: bounds)
            scroll.hasVerticalScroller = true
            scroll.drawsBackground = false
            stack.frame = NSRect(x: 0, y: 0, width: width, height: size.height)
            let flipped = FlippedView(frame: stack.frame)
            flipped.addSubview(stack)
            scroll.documentView = flipped
            addSubview(scroll)
        } else {
            stack.frame = NSRect(x: 0, y: 0, width: width, height: size.height)
            addSubview(stack)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// «All» chosen (and the boxes not since touched).
    var everything: Bool { all?.state == .on }

    /// The codes of the rows picked.
    var picked: [String] { boxes.indices.filter { boxes[$0].state == .on && rows[$0].enabled }.map { rows[$0].code } }

    /// Whether the window can be answered: «all», or at least one row.
    var answerable: Bool { everything || !picked.isEmpty }

    @objc private func pickAll() {
        all?.state = .on
        only?.state = .off
        for (k, box) in boxes.enumerated() where rows[k].enabled { box.state = .on }
        changed?(self)
    }

    @objc private func pickOnly() {
        all?.state = .off
        only?.state = .on
        changed?(self)
    }

    /// A box touched: «only» those ticked. A radio row: that one alone.
    @objc private func toggled(_ sender: NSButton) {
        if single {
            for box in boxes where box !== sender { box.state = .off }
            sender.state = .on
        } else if all != nil {
            all?.state = .off
            only?.state = .on
        }
        changed?(self)
    }

    /// For tests: a click on row `k`, or on «all» / «only».
    func click(row k: Int) { boxes[k].performClick(nil) }
    func clickAll() { all?.performClick(nil) }
    func clickOnly() { only?.performClick(nil) }

    private final class FlippedView: NSView { override var isFlipped: Bool { true } }
}

#if DEBUG
extension LanguageList {
    /// Test builds: clicks in the real window once it is up (RONDELLE_C4_CLICK, e.g. «2,4» rows, «tutto», «solo»), a
    /// picture of it then, and «Traduci» (or «Annulla», when the list ends with «annulla»).
    func clickLater(_ clicks: String, in alert: NSAlert, picture: String?) {
        let timer = Timer(timeInterval: 1, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                var cancel = false
                for click in clicks.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) {
                    switch click {
                    case "tutto": self.clickAll()
                    case "solo": self.clickOnly()
                    case "annulla": cancel = true
                    default: if let k = Int(click), self.rows.indices.contains(k) { self.click(row: k) }
                    }
                }
                if let picture, let frame = alert.window.contentView?.superview, let rep = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) {
                    frame.cacheDisplay(in: frame.bounds, to: rep)
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: picture))
                }
                fputs("scelta-lingue\tclic\t\(self.everything ? "tutto" : "solo") \(self.picked.joined(separator: ",")) traduci=\(alert.buttons[0].isEnabled ? 1 : 0)\n", stderr)
                alert.buttons[cancel ? 1 : 0].performClick(nil)
            }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
    }
}
#endif

extension Notice {
    /// The window of C4: which of a PDF's languages to translate into `target`. `rows`: the document's languages.
    static func languageChoiceAlert(of name: String, into target: String, rows: [LanguageList.Row]) -> (NSAlert, LanguageList) {
        let alert = NSAlert()
        alert.messageText = L("Quali parti di «%@» traduco in %@?", name, target)
        alert.informativeText = L("Il PDF è scritto in più lingue. Le parti che non scegli restano come nell'originale.")
        alert.addButton(withTitle: L("Traduci"))
        alert.addButton(withTitle: L("Annulla"))
        let list = LanguageList(rows: rows, allTitle: L("Tutto ciò che non è già in %@", target))
        list.changed = { [weak alert] list in alert?.buttons.first?.isEnabled = list.answerable }
        alert.accessoryView = list
        return (alert, list)
    }
}
