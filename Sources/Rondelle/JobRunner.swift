import AppKit

/// Floating card showing progress for one job, styled like a macOS notification
/// (Liquid Glass on macOS 26+, a blurred HUD material before).
/// It can be dragged anywhere (the column of cards follows, and keeps that place for the next jobs) and shrunk to a small
/// pill; while another app is in use it stops floating above it, and comes back to the front with the result.
@MainActor
final class ProgressPanel {
    static let fullSize = NSSize(width: 340, height: 74)
    static let compactSize = NSSize(width: 176, height: 40)

    private let panel: CardPanel
    private let label = NSTextField(labelWithString: "")
    private let titleLabel: NSTextField
    private let icon = ResultIcon(image: NSApp.applicationIconImage ?? NSImage())
    private let bar = NSProgressIndicator()
    private let cancelButton = FirstClickButton(title: L("Annulla"), target: nil, action: nil)
    private let collapseButton = ShrinkButton()
    private let closeButton = FirstClickButton()
    private let ring = NSProgressIndicator()
    private let compactLabel = NSTextField(labelWithString: "")
    private let compactCancel = FirstClickButton()
    private var fullView = NSView()
    private var compactView = NSView()
    /// The app in use when the job started: the card floats above it, and above nothing else once the user moves on.
    private let homeApp = NSWorkspace.shared.frontmostApplication.flatMap {
        $0.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : $0.processIdentifier
    }
    private(set) var isCollapsed = false
    private(set) var isFinished = false
    /// Called when the user presses «Annulla».
    var onCancel: (() -> Void)?
    /// The user dragged it somewhere else.
    var onMoved: ((ProgressPanel) -> Void)?
    /// It changed size: the column is laid out again.
    var onResize: ((ProgressPanel) -> Void)?

