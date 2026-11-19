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

// «Студия» (R4 on the design canvas), ihatecrypto's only layout: the wallet rail on the left, the portfolio and the plan on
// one canvas, the chat floating on top of it.

nonisolated extension Color {
    /// One color for light and one for dark appearance.
    init(light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let hex = isDark ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: isDark ? darkAlpha : lightAlpha)
        })
    }
    init(hex: UInt32) { self.init(light: hex, dark: hex) }
}

extension Font {
    /// The interface face (Onest, in Fonts/); the system font under `swift run`, whose bundle has no fonts.
    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        BrandFonts.ready ? .custom("Onest", size: size).weight(weight) : .system(size: size, weight: weight)
    }

    /// The wordmark's face (DynaPuff): only the logo is cartoonish, the interface stays business-like.
    static func brand(_ size: CGFloat) -> Font {
        BrandFonts.ready ? .custom("DynaPuff", size: size).weight(.bold) : .system(size: size, weight: .heavy, design: .rounded)
    }
}

/// Registers the bundled faces with this process the first time a view asks for one.
enum BrandFonts {
    static let ready: Bool = {
        var ok = true
        for name in ["Onest", "DynaPuff"] {
            guard let url = Bundle.main.url(forResource: name, withExtension: "ttf") else { ok = false; continue }
            ok = CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil) && ok
        }
        return ok
    }()
}

/// The chains' and protocols' own colors, so a block reads as «Solana» or «Hyperliquid» before its text does.
/// The brand's one color, orange, is for the chrome: the canvas keeps each chain's and protocol's own colors.
enum Brand {
    /// Fills: the primary button, the send button, the logo coin. Text on it is `onAccent`.
    nonisolated static let accent = Color(hex: 0xFF7A2F)
    /// The accent as text or an icon on the window's background, dark enough to read in light mode.
    static let accentInk = Color(light: 0xB8480C, dark: 0xFF9A5C)
    /// Text and glyphs on an accent fill.
    static let onAccent = Color(hex: 0x111111)
    /// A control sitting on glass: a light pill in light mode, a faint one in dark mode.
    static let glassFill = Color(light: 0xFFFFFF, dark: 0xFFFFFF, lightAlpha: 0.72, darkAlpha: 0.08)
    static let glassRim = Color(light: 0xFFFFFF, dark: 0xFFFFFF, lightAlpha: 0.95, darkAlpha: 0.12)
    /// The selected row on glass.
    static let glassSelected = Color(light: 0xFFFFFF, dark: 0xFFFFFF, lightAlpha: 0.9, darkAlpha: 0.14)
    /// A tint for the big glass panels (rail, chat): text over colored canvas cards stays readable.
    static let glassTint = Color(light: 0xFFFFFF, dark: 0x15171C, lightAlpha: 0.42, darkAlpha: 0.55)
    static let canvas = Color(light: 0xEEF0F3, dark: 0x0E0F12)
    static let dots = Color(light: 0xD3D7DC, dark: 0x26282D)
    static let card = Color(light: 0xFFFFFF, dark: 0x1B1E24)
    static let cardBorder = Color(light: 0xE1E4EC, dark: 0x2C3038)
    static let solanaTint = Color(light: 0xF4ECFF, dark: 0x2A2140)
    static let solanaInk = Color(light: 0x5B3AA8, dark: 0xC9B3FF)
    static let relay = Color(hex: 0x4615C8)
    static let hl = Color(hex: 0x072723)
    static let hlChip = Color(hex: 0x0D3B35)
    static let hlMint = Color(hex: 0x97FCE4)
    static let hlSoft = Color(hex: 0xB6E8DC)
    static let blockedTint = Color(light: 0xFDECEA, dark: 0x3A1D1A)
    static let blockedInk = Color(light: 0xB42318, dark: 0xFF9C8F)
    static let jevTint = Color(light: 0xFFF7E6, dark: 0x33290F)
    static let jevInk = Color(light: 0x7A4A0C, dark: 0xF5C451)
    static let outcome = Color(light: 0x0F1222, dark: 0x2A2E3A)
    static let profit = Color(light: 0x0B7A55, dark: 0x6FF0B4)
    static let loss = Color(light: 0xB42318, dark: 0xFF9C8F)
    static let jevCursor = Color(hex: 0xF59E0B)
}

/// A chain or token logo from the app bundle (Logos/); a lettered circle when the file is missing (`swift run`).
struct TokenLogo: View {
    let name: String
    var size: CGFloat = 28
    /// A disc edge to edge on white: a square logo (Solana's) is cut to the disc, so no white shows beside it and no
    /// corner sticks out; a transparent one sits on the white.
    var round = false

    var body: some View {
        if name == "hype" {
            (round ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: size * 0.3))).fill(Brand.hl).frame(width: size, height: size)
                .overlay(logo(size: size * 0.72, round: false))
        } else if name == "uni" {
            // Uniswap's pink unicorn has no background of its own: on the dark theme it floated; a white disc holds it.
            Circle().fill(.white).frame(width: size, height: size).overlay(logo(size: size * 0.74, round: false))
        } else {
            logo(size: size, round: round)
        }
    }

    @ViewBuilder private func logo(size: CGFloat, round: Bool) -> some View {
        if let image = Self.image(name) {
            let picture = Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit).frame(width: size, height: size)
            if round {
                // The white half a point inside: under the whole disc its edge showed as a hairline rim.
                picture.clipShape(Circle()).background(Circle().fill(.white).padding(0.5))
            } else {
                picture.clipShape(RoundedRectangle(cornerRadius: size * 0.28))
            }
        } else {
            Circle().fill(.quaternary).frame(width: size, height: size)
                .overlay(Text(name.prefix(1).uppercased()).font(.ui(size * 0.45, .bold)))
        }
    }

    /// Misses too: most traded assets (oil, stocks, many coins) have no file, and every badge asked the bundle twice
    /// on every pass.
    private static var cache: [String: NSImage?] = [:]
    static func image(_ name: String) -> NSImage? {
        if let hit = cache[name] { return hit }
        let image = ["png", "svg"].lazy.compactMap { Bundle.main.url(forResource: name, withExtension: $0).flatMap(NSImage.init(contentsOf:)) }.first
        cache[name] = .some(image)
        return image
    }

    /// The logo for a traded asset; nil for assets that have none (oil, stocks).
    /// By ticker: «xrp.png», «tsla.png», «eth.svg» (HIP-3 «xyz:TSLA» too) when bundled; nil when there's none.
    static func name(forAsset coin: String) -> String? {
        let ticker = (coin.split(separator: ":").last.map(String.init) ?? coin).lowercased()
        let name = aliases[ticker] ?? ticker
        return image(name) != nil ? name : nil
    }

    /// Bridged coins shown with their own coin's logo: Unit's BTC, ETH and SOL on Hyperliquid spot, Tether's USDT0.
    static let aliases = ["ubtc": "btc", "ueth": "eth", "usol": "sol", "usdt0": "usdt"]
}

struct StudioView: View {
    @Environment(Workspace.self) private var ws
    /// Full-height chat; by default it sits compact on the lower half and grows on demand.
    @AppStorage("chatFull") private var chatOpen = false
    /// «plan» — the canvas; «history» — everything that happened.
    @AppStorage("canvasMode") private var mode = "plan"
    /// The chat's width, set by dragging its left edge: from a column up to half the window.
    @AppStorage("chatWidth") private var chatWidth = 350.0
    /// The width while the edge is being dragged; nil when resting.
    @State private var resizing: CGFloat?
    /// Where the chat sits, as an offset from its docked corner (bottom right); both ≤ 0.
    @AppStorage("chatX") private var chatX = 0.0
    @AppStorage("chatY") private var chatY = 0.0
    /// The header's pull while the chat is being moved.
    @State private var moving: CGSize = .zero
    /// Where the web panel was moved by its header, from its place beside the chat (both ≤ 0), and its pull.
    @AppStorage("webX") private var webX = 0.0
    @AppStorage("webY") private var webY = 0.0
    @State private var webMoving: CGSize = .zero
    /// The web panel's width set by its left edge; 0 is its own (a share of the canvas).
    @AppStorage("webWidth") private var webWidth = 0.0
    @State private var webResizing: CGFloat?
    @AppStorage("railCollapsed") private var railCollapsed = true
    /// The canvas in its own hosting view, panned by the scroll view (CanvasHost.swift); off = the SwiftUI offset.
    @AppStorage("canvasHost") private var canvasHost = true
    @State private var railFoldedForRoom = false
    /// Counts the orange waves around the window's edge (EdgePulse); each new value runs one.
    @State private var edgePulse = 0
    /// The block library under «Add block» (BlocksPanel.swift).
    @State private var showBlocks = false
    /// Where the block library was last left: beside the sidebar, or under «Add block» at the right.
    @AppStorage("blocksOnLeft") private var blocksOnLeft = false
    static let spring = Animation.spring(response: 0.42, dampingFraction: 0.82)
    static let minChat: CGFloat = 320
    /// Room the canvas keeps for the chat when it fits its boards: the default chat width and its margins.
    static let chatColumn: CGFloat = 350 + 32
    /// Below this window width the wide rail (280) and the chat (350) would leave the canvas too little room.
    nonisolated static let crampedWidth: CGFloat = 1140

    /// Keeps the chat inside the canvas: offsets from the docked corner, never past the left or top edge.
    static func clamp(_ s: CGSize, room: CGSize) -> CGSize {
        CGSize(width: min(0, max(-room.width, s.width)), height: min(0, max(-room.height, s.height)))
    }

