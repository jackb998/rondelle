import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// All PDFKit work of the Merge window, off the main thread and one call at a time
/// (PDFDocument is not safe to use from several threads at once).
final class PDFStore: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Rondelle.PDFStore")
    private var documents: [URL: PDFDocument] = [:]

    private func onQueue<T>(_ work: @escaping () -> T) async -> T {
        await withCheckedContinuation { done in queue.async { done.resume(returning: work()) } }
    }

    /// Opens the PDFs; returns (url, page index) for every page — nil index for an image — and a warning.
    func open(_ urls: [URL], maxPages: Int) async -> (pages: [(URL, Int?)], warning: String?) {
        await onQueue {
            var pages: [(URL, Int?)] = []
            var warning: String?
            for url in urls {
                guard FileKind(url) == .pdf else { pages.append((url, nil)); continue }
                // Before any thumbnail is drawn: neither those nor saving can be stopped halfway.
                do { try PDFTextScan.checkForRewriting(url) } catch { warning = error.localizedDescription; continue }
                guard let doc = PDFDocument(url: url) else { warning = L("Impossibile leggere «%@»", url.lastPathComponent); continue }
                if doc.isLocked { warning = L("«%@» è protetto da password", url.lastPathComponent); continue }
                self.documents[url] = doc
                for i in 0..<doc.pageCount where pages.count < maxPages { pages.append((url, i)) }
            }
            if pages.count >= maxPages { warning = L("Mostrate le prime %@ pagine", maxPages) }
            return (pages, warning)
        }
    }

    func thumbnail(_ url: URL, page index: Int?) async -> NSImage? {
        guard let index else {
            return (try? LayoutRenderer.loadPhoto(url, maxPixel: 300)).map { NSImage(cgImage: $0.image, size: .zero) }
        }
        return await onQueue {
            self.documents[url]?.page(at: index)?.thumbnail(of: NSSize(width: 220, height: 220), for: .cropBox)
        }
    }
}

/// Merge several PDFs (and images) or reorganise one PDF: reorder, rotate and delete pages, then save, as one PDF or
/// («Più PDF», one PDF only) as several PDFs whose pages are picked by hand.
@MainActor
final class MergeModel: ObservableObject {
    struct Page: Identifiable, Equatable {
        let id = UUID()
        let url: URL
        /// nil for an image, which becomes one page.
        let index: Int?
        var rotation = 0

        var label: String {
            let name = url.deletingPathExtension().lastPathComponent
            return index.map { L("%@ · p. %@", name, $0 + 1) } ?? name
        }
    }

    /// One PDF of «Più PDF»: its pages (written in the grid's order), a colour and, after «Rinomina», a file name.
    /// A page can be in several of them.
    struct Part: Identifiable, Equatable {
        let id = UUID()
        let color: Int
        var name = ""
        var pages = Set<UUID>()
    }

    static let maxPages = 2000
    /// System colours: they follow light and dark by themselves.
    static let partColors: [Color] = [.blue, .orange, .green, .pink, .purple, .teal, .yellow, .red, .mint, .indigo]

    let sources: [URL]
    @Published var pages: [Page] = []
    @Published var name: String
    @Published var dragging: Page?
    @Published private(set) var warning: String?
    @Published private(set) var loading = true
    @Published private(set) var thumbnails: [UUID: NSImage] = [:]

    /// «Più PDF»: the window opens on «Un PDF», as before; the first switch brings an empty «PDF 1», active.
    @Published var splitting = false {
        didSet { if splitting, parts.isEmpty { addPart() } }
    }
    @Published private(set) var parts: [Part] = []
    @Published var activePart: UUID?
    /// Pages chosen with ⌘/⇧-click, dragged together onto a PDF's tab.
    @Published private(set) var selection = Set<UUID>()
    @Published var fillText = ""
    @Published private(set) var fillError: String?
    private var anchor: UUID?
    private var nextColor = 0

    /// Help for «Più PDF»: in «Un PDF» a line points to it until it is closed; in «Più PDF» three steps explain it until
    /// the first page goes into a PDF. Both are remembered, so they show once. Tests and snapshots swap `defaults`.
    static var defaults = UserDefaults.standard
    static let tipKey = "MergeSplitTipHidden", guideKey = "MergeSplitGuideDone"
    @Published var tipHidden = MergeModel.defaults.bool(forKey: MergeModel.tipKey) {
        didSet { Self.defaults.set(tipHidden, forKey: Self.tipKey) }
    }
    @Published var guideDone = MergeModel.defaults.bool(forKey: MergeModel.guideKey) {
        didSet { Self.defaults.set(guideDone, forKey: Self.guideKey) }
    }
    var showsTip: Bool { canSplit && !splitting && !tipHidden && !loading }
    var showsGuide: Bool { splitting && !guideDone }
    private func placed() { if !guideDone { guideDone = true } }