    init(title: String, collapsed: Bool = false) {
        titleLabel = NSTextField(labelWithString: title)
        let size = Self.fullSize
        panel = CardPanel(contentRect: NSRect(origin: .zero, size: size),
                          styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .transient]
        // The card fades in and out with the system's own animation, instead of popping up and vanishing.
        panel.animationBehavior = Motion.enabled ? .utilityWindow : .none

        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 38).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 38).isActive = true

        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        bar.style = .bar
        bar.controlSize = .small
        bar.isIndeterminate = true

        let text = NSStackView(views: [titleLabel, label, bar])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 3
        cancelButton.target = self
        cancelButton.action = #selector(cancel)
        cancelButton.controlSize = .small
        cancelButton.bezelStyle = .rounded
        let row = NSStackView(views: [icon, text, cancelButton])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 12
        row.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 16)
        bar.widthAnchor.constraint(equalToConstant: size.width - 14 - 38 - 12 - 16 - 70 - 12).isActive = true
        // The yellow button in the top-left corner, like the one of windows: it shrinks the card.
        let full = NSView(frame: NSRect(origin: .zero, size: size))
        let glass = Self.background(row, size: size, radius: 22)
        glass.autoresizingMask = [.width, .height]
        full.addSubview(glass)
        collapseButton.frame = NSRect(x: 9, y: size.height - 9 - ShrinkButton.side, width: ShrinkButton.side, height: ShrinkButton.side)
        collapseButton.toolTip = L("Riduci")
        collapseButton.setAccessibilityLabel(L("Riduci"))
        collapseButton.target = self
        collapseButton.action = #selector(collapse)
        full.addSubview(collapseButton)
        // On a finished card the same corner holds a small «x» that closes it, like a notification.
        let closeSide: CGFloat = 16
        closeButton.frame = NSRect(x: 7, y: size.height - 7 - closeSide, width: closeSide, height: closeSide)
        closeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: L("Chiudi"))
        closeButton.isBordered = false
        closeButton.imagePosition = .imageOnly
        closeButton.imageScaling = .scaleProportionallyUpOrDown
        closeButton.contentTintColor = .secondaryLabelColor
        closeButton.toolTip = L("Chiudi")
        closeButton.setAccessibilityLabel(L("Chiudi"))
        closeButton.target = self
        closeButton.action = #selector(closeCard)
        closeButton.isHidden = true
        full.addSubview(closeButton)
        fullView = full

        // The pill: a ring, how far it got, and «Annulla».
        ring.style = .spinning
        ring.controlSize = .small
        ring.isIndeterminate = true
        ring.translatesAutoresizingMaskIntoConstraints = false
        ring.widthAnchor.constraint(equalToConstant: 16).isActive = true
        ring.heightAnchor.constraint(equalToConstant: 16).isActive = true
        compactLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        compactLabel.lineBreakMode = .byTruncatingTail
        compactLabel.stringValue = title
        compactLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        Self.symbolButton(compactCancel, "xmark.circle.fill", L("Annulla"), target: self, action: #selector(cancel))
        let pill = NSStackView(views: [ring, compactLabel, compactCancel])
        pill.orientation = .horizontal
        pill.alignment = .centerY
        pill.spacing = 8
        pill.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 10)
        compactView = Self.background(pill, size: Self.compactSize, radius: 20)
        compactView.toolTip = title
        compactView.setAccessibilityLabel(title)

        panel.contentView = fullView
        panel.onDragEnd = { [weak self] in if let self { self.onMoved?(self) } }
        panel.onClick = { [weak self] in self?.clicked() }
        icon.onClick = { [weak self] in self?.clicked() }
        if collapsed { setCollapsed(true) }
    }

    private static func symbolButton(_ button: NSButton, _ symbol: String, _ help: String, target: AnyObject, action: Selector) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: help)
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.contentTintColor = .tertiaryLabelColor
        button.toolTip = help
        button.target = target
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 16).isActive = true
        button.heightAnchor.constraint(equalToConstant: 16).isActive = true
    }

    private static func background(_ content: NSStackView, size: NSSize, radius: CGFloat) -> NSView {
        content.translatesAutoresizingMaskIntoConstraints = false
        let background: NSView
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = radius
            glass.contentView = content
            background = glass
        } else {
            let blur = NSVisualEffectView()
            blur.material = .hudWindow
            blur.state = .active
            blur.wantsLayer = true
            blur.layer?.cornerRadius = radius - 4
            blur.layer?.masksToBounds = true
            blur.addSubview(content)
            NSLayoutConstraint.activate([
                content.leadingAnchor.constraint(equalTo: blur.leadingAnchor), content.trailingAnchor.constraint(equalTo: blur.trailingAnchor),
                content.topAnchor.constraint(equalTo: blur.topAnchor), content.bottomAnchor.constraint(equalTo: blur.bottomAnchor),
            ])
            background = blur
        }
        background.frame = NSRect(origin: .zero, size: size)
        return background
    }

    var frame: NSRect { panel.frame }
    var size: NSSize { isCollapsed ? Self.compactSize : Self.fullSize }
    var isVisible: Bool { panel.isVisible }
    var isFloating: Bool { panel.level == .floating }

    /// Its place in the column of cards, given by its top-right corner.
    func place(topRight: NSPoint) {
        panel.setFrameTopLeftPoint(NSPoint(x: topRight.x - panel.frame.width, y: topRight.y))
        if !panel.isVisible { panel.orderFrontRegardless() }
        if !isFinished { bar.startAnimation(nil); ring.startAnimation(nil) }
    }

    /// Past the edge of the screen: it waits, hidden.
    func hide() { panel.orderOut(nil) }

    /// Shrunk to the pill (or back), the top-right corner staying where it is.
    func setCollapsed(_ collapsed: Bool) {
        guard collapsed != isCollapsed else { return }
        let corner = NSPoint(x: panel.frame.maxX, y: panel.frame.maxY)
        isCollapsed = collapsed
        panel.contentView = collapsed ? compactView : fullView
        panel.setContentSize(size)
        panel.setFrameTopLeftPoint(NSPoint(x: corner.x - size.width, y: corner.y))
        panel.invalidateShadow()
        onResize?(self)
    }

    @objc private func collapse() {
        ProgressPanel.prefersCollapsed = true
        setCollapsed(true)
    }

    /// A click on the card (not a drag): the pill comes back in full; a finished card shows its files in Finder.
    private func clicked() {
        if isFinished { revealResult(); return }
        guard isCollapsed else { return }
        ProgressPanel.prefersCollapsed = false
        setCollapsed(false)
    }

    /// The files the job produced, selected in Finder (not opened).
    private var resultFiles: [URL] = []

    /// For the functional tests: receives the files instead of Finder.
    static var revealHook: (([URL]) -> Void)?

    /// The «x» of a finished card: it goes away now instead of after a few seconds.
    @objc private func closeCard() { JobCenter.close(self) }

    @objc private func revealResult() {
        guard isFinished, !resultFiles.isEmpty else { return }
        if let hook = Self.revealHook { hook(resultFiles) } else { NSWorkspace.shared.activateFileViewerSelecting(resultFiles) }
    }

    /// Above every window while the user stays in the app they started it from (or in Rondelle); among the other windows once
    /// they move on to another app.
    func appBecameActive(_ pid: pid_t?) {
        guard !isFinished else { return }
        let mine = pid == ProcessInfo.processInfo.processIdentifier || pid == homeApp
        panel.level = mine ? .floating : .normal
    }

    /// Whether the user last shrank the cards: the next ones start that way.
    static var prefersCollapsed: Bool {
        get { UserDefaults.standard.bool(forKey: "progressCardsCollapsed") }
        set { UserDefaults.standard.set(newValue, forKey: "progressCardsCollapsed") }
    }

    func waiting() {
        label.stringValue = L("In coda…")
        compactLabel.stringValue = L("In coda…")
    }

    /// Under the pointer: the moment to keep showing it.
    var isHovered: Bool { panel.frame.contains(NSEvent.mouseLocation) }

    /// The job is done: the card now shows the result, whose icon can be dragged anywhere. A click on the card, or on
    /// «Mostra nel Finder», selects the files in Finder; the menu bar keeps «Annulla ultima conversione».
    /// It comes back in full and in front, to be seen.
    func showResult(title: String, detail: String, files: [URL]) {
        titleLabel.stringValue = title
        label.stringValue = detail
        bar.stopAnimation(nil)
        bar.isHidden = true
        ring.stopAnimation(nil)
        collapseButton.isHidden = true
        closeButton.isHidden = false
        if !files.isEmpty { icon.files = files }
        resultFiles = files
        onCancel = nil
        cancelButton.title = L("Mostra nel Finder")
        cancelButton.action = #selector(revealResult)
        cancelButton.isHidden = files.isEmpty
        cancelButton.isEnabled = true
        if !files.isEmpty { fullView.toolTip = L("Mostra nel Finder") }
        isFinished = true
        setCollapsed(false)
        panel.level = .floating
        if panel.isVisible { panel.orderFrontRegardless() }
    }

    func update(done: Int, total: Int, current: String) {
        label.stringValue = total > 1 ? L("%@ di %@ — %@", done + 1, total, current) : current
        compactLabel.stringValue = total > 1 ? "\(done + 1)/\(total)" : titleLabel.stringValue
        compactView.toolTip = "\(titleLabel.stringValue) — \(current)"
        if total > 1 {
            for indicator in [bar, ring] {
                indicator.isIndeterminate = false
                indicator.maxValue = Double(total)
                indicator.doubleValue = Double(done)
            }
        }
    }

    func close() { panel.close() }

    @objc private func cancel() {
        cancelButton.isEnabled = false
        compactCancel.isEnabled = false
        if !isFinished { label.stringValue = L("Annullamento…"); compactLabel.stringValue = L("Annullamento…") }
        onCancel?()
    }

    // For the functional tests: what the pointer and the buttons would do.
    func testMouse(_ type: NSEvent.EventType, at screenPoint: NSPoint) {
        let inWindow = NSPoint(x: screenPoint.x - panel.frame.minX, y: screenPoint.y - panel.frame.minY)
        if let event = NSEvent.mouseEvent(with: type, location: inWindow, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
            panel.sendEvent(event)
        }
    }
    func testPressCollapse() { collapseButton.performClick(nil) }
    func testPressCancel() { (isCollapsed ? compactCancel : cancelButton).performClick(nil) }
    var testButtonTitle: String { cancelButton.isHidden ? "" : cancelButton.title }
    var testShowsClose: Bool { !closeButton.isHidden && collapseButton.isHidden }
    /// The top-left corner, where the pointer would click, is the «x»; then it is pressed.
    func testPressClose() -> Bool {
        let hit = panel.contentView?.hitTest(NSPoint(x: 15, y: panel.frame.height - 15)) === closeButton
        closeButton.performClick(nil)
        return hit
    }
}

