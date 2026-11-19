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

// The wallet rail on the left of «Студия» (Studio.swift): balance, actions, the canvases' list and the brand pieces it draws.

// MARK: Rail
/// A new version is out (Workspace.updateReady): by the logo until it's installed; a click opens Sparkle's window with
/// its notes and Install.
struct UpdateTag: View {
    let version: String
    var compact = false
    /// The folded rail's full width, at its foot by the profile (the owner, 2026-10-26: «лучше расположить вот… и на всю
    /// ширину»).
    var wide = false

    var body: some View {
        Button { Updater.shared.check() } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.down.circle.fill")
                if !compact { Text(version).lineLimit(1) }
            }
            .fixedSize()
            .font(.ui(wide ? 11.5 : 10, .bold)).foregroundStyle(Brand.accentInk)
            .padding(.horizontal, compact ? 4 : 6)
            .frame(maxWidth: wide ? .infinity : nil).frame(height: wide ? 30 : 18)
            .background(Capsule().fill(Brand.accent.opacity(0.16)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain).pointerStyle(.link)
        .help("ihatecrypto \(version) is out: see what's new and install it")
        .accessibilityLabel("Update to ihatecrypto \(version)")
    }
}

/// «DEV» by the logo of the development copy (`Flavor`), beside the working one: nobody types into the wrong window.
struct DevTag: View {
    var body: some View {
        Text(Flavor.tag).font(.ui(10, .bold)).foregroundStyle(Brand.accentInk)
            .padding(.horizontal, 6).frame(height: 18)
            .background(Capsule().fill(Brand.accent.opacity(0.16)))
            .help("The development copy: its own wallets, settings and data. The working ihatecrypto is a separate app.")
    }
}

struct StudioRail: View {
    @Environment(Workspace.self) private var ws
    @Environment(\.colorScheme) private var scheme
    @AppStorage("railCollapsed") private var collapsed = true
    /// The width while the edge is being dragged; nil when resting.
    @State private var dragWidth: CGFloat?
    @State private var edgeHover = false
    @State private var canvasesOpen = false
    @State private var balanceHover = false
    private var balanceHidden: Bool { BalanceEye.shared.hidden }
    /// The wallet button sits in the balance block but isn't the balance: over it «Updated … ago» stays hidden.
    @State private var walletHover = false
    /// The folded rail's coin was clicked: the balances are being read again.
    @State private var refreshing = false
    /// In full screen the traffic lights are up in the menu bar's strip: the rail's first row is free for the logo.
    @State private var fullScreen = false
    /// The folded strip leaves room on both sides of the traffic lights.
    static let narrowWidth: CGFloat = 92, wideWidth: CGFloat = 280