    private let store = PDFStore()
    private var requested = Set<UUID>()

    init(urls: [URL]) {
        sources = FileNaming.sortedNaturally(urls)
        // Named after the first PDF (not a photo that sorts earlier).
        let named = sources.first { FileKind($0) == .pdf } ?? sources.first
        let first = named?.deletingPathExtension().lastPathComponent ?? L("Documento")
        name = sources.count == 1 ? L("%@ (riorganizzato)", first) : L("%@ (unito)", first)
    }

    /// «Più PDF» only for one PDF: with several files the window merges them, as always.
    var canSplit: Bool { sources.count == 1 && FileKind(sources[0]) == .pdf }

    /// B3: the PDFs are opened in the background; the window shows a spinner meanwhile.
    func load() async {
        let (found, warning) = await store.open(sources, maxPages: Self.maxPages)
        pages = found.map { Page(url: $0.0, index: $0.1) }
        self.warning = warning
        loading = false
        #if DEBUG
        // Snapshots: RONDELLE_MERGE_FILL="1-4; 4-7" opens «Più PDF» filled with that choice.
        if let choice = ProcessInfo.processInfo.environment["RONDELLE_MERGE_FILL"], canSplit {
            splitting = true
            fillText = choice
            fill()
        }
        // Snapshots: RONDELLE_MERGE_SPLIT=1 opens «Più PDF» empty, with its three steps.
        if ProcessInfo.processInfo.environment["RONDELLE_MERGE_SPLIT"] == "1", canSplit { splitting = true }
        #endif
    }

    /// Asks for a page's thumbnail; it's drawn in the background and shows up when ready.
    func requestThumbnail(_ page: Page) {
        guard requested.insert(page.id).inserted else { return }
        Task {
            let image = await store.thumbnail(page.url, page: page.index)
            thumbnails[page.id] = image
        }
    }

    func rotate(_ page: Page) {
        guard let i = pages.firstIndex(of: page) else { return }
        pages[i].rotation = (pages[i].rotation + 90) % 360
    }

    func remove(_ page: Page) {
        pages.removeAll { $0 == page }
        selection.remove(page.id)
    }
    func reverse() { pages.reverse() }

    /// Moves `dragging` to where `target` is.
    func move(onto target: Page) {
        guard let dragging, dragging != target,
              let from = pages.firstIndex(of: dragging), let to = pages.firstIndex(of: target) else { return }
        withAnimation(Motion.swiftUIQuick) {
            pages.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
        }
    }

    func save() throws -> URL {
        let out = FileNaming.unique(FileNaming.directory(for: sources[0]).appendingPathComponent(PDFOps.fileBase(name) + ".pdf"))
        try PDFOps.assemble(pages.map { PDFOps.PageRef(url: $0.url, page: $0.index, rotation: $0.rotation) }, to: out)
        return out
    }

    // MARK: Più PDF

    var activePDF: Part? { parts.first { $0.id == activePart } }
    var filledParts: [Part] { parts.filter { pageCount(of: $0) > 0 } }

    func color(of part: Part) -> Color { Self.partColors[part.color % Self.partColors.count] }
    func number(of part: Part) -> Int { (parts.firstIndex { $0.id == part.id } ?? 0) + 1 }
    func title(of part: Part) -> String { part.name.isEmpty ? L("PDF %@", number(of: part)) : part.name }
    /// Pages deleted from the grid don't count (and aren't written).
    func pageCount(of part: Part) -> Int { pages.filter { part.pages.contains($0.id) }.count }
    func parts(containing page: Page) -> [Part] { parts.filter { $0.pages.contains(page.id) } }
    func isSelected(_ page: Page) -> Bool { selection.contains(page.id) }

    /// Pages in no PDF: they're left out when saving.
    var unplacedCount: Int {
        let placed = parts.reduce(into: Set<UUID>()) { $0.formUnion($1.pages) }
        return pages.filter { !placed.contains($0.id) }.count
    }

