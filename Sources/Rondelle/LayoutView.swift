import AppKit
import SwiftUI

/// Keeps the open tool windows (Layout, Merge) alive until they are closed.
@MainActor
enum ToolWindows {
    private static var open: [NSWindow] = []

    /// `title` names the window (Window menu, Mission Control); the header shows `tool`, `symbol` and `detail`.
    static func show<Content: View>(_ title: String, tool: String, symbol: String, detail: String, size: NSSize, _ content: Content) {
        let size = NSSize(width: size.width, height: size.height + headerHeight)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = title
        window.rondelleStyle()
        window.contentViewController = NSHostingController(rootView: VStack(spacing: 0) {
            RondelleHeader(symbol: symbol, title: tool, subtitle: detail)
                .padding(.horizontal, 20)
                .padding(.bottom, 12)
            Divider()
            content
        })
        window.setContentSize(size)
        window.isReleasedWhenClosed = false
        window.center()
        open.append(window)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { note in
            MainActor.assumeIsolated { open.removeAll { $0 === note.object as? NSWindow } }
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// What the header adds to a window's height.
    static let headerHeight: CGFloat = 62

    static func close(containing view: NSView?) {
        view?.window?.close()
    }
}

// MARK: Model

@MainActor
final class LayoutModel: ObservableObject {
    let sources: [URL]
    @Published private(set) var photos: [LayoutPhoto] = []
    /// The last swap, undone if it was the first half of a double click.
    private var lastSwap: (a: Int, b: Int, at: Date)?
    private var thumbnailTask: Task<Void, Never>?
    @Published private(set) var loading = true
    @Published private(set) var error: String?
    @Published var templateID = "" { didSet { refresh() } }
    @Published var aspect = LayoutAspect.square { didSet { refresh() } }
    @Published var spacing = 0.012 { didSet { refresh() } }
    @Published var corner = 0.0 { didSet { refresh() } }
    @Published var background = Color.white { didSet { refresh() } }
    /// The chosen photo: its settings show beside the preview, and the next click swaps it.
    @Published var selected: Int?
    @Published private(set) var preview: NSImage?
    @Published private(set) var thumbnails: [String: NSImage] = [:]

    private(set) var templates: [LayoutTemplate] = []
    var template: LayoutTemplate? { templates.first { $0.id == templateID } }

    init(urls: [URL]) {
        sources = Array(FileNaming.sortedNaturally(urls).prefix(LayoutRenderer.maxPhotos))
        templates = LayoutRenderer.templates(for: sources.count)
        templateID = templates.first?.id ?? ""
    }

    func load() async {
        let urls = sources
        do {
            // Loading and face/subject detection are slow: off the main thread.
            photos = try await Task.detached(priority: .userInitiated) {
                try urls.map { try LayoutRenderer.loadPhoto($0) }
            }.value
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
        refresh()
    }

    private var cgBackground: CGColor { NSColor(background).usingColorSpace(.sRGB)?.cgColor ?? .white }

    static let previewLongSide = 900, savedLongSide = 2160

    func refresh() {
        refreshPreview()
        refreshThumbnails()
    }

    /// The preview and the saved file come from the same `render` call, only the size differs.
    func renderImage(longSide: Int) -> CGImage? {
        guard !photos.isEmpty, let template else { return nil }
        return LayoutRenderer.render(photos, template: template, aspect: aspect, spacing: spacing,
                                     corner: corner, background: cgBackground, longSide: longSide)
    }

    private func refreshPreview() {
        if let image = renderImage(longSide: Self.previewLongSide) { preview = NSImage(cgImage: image, size: .zero) }
    }

    /// During a zoom or a drag only the preview follows; the template strip catches up when it stops.
    private func photoChanged() {
        refreshPreview()
        thumbnailTask?.cancel()
        thumbnailTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.refreshThumbnails()
        }
    }

    private func refreshThumbnails() {
        guard !photos.isEmpty else { return }
        var thumbs: [String: NSImage] = [:]
        for t in templates {
            if let image = LayoutRenderer.render(photos, template: t, aspect: aspect, spacing: 0.02, corner: 0,
                                                 background: cgBackground, longSide: 120) {
                thumbs[t.id] = NSImage(cgImage: image, size: .zero)
            }
        }
        thumbnails = thumbs
    }

    /// The photo under a point of the preview (0…1, origin top-left).
    func index(at point: CGPoint) -> Int? {
        guard let template, let index = template.cells.firstIndex(where: { $0.contains(point) }),
              index < photos.count else { return nil }
        return index
    }

    /// Click on the preview: the first click picks a photo, the second swaps the two.
    func tap(atNormalized point: CGPoint) {
        guard let index = index(at: point) else { return }
        if let first = selected {
            if first != index {
                photos.swapAt(first, index)
                lastSwap = (first, index, Date())
            }
            selected = nil
            refresh()
        } else {
            selected = index
        }
    }

    /// Double click: back to the automatic crop. If its first click swapped two photos, the swap is undone.
    func doubleTap(atNormalized point: CGPoint) {
        guard let index = index(at: point) else { return }
        if let swap = lastSwap, Date().timeIntervalSince(swap.at) < NSEvent.doubleClickInterval + 0.2 {
            photos.swapAt(swap.a, swap.b)
        }
        lastSwap = nil
        photos[index].resetCrop()
        selected = index
        refresh()
    }

    // MARK: Crop of one photo

    /// The layout at a fixed size: proportions are the same at every size, so a drag measured on the preview
    /// moves the saved photo by the same fraction.
    var canvas: (size: CGSize, cells: [CGRect]) {
        let long: CGFloat = 1000
        let size = aspect.ratio >= 1 ? CGSize(width: long, height: long / aspect.ratio)
                                     : CGSize(width: long * aspect.ratio, height: long)
        let cells = template.map { LayoutRenderer.cellRects($0, width: size.width, height: size.height,
                                                             gap: spacing * long) } ?? []
        return (size, cells)
    }

    func setZoom(_ index: Int, _ zoom: CGFloat) {
        guard photos.indices.contains(index) else { return }
        let range = LayoutPhoto.zoomRange
        photos[index].zoom = min(max(zoom, range.lowerBound), range.upperBound)
        photoChanged()
    }

    /// Mouse wheel or pinch over a photo.
    func zoom(atNormalized point: CGPoint, by factor: CGFloat) {
        guard let index = index(at: point), factor.isFinite, factor > 0 else { return }
        setZoom(index, photos[index].zoom * factor)
    }

    /// Drag inside a photo: `delta` is a fraction of the whole preview, y downwards.
    func pan(startingAt point: CGPoint, by delta: CGSize) {
        guard let index = index(at: point) else { return }
        let canvas = canvas
        guard canvas.cells.indices.contains(index) else { return }
        let cell = canvas.cells[index]
        var photo = photos[index]
        photo.focus = LayoutRenderer.shownFocus(cell, for: photo)
        let shown = LayoutRenderer.placement(cell, for: photo)
        // Core Graphics y goes up: dragging down shows a higher part of the photo.
        photo.focus.x -= delta.width * canvas.size.width / shown.width
        photo.focus.y += delta.height * canvas.size.height / shown.height
        photo.focus = LayoutRenderer.shownFocus(cell, for: photo)
        photos[index] = photo
        photoChanged()
    }

    func setFit(_ index: Int, _ fit: Bool) {
        guard photos.indices.contains(index) else { return }
        photos[index].fit = fit
        photoChanged()
    }

    func rotate(_ index: Int) {
        guard photos.indices.contains(index) else { return }
        photos[index].rotate()
        photoChanged()
    }

    /// The photo already looks like its automatic crop (compared where it is drawn, so a drag that hit the edge
    /// and moved nothing doesn't count): «Ritaglio automatico» has nothing to do.
    func isAutomaticCrop(_ index: Int) -> Bool {
        let cells = canvas.cells
        guard photos.indices.contains(index), cells.indices.contains(index) else { return true }
        var automatic = photos[index]
        automatic.resetCrop()
        let a = LayoutRenderer.placement(cells[index], for: photos[index])
        let b = LayoutRenderer.placement(cells[index], for: automatic)
        return abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5 && abs(a.width - b.width) < 0.5
            && photos[index].fit == automatic.fit
    }

    func resetCrop(_ index: Int) {
        guard photos.indices.contains(index) else { return }
        photos[index].resetCrop()
        photoChanged()
    }

    func shuffle() {
        photos.shuffle()
        selected = nil
        refresh()
    }

    func save() throws -> URL {
        guard let image = renderImage(longSide: Self.savedLongSide) else {
            throw OpError.failed(L("creazione del layout"))
        }
        let out = FileNaming.unique(FileNaming.directory(for: sources[0]).appendingPathComponent("Layout.jpg"))
        try ImageOps.write(image, to: out, type: .jpeg, quality: Settings.imageQuality)
        return out
    }
}

// MARK: View

struct LayoutView: View {
    @StateObject var model: LayoutModel
    @State private var hostView: NSView?

    private let backgrounds: [(String, Color)] = [(L("Bianco"), .white), (L("Nero"), .black),
                                                  (L("Crema"), Color(red: 1, green: 0.97, blue: 0.9))]

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 16) {
                previewArea
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                controls
                    .padding(14)
                    .frame(width: 270)
                    .rondellePanel()
            }
            .padding(16)
            Divider()
            templateStrip
        }
        .frame(minWidth: 820, minHeight: 620)
        .background(WindowFinder(view: $hostView))
        .task { await model.load() }
    }

    @ViewBuilder private var previewArea: some View {
        GeometryReader { geo in
            ZStack {
                Color(nsColor: .underPageBackgroundColor)
                if model.loading {
                    ProgressView(L("Analisi delle foto…"))
                } else if let error = model.error {
                    Text(error).foregroundStyle(.red).padding()
                } else if let preview = model.preview {
                    let fitted = fittedSize(preview.size, in: geo.size)
                    ZStack(alignment: .topLeading) {
                        Image(nsImage: preview).resizable().frame(width: fitted.width, height: fitted.height)
                        if let i = model.selected, let cell = model.template?.cells[i] {
                            Rectangle()
                                .stroke(Color.accentColor, lineWidth: 4)
                                .frame(width: cell.width * fitted.width, height: cell.height * fitted.height)
                                .offset(x: cell.minX * fitted.width, y: cell.minY * fitted.height)
                        }
                    }
                    .frame(width: fitted.width, height: fitted.height)
                    .shadow(radius: 6)
                    .overlay(LayoutInput(onTap: { model.tap(atNormalized: $0) },
                                         onDoubleTap: { model.doubleTap(atNormalized: $0) },
                                         onPan: { model.pan(startingAt: $0, by: $1) },
                                         onZoom: { model.zoom(atNormalized: $0, by: $1) }))
                }
            }
        }
    }

    /// One column, each name above its control: the names get the whole width (no «Fo r…»), and so do the controls.
    private var controls: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 12) {
                    setting(L("Formato")) {
                        Picker(L("Formato"), selection: $model.aspect) {
                            ForEach(LayoutAspect.allCases) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                    HStack(alignment: .top, spacing: 14) {
                        setting(L("Bordi")) { Slider(value: $model.spacing, in: 0...0.05).labelsHidden() }
                        setting(L("Angoli")) { Slider(value: $model.corner, in: 0...0.06).labelsHidden() }
                    }
                    setting(L("Colore bordi")) {
                        HStack(spacing: 8) {
                            ForEach(backgrounds, id: \.0) { name, color in
                                Circle().fill(color).frame(width: 20, height: 20)
                                    .overlay(Circle().stroke(Color.secondary, lineWidth: 1))
                                    .help(name)
                                    .onTapGesture { model.background = color }
                            }
                            ColorPicker("", selection: $model.background, supportsOpacity: false).labelsHidden()
                        }
                    }
                    Button { model.shuffle() } label: {
                        Label(L("Mescola le foto"), systemImage: "shuffle").frame(maxWidth: .infinity)
                    }
                    .rondelleButton()
                    Text((model.selected == nil ? L("Clicca una foto e poi un'altra per scambiarle.")
                                                : L("Ora clicca la foto con cui scambiarla."))
                         + " " + L("Rotella o pizzico per lo zoom, trascina per spostare la foto, doppio clic per il ritaglio automatico."))
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if let i = model.selected, model.photos.indices.contains(i) {
                        Divider()
                        photoPanel(i)
                    }
                }
                .padding(.bottom, 8)
            }
            .scrollIndicators(.automatic)
            Divider().padding(.bottom, 10)
            HStack {
                Button(L("Annulla")) { ToolWindows.close(containing: hostView) }
                    .rondelleButton()
                Spacer()
                Button(L("Salva")) { save() }
                    .rondelleProminentButton()
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.preview == nil)
            }
        }
    }

    /// A setting's name above its control.
    private func setting<Content: View>(_ name: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(name).font(.subheadline).foregroundStyle(.secondary)
            content()
        }
    }

    /// Settings of the chosen photo, for those without a trackpad or a mouse wheel.
    private func photoPanel(_ i: Int) -> some View {
        let photo = model.photos[i]
        return VStack(alignment: .leading, spacing: 9) {
            Text(L("Foto scelta")).font(.headline)
            HStack(spacing: 8) {
                Text(L("Zoom"))
                Slider(value: Binding(get: { Double(model.photos[i].zoom) }, set: { model.setZoom(i, CGFloat($0)) }),
                       in: Double(LayoutPhoto.zoomRange.lowerBound)...Double(LayoutPhoto.zoomRange.upperBound))
                    .labelsHidden()
                Text(String(format: "%.1f×", Double(photo.zoom))).monospacedDigit().foregroundStyle(.secondary)
                    .frame(width: 34, alignment: .trailing)
            }
            Toggle(L("Foto intera"), isOn: Binding(get: { model.photos[i].fit }, set: { model.setFit(i, $0) }))
            Button { model.rotate(i) } label: {
                Label(L("Ruota di 90°"), systemImage: "rotate.right").frame(maxWidth: .infinity)
            }
            .rondelleButton()
            Button { model.resetCrop(i) } label: {
                Label(L("Ritaglio automatico"), systemImage: "wand.and.stars").frame(maxWidth: .infinity)
            }
            .rondelleButton()
            .disabled(model.isAutomaticCrop(i))
            .help(L("Torna al riempimento con il soggetto al centro, senza zoom."))
        }
    }

    private var templateStrip: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 12) {
                ForEach(model.templates) { t in
                    Group {
                        if let thumb = model.thumbnails[t.id] {
                            Image(nsImage: thumb).resizable().aspectRatio(contentMode: .fit)
                        } else {
                            RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.2))
                        }
                    }
                    .frame(height: 84)
                    .padding(4)
                    .overlay(RoundedRectangle(cornerRadius: 6)
                        .stroke(t.id == model.templateID ? Color.accentColor : Color.clear, lineWidth: 3))
                    .onTapGesture { model.templateID = t.id }
                }
            }
            .padding(12)
        }
        .frame(height: 116)
    }

    private func save() {
        do {
            let out = try model.save()
            JobHistory.record("Layout", outputs: [out])
            Settings.reveal([out])
            if Settings.playSound { NSSound(named: "Glass")?.play() }
            CompletionAnimation.play()
            ToolWindows.close(containing: hostView)
        } catch {
            Notice.show(title: L("Layout non salvato"), text: error.localizedDescription)
        }
    }

    private func fittedSize(_ size: NSSize, in box: CGSize) -> CGSize {
        let scale = min((box.width - 24) / size.width, (box.height - 24) / size.height)
        return CGSize(width: size.width * scale, height: size.height * scale)
    }
}

