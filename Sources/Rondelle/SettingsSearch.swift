import AppKit
import SwiftUI

/// The Settings search field: what is typed, where it is found, and whether the found words are lit in the pane.
/// Everything a pane shows is searchable: its labels (`SettingsIndex`, checked against the source by
/// `--test-settings-search`), the pages of Conversioni, the table of Formati and the actions of every wheel.
@MainActor
final class SettingsSearch: ObservableObject {
    static let shared = SettingsSearch()

    /// Typing lights the found words again.
    @Published var query = "" {
        didSet { if query != oldValue, !lit { lit = true } }
    }
    /// The found words are highlighted: off after a click in the pane, on again with a click in the search field.
    @Published var lit = true

    private init() {
        #if DEBUG
        // Snapshots: RONDELLE_SETTINGS_SEARCH=gps draws Settings as after typing «gps».
        if let query = ProcessInfo.processInfo.environment["RONDELLE_SETTINGS_SEARCH"] { self.query = query }
        #endif
    }

    struct Hit {
        let pane: SettingsPane
        let text: String
        /// Conversioni: the page that shows it («general», «MP3»…).
        var page: String?
        /// Ruota: the kind of file (index in `WheelConfig.kinds`) and the wheel that show it.
        var kind: Int?
        var mode: WheelMode?
    }

    /// The words typed, without the ones too short to mean anything alone.
    var words: [String] { Self.words(of: query) }

    static func words(of query: String) -> [String] {
        query.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// Every word is in the text (upper or lower case, with or without accents).
    static func matches(_ words: [String], _ text: String) -> Bool {
        words.allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    /// Where the words are in the text, for the highlight. A single letter would light half the pane: two at least.
    static func ranges(of words: [String], in text: String) -> [Range<String.Index>] {
        var found: [Range<String.Index>] = []
        for word in words where word.count >= 2 {
            var from = text.startIndex
            while let range = text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive], range: from..<text.endIndex) {
                found.append(range)
                from = range.upperBound
            }
        }
        return found
    }

    /// The text with the found words on a pale yellow, while the highlight is on.
    func marked(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        guard lit else { return result }
        for range in Self.ranges(of: words, in: text) {
            guard let marked = Range(range, in: result) else { continue }
            result[marked].backgroundColor = Self.highlight
        }
        return result
    }

    /// Pale yellow, readable under dark and light text.
    static let highlight = Color(nsColor: .systemYellow).opacity(0.38)

    // MARK: Index

    private(set) lazy var index: [Hit] = Self.build()

    /// What the query finds in a pane (everything, with nothing typed).
    func hits(in pane: SettingsPane) -> [Hit] {
        let words = words
        return index.filter { $0.pane == pane && Self.matches(words, $0.text) }
    }

    func finds(_ pane: SettingsPane) -> Bool {
        words.isEmpty || index.contains { $0.pane == pane && Self.matches(words, $0.text) }
    }

    /// The first thing found in a pane that isn't the pane's own name: shown under it in the sidebar.
    func firstHit(in pane: SettingsPane) -> (text: String, others: Int)? {
        guard !words.isEmpty else { return nil }
        var seen = Set<String>()
        let texts = hits(in: pane).map(\.text).filter { $0 != pane.title && seen.insert($0).inserted }
        return texts.first.map { ($0, texts.count - 1) }
    }

    /// Conversioni: the page with the first thing found.
    var conversionsPage: String? {
        words.isEmpty ? nil : hits(in: .conversions).compactMap(\.page).first
    }

    /// Ruota: the kind of file and the wheel with the first action found.
    var wheelTarget: (kind: Int?, mode: WheelMode?)? {
        guard !words.isEmpty, let hit = hits(in: .wheel).first(where: { $0.kind != nil || $0.mode != nil }) else { return nil }
        return (hit.kind, hit.mode)
    }