    func addPart() {
        let part = Part(color: nextColor)
        nextColor += 1
        parts.append(part)
        activePart = part.id
    }

    /// A click on a thumbnail: puts the page in the active PDF or takes it out. ⌘-click adds it to (or drops it from)
    /// the pages chosen for dragging, ⇧-click chooses every page from the last one clicked.
    func click(_ page: Page, modifiers: NSEvent.ModifierFlags) {
        guard splitting else { return }
        if modifiers.contains(.command) {
            if !selection.insert(page.id).inserted { selection.remove(page.id) }
            anchor = page.id
        } else if modifiers.contains(.shift), let anchor,
                  let a = pages.firstIndex(where: { $0.id == anchor }), let b = pages.firstIndex(of: page) {
            selection = Set(pages[min(a, b)...max(a, b)].map(\.id))
        } else {
            selection = []
            anchor = page.id
            toggle(page)
        }
    }

    func toggle(_ page: Page) {
        if activePDF == nil {
            if parts.isEmpty { addPart() } else { activePart = parts[0].id }
        }
        guard let i = parts.firstIndex(where: { $0.id == activePart }) else { return }
        if parts[i].pages.remove(page.id) == nil { parts[i].pages.insert(page.id); placed() }
    }

    /// A drop on a PDF's tab: the dragged page, or all the chosen pages when it is one of them, go into that PDF.
    func dropDragged(on part: Part) {
        guard let dragging else { return }
        add(selection.contains(dragging.id) ? selection : [dragging.id], to: part)
        self.dragging = nil
    }

    func add(_ ids: Set<UUID>, to part: Part) {
        guard let i = parts.firstIndex(where: { $0.id == part.id }) else { return }
        parts[i].pages.formUnion(ids)
        activePart = part.id
        if !ids.isEmpty { placed() }
    }

