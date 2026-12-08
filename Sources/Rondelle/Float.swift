import AppKit
import QuickLookThumbnailing

/// «Float» (share wheel): the dropped files pinned on the screen as a small stack that stays above every window,
/// on every Space and over full-screen apps. Drag the stack onto a chat, an email or Finder to hand over all the files;
/// drop more files on it to add them; drag the pin to move it. A click opens the list: each file can be dragged out
/// on its own, opened with a double click, shown in Finder or taken off. ✕ closes the shelf. The files stay where
/// they are: Float only remembers them while it is open. Several shelves can be open at once.
@MainActor
enum FloatShelves {
    private(set) static var open: [FloatShelf] = []
    /// Drags of files started from a shelf (the test checks that a click on a button starts none).
    fileprivate(set) static var dragsStarted = 0
    /// A drag only after the mouse moved 8 points with the button still down: a tap on a trackpad moves a little,
    /// and a drag started by mistake drops the files wherever the pointer is let go (a Finder window copies them).
    static func isDrag(from start: NSPoint, to point: NSPoint) -> Bool {
        hypot(point.x - start.x, point.y - start.y) > 8 && NSEvent.pressedMouseButtons & 1 == 1
    }

    static func open(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let shelf = FloatShelf(urls: urls)
        open.append(shelf)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: shelf, queue: .main) { note in
            MainActor.assumeIsolated { open.removeAll { $0 === note.object as? NSWindow } }
        }
        shelf.place(index: open.count - 1)
        shelf.orderFrontRegardless()
    }
}

/// One file on a shelf, with its thumbnail (the file's icon until Quick Look has made one).
@MainActor
final class FloatItem {
    let url: URL
    var thumbnail: NSImage

    init(url: URL) {
        self.url = url
        thumbnail = NSWorkspace.shared.icon(forFile: url.path)
    }

    var draggingItem: NSDraggingItem { NSDraggingItem(pasteboardWriter: url as NSURL) }
}

/// The shelf: a non-activating panel, the stack when closed, the list when opened.
@MainActor
final class FloatShelf: NSPanel {
    private(set) var items: [FloatItem] = []
    private(set) var expanded = false
    /// When the list was last closed: a click that lands on the stack right after is ignored.
    private(set) var collapsedAt = Date.distantPast
    let stack = FloatStackView()
    let list = FloatListView()
    static let collapsedSize = NSSize(width: 120, height: 128)
    static let listWidth: CGFloat = 260
    static let rowHeight: CGFloat = 52
    static let headerHeight: CGFloat = 44