/// The window of a card: dragged by any point that is not a button (or the icon of a result, which drags the files);
/// a click (no drag past 3 pt) on the pill brings the card back in full, on a finished card it shows the files in Finder.
private final class CardPanel: NSPanel {
    var onDragEnd: (() -> Void)?
    var onClick: (() -> Void)?
    private var start: (mouse: NSPoint, origin: NSPoint)?
    private var dragged = false

    override var canBecomeKey: Bool { false }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            var view = contentView?.hitTest(event.locationInWindow)
            while let v = view {
                if v is NSButton || (v as? ResultIcon)?.files.isEmpty == false { super.sendEvent(event); return }
                view = v.superview
            }
            start = (convertPoint(toScreen: event.locationInWindow), frame.origin)
            dragged = false
            return
        case .leftMouseDragged:
            guard let start else { break }
            let p = convertPoint(toScreen: event.locationInWindow)
            if !dragged && hypot(p.x - start.mouse.x, p.y - start.mouse.y) < 3 { return }
            dragged = true
            setFrameOrigin(NSPoint(x: start.origin.x + p.x - start.mouse.x, y: start.origin.y + p.y - start.mouse.y))
            return
        case .leftMouseUp:
            guard start != nil else { break }
            start = nil
            if dragged { onDragEnd?() } else { onClick?() }
            return
        default:
            break
        }
        super.sendEvent(event)
    }
}