    /// A label as the pane shows it, without the places of its values («Qualità %@%%» → «Qualità»).
    static func plain(_ key: String) -> String {
        L(key).replacingOccurrences(of: "%%", with: "%")
            .replacingOccurrences(of: #"%(\d\$)?@"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    private static func build() -> [Hit] {
        var hits: [Hit] = []
        for pane in SettingsPane.allCases {
            hits.append(Hit(pane: pane, text: pane.title))
            for key in SettingsIndex.labels[pane] ?? [] {
                var hit = Hit(pane: pane, text: plain(key))
                if pane == .conversions { hit.page = SettingsIndex.pages[key] ?? "general" }
                hits.append(hit)
            }
        }
        // The choices of the menus, which the panes take from the settings themselves.
        let appearance = WheelShape.allCases.map(\.label) + WheelTheme.allCases.map(\.label) + HapticStrength.allCases.map(\.label)
        hits += appearance.map { Hit(pane: .appearance, text: $0) }
        let behaviour = KeyCombo.all.map(\.label) + CompletionStyle.allCases.map(\.label) + ["Italiano", "English", "Français"]
        hits += behaviour.map { Hit(pane: .behaviour, text: $0) }
        // Conversioni: one page per format.
        for group in FormatSettings.groups {
            hits.append(Hit(pane: .conversions, text: L(group.title), page: group.formats.first))
            hits += group.formats.map { Hit(pane: .conversions, text: L($0), page: $0) }
        }
        // Formati: the tables, the formats they start from and the ones they arrive at.
        for table in FormatsPane.tables {
            hits.append(Hit(pane: .formats, text: L(table.title)))
            var seen = Set<String>()
            for ext in table.rows {
                let names = [ext, FileHints.name(ofExtension: ext)] + ActionCatalog.convertTargets(forExtension: ext)
                hits += names.filter { seen.insert($0).inserted }.map { Hit(pane: .formats, text: $0) }
            }
        }
        // Ruota: every action of every wheel, with the kind of file and the wheel that show it.
        hits += WheelStyle.allCases.flatMap { [$0.label, $0.detail] }.map { Hit(pane: .wheel, text: $0, mode: .tools) }
        for (index, kind) in WheelConfig.kinds.enumerated() {
            hits.append(Hit(pane: .wheel, text: kind.label, kind: index))
            for mode in [WheelMode.convert, .tools] {
                hits += ActionCatalog.allActions(for: kind.kind, mode: mode).map {
                    Hit(pane: .wheel, text: $0.title, kind: index, mode: mode)
                }
            }
        }
        hits += ActionCatalog.allActions(for: .image, mode: .share).map { Hit(pane: .wheel, text: $0.title, mode: .share) }
        return hits
    }

    // MARK: Scrolling

    /// How far down its pane the first found label is, from 0 (top) to 1 (bottom): its place among the pane's labels.
    func depth(in pane: SettingsPane) -> Double? {
        let words = words
        guard !words.isEmpty, let keys = SettingsIndex.labels[pane], keys.count > 1,
              let place = keys.firstIndex(where: { Self.matches(words, Self.plain($0)) }) else { return nil }
        return Double(place) / Double(keys.count - 1)
    }

    private var revealing = 0
    /// Where the pane was scrolled to by the last `reveal` (for the tests).
    private(set) var revealed: CGFloat?

    /// Scrolls the pane to the first found label, once SwiftUI has drawn it. The panes are forms without an address
    /// for each row: the place comes from the label's position in the pane, close enough to bring it into view.
    /// Conversioni, Ruota and Formati show what was found by themselves (page, wheel, table).
    func reveal(in pane: SettingsPane, of window: NSWindow) {
        revealing += 1
        let token = revealing
        guard ![.conversions, .wheel, .formats].contains(pane), depth(in: pane) != nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak window] in
            MainActor.assumeIsolated {
                let search = SettingsSearch.shared
                guard token == search.revealing, let window, let depth = search.depth(in: pane),
                      let scroll = Self.paneScroll(in: window), let document = scroll.documentView else { return }
                let clip = scroll.contentView
                let room = document.frame.height - clip.bounds.height
                guard room > 1 else { return }
                let top = min(max(depth * document.frame.height - clip.bounds.height / 3, 0), room)
                let y = document.isFlipped ? top : room - top
                search.revealed = top
                if Motion.enabled {
                    NSAnimationContext.runAnimationGroup { context in
                        context.duration = Motion.standard
                        context.timingFunction = Motion.move
                        clip.animator().setBoundsOrigin(NSPoint(x: clip.bounds.minX, y: y))
                    }
                } else {
                    clip.setBoundsOrigin(NSPoint(x: clip.bounds.minX, y: y))
                }
                scroll.reflectScrolledClipView(clip)
            }
        }
    }

    /// The pane's own scroll view: the tallest one to the right of the sidebar.
    private static func paneScroll(in window: NSWindow) -> NSScrollView? {
        var found: [NSScrollView] = []
        func look(_ view: NSView) {
            if let scroll = view as? NSScrollView, scroll.convert(scroll.bounds, to: nil).minX >= SettingsWindow.sidebarWidth - 1 {
                found.append(scroll)
            }
            view.subviews.forEach(look)
        }
        if let content = window.contentView { look(content) }
        return found.max { $0.frame.height * $0.frame.width < $1.frame.height * $1.frame.width }
    }

    // MARK: Clicks

    private var monitor: Any?

    /// A click in the pane puts the highlight out; a click in the search field lights it again.
    func follow(_ window: NSWindow) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak window] event in
            MainActor.assumeIsolated {
                guard let window, event.window === window else { return }
                let sidebar = SettingsWindow.shared.sidebar.shown && event.locationInWindow.x < SettingsWindow.sidebarWidth
                if !sidebar {
                    SettingsSearch.shared.clicked(inSearchField: false)
                } else {
                    // The field takes the keyboard with this click: look once it has.
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            if (window.firstResponder as? NSText)?.isFieldEditor == true {
                                SettingsSearch.shared.clicked(inSearchField: true)
                            }
                        }
                    }
                }
            }
            return event
        }
    }

    func clicked(inSearchField field: Bool) {
        if lit != field { lit = field }
    }
}

/// A label of Settings, with the words found by the search highlighted: `HL` takes the Italian original as `L`
/// does, `HT` a text that is already in the Mac's language. A view that uses them observes `SettingsSearch.shared`.
@MainActor func HT(_ text: String) -> LocalizedStringKey {
    "\(SettingsSearch.shared.marked(text))"
}

@MainActor func HL(_ key: String) -> LocalizedStringKey {
    HT(L(key))
}

@MainActor func HL(_ key: String, _ values: CustomStringConvertible...) -> LocalizedStringKey {
    HT(String(format: L(key), arguments: values.map { $0.description as NSString }))
}