    init(urls: [URL]) {
        super.init(contentRect: NSRect(origin: .zero, size: Self.collapsedSize),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        title = L("Float")
        level = .floating
        // Every Space, and over an app in full screen; it stays when Rondelle is in the background.
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        isFloatingPanel = true
        isReleasedWhenClosed = false
        hasShadow = false
        backgroundColor = .clear
        isOpaque = false
        let root = NSView(frame: NSRect(origin: .zero, size: Self.collapsedSize))
        contentView = root
        for view in [stack, list] as [NSView] {
            view.frame = root.bounds
            view.autoresizingMask = [.width, .height]
        }
        stack.shelf = self
        list.shelf = self
        root.addSubview(stack)
        add(urls)
    }

    override var canBecomeKey: Bool { true }

    /// Adds files not already on the shelf (dropped from the wheel, or onto the shelf).
    func add(_ urls: [URL]) {
        let known = Set(items.map { $0.url.standardizedFileURL.path })
        var seen = known
        for url in urls.map({ $0.absoluteURL }) where seen.insert(url.standardizedFileURL.path).inserted {
            let item = FloatItem(url: url)
            items.append(item)
            loadThumbnail(item)
        }
        refresh()
    }

    /// Takes a file off; the last one closes the shelf.
    func remove(_ url: URL) {
        items.removeAll { $0.url == url }
        if items.isEmpty { close() } else { refresh(); if expanded { resizeForList() } }
    }

    func expand() {
        guard !expanded else { return }
        expanded = true
        stack.removeFromSuperview()
        resizeForList()
        show(list)
        list.reload()
        hasShadow = true
        makeKey()
    }

    func collapse() {
        guard expanded else { return }
        expanded = false
        collapsedAt = Date()
        list.removeFromSuperview()
        setFrame(keepingTop(Self.collapsedSize), display: true, animate: false)
        show(stack)
        hasShadow = false
    }

    /// The stack or the list, filling the shelf. Set after the resize: a view out of the window misses it, and
    /// autoresizing would apply the change to its old size (the stack came back -20 points wide, invisible).
    private func show(_ view: NSView) {
        guard let root = contentView else { return }
        view.frame = root.bounds
        root.addSubview(view)
        view.needsLayout = true
        view.needsDisplay = true
    }

    private func resizeForList() {
        let rows = CGFloat(min(items.count, 6))
        setFrame(keepingTop(NSSize(width: Self.listWidth, height: Self.headerHeight + rows * Self.rowHeight + 10)), display: true, animate: false)
    }

    /// The new size with the same top centre, inside the screen.
    private func keepingTop(_ size: NSSize) -> NSRect {
        var rect = NSRect(x: frame.midX - size.width / 2, y: frame.maxY - size.height, width: size.width, height: size.height)
        if let visible = (screen ?? NSScreen.main)?.visibleFrame {
            rect.origin.x = min(max(rect.minX, visible.minX + 8), visible.maxX - size.width - 8)
            rect.origin.y = min(max(rect.minY, visible.minY + 8), visible.maxY - size.height - 8)
        }
        return rect
    }

    /// Right edge of the screen with the mouse, each next shelf a step lower.
    func place(index: Int) {
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { center(); return }
        let step = CGFloat(index % 5) * (Self.collapsedSize.height + 12)
        setFrameOrigin(NSPoint(x: visible.maxX - frame.width - 20, y: visible.maxY - frame.height - 40 - step))
    }

    private func refresh() {
        stack.needsDisplay = true
        stack.toolTip = items.count == 1 ? items[0].url.lastPathComponent : L("%@ file", items.count)
        if expanded { list.reload() }
    }

    private func loadThumbnail(_ item: FloatItem) {
        let request = QLThumbnailGenerator.Request(fileAt: item.url, size: CGSize(width: 160, height: 160),
                                                   scale: NSScreen.main?.backingScaleFactor ?? 2, representationTypes: .thumbnail)
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] thumbnail, _ in
            guard let image = thumbnail?.nsImage else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    item.thumbnail = image
                    self?.refresh()
                }
            }
        }
    }
}

// MARK: Closed: the stack