    var body: some View {
        // Where the rail ends: the canvas runs under it, its boards start past it.
        let railEdge = 10 + (railCollapsed ? StudioRail.narrowWidth : StudioRail.wideWidth)
        ZStack(alignment: .topLeading) {
            // The canvas fills the window: the boards show around and through the glass rail, not cut at its edge.
            if mode == "history" {
                HistoryView { withAnimation(.snappy) { mode = "plan" } }.padding(.leading, railEdge)
            } else {
                // The canvas's scale follows the window alone: moving or resizing the chat, which floats
                // above everything, never shifts or rescales the boards.
                if canvasHost {
                    CanvasScroller(inset: Self.chatColumn, leading: railEdge, contentWidth: StudioCanvas.contentWidth) { StudioCanvas() }
                } else {
                    CanvasViewport(inset: Self.chatColumn, leading: railEdge, contentWidth: StudioCanvas.contentWidth) { StudioCanvas() }
                }
            }
            HStack(spacing: 0) {
                // The rail floats over the canvas as a glass panel; the window's traffic lights sit inside it.
                StudioRail().padding([.leading, .vertical], 10)
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { ws.railFrame = $0 }
                GeometryReader { geo in
                    let maxWidth = max(Self.minChat, geo.size.width / 2)
                    let width = min(resizing ?? CGFloat(chatWidth), maxWidth)
                    // Full height, or compact (half the window); the header moves the chat anywhere inside the canvas.
                    // On the canvas the full chat starts under «Add block», which keeps to the top right corner above it
                    // (variant A, 2026-10-27): beside the chat the capsule sat on the × of a board in the plan column.
                    let full = max(200, geo.size.height - 32 - (mode == "plan" ? 48 : 0))
                    let small = min(full, max(260, geo.size.height * 0.5))
                    let height = chatOpen ? full : small
                    // A full chat on the canvas stays below «Add block»: a place saved while compact can't lift it there.
                    let room = CGSize(width: max(0, geo.size.width - width - 32),
                                      height: max(0, geo.size.height - height - 32 - (chatOpen && mode == "plan" ? 48 : 0)))
                    let place = Self.clamp(CGSize(width: chatX + moving.width, height: chatY + moving.height), room: room)
                    // Docked, the canvas keeps clear of the chat; moved away, the chat floats over it.
                    let docked = place.width > -40 && place.height > -40
                    // «Add block» keeps to the canvas's top right; a chat moved up over it (its 36 pt from 16, and a gap)
                    // pushes it to the chat's left.
                    let chatLeft = geo.size.width - 16 - width + place.width
                    let chatTop = geo.size.height - 16 - height + place.height
                    let blocksEdge = chatTop < 60 && chatLeft + width > geo.size.width - 200 ? geo.size.width - chatLeft + 12 : 16
                    ZStack(alignment: .topTrailing) {
                        // A page opened from a board or the chat: beside the docked chat, under the chat when it's moved.
                        if ws.showWeb {
                            let beside = docked ? width + 32 : 16
                            let widest = max(380, geo.size.width - beside - 16)
                            let restWidth = min(widest, webWidth > 0 ? CGFloat(webWidth) : min(760, max(380, (geo.size.width - beside) * 0.62)))
                            let panelWidth = webResizing ?? restWidth
                            // Moved by its header anywhere left of its place, never out of the canvas; home again within 40 pt.
                            let webRoom = CGSize(width: max(0, geo.size.width - beside - panelWidth - 16), height: 0)
                            WebPanel(drag: $webMoving, endDrag: { pull in
                                let end = Self.clamp(CGSize(width: webX + pull.width, height: webY + pull.height), room: webRoom)
                                webX = end.width > -40 ? 0 : end.width
                                webY = 0
                                webMoving = .zero
                            }, dock: { webX = 0; webY = 0 })
                                .frame(width: panelWidth)
                                .frame(maxHeight: max(300, geo.size.height - 32))
                                .overlay(alignment: .leading) {
                                    ResizeEdge(active: webResizing != nil, help: "Drag to resize the page · double-click: its own width",
                                               changed: { webResizing = min(widest, max(380, restWidth + $0)) },
                                               ended: { if let r = webResizing { webWidth = Double(r) }; webResizing = nil },
                                               double: { withAnimation(Self.spring) { webWidth = 0 } })
                                }
                                .offset(Self.clamp(CGSize(width: webX + webMoving.width, height: 0), room: webRoom))
                                .padding(.top, 16).padding(.trailing, beside)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                                .transition(.opacity)
                        }
                        FloatingChat(
                            compact: !chatOpen,
                            wide: width >= maxWidth - 1,
                            toggleCompact: { withAnimation(Self.spring) { chatOpen.toggle() } },
                            toggleWide: { withAnimation(Self.spring) { chatWidth = width >= maxWidth - 1 ? 350 : Double(maxWidth) } },
                            drag: $moving,
                            endDrag: { pull in
                                let end = Self.clamp(CGSize(width: chatX + pull.width, height: chatY + pull.height), room: room)
                                // Close to its corner it snaps home.
                                let home = end.width > -40 && end.height > -40
                                chatX = home ? 0 : end.width
                                chatY = home ? 0 : end.height
                                moving = .zero
                            },
                            dock: { chatX = 0; chatY = 0 }
                        )
                        .frame(width: width, height: height)
                        .overlay(alignment: .leading) { edge(width: width, maxWidth: maxWidth) }
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { ws.chatFrame = $0 }
                        .shadow(color: .black.opacity(docked ? 0 : 0.22), radius: 26, y: 16)
                        .offset(place)
                        .padding(16)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                        // Over the chat while open: a pick closes it and the chat shows the block's words.
                        // While a move waits for Confirm its Cancel and Confirm hold that corner: «Add block» sat on top of them.
                        if mode == "plan", (ws.pendingAction == nil && ws.pendingText == nil && ws.pendingAllocation == nil) || showBlocks {
                            // «Add block» / «Close blocks» stays at the right; the library itself sits under it or,
                            // moved by its corner button, beside the sidebar, and glides between the two.
                            AddBlockButton(open: $showBlocks)
                                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { ws.addBlockFrame = $0 }
                                .onDisappear { ws.addBlockFrame = .zero }
                                .padding(.top, 16).padding(.trailing, blocksEdge)
                            if showBlocks {
                                BlocksPanel(left: blocksOnLeft, move: { blocksOnLeft.toggle() }) { withAnimation(.snappy) { showBlocks = false } }
                                    .frame(maxHeight: max(200, geo.size.height - (blocksOnLeft ? 32 : 78)), alignment: .top)
                                    .padding(.top, blocksOnLeft ? 16 : 62)
                                    .padding(.leading, blocksOnLeft ? 16 : 0)
                                    .padding(.trailing, blocksOnLeft ? 0 : blocksEdge)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: blocksOnLeft ? .topLeading : .topTrailing)
                            }
                        }
                    }
                    .animation(.snappy, value: blocksOnLeft)
                    // @AppStorage changes skip withAnimation, so the spring is tied to the values themselves.
                    .animation(Self.spring, value: chatOpen)
                    .animation(Self.spring, value: chatX)
                    .animation(Self.spring, value: chatY)
                }
            }
        }
        // No title bar: the rail and the canvas go up to the window's top edge.
        .ignoresSafeArea(edges: .top)
        // Web links on the canvas and in the chat (a chart, an explorer, a transaction) open beside the canvas; the
        // rest (mail, apps) go to the system. Settings isn't under this: signing in goes through the browser.
        .environment(\.openURL, OpenURLAction { url in
            guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return .systemAction }
            MainActor.assumeIsolated { ws.openWeb(url) }
            return .handled
        })
        .overlay { EdgePulse(trigger: edgePulse) }
        // «What's new» over everything, the chat too; it fades in place.
        .overlay { if WhatsNew.shared.open { WhatsNewPanel().transition(.opacity) } }
        .animation(.easeOut(duration: 0.2), value: WhatsNew.shared.open)
        .onReceive(NotificationCenter.default.publisher(for: .canvasEdgePulse)) { _ in edgePulse += 1 }
        // One ground under the rail and the canvas, so the glass has the same dots behind it on both sides.
        .background { ZStack { Brand.canvas; DotGrid() }.ignoresSafeArea() }
        // Folded, the lights sit in the middle of the strip; open, at the rail's left beside its first row.
        .background(TrafficLights(middle: railCollapsed ? 10 + StudioRail.narrowWidth / 2 : nil))
        // A window getting narrow folds the rail, and widening again brings back what it folded; by hand it still opens.
        .onGeometryChange(for: Bool.self) { $0.size.width < Self.crampedWidth } action: { cramped in
            withAnimation(Self.spring) {
                if cramped, !railCollapsed { railCollapsed = true; railFoldedForRoom = true }
                else if !cramped, railFoldedForRoom { railCollapsed = false; railFoldedForRoom = false }
            }
        }
        .sheet(isPresented: Binding(get: { ws.preparing || ws.prepared != nil || (ws.executionError != nil && !ws.executing) },
                                    set: { if !$0 { ws.cancelPreparation() } })) {
            ConfirmSheet().environment(ws)
        }
    }

    /// The chat's left edge: drag to widen up to half the window, double-click to switch between narrow and half.
    private func edge(width: CGFloat, maxWidth: CGFloat) -> some View {
        ResizeEdge(active: resizing != nil, help: "Drag to resize the chat · double-click: half the window",
                   changed: { resizing = min(maxWidth, max(Self.minChat, CGFloat(chatWidth) + $0)) },
                   ended: { if let r = resizing { chatWidth = Double(r) }; resizing = nil },
                   double: { withAnimation(Self.spring) { chatWidth = width >= maxWidth - 1 ? 350 : Double(maxWidth) } })
    }
}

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

// MARK: Canvas

/// What the canvas shows: the portfolio and the plan beside it, a trade plan as route cards the coin cursor lays out.
/// The pan and zoom around it are CanvasViewport's, and this view takes nothing from it, so what it reads from the
/// workspace redraws the canvas and nothing else does.
struct StudioCanvas: View {
    @Environment(Workspace.self) private var ws
    /// The widest route on the canvas (RouteWidth): the plan column widens for a row of cards.
    @State private var routeWidth: CGFloat = 0

    /// Portfolio frame + gap + plan + leading padding.
    static let contentWidth: CGFloat = 28 + 270 + 36 + 470 + 24

    var body: some View {
        // The plan once per pass: the blocks, the status and the lines all read it.
        let nodes = nodes
        let chartAt = ws.chartPlace(tradePlan: !nodes.isEmpty)
        HStack(alignment: .top, spacing: 36) {
            // Right-click on any block: the chat with it attached (BlockMenu); several blocks can go into one message.
            StudioPortfolio().blockMenu("Portfolio", radius: 26)
            // The rail's Schedule button puts it here, beside the portfolio; a row opens its page.
            if ws.showSchedule { ScheduleFrame().blockMenu("Schedule", radius: 26).transition(.opacity) }
            plan(nodes, chartAt: chartAt).frame(width: max(470, routeWidth), alignment: .topLeading)
                .onPreferenceChange(RouteWidth.self) { width in MainActor.assumeIsolated { routeWidth = width } }
            if chartAt == .beside, let chart = ws.chart {
                ChartBoard(state: chart).blockMenu("Chart · \(IntentParser.pretty(chart.coin))")
            }
        }
        .padding(.leading, 28).padding(.top, 24)
        // Full height even when the canvas is shorter: blocks never squeeze their text; drag to see the rest.
        .fixedSize(horizontal: false, vertical: true)
        // Inside the zoom: a pan moves none of the frames measured in it.
        .coordinateSpace(.named("studio"))
    }

    // MARK: Plan

    private var hasRoute: Bool { ws.intent != TradeIntent() || ws.managesPosition }
    /// A reopened canvas, or this one after its money move: its board as it was.
    private var board: CanvasSession? { ws.savedBoard ?? ws.finishedCanvas }
    /// Once the plan is on the exchange, the canvas shows the position itself instead of the old route.
    private var nodes: [StudioNode] { hasRoute && !ws.managesPosition ? StudioNode.build(ws) : [] }

    private func plan(_ nodes: [StudioNode], chartAt: ChartPlace?) -> some View {
        // A watched token opened from Favorites sits to the right of the list, not above it (the owner, 2026-10-16:
        // «открывай справа сбоку, а не снизу»).
        let beside = ws.showFavorites ? ws.detail.flatMap { place in
            TokenBoard.parse(place).flatMap { p in ws.favoriteTokens.contains { $0.chain == p.chain && $0.address.lowercased() == p.address.lowercased() } ? place : nil }
        } : nil
        return VStack(alignment: .leading, spacing: 14) {
            // A place opened from the rail is its own block above the plan or the position: outside their frame,
            // covering nothing.
            // A coin's chart opened from its row goes where any chart goes (chartPlace).
            if let place = ws.detail, place != beside, place != "chart" || chartAt == .column {
                PlaceDetailBoard(place: place)
                    .blockMenu(ws.placeTitle(place))
                    .padding(.bottom, 10)
                    .transition(.opacity)
            }
            // A scheduled item's own canvas: its card first; the chat on it changes it.
            if let key = ws.currentScheduleKey {
                ScheduleItemBoard(key: key).blockMenu(ws.scheduleEntries.first { $0.id == key }?.title ?? "Scheduled task").padding(.bottom, 10)
            }
            if let note = ws.noteCard { NoteBoard(note: note).blockMenu(note.folder.map { "Notes · \($0)" } ?? "Notes", radius: 26).padding(.bottom, 10) }
            // The rail's buttons put their boards here too.
            if ws.showReceive { ReceiveBoard().blockMenu("Top up", radius: 26) }
            LedgerBoard().blockMenu("Ledger", radius: 26)
            if ws.showFavorites {
                HStack(alignment: .top, spacing: 36) {
                    FavoritesBoard().blockMenu("Favorites", radius: nil)
                    if let beside { PlaceDetailBoard(place: beside).blockMenu(ws.placeTitle(beside)).transition(.opacity) }
                }
                .transition(.opacity)
            }
            if ws.showHistory { HistoryBoard().blockMenu("History", radius: 22).transition(.opacity) }
            // A move waiting for its signature or running has its own title and status: no «Plan · waiting» over it.
            if chartAt == .plan, let chart = ws.chart {
                // A trade plan of the chart's coin is drawn on its chart, its Cancel and Confirm on top (the owner's pick C).
                PlanChartBoard(state: chart) { planHeader(nodes) }.blockMenu("Chart · \(IntentParser.pretty(chart.coin))")
            } else if hasRoute || ws.allocationPreview != nil || (board != nil && ws.pendingAction == nil && !ws.moveRunning && ws.currentScheduleKey == nil) {
                // Nothing planned and no board kept: no header, «Plan · waiting for a task» was an empty line between boards.
                planHeader(nodes)
            }
            // Only this canvas's own position, or one the user tapped (a tap opens its chart), not every open one:
            // its board with the controls first, the chart beside it (chartPlace).
            let positions = nodes.isEmpty ? ws.positions.filter { $0.coin == ws.chart?.coin || (ws.managesPosition && $0.coin == ws.intent.asset) } : []
            ForEach(positions, id: \.coin) { PositionBoard(position: $0).blockMenu("Position · \(IntentParser.pretty($0.coin))", radius: 22) }
            if chartAt == .column, let chart = ws.chart, ws.detail != "chart" { ChartBoard(state: chart).blockMenu("Chart · \(IntentParser.pretty(chart.coin))") }
            PnLBoard().blockMenu("Profit and loss", radius: 20)
            if ws.showMovers { MoversBoard().blockMenu("Movers") }
            if ws.showAlerts, !ws.alerts.isEmpty || !ws.loanGuards.isEmpty { AlertsBoard().blockMenu("Alerts") }
            if let yields = ws.yieldOptions ?? ws.heldAnswer?.yields, !yields.isEmpty {
                YieldBubbles(options: yields).allowsHitTesting(ws.yieldOptions != nil).blockMenu("Rates", radius: nil)
            }
            if let allocation = ws.allocationPreview {
                AllocationBoard(preview: allocation).blockMenu("Spread plan", radius: nil)
            }
            RebalanceBoard().blockMenu("Rebalance", radius: nil)
            WithdrawBoard().blockMenu("Withdrawal", radius: nil)
            PositionMoveBoard().blockMenu("Position move", radius: nil)
            RunningBoard().blockMenu("Move under way", radius: nil)
            PendingAddressBoard().blockMenu("New address", radius: nil)
            if let answer = ws.serviceAnswer { ServiceAnswerBoard(answer: answer).blockMenu("\(answer.service)'s answer") }
            if nodes.isEmpty {
                if (ws.yieldOptions ?? ws.heldAnswer?.yields) == nil, ws.allocationPreview == nil, ws.rebalancePlan == nil {
                    ForEach(ws.schedules, id: \.symbol) { ScheduleBoard(schedule: $0).blockMenu("Recurring buy · \($0.symbol)") }
                    if let dca = ws.jupiterDCAs, !dca.isEmpty { JupiterDCABoard(orders: dca).blockMenu("Jupiter DCA") }
                    if let orders = ws.limitOrderList, !orders.isEmpty { LimitOrdersBoard(orders: orders).blockMenu("Limit orders") }
                    // Under a running board (a chain's move done, its next step coming) the saved one would draw it twice.
                    if let board, !ws.moveRunning { SavedBoard(canvas: board).blockMenu(ws.readable(board.title), radius: nil) } else if board == nil, positions.isEmpty, ws.schedules.isEmpty, ws.jupiterDCAs?.isEmpty ?? true, ws.limitOrderList?.isEmpty ?? true, ws.pendingAction == nil, !ws.moveRunning, ws.chart == nil, ws.serviceAnswer == nil, ws.ledgerConnect == nil,
                              (ws.canvases.first { $0.id == ws.canvasID }?.earlier ?? []).isEmpty {
                        // Never blank while something is under way: whatever path left nothing live, the canvas's last
                        // board stays until the answer or the outcome takes its place. The empty canvas is for when nothing runs.
                        // A traded plan whose position isn't there (a limit entry still waiting, or closed since) keeps it too.
                        if ws.thinking || ws.busy || ws.executing || ws.preparing || ws.managesPosition,
                           let last = ws.canvases.first(where: { $0.id == ws.canvasID }), !last.bubbles.isEmpty {
                            SavedBoard(canvas: last).blockMenu(ws.readable(last.title), radius: nil)
                        } else if ws.currentScheduleKey == nil, !(ws.showAlerts && (!ws.alerts.isEmpty || !ws.loanGuards.isEmpty)) {
                            // The alerts board is the canvas's answer then: no starter blocks under it.
                            placeholder
                        }
                    }
                }
            } else {
                let route = ws.planRoute(nodes)
                RouteCards(steps: route.steps, footer: route.footer, build: true,
                           buildKey: String(describing: ws.intent) + route.steps.map(\.label).joined())
                    .blockMenu("Plan · \(ws.intent.side == .long ? "long" : "short") \(IntentParser.pretty(ws.intent.asset))", radius: nil)
                Label(route.footer, systemImage: "signature").font(.ui(12)).foregroundStyle(.primary.opacity(0.78)).lineSpacing(2)
                    .frame(maxWidth: 560, alignment: .leading)
                // A plan the rules stop: what fits (checked by the code), raising the limit. The model's ideas are in the chat.
                if nodes.contains(where: { $0.status == .blocked }), !ws.assembling {
                    let fit = ws.planFix.map { ChatRouter.Option(title: $0.title, comment: $0.detail, command: $0.command, recommended: true) }
                    let overLimit = ws.evaluation.sizing.map { s in (ws.equity ?? 0) > 0 && s.lossAtStopUSD / ws.equity! * 100 > ws.policy.maxRiskPct } ?? false
                    if fit != nil || overLimit { NextStepsBoard(fit: fit, overLimit: overLimit) }
                }
                if let choices = ws.takeChoices ?? ws.heldAnswer?.takes, !ws.assembling {
                    TakeChoices(choices: choices, risk: ws.evaluation.sizing?.lossAtStopUSD)
                        .allowsHitTesting(ws.takeChoices != nil)
                        .blockMenu("Take-profit choices", radius: 20)
                        .transition(.opacity)
                }
            }
            // Moves already done on this canvas stay under the current one, the newest first: the newest block is on top.
            EarlierBoards()
        }
    }