/// Tells a click from a drag on the Layout preview, in view points (origin top-left).
struct LayoutPointer {
    enum Event: Equatable {
        case none
        case tap(CGPoint)
        case doubleTap(CGPoint)
        /// `start` is where the drag began (it picks the photo), `delta` the movement since the last event.
        case pan(start: CGPoint, delta: CGSize)
    }

    /// Below this distance a press is still a click.
    static let dragThreshold: CGFloat = 4

    private var start: CGPoint?
    private var last = CGPoint.zero
    private var dragging = false
    private var clicks = 0

    mutating func down(_ p: CGPoint, clickCount: Int) -> Event {
        start = p
        last = p
        dragging = false
        clicks = clickCount
        return clickCount == 2 ? .doubleTap(p) : .none
    }

    mutating func dragged(_ p: CGPoint) -> Event {
        guard let start else { return .none }
        if !dragging, hypot(p.x - start.x, p.y - start.y) < Self.dragThreshold { return .none }
        dragging = true
        let delta = CGSize(width: p.x - last.x, height: p.y - last.y)
        last = p
        return .pan(start: start, delta: delta)
    }

    mutating func up(_ p: CGPoint) -> Event {
        defer { start = nil }
        guard start != nil, !dragging, clicks == 1 else { return .none }
        return .tap(p)
    }
}