    func rename(_ part: Part, to name: String) {
        guard let i = parts.firstIndex(where: { $0.id == part.id }) else { return }
        parts[i].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func empty(_ part: Part) {
        guard let i = parts.firstIndex(where: { $0.id == part.id }) else { return }
        parts[i].pages = []
    }

    func removePart(_ part: Part) {
        parts.removeAll { $0.id == part.id }
        if activePart == part.id { activePart = parts.first?.id }
    }

    /// «Riempi»: the PDFs a typed choice means («2», «ogni 4», «1-3; 4-10», read as «Dividi in parti» reads it, over the
    /// pages as the grid shows them) replace the ones there, to be corrected by hand. A wrong one is explained under the field.
    func fill() {
        do {
            let groups = try PDFOps.partGroups(fillText, count: pages.count)
            parts = []
            nextColor = 0
            for group in groups {
                addPart()
                parts[parts.count - 1].pages = Set(group.map { pages[$0].id })
            }
            activePart = parts.first?.id
            fillError = nil
            placed()
        } catch {
            fillError = error.localizedDescription
        }
    }

    /// The PDFs as they'll be written: pages in the grid's order with their rotation, empty PDFs left out, the usual
    /// name «name - parte 2 (p. 6-10)» unless renamed.
    func outputParts() -> [PDFOps.OutputPart] {
        let base = sources[0].deletingPathExtension().lastPathComponent
        return filledParts.enumerated().map { k, part in
            let chosen = pages.filter { part.pages.contains($0.id) }
            return PDFOps.OutputPart(refs: chosen.map { PDFOps.PageRef(url: $0.url, page: $0.index, rotation: $0.rotation) },
                                     name: part.name.isEmpty ? PDFOps.partName(base, k + 1, chosen.compactMap(\.index)) : part.name)
        }
    }

    /// The folder «name (parti)» beside the original, which is never touched.
    func saveParts() throws -> URL {
        try PDFOps.writeParts(outputParts(), beside: sources[0])[0]
    }
}

struct MergeView: View {
    @StateObject var model: MergeModel
    @State private var hostView: NSView?
    @State private var showsHelp = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                if model.canSplit {
                    Text(L("Salva come:")).foregroundStyle(.secondary).fixedSize().padding(.top, 3)
                    Picker("", selection: $model.splitting) {
                        Text(L("Un PDF")).tag(false)
                        Text(L("Più PDF")).tag(true)
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    .help(L("Salva un PDF solo, o più PDF scegliendo le pagine di ognuno"))
                }
                if model.splitting {
                    FillField(model: model)
                } else {
                    TextField(L("Nome del file"), text: $model.name).textFieldStyle(.roundedBorder).frame(width: 280)
                    Text(".pdf").foregroundStyle(.secondary).padding(.top, 3)
                }
                Spacer()
                if model.splitting {
                    Button { showsHelp.toggle() } label: { Image(systemName: "info.circle") }
                        .rondelleButton()
                        .help(L("Come funziona Più PDF"))
                        .accessibilityLabel(L("Come funziona Più PDF"))
                        .popover(isPresented: $showsHelp, arrowEdge: .bottom) { SplitHelp().padding(16).frame(width: 340) }
                }
                // In «Più PDF» only its icon: «Riempi» and ⓘ need the room (French doesn't fit otherwise).
                Button { model.reverse() } label: {
                    if model.splitting { Image(systemName: "arrow.up.arrow.down") }
                    else { Label(L("Inverti ordine"), systemImage: "arrow.up.arrow.down") }
                }
                .rondelleButton().fixedSize()
                .help(L("Inverti ordine")).accessibilityLabel(L("Inverti ordine"))
                Text(L("%@ pagine", model.pages.count)).foregroundStyle(.secondary).monospacedDigit().fixedSize().padding(.top, 3)
            }
            .padding(12)
            if let warning = model.warning {
                Text(warning).font(.caption).foregroundStyle(.orange).padding(.bottom, 6)
            }
            Divider()
            if model.showsGuide, !model.loading {
                SplitGuide { showsHelp = true }.padding(.horizontal, 16).padding(.top, 12)
            }
            if model.loading {
                ProgressView(L("Lettura delle pagine…")).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 16)], spacing: 16) {
                    ForEach(model.pages) { page in
                        PageCell(model: model, page: page)
                            .opacity(model.dragging == page ? 0.4 : 1)
                            .onDrag {
                                model.dragging = page
                                return NSItemProvider(object: page.id.uuidString as NSString)
                            }
                            .onDrop(of: [.text], delegate: ReorderDelegate(model: model, target: page))
                    }
                }
                .padding(16)
            }
            }
            if model.showsTip {
                SplitTip { model.splitting = true } close: { model.tipHidden = true }
                    .padding(.horizontal, 16).padding(.bottom, 10)
            }
            if model.splitting {
                Divider()
                PartsBar(model: model)
            }
            Divider()
            HStack {
                Text(status).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(L("Annulla")) { ToolWindows.close(containing: hostView) }
                    .rondelleButton()
                if model.splitting {
                    // No Return shortcut here: Return in «Riempi» fills, it doesn't save.
                    Button(L("Salva %@ PDF", model.filledParts.count)) { save() }
                        .rondelleProminentButton()
                        .disabled(model.filledParts.isEmpty)
                } else {
                    Button(model.sources.count == 1 ? L("Salva PDF") : L("Unisci")) { save() }
                        .rondelleProminentButton()
                        .keyboardShortcut(.defaultAction)
                        .disabled(model.pages.isEmpty)
                }
            }
            .padding(12)
        }
        .frame(minWidth: 720, minHeight: 520)
        .background(WindowFinder(view: $hostView))
        .task { await model.load() }
    }

    private var status: String {
        guard model.splitting else { return L("Trascina le pagine per riordinarle.") }
        switch model.unplacedCount {
        case 0: return L("Ogni pagina è in un PDF")
        case 1: return L("1 pagina non è in nessun PDF")
        case let n: return L("%@ pagine non sono in nessun PDF", n)
        }
    }

    private func save() {
        do {
            let out = model.splitting ? try model.saveParts() : try model.save()
            JobHistory.record(model.sources.count == 1 ? L("Organizza") : L("Unisci"), outputs: [out])
            Settings.reveal([out])
            if Settings.playSound { NSSound(named: "Glass")?.play() }
            CompletionAnimation.play()
            ToolWindows.close(containing: hostView)
        } catch {
            Notice.show(title: L("PDF non salvato"), text: error.localizedDescription)
        }
    }
}

/// «Un PDF», one PDF open: a line under the pages points to «Più PDF», until it is closed for good.
private struct SplitTip: View {
    let open: () -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.on.doc")
            Text(L("Vuoi dividerlo in più file?"))
            Button(L("Passa a Più PDF"), action: open).buttonStyle(.link)
            Spacer()
            Button(action: close) { Image(systemName: "xmark") }.buttonStyle(.plain)
                .help(L("Non mostrarlo più")).accessibilityLabel(L("Non mostrarlo più"))
        }
        .font(.callout).foregroundStyle(Color.accentColor)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor.opacity(0.12)))
    }
}