    /// An empty canvas: the coin, «Pick a starting block» and six square block cards (V02 «Cards» on the design board):
    /// a picture, the name and what it does. A click puts the block's phrase into the chat.
    private var placeholder: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                BrandLogo(size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Pick a starting block").font(.ui(18, .bold))
                    if ws.hasModel {
                        Text("or type anything in the chat").font(.ui(12)).foregroundStyle(.secondary)
                    } else {
                        // The chat needs a model: the bar under it says how to connect one.
                        Text("Connect a model below to start").font(.ui(12)).foregroundStyle(.secondary)
                    }
                }
            }
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(148), spacing: 12), count: 3), alignment: .leading, spacing: 12) {
                ForEach(TemplatesPanel.templates.prefix(6), id: \.title) { t in
                    let look = TemplatesPanel.looks[t.title]
                    Button { ws.suggest(t.phrase) } label: {
                        VStack(alignment: .leading, spacing: 0) {
                            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.06)).frame(width: 34, height: 34)
                                .overlay(Image(systemName: look?.icon ?? "square.grid.2x2").font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(look.map { Color(light: $0.light, dark: $0.dark) } ?? .secondary))
                            // Top-aligned: every card's name on the same line, whether it wraps or not.
                            Text(t.title).font(.ui(13.5, .bold)).lineLimit(2).fixedSize(horizontal: false, vertical: true).padding(.top, 14)
                            if let line = look?.line {
                                Text(line).font(.ui(11)).foregroundStyle(.secondary).lineLimit(2).padding(.top, 3)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(14)
                        .frame(width: 148, height: 140, alignment: .topLeading)
                        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Brand.card))
                        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Brand.cardBorder))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .modifier(HoverLift(radius: 18))
                    .pointerStyle(.link)
                    .help("Puts “\(t.phrase)” into the chat")
                }
            }
        }
        .frame(width: 470, alignment: .leading)
    }

    /// The plan's title, its status and its buttons: over the route cards, or on top of the chart it is drawn on.
    private func planHeader(_ nodes: [StudioNode]) -> some View {
        HStack(spacing: 8) {
            Text(ws.allocationPreview.map { "Plan · spread \($0.asset) across the best rates" }
                 ?? (hasRoute ? "\(ws.managesPosition ? "Position" : "Plan") · \(ws.intent.side == .long ? "long" : "short") \(IntentParser.pretty(ws.intent.asset))" : board.map { ws.readable($0.title) } ?? "Plan"))
                .font(.ui(14, .semibold))
            if ws.assembling { AssemblyCount(chip: true) } else { StatusChip(text: statusText(nodes), tint: statusTint(nodes)) }
            // An open position is on its market for good: nothing to pick until it closes.
            if hasRoute, !ws.managesPosition { MarketPicker() }
            Spacer(minLength: 12)
            // Top right: a live plan's Cancel and Confirm; a board shown as it was (its move gone stale) only Refresh.
            if hasRoute, !ws.managesPosition {
                PlanButtons()
            } else if ws.allocationPreview != nil, ws.pendingAllocation != nil {
                // A spread waiting to be signed: its Confirm on the canvas too, not only under the chat.
                PendingButtons()
            } else if !hasRoute, let b = board, b.outcome == nil,
                      // The request that drew it, asked again with its note: a task's steps or a card's title is still not
                      // what the person typed.
                      let request = Message.request(in: b.messages) {
                Button { Task { await ws.send(request.text, note: request.note) } } label: {
                    Label("Refresh", systemImage: "arrow.clockwise").font(.ui(13, .semibold)).padding(.horizontal, 6)
                }
                .buttonStyle(.bordered).controlSize(.large).disabled(ws.busy)
                .help("Asks “\(request.text)” again for fresh numbers")
            }
        }
    }

    private func statusText(_ nodes: [StudioNode]) -> String {
        if ws.allocationPreview != nil { return ws.pendingAllocation != nil ? "ready to sign" : "nothing to place" }
        guard hasRoute else { return board.map { $0.outcome.map { $0.ok ? "executed" : "failed" } ?? "saved canvas" } ?? "waiting for a task" }
        if ws.managesPosition { return ws.positions.contains { $0.coin == ws.intent.asset } ? "position open" : "done · position closed" }
        if nodes.contains(where: { $0.status == .blocked }) { return ws.planBlocker.map { ws.say("stopped: ", "стоп: ") + $0.short } ?? "stopped by the rules" }
        if ws.planIsReady, ws.policy.limitMode == .ask, ws.overRiskLimit { return ws.say("over the limit · asks first", "выше лимита · спросит") }
        return ws.planIsReady ? "ready to sign" : "needs details"
    }

    private func statusTint(_ nodes: [StudioNode]) -> Color {
        if ws.allocationPreview != nil { return ws.pendingAllocation != nil ? Brand.profit : .secondary }
        if !hasRoute, let o = board?.outcome { return o.ok ? Brand.profit : Brand.loss }
        guard hasRoute, !ws.assembling else { return .secondary }
        if nodes.contains(where: { $0.status == .blocked }) { return Brand.blockedInk }
        if ws.planIsReady, ws.policy.limitMode == .ask, ws.overRiskLimit { return Brand.jevInk }
        return ws.planIsReady || ws.managesPosition ? Brand.profit : Brand.jevInk
    }
}

// MARK: Plan nodes

struct StudioNode: Identifiable {
    enum Kind: String { case source, bridge, position, protection, risk, jev, outcome, other }
    let id: String
    let kind: Kind
    let label: String
    let title: String
    let lines: [String]
    let status: Block.Status
    var asset: String = ""
    var long = true
    /// Which signature this step is (1, 2, …); nil for checks and for steps that move nothing.
    var signature: Int?

    /// 0 — left column, 1 — right, 2 — full width under both.
    var column: Int {
        switch kind {
        case .source, .bridge, .risk, .other: 0
        case .position, .protection, .jev: 1
        case .outcome: 2
        }
    }

    @MainActor static func build(_ ws: Workspace) -> [StudioNode] {
        var out = ws.blocks.map { b in
            let kind: Kind = switch b.id {
            case "source": .source
            case "bridge": .bridge
            case "position": .position
            case "protection": .protection
            case "risk": .risk
            default: .other
            }
            return StudioNode(id: b.id, kind: kind, label: b.label, title: b.title, lines: Array(b.lines.prefix(4)), status: b.status,
                              asset: ws.intent.asset, long: ws.intent.side == .long)
        }
        // What the user signs: the bridge (when there is one), the entry, and the stop and take on the exchange.
        var n = 0
        for i in out.indices where [.bridge, .position, .protection].contains(out[i].kind) && out[i].status != .info {
            n += 1
            out[i].signature = n
        }
        if let r = ws.planReview {
            // What was checked, each line a fact the code or a second model confirmed: your words, then what the money
            // touches — the token, the bridge's program, the destination, the market. The transactions themselves are
            // checked the same way at Execute, before Touch ID.
            var lines = [r.concern ? r.text : "Matches your request."]
            let bridging = ws.quote != nil || ws.resolved.intent.amountUSDC != nil
                || ws.blocks.contains { $0.id == "bridge" && $0.status != .info && $0.status != .needsInput }
            if bridging {
                lines.append(ws.fundingNet.map { "\($0.key == "robinhood" ? "USDG" : "USDC") on \($0.name): \($0.usdc.prefix(6))…\($0.usdc.suffix(4))." } ?? "USDC: Circle's token on Solana, EPjF…Dt1v.")
                lines.append("Bridge: \(ws.quote?.provider ?? "Relay"), its program on the allowed list; each signature is checked again at Execute.")
            }
            if isEVMAddress(ws.hlAddress) { lines.append("To: your own Hyperliquid account \(ws.hlAddress.prefix(6))…\(ws.hlAddress.suffix(4)).") }
            if ws.market != nil { lines.append("Market: \(IntentParser.pretty(ws.intent.asset)) on Hyperliquid.") }
            if let t = ws.txReview { lines.append("Signatures: " + t.text) }
            let doubt = r.concern || ws.txReview?.concern == true
            out.append(StudioNode(id: "jev", kind: .jev, label: "Second check", title: doubt ? "Has doubts" : "All correct",
                                  lines: lines, status: doubt ? .warning : .ready))
        } else if let note = ws.jevNote, ws.evaluation.sizing != nil {
            // Unreachable: the card says so, rather than the check silently missing from the route.
            out.append(StudioNode(id: "jev", kind: .jev, label: "Second check", title: "Not checking", lines: [note], status: .info))
        }
        if let s = ws.evaluation.sizing {
            var line = "If stopped: −\(Fmt.usd(s.lossAtStopUSD))"
            if let profit = s.profitAtTakeUSD { line += "   ·   if take: +\(Fmt.usd(profit))" }
            out.append(StudioNode(id: "outcome", kind: .outcome, label: "Result", title: line, lines: [], status: .info))
        }
        return out
    }
}

/// A trade plan's Cancel and Confirm, at the top right of its route. Confirm opens the simulation and Touch ID signs;
/// while a rule stops the plan or a detail is missing it is grey and says why.
struct PlanButtons: View {
    @Environment(Workspace.self) private var ws

    var body: some View {
        let ready = ws.planIsReady
        HStack(spacing: 8) {
            Button("Cancel") { withAnimation(StudioView.spring) { ws.clearPlan() } }
                .buttonStyle(.bordered).controlSize(.large)
            // Stopped, with a change that passes every rule: the button makes it, and Confirm comes back.
            if !ready, let fix = ws.planFix {
                Button { Task { await ws.send(fix.command) } } label: {
                    Label(fix.title, systemImage: "wand.and.stars").font(.ui(13, .semibold)).padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).tint(Brand.accent)
                .help((ws.planBlocker?.sentence ?? "") + " " + fix.detail)
            } else {
            Button { Task { await ws.prepareExecution() } } label: {
                Label(ws.signerWallet == nil ? "Preview" : "Confirm", systemImage: ready ? Presence.icon : "lock.fill").font(.ui(13, .semibold)).padding(.horizontal, 6)
            }
            // A disabled prominent button still reads blue on macOS 26: grey and locked says it can't go yet.
            .buttonStyle(.borderedProminent).controlSize(.large).tint(ready ? nil : .gray)
            .disabled(!ready || ws.previewWallet == nil || ws.executing || ws.preparing)
            .help(ready ? "Shows the simulation, then signs after \(Presence.name)" : ws.missingDetails.map { "Needs \($0) first" } ?? ws.planBlocker?.sentence ?? "A rule on the canvas stops this plan")
            }
        }
        .disabled(ws.busy)
        // The SIGN card counts the fee approval the first trade asks for.
        .task(id: ws.hlAddress) { if ws.feeApproved != true { await ws.loadFeeApproval() } }
    }
}