/// Mouse and trackpad input over the Layout preview, as fractions of its size (origin top-left).
struct LayoutInput: NSViewRepresentable {
    var onTap: (CGPoint) -> Void
    var onDoubleTap: (CGPoint) -> Void
    var onPan: (CGPoint, CGSize) -> Void
    var onZoom: (CGPoint, CGFloat) -> Void

    func makeNSView(context: Context) -> InputView { InputView() }

    func updateNSView(_ view: InputView, context: Context) {
        view.input = self
    }

    final class InputView: NSView {
        var input: LayoutInput?
        private var pointer = LayoutPointer()

        override var isFlipped: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        private func local(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }
        private func normalized(_ p: CGPoint) -> CGPoint {
            CGPoint(x: p.x / max(bounds.width, 1), y: p.y / max(bounds.height, 1))
        }

        override func mouseDown(with event: NSEvent) { handle(pointer.down(local(event), clickCount: event.clickCount)) }
        override func mouseDragged(with event: NSEvent) { handle(pointer.dragged(local(event))) }
        override func mouseUp(with event: NSEvent) { handle(pointer.up(local(event))) }

        private func handle(_ event: LayoutPointer.Event) {
            guard let input else { return }
            switch event {
            case .none: break
            case .tap(let p): input.onTap(normalized(p))
            case .doubleTap(let p): input.onDoubleTap(normalized(p))
            case .pan(let start, let delta):
                input.onPan(normalized(start), CGSize(width: delta.width / max(bounds.width, 1),
                                                      height: delta.height / max(bounds.height, 1)))
            }
        }

