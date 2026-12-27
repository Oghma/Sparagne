import AppKit
import SwiftUI

/// Where a click can land in the grid, in the grid's own coordinates, as last
/// laid out. A reference rather than state: the frames move as the sheet
/// scrolls, and nothing has to be drawn again for that.
final class GridFrames {
    /// The scroll view.
    var viewport = CGRect.zero
    /// The lines inside it, which move with the scroll.
    var content = CGRect.zero
    /// The CATEGORY and ENVELOPE lists while they are open.
    var categoryList: CGRect?
    var envelopeList: CGRect?
    /// The grid's window, whose first responder says where the keyboard
    /// went (`LedgerGrid.focusMoved`).
    weak var window: NSWindow?
}

/// Sees every left click in the grid's window before the window hands it
/// on, while `isWatching`, and tells `onClick` with the point in the grid's
/// coordinates; the click always goes on. A click on a scroll bar is the
/// scroll bar's and never told. It also tells `frames` which window the grid
/// is in, and `onKeyboardLost` when that window's keyboard goes to no view
/// at all.
struct GridClickWatcher: NSViewRepresentable {
    let frames: GridFrames
    let isWatching: Bool
    let onClick: (CGPoint) -> Void
    let onKeyboardLost: () -> Void

    func makeNSView(context: Context) -> GridClickWatcherView {
        let view = GridClickWatcherView()
        view.frames = frames
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: GridClickWatcherView, context: Context) {
        view.isWatching = isWatching
        view.onClick = onClick
        view.onKeyboardLost = onKeyboardLost
    }

    static func dismantleNSView(_ view: GridClickWatcherView, coordinator: ()) {
        view.stop()
    }
}

/// The watcher's view, behind the whole grid so its bounds are the grid's.
/// Measured from the top left, as SwiftUI measures.
final class GridClickWatcherView: NSView {
    var frames: GridFrames?
    var isWatching = false
    var onClick: ((CGPoint) -> Void)?
    /// The window's keyboard went to no view at all, while `isWatching`.
    var onKeyboardLost: (() -> Void)?
    private var monitor: Any?
    private var responder: NSKeyValueObservation?

    override var isFlipped: Bool { true }

    /// Never the target of a click itself.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        frames?.window = window
        stop()
        guard window != nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, self.isWatching, event.window === self.window else { return event }
            if self.isOnScroller(event) { return event }
            self.onClick?(self.convert(event.locationInWindow, from: nil))
            return event
        }
        // A field taken out of the window with its row, as the lazy sheet
        // scrolls, leaves the keyboard to the window itself, and SwiftUI's
        // focus does not say so. Told after the change, which comes in the
        // middle of a layout.
        responder = window?.observe(\.firstResponder) { [weak self] _, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.isWatching, let window = self.window,
                          window.firstResponder == nil || window.firstResponder === window
                    else { return }
                    self.onKeyboardLost?()
                }
            }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        responder = nil
    }

    private func isOnScroller(_ event: NSEvent) -> Bool {
        guard let content = window?.contentView else { return false }
        // `hitTest` takes the point in the coordinates of the view's parent.
        let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        var view = content.hitTest(point)
        while let current = view {
            if current is NSScroller { return true }
            view = current.superview
        }
        return false
    }
}
