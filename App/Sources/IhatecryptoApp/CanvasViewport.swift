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

// The canvas's pan and zoom (Studio.swift's StudioCanvas sits in it), its dot grid and the portfolio frame on it.

/// The canvas's pan and zoom. The state lives here, apart from what the canvas shows: a scroll, a drag or a pinch
/// moves the content already built instead of rebuilding the portfolio and the plan on every frame of the gesture.
struct CanvasViewport<Content: View>: View {
    @Environment(Workspace.self) private var ws
    @Environment(\.colorScheme) private var scheme
    /// Width covered by the floating chat on the right; the content is scaled to fit left of it.
    let inset: CGFloat
    /// Width covered by the rail on the left; the content starts past it.
    let leading: CGFloat
    /// The content's own width: at 100 % it fits left of the chat.
    let contentWidth: CGFloat
    @ViewBuilder let content: Content
    @State private var zoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @GestureState private var drag: CGSize = .zero
    /// A trackpad pinch in progress, and the point between the fingers that stays put.
    @GestureState private var pinch: CGFloat = 1
    @State private var pinchAt: CGPoint = .zero
    /// Two-finger scrolling pans the canvas while the pointer is over it (not over the chat); ⌘-scroll zooms about the
    /// pointer. Kept in a plain class, not @State: the pointer moves with every mouse event, and as state each move
    /// rebuilt the viewport and redrew the window.
    @State private var mouse = Mouse()
    final class Mouse { var over = false, at: CGPoint = .zero }
    @State private var scrollMonitor: Any?
    /// In full screen there's no window to move: the top strip pans like the rest.
    @State private var fullScreen = false
    @Environment(\.displayScale) private var displayScale
    static var zoomRange: ClosedRange<CGFloat> { 0.4...2.5 }

    var body: some View {
        GeometryReader { geo in
            let fit = min(1, max(0.55, (geo.size.width - inset - leading) / contentWidth))
            canvas(scale: fit * zoom)
        }
    }