    private var width: CGFloat { dragWidth ?? (collapsed ? Self.narrowWidth : Self.wideWidth) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Past the middle the wide rail shows; below it, the strip. The wide rail stands still: the widening edge
            // uncovers it and it fades in a beat later; folding, it fades out quickly. Nothing slides.
            if width < 170 {
                narrow.frame(width: Self.narrowWidth)
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .leading)))
            } else {
                wide.frame(width: max(width, 220))
                    .transition(.asymmetric(insertion: .opacity.animation(.easeOut(duration: 0.25).delay(0.08)),
                                            removal: .opacity.animation(.easeOut(duration: 0.12))))
            }
        }
        .frame(width: width, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        .animation(StudioView.spring, value: collapsed)
        // The rail is built again when Settings closes, possibly already in full screen: ask the window, then follow it.
        .onAppear { fullScreen = NSApp.windows.contains { $0.styleMask.contains(.fullScreen) } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { _ in fullScreen = true }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { _ in fullScreen = false }
        // Glass picks its own light or dark look from what's behind it; the rail's text follows the window instead.
        .environment(\.colorScheme, scheme)
        // Liquid Glass: the rail floats over the canvas's ground.
        .measuredGlass(.regular.tint(Brand.glassTint), in: RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        .overlay(alignment: .trailing) {
            // The edge: drag to collapse or expand; a spring settles it on the nearer width. It shows under the pointer.
            Capsule().fill(edgeHover || dragWidth != nil ? Brand.accent.opacity(0.8) : .clear)
                .frame(width: 3, height: 56)
                .frame(maxHeight: .infinity)
                .frame(width: 12)
                .offset(x: 6)
                .contentShape(Rectangle())
                .onHover { inside in
                    edgeHover = inside
                    if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                }
                .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { v in
                        let base = collapsed ? Self.narrowWidth : Self.wideWidth
                        withAnimation(.interactiveSpring) { dragWidth = min(340, max(Self.narrowWidth, base + v.translation.width)) }
                    }
                    .onEnded { v in
                        let base = collapsed ? Self.narrowWidth : Self.wideWidth
                        let landing = base + v.predictedEndTranslation.width
                        withAnimation(StudioView.spring) {
                            collapsed = landing < (Self.narrowWidth + Self.wideWidth) / 2
                            dragWidth = nil
                        }
                    })
                .help("Drag to collapse or expand the wallet")
        }
    }

    static let radius: CGFloat = 24

    /// The first row's top: its middle lines up with the traffic lights (the rail starts 10 below the window's top).
    private let lightsTop = TrafficLights.center.y - 10 - Self.lightsRow / 2
    static let lightsRow: CGFloat = 28

    private var collapseButton: some View {
        Button { withAnimation(StudioView.spring) { collapsed = true } } label: { Image(systemName: "sidebar.left") }
            .buttonStyle(.hoverIcon).help("Collapse the sidebar")
    }

    /// Top padding: under the traffic lights' row in a window, a plain margin in full screen.
    private var top: CGFloat { fullScreen ? 14 : lightsTop }

    private var wide: some View {
        VStack(alignment: .leading, spacing: 16) {
            // The traffic lights are on this row; its empty part drags the window, as a title bar would.
            if !fullScreen {
                HStack {
                    WindowDragArea()
                    collapseButton
                }
                .frame(height: Self.lightsRow)
            }
            HStack(spacing: 8) {
                WhatsNewLogo()
                Text("ihatecrypto").font(.brand(19)).lineLimit(1).fixedSize()
                if Flavor.dev { DevTag() }
                // Beside «DEV» only the arrow fits.
                if let version = ws.updateReady { UpdateTag(version: version, compact: Flavor.dev) }
                Spacer(minLength: 0)
                if fullScreen { collapseButton }
            }
            // The balance and its buttons stay put; only the canvases scroll, in the room left above the profile.
            // Places, positions, closed trades and favorites are on the canvas.
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Balance").font(.ui(12)).foregroundStyle(.secondary)
                    // Before the refresh: the freshness line that opens after it would push the eye along.
                    Button { BalanceEye.shared.hidden.toggle() } label: { Image(systemName: balanceHidden ? "eye.slash" : "eye") }
                        .buttonStyle(HoverIconStyle(size: 18))
                        .help(balanceHidden ? "Show the balance" : "Hide the balance")
                        .accessibilityLabel(balanceHidden ? "Show the balance" : "Hide the balance")
                    BalanceFreshness(hovering: balanceHover && !walletHover)
                    Spacer(minLength: 4)
                    // Keeps its whole name: the freshness line gives way, not «Led…».
                    WalletChip().layoutPriority(1).onHover { walletHover = $0 }
                }
                // Both wallets: what went to Automation is still the user's (AutomationViews.swift).
                BalanceAmount(font: .ui(32, .semibold), mask: "$•••••", skeleton: CGSize(width: 150, height: 34)).tracking(-0.6)
                if ws.balanceReady, let auto = ws.automationUSD, auto >= Decimal(string: "0.01")!, let main = ws.total {
                    AutomationSplit(main: main, automation: auto)
                }
                if !ws.positions.isEmpty, !balanceHidden {
                    Text("\(signed(ws.positionsPnl)) in positions").font(.ui(12, .semibold))
                        .foregroundStyle(ws.positionsPnl < 0 ? Brand.loss : Brand.profit)
                }
            }
            .padding(.horizontal, 4)
            .onHover { balanceHover = $0 }
            // The loaded balance fades in instead of popping up.
            .animation(.easeOut(duration: 0.35), value: ws.balanceReady)
            RailActions()
            CanvasList()
            ProfileMenu(compact: false)
        }
        .padding(.horizontal, 14).padding(.top, top).padding(.bottom, 12)
    }

    /// Folded: a strip of round glass buttons, the logo on top and the profile at the bottom.
    private var narrow: some View {
        VStack(spacing: 8) {
            // The traffic lights' row, which also drags the window.
            if !fullScreen { WindowDragArea().frame(height: Self.lightsRow) }
            // The coin and the balance, above the orange Top up button: a click reads the balances again. The coin works
            // on it and the number fades until it's done; nothing else moves.
            Button {
                refreshing = true
                Task { await ws.refresh(); refreshing = false }
            } label: {
                VStack(spacing: 8) {
                    BrandLogo(size: 34, mood: refreshing ? .thinking : .idle, animated: true)
                    if Flavor.dev { DevTag() }
                    VStack(spacing: 1) {
                        BalanceAmount(font: .ui(11, .semibold), mask: "$•••", skeleton: CGSize(width: 44, height: 11)).lineLimit(1).minimumScaleFactor(0.7)
                        if !ws.positions.isEmpty, !balanceHidden {
                            Text(signed(ws.positionsPnl)).font(.ui(10, .semibold))
                                .foregroundStyle(ws.positionsPnl < 0 ? Brand.loss : Brand.profit)
                        }
                    }
                    .opacity(refreshing ? 0.4 : 1)
                    .animation(.easeOut(duration: 0.2), value: refreshing)
                }
                .padding(.vertical, 6).frame(width: 76)
            }
            .buttonStyle(LitBlock())
            .disabled(refreshing)
            .help(refreshing ? "Updating the balance…" : "Balance — click to update it")
            WalletChip(compact: true)
            Divider().frame(width: 32)
            RailActions(compact: true)
            Divider().frame(width: 32)
            Button("Canvases") { canvasesOpen.toggle() }
                .buttonStyle(RailRound(icon: "rectangle.stack", title: "Canvases", on: canvasesOpen)).help("Canvases")
                .popover(isPresented: $canvasesOpen, arrowEdge: .trailing) {
                    CanvasList { canvasesOpen = false }.frame(width: 280, height: 380).padding(14)
                }
            Button("New canvas") { withAnimation(StudioView.spring) { ws.newCanvas() } }
                .buttonStyle(RailRound(icon: "plus", title: "New", dashed: true)).help("New canvas").disabled(ws.busy)
            Spacer(minLength: 0)
            if let version = ws.updateReady { UpdateTag(version: version, wide: true).frame(width: 76) }
            Button("Expand the sidebar") { withAnimation(StudioView.spring) { collapsed = false } }
                .buttonStyle(RailRound(icon: "sidebar.left", plain: true)).help("Expand the sidebar")
            ProfileMenu(compact: true)
        }
        .padding(.top, top).padding(.bottom, 12)
    }

    /// Every section of the rail but the canvases shows this many rows, then «Show N more».
    static let railLimit = 4
}