extension Workspace {
    /// The trade plan as route cards, in the order it happens: the money from Solana (or already on Hyperliquid), the
    /// bridge, the rules and Jev's check, the position, its stop and take, and what it comes to. A step a rule stops,
    /// or that waits for a detail, says so on its card; its lines open with a click.
    func planRoute(_ nodes: [StudioNode]) -> (steps: [ActivityBubble], footer: String) {
        // The plan as the rules filled it: the leverage, stop and limit by the book are on the cards too.
        let intent = resolved.intent
        func node(_ kind: StudioNode.Kind) -> StudioNode? { nodes.first { $0.kind == kind } }
        func state(_ s: Block.Status, check: Bool = false) -> String {
            switch s {
            case .blocked: "blocked"
            case .needsInput: "attention"
            case .ready, .warning, .info: check ? "passed" : "info"
            case .noData: "info"
            }
        }
        func card(_ label: String, _ title: String, _ lines: [String], _ status: String, logo: String? = nil, _ fill: RouteFill, money: [MoneyMove] = []) -> ActivityBubble {
            ActivityBubble(kind: "step", label: label, title: title, lines: lines, status: status, asset: intent.asset, logo: logo, fill: fill,
                           money: money.isEmpty ? nil : money)
        }
        // A price alert tied to the plan comes first: the plan waits for that price.
        var steps: [ActivityBubble] = planAlertStep.map { [$0] } ?? []
        let sizing = evaluation.sizing
        let name = IntentParser.pretty(intent.asset).components(separatedBy: " (").first ?? intent.asset
        // Rows are «label\tvalue» (StepLine): the eye finds the number without reading a sentence.
        func row(_ label: String, _ value: String) -> String { "\(label)\t\(value)" }
        // «Not needed»: the margin is on Hyperliquid already, and the route starts there.
        let bridge = node(.bridge).flatMap { $0.status == .info ? nil : $0 }
        if let source = node(.source) {
            if let bridge {
                // What goes over: the quote's, the amount asked for, or — while a rule stops the plan and nothing is
                // quoted — what the margin and fees come to, so the card always says how much.
                let free = hl?.withdrawable ?? 0
                let need = sizing.map { max(0, $0.margin + $0.feesUSD - free).rounded(2, .up) }
                let asked = resolved.intent.amountUSDC
                let send = quote?.amountIn ?? asked ?? need
                let approx = quote == nil && asked == nil ? "≈ " : ""
                // Solana short: the USDC leaves straight from the EVM network that has it (fundingNet).
                let from = fundingNet, have = from.map { usdc(on: $0.key) ?? 0 } ?? solana?.usdc
                // The wallet's USDC now and after: the card's money box.
                let wallet = have.map { h in [MoneyMove(place: from?.name ?? "Solana", symbol: "USDC", was: h, after: max(0, h - (send ?? 0)), approx: !approx.isEmpty)] } ?? []
                var lines: [String] = wallet.isEmpty || send == nil ? have.map { [row("wallet", Fmt.num($0))] } ?? [] : []
                if source.status == .blocked, let short = source.lines.last { lines.insert(short, at: 0) }
                steps.append(card("FROM · \((from?.name ?? "Solana").uppercased())", send.map { "\(approx)\(Fmt.num($0)) USDC" } ?? "USDC",
                                  lines.isEmpty && wallet.isEmpty ? source.lines : lines, state(source.status),
                                  logo: from.flatMap { ModuleNetwork(place: $0.key)?.logo } ?? "sol", from.flatMap { RouteFill(rawValue: $0.key) } ?? .solana,
                                  money: send == nil ? [] : wallet))
                // Its amount waits for the position's checks: nothing for the user to do here.
                let oneClick = bridge.label.contains("1Click") && !bridge.label.contains("Relay")
                var lines2: [String]
                if let q = quote {
                    lines2 = [row("sends", "\(Fmt.num(q.amountIn)) USDC"), row("arrives", "\(Fmt.num(q.amountOut)) USDC"),
                              row("fee", Fmt.usd(q.amountIn - q.reserve - q.amountOut) + (q.time.firstMatch(of: /\d+\s*s\b/).map { " · \($0.0)" } ?? ""))]
                    if q.opening { lines2.append(q.provider == "Relay" ? "incl. Hyperliquid's one-time account fee" : "opens the account, no opening fee") }
                } else {
                    lines2 = (send.map { [row("sends", "≈ \(Fmt.num($0)) USDC")] } ?? []) + ["quoted once the position passes the checks"]
                }
                // What lands on Hyperliquid: the quote's, else about what goes over.
                let lands = quote?.amountOut ?? send
                steps.append(card(oneClick ? "BRIDGE · 1CLICK" : "BRIDGE · RELAY", "→ Hyperliquid", lines2,
                                  bridge.status == .needsInput ? "info" : state(bridge.status), logo: oneClick ? "usdc" : "relay", .relay,
                                  money: lands.map { [MoneyMove(place: "Hyperliquid", symbol: "USDC", was: free, after: free + $0, approx: quote == nil)] } ?? []))
            } else {
                steps.append(card("FROM · HYPERLIQUID", hl.map { "\(Fmt.num($0.withdrawable)) USDC" } ?? "USDC",
                                  ["the margin is on Hyperliquid already"], "info", logo: "hype", .hyperliquid))
            }
        }
        if let r = node(.risk) {
            var lines: [String] = []
            if let s = sizing {
                let pct = equity.flatMap { $0 > 0 ? (s.lossAtStopUSD / $0 * 100).rounded(1, .plain) : nil }
                lines.append(row("risk", Fmt.usd(s.lossAtStopUSD) + (pct.map { " · \(Fmt.num($0))%" } ?? "")))
                lines.append(row("limit", policy.maxRiskPct >= RiskPolicy.noLimit ? "none" : "\(Fmt.num(policy.maxRiskPct))% a trade"))
                if let profit = s.profitAtTakeUSD, s.lossAtStopUSD > 0 { lines.append(row("reward/risk", "1:\(Fmt.num((profit / s.lossAtStopUSD).rounded(1, .plain)))")) }
            }
            // A rule it breaks, in its own words, first.
            lines.insert(contentsOf: r.lines.filter { $0.hasPrefix("✗") }, at: 0)
            steps.append(card("CHECK RULES", r.title, lines.isEmpty ? r.lines : lines, state(r.status, check: true), .check))
        }
        if let j = node(.jev) {
            steps.append(card("SECOND CHECK", j.title, j.lines,
                              j.status == .info ? "info" : j.status == .warning ? "attention" : "passed", .check))
        }
        if let p = node(.position) {
            let leverage = "\(Fmt.num(intent.leverage ?? 1))×"
            var lines = p.lines
            if let s = sizing, let m = market {
                lines = [row("amount", "\(Fmt.num(s.size, maxFraction: m.szDecimals)) \(name)"),
                         row(intent.entryPx == nil ? "entry" : "limit", "\(intent.entryPx == nil ? "≈ " : "")\(Fmt.price(s.entry))"),
                         row("margin", Fmt.usd(s.margin)),
                         row(intent.twapMinutes == nil ? "liquidation" : "liquidation, fills 3% worse", "≈ \(Fmt.price(s.liquidationPrice))")]
            }
            // What stops it goes first, in red.
            // Unsized, the block's lines are already the problem: once is enough.
            if p.status == .blocked, let problem = evaluation.problem ?? p.lines.last, !lines.contains(problem) { lines.insert(problem, at: 0) }
            // The size and the leverage are the title: the first thing read.
            steps.append(card("OPEN \(p.long ? "LONG" : "SHORT") · \(name.uppercased())", sizing.map { "\(Fmt.usd($0.notional)) · \(leverage)" } ?? "\(name) \(leverage)",
                              lines, state(p.status), logo: TokenLogo.name(forAsset: intent.asset) ?? "hype", .hyperliquid))
        }
        if let s = node(.protection) {
            var lines = s.lines
            if let z = sizing, let stop = intent.stopPct {
                lines = [row("stop", "\(Fmt.price(z.stopPrice)) · −\(Fmt.pct(stop))")]
                if let tp = z.takePrice {
                    lines.append(row("take", "\(Fmt.price(tp)) · +\(Fmt.pct((abs(tp - z.entry) / z.entry * 100).rounded(1, .plain)))"))
                }
                // The trailing stop is Hyperliquid's own: the sheet says so, or the second check reads it as missing.
                if let t = intent.trailingPct {
                    lines.append(row("trailing", "\(Fmt.pct(t)) behind the best price" + (intent.entryPx == nil ? "" : ", moved by ihatecrypto while it's open")))
                }
                let orders = 1 + (z.takePrice == nil ? 0 : 1) + (intent.trailingPct == nil || intent.entryPx != nil ? 0 : 1)
                lines.append(orders == 3 ? "all wait on the exchange" : orders == 2 ? "both wait on the exchange" : intent.isHedge ? "guards the margin" : "waits on the exchange")
            }
            let title = (["Stop"] + (sizing?.takePrice == nil ? [] : ["take"]) + (intent.trailingPct == nil ? [] : ["trailing"])).joined(separator: " + ")
            steps.append(card("PROTECT", title, lines, state(s.status), logo: "hype", .hyperliquid))
        }
        // What Confirm does: the simulation first, then Touch ID for every signature — ihatecrypto's fee approval on the
        // first trade is one of them.
        let signing = nodes.filter { $0.signature != nil }.count + ((prepared?.asksFee ?? (feeApproved == false)) ? 1 : 0)
        if sizing != nil, signing > 0 {
            steps.append(card(prepared == nil ? "SIMULATION · ON CONFIRM" : "SIMULATION · PASSED", prepared == nil ? "Shows first" : "As planned",
                              prepared.map { Array($0.changes.prefix(3)) } ?? ["every balance, before and after", "nothing is signed before it"],
                              prepared == nil ? "info" : "passed", .check))
            steps.append(card(ledgerActive ? "SIGN · LEDGER" : "SIGN · \(Presence.signShort.uppercased())", "\(signing) signature\(signing == 1 ? "" : "s")",
                              prepared?.steps ?? [ledgerActive ? "each one approved on the device" : "one \(Presence.signShort) covers them all"], "info", .check))
        }
        if let s = sizing {
            var lines = [row("at the stop", "−\(Fmt.usd(s.lossAtStopUSD))")]
            if let profit = s.profitAtTakeUSD { lines.append(row("at the take", "+\(Fmt.usd(profit))")) }
            // One row: a compact card shows three. ihatecrypto's part named beside the total.
            lines.append(row("fees", "≈ \(Fmt.usd(s.feesUSD)) · ihatecrypto \(Fmt.usd(s.builderFeesUSD))"))
            steps.append(card("RESULT · ESTIMATE", "−\(Fmt.usd(s.lossAtStopUSD))" + (s.profitAtTakeUSD.map { " / +\(Fmt.usd($0))" } ?? ""), lines, "info", .check))
        }
        let footer = "Execute shows the simulation first, then \(signing) signature\(signing == 1 ? "" : "s") — nothing is signed before "
            + (ledgerActive ? "you approve it on your Ledger." : "\(Presence.signName).")
        return (steps, footer)
    }
}

// MARK: Floating chat

/// Where the chat is scrolled, for following its end.
private struct ChatScroll: Equatable {
    var y: CGFloat
    var height: CGFloat
    var atEnd: Bool
}

struct FloatingChat: View {
    @Environment(Workspace.self) private var ws
    @Environment(\.colorScheme) private var scheme
    var compact = false
    var wide = false
    let toggleCompact: () -> Void
    var toggleWide: () -> Void = {}
    /// The header moves the chat anywhere; a double-click brings it home. The header buttons still click.
    @Binding var drag: CGSize
    var endDrag: (CGSize) -> Void = { _ in }
    var dock: () -> Void = {}
    /// The first of the four starting points shown: a different four each launch.
    @State private var ideasStart = Int.random(in: 0..<TemplatesPanel.templates.count)
    /// The chat follows what's written to its end, the answer as it streams too — unless the person scrolled up to read:
    /// then it stays where they are until they're back at the end or send something (the owner, 2026-10-19).
    @State private var follow = true