/// «Più PDF» the first time: three steps over the grid, gone once a page is in a PDF; «Più trucchi» opens the ⓘ help.
private struct SplitGuide: View {
    let more: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            step(L("1. Scegli una scheda"), L("Ogni scheda in basso è un PDF."))
            step(L("2. Clicca le pagine"), L("Entrano nella scheda. Riclicca per toglierle."))
            VStack(alignment: .leading, spacing: 2) {
                Text(L("3. Salva")).fontWeight(.semibold)
                Text(L("Un file per ogni scheda.")).foregroundStyle(.secondary)
                Button(L("Più trucchi"), action: more).buttonStyle(.link)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(10)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.secondary.opacity(0.1)))
        }
        .fixedSize(horizontal: false, vertical: true)   // the three as tall as the tallest, no taller
        .font(.callout)
    }

    private func step(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).fontWeight(.semibold)
            Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(10)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.secondary.opacity(0.1)))
    }
}

/// The ⓘ of «Più PDF»: everything it can do, in plain words.
struct SplitHelp: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L("Più PDF: un file per ogni scheda")).font(.headline)
            ForEach([
                L("Clic su una pagina: entra nella scheda attiva. Riclicca per toglierla."),
                L("⌘ o ⇧-clic: scegli più pagine, poi trascinale su una scheda."),
                L("Una pagina può stare in più PDF: i pallini dicono in quali."),
                L("Clic destro su una scheda: Rinomina, Svuota, Togli."),
                L("«Riempi»: scrivi 2, ogni 4 o 1-3; 4-10 e le schede si preparano da sole."),
                L("Rotazione e ordine delle pagine valgono per tutti i PDF."),
                L("L'originale non viene mai toccato: i file vanno nella cartella «nome (parti)»."),
            ], id: \.self) { line in
                Text(line).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.callout)
    }
}

/// «Riempi»: a typed choice prepares the PDFs; a wrong one is explained right under the field.
private struct FillField: View {
    @ObservedObject var model: MergeModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                TextField(L("2, ogni 4 o 1-3; 4-10"), text: $model.fillText)
                    .textFieldStyle(.roundedBorder).frame(width: 190)
                    .onSubmit { model.fill() }
                Button(L("Riempi")) { model.fill() }
                    .rondelleButton()
                    .fixedSize()
                    .disabled(model.fillText.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .help(L("Prepara i PDF: 2 parti uguali, ogni 4 pagine, o 1-3; 4-10. Poi correggili a mano."))
            if let error = model.fillError {
                Text(error).font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true).frame(width: 300, alignment: .leading)
            }
        }
    }
}

