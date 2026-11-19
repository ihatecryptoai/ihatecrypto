import AppKit
import DeFiYields
import HyperliquidSigning
import IhatecryptoCore
import JupiterSwap
import LLMCatalog
import LLMCore
import SwiftUI
import TradeExecution
import WalletCore

// The window's own chrome around «Студия»: resize edges, the pulse on its border, the traffic lights, the drag area.

/// A panel's left edge, the chat's or the web page's: drag to resize (the right edge stays put), double-click for the
/// other width. `changed` gets the pull, positive to the left.
struct ResizeEdge: View {
    let active: Bool
    let help: String
    let changed: (CGFloat) -> Void
    let ended: () -> Void
    let double: () -> Void
    @State private var hover = false

    var body: some View {
        Capsule().fill(hover || active ? Brand.accent.opacity(0.7) : .clear)
            .frame(width: 4, height: 56)
            .frame(width: 14)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .offset(x: -7)
            .onHover { inside in
                hover = inside
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { changed(-$0.translation.width) }
                .onEnded { _ in ended() })
            .onTapGesture(count: 2, perform: double)
            .help(help)
    }
}

extension Notification.Name {
    /// The canvas was already where the Portfolio button would put it: the window's edge pulses instead.
    static let canvasEdgePulse = Notification.Name("canvasEdgePulse")
}

/// One quiet orange beat around the whole window's edge: the answer to «Portfolio» when the portfolio is
/// already in place. Only the border moves; the boards stay still.
struct EdgePulse: View {
    let trigger: Int

    private struct Wave {
        var opacity = 0.0
        /// How far the glow reaches into the window.
        var spread = 4.0
    }

    var body: some View {
        Color.clear
            .keyframeAnimator(initialValue: Wave(), trigger: trigger) { _, wave in
                // The window's own corners; the outer half of each stroke falls outside it.
                ZStack {
                    ConcentricRectangle().stroke(Brand.accent, lineWidth: 3)
                    ConcentricRectangle().stroke(Brand.accent.opacity(0.4), lineWidth: wave.spread * 2).blur(radius: wave.spread / 2)
                }
                .opacity(wave.opacity)
            } keyframes: { _ in
                KeyframeTrack(\.opacity) {
                    CubicKeyframe(0.8, duration: 0.25)
                    CubicKeyframe(0, duration: 0.75)
                }
                KeyframeTrack(\.spread) {
                    CubicKeyframe(10, duration: 1)
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
    }
}

/// Moves the window's traffic lights into the rail's glass corner: with the title bar hidden they'd sit on its edge.
/// The title bar's container grows to hold them (a button outside it can't be clicked). AppKit lays the title bar out
/// again on resize and after full screen, so they're put back each time.
struct TrafficLights: NSViewRepresentable {
    /// The close button's middle, from the window's top-left.
    static let center = CGPoint(x: 30, y: 30)
    /// The folded rail's middle (window x): the three lights center on it. nil: the close button at `center`.
    var middle: CGFloat?
    /// The close button's middle when `middle` is nil; its double height is the title bar's.
    var center = TrafficLights.center

    func makeNSView(context: Context) -> NSView {
        let probe = Probe()
        probe.center = center
        return probe
    }
    func updateNSView(_ view: NSView, context: Context) {
        guard let probe = view as? Probe, probe.middle != middle else { return }
        probe.middle = middle
        probe.place(animated: true)
    }

    final class Probe: NSView {
        var middle: CGFloat?
        var center = TrafficLights.center
        private var observers: [NSObjectProtocol] = []
        /// The lights are sliding with the rail, or being put in place right now: their frame changes then are ours.
        /// (Without `placing` the close button's own change re-entered place() before the other two had moved, with a
        /// step read from half-moved buttons, until the stack ran out — a crash at launch, 2026-10-11.)
        private var sliding = false
        private var placing = false

        override func viewDidMoveToWindow() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            for name in [NSWindow.didResizeNotification, NSWindow.didExitFullScreenNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.place() }
                })
            }
            // macOS 27 lays the title bar out again by itself, not only on resize: it shrank the container back to its
            // own 32 pt while the lights kept their place, so they stood half above the window. Its frame changing is
            // the one sign of that.
            if let container = window.standardWindowButton(.closeButton)?.superview?.superview {
                container.postsFrameChangedNotifications = true
                observers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: container, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.place() }
                })
            }
            // AppKit also lays the buttons out again without touching the container (the window coming back on screen
            // after a relaunch put them at their default x of 8, 31, 54, beside the rail's edge, 2026-10-11): whatever moves
            // the close button, they go back.
            if let close = window.standardWindowButton(.closeButton) {
                close.postsFrameChangedNotifications = true
                observers.append(NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: close, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { if self?.sliding == false { self?.place() } }
                })
            }
            DispatchQueue.main.async { self.place() }
        }

        func place(animated: Bool = false) {
            guard !placing else { return }
            placing = true
            defer { placing = false }
            guard let window, !window.styleMask.contains(.fullScreen),
                  let close = window.standardWindowButton(.closeButton),
                  let mini = window.standardWindowButton(.miniaturizeButton),
                  let zoom = window.standardWindowButton(.zoomButton),
                  let container = close.superview?.superview else { return }
            let height = 2 * center.y
            let frame = CGRect(x: container.frame.minX, y: window.frame.height - height, width: container.frame.width, height: height)
            // Only a change: setting it posts the frame change place() listens to.
            if container.frame != frame { container.frame = frame }
            let step = mini.frame.minX - close.frame.minX
            let first = middle.map { $0 - (2 * step + close.frame.width) / 2 } ?? center.x - close.frame.width / 2
            let buttons = [close, mini, zoom]
            let origins = buttons.enumerated().map { i, b in CGPoint(x: first + CGFloat(i) * step, y: (height - b.frame.height) / 2) }
            // Already there: moving them again would only post the frame change place() listens to.
            guard zip(buttons, origins).contains(where: { $0.frame.origin != $1 }) else { return }
            // Folding the rail slides them along with it.
            sliding = animated
            NSAnimationContext.runAnimationGroup { context in
                context.duration = animated ? 0.35 : 0
                for (button, origin) in zip(buttons, origins) {
                    if animated { button.animator().setFrameOrigin(origin) } else { button.setFrameOrigin(origin) }
                }
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    self?.sliding = false
                    if animated { self?.place() }
                }
            }
        }
    }
}

/// An empty stretch that moves the window when dragged: the hidden title bar's job.
struct WindowDragArea: View {
    var body: some View {
        Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle()).gesture(WindowDragGesture())
    }
}