    var body: some View {
        // T4: on an attested NEAR AI model the header says the chat is private, with the proof a click away.
        let tee = ws.teeVerified
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                BrandLogo(size: 30, mood: mood, animated: true)
                    .overlay(alignment: .bottomTrailing) { if tee != nil { TEELockBadge().offset(x: 5, y: 5) } }
                VStack(alignment: .leading, spacing: 1) {
                    Text(tee == nil ? "Assistant" : "Private assistant").font(.ui(14, .semibold))
                    Text(tee == nil ? status : "Runs in sealed hardware. The host can't read this chat.")
                        .font(.ui(10)).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                if let tee { TEEProofButton(verified: tee, model: ws.model) }
                Button { withAnimation(StudioView.spring) { ws.newCanvas() } } label: { headerIcon("square.and.pencil") }
                    .buttonStyle(.hoverIcon).help("New canvas").disabled(ws.busy)
                Button(action: toggleWide) { headerIcon(wide ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") }
                    .buttonStyle(.hoverIcon).help(wide ? "Narrow chat" : "Chat on half the window")
                Button(action: toggleCompact) { headerIcon(compact ? "chevron.up" : "minus") }
                    .buttonStyle(.hoverIcon).help(compact ? "Full-height chat" : "Compact chat")
            }
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 8)
            .background(Color.clear.contentShape(Rectangle()).pointerStyle(.grabIdle).gesture(DragGesture(minimumDistance: 4, coordinateSpace: .global)
                .onChanged { drag = $0.translation }
                .onEnded { endDrag($0.translation) })
                .simultaneousGesture(TapGesture(count: 2).onEnded { dock() }))
            .background {
                if tee != nil {
                    UnevenRoundedRectangle(topLeadingRadius: 26, topTrailingRadius: 26, style: .continuous).fill(Brand.tee.opacity(0.08))
                        .overlay(alignment: .bottom) { Rectangle().fill(Brand.tee.opacity(0.25)).frame(height: 1) }
                }
            }
            .padding(.bottom, tee == nil ? 0 : 6)

            ScrollViewReader { proxy in
                ScrollView {
                    // Not lazy: a lazy stack anchored at the bottom dropped the first message when it replaced the intro.
                    VStack(alignment: .leading, spacing: 14) {
                        ChatHistory(messages: Array(ws.messages.dropFirst()), running: ws.executing)
                        DraftReply()
                        Color.clear.frame(height: 0).id(ChatHistory.end)
                        if ws.messages.count <= 1 {
                            Text("Your portfolio is on the canvas. Tell me what to do with your money — in any language — and I’ll build the plan next to it. Nothing moves without your signature.")
                                .font(.ui(14)).foregroundStyle(.secondary)
                            // Full-width cards with an icon, not capsules: the model and network chips under them are capsules.
                            // Four of the plan templates at a time; the arrows bring the next four.
                            HStack {
                                Spacer()
                                Button { withAnimation(.snappy) { ideasStart += 4 } } label: { headerIcon("arrow.clockwise") }
                                    .buttonStyle(.hoverIcon).help("Other starting points")
                            }
                            .padding(.top, 4)
                            VStack(spacing: 6) {
                                let all = TemplatesPanel.templates
                                ForEach((0..<4).map { all[(ideasStart + $0) % all.count] }, id: \.title) { t in
                                    Button { ws.suggest(t.phrase) } label: {
                                        HStack(spacing: 10) {
                                            Image(systemName: TemplatesPanel.looks[t.title]?.icon ?? "square.grid.2x2")
                                                .font(.system(size: 13, weight: .semibold)).foregroundStyle(Brand.accentInk)
                                                .frame(width: 28, height: 28)
                                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Brand.accent.opacity(0.12)))
                                            // What it does in plain words; the phrase itself types out in the field on a click.
                                            VStack(alignment: .leading, spacing: 1) {
                                                Text(t.title).font(.ui(13, .semibold)).foregroundStyle(.primary)
                                                Text(TemplatesPanel.looks[t.title]?.line ?? t.phrase).font(.ui(11)).foregroundStyle(.secondary)
                                            }
                                            .lineLimit(1).truncationMode(.tail)
                                            Spacer(minLength: 6)
                                            Image(systemName: "arrow.up.left").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                                        }
                                        .padding(7).padding(.trailing, 5)
                                        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Brand.card))
                                        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Brand.cardBorder))
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain).modifier(HoverLift(radius: 12))
                                    // The scheme it builds, step by step, before anything is typed.
                                    .help("Puts “\(t.phrase)” in the field to edit and send\n\n"
                                          + (TemplatesPanel.steps[t.title] ?? []).map { "\($0.0): \($0.1)" }.joined(separator: "\n"))
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 14).padding(.bottom, 8)
                }
                .defaultScrollAnchor(.bottom)
                // Up by the person (the content the same height): stop following; at the end again: follow. The chat
                // growing or shrinking under a follower (a streamed answer, cards, a step line) keeps the end in view.
                .onScrollGeometryChange(for: ChatScroll.self) { g in
                    ChatScroll(y: g.contentOffset.y, height: g.contentSize.height, atEnd: g.visibleRect.maxY >= g.contentSize.height - 24)
                } action: { old, new in
                    if new.atEnd { follow = true }
                    else if new.height == old.height, new.y < old.y - 1 { follow = false }
                    else if follow, new.height != old.height { proxy.scrollTo(ChatHistory.end, anchor: .bottom) }
                }
                // Not animated: a scroll animation redraws the whole window every frame, and execution adds a line at a time.
                // Their own message always brings the end back.
                .onChange(of: ws.messages.count) {
                    if ws.messages.last?.fromUser == true { follow = true }
                    if follow { proxy.scrollTo(ChatHistory.end, anchor: .bottom) }
                }
                // Cards come under a reply already shown: in view with it, and when they don't all fit, the question
                // they answer stays in view from its top (a reply grouped into steps has no id here: the end it is).
                .onChange(of: ws.nextSteps?.message) {
                    guard follow, let id = ws.nextSteps?.message else { return }
                    proxy.scrollTo(ChatHistory.end, anchor: .bottom)
                    // After the cards are laid out: in this turn the bottom anchor pulled it back to the end as they grew.
                    DispatchQueue.main.async { proxy.scrollTo(id, anchor: .top) }
                }
                // The card ↑↓ moved to, in view.
                .onChange(of: ws.cardKey) { if let k = ws.cardKey, let id = ws.nextSteps?.message { proxy.scrollTo(Answers.cardID(id, k)) } }
            }

            if ws.assembling {
                AssemblyCount(chip: false).padding(.horizontal, 14).padding(.bottom, 4).transition(.opacity)
            }
            ChatActions().padding(.horizontal, 14)

            ChatComposer()
        }
        .frame(maxHeight: .infinity)
        .environment(\.colorScheme, scheme)
        // Liquid Glass, floating over the canvas like the rail.
        .measuredGlass(.regular.tint(Brand.glassTint), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay { if tee != nil { RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(Brand.tee.opacity(0.45)).allowsHitTesting(false) } }
    }

    private func headerIcon(_ name: String) -> some View {
        Image(systemName: name).font(.system(size: 13, weight: .semibold))
    }

    /// The coin's face in the header: working, waiting for the user, done, or something went wrong; listening, or
    /// looking at a menu or Settings the person has open.
    private var mood: BrandLogo.Mood {
        if ws.executionError != nil { return .error }
        if ws.thinking || ws.executing || ws.preparing || ws.assembling { return .thinking }
        if ws.voice.listening { return .listening }
        if ws.tuning != nil { return .tuning }
        if ws.pendingText != nil || ws.pendingAllocation != nil { return .waiting }
        if let outcome = (ws.savedBoard ?? ws.finishedCanvas)?.outcome { return outcome.ok ? .done : .error }
        return .idle
    }

    /// The line under «Assistant», in step with the face.
    private var status: String {
        switch mood {
        case .error: "Something went wrong"
        case .thinking: ws.executing ? "Carrying it out" : "Working on it"
        case .listening: "Listening…"
        case .tuning: ws.tuning ?? ""
        case .waiting: "Waiting for your Confirm"
        case .done: "Done"
        case .idle, .asleep: "Waiting for you"
        }
    }
}

/// The one thing to do next under the chat: sign the allocation, execute the plan, or manage the open position.
/// Its own view: it reads the plan and prices, so a balance refresh redraws these buttons, not the whole chat.
private struct ChatActions: View {
    @Environment(Workspace.self) private var ws

    var body: some View {
        if ws.pendingText != nil || ws.pendingAllocation != nil {
            // A move waiting for Confirm: its Cancel and Confirm are in the field (ChatComposer.waitingBar).
            EmptyView()
        } else if ws.managesPosition, ws.positions.contains(where: { $0.coin == ws.intent.asset }) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach([("move stop to breakeven", "shield.lefthalf.filled"), ("trail 2%", "arrow.up.forward"),
                             ("close half", "circle.lefthalf.filled"), ("close", "xmark.circle")], id: \.0) { phrase, icon in
                        Button { Task { await ws.send(phrase) } } label: { Label(phrase, systemImage: icon) }
                            .buttonStyle(.plain).font(.ui(12))
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Capsule().fill(Brand.glassFill))
                            .overlay(Capsule().strokeBorder(Brand.glassRim))
                            .foregroundStyle(phrase == "close" ? Brand.loss : Color.primary)
                    }
                }
            }
            .padding(.bottom, 4)
        } else if ws.intent != TradeIntent(), !ws.managesPosition {
            // Once: each read builds the whole plan again.
            let ready = ws.planIsReady
            VStack(alignment: .leading, spacing: 6) {
                if let r = ws.planReview {
                    Label(r.text, systemImage: r.concern ? "exclamationmark.triangle.fill" : "checkmark.seal")
                        .font(.ui(10)).foregroundStyle(r.concern ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary)).lineLimit(2)
                }
                HStack {
                    if ws.executing || ws.preparing { ProgressView().controlSize(.small) }
                    if !ready, !ws.preparing, !ws.executing, let fix = ws.planFix {
                        Button { Task { await ws.send(fix.command) } } label: { primary(fix.title, enabled: true) }
                            .buttonStyle(.plain)
                            .help(fix.detail)
                    } else {
                        Button { Task { await ws.prepareExecution() } } label: {
                            primary(ws.signerWallet == nil ? "Preview" : "Execute", enabled: ready)
                        }
                        .buttonStyle(.plain)
                        .disabled(!ready || ws.previewWallet == nil || ws.executing || ws.preparing)
                    }
                }
                // A grey Execute says why, and the missing details are one tap away.
                if !ready, !ws.preparing, !ws.executing {
                    HStack(spacing: 8) {
                        Label(ws.missingDetails.map { "Execute needs \($0)." }
                              ?? ws.planBlocker.map { $0.sentence + (ws.planFix == nil ? "" : ws.say(" The button above changes that; then Execute.", " Кнопка выше это исправит, потом Execute.")) }
                              ?? "A rule on the canvas stops this plan.", systemImage: "lock.fill")
                            .font(.ui(10, .semibold)).foregroundStyle(.orange)
                        Spacer(minLength: 4)
                        if ws.missingDetails != nil {
                            Button { Task { await ws.send("by the book") } } label: {
                                Text("By the book").font(.ui(12, .semibold)).foregroundStyle(Brand.onAccent)
                                    .padding(.horizontal, 12).padding(.vertical, 6)
                                    .background(Capsule().fill(Brand.accent))
                            }
                                .buttonStyle(.plain).pointerStyle(.link)
                                .help("Stop from 4h volatility, take at 2R, 1% of capital at risk")
                        }
                    }
                }
                Text("Edit it in words: “take like the pros”, “risk $0.20”, “entry on a 1% pullback”.")
                    .font(.ui(10)).foregroundStyle(.secondary)
            }
            .padding(.bottom, 4)
        }
    }

    /// The one orange capsule: dark text on orange reads in both themes; grey when it can't be pressed yet.
    private func primary(_ title: String, enabled: Bool = true) -> some View {
        Text(title).font(.ui(14, .semibold)).foregroundStyle(enabled ? Brand.onAccent : Color.secondary)
            .frame(maxWidth: .infinity, minHeight: 42)
            .background(Capsule().fill(enabled ? Brand.accent : Color.primary.opacity(0.08)))
            .overlay(Capsule().strokeBorder(enabled ? Color.white.opacity(0.35) : .clear))
    }
}

/// The voice as bars, the newest on the left: taller the louder, a dot in silence. Heights flow into each other as
/// the row moves right instead of jumping, and the older half fades out.
private struct VoiceBars: View {
    /// Its levels (oldest first, 0…1) are read here, not in the composer: ten readings a second redraw the wave, not
    /// the field and its buttons.
    let voice: VoiceInput

    var body: some View {
        let levels = voice.levels
        let bars = Array(levels.reversed())
        HStack(spacing: 3) {
            ForEach(bars.indices, id: \.self) { i in
                Capsule().fill(Brand.accent)
                    .frame(width: 3, height: 3 + 23 * bars[i])
                    .opacity(i < bars.count / 2 ? 1 : 1 - 0.85 * Double(i - bars.count / 2) / Double(bars.count - bars.count / 2))
            }
        }
        // Not animated: ten readings a second kept a 0.2 s animation running, redrawing the window, for the whole dictation.
        .frame(maxWidth: .infinity, maxHeight: 30, alignment: .leading)
        .clipped()
        .accessibilityHidden(true)
    }
}

/// No model reads the chat yet: instead of a field whose words would only be guessed at, how to get one — a subscription,
/// a key, or a model on this Mac — or, for the model on this Mac, what it still needs: Ollama running, the model downloaded.
private struct ConnectModelBar: View {
    @Environment(Workspace.self) private var ws

    var body: some View {
        let info = ws.provider.info, model = ws.model, name = LLMCatalog.displayName(model: model)
        let local = info.kind == .local && info.unavailable == nil && LLMCatalog.chatRefusal(model: model) == nil
        let down = local && ws.localServers[info.id] == false
        let outdated = local && info.id == "ollama" && ws.ollamaOutdated
        let size = ws.modelSizes[model]
        VStack(alignment: .leading, spacing: 8) {
            if outdated {
                title("Ollama \(ws.ollamaVersion ?? "") is too old for \(name)",
                      "Update it to \(ws.ollamaLatest.map { "the newest, \($0)" } ?? "the newest") — free, right here — then download the model.")
            } else if down {
                title(info.id == "ollama" ? "Ollama isn't running" : "\(info.name) isn't running",
                      "Open it to chat with a model on this Mac — or connect a subscription instead.")
            } else if local {
                title("\(name) isn't on this Mac yet", size.map { gb in
                    "≈ \(Fmt.num(Decimal(gb), maxFraction: 1)) GB to download; it runs in ≈ \(Fmt.num(Decimal(gb * 1.2), maxFraction: 0)) GB of this Mac's \(Int(OllamaModels.memoryGB.rounded())) GB"
                        + (OllamaModels.fits(sizeGB: gb) ? "." : " — too big for it: pick a smaller one or a subscription.")
                } ?? "Download it, or use one this Mac already has.")
            } else if LLMCatalog.chatRefusal(model: model) != nil {
                title("\(name) is too small for the chat", "Pick a bigger model above, or connect a subscription.")
            } else {
                title("Connect a model to chat", "The chat needs a model to understand you: a subscription you already pay for, an API key, or a free model on this Mac.")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if outdated {
                        chip(ws.ollamaInstall ?? ws.modelDownloads[model].map { "Downloading · \(Int($0 * 100))%" } ?? "Update Ollama" + (ws.ollamaLatest.map { " to \($0)" } ?? "") + " and download",
                             symbol: "arrow.down.circle", accent: true) {
                            Task { await ws.setUpLocal() }
                        }
                        .disabled(ws.ollamaInstall != nil)
                        chip("Check again", symbol: "arrow.clockwise") { Task { await ws.refreshLocalModels() } }
                    } else if down {
                        if OllamaModels.installed, info.id == "ollama" {
                            chip("Open Ollama", symbol: "play.circle") { OllamaModels.start() }
                        } else if info.id == "ollama" {
                            chip(ws.ollamaInstall ?? "Get Ollama" + (ws.ollamaLatest.map { " \($0)" } ?? "") + " and a model", symbol: "arrow.down.circle", accent: true) {
                                Task { await ws.setUpLocal() }
                            }
                            .disabled(ws.ollamaInstall != nil)
                        }
                        chip("Check again", symbol: "arrow.clockwise") { Task { await ws.refreshLocalModels() } }
                    } else if local, info.id == "ollama" {
                        if let p = ws.modelDownloads[model] {
                            chip("Downloading · \(Int(p * 100))%", symbol: "arrow.down.circle") {}.disabled(true)
                        } else if size.map({ OllamaModels.fits(sizeGB: $0) }) != false {
                            chip(size.map { "Download · ≈ \(Fmt.num(Decimal($0), maxFraction: 1)) GB" } ?? "Download", symbol: "arrow.down.circle", accent: true) {
                                Task { await ws.downloadModel(model) }
                            }
                        }
                        // Models this Mac already has: one click and the chat opens.
                        ForEach((ws.liveModels[info.id] ?? []).filter { LLMCatalog.chatRefusal(model: $0) == nil }.prefix(2), id: \.self) { have in
                            chip("Use \(LLMCatalog.displayName(model: have))", symbol: "desktopcomputer") {
                                ws.model = have
                                OllamaModels.preload(have)
                            }
                        }
                    }
                    way("ChatGPT", logo: "llm-openai", id: "chatgpt")
                    way("Claude", logo: "llm-claude", id: "claude-code")
                    way("OpenRouter", logo: "llm-openrouter", id: "openrouter")
                    // Everything for a free model here in one go: the newest Ollama, then a model that fits this Mac.
                    if !local { chip("On this Mac", symbol: "desktopcomputer") { Task { await ws.setUpLocal() } } }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Brand.glassFill))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Brand.glassRim))
    }

    private func title(_ text: String, _ line: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(text).font(.ui(13, .semibold))
            Text(line).font(.ui(11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// A subscription or a key: chosen, then signed in where Settings › AI model shows how.
    private func way(_ title: String, logo: String, id: String) -> some View {
        Button { ws.providerID = id; ws.openSettings(.signIns) } label: {
            HStack(spacing: 6) { LogoTile(logo: logo, size: 20); Text(title).font(.ui(12, .semibold)) }
                .padding(.leading, 5).padding(.trailing, 10).frame(height: 30)
                .background(Capsule().fill(Brand.glassFill)).overlay(Capsule().strokeBorder(Brand.glassRim))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain).pointerStyle(.link)
    }

    private func chip(_ title: String, symbol: String, accent: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).font(.ui(12, .semibold))
                .foregroundStyle(accent ? Brand.onAccent : Color.primary)
                .padding(.horizontal, 10).frame(height: 30)
                .background(Capsule().fill(accent ? Brand.accent : Brand.glassFill)).overlay(Capsule().strokeBorder(accent ? .clear : Brand.glassRim))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain).pointerStyle(.link)
    }
}