/// «Show 3 more» under a rail list cut to its first few rows; «Show less» folds it back.
struct RailMore: View {
    let total: Int
    @Binding var expanded: Bool

    var body: some View {
        if total > StudioRail.railLimit {
            Button { withAnimation(.snappy) { expanded.toggle() } } label: {
                Label(expanded ? "Show less" : "Show \(total - StudioRail.railLimit) more", systemImage: expanded ? "chevron.up" : "chevron.down")
                    .font(.ui(10, .semibold)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8).padding(.vertical, 4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).pointerStyle(.link)
        }
    }
}

/// A grey block with a slow light sweep: where a number is about to appear, so nothing pops up from nowhere.
struct Skeleton: View {
    var width: CGFloat? = nil
    var height: CGFloat = 12
    var radius: CGFloat = 6

    var body: some View {
        RoundedRectangle(cornerRadius: radius)
            .fill(Color.primary.opacity(0.07))
            .overlay { LightSweep(radius: radius).allowsHitTesting(false) }
            .frame(width: width, height: height)
            .accessibilityElement().accessibilityLabel("Loading")
    }
}

/// The balance wherever it shows (sidebar, portfolio, menu bar): both wallets once every read is in (`balanceReady`).
/// Until then this wallet's last full balance, faded under the skeleton's light; the skeleton when it never had one.
struct BalanceAmount: View {
    @Environment(Workspace.self) private var ws
    let font: Font
    /// What stands for the amount while the balance is hidden; nil = its digits as dots.
    var mask: String? = nil
    var skeleton = CGSize(width: 110, height: 22)

    private func shown(_ usd: Decimal?) -> String {
        guard BalanceEye.shared.hidden else { return usd.map(Fmt.usd) ?? "—" }
        return mask ?? Fmt.dots(usd.map(Fmt.usd) ?? "—")
    }