/// Up to three thumbnails, a little turned, a pin on top and the number of files. Drag the stack: all the files;
/// drag the pin: the shelf moves; click: the list. Files dropped on it are added.
@MainActor
final class FloatStackView: NSView, NSDraggingSource {
    weak var shelf: FloatShelf?
    static let pinHeight: CGFloat = 30

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
        setAccessibilityRole(.button)
        setAccessibilityLabel(L("Float"))
    }

    required init?(coder: NSCoder) { nil }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var pinRect: NSRect { NSRect(x: bounds.midX - 18, y: bounds.maxY - Self.pinHeight, width: 36, height: Self.pinHeight) }

    override func draw(_ dirtyRect: NSRect) {
        guard let items = shelf?.items, !items.isEmpty else { return }
        let area = NSRect(x: 14, y: 10, width: bounds.width - 28, height: bounds.height - Self.pinHeight - 6)
        let shown = Array(items.prefix(3).reversed())   // the first file on top
        let angles: [CGFloat] = shown.count == 1 ? [0] : shown.count == 2 ? [-6, 4] : [-9, 7, 0]
        for (item, angle) in zip(shown, angles) {
            let image = item.thumbnail
            let ratio = image.size.width > 0 && image.size.height > 0 ? image.size.width / image.size.height : 1
            var size = NSSize(width: area.width, height: area.width / ratio)
            if size.height > area.height { size = NSSize(width: area.height * ratio, height: area.height) }
            NSGraphicsContext.saveGraphicsState()
            let turn = NSAffineTransform()
            turn.translateX(by: area.midX, yBy: area.midY)
            turn.rotate(byDegrees: angle)
            turn.concat()
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 6
            shadow.shadowOffset = NSSize(width: 0, height: -2)
            shadow.shadowColor = .black.withAlphaComponent(0.35)
            shadow.set()
            let rect = NSRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
            let clip = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
            NSColor.white.setFill()
            clip.fill()
            NSShadow().set()
            clip.addClip()
            image.draw(in: rect)
            NSGraphicsContext.restoreGraphicsState()
        }
        // The pin.
        if let pin = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 20, weight: .semibold).applying(.init(paletteColors: [Settings.accentColor]))) {
            let size = pin.size
            let shadow = NSShadow()
            shadow.shadowBlurRadius = 3
            shadow.shadowColor = .black.withAlphaComponent(0.4)
            NSGraphicsContext.saveGraphicsState()
            shadow.set()
            pin.draw(in: NSRect(x: pinRect.midX - size.width / 2, y: pinRect.midY - size.height / 2 - 2, width: size.width, height: size.height))
            NSGraphicsContext.restoreGraphicsState()
        }
        // How many files.
        if items.count > 1 {
            let text = NSAttributedString(string: "\(items.count)", attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .bold), .foregroundColor: NSColor.white])
            let width = max(22, text.size().width + 12)
            let badge = NSRect(x: bounds.maxX - width - 6, y: 6, width: width, height: 22)
            Settings.accentColor.setFill()
            NSBezierPath(roundedRect: badge, xRadius: 11, yRadius: 11).fill()
            text.draw(at: NSPoint(x: badge.midX - text.size().width / 2, y: badge.midY - text.size().height / 2))
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let window, let shelf, Date().timeIntervalSince(shelf.collapsedAt) > 0.3 else { return }
        if pinRect.contains(convert(event.locationInWindow, from: nil)) {
            window.performDrag(with: event)
            return
        }
        let start = event.locationInWindow
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp {
                DispatchQueue.main.async { [weak shelf] in shelf?.expand() }
                return
            }
            if FloatShelves.isDrag(from: start, to: next.locationInWindow) {
                FloatShelves.dragsStarted += 1
                beginDraggingSession(with: draggedItems, event: event, source: self)
                return
            }
        }
    }

    /// Every file of the shelf, as Finder, Mail or a chat take them from a drag.
    var draggedItems: [NSDraggingItem] {
        let frame = NSRect(x: bounds.midX - 32, y: bounds.midY - 32, width: 64, height: 64)
        return (shelf?.items ?? []).map { item in
            let dragging = item.draggingItem
            dragging.setDraggingFrame(frame, contents: item.thumbnail)
            return dragging
        }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .generic] : []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingSource as? NSView === self ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else { return false }
        shelf?.add(urls)
        return true
    }
}

// MARK: Open: the list