/// What a rounded rectangle leaves bare of its frame at the top: the two corners past its curves.
private nonisolated struct TopCorners: Shape {
    let radius: CGFloat
    func path(in r: CGRect) -> Path {
        Path(CGRect(x: r.minX, y: r.minY, width: r.width, height: radius))
            .subtracting(Path(roundedRect: r, cornerRadius: radius, style: .continuous))
    }
}

/// The chat's input: the model and the networks above it, the field with the microphone. Its own view: a keystroke or
/// the voice's wave redraws the field and its buttons, not the conversation above it.
private struct ChatComposer: View {
    @Environment(Workspace.self) private var ws
    @State private var templatesOpen = false
    /// The highlighted row of the «/», «@» or «$» list.
    @State private var pick = 0
    /// The row ↑↓ moved to: only the keys scroll the list to it. A row the pointer is over is highlighted, never scrolled
    /// to: as the list moved under a resting pointer, the row under it took the highlight and the list ran to the bottom.
    @State private var keyedRow: Int?
    /// Where the pointer was when ↑↓ last moved: a row it rests on doesn't take the highlight back until it moves.
    @State private var pointerAtKey: CGPoint?
    /// The field's text when Esc closed the list: it stays closed until the text changes.
    @State private var dismissed: String?
    /// The sent message ↑ brought back into the field (SentHistory), while the field still holds it.
    @State private var recalled: Int?

    /// Where the caret is in the field (UTF-16 offset in the draft): «/», «@» and «$» lists work on the word it's in,
    /// anywhere in the text.
    @State private var caretAt: Int?
    /// A pick from a list puts the caret right after what went in.
    @State private var caretRequest: Int?
    private var caret: Int? { caretAt.map { min($0, ws.draft.utf16.count) } }
    private func walk(up: Bool) -> Bool {
        let history = SentHistory.list(ws.messages.filter(\.fromUser).map(\.text))
        guard let next = SentHistory.step(history, at: recalled, draft: ws.draft, up: up) else { return false }
        (recalled, ws.draft) = next
        return true
    }

    /// Return, ↑↓, Tab and Esc from the field.
    private func key(_ key: ComposerField.Key) -> Bool {
        switch key {
        case .submit:
            if let k = ws.cardKey, let options = liveCards, options.indices.contains(k) {
                Task { await ws.pick(options[k]) }
                return true
            }
            send()
            return true
        // ↑↓ walk the «/», «@» or «$» list; then the cards under the last reply, from an empty field: they sit above it,
        // so ↑ goes into them from the bottom and ↓ past the last one comes back to the field. Otherwise what was sent,
        // as a terminal's history: ↑ in an empty field or on a message brought back goes one further back, ↓ forward
        // and out to an empty field (SentHistory).
        case .up:
            if !suggestions.isEmpty { keyed(max(0, pick - 1)); return true }
            if nudge(up: true) { return true }
            if let options = liveCards { ws.cardKey = max(0, (ws.cardKey ?? options.count) - 1); return true }
            return walk(up: true)
        case .down:
            if !suggestions.isEmpty { keyed(min(suggestions.count - 1, pick + 1)); return true }
            if nudge(up: false) { return true }
            if let options = liveCards, let k = ws.cardKey { ws.cardKey = k + 1 < options.count ? k + 1 : nil; return true }
            return walk(up: false)
        case .tab:
            guard let row = picked else { return false }
            choose(row)
            return true
        case .escape:
            // Esc stops the model, as the Stop button does.
            if ws.modelRunning, suggestions.isEmpty { ws.stopModel(); return true }
            if ws.cardKey != nil, suggestions.isEmpty { ws.cardKey = nil; return true }
            guard !suggestions.isEmpty else { return false }
            dismissed = ws.draft
            return true
        }
    }

    private func keyed(_ row: Int) {
        pick = row
        keyedRow = row
        pointerAtKey = NSEvent.mouseLocation
    }

    /// The move waiting for Confirm, said in the field's own head; nil when nothing waits.
    private var waiting: String? {
        guard let text = ws.pendingText ?? ws.pendingAllocation.map({ ws.readable($0.summary) }) else { return nil }
        // «All» with its number, as the card on the canvas says it («Withdraw all 0.034429 SPCX from Kamino»): the wallet
        // alone can't tell what a protocol holds or what's owed.
        let drawn: String? = if case .wallet(let c)? = ws.pendingAction, text.contains("all "), let t = ws.route(c)?.title,
                                t.contains("all "), t.contains(where: \.isNumber) { t } else { nil }
        let shown = drawn ?? ws.withAmounts(text)
        return shown.prefix(1).uppercased() + shown.dropFirst()
    }

    /// The cards under the last reply while the keys may walk them: the field empty and nothing under way.
    private var liveCards: [ChatRouter.Option]? {
        guard ws.draft.isEmpty, !ws.busy, let steps = ws.liveSteps, ws.cardFold[steps.message] != true, !steps.options.isEmpty else { return nil }
        let options = steps.options
        return options
    }

    /// The draft's amount of a token the wallet holds, for the slider over the field and ↑↓ on the number.
    private var draftAmount: (amount: DraftAmount, held: Decimal, place: String)? {
        guard !ws.busy, waiting == nil else { return nil }
        let place = DraftAmount.place(ws.draft)
        for a in DraftAmount.all(ws.draft) { if let h = ws.draftHeld(a.ticker, place: place) { return (a, h.amount, h.place) } }
        return nil
    }

    /// ↑↓ with the caret on the draft's amount: a step up or down, between none and all that's held.
    private func nudge(up: Bool) -> Bool {
        guard let a = draftAmount, let caret, caret >= a.amount.range.location, caret <= NSMaxRange(a.amount.range) else { return false }
        let scale = DraftAmount.scale(a.held), step = pow(Decimal(10), -scale)
        let value = min(a.held, max(0, (a.amount.value + (up ? step : -step)).rounded(scale, up ? .down : .up)))
        // All that's held keeps every place: rounded, «max» left dust behind.
        let places = value == a.held ? 18 : scale
        ws.draft = a.amount.replacing(in: ws.draft, with: value, scale: places)
        caretRequest = a.amount.range.location + DraftAmount.written(value, scale: places).utf16.count
        return true
    }

    private var suggestions: [ComposerSuggestion] { ws.draft == dismissed ? [] : ComposerSuggestion.for(ws.draft, caret: caret, ws: ws) }
    private var picked: ComposerSuggestion? { let rows = suggestions; return rows.indices.contains(pick) ? rows[pick] : nil }

    var body: some View {
        let voice = ws.voice
        VStack(alignment: .leading, spacing: 8) {
            if voice.listening {
                HStack(spacing: 8) {
                    Circle().fill(Brand.accent).frame(width: 8, height: 8)
                        .background(Circle().fill(Brand.accent.opacity(0.25)).frame(width: 16, height: 16))
                    Text("Listening").font(.ui(12, .semibold))
                    Text("· \(voice.language) · \(voice.onDevice ? "recognized on this Mac" : "recognized by Apple")").font(.ui(10)).foregroundStyle(.secondary)
                }
                .frame(height: 30).padding(.horizontal, 6)
                .help("It listens in the keyboard's language: switch the layout before the microphone to speak another one.")
            } else {
                HStack(spacing: 6) {
                    ChatModelMenu()
                    NetworksChip()
                    Spacer(minLength: 0)
                    // What the chat fills of the model's window, or what a key paid for its answers; after the first answer.
                    ContextChip()
                }
            }
            if case .failed(let why) = voice.state {
                Label(why, systemImage: "mic.slash").font(.ui(10)).foregroundStyle(.orange).lineLimit(3)
            }
            if !ws.attached.isEmpty, !voice.listening { Flow(spacing: 6) { ForEach(ws.attached, id: \.title) { StepContextChip(step: $0) } } }
            if !voice.listening, case let rows = suggestions, !rows.isEmpty { suggestionList(rows) }
            if !voice.listening, let amount = ws.topUpDraft { TopUpBalances(amount: amount) }
            else if !voice.listening, let a = draftAmount { AmountSlider(amount: a.amount, held: a.held, place: a.place) }
            if voice.listening { listening(voice) } else if ws.hasModel { field } else { ConnectModelBar() }
        }
        .padding(12)
        .onChange(of: ws.draft) {
            pick = 0
            keyedRow = nil
            if ws.cardKey != nil { ws.cardKey = nil }
        }
        // A model on this Mac: whether its server answers and has it, before a field is offered.
        .task(id: ws.providerID) { if ws.provider.info.kind == .local { await ws.refreshLocalModels() } }
        // A contract or mint typed after «@» or «$»: asked once, for the list above the field.
        .task(id: ComposerSuggestion.mentionedAddress(ws.draft, caret: caret)) {
            if let address = ComposerSuggestion.mentionedAddress(ws.draft, caret: caret) { await ws.lookUpContract(address) }
        }
        // A «$0x…» chip anywhere in the text (pasted whole): its symbol and picture.
        .task(id: TokenMentions.addresses(ws.draft)) {
            for address in TokenMentions.addresses(ws.draft) { await ws.lookUpContract(address) }
        }
        // Whatever was heard goes into the field when listening ends (Done, or the recognizer stopping by itself);
        // the person reads it and sends it.
        .onChange(of: voice.listening) { was, now in
            if was, !now, !voice.transcript.isEmpty {
                ws.draft = [ws.draft, voice.transcript].filter { !$0.isEmpty }.joined(separator: " ")
            }
        }
    }