    private func canvas(scale base: CGFloat) -> some View {
        // Zooming about a point P keeps it still: the offset becomes P − (P − pan)·k.
        let k = Self.zoomRange.clamped(zoom * pinch) / zoom
        let scale = base * k
        let live = CGSize(width: leading + pan.width + drag.width, height: pan.height + drag.height)
        let moved = CanvasZoom.pan(keeping: (pinchAt.x, pinchAt.y), from: (live.width, live.height), by: k)
        // On whole pixels: a drag moves by fractions of a point, and under a scale that isn't 100 % each board, line
        // and letter then snapped to the screen's pixels its own way every frame — the boards wobbled against each other.
        let snapped = CGSize(width: (moved.x * displayScale).rounded() / displayScale, height: (moved.y * displayScale).rounded() / displayScale)
        // The ground (color and dots) is StudioView's, under the rail too; this only takes the gestures.
        // The content hangs in an overlay so the viewport keeps the window's size: a board taller than the window
        // (Favorites, History) no longer stretches it and pushes the zoom bar below the bottom edge.
        return Color.clear
            // Where a title bar would be, the canvas moves the window, as its first 30 pt already did by themselves:
            // below them a grab panned the boards instead, so the same «top of the window» did one thing or the other.
            // The boards over the strip still take their clicks and drags.
            .overlay(alignment: .top) { if !fullScreen { WindowDragArea().frame(height: 2 * TrafficLights.center.y) } }
            .overlay(alignment: .topLeading) {
                content
                    .scaleEffect(scale, anchor: .topLeading)
                    .offset(snapped)
            }
        .clipped()
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 6)
            .updating($drag) { value, state, _ in state = value.translation }
            .onEnded { value in pan.width += value.translation.width; pan.height += value.translation.height })
        // Pinch with two fingers: in and out around the point between them.
        .simultaneousGesture(MagnifyGesture()
            .updating($pinch) { value, state, _ in state = value.magnification }
            .onChanged { value in pinchAt = value.startLocation }
            .onEnded { value in zoomAbout(value.startLocation, by: value.magnification) })
        .onContinuousHover { phase in
            switch phase {
            case .active(let p): mouse.over = true; mouse.at = p
            case .ended: mouse.over = false
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .canvasZoom)) { note in
            if let f = note.userInfo?["factor"] as? CGFloat { zoomAbout(mouse.at, by: f) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .canvasPan)) { note in
            pan.width += note.userInfo?["dx"] as? CGFloat ?? 0
            pan.height += note.userInfo?["dy"] as? CGFloat ?? 0
        }
        .onReceive(NotificationCenter.default.publisher(for: .canvasFit)) { note in
            // Another canvas: its start in view, the zoom left as the user set it («нажимаю закрыть и оно приближает»).
            if note.object as? String == "home" { pan = .zero; return }
            // The Portfolio button with the portfolio already in place: nothing to move, so the window's edge answers.
            if note.object as? String == "portfolio", zoom == 1, pan == .zero {
                NotificationCenter.default.post(name: .canvasEdgePulse, object: nil)
            }
            zoom = 1; pan = .zero
        }
        .onAppear(perform: watchScrolling)
        .onAppear { fullScreen = NSApp.windows.contains { $0.styleMask.contains(.fullScreen) } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { _ in fullScreen = true }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { _ in fullScreen = false }
        .onDisappear { if let m = scrollMonitor { NSEvent.removeMonitor(m); scrollMonitor = nil }; CanvasSharpness.shared.track(false) }
        .onChange(of: scale >= CanvasSharpness.from, initial: true) { _, on in CanvasSharpness.shared.track(on) }
        // Any motion of the content (a drag, a scroll, a pinch, a zoom step, a resize): sharpen once it stops.
        .onChange(of: [scale, snapped.width, snapped.height]) { CanvasSharpness.shared.hold() }
        .overlay(alignment: .bottomLeading) { zoomBar(scale).padding(18).padding(.leading, leading) }
    }

    /// Changes the zoom by `factor`, keeping `point` (in the canvas) where it is.
    private func zoomAbout(_ point: CGPoint, by factor: CGFloat) {
        let next = Self.zoomRange.clamped(zoom * factor)
        let k = next / zoom
        let moved = CanvasZoom.pan(keeping: (point.x - leading, point.y), from: (pan.width, pan.height), by: k)
        pan = CGSize(width: moved.x, height: moved.y)
        zoom = next
        pinchAt = .zero
    }

    /// Trackpad two-finger scrolling pans; ⌘ + scroll zooms (for a mouse wheel). Over the chat, scrolling stays the chat's.
    private func watchScrolling() {
        guard scrollMonitor == nil else { return }
        let mouse = mouse, pan = $pan
        let ws = ws
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            guard mouse.over, let window = event.window else { return event }
            let height = window.contentView?.bounds.height ?? 0
            let point = CGPoint(x: event.locationInWindow.x, y: height - event.locationInWindow.y)
            if ws.chatFrame.contains(point) || ws.railFrame.contains(point) { return event }
            let step: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 10
            if event.modifierFlags.contains(.command) {
                NotificationCenter.default.post(name: .canvasZoom, object: nil, userInfo: ["factor": 1 + event.scrollingDeltaY * step * 0.01])
            } else {
                pan.wrappedValue.width += event.scrollingDeltaX * step
                pan.wrappedValue.height += event.scrollingDeltaY * step
            }
            return nil
        }
    }

    private func zoomGlyph(_ name: String) -> some View {
        Image(systemName: name).frame(width: 26, height: 26).contentShape(Rectangle())
    }

    private func zoomBar(_ scale: CGFloat) -> some View {
        HStack(spacing: 4) {
            // A borderless button is clickable only where its label is: the «minus» glyph alone is 14×4 pt.
            // No animation: an animated zoom re-renders and re-lays out the whole canvas on every frame (≈ 60 a click
            // at 120 Hz) and saturated the main thread; a step is one redraw.
            Button { zoom = Self.zoomRange.clamped(zoom - 0.1) } label: { zoomGlyph("minus") }.help("Zoom out · or pinch")
            Text("\(Int((scale * 100).rounded()))%").font(.ui(12, .semibold)).monospacedDigit().frame(width: 44)
            Button { zoom = Self.zoomRange.clamped(zoom + 0.1) } label: { zoomGlyph("plus") }.help("Zoom in · or pinch")
            Button("Fit") { zoom = 1; pan = .zero }
            #if DEBUG_API
            DebugBadge()
            #endif
        }
        .buttonStyle(.borderless)
        .padding(.leading, 6).padding(.trailing, 12).padding(.vertical, 4)
        .environment(\.colorScheme, scheme)
        .measuredGlass(in: Capsule())
    }
}

