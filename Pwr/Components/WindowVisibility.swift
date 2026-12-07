import AppKit
import SwiftUI

/// Reports whether the hosting window is actually on screen.
///
/// `MenuBarExtra(.window)` keeps its content view alive between openings, so
/// `onAppear`/`onDisappear` aren't a reliable open/close signal. This watches the
/// panel's `NSWindow` directly: key changes, occlusion changes, and ordering out.
struct WindowVisibilityReader: NSViewRepresentable {
    let onChange: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: ObserverView, context: Context) {
        view.onChange = onChange
    }

    final class ObserverView: NSView {
        var onChange: (@MainActor (Bool) -> Void)?
        private var tokens: [NSObjectProtocol] = []
        private var visibleObservation: NSKeyValueObservation?
        private var lastReported: Bool?
        private var occlusionReported = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            tokens.forEach(NotificationCenter.default.removeObserver)
            tokens = []
            visibleObservation = nil
            guard let window else { report(false); return }

            // Ordering in/out flips isVisible synchronously; this is the primary signal.
            visibleObservation = window.observe(\.isVisible) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.evaluate() }
            }

            let names: [Notification.Name] = [
                NSWindow.didBecomeKeyNotification,
                NSWindow.didResignKeyNotification,
                NSWindow.didChangeOcclusionStateNotification,
                NSWindow.willCloseNotification,
            ]
            tokens = names.map { name in
                NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] note in
                    let closing = note.name == NSWindow.willCloseNotification
                    let occlusion = note.name == NSWindow.didChangeOcclusionStateNotification
                    MainActor.assumeIsolated {
                        if occlusion { self?.occlusionReported = true }
                        self?.evaluate(forceHidden: closing)
                    }
                    // Resign-key and occlusion can arrive while the window is still
                    // mid-ordering-out; look again once the current event finishes,
                    // so a close is never missed even if the isVisible KVO doesn't fire.
                    DispatchQueue.main.async { [weak self] in
                        MainActor.assumeIsolated { self?.evaluate() }
                    }
                }
            }
            evaluate()
        }

        private func evaluate(forceHidden: Bool = false) {
            guard let window, !forceHidden, window.isVisible else { report(false); return }
            // Visible-but-fully-covered counts as closed; occlusion is only trusted
            // once the window server has reported it (it starts out empty).
            let occluded = occlusionReported && !window.occlusionState.contains(.visible)
            report(!occluded)
        }

        private func report(_ visible: Bool) {
            guard visible != lastReported else { return }
            lastReported = visible
            onChange?(visible)
        }

        isolated deinit {
            tokens.forEach(NotificationCenter.default.removeObserver)
        }
    }
}