/// The yellow button of a card: a matte yellow dot, with a minus when the pointer is on the card's corner.
private final class ShrinkButton: NSButton {
    static let side: CGFloat = 12
    private var hovering = false { didSet { needsDisplay = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds.insetBy(dx: -6, dy: -6), options: [.mouseEnteredAndExited, .activeAlways],
                                       owner: self, userInfo: nil))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        let dot = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5))
        let pressed = isHighlighted
        NSColor(srgbRed: pressed ? 0.80 : 0.91, green: pressed ? 0.66 : 0.77, blue: pressed ? 0.28 : 0.38, alpha: 1).setFill()
        dot.fill()
        NSColor(srgbRed: 0.70, green: 0.56, blue: 0.20, alpha: 0.9).setStroke()
        dot.lineWidth = 0.5
        dot.stroke()
        guard hovering || pressed else { return }
        let minus = NSBezierPath()
        minus.move(to: NSPoint(x: bounds.minX + 3, y: bounds.midY))
        minus.line(to: NSPoint(x: bounds.maxX - 3, y: bounds.midY))
        minus.lineWidth = 1.4
        minus.lineCapStyle = .round
        NSColor(srgbRed: 0.45, green: 0.32, blue: 0.05, alpha: 1).setStroke()
        minus.stroke()
    }
}

/// The progress card never becomes the key window: its button must work on the first click.
private final class FirstClickButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The icon of a progress card; once there is a result, it can be dragged into any app or folder.
private final class ResultIcon: NSImageView, NSDraggingSource {
    var files: [URL] = [] {
        didSet { image = files.count == 1 ? NSWorkspace.shared.icon(forFile: files[0].path) : NSWorkspace.shared.icon(for: .folder) }
    }

    convenience init(image: NSImage) {
        self.init(frame: .zero)
        self.image = image
        imageScaling = .scaleProportionallyUpOrDown
    }

    /// Pressed and released without dragging the files.
    var onClick: (() -> Void)?
    private var draggedFiles = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { draggedFiles = false }
    override func mouseUp(with event: NSEvent) { if !draggedFiles { onClick?() } }

