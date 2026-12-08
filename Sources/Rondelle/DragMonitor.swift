import AppKit

/// Detects "the user is dragging files while holding Shift" (or the key chosen in Settings) anywhere on screen.
///
/// Polls instead of using global event monitors, so it needs no Accessibility or Input Monitoring
/// permission: the mouse button and modifier state are public, and every drag in macOS writes
/// to the shared drag pasteboard, whose change count tells us a new drag has started.
@MainActor
final class DragMonitor {
    var onBegin: (([URL], WheelMode) -> Void)?
    var onModeChange: ((WheelMode) -> Void)?
    var onEnd: (() -> Void)?

    private let dragPasteboard = NSPasteboard(name: .drag)
    private var timer: Timer?
    private var baseline = 0
    private var wasPressed = false
    private var active = false
    private var mode = WheelMode.convert
    private var heldFlags: NSEvent.ModifierFlags = []

    private static func buttonDown() -> Bool {
        #if DEBUG
        if let debugPressed { return debugPressed }
        #endif
        return NSEvent.pressedMouseButtons & 1 != 0
    }
    #if DEBUG
    static var debugPressed: Bool?
    #endif

    /// Looking 30 times a second is enough to notice the button going down; while it is down, 120 times: the wheel
    /// then opens within 8 ms of the drag, and switching wheel with a key follows the key at once.
    static let idleInterval = 1.0 / 30.0, pressedInterval = 1.0 / 120.0
    #if DEBUG
    private(set) var debugInterval = 0.0
    func debugTick() { tick() }
    #endif

    func start() {
        baseline = dragPasteboard.changeCount
        schedule(Self.idleInterval)
    }

    private func schedule(_ interval: TimeInterval) {
        timer?.invalidate()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // At rest the system may group the wake-ups with others; during a press it must be on time.
        timer.tolerance = interval == Self.idleInterval ? interval / 4 : 0
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        #if DEBUG
        debugInterval = interval
        #endif
    }

    private func tick() {
        let pressed = Self.buttonDown()
        defer { wasPressed = pressed }
        if pressed != wasPressed { schedule(pressed ? Self.pressedInterval : Self.idleInterval) }

        guard pressed else {
            if wasPressed {
                baseline = dragPasteboard.changeCount
                if active {
                    active = false
                    onEnd?()
                }
            }
            return
        }

        let flags = NSEvent.modifierFlags
        let held = Settings.mode(for: flags)

        if active {
            // Only a key press switches (Settings.switchMode): the keys can be let go and the wheel stays.
            defer { heldFlags = flags }
            if let next = Settings.switchMode(from: heldFlags, to: flags), next != mode {
                mode = next
                onModeChange?(next)
            }
            return
        }

        // Only touch the pasteboard (an IPC call) while a wheel's keys are held during a press.
        guard !Settings.paused, let current = held, dragPasteboard.changeCount != baseline else { return }
        let urls = dragPasteboard.readObjects(forClasses: [NSURL.self],
                                              options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return }
        active = true
        mode = current
        heldFlags = flags
        onBegin?(urls, current)
    }
}