/// A zoomed-in canvas stays sharp. SwiftUI draws what a scaleEffect enlarges at the window's scale (2× on Retina) and
/// Core Animation stretches that bitmap, so at 250 % the text was soft. Each drawing layer in sight under the zoom
/// gets 2 × zoom instead (at most 4). SwiftUI puts the window's scale back on every layer it updates (a changed number,
/// a hover), so this runs after Core Animation's commits while the canvas is zoomed in, at most 10 times a second and
/// not while the content moves; the fixed layer is drawn again at once. SF Symbols come as ready bitmaps and stay as
/// they are.
@MainActor
final class CanvasSharpness {
    static let shared = CanvasSharpness()
    /// Below it the stretch doesn't show, and hover lifts (1.02–1.08) aren't worth a redraw.
    static let from: CGFloat = 1.25
    /// At most 2 × the window's scale (4 pixels a point on Retina): at 250 % text is a touch soft, but a board's bitmap
    /// is 16 bytes a point instead of 25, and there's one redraw less to wait for.
    static let most: CGFloat = 2
    /// A walk of the layers at most this often: a spinner or the thinking dots no longer mean a walk every frame.
    static let every: CFTimeInterval = 0.1
    private var observer: CFRunLoopObserver?
    private var holdUntil: CFTimeInterval = 0
    private var lastWalk: CFTimeInterval = 0
    private var wakePending = false
    private var drawing: [ObjectIdentifier: Bool] = [:]

    func track(_ zoomedIn: Bool) {
        if zoomedIn, observer == nil {
            // Right after Core Animation's own commit observer (order 2000000).
            let o = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 2_000_001) { _, _ in
                MainActor.assumeIsolated { CanvasSharpness.shared.sharpen() }
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes)
            observer = o
        } else if !zoomedIn, let o = observer {
            CFRunLoopObserverInvalidate(o)
            observer = nil
        }
    }

    /// A pinch changes the scale every frame and SwiftUI resets every layer each time, and a pan changes nothing a walk
    /// would fix: sharpen once the content stops, not 120 times a second.
    func hold() {
        guard observer != nil else { return }
        holdUntil = CACurrentMediaTime() + 0.2
        wake(after: 0.25)
    }

    /// Wakes the run loop once, so the observer runs even if nothing else happens; one wake at a time.
    private func wake(after delay: CFTimeInterval) {
        guard !wakePending else { return }
        wakePending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { CanvasSharpness.shared.wakePending = false } }
    }

    private func sharpen() {
        let now = CACurrentMediaTime()
        if now < holdUntil { return wake(after: holdUntil - now + 0.02) }
        if now - lastWalk < Self.every { return wake(after: Self.every - (now - lastWalk) + 0.01) }
        lastWalk = now
        for window in NSApp.windows where window.isVisible && window.occlusionState.contains(.visible) {
            if let layer = window.contentView?.layer { sharpen(layer, root: layer, scale: 1, backing: window.backingScaleFactor) }
        }
    }

    private func sharpen(_ layer: CALayer, root: CALayer, scale: CGFloat, backing: CGFloat) {
        let s = scale * hypot(layer.transform.m11, layer.transform.m12)
        // Only what's in the window: a board panned out of sight keeps its bitmap, and gets sharpened when it's back.
        if s >= Self.from, draws(layer), root.bounds.intersects(layer.convert(layer.bounds, to: root)) {
            // In quarter steps: a pixel of the screen or finer, without redrawing on every tiny change.
            let target = backing * min(Self.most, (s * 4).rounded(.up) / 4)
            if layer.contentsScale != target { layer.contentsScale = target; layer.setNeedsDisplay() }
        }
        layer.sublayers?.forEach { sharpen($0, root: root, scale: s, backing: backing) }
    }

    /// Only layers that draw themselves: SwiftUI's text and shapes, Canvas, AppKit controls. A layer holding a
    /// ready image (a logo, a symbol) would lose it on a redraw.
    private func draws(_ layer: CALayer) -> Bool {
        let type = ObjectIdentifier(Swift.type(of: layer))
        if let known = drawing[type] { return known }
        let name = NSStringFromClass(Swift.type(of: layer))
        let draws = name.hasSuffix("DrawingLayer") || name == "NSViewBackingLayer"
        drawing[type] = draws
        return draws
    }
}