    override func mouseDragged(with event: NSEvent) {
        guard !files.isEmpty, !draggedFiles else { return }
        draggedFiles = true
        beginDraggingSession(with: files.map { url in
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            item.setDraggingFrame(bounds, contents: NSWorkspace.shared.icon(forFile: url.path))
            return item
        }, event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
}

/// One job, from the drop to its end: queued or running, reachable from its card and the menu bar.
@MainActor
final class RunningJob {
    let title: String
    let detail: String
    let progress: ProgressPanel
    fileprivate var cancelled = false
    fileprivate var task: Task<[URL], Error>?
    /// It has a place among those running, to give back at its end.
    fileprivate var holdsPlace = false

    fileprivate init(title: String, detail: String) {
        self.title = title
        self.detail = detail
        progress = ProgressPanel(title: title, collapsed: ProgressPanel.prefersCollapsed)
    }

    func cancel() {
        cancelled = true
        task?.cancel()   // the page loops check Task.isCancelled; external tools are stopped too
        JobCenter.leaveQueue(self)
    }
}

/// Several jobs at the same time, in a column of cards. A few run at once, the others wait for their turn: each job is
/// bounded on its own (memory above all), so the number of jobs is what bounds them together.
@MainActor
enum JobCenter {
    static let maxRunning = max(2, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))
    /// Queued or running.
    private(set) static var jobs: [RunningJob] = []
    private static var cards: [ProgressPanel] = []
    private static var running = 0
    private static var queue: [(job: RunningJob, resume: CheckedContinuation<Void, Never>)] = []
    #if DEBUG
    private(set) static var mostRunning = 0
    #endif

    static func add(title: String, detail: String) -> RunningJob {
        let job = RunningJob(title: title, detail: detail)
        job.progress.onCancel = { [weak job] in job?.cancel() }
        job.progress.onMoved = { moved($0) }
        job.progress.onResize = { _ in arrange() }
        watchActivation()
        jobs.append(job)
        cards.append(job.progress)
        arrange()
        return job
    }

    /// Top-right corner of the first card, where the user last dragged one; nil: under the menu bar, on the right.
    static var anchor: NSPoint? {
        get {
            guard let xy = UserDefaults.standard.array(forKey: "progressCardsAnchor") as? [Double], xy.count == 2 else { return nil }
            return NSPoint(x: xy[0], y: xy[1])
        }
        set {
            if let p = newValue { UserDefaults.standard.set([Double(p.x), Double(p.y)], forKey: "progressCardsAnchor") }
            else { UserDefaults.standard.removeObject(forKey: "progressCardsAnchor") }
        }
    }

    /// A card dragged by hand leads the column from where it was dropped.
    private static func moved(_ card: ProgressPanel) {
        anchor = NSPoint(x: card.frame.maxX, y: card.frame.maxY)
        cards.removeAll { $0 === card }
        cards.insert(card, at: 0)
        arrange()
    }

    /// The column of cards, from the anchor down; those that don't fit go above the first; the rest wait, hidden.
    private static func arrange() {
        guard let first = cards.first else { return }
        let saved = anchor
        let onScreen = saved.flatMap { p in NSScreen.screens.first { $0.frame.insetBy(dx: -2, dy: -2).contains(p) } }
        guard let screen = (onScreen ?? NSScreen.main)?.visibleFrame else { return }
        var right = saved == nil || onScreen == nil ? screen.maxX - 16 : saved!.x
        var top = saved == nil || onScreen == nil ? screen.maxY - 12 : saved!.y
        right = max(min(right, screen.maxX), screen.minX + ProgressPanel.fullSize.width)
        top = max(min(top, screen.maxY), screen.minY + first.size.height)
        var below = top, above = top
        for (i, card) in cards.enumerated() {
            let height = card.size.height
            if below - height >= screen.minY - 0.5 {
                card.place(topRight: NSPoint(x: right, y: below))
                below -= height + 8
            } else if i > 0, above + 8 + height <= screen.maxY + 0.5 {
                above += 8 + height
                card.place(topRight: NSPoint(x: right, y: above))
            } else {
                card.hide()
            }
        }
    }

    private static var activationObserver: NSObjectProtocol?

    /// Another app in use: the cards of running jobs stop floating above it.
    private static func watchActivation() {
        guard activationObserver == nil else { return }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
            MainActor.assumeIsolated { cards.forEach { $0.appBecameActive(pid) } }
        }
    }