    private func listening(_ voice: VoiceInput) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            // What stopped changing in the ink, the recognizer's current guess in grey.
            let heard = voice.transcript, settled = heard.index(heard.startIndex, offsetBy: min(voice.settled, heard.count))
            Group {
                if heard.isEmpty { Text("Say what to do…").foregroundStyle(.secondary) }
                else { Text("\(Text(heard[..<settled]))\(Text(heard[settled...] + "…").foregroundStyle(.secondary))") }
            }
            .font(.ui(14)).lineLimit(5).frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                VoiceBars(voice: voice)
                TimelineView(.periodic(from: voice.startedAt, by: 1)) { context in
                    let s = max(0, Int(context.date.timeIntervalSince(voice.startedAt)))
                    Text(String(format: "%d:%02d", s / 60, s % 60)).font(.ui(12, .semibold)).monospacedDigit().foregroundStyle(.secondary)
                }
                Button { voice.cancel() } label: { circleIcon("xmark", fill: Color.primary.opacity(0.08), ink: .primary) }
                    .buttonStyle(.plain).keyboardShortcut(.cancelAction).help("Cancel · Esc")
                Button { Task { await voice.finish() } } label: { circleIcon("checkmark", fill: Brand.accent, ink: Brand.onAccent) }
                    .buttonStyle(.plain).keyboardShortcut(.return, modifiers: []).help("Done: put the words in the field · Return")
            }
        }
        .padding(.top, 10).padding(.bottom, 5).padding(.leading, 14).padding(.trailing, 5)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Brand.glassFill))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Brand.accent, lineWidth: 1.5))
    }

    private func circleIcon(_ name: String, fill: Color, ink: Color) -> some View {
        Image(systemName: name).font(.system(size: 13, weight: .bold)).foregroundStyle(ink)
            .frame(width: 34, height: 34).background(Circle().fill(fill)).contentShape(Circle())
    }

    private var field: some View {
        let waiting = waiting
        // N5: after Confirm, a move through NEAR Intents shows its way where the receipt was.
        let journey = waiting == nil ? ws.journey : nil
        // The head's color: orange for a move waiting, violet for a private one (P3), NEAR's green for its journey (N5).
        let tint: Color? = waiting != nil ? (ws.pendingIsPrivate ? Brand.privacy : Brand.accent) : journey != nil ? Brand.near : nil
        return VStack(spacing: 0) {
            if let waiting { waitingBar(waiting, tint: tint ?? Brand.accent) }
            else if let journey { JourneyBar(journey: journey) }
            // A signature waiting for the passcode takes the field's place (Passcode.swift).
            if let ask = CodePrompt.shared.pending { CodeEntryRow(ask: ask) } else { entry(waiting: waiting != nil, corner: waiting != nil ? tint?.opacity(0.10) : tint?.opacity(0.06)) }
        }
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Brand.glassFill))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        // A glass pill on the glass chat, its rim orange while a move waits for Confirm.
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(tint ?? Brand.glassRim, lineWidth: tint == nil ? 1 : 1.5))
    }

    /// Variant E: while a move waits, the field carries it — what it is, Cancel and Confirm in one place, the orange bar
    /// above the field gone. The steps stay on the canvas; the field below still asks about it or changes it.
    private func waitingBar(_ title: String, tint: Color) -> some View {
        // Once a second while a priced swap's Confirm counts down its 15 s after the quote, then Refresh asks again
        // (quoteState). Otherwise nothing here changes with the time, and each tick redraws the window.
        Group {
            // The receipt is read once per change, not on every tick of the countdown.
            let receipt = ws.executing ? nil : Receipt(ws)
            let choice = ws.executing ? nil : ws.privacyChoice
            if case .fresh = ws.quoteState(at: Date()) {
                TimelineView(.periodic(from: .now, by: 1)) { context in waitingRow(title, state: ws.quoteState(at: context.date), receipt: receipt, choice: choice) }
            } else {
                waitingRow(title, state: ws.quoteState(at: Date()), receipt: receipt, choice: choice)
            }
        }
        .padding(.vertical, 10).padding(.leading, 14).padding(.trailing, 9)
        .background(tint.opacity(0.10))
    }

    private func waitingRow(_ title: String, state: Workspace.QuoteState, receipt: Receipt?, choice: PrivacyChoice?) -> some View {
        let sign = ws.pendingText == nil
        // A swap: what it gets and at what rate, as quoted now; else where its steps are.
        let line: String = {
            if ws.executing { return "Signing…" }
            guard case .wallet(let c)? = ws.pendingAction, state != .none else { return "Its steps are on the canvas · signs after \(Presence.signName)" }
            switch state {
            case .quoting: return "Getting the price…"
            case .stale: return (ws.swapLine(c).map { $0 + " · " } ?? "") + "the price is over 15 s old"
            case .fresh(let left): return (ws.swapLine(c) ?? "Quoted") + " · \(left) s"
            case .none: return ""
            }
        }()
        let what = HStack(alignment: .top, spacing: 9) {
            Circle().fill(Brand.accent).frame(width: 8, height: 8).padding(.top, 5)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.ui(13, .semibold)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                Text(line).font(.ui(11)).foregroundStyle(.secondary).monospacedDigit().lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
        }
        let buttons = HStack(spacing: 6) {
            Button { Task { await ws.send("cancel") } } label: {
                Text("Cancel").font(.ui(12.5, .medium)).padding(.horizontal, 13).frame(height: 32)
                    .overlay(Capsule().strokeBorder(Brand.cardBorder)).contentShape(Capsule())
            }
            .buttonStyle(.plain).pointerStyle(.link)
            switch state {
            case .stale:
                Button { ws.requoteSwap() } label: {
                    Label("Refresh", systemImage: "arrow.clockwise").font(.ui(12.5, .bold)).foregroundStyle(Brand.onAccent)
                        .padding(.horizontal, 14).frame(height: 32).background(Capsule().fill(Brand.accent)).contentShape(Capsule())
                }
                .buttonStyle(.plain).pointerStyle(.link).help("Ask for the price again; Confirm comes back for 15 s")
            case .quoting:
                Label("Quoting…", systemImage: "hourglass").font(.ui(12.5, .bold)).foregroundStyle(.secondary)
                    .padding(.horizontal, 14).frame(height: 32).background(Capsule().fill(Color.primary.opacity(0.08)))
            default:
                Button { Task { await ws.pressConfirm() } } label: {
                    Label(sign ? "Sign" : "Confirm", systemImage: Presence.signIcon).font(.ui(12.5, .bold)).foregroundStyle(Brand.onAccent)
                        .padding(.horizontal, 14).frame(height: 32).background(Capsule().fill(Brand.accent)).contentShape(Capsule())
                }
                .buttonStyle(.plain).pointerStyle(.link).help(title)
            }
        }
        .disabled(ws.busy || ws.executing)
        return Group {
            if !ws.executing, let receipt {
                receiptRow(receipt, state: state, choice: choice, buttons: buttons)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { what; Spacer(minLength: 6); buttons }
                    VStack(alignment: .leading, spacing: 8) { what; HStack { Spacer(); buttons } }
                }
            }
        }
    }

    /// Variant A «Receipt» (owner, 2026-11-05), for every move: what it is, how much goes where, then what you pay and
    /// from where, what the blockchain keeps and what arrives — and what runs after it.
    private func receiptRow(_ r: Receipt, state: Workspace.QuoteState, choice: PrivacyChoice?, buttons: some View) -> some View {
        func cell(_ c: (label: String, value: String, note: String)) -> some View {
            VStack(alignment: .leading, spacing: 2) {
                Text(c.label).font(.ui(9.5, .semibold)).kerning(0.6).foregroundStyle(.secondary).lineLimit(1)
                Text(c.value).font(.ui(13, .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
                if !c.note.isEmpty {
                    Text(c.note).font(.ui(10.5)).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.05)))
        }
        // As short as it reads: the chat above keeps the room for the reply and its cards.
        return VStack(alignment: .leading, spacing: 8) {
            // P3: the switch says which way it goes, so no header over it.
            if choice == nil {
                Label(r.header, systemImage: r.icon).font(.ui(10.5, .semibold)).kerning(0.6).foregroundStyle(Brand.accentInk).lineLimit(1)
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let to = r.to {
                    Text(r.amount).font(.ui(21, .bold)).monospacedDigit()
                    Text("→").font(.ui(16)).foregroundStyle(.secondary)
                    Text(to).font(.ui(16, .semibold)).lineLimit(1)
                } else {
                    Text(r.amount).font(.ui(16, .bold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                if let chip = r.chip {
                    Text(chip).font(.ui(11)).foregroundStyle(.secondary).lineLimit(1)
                        .padding(.horizontal, 8).padding(.vertical, 2).overlay(Capsule().strokeBorder(Brand.cardBorder))
                }
            }
            if let choice {
                PrivacyChoiceRows(choice: choice)
            } else {
                if let line = r.line {
                    Text(line).font(.ui(11)).foregroundStyle(.secondary).monospacedDigit().lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                if !r.cells.isEmpty {
                    HStack(alignment: .top, spacing: 6) { ForEach(r.cells.indices, id: \.self) { cell(r.cells[$0]) } }
                }
            }
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(r.then, id: \.self) { step in
                        // A long step takes a second line: cut, it read «0.1 USDC → pathU…».
                        Label(step, systemImage: "arrow.turn.down.right").font(.ui(11.5)).foregroundStyle(.secondary).lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if choice != nil, r.then.isEmpty, state == .none { Text("Either way it waits for Confirm").font(.ui(11)).foregroundStyle(.secondary).lineLimit(1) }
                    QuoteClock(state: state)
                }
                Spacer(minLength: 6)
                buttons
            }
        }
    }

    /// `corner`: the head's fill above the field, which its top corners take.
    private func entry(waiting: Bool, corner: Color?) -> some View {
        HStack(alignment: .bottom, spacing: 8) {
            Button { templatesOpen.toggle() } label: {
                Image(systemName: "square.grid.2x2").font(.system(size: 14, weight: .semibold))
                    .frame(width: 34, height: 34)
                    .background(Circle().fill(Brand.glassFill))
                    .overlay(Circle().strokeBorder(Brand.glassRim))
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .foregroundStyle(.secondary)
            .help("Plan templates")
            .popover(isPresented: $templatesOpen, arrowEdge: .top) {
                TemplatesPanel { phrase in ws.suggest(phrase); templatesOpen = false }
            }
            // «$SOL» shows as the token's chip (ComposerField); Shift-Return breaks the line, Return sends.
            ZStack(alignment: .topLeading) {
                if ws.draft.isEmpty {
                    Text(waiting ? "Ask about it, change it («make it 0.02»), or something else"
                         : ws.attached.isEmpty ? "What should we do? / blocks, @ names, $ tokens"
                         : ws.attached.count == 1 ? "Ask about it, or say what to do with it…" : "Ask about these \(ws.attached.count), or say what to do with them…")
                        .font(.ui(14)).foregroundStyle(.tertiary).lineLimit(1)
                        .padding(.vertical, ComposerField.inset.height).padding(.leading, 5)
                        .allowsHitTesting(false)
                }
                ComposerField(text: Bindable(ws).draft, caret: $caretAt, moveCaret: $caretRequest, select: Bindable(ws).draftSelection, onKey: key,
                              known: TokenMentions.addresses(ws.draft).filter { ws.contractLookups[$0] != nil }.count,
                              face: ws.tokenFace)
            }
            Button { Task { await ws.voice.start() } } label: {
                Image(systemName: "mic").font(.system(size: 14, weight: .semibold))
                    .frame(width: 34, height: 34).contentShape(Circle())
            }
            .buttonStyle(.hoverIcon)
            .help("Speak instead of typing")
            if ws.modelRunning || ws.executing {
                // Stop while the model answers; a signed move can't be called back, so then it waits, saying why.
                Button { ws.stopModel() } label: {
                    Image(systemName: "stop.fill").font(.system(size: 11, weight: .bold))
                        .foregroundStyle(ws.executing ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Brand.onAccent))
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(ws.executing ? Color.primary.opacity(0.08) : Brand.accent))
                }
                .buttonStyle(.plain)
                .pointerStyle(ws.executing ? nil : .link)
                .disabled(ws.executing)
                .help(ws.executing ? "A signed move is going through: it can't be called back. The chat says when it lands."
                                   : "Stop — the model stops, nothing runs (Esc)")
                .accessibilityLabel("Stop")
            } else {
                Button(action: send) {
                    Image(systemName: "arrow.up").font(.system(size: 13, weight: .bold))
                        .foregroundStyle(ws.draft.isEmpty ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Brand.onAccent))
                        .frame(width: 34, height: 34)
                        .background(Circle().fill(ws.draft.isEmpty ? Color.primary.opacity(0.08) : Brand.accent))
                }
                .buttonStyle(.plain)
                .pointerStyle(ws.draft.isEmpty || ws.busy ? nil : .link)
                .disabled(ws.draft.isEmpty || ws.busy)
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(.vertical, 5).padding(.leading, 5).padding(.trailing, 5)
        // A glass pill on the glass chat: white in light mode, faint in dark.
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Brand.glassFill))
        // Under a waiting move, the corners past its rounded top take the move's tint: the frame's own colour showed
        // there as a third one, left and right of the field.
        .background { if let corner { TopCorners(radius: 22).fill(corner) } }
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Brand.glassRim))
    }

    private func send() {
        // Return with the list open puts the highlighted row in; the next Return sends.
        if let row = picked { choose(row); return }
        // The model and the parsers read «SOL»: the «$» only made the chip. The chat shows it as typed, chips and all.
        let typed = ws.draft.trimmingCharacters(in: .whitespacesAndNewlines), text = TokenMentions.plain(typed)
        guard !text.isEmpty, !ws.busy else { return }
        ws.draft = ""
        Task { await ws.send(text, shown: typed == text ? nil : typed) }
    }

    private func choose(_ row: ComposerSuggestion) {
        ws.draft = row.draft
        // The caret right after what went in, so the rest of the text stays where it was.
        caretRequest = min(row.caret, row.draft.utf16.count)
        // A block's example is finished and sent by the person: the list stays closed on it.
        dismissed = row.draft
    }

    private func suggestionList(_ rows: [ComposerSuggestion]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            // Every row: past eight it scrolls, and the one ↑↓ picked stays in view.
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                            Button { choose(row) } label: {
                                HStack(spacing: 8) {
                                    rowIcon(row, lit: i == pick).frame(width: 18, height: 18)
                                    Text(row.title).font(.ui(12.5, .semibold)).lineLimit(1).layoutPriority(1)
                                    Text(row.detail).font(.ui(11.5)).foregroundStyle(.secondary).lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 9).frame(height: 30)
                                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(i == pick ? Brand.accent.opacity(0.14) : .clear))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).pointerStyle(.link)
                            .onHover { if $0, NSEvent.mouseLocation != pointerAtKey { pick = i } }
                            .id(i)
                        }
                    }
                }
                .frame(height: CGFloat(min(rows.count, 8)) * 32 - 2)
                .onChange(of: keyedRow) { if let keyedRow { proxy.scrollTo(keyedRow) } }
            }
            Text(rows.count > 8 ? "\(rows.count) · scroll or ↑↓ · Return puts it in · Esc closes" : "↑↓ choose · Return puts it in · Esc closes")
                .font(.ui(10)).foregroundStyle(.tertiary).padding(.horizontal, 9).padding(.top, 2)
        }
        .padding(5)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Brand.glassFill))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Brand.glassRim))
        .transition(.opacity)
    }

    @ViewBuilder private func rowIcon(_ row: ComposerSuggestion, lit: Bool) -> some View {
        if let url = row.image {
            AsyncImage(url: url) { $0.resizable().scaledToFill() } placeholder: { Circle().fill(Color.primary.opacity(0.08)) }
                .frame(width: 16, height: 16).clipShape(Circle())
        } else if let logo = row.logo {
            TokenLogo(name: logo, size: 16)
        } else {
            Image(systemName: row.icon).font(.system(size: 12, weight: .semibold)).foregroundStyle(lit ? Brand.accentInk : Color.secondary)
        }
    }
}

/// Under the balance: five ways onto the canvas, each with its own icon. Top up, in the accent colour, spans the first
/// row; the others light up while their board is on the canvas. The collapsed rail has the same buttons in a column.
struct RailActions: View {
    @Environment(Workspace.self) private var ws
    @AppStorage("canvasMode") private var mode = "plan"
    var compact = false