        override func scrollWheel(with event: NSEvent) {
            let dy = event.scrollingDeltaY
            guard dy != 0, let input else { return super.scrollWheel(with: event) }
            // A trackpad sends many small pixel deltas, a wheel a few line steps.
            input.onZoom(normalized(local(event)), exp(dy * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1)))
        }

        override func magnify(with event: NSEvent) {
            input?.onZoom(normalized(local(event)), 1 + event.magnification)
        }
    }
}

/// Gives SwiftUI a handle on its NSView, so buttons can close the window.
struct WindowFinder: NSViewRepresentable {
    @Binding var view: NSView?
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { view = v }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

@MainActor
enum LayoutWindow {
    static func open(_ urls: [URL]) {
        let images = urls.filter { FileKind($0) == .image }
        guard images.count >= 2 else { return }
        let note = images.count > LayoutRenderer.maxPhotos ? L(" (prime %@)", LayoutRenderer.maxPhotos) : ""
        ToolWindows.show(L("Layout — %@ foto", min(images.count, LayoutRenderer.maxPhotos)) + note,
                         tool: L("Layout"), symbol: "rectangle.split.2x2",
                         detail: L("%@ foto", min(images.count, LayoutRenderer.maxPhotos)) + note,
                         size: NSSize(width: 900, height: 680), LayoutView(model: LayoutModel(urls: images)))
    }
}