    /// For the functional tests: the cards on screen, and closing them all.
    static var testCards: [ProgressPanel] { cards }
    static func testCloseAll() { cards.forEach { $0.close() }; cards.removeAll(); jobs.removeAll() }

    /// Waits until the job may start. Returns at once if it was cancelled while waiting.
    fileprivate static func waitForTurn(_ job: RunningJob) async {
        guard !job.cancelled else { return }
        if running >= maxRunning {
            job.progress.waiting()
            await withCheckedContinuation { queue.append((job, $0)) }
            return
        }
        running += 1
        job.holdsPlace = true
        #if DEBUG
        mostRunning = max(mostRunning, running)
        #endif
    }

    fileprivate static func leaveQueue(_ job: RunningJob) {
        guard let index = queue.firstIndex(where: { $0.job === job }) else { return }
        queue.remove(at: index).resume.resume()
    }

    /// The job is over. Its card stays only if it has a result to show.
    fileprivate static func end(_ job: RunningJob, keepingCard: Bool) {
        jobs.removeAll { $0 === job }
        if job.holdsPlace {
            if queue.isEmpty {
                running -= 1
            } else {
                // The place goes to the first in line: `running` doesn't change.
                let next = queue.removeFirst()
                next.job.holdsPlace = true
                next.resume.resume()
            }
        }
        if !keepingCard { close(job.progress) }
    }

    fileprivate static func close(_ card: ProgressPanel) {
        card.close()
        cards.removeAll { $0 === card }
        arrange()
    }

    fileprivate static func closeLater(_ card: ProgressPanel) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            MainActor.assumeIsolated {
                guard cards.contains(where: { $0 === card }) else { return }
                if card.isHovered { closeLater(card) } else { close(card) }
            }
        }
    }

    static func cancelAll() { jobs.forEach { $0.cancel() } }
}