    var body: some View {
        if ws.balanceReady {
            Text(shown(ws.balance)).font(font).monospacedDigit()
        } else if let last = ws.lastBalance[ws.activeWalletID ?? ""] {
            Text(shown(last)).font(font).monospacedDigit().opacity(0.4)
                .overlay { LightSweep(radius: 6).allowsHitTesting(false) }
                .help("Updating: the last full balance until every network answers")
                .accessibilityLabel("Updating, last balance \(shown(last))")
        } else {
            Skeleton(width: skeleton.width, height: skeleton.height, radius: skeleton.height / 3)
        }
    }
}

// Motion drawn by Core Animation. A SwiftUI repeatForever or TimelineView lays out and draws the whole window again on
// every frame (≈ 13 ms of main thread with the canvas, the chat and the rail in one window, measured), so a pulse at
// 120 Hz kept the main thread full and everything else stuttered. A layer animation runs in the render server: the
// app does nothing per frame. Each view lets clicks through and sets its colors again when the window turns light or dark.
// Not on the panned canvas for long: an AppKit view that moves with a pan makes AppKit work out the window's drag regions
// on every step, asking SwiftUI's focus system each time (RingPulse, RouteCards.swift). The skeletons there last seconds.

/// A rounded border whose opacity breathes, 0.9 s each way.
struct BreathingBorder: NSViewRepresentable {
    let color: Color
    let radius: CGFloat
    var lineWidth: CGFloat = 1.5
    var low: Float = 0.35
    var high: Float = 1
    /// How many breaths before it holds still at `high` (a half one ends there); endless by default.
    var breaths: Float = .infinity

    func makeNSView(context: Context) -> Layered { Layered() }
    func updateNSView(_ view: Layered, context: Context) {
        view.breaths = breaths
        view.color = NSColor(color)
        view.radius = radius
        view.lineWidth = lineWidth
        view.range = (low, high)
        view.needsLayout = true
    }

    final class Layered: NSView {
        var color = NSColor.clear, radius: CGFloat = 0, lineWidth: CGFloat = 1, range: (Float, Float) = (0, 1)
        var breaths: Float = .infinity
        private let edge = CALayer()
        private var animated: (Float, Float)?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.addSublayer(edge)
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidChangeEffectiveAppearance() { needsLayout = true }
        override func viewDidMoveToWindow() { animated = nil; needsLayout = true }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            edge.frame = bounds
            edge.cornerRadius = radius
            edge.cornerCurve = .continuous
            edge.borderWidth = lineWidth
            effectiveAppearance.performAsCurrentDrawingAppearance { edge.borderColor = color.cgColor }
            edge.opacity = range.1
            CATransaction.commit()
            // A layer leaving its window loses its animations: it gets them again when it's back.
            guard window != nil, animated.map({ $0 != range }) ?? true else { return }
            let breath = CABasicAnimation(keyPath: "opacity")
            breath.fromValue = range.0
            breath.toValue = range.1
            breath.duration = 0.9
            breath.autoreverses = true
            breath.repeatCount = breaths
            breath.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            edge.add(breath, forKey: "breath")
            animated = range
        }
    }
}

/// The skeleton's slow light sweep, left to right every 1.3 s.
private struct LightSweep: NSViewRepresentable {
    let radius: CGFloat

    func makeNSView(context: Context) -> Layered { Layered() }
    func updateNSView(_ view: Layered, context: Context) { view.radius = radius; view.needsLayout = true }

    final class Layered: NSView {
        var radius: CGFloat = 0
        private let light = CAGradientLayer()
        private var animatedWidth: CGFloat?

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
            light.startPoint = CGPoint(x: 0, y: 0.5)
            light.endPoint = CGPoint(x: 1, y: 0.5)
            layer?.addSublayer(light)
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidChangeEffectiveAppearance() { needsLayout = true }
        override func viewDidMoveToWindow() { animatedWidth = nil; needsLayout = true }

        override func layout() {
            super.layout()
            let w = bounds.width
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer?.cornerRadius = radius
            light.bounds = CGRect(x: 0, y: 0, width: w * 0.6, height: bounds.height)
            light.position = CGPoint(x: -w * 0.3, y: bounds.midY)
            effectiveAppearance.performAsCurrentDrawingAppearance {
                let tint = NSColor.labelColor.withAlphaComponent(0.09).cgColor
                light.colors = [NSColor.clear.cgColor, tint, NSColor.clear.cgColor]
            }
            CATransaction.commit()
            guard window != nil, w > 0, animatedWidth != w else { return }
            let sweep = CABasicAnimation(keyPath: "position.x")
            sweep.fromValue = -w * 0.3
            sweep.toValue = w * 1.3
            sweep.duration = 1.3
            sweep.repeatCount = .infinity
            light.add(sweep, forKey: "sweep")
            animatedWidth = w
        }
    }
}