/// The header (✕, how many files, ⌃ to close the list) and a row per file. Drag the header to move the shelf.
@MainActor
final class FloatListView: NSVisualEffectView {
    weak var shelf: FloatShelf?
    let closeButton = FloatHeaderButton()
    let collapseButton = FloatHeaderButton()
    private let count = NSTextField(labelWithString: "")
    private let scroll = NSScrollView()
    private let rowsView = FlippedView()
    private(set) var rows: [FloatRow] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .hudWindow
        blendingMode = .behindWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.masksToBounds = true
        configure(closeButton, "xmark.circle.fill", L("Chiudi"), #selector(closeShelf))
        configure(collapseButton, "chevron.up.circle.fill", L("Riduci"), #selector(collapseShelf))
        count.font = .systemFont(ofSize: 12, weight: .semibold)
        count.textColor = .secondaryLabelColor
        count.alignment = .center
        addSubview(count)
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = rowsView
        addSubview(scroll)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) { nil }

    private func configure(_ button: FloatHeaderButton, _ symbol: String, _ label: String, _ action: Selector) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 17, weight: .regular))
        button.imageScaling = .scaleNone
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.target = self
        button.action = action
        addSubview(button)
    }

    // After the click is over: the list (with the button in it) goes away only then.
    @objc private func closeShelf() { DispatchQueue.main.async { [weak shelf] in shelf?.close() } }
    @objc private func collapseShelf() { DispatchQueue.main.async { [weak shelf] in shelf?.collapse() } }

    override func layout() {
        super.layout()
        let header = FloatShelf.headerHeight
        closeButton.frame = NSRect(x: 10, y: bounds.maxY - header + 12, width: 22, height: 22)
        collapseButton.frame = NSRect(x: bounds.maxX - 32, y: bounds.maxY - header + 12, width: 22, height: 22)
        count.frame = NSRect(x: 40, y: bounds.maxY - header + 13, width: bounds.width - 80, height: 18)
        scroll.frame = NSRect(x: 0, y: 6, width: bounds.width, height: bounds.height - header - 6)
        let width = scroll.contentSize.width
        rowsView.frame = NSRect(x: 0, y: 0, width: width, height: CGFloat(rows.count) * FloatShelf.rowHeight)
        for (index, row) in rows.enumerated() {
            row.frame = NSRect(x: 6, y: CGFloat(index) * FloatShelf.rowHeight, width: width - 12, height: FloatShelf.rowHeight)
        }
    }

    func reload() {
        let items = shelf?.items ?? []
        count.stringValue = items.count == 1 ? L("1 file") : L("%@ file", items.count)
        rows.forEach { $0.removeFromSuperview() }
        rows = items.map { FloatRow(item: $0, shelf: shelf) }
        rows.forEach { rowsView.addSubview($0) }
        needsLayout = true
    }

    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        (sender.draggingSource as? NSView)?.window === window ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else { return false }
        shelf?.add(urls)
        return true
    }
}

/// ✕ and ⌃: act when the mouse is let go on them, also when the shelf isn't the key window; they never move the
/// shelf or start a drag.
@MainActor
final class FloatHeaderButton: NSImageView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp {
                if bounds.insetBy(dx: -4, dy: -4).contains(convert(next.locationInWindow, from: nil)) { performClick(nil) }
                return
            }
        }
    }

    override func performClick(_ sender: Any?) {
        if let action { NSApp.sendAction(action, to: target, from: self) }
    }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// A file in the list: thumbnail and name. Drag it out; double click opens it; right click for the menu.
@MainActor
final class FloatRow: NSView, NSDraggingSource {
    let item: FloatItem
    weak var shelf: FloatShelf?
    private let thumbnail = NSImageView()
    private let name: NSTextField

    init(item: FloatItem, shelf: FloatShelf?) {
        self.item = item
        self.shelf = shelf
        name = NSTextField(labelWithString: item.url.lastPathComponent)
        super.init(frame: .zero)
        thumbnail.image = item.thumbnail
        thumbnail.imageScaling = .scaleProportionallyUpOrDown
        name.font = .systemFont(ofSize: 12)
        name.lineBreakMode = .byTruncatingMiddle
        addSubview(thumbnail)
        addSubview(name)
        toolTip = item.url.path
        menu = makeMenu()
        setAccessibilityRole(.button)
        setAccessibilityLabel(item.url.lastPathComponent)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        thumbnail.frame = NSRect(x: 4, y: 6, width: 40, height: bounds.height - 12)
        name.frame = NSRect(x: 52, y: (bounds.height - 18) / 2, width: bounds.width - 56, height: 18)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        for (title, action) in [(L("Apri"), #selector(openFile)), (L("Mostra nel Finder"), #selector(reveal)), (L("Togli da Float"), #selector(takeOff))] {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
            entry.target = self
            menu.addItem(entry)
        }
        return menu
    }

    @objc func openFile() { NSWorkspace.shared.open(item.url) }
    @objc func reveal() { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
    @objc func takeOff() { shelf?.remove(item.url) }

    var draggedItem: NSDraggingItem {
        let dragging = item.draggingItem
        dragging.setDraggingFrame(thumbnail.frame, contents: item.thumbnail)
        return dragging
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { openFile(); return }
        guard let window else { return }
        let start = event.locationInWindow
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp { return }
            if FloatShelves.isDrag(from: start, to: next.locationInWindow) {
                FloatShelves.dragsStarted += 1
                beginDraggingSession(with: [draggedItem], event: event, source: self)
                return
            }
        }
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy, .generic] : []
    }
}