@MainActor
enum JobRunner {
    /// - Parameter point: where the files were dropped; the completion animation plays there.
    static func run(_ action: WheelAction, urls: [URL], at point: NSPoint = NSEvent.mouseLocation) {
        // Pipes, sockets and devices stop here, before anything can wait on them.
        do {
            try SafeFile.refuseSpecial(urls)
        } catch {
            NSSound.beep()
            let alert = NSAlert()
            alert.messageText = L("%@: un file non è stato elaborato", action.title)
            alert.informativeText = error.localizedDescription
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
            return
        }
        if case .share(let send) = action.work {
            send(urls)
            return
        }
        // A group dropped on: its options panel, next to the files.
        if case .group(let members) = action.work {
            OptionsPanel.show(title: action.title, members, urls: urls, at: point)
            return
        }
        // Sandbox: the output folders (next to the originals, or the one chosen in Settings) must be allowed first.
        // (Not for what only goes to the clipboard, nor for «Metadati → Leggi», which only shows them.)
        let toClipboard = ["Copia testo", "SHA-256"].contains(action.key)
        guard toClipboard || action.key == "Leggi" || FolderAccess.ensureWritable(urls.map(FileNaming.directory(for:))) else { return }

        // Window actions take over from here: the user finishes the job in the window.
        if case .window(let open) = action.work {
            open(urls)
            return
        }

        // Questions come before the progress window, and cancelling skips the job.
        var work = action.work
        // One file: the hint it carries, if any. Several share one answer, so no single hint belongs to the question.
        let hint = urls.count == 1 ? action.hintReader?(urls[0]) : nil
        if case .asking(let question, let defaultValue, let kind, let ask) = work {
            let answer = kind == .text ? Notice.ask(question, defaultValue: defaultValue)
                : Notice.askPassword(PasswordHint.question(question, hint: hint), twice: kind == .newPassword, withHint: kind == .newPassword)
            guard let answer else { return }
            work = .perFile { try await ask($0, answer) }
        }
        if case .askingAll(let question, let kind, let ask) = work {
            let answer = kind == .text ? Notice.ask(question, defaultValue: "")
                : Notice.askPassword(question, twice: kind == .newPassword, withHint: kind == .newPassword)
            guard let answer else { return }
            work = .batch { try await ask($0, answer) }
        }

        let job = JobCenter.add(title: action.title, detail: urls.count == 1 ? urls[0].lastPathComponent : L("%@ file", urls.count))
        let progress = job.progress
        let control = job

        Task { @MainActor in
            var outputs: [URL] = []
            var errors: [String] = []
            // A translation language not on this Mac: the alert also says how to download it.
            var languageMissing = false
            await JobCenter.waitForTurn(job)

            switch work {
            case .asking, .askingAll, .window, .share, .group:
                break
            case .perFile(let work):
                let files = FileNaming.sortedNaturally(urls)
                for (i, url) in files.enumerated() {
                    if control.cancelled { break }
                    progress.update(done: i, total: files.count, current: url.lastPathComponent)
                    let task = Task.detached(priority: .userInitiated) { try await FileNaming.cleaningUpOnFailure { try await work(url) } }
                    control.task = task
                    do {
                        outputs += try await task.value
                    } catch where control.cancelled || error is CancellationError {
                        break
                    } catch {
                        errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
                        languageMissing = languageMissing || error is LanguagesMissing
                    }
                }
            case .batch(let work):
                if control.cancelled { break }
                progress.update(done: 0, total: 1, current: urls.count == 1 ? urls[0].lastPathComponent : L("%@ file", urls.count))
                let task = Task.detached(priority: .userInitiated) { try await FileNaming.cleaningUpOnFailure { try await work(urls) } }
                control.task = task
                do {
                    outputs = try await task.value
                } catch where control.cancelled || error is CancellationError {
                    // cancelled by the user: nothing to report
                } catch {
                    errors.append(error.localizedDescription)
                    languageMissing = languageMissing || error is LanguagesMissing
                }
            }

            let copied = toClipboard && outputs.isEmpty && errors.isEmpty && !control.cancelled
            let showsResult = (copied || !outputs.isEmpty) && errors.isEmpty && !control.cancelled && Settings.showResultCard
            JobCenter.end(job, keepingCard: showsResult)
            if copied {
                NSSound(named: "Pop")?.play()
                if showsResult {
                    progress.showResult(title: L("Fatto · %@", action.title), detail: action.key == "SHA-256" ? L("Impronta negli appunti") : L("Testo negli appunti"), files: [])
                    JobCenter.closeLater(progress)
                }
            }
            if !outputs.isEmpty {
                JobHistory.record(action.title, outputs: outputs)
                Settings.reveal(outputs)
                if showsResult {
                    let saved = WheelAction.makesSmaller(action.key) ? FileHints.savings(from: urls, to: outputs) : nil
                    let name = outputs.count == 1 ? outputs[0].lastPathComponent : L("%@ file", outputs.count)
                    progress.showResult(title: L("Fatto · %@", action.title), detail: saved ?? name, files: outputs)
                    JobCenter.closeLater(progress)
                }
                if Settings.playSound { NSSound(named: "Glass")?.play() }
                if errors.isEmpty, !control.cancelled { CompletionAnimation.play(at: point) }
            }
            if !errors.isEmpty {
                NSSound.beep()
                let alert = NSAlert()
                alert.messageText = errors.count == 1
                    ? L("%@: un file non è stato elaborato", action.title)
                    : L("%@: %@ file non sono stati elaborati", action.title, errors.count)
                alert.informativeText = errors.prefix(8).joined(separator: "\n")
                if languageMissing { LanguageDownloadHelp.add(to: alert) }
                NSApp.activate(ignoringOtherApps: true)
                LanguageDownloadHelp.answer(alert.runModal(), download: languageMissing)
            }
        }
    }
}