/// Three dots breathing in turn, 7 pt with 5 pt between them.
struct BreathingDots: NSViewRepresentable {
    static let size = CGSize(width: 31, height: 7)

    func makeNSView(context: Context) -> Layered { Layered() }
    func updateNSView(_ view: Layered, context: Context) {}

    final class Layered: NSView {
        private let row = CAReplicatorLayer(), dot = CALayer()
        private var animating = false

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            dot.frame = CGRect(x: 0, y: 0, width: 7, height: 7)
            dot.cornerRadius = 3.5
            dot.opacity = 0.3
            row.instanceCount = 3
            row.instanceTransform = CATransform3DMakeTranslation(12, 0, 0)
            row.instanceDelay = 0.18
            row.addSublayer(dot)
            layer?.addSublayer(row)
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidChangeEffectiveAppearance() { needsLayout = true }
        override func viewDidMoveToWindow() { animating = false; needsLayout = true }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            row.frame = bounds
            effectiveAppearance.performAsCurrentDrawingAppearance { dot.backgroundColor = NSColor.secondaryLabelColor.cgColor }
            CATransaction.commit()
            guard window != nil, !animating else { return }
            let breath = CABasicAnimation(keyPath: "opacity")
            breath.fromValue = 0.3
            breath.toValue = 1
            breath.duration = 0.63
            breath.autoreverses = true
            breath.repeatCount = .infinity
            breath.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            dot.add(breath, forKey: "breath")
            animating = true
        }
    }
}

/// The mascot's moving face: frames Core Animation plays once (`BrandLogo.film`), with no SwiftUI update a frame.
struct MascotFilm: NSViewRepresentable {
    let frames: [CGImage]

    func makeNSView(context: Context) -> Layered { Layered(frames: frames) }
    func updateNSView(_ view: Layered, context: Context) {}

    final class Layered: NSView {
        private let film = CALayer()
        private let frames: [CGImage]

        init(frames: [CGImage]) {
            self.frames = frames
            super.init(frame: .zero)
            wantsLayer = true
            film.contents = frames.first
            film.contentsGravity = .resize
            layer?.addSublayer(film)
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            guard window != nil, film.animation(forKey: "film") == nil, frames.count > 1 else { return }
            let play = CAKeyframeAnimation(keyPath: "contents")
            play.values = frames
            play.calculationMode = .discrete
            play.duration = Double(frames.count) / BrandLogo.filmFPS
            play.fillMode = .forwards
            play.isRemovedOnCompletion = false
            film.add(play, forKey: "film")
        }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            film.frame = bounds
            CATransaction.commit()
        }
    }
}

/// «+$0,48» / «−$0,25».
func signed(_ d: Decimal) -> String { d < 0 ? Fmt.usd(d) : "+" + Fmt.usd(d) }

/// The eye by «Balance» (the owner, 2026-10-15): closed, the wallet's amounts show as dots on the rail, in the portfolio
/// and on the canvas's boards. A move's own card keeps its numbers: what gets signed is always seen.
@Observable final class BalanceEye {
    static let shared = BalanceEye()
    var hidden = UserDefaults.standard.bool(forKey: "balanceHidden") {
        didSet { UserDefaults.standard.set(hidden, forKey: "balanceHidden") }
    }
}

/// An amount as shown: while the eye is closed every number in it but a percentage is dots («worth ••• · +4.2%»).
/// Read in a body, it redraws the view when the eye turns. Only for what's drawn: commands and the model's context
/// keep their numbers.
func masked(_ text: String) -> String {
    BalanceEye.shared.hidden ? Fmt.dots(text) : text
}