    var body: some View {
        if compact {
            VStack(spacing: 6) { topUp; portfolio; history; favorites; schedule }
        } else {
            Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                GridRow { topUp.gridCellColumns(2) }
                GridRow { portfolio; history }
                GridRow { favorites; schedule }
            }
        }
    }

    private var topUp: some View {
        tile("Top up", "arrow.down.circle.fill", on: ws.showReceive, accent: true, help: "Your addresses: where to send money into ihatecrypto") {
            ws.showReceive.toggle()
        }
    }

    private var portfolio: some View {
        tile("Portfolio", "chart.pie.fill", on: false, help: "The portfolio on the canvas") {
            NotificationCenter.default.post(name: .canvasFit, object: "portfolio")
        }
    }

    private var history: some View {
        tile("History", "clock.arrow.circlepath", on: ws.showHistory, help: "What ihatecrypto did lately") { ws.showHistory.toggle() }
    }

    private var favorites: some View {
        tile("Favorites", "star.fill", on: ws.showFavorites, help: "Favorite tokens, saved addresses, your wallets") { ws.showFavorites.toggle() }
    }

    private var schedule: some View {
        let on = ws.showSchedule
        return tile("Schedule", "calendar", on: on, help: "Beside the portfolio: what runs on its own, its budget and when it ran") { ws.showSchedule = !on }
    }

    @ViewBuilder
    private func tile(_ title: String, _ icon: String, on: Bool, accent: Bool = false, help: String, action: @escaping () -> Void) -> some View {
        let tap = {
            withAnimation(StudioView.spring) { action() }
            mode = "plan"
        }
        if compact {
            Button(title, action: tap).buttonStyle(RailRound(icon: icon, title: title, on: on, accent: accent)).help("\(title): \(help)")
        } else {
            Button(action: tap) {
                // A glass capsule; Top up is the orange one.
                HStack(spacing: 6) {
                    Image(systemName: icon).font(.system(size: 13, weight: .semibold))
                    Text(title).font(.ui(13, .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                }
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 38)
                .foregroundStyle(accent ? Brand.onAccent : on ? Brand.accentInk : Color.primary)
                .background(Capsule().fill(accent ? Brand.accent : on ? Brand.accent.opacity(0.16) : Brand.glassFill))
                .overlay(Capsule().strokeBorder(accent ? Color.white.opacity(on ? 0.8 : 0.35) : on ? Brand.accent.opacity(0.6) : Brand.glassRim, lineWidth: 1))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .modifier(HoverLift(radius: 19))
            .help(help)
        }
    }
}

/// A block that can be clicked: under the pointer an accent edge and the hand cursor (HoverLift), pressed a fill.
struct LitBlock: ButtonStyle {
    var radius: CGFloat = 14

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: radius).fill(Brand.accent.opacity(configuration.isPressed ? 0.2 : 0)))
            .contentShape(RoundedRectangle(cornerRadius: radius))
            .modifier(HoverLift(radius: radius))
    }
}

/// A button of the folded sidebar: a glass circle with its name under it, orange for Top up, dashed for a new canvas.
/// Under the pointer its edge lights up in the accent and pressed it fills more; `on` marks a board that's open.
/// Nothing moves: only the edge and the fill change (the user's rule).
struct RailRound: ButtonStyle {
    let icon: String
    var title: String?
    var on = false
    var accent = false
    var dashed = false
    /// No circle until the pointer is over it (the expand button).
    var plain = false

    func makeBody(configuration: Configuration) -> some View { Face(style: self, pressed: configuration.isPressed) }

    private struct Face: View {
        let style: RailRound
        let pressed: Bool
        @State private var hover = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            let s = style, lit = hover && enabled
            VStack(spacing: 3) {
                Image(systemName: s.icon).font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(s.accent ? Brand.onAccent : s.on || lit ? Brand.accentInk : Color.primary.opacity(0.8))
                    .frame(width: 42, height: 42)
                    .background {
                        if s.accent { Circle().fill(Brand.accent.opacity(pressed ? 0.75 : 1)) }
                        else if pressed || s.on { Circle().fill(Brand.accent.opacity(pressed ? 0.26 : 0.16)) }
                        else if !s.plain || lit { Circle().fill(lit ? Brand.glassSelected : Brand.glassFill) }
                    }
                    .overlay {
                        if s.accent {
                            Circle().strokeBorder(Color.white.opacity(lit || s.on ? 0.9 : 0.35), lineWidth: lit || s.on ? 2 : 1)
                        } else if s.dashed {
                            Circle().strokeBorder(lit ? Brand.accent : Color.secondary.opacity(0.55), style: StrokeStyle(lineWidth: 1.2, dash: [3, 3]))
                        } else if lit || s.on {
                            Circle().strokeBorder(Brand.accent.opacity(lit ? 0.9 : 0.6), lineWidth: 1.5)
                        } else if !s.plain {
                            Circle().strokeBorder(Brand.glassRim, lineWidth: 1)
                        }
                    }
                if let title = s.title {
                    Text(title).font(.ui(10, .medium)).lineLimit(1)
                        .foregroundStyle(s.on || lit ? AnyShapeStyle(Brand.accentInk) : AnyShapeStyle(.secondary))
                }
            }
            .frame(minWidth: 60)
            .contentShape(Rectangle())
            .opacity(enabled ? 1 : 0.5)
            // Hover changes at once (a fade redraws the whole window every frame); a press fades for a tenth of a second.
            .animation(.snappy(duration: 0.1), value: pressed)
            .onHover { hover = $0 }
            .pointerStyle(enabled ? .link : nil)
        }
    }
}

/// How long the price on a card still holds: a ring that empties over `Workspace.quoteLife`, then «price over 15 s old».
private struct QuoteClock: View {
    let state: Workspace.QuoteState

    var body: some View {
        switch state {
        case .fresh(let left):
            HStack(spacing: 5) {
                Circle().stroke(Color.primary.opacity(0.14), lineWidth: 2.2)
                    .overlay(Circle().trim(from: 0, to: min(1, Double(left) / Workspace.quoteLife)).stroke(Brand.accent, style: StrokeStyle(lineWidth: 2.2, lineCap: .round)).rotationEffect(.degrees(-90)))
                    .frame(width: 13, height: 13)
                Text("price held \(left) s").monospacedDigit()
            }
            .font(.ui(10.5)).foregroundStyle(.secondary)
        case .stale: Text("price over 15 s old").font(.ui(10.5)).foregroundStyle(.secondary)
        case .quoting: Text("getting the price…").font(.ui(10.5)).foregroundStyle(.secondary)
        case .none: EmptyView()
        }
    }
}

/// A move waiting for Confirm, as a receipt (variant A, owner 2026-11-05). A send through NEAR Intents reads its quote;
/// any other move reads the route its canvas draws: what you pay and from where, what the blockchain keeps (none of it
/// ours, but for Hyperliquid's builder fee), what arrives where, and the task's steps that run after it.
struct Receipt {
    var header: String
    var icon: String
    var amount: String
    var to: String?
    var chip: String?
    var cells: [(label: String, value: String, note: String)] = []
    var then: [String] = []
    /// The quote's own line where the receipt can't count the fee itself: a swap's rate and its fee warning.
    var line: String?

    /// The move waiting for Confirm: a wallet command, or a plain transfer to a saved address.
    @MainActor init?(_ ws: Workspace) {
        switch ws.pendingAction {
        case .wallet(let c)?: self.init(ws, c)
        case .transfer(let entry, let amount)?: self.init(ws, route: ws.transferRoute(entry, amount), command: nil)
        default: return nil
        }
    }

    @MainActor init?(_ ws: Workspace, _ c: WalletCommand) {
        if let r = ws.acrossReceipt, r.command == c, let sent = Self.across(c) {
            self.init(across: r, sent: sent, then: Self.after(ws))
        } else {
            self.init(ws, route: ws.route(c) ?? ws.fallbackRoute(c), command: c)
        }
    }

    /// A send through NEAR Intents, from its quote: what it pays from where, what 1Click and the network keep, when it lands.
    init(across r: (command: WalletCommand, symbol: String, network: String, pays: Decimal, from: String, worth: Decimal?, seconds: Int?),
         sent: (name: String, amount: Decimal, privately: Bool), then: [String]) {
        let fee = r.worth.map { r.pays - $0 }.flatMap { $0 > 0 ? $0 : nil }
        header = sent.privately ? "PRIVATE SEND · NEAR INTENTS" : "SEND · NEAR INTENTS"
        icon = sent.privately ? "lock.fill" : "arrow.left.arrow.right"
        amount = "\(Fmt.num(sent.amount)) \(r.symbol)"
        to = sent.name
        chip = "on \(WalletCommand.placeName(r.network))"
        cells = [("YOU PAY", "≈ \(Fmt.num(r.pays)) USDC", "from \(r.from)"),
                 ("BLOCKCHAIN FEES", fee.map { "≈ \(Fmt.usd($0)) · \(Fmt.num($0 / r.pays * 100, maxFraction: 0))%" } ?? "—", "NEAR Intents + gas, none to us"),
                 ("ARRIVES", r.seconds.map { $0 >= 120 ? "in ≈ \($0 / 60) min" : "in ≈ \($0) s" } ?? "in a few minutes", r.worth.map { "worth \(Fmt.usd($0))" } ?? "")]
        self.then = then
    }

    /// The task's steps after this one, as their cards name them: «2 of 3 · REPAY · 0.15 USDC», the step's number and
    /// what it does on its first card's line, without the place (the card on the canvas has it: with it the line ran
    /// to a second one for its last word). A step's other cards follow unnumbered, whole («TO · HYPERLIQUID · …»).
    @MainActor static func after(_ ws: Workspace) -> [String] {
        var said = Set<String>()
        return ws.chainSteps().map { card in
            let title = ws.readable(card.title)
            guard let step = card.chainStep, said.insert(step).inserted else { return "\(card.label) · \(title)" }
            return "\(step) · \(card.label.components(separatedBy: " · ").first ?? card.label) · \(title)"
        }
    }

    /// The networks a wallet pays from: a step «FROM · BASE» is you paying, «FROM · KAMINO LEND» is money coming back.
    static let networks: Set<String> = ["SOLANA", "BASE", "ARBITRUM", "ETHEREUM", "HYPERLIQUID", "POLYGON", "OPTIMISM", "BNB CHAIN", "BNB",
                                        "HYPEREVM", "ROBINHOOD", "ROBINHOOD CHAIN", "TEMPO", "NEAR"]

    /// Our fee rides on Hyperliquid orders (HLBuilder): a spot buy or sale, a swap on its book; and on a limit order
    /// through 1Click (OneClick.orderFee), the same 0.05%.
    static func ours(_ c: WalletCommand?) -> Bool {
        switch c {
        case .hlSpotBuy?, .hlSpotSell?, .limitOrder?: true
        case .swapOn(let place, _, _, _)?: place == "hyperliquid"
        default: false
        }
    }

    /// Any move from the route its canvas draws.
    @MainActor init?(_ ws: Workspace, route: MoveRoute, command c: WalletCommand?) {
        then = Self.after(ws)
        guard let first = route.steps.first else { return nil }
        let last = route.steps.count > 1 ? route.steps.last : nil
        let payer = first.label.components(separatedBy: " · ").dropFirst().first ?? ""
        let fromNetwork = first.label.hasPrefix("FROM") && Self.networks.contains(payer)
        // The step that names the move («BRIDGE · NEAR INTENTS», «BUY · ON JUPITER»): not the ends, not an approve or the gas
        // bought on the way; a label that is only a phrase takes its title too.
        let named = route.steps.first { b in !["FROM", "TO", "APPROVE", "GAS"].contains { b.label.hasPrefix($0) } }
        header = named.map { $0.label.contains(" · ") ? $0.label : "\($0.label) \(ws.readable($0.title).uppercased())" }
            ?? (last == nil || !fromNetwork ? first.label : "SEND")
        icon = Self.icon(header)
        amount = ws.readable(route.title)
        func moved(_ b: ActivityBubble) -> String? {
            b.money?.first.map { "\(WalletCommand.placeName($0.place)) \(Fmt.num($0.was, maxFraction: 4)) → \(Fmt.num($0.after, maxFraction: 4))" }
        }
        func note(_ b: ActivityBubble) -> String { moved(b) ?? b.lines.first.map(ws.readable) ?? "" }
        guard let last else {
            cells = [(first.label, ws.readable(first.title), note(first))]
            return
        }
        // What leaves: the payer's own balance change, not the card's title (a Base Aave card titles Solana's whole USDC).
        let out = first.money?.first.flatMap { $0.was > $0.after ? ($0.was - $0.after, $0.symbol) : nil }
        // Dollars in and dollars out of the same move's two ends: their gap is what the bridge and the network keep.
        let stables: Set<String> = ["USDC", "USDT", "USDT0", "USDG", "USDC.E"]
        let paid = out.flatMap { stables.contains($0.1.uppercased()) ? $0.0 : nil }
        let got = last.label.hasPrefix("TO") ? last.money?.first.flatMap { stables.contains($0.symbol.uppercased()) ? $0.after - $0.was : nil } : nil
        // What lands as quoted now, when the quote is in dollars too (NEAR Intents' «arrives»): truer than the card's ≈.
        let quoted = ws.swapQuote.flatMap { c != nil && $0.command == c ? $0.ways.first?.worth : nil }.flatMap { $0 > 0 && got != nil ? $0 : nil }
        let fee = paid.flatMap { p in (quoted ?? got).flatMap { g in p > g && g > 0 ? p - g : nil } }
        // A swap's own line says its rate and warns of a fee the receipt can't count from the two ends.
        line = fee == nil ? c.flatMap { ws.swapLine($0) } : nil
        cells = [(!first.label.hasPrefix("FROM") ? first.label : fromNetwork ? "YOU PAY" : "FROM \(payer)",
                  out.map { "\(Fmt.num($0.0, maxFraction: 6)) \($0.1)" } ?? ws.readable(first.title), note(first)),
                 ("BLOCKCHAIN FEES", fee.map { f in "≈ \(Fmt.usd(f))" + (paid.map { p in " · \(Fmt.num(f / p * 100, maxFraction: 1))%" } ?? "") } ?? "network gas",
                  Self.ours(c) ? "plus our 0.05% on the order" : "none to us"),
                 (last.label.hasPrefix("TO") ? "ARRIVES" : last.label, ws.readable(last.title), note(last))]
    }

    /// A send through NEAR Intents: who gets how much, and whether privately.
    static func across(_ c: WalletCommand) -> (name: String, amount: Decimal, privately: Bool)? {
        switch c {
        case .sendPrivately(let name, _, let x, _): (name, x, true)
        case .sendToken(let name, _, let x?, _): (name, x, false)
        default: nil
        }
    }

    static func icon(_ header: String) -> String {
        let h = header.uppercased()
        if h.hasPrefix("PRIVATE") { return "lock.fill" }
        if h.hasPrefix("BRIDGE") || h.contains("INTENTS") { return "arrow.left.arrow.right" }
        if h.hasPrefix("SWAP") || h.hasPrefix("BUY") || h.hasPrefix("SELL") { return "arrow.2.squarepath" }
        if h.hasPrefix("PAY") { return "creditcard" }
        if h.hasPrefix("REPAY") || h.hasPrefix("BORROW") || h.hasPrefix("DEPOSIT") || h.hasPrefix("WITHDRAW") { return "building.columns" }
        if h.hasPrefix("OWNER") || h.hasPrefix("RULES") { return "checkmark.shield" }
        return "arrow.up.right"
    }
}