/// The dotted paper under the canvas: its own view, so it is drawn again only when the window's size changes.
struct DotGrid: View {
    var body: some View {
        Canvas { context, size in
            for x in stride(from: CGFloat(11), through: size.width, by: 22) {
                for y in stride(from: CGFloat(11), through: size.height, by: 22) {
                    context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 2, height: 2)), with: .color(Brand.dots))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// «building · 3 of 7» while the cursor puts a route's cards down: the plan's status chip, or the bar over the chat's
/// actions. Its own view, so the count redraws only itself, not the canvas or the chat.
struct AssemblyCount: View {
    @Environment(Workspace.self) private var ws
    let chip: Bool

    var body: some View {
        if let a = ws.assembly {
            if chip {
                StatusChip(text: "building · \(a.shown) of \(a.total)", tint: .secondary)
            } else {
                HStack(spacing: 8) {
                    ProgressView(value: Double(a.shown), total: Double(a.total)).progressViewStyle(.linear).frame(width: 70)
                    Text("Building on the canvas · \(a.shown) of \(a.total)").font(.ui(10)).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
    }
}

struct StatusChip: View {
    let text: String
    let tint: Color

    var body: some View {
        Text(text).font(.ui(11, .semibold)).foregroundStyle(tint)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(Capsule().fill(tint.opacity(0.12)))
    }
}

// MARK: Portfolio frame

/// The tokens on a network's card the user hid, and airdrops that look like scams: tucked under «N hidden» at the end
/// of the card's coins (the shown ones are among them, NetworkCard).
struct HiddenTokens: View {
    @Environment(Workspace.self) private var ws
    /// The network's Holding.chain: «solana», «base», «robinhood»…
    let chain: String
    @State private var showTucked = false

    var body: some View {
        let tucked = ws.tuckedTokens.filter { $0.chain == chain }
        if !tucked.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Button(showTucked ? "Collapse" : "\(tucked.count) hidden · show") { withAnimation(.snappy) { showTucked.toggle() } }
                    .buttonStyle(.plain).font(.ui(10, .semibold)).foregroundStyle(.secondary)
                    .help("Tokens you hid, and airdrops that look like scams: unverified, with no real pool")
                if showTucked { ForEach(tucked) { HoldingRow(token: $0, shown: false) } }
            }
        }
    }
}

/// One token: its icon, symbol and amount under it; its value and the day's move on the right. The eye hides it (on
/// hover) or shows a tucked one.
/// A held token's icon: the market list's picture; without one, the bundled logo by ticker (Logos/ holds the top coins
/// by market cap, Tools/top-logos.py); else its first letter.
struct HoldingIcon: View {
    let token: Holding
    var size: CGFloat = 20

    var body: some View {
        // An unverified token's icon URL is its creator's pick: fetching it would tell a scammer the user's IP.
        RemoteIcon(url: token.verified ? token.icon : nil, size: size) {
            // A ticker names the coin only where it can't be copied: the network's own coin, a market list's check, or
            // Hyperliquid's spot book (a name there belongs to one token). An airdropped «USDC» look-alike keeps its letter.
            if token.verified || token.native || token.chain == "hyperliquid", let name = TokenLogo.name(forAsset: token.symbol) {
                TokenLogo(name: name, size: size, round: true)
            } else {
                Circle().fill(Brand.solanaInk.opacity(0.15))
                    .overlay(Text(token.symbol.prefix(1)).font(.mark(size * 0.45, .bold)).foregroundStyle(Brand.solanaInk))
            }
        }
        .frame(width: size, height: size).clipShape(Circle())
    }
}

struct HoldingRow: View {
    @Environment(Workspace.self) private var ws
    let token: Holding
    let shown: Bool
    @State private var hover = false
    /// A network's logo by Holding.chain (the P/L board's rows).
    static let chainLogos = ["base": "base", "arbitrum": "arb", "ethereum": "eth", "polygon": "pol", "robinhood": "robinhood", "hyperliquid": "hype", "near": "near", "tempo": "tempo", "hyperevm": "hyperevm", "optimism": "op", "bnb": "bnb"]

    var body: some View {
        HStack(spacing: 8) {
            HoldingIcon(token: token, size: 20)
            // What it made or lost since bought here, after the amount: in the hint alone it looked as if there was none.
            // One of the big five stablecoins reads like idle USDC: no day's move or P/L to show.
            let dollar = Stablecoins.isGenuine(token.contract, on: token.chain)
            CoinName(symbol: token.symbol, amount: Fmt.num(token.amount, maxFraction: 4), verified: token.verified ? true : token.unverified ? false : nil,
                     pnl: dollar ? nil : ws.purchasePnL(token))
            Spacer(minLength: 4)
            // 20 pt, under the row's own height: at the usual 28 the row grew while the pointer was on it, and the card's
            // new height redrew the whole canvas on every row the pointer crossed. Kept out of the row until hovered: one
            // button per row would be one more thing to move on every step of a pan.
            if hover || !shown {
                Button { withAnimation(.snappy) { ws.tokenChoices[token.id] = !shown } } label: { Image(systemName: shown ? "eye.slash" : "eye") }
                    .buttonStyle(HoverIconStyle(size: 20)).help(shown ? "Hide \(token.symbol): it leaves the portfolio and its total" : "Show \(token.symbol) in the portfolio")
            }
            // A network's own coin (ETH on Arbitrum) without a pool's word: Hyperliquid's market of it.
            CoinValue(value: token.usd.map(Fmt.usdOnScreen) ?? "no price",
                      change: dollar ? nil : token.change24h ?? (token.native ? ws.markets[token.symbol.uppercased()]?.change24h : nil))
        }
        .opacity(shown ? 1 : 0.6)
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        // A click opens the token (its board, or the chart of a network's own coin); right-click asks the chat about it or
        // trades it.
        .modifier(RowLink(action: ws.opener(chain: token.chain, contract: token.contract, symbol: token.symbol),
                          help: "\(token.symbol): details and chart · right-click to ask the chat, buy or sell",
                          selected: ws.isOpen(chain: token.chain, contract: token.contract, symbol: token.symbol)))
        .modifier(TokenMenu(chain: token.chain, address: token.native || token.chain == "hyperliquid" ? nil : token.contract,
                            symbol: token.symbol, verified: token.verified))
    }
}

struct StudioPortfolio: View {
    @Environment(Workspace.self) private var ws

    var body: some View {
        Group {
            if !ws.balanceReady { loading } else { loaded.transition(.opacity) }
        }
        .padding(14)
        .frame(width: 270)
        .background(RoundedRectangle(cornerRadius: 26).fill(Brand.card).shadow(color: .black.opacity(0.08), radius: 18, y: 10))
        .overlay(RoundedRectangle(cornerRadius: 26).strokeBorder(Brand.cardBorder))
        .animation(.easeOut(duration: 0.35), value: ws.balanceReady)
    }

    /// Until every read is in: the card's shape, shimmering, under the last full balance.
    private var loading: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("PORTFOLIO").font(.ui(10, .semibold)).tracking(1.2).foregroundStyle(.secondary)
            BalanceAmount(font: .ui(20, .heavy))
            Skeleton(height: 30, radius: 8)
            HStack(spacing: 12) {
                Skeleton(width: 70, height: 70, radius: 35)
                VStack(alignment: .leading, spacing: 7) { ForEach(0..<4, id: \.self) { _ in Skeleton(height: 8) } }
            }
            ForEach(0..<3, id: \.self) { _ in Skeleton(height: 56, radius: 16) }
        }
    }

    @ViewBuilder private var loaded: some View {
        // Once per pass: it filters the whole equity history. P/L, not value: a top-up isn't a gain.
        let series = ws.pnlSeries()
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 1) {
                    Text("PORTFOLIO").font(.ui(10, .semibold)).tracking(1.2).foregroundStyle(.secondary)
                    BalanceAmount(font: .ui(20, .heavy))
                    if series.count > 2, let first = series.first, let last = series.last {
                        // Hours until a day is counted: the line starts fresh, and «1 d» over twenty minutes said too much.
                        let hours = last.at.timeIntervalSince(first.at) / 3_600
                        Text("\(masked(signed(last.usd - first.usd))) · \(hours < 24 ? "\(max(1, Int(hours.rounded(.up)))) h" : "\(Int((hours / 24).rounded(.up))) d") · prices")
                            .font(.ui(10, .semibold)).monospacedDigit()
                            .foregroundStyle(last.usd >= first.usd ? Brand.profit : Brand.loss)
                    }
                }
                Spacer()
                if !ws.positions.isEmpty {
                    Text(signed(ws.positionsPnl)).font(.ui(10, .bold))
                        .foregroundStyle(ws.positionsPnl < 0 ? Brand.loss : Brand.profit)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(Capsule().fill((ws.positionsPnl < 0 ? Brand.loss : Brand.profit).opacity(0.12)))
                }
            }
            if series.count > 2 {
                EquitySparkline(points: series, height: 30)
            }
            PortfolioRing()
            ScheduleTop3()
            NetworkCards()
            AlertsCard()

            if !ws.schedules.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Recurring buys", systemImage: "arrow.triangle.2.circlepath").font(.ui(10, .semibold))
                    ForEach(ws.schedules, id: \.symbol) { s in
                        Text("\(s.symbol) for \(Fmt.usd(s.usdc)) · \(Fmt.date(s.next))").font(.ui(10)).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 16).strokeBorder(Brand.cardBorder))
            }
        }
    }
}

extension ExitRules {
    /// What ihatecrypto's guardian does for this position, one line each.
    var duties: [String] {
        var out: [String] = []
        if partialOrderPending { out.append("After entry, places half at 1R.") }
        if breakevenAfterPartial {
            out.append(movedToBreakeven ? "Stop is already at breakeven (\(Fmt.price(entry)))." : "After the first half, moves the stop to breakeven (\(Fmt.price(entry))).")
        }
        if let t = trailingPct { out.append("Trailing \(Fmt.pct(t)): the stop follows the best price, now \(Fmt.price(peak)).") }
        return out.isEmpty ? ["Stop and take-profit sit on the exchange. ihatecrypto doesn't move anything."] : out
    }
}