/// ihatecrypto's logo: an orange coin with a ridged edge that rolls its eyes («even crypto hates crypto»). The same
/// coin is the assistant's face in the chat, and its expression says what it's doing.
struct BrandLogo: View {
    /// idle: the brand's eye-roll, still. The rest are the assistant's states from the brand board: waiting for Confirm,
    /// building the route, done, error; and tuning (brows up, looking down at an open menu or Settings), listening;
    /// asleep, eyes shut, on the lock screen.
    enum Mood { case idle, waiting, thinking, done, error, tuning, listening, asleep }
    var size: CGFloat = 34
    var mood: Mood = .idle
    /// The chat's avatar moves: the eyes roll while it waits for Confirm, the ridge turns and the eyes look around while
    /// it builds the route, a hop when it's done, a shake on an error. The rail's logo stays still.
    var animated = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// While the window is in the background nobody sees it move, so it holds still.
    @Environment(\.appearsActive) private var windowActive
    @Environment(\.displayScale) private var displayScale
    /// Bumped on every change of mood: it plays the hop or the shake.
    @State private var kick = 0
    /// A new mood moves for a few seconds, then the coin rests: a card can wait minutes for Confirm, and a model minutes
    /// for its answer (the dots go on showing that), with every frame redrawing the window.
    @State private var moving = true

    private struct Pose { var scale = 1.0, x = 0.0, y = 0.0 }

