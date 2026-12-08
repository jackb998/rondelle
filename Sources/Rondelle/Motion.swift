import AppKit
import SwiftUI

/// One set of durations and curves for the whole app, so that things that appear, move and leave feel alike.
/// Things enter with ease-out (fast start, soft landing) and leave with ease-in; what moves on screen eases both ways.
@MainActor
enum Motion {
    /// Fades of small things: the wheel, a card, a highlight.
    nonisolated static let quick: TimeInterval = 0.12
    /// Something changing place or size.
    nonisolated static let standard: TimeInterval = 0.2
    /// A whole panel or page.
    nonisolated static let slow: TimeInterval = 0.3

    /// A strong ease-out (fast start, long soft landing) for everything that appears, leaves or moves: a plain ease-in starts slowly
    /// and feels sluggish on short fades.
    static let enter = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
    static let exit = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
    static let move = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)

    /// Off with «Animazione di apertura» unticked in Settings or «Riduci movimento» on in macOS.
    static var enabled: Bool { Settings.animate && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    static var swiftUIMove: Animation { .timingCurve(0.23, 1, 0.32, 1, duration: standard) }
    static var swiftUIQuick: Animation { .timingCurve(0.23, 1, 0.32, 1, duration: quick) }
    static var swiftUISlow: Animation { .timingCurve(0.23, 1, 0.32, 1, duration: slow) }

    /// What the user touches (the practice wheel in the tutorial) follows springs, which start from the current value and can be
    /// redirected at any moment. Two families only: settled (no overshoot) and released (a little bounce, for a drop or a cancel,
    /// where the gesture carried momentum). With Reduce Motion on, a short fade instead.
    static var spring: Animation { reduced ? .easeOut(duration: 0.15) : .spring(response: 0.4, dampingFraction: 1) }
    static var springReleased: Animation { reduced ? .easeOut(duration: 0.15) : .spring(response: 0.45, dampingFraction: 0.8) }
    private static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// A window that fades in or out (at once with the motion off). `then` runs when it has arrived.
    static func fade(_ window: NSWindow, to alpha: CGFloat, duration: TimeInterval = quick, then: (@MainActor () -> Void)? = nil) {
        guard enabled else {
            window.alphaValue = alpha
            then?()
            return
        }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            context.timingFunction = alpha > window.alphaValue ? enter : exit
            window.animator().alphaValue = alpha
        }, completionHandler: { MainActor.assumeIsolated { then?() } })
    }
}