/// The row of PDFs of «Più PDF»: a click makes one active, a drop of pages puts them in it, right-click to rename,
/// empty or remove it.
private struct PartsBar: View {
    @ObservedObject var model: MergeModel
    @State private var renaming: UUID?
    @State private var draft = ""
    @State private var targeted: UUID?
    @FocusState private var focused: Bool

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(model.parts) { part in tab(part) }
                Button { model.addPart() } label: { Label(L("Nuovo PDF"), systemImage: "plus") }
                    .rondelleButton()
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
        }
    }

    private func tab(_ part: MergeModel.Part) -> some View {
        let active = model.activePart == part.id
        let color = model.color(of: part)
        return HStack(spacing: 6) {
            Text("\(model.number(of: part))").font(.caption.weight(.bold)).foregroundStyle(.white)
                .frame(width: 18, height: 18).background(Circle().fill(color))
            if renaming == part.id {
                TextField(L("Nome del file"), text: $draft).textFieldStyle(.plain).frame(width: 150)
                    .focused($focused)
                    .onSubmit { commit(part) }
                    .onExitCommand { renaming = nil }
            } else {
                Text(model.title(of: part)).lineLimit(1).truncationMode(.middle).frame(maxWidth: 180)
            }
            if model.pageCount(of: part) == 0 {
                Text(L("Clicca le pagine per aggiungerle")).foregroundStyle(.secondary)
            } else {
                Text(L("%@ pag.", model.pageCount(of: part))).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .font(.callout)
        .padding(.leading, 6).padding(.trailing, 10).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(color.opacity(active || targeted == part.id ? 0.24 : 0.10)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .strokeBorder(active ? Color.accentColor : color.opacity(0.35), lineWidth: active ? 2 : 1))
        .contentShape(Rectangle())
        .onTapGesture { model.activePart = part.id }
        .onDrop(of: [.text], isTargeted: Binding(get: { targeted == part.id },
                                                 set: { targeted = $0 ? part.id : (targeted == part.id ? nil : targeted) })) { _ in
            model.dropDragged(on: part)
            return true
        }
        .contextMenu {
            Button(L("Rinomina")) {
                draft = part.name
                renaming = part.id
                DispatchQueue.main.async { focused = true }
            }
            Button(L("Svuota")) { model.empty(part) }
            Divider()
            Button(L("Togli")) { model.removePart(part) }
        }
        .onChange(of: focused) { now in if !now, renaming == part.id { commit(part) } }
        .help(L("Clic: le pagine che clicchi vanno in questo PDF. Clic destro: rinomina, svuota, togli."))
    }

    private func commit(_ part: MergeModel.Part) {
        model.rename(part, to: draft)
        renaming = nil
    }
}

private struct PageCell: View {
    @ObservedObject var model: MergeModel
    let page: MergeModel.Page

    var body: some View {
        let inActive = model.splitting && model.activePDF?.pages.contains(page.id) == true
        let activeColor = model.activePDF.map(model.color(of:)) ?? .accentColor
        VStack(spacing: 6) {
            Group {
                if let image = model.thumbnails[page.id] {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                        .overlay(RoundedRectangle(cornerRadius: 3).stroke(activeColor, lineWidth: 3).padding(-4).opacity(inActive ? 1 : 0))
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .task { model.requestThumbnail(page) }
            .rotationEffect(.degrees(Double(page.rotation)))
            .frame(width: 120, height: 140)
            .background(Color.white.opacity(0.0001))
            .shadow(radius: 2)
            .overlay(alignment: .topTrailing) {
                if model.splitting {
                    HStack(spacing: 2) {
                        ForEach(model.parts(containing: page)) { part in
                            Text("\(model.number(of: part))").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                                .frame(width: 17, height: 17)
                                .background(Circle().fill(model.color(of: part)))
                                .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
                        }
                    }
                    .offset(x: 6, y: -6)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { model.click(page, modifiers: NSEvent.modifierFlags) }

            Text(page.label).font(.caption2).lineLimit(1).truncationMode(.middle).frame(width: 130)
            HStack(spacing: 14) {
                Button { model.rotate(page) } label: { Image(systemName: "rotate.right") }.help(L("Ruota di 90°"))
                Button { model.remove(page) } label: { Image(systemName: "trash") }.help(L("Elimina pagina"))
            }
            .buttonStyle(.borderless)
        }
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color.accentColor.opacity(model.isSelected(page) ? 0.18 : 0)))
        .help(model.splitting ? L("Clic: dentro o fuori dal PDF attivo. ⌘ o ⇧-clic: scegli più pagine, poi trascinale su un PDF in basso.") : "")
    }
}

/// Dragging inside the grid reorders. With «Un PDF» the page moves live; with «Più PDF» only where it's dropped,
/// so a page on its way to a PDF's tab doesn't shuffle the grid as it passes.
private struct ReorderDelegate: DropDelegate {
    let model: MergeModel
    let target: MergeModel.Page

    func dropEntered(info: DropInfo) { MainActor.assumeIsolated { if !model.splitting { model.move(onto: target) } } }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }
    func performDrop(info: DropInfo) -> Bool {
        MainActor.assumeIsolated {
            if model.splitting { model.move(onto: target) }
            model.dragging = nil
        }
        return true
    }
}

@MainActor
enum MergeWindow {
    static func open(_ urls: [URL]) {
        let files = urls.filter { [.pdf, .image].contains(FileKind($0)) }
        guard !files.isEmpty else { return }
        let title = files.count == 1 ? L("Organizza — %@", files[0].lastPathComponent) : L("Unisci — %@ file", files.count)
        ToolWindows.show(title, tool: files.count == 1 ? L("Organizza") : L("Unisci"), symbol: "doc.on.doc",
                         detail: files.count == 1 ? files[0].lastPathComponent : L("%@ file", files.count),
                         size: NSSize(width: 820, height: 680), MergeView(model: MergeModel(urls: files)))
    }
}