    var body: some View {
        let live = animated && !reduceMotion && moving && windowActive && [.waiting, .thinking, .listening].contains(mood)
        // The moving face is a film Core Animation plays (`MascotFilm`): through a TimelineView each of its 30 frames a
        // second redrew the whole window, ≈ 20 % of the main thread while a model answered (measured 2026-10-16).
        Group {
            if Render.classic {
                TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !live)) { timeline in
                    let t = live ? timeline.date.timeIntervalSinceReferenceDate : 0
                    Canvas { context, s in draw(&context, s, t: t) }
                }
            } else {
                Canvas { context, s in draw(&context, s, t: 0) }
                    .opacity(live ? 0 : 1)
                    .overlay { if live { MascotFilm(frames: Self.film(mood: mood, size: size, scale: displayScale)).id(mood) } }
            }
        }
        .frame(width: size, height: size)
        .keyframeAnimator(initialValue: Pose(), trigger: kick) { content, pose in
            content.scaleEffect(pose.scale).offset(x: pose.x * size / 30, y: pose.y * size / 30)
        } keyframes: { _ in
            KeyframeTrack(\.scale) {
                CubicKeyframe(mood == .done ? 1.2 : mood == .error ? 1 : 1.1, duration: 0.14)
                SpringKeyframe(1, duration: 0.5, spring: .bouncy)
            }
            KeyframeTrack(\.y) {
                CubicKeyframe(mood == .done ? -7 : 0, duration: 0.16)
                SpringKeyframe(0, duration: 0.5, spring: .bouncy)
            }
            KeyframeTrack(\.x) {
                let a = mood == .error ? 4.0 : 0
                for side in [-1.0, 1, -1, 1, -0.5] { CubicKeyframe(a * side, duration: 0.06) }
                CubicKeyframe(0, duration: 0.06)
            }
        }
        .onChange(of: mood) { if animated && !reduceMotion { kick += 1 } }
        .task(id: mood) {
            moving = true
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { moving = false }
        }
        .accessibilityLabel("ihatecrypto")
    }

    /// The few seconds a mood moves, 30 frames a second, drawn once (one sheet, cut into frames) and kept.
    private static var films: [String: [CGImage]] = [:]
    static let filmFPS = 30.0

    static func film(mood: Mood, size: CGFloat, scale: CGFloat) -> [CGImage] {
        let key = "\(mood) \(size) \(scale)"
        if let film = films[key] { return film }
        let count = 120, columns = 12
        let logo = BrandLogo(size: size, mood: mood)
        let sheet = Canvas { context, _ in
            for i in 0..<count {
                var cell = context
                cell.translateBy(x: CGFloat(i % columns) * size, y: CGFloat(i / columns) * size)
                logo.draw(&cell, CGSize(width: size, height: size), t: Double(i) / filmFPS)
            }
        }
        .frame(width: size * CGFloat(columns), height: size * CGFloat((count + columns - 1) / columns))
        let renderer = ImageRenderer(content: sheet)
        renderer.scale = scale
        guard let image = renderer.cgImage else { return [] }
        let px = size * scale
        let film = (0..<count).compactMap { i in
            image.cropping(to: CGRect(x: CGFloat(i % columns) * px, y: CGFloat(i / columns) * px, width: px, height: px))
        }
        films[key] = film
        return film
    }

    /// Drawn on a 140-point grid, the same as the brand boards; `t` (seconds) moves the eyes, mouth and ridge.
    private func draw(_ context: inout GraphicsContext, _ s: CGSize, t: Double) {
        let k = s.width / 140
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * k, y: y * k) }
        func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat) -> Path { Path(ellipseIn: CGRect(x: (x - r) * k, y: (y - r) * k, width: 2 * r * k, height: 2 * r * k)) }
        let ink = GraphicsContext.Shading.color(Brand.onAccent)
        let line = StrokeStyle(lineWidth: 8 * k, lineCap: .round, lineJoin: .round)
        context.fill(circle(70, 70, 64), with: .color(Brand.accent))
        // The ridged edge, a dashed ring over the rim that turns while the route is being built, and the inner rim.
        let spin = mood == .thinking ? CGFloat(t * 18) : 0
        context.stroke(circle(70, 70, 62), with: ink, style: StrokeStyle(lineWidth: 9 * k, dash: [7 * k, 7 * k], dashPhase: spin * k))
        context.stroke(circle(70, 70, 52), with: ink, lineWidth: 3.5 * k)
        var face = Path()
        switch mood {
        case .idle, .waiting, .thinking:
            // Where the pupils look, as an angle over the eye: up and to the right is the eye-roll. Waiting, they
            // roll back and forth over the top; building the route, they look around up and to the left.
            let a = switch mood {
            case .waiting: 1.1 + 0.55 * sin(t * 2.2)
            case .thinking: 2.25 + 0.5 * sin(t * 3.1)
            default: 1.1
            }
            for x in [50.0, 90.0] {
                context.fill(circle(x, 62, 17), with: .color(.white))
                context.stroke(circle(x, 62, 17), with: ink, lineWidth: 5 * k)
                context.fill(circle(x + 9 * cos(a), 62 - 9 * sin(a), 8), with: ink)
            }
            if mood == .thinking {
                let w = 3 * sin(t * 6)
                face.move(to: p(52, 98))
                face.addQuadCurve(to: p(64, 98), control: p(58, 92 - w))
                face.addQuadCurve(to: p(76, 98), control: p(70, 104 + w))
                face.addQuadCurve(to: p(88, 98), control: p(82, 92 - w))
            } else {
                face.move(to: p(54, 98)); face.addQuadCurve(to: p(86, 96), control: p(70, 92))
            }
        case .tuning, .listening:
            // Tuning: brows up, the eyes down and to the left at the menu, a small «o». Listening: eyes ahead, the «o»
            // opening and closing as if taking the words in.
            let (dx, dy): (CGFloat, CGFloat) = mood == .tuning ? (-3, 6) : (0, 0)
            for x in [50.0, 90.0] {
                context.fill(circle(x, 62, 17), with: .color(.white))
                context.stroke(circle(x, 62, 17), with: ink, lineWidth: 5 * k)
                context.fill(circle(x + dx, 62 + dy, 8), with: ink)
            }
            if mood == .tuning {
                face.move(to: p(34, 36)); face.addQuadCurve(to: p(62, 36), control: p(48, 28))
                face.move(to: p(78, 36)); face.addQuadCurve(to: p(106, 36), control: p(92, 28))
            }
            let r = mood == .tuning ? 6 : 6 + 2.5 * abs(sin(t * 5))
            context.stroke(circle(70, 97, r), with: ink, lineWidth: 7 * k)
        case .done:
            face.move(to: p(36, 64)); face.addQuadCurve(to: p(64, 64), control: p(50, 48))
            face.move(to: p(76, 64)); face.addQuadCurve(to: p(104, 64), control: p(90, 48))
            face.move(to: p(50, 86)); face.addQuadCurve(to: p(90, 86), control: p(70, 106))
        case .asleep:
            face.move(to: p(37, 62)); face.addQuadCurve(to: p(63, 62), control: p(50, 75))
            face.move(to: p(77, 62)); face.addQuadCurve(to: p(103, 62), control: p(90, 75))
            face.move(to: p(60, 98)); face.addLine(to: p(80, 98))
        case .error:
            for (a, b) in [(p(38, 50), p(60, 72)), (p(60, 50), p(38, 72)), (p(80, 50), p(102, 72)), (p(102, 50), p(80, 72))] {
                face.move(to: a); face.addLine(to: b)
            }
            face.move(to: p(54, 98)); face.addLine(to: p(86, 98))
        }
        context.stroke(face, with: ink, style: line)
    }
}

/// The asset of a position: its logo, or a drawn sign for oil and other HIP-3 markets.
struct AssetBadge: View {
    let coin: String
    var size: CGFloat = 30
    var dark = false

    var body: some View {
        if let logo = TokenLogo.name(forAsset: coin) {
            TokenLogo(name: logo, size: size)
        } else {
            RoundedRectangle(cornerRadius: size * 0.3).fill(dark ? Brand.hl : Brand.hlChip).frame(width: size, height: size)
                .overlay(Image(systemName: Self.sign(coin)).font(.system(size: size * 0.45, weight: .semibold)).foregroundStyle(Self.tint(coin)))
        }
    }
}

extension AssetBadge {
    /// Markets without a brand: oil a drop, metals a bar, indices bars, anything else a chart line.
    static func sign(_ coin: String) -> String {
        let t = coin.split(separator: ":").last.map(String.init)?.uppercased() ?? coin
        if ["CL", "BRENTOIL", "NATGAS"].contains(t) { return t == "NATGAS" ? "flame.fill" : "drop.fill" }
        if ["GOLD", "SILVER", "PLATINUM", "PALLADIUM", "COPPER"].contains(t) { return "rectangle.stack.fill" }
        if t.contains("500") || t.contains("100") || t.hasPrefix("SOX") { return "chart.bar.fill" }
        return "chart.line.uptrend.xyaxis"
    }

    static func tint(_ coin: String) -> Color {
        switch coin.split(separator: ":").last.map(String.init)?.uppercased() ?? coin {
        case "GOLD": Color(hex: 0xF5C542)
        case "SILVER", "PLATINUM", "PALLADIUM": Color(hex: 0xD9DEE7)
        case "COPPER": Color(hex: 0xE08A5A)
        default: Brand.hlMint
        }
    }
}

struct PositionChip: View {
    @Environment(Workspace.self) private var ws
    let position: HyperliquidAccount.Position

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                AssetBadge(coin: position.coin, size: 22)
                Text("\(position.size > 0 ? "Long" : "Short") \(IntentParser.pretty(position.coin))").font(.ui(13, .semibold)).lineLimit(1)
                Spacer()
                Text(masked(signed(position.unrealizedPnl))).font(.ui(13, .bold)).monospacedDigit()
                    .foregroundStyle(position.unrealizedPnl < 0 ? Color(hex: 0xFF9C8F) : Brand.hlMint)
            }
            Text(ws.positionSummary(position)).font(.ui(10)).foregroundStyle(Brand.hlSoft).lineLimit(2)
        }
        .foregroundStyle(.white)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14).fill(Brand.hl))
    }
}

/// Positions closed in the last week with their result after fees, on the History board; a click opens them in the
/// full history.
struct ClosedTrades: View {
    let stories: [TradeHistory.Story]
    @State private var all = false

    var body: some View {
        let total = stories.reduce(Decimal(0)) { $0 + $1.realized }
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Closed · 7 days").font(.ui(10)).foregroundStyle(.secondary)
                Spacer()
                Text(masked(signed(total))).font(.ui(10, .semibold)).monospacedDigit().foregroundStyle(total < 0 ? Brand.loss : Brand.profit)
            }
            ForEach(all ? stories : Array(stories.prefix(StudioRail.railLimit))) { s in
                Button {
                    UserDefaults.standard.set("positions", forKey: "historyTab")
                    withAnimation(.snappy) { UserDefaults.standard.set("history", forKey: "canvasMode") }
                } label: {
                    HStack(spacing: 8) {
                        AssetBadge(coin: s.coin, size: 20)
                        VStack(alignment: .leading, spacing: 0) {
                            Text("\(s.long ? "Long" : "Short") \(IntentParser.pretty(s.coin))").font(.ui(12, .semibold)).lineLimit(1)
                            Text(s.closed.map(Fmt.date) ?? "").font(.ui(10)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(masked(signed(s.realized))).font(.ui(12, .bold)).monospacedDigit()
                            .foregroundStyle(s.realized < 0 ? Brand.loss : Brand.profit)
                    }
                    .padding(.vertical, 3).contentShape(Rectangle())
                }
                .buttonStyle(.plain).pointerStyle(.link).help("Open in History → Positions")
            }
            RailMore(total: stories.count, expanded: $all)
        }
    }
}
