import DeFiKamino
import EVMChain
import Foundation
import IhatecryptoCore
import JupiterSwap
import LLMCatalog
import SwiftUI
import TradeExecution
import WalletCore

// The canvases' list in the rail, notes, and the boards a canvas shows (Canvases.swift keeps their state).

// MARK: Views

/// The saved canvases, newest first; a click opens one with its chat, plan and model.
struct CanvasList: View {
    @Environment(Workspace.self) private var ws
    var close: (() -> Void)?
    /// Folded folders, one name per line; kept between launches.
    @AppStorage("foldedCanvasFolders") var foldedRaw = ""
    @State private var newFolder = false
    @State private var folderName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Canvases").font(.ui(12)).foregroundStyle(.secondary).padding(.leading, 4)
                Spacer()
                Button { folderName = ""; newFolder = true } label: {
                    Image(systemName: "folder.badge.plus").font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.hoverIcon).help("New folder — drag canvases into it")
                // The whole pill is the button and lights up under the pointer, not only its glyphs.
                Button { withAnimation(StudioView.spring) { ws.newCanvas() }; close?() } label: {
                    Label("New", systemImage: "square.and.pencil").font(.ui(10, .semibold)).padding(.horizontal, 8)
                }
                .buttonStyle(.hoverIcon).help(ws.canSwitchCanvas ? "New canvas" : ws.busy ? "ihatecrypto is still answering" : "A move is running on this canvas").disabled(!ws.canSwitchCanvas)
                .padding(.trailing, -8)   // the word lines up with the rows' right edge; only the hover wash goes past it
            }
            let items = ws.canvases.sorted { $0.updated > $1.updated }
            if items.isEmpty {
                Text("Each conversation gets its own canvas and is kept here.").font(.ui(10)).foregroundStyle(.tertiary)
            }
            // A canvas dropped anywhere but on a folder leaves its folder.
            ScrollView { rows(items) }.scrollIndicators(.never)
                .modifier(CanvasDrop { id in withAnimation(.snappy) { ws.moveCanvas(id, to: nil) } })
        }
        .alert("New folder", isPresented: $newFolder) {
            TextField("Folder name", text: $folderName)
            Button("Create") { withAnimation(.snappy) { ws.createFolder(folderName) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Drag canvases into it, or start one there from its menu.")
        }
    }
}

extension CanvasList {
    /// Pinned canvases first (in the order they were pinned), then folders (open or folded), then the canvases in no
    /// folder; newest first inside each. A pinned canvas shows only at the top, not again in its folder.
    private func rows(_ all: [CanvasSession]) -> some View {
        let folded = Set(foldedRaw.split(separator: "\n").map(String.init))
        let pinned = all.filter { $0.pinnedAt != nil }.sorted { $0.pinnedAt! < $1.pinnedAt! }
        let items = all.filter { $0.pinnedAt == nil }
        return LazyVStack(alignment: .leading, spacing: 2) {
            // The open canvas before it's kept shows at once, on top, instead of appearing only after the first answer.
            if ws.canvasID == nil { NewCanvasRow() }
            ForEach(pinned) { row($0) }
            if !pinned.isEmpty, !items.isEmpty { Divider().padding(.vertical, 4).padding(.horizontal, 8) }
            ForEach(ws.canvasFolders, id: \.self) { folder in
                let inside = items.filter { $0.folder == folder }
                VStack(alignment: .leading, spacing: 2) {
                    FolderRow(name: folder, count: inside.count, folded: folded.contains(folder)) {
                        var set = folded
                        if set.contains(folder) { set.remove(folder) } else { set.insert(folder) }
                        withAnimation(.snappy) { foldedRaw = set.sorted().joined(separator: "\n") }
                    }
                    if !folded.contains(folder) {
                        ForEach(inside) { row($0).padding(.leading, 12) }
                    }
                }
                .modifier(CanvasDrop { id in withAnimation(.snappy) { ws.moveCanvas(id, to: folder) } })
            }
            ForEach(items.filter { $0.folder == nil }) { row($0) }
        }
    }

    private func row(_ c: CanvasSession) -> some View {
        CanvasRow(canvas: c, current: c.id == ws.canvasID) {
            withAnimation(StudioView.spring) { ws.openCanvas(c) }
            close?()
        }
    }
}

/// The notes of a note canvas, shown on the canvas they were written to.
struct NoteCard: Equatable {
    var canvas: UUID
    var folder: String?
    var texts: [String]
}

/// A note from the chat as a card: on its own canvas in the folder, and where it was written (there with «Open»).
struct NoteBoard: View {
    @Environment(Workspace.self) private var ws
    let note: NoteCard

    var body: some View {
        // A card per note, newest at the bottom; «Open» on the first only.
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(note.texts.enumerated()), id: \.offset) { i, text in card(text, first: i == 0) }
        }
        .transition(.opacity)
    }

    private func card(_ text: String, first: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "note.text").font(.system(size: 15, weight: .semibold)).foregroundStyle(Brand.accentInk)
                Text(note.folder.map { "Note · \($0)" } ?? "Note").font(.ui(13, .semibold)).foregroundStyle(.secondary)
                Spacer()
                if first, note.canvas != ws.canvasID, let c = ws.canvases.first(where: { $0.id == note.canvas }) {
                    Button("Open") { withAnimation(StudioView.spring) { ws.openCanvas(c) } }
                        .buttonStyle(.bordered).controlSize(.small).disabled(!ws.canSwitchCanvas)
                        .help("The note's own canvas, in its folder")
                }
            }
            Text(text).font(.ui(16, .medium)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .frame(width: 470, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 26).fill(Brand.card).shadow(color: .black.opacity(0.08), radius: 18, y: 10))
        .overlay(RoundedRectangle(cornerRadius: 26).strokeBorder(Brand.cardBorder, lineWidth: 1.5))
    }
}

/// The open canvas before it's kept: its edge pulses while it waits for the first message and while the first answer is
/// being written; with that answer it becomes a row of its own.
private struct NewCanvasRow: View {
    @Environment(Workspace.self) private var ws

    var body: some View {
        HStack(spacing: 9) {
            RoundedRectangle(cornerRadius: 8).fill(Brand.glassFill).frame(width: 26, height: 26)
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Brand.glassRim))
                .overlay(Image(systemName: "bubble.left").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary))
            VStack(alignment: .leading, spacing: 1) {
                Text(ws.messages.first(where: \.fromUser)?.text ?? "New canvas").font(.ui(13, .semibold)).lineLimit(1)
                Text(ws.thinking ? "answering…" : ws.newCanvasFolder.map { "goes to «\($0)» · write below" } ?? "write below to keep it")
                    .font(.ui(11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Brand.glassSelected))
        .modifier(PulsingEdge(active: true))
        .help("A new canvas: it's kept here once you write something")
    }
}

/// A row's edge breathing in the accent while `active` (a canvas being written), then lit and still. Only the border
/// changes, the row stays put.
struct PulsingEdge: ViewModifier {
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        // Core Animation breathes it (BreathingBorder): a SwiftUI repeatForever here redrew the whole window 120 times a
        // second for as long as a new canvas stayed empty, the window in the background too. It also took along whatever
        // else changed in the update it started in («опять видно два канваса»).
        // Two and a half breaths (≈ 4.5 s, as long as the chat's face moves), then it holds lit. Breathing on, it kept the
        // rail's glass drawing every frame: ≈ 500 ms of WindowServer's GPU a second, for the whole of a model's answer and
        // for as long as a new canvas stayed empty (measured 2026-10-16, metal branch).
        content.overlay {
            if active {
                if reduceMotion { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Brand.accent.opacity(0.8), lineWidth: 1.5) }
                else {
                    BreathingBorder(color: Brand.accent, radius: 12, lineWidth: 1.5, low: 0.2, high: 0.8, breaths: Render.classic ? .infinity : 2.5)
                        .allowsHitTesting(false)
                }
            }
        }
    }
}

/// A folder of canvases: a click folds or unfolds it; canvases are dragged onto it.
struct FolderRow: View {
    @Environment(Workspace.self) private var ws
    let name: String
    let count: Int
    let folded: Bool
    let toggle: () -> Void
    @State private var hover = false
    @State private var renaming = false
    @State private var draft = ""
    @State private var picking = false

    var body: some View {
        HStack(spacing: 4) {
            Button(action: toggle) {
                HStack(spacing: 8) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(folded ? 0 : 90))
                    if let icon = ws.folderIcons[name] {
                        PickedIcon(icon: icon, size: 18, letter: name)
                    } else {
                        Image(systemName: folded ? "folder" : "folder.fill").font(.system(size: 12)).foregroundStyle(Brand.accentInk)
                    }
                    Text(name).font(.ui(12.5, .semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                    Text("\(count)").font(.ui(10)).foregroundStyle(.tertiary).monospacedDigit()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .help(folded ? "Show the canvases in \(name)" : "Fold \(name)")
            Menu { actions } label: {
                Image(systemName: "ellipsis").font(.system(size: 12, weight: .bold)).foregroundStyle(.secondary)
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .pointerStyle(.link)
            .opacity(hover ? 1 : 0)
            .allowsHitTesting(hover)
            .help("New canvas here, rename, change icon, delete")
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .onHover { hover = $0 }
        .contextMenu { actions }
        .popover(isPresented: $picking, arrowEdge: .trailing) {
            IconPicker(icon: Binding(get: { ws.folderIcons[name] }, set: { ws.folderIcons[name] = $0 }), name: name)
        }
        .alert("Rename folder", isPresented: $renaming) {
            TextField("Folder name", text: $draft)
            Button("Rename") { withAnimation(.snappy) { ws.renameFolder(name, to: draft) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder private var actions: some View {
        Group {
            Button { withAnimation(StudioView.spring) { ws.newCanvas(in: name) } } label: {
                Label("New canvas here", systemImage: "square.and.pencil")
            }
            .disabled(!ws.canSwitchCanvas)
            Button { draft = name; renaming = true } label: { Label("Rename", systemImage: "pencil") }
            Button { picking = true } label: { Label("Change icon…", systemImage: "face.smiling") }
            Divider()
            Button(role: .destructive) { withAnimation(.snappy) { ws.deleteFolder(name) } } label: { Label("Delete folder (canvases stay)", systemImage: "trash") }
        }
        .labelStyle(.titleAndIcon)
    }
}

/// Takes a canvas dragged from the list; its edge lights while one is over it.
private struct CanvasDrop: ViewModifier {
    let drop: (UUID) -> Void
    @State private var over = false

    func body(content: Content) -> some View {
        content
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Brand.accent, lineWidth: 1.5).opacity(over ? 1 : 0))
            .dropDestination(for: String.self) { items, _ in
                let ids = items.compactMap(UUID.init(uuidString:))
                ids.forEach(drop)
                return !ids.isEmpty
            } isTargeted: { over = $0 }
    }
}

/// A line of text running past like a ticker: still for a moment, then left at 30 pt a second, a second copy following
/// it so the loop never jumps. Core Animation moves it: any SwiftUI animation tick redraws the whole window.
struct Ticker: NSViewRepresentable {
    let text: String
    let font: NSFont

    static func font(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
        guard BrandFonts.ready else { return .systemFont(ofSize: size, weight: weight) }
        return NSFont(descriptor: NSFontDescriptor(fontAttributes: [.family: "Onest", .traits: [NSFontDescriptor.TraitKey.weight: weight]]), size: size)
            ?? .systemFont(ofSize: size, weight: weight)
    }

    static func width(_ text: String, _ font: NSFont) -> CGFloat { ceil(NSAttributedString(string: text, attributes: [.font: font]).size().width) }

    func makeNSView(context: Context) -> Layered { Layered() }
    func updateNSView(_ view: Layered, context: Context) {
        guard view.text != text || view.font != font else { return }
        (view.text, view.font) = (text, font)
        view.needsLayout = true
    }

    final class Layered: NSView {
        var text = ""
        var font = NSFont.systemFont(ofSize: 13)
        private let strip = CALayer()
        private let copies = [CATextLayer(), CATextLayer()]
        private static let gap: CGFloat = 32

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.masksToBounds = true
            copies.forEach(strip.addSublayer)
            layer?.addSublayer(strip)
        }
        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidChangeEffectiveAppearance() { needsLayout = true }
        override func viewDidMoveToWindow() { needsLayout = true }

        override func layout() {
            super.layout()
            let w = Ticker.width(text, font), step = w + Self.gap
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            strip.frame = CGRect(x: 0, y: 0, width: step + w, height: bounds.height)
            effectiveAppearance.performAsCurrentDrawingAppearance {
                // labelColor is dynamic: CATextLayer resolves it later, outside this block, in the light look (black
                // text on the dark rail). Taken as a fixed colour here, it stays the row's.
                let ink = NSColor(cgColor: NSColor.labelColor.cgColor) ?? .labelColor
                for (i, copy) in copies.enumerated() {
                    copy.string = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: ink])
                    copy.contentsScale = window?.backingScaleFactor ?? 2
                    copy.frame = CGRect(x: CGFloat(i) * step, y: 0, width: w, height: bounds.height)
                }
            }
            CATransaction.commit()
            guard window != nil else { return }
            let pause = 0.8, run = Double(step / 30)
            let ticker = CAKeyframeAnimation(keyPath: "transform.translation.x")
            ticker.values = [0, 0, -step]
            ticker.keyTimes = [0, NSNumber(value: pause / (pause + run)), 1]
            ticker.duration = pause + run
            ticker.repeatCount = .infinity
            strip.add(ticker, forKey: "ticker")
        }
    }
}

struct CanvasRow: View {
    @Environment(Workspace.self) private var ws
    let canvas: CanvasSession
    let current: Bool
    let open: () -> Void
    @State private var hover = false
    /// The width the title gets in the row: a longer one runs past under the pointer (Ticker).
    @State private var titleWidth: CGFloat = 0
    @State private var renaming = false
    @State private var draft = ""
    @State private var newFolder = false
    @State private var folderName = ""
    @State private var picking = false
    @FocusState private var nameFocused: Bool

    var body: some View {
        HStack(spacing: 4) {
            if renaming {
                content
            } else {
                Button(action: open) { content }.buttonStyle(.plain)
                    .draggable(canvas.id.uuidString)
            }
            // The three dots show under the pointer, like ChatGPT's sidebar; they stay in the layout so an open menu
            // keeps its anchor when the pointer moves onto it.
            Menu { actions } label: {
                Image(systemName: "ellipsis").font(.system(size: 12, weight: .bold)).foregroundStyle(.secondary)
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .pointerStyle(.link)
            .opacity(hover && !renaming ? 1 : 0)
            .allowsHitTesting(hover && !renaming)
            .help("Pin, rename, move to a folder, delete")
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        // The open canvas is a lit glass row, like a selected item in a macOS 26 sidebar.
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(current ? Brand.glassSelected : hover ? Brand.glassFill.opacity(0.6) : .clear))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(current ? Brand.glassRim : .clear))
        .shadow(color: .black.opacity(current ? 0.06 : 0), radius: 2, y: 1)
        // The open canvas pulses while its answer is being written.
        .modifier(PulsingEdge(active: current && ws.thinking))
        .onHover { hover = $0 }
        .help("\(canvas.displayTitle) · \(LLMCatalog.provider(id: canvas.providerID)?.info.name ?? canvas.providerID) · \(canvas.model)")
        .contextMenu { actions }
        .popover(isPresented: $picking, arrowEdge: .trailing) {
            IconPicker(icon: Binding(get: { canvas.icon }, set: { ws.setCanvasIcon(canvas.id, $0) }), name: canvas.displayTitle)
        }
        .alert("New folder", isPresented: $newFolder) {
            TextField("Folder name", text: $folderName)
            Button("Create") { withAnimation(.snappy) { ws.moveCanvas(canvas.id, to: folderName) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("“\(canvas.displayTitle)” goes into it.")
        }
    }

    private var content: some View {
        HStack(spacing: 9) {
            Group {
                if let icon = canvas.icon {
                    PickedIcon(icon: icon, size: 26, letter: canvas.displayTitle)
                } else if canvas.intent != TradeIntent() {
                    AssetBadge(coin: canvas.intent.asset, size: 26, dark: true)
                } else {
                    RoundedRectangle(cornerRadius: 8).fill(Brand.glassFill).frame(width: 26, height: 26)
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Brand.glassRim))
                        .overlay(Image(systemName: canvas.note != nil ? "note.text" : canvas.bubbles.isEmpty ? "bubble.left" : "square.grid.2x2").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary))
                }
            }
            // The model as its company's round logo on the icon's bottom-right corner, never its name (the owner,
            // 2026-10-15); the name is in the row's tooltip.
            .overlay(alignment: .bottomTrailing) {
                if let company = ModelCompany.of(canvas.providerID) {
                    ModelCompanyLogo(company: company, size: 12).clipShape(Circle())
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                        .padding(1).background(Circle().fill(Brand.card))
                        .offset(x: 4, y: 4)
                }
            }
            VStack(alignment: .leading, spacing: 1) {
                if renaming {
                    TextField("Name", text: $draft)
                        .textFieldStyle(.plain).font(.ui(12.5, .semibold))
                        .focused($nameFocused)
                        .onSubmit(commitRename)
                        .onExitCommand { renaming = false }
                        .onChange(of: nameFocused) { if !nameFocused, renaming { commitRename() } }
                } else {
                    HStack(spacing: 4) {
                        // A title cut short runs past like a ticker while the pointer is on the row (the owner, 2026-10-15).
                        let font = Ticker.font(13, current ? .semibold : .medium)
                        let runs = hover && Ticker.width(canvas.displayTitle, font) > titleWidth + 1
                        Text(canvas.displayTitle).font(.ui(13, current ? .semibold : .medium)).lineLimit(1)
                            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { titleWidth = $0 }
                            .opacity(runs ? 0 : 1)
                            .overlay { if runs { Ticker(text: canvas.displayTitle, font: font) } }
                        if canvas.pinnedAt != nil {
                            Image(systemName: "pin.fill").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary).help("Pinned")
                        }
                    }
                }
                Text(Fmt.date(canvas.updated)).font(.ui(11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }

    // Each action with its icon, as in Finder's menus.
    private var actions: some View {
        Group { actionItems }.labelStyle(.titleAndIcon)
    }

    @ViewBuilder private var actionItems: some View {
        if canvas.pinnedAt != nil {
            Button { withAnimation(.snappy) { ws.pinCanvas(canvas.id, false) } } label: { Label("Unpin", systemImage: "pin.slash") }
        } else {
            let full = ws.canvases.filter { $0.pinnedAt != nil }.count >= Workspace.maxPinned
            Button { withAnimation(.snappy) { ws.pinCanvas(canvas.id, true) } } label: {
                Label(full ? "Pin — \(Workspace.maxPinned) already pinned, unpin one first" : "Pin to the top", systemImage: "pin")
            }
            .disabled(full)
        }
        Divider()
        Button {
            draft = canvas.displayTitle
            renaming = true
            DispatchQueue.main.async { nameFocused = true }
        } label: { Label("Rename", systemImage: "pencil") }
        Button { picking = true } label: { Label("Change icon…", systemImage: "face.smiling") }
        Menu {
            let others = ws.canvasFolders.filter { $0 != canvas.folder }
            ForEach(others, id: \.self) { f in
                Button { withAnimation(.snappy) { ws.moveCanvas(canvas.id, to: f) } } label: { Label(f, systemImage: "folder") }
            }
            if !others.isEmpty { Divider() }
            Button { folderName = ""; newFolder = true } label: { Label("New folder…", systemImage: "folder.badge.plus") }
            if let current = canvas.folder {
                Button { withAnimation(.snappy) { ws.moveCanvas(canvas.id, to: nil) } } label: { Label("Remove from “\(current)”", systemImage: "folder.badge.minus") }
            }
        } label: { Label("Move to folder", systemImage: "folder") }
        Divider()
        Button(role: .destructive) { withAnimation { ws.deleteCanvas(canvas.id) } } label: { Label("Delete canvas", systemImage: "trash") }
            .disabled(current && !ws.canSwitchCanvas)
    }

    private func commitRename() {
        renaming = false
        ws.renameCanvas(canvas.id, to: draft)
    }
}

/// The moves already carried out on the open canvas, under what is on it now, the newest first: the newest block is
/// always the top one.
struct EarlierBoards: View {
    @Environment(Workspace.self) private var ws
    /// Finished moves are one line each, so the current one stays in view; a click shows a move's route again.
    /// By a move's place in the kept list (oldest first), which a new move never shifts.
    @State private var open: Set<Int> = []

    var body: some View {
        let earlier = ws.canvases.first { $0.id == ws.canvasID }?.earlier ?? []
        ForEach(Array(earlier.enumerated()).reversed(), id: \.offset) { i, done in
            VStack(alignment: .leading, spacing: 10) {
                Button { withAnimation(.snappy) { if open.contains(i) { open.remove(i) } else { open.insert(i) } } } label: {
                    HStack(spacing: 8) {
                        Image(systemName: done.outcome.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .foregroundStyle(done.outcome.ok ? Brand.profit : Brand.loss)
                        Text(ws.readable(done.title)).font(.ui(13, .semibold)).lineLimit(1).truncationMode(.middle)
                        Text(Fmt.date(done.outcome.at)).font(.ui(10)).foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold)).foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(open.contains(i) ? 90 : 0))
                    }
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .background(Capsule().fill(Brand.card))
                    .overlay(Capsule().strokeBorder(Brand.cardBorder))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .modifier(HoverLift(radius: 20))
                .help(open.contains(i) ? "Hide its route" : "Show its route")
                if !open.contains(i) {
                    EmptyView()
                } else if let steps = ActivityBubble.route(done.bubbles) {
                    RouteCards(steps: steps, outcome: done.outcome.ok)
                    if let answer = done.bubbles.last?.answer { ServiceAnswerBoard(answer: answer, closable: false) }
                } else {
                    LazyVGrid(columns: [GridItem(.fixed(220), alignment: .top), GridItem(.fixed(220), alignment: .top)], alignment: .leading, spacing: 14) {
                        ForEach(done.bubbles, id: \.self) { HistoryBubble(bubble: $0) }
                    }
                }
            }
            .padding(.bottom, 6)
        }
    }
}

/// A row in ihatecrypto's own menus: a title, an optional detail, a hover highlight.
struct MenuRow: View {
    let title: String
    var detail: String?
    var icon: String?
    /// The icon's own color, when it tells something (a subscription in the model menu).
    var iconTint: Color?
    var shortcut: String?
    var checked = false
    var tint: Color = .primary
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                if let icon { Image(systemName: icon).frame(width: 18).foregroundStyle(iconTint ?? (tint == .primary ? .secondary : tint)) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.ui(13, .semibold)).foregroundStyle(tint)
                    if let detail { Text(detail).font(.ui(10)).foregroundStyle(.secondary).lineLimit(2) }
                }
                Spacer(minLength: 8)
                if let shortcut { Text(shortcut).font(.ui(10)).foregroundStyle(.secondary) }
                if checked { Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Brand.accentInk) }
            }
            .padding(.horizontal, 10).padding(.vertical, detail == nil ? 8 : 7)
            .background(RoundedRectangle(cornerRadius: 10).fill(checked ? Brand.accent.opacity(0.09) : hover ? Color.primary.opacity(0.06) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// Recurring buys on the canvas (S09): the next runs, what each leaves on Solana, and where the money runs out.
struct ScheduleBoard: View {
    @Environment(Workspace.self) private var ws
    let schedule: Schedule

    var body: some View {
        let balance = ws.solana?.usdc
        let runs = (0..<4).map { k in
            (date: Calendar.current.date(byAdding: .day, value: k * schedule.days, to: schedule.next) ?? schedule.next,
             left: balance.map { $0 - Decimal(k + 1) * schedule.usdc })
        }
        let short = runs.first { ($0.left ?? 0) < 0 }
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                TokenLogo(name: "usdc", size: 26)
                Image(systemName: "arrow.right").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                AssetBadge(coin: schedule.symbol, size: 26)
                Text("\(Fmt.usd(schedule.usdc)) → \(schedule.symbol) every \(period)").font(.ui(15, .bold))
                Spacer()
                StatusChip(text: short == nil ? "running" : "runs short", tint: short == nil ? Brand.profit : Brand.jevInk)
            }
            RouteCards(steps: [
                ActivityBubble(kind: "step", label: "EVERY \(period.uppercased()) · BUY", title: "\(Fmt.usd(schedule.usdc)) → \(schedule.symbol)",
                               lines: ["next\t\(schedule.next <= Date() ? "now" : Fmt.date(schedule.next))",
                                       "a month\t≈ \(Fmt.usd(schedule.usdc * 30 / Decimal(max(schedule.days, 1))))"], logo: "jup", fill: .jupiter),
                ActivityBubble(kind: "step", label: "FROM · SOLANA", title: "\(Fmt.num(schedule.usdc)) USDC",
                               lines: [balance.map { "free\t\(Fmt.num($0)) USDC" } ?? "USDC on Solana"], logo: "sol", fill: .solana),
                ActivityBubble(kind: "step", label: "BUY · JUPITER", title: schedule.symbol,
                               lines: ["Jupiter quote, address check, simulation and signature — like a manual one"],
                               logo: TokenLogo.name(forAsset: schedule.symbol) ?? "jup", fill: .jupiter),
            ])
            VStack(spacing: 0) {
                ForEach(runs.indices, id: \.self) { i in
                    let run = runs[i], enough = (run.left ?? 0) >= 0
                    HStack {
                        Text(i == 0 && schedule.next <= Date() ? "now" : Fmt.date(run.date)).monospacedDigit().frame(width: 130, alignment: .leading)
                        Text(Fmt.usd(schedule.usdc)).monospacedDigit()
                        Spacer()
                        Text(run.left.map { enough ? "Solana left \(Fmt.num($0)) USDC" : "not enough" } ?? "—")
                            .foregroundStyle(enough ? AnyShapeStyle(.secondary) : AnyShapeStyle(Brand.loss))
                    }
                    .font(.ui(12.5))
                    .padding(.vertical, 7)
                    if i < runs.count - 1 { Divider() }
                }
            }
            if let short {
                Label("On \(Fmt.date(short.date)) there won’t be enough USDC on Solana. Top up Solana or lower the amount.", systemImage: "exclamationmark.triangle.fill")
                    .font(.ui(10)).foregroundStyle(Brand.jevInk)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Brand.jevInk.opacity(0.1)))
            }
            HStack {
                Text("Runs while ihatecrypto is open or in the menu bar.").font(.ui(10)).foregroundStyle(.secondary)
                Spacer()
                Button("Stop") { Task { await ws.send("stop recurring buys") } }.buttonStyle(.borderless).foregroundStyle(Brand.loss)
            }
        }
        .padding(16)
        .frame(width: RouteCards.width(3) + 32)
        .background(RoundedRectangle(cornerRadius: 24).fill(Brand.card).shadow(color: .black.opacity(0.06), radius: 14, y: 8))
        .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(Brand.cardBorder))
    }

    private var period: String { ScheduleCanvas.period(schedule.days) }
}

/// The running Jupiter DCA orders: how much each has spent and bought, the swap size and interval, and Cancel. The
/// orders live on-chain; this reads them from Jupiter when asked and after a DCA is placed or cancelled.
struct JupiterDCABoard: View {
    @Environment(Workspace.self) private var ws
    let orders: [JupiterRecurring.Order]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                TokenLogo(name: "jup", size: 26)
                Text("Jupiter DCA").font(.ui(15, .bold))
                Spacer()
                StatusChip(text: orders.count == 1 ? "1 running" : "\(orders.count) running", tint: Brand.profit)
            }
            ForEach(orders, id: \.key) { order in row(order) }
            Text("On-chain: Jupiter's keepers buy even with ihatecrypto closed. Cancel returns what wasn't spent and the rent.")
                .font(.ui(10)).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: RouteCards.width(3) + 32)
        .background(RoundedRectangle(cornerRadius: 24).fill(Brand.card).shadow(color: .black.opacity(0.06), radius: 14, y: 8))
        .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(Brand.cardBorder))
    }

    private func row(_ o: JupiterRecurring.Order) -> some View {
        let coin = SpotAsset.all.first { $0.mint == o.outputMint }?.symbol ?? "\(o.outputMint.prefix(4))…"
        let done = o.deposited > 0 ? NSDecimalNumber(decimal: o.used / o.deposited).doubleValue : 0
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                TokenLogo(name: "usdc", size: 22)
                Image(systemName: "arrow.right").font(.caption.weight(.bold)).foregroundStyle(.secondary)
                AssetBadge(coin: coin, size: 22)
                Text("\(Fmt.num(o.perCycle)) USDC → \(coin) every \(WalletCommand.everyText(o.every))").font(.ui(13, .semibold))
                Spacer()
                Button("Cancel") { Task { await ws.send("cancel Jupiter DCA \(coin)") } }.buttonStyle(.borderless).foregroundStyle(Brand.loss)
            }
            ProgressView(value: min(max(done, 0), 1)).tint(Brand.accent)
            HStack {
                Text("spent \(Fmt.num(o.used)) of \(Fmt.num(o.deposited)) USDC · \(o.fills) \(o.fills == 1 ? "swap" : "swaps")").monospacedDigit()
                Spacer()
                Text("bought \(Fmt.num(o.received, maxFraction: 6)) \(coin)").monospacedDigit()
            }
            .font(.ui(11.5)).foregroundStyle(.secondary)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.primary.opacity(0.04)))
    }
}

/// This wallet's open limit orders on 1Click: each order's side, coin, price, how much filled and until when, with Cancel.
struct LimitOrdersBoard: View {
    @Environment(Workspace.self) private var ws
    let orders: [Executor.LimitOrderView]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                TokenLogo(name: "near", size: 26)
                Text("Limit orders").font(.ui(15, .bold))
                Spacer()
                StatusChip(text: orders.count == 1 ? "1 open" : "\(orders.count) open", tint: Brand.privacy)
            }
            ForEach(orders, id: \.id) { row($0) }
            Text("Private, through NEAR Intents. 1Click fills them with ihatecrypto closed too. Cancel brings back what hasn't filled.")
                .font(.ui(11.5)).foregroundStyle(quiet)
        }
        .padding(16)
        .frame(width: RouteCards.width(3) + 32)
        .background(RoundedRectangle(cornerRadius: 24).fill(Brand.card).shadow(color: .black.opacity(0.06), radius: 14, y: 8))
        .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(Brand.cardBorder))
    }

    /// Grey that still reads on the white card (the design review: .secondary at 11 pt was too faint).
    private let quiet = Color.primary.opacity(0.68)

    private func row(_ o: Executor.LimitOrderView) -> some View {
        let done = o.coins > 0 ? NSDecimalNumber(decimal: o.filled / o.coins).doubleValue : 0
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                AssetBadge(coin: o.coin, size: 22)
                Text("\(o.sell ? "Sell" : "Buy") \(Fmt.num(o.coins, maxFraction: 6)) \(o.coin) at \(Fmt.usd(o.price))").font(.ui(13, .semibold))
                Spacer()
                if o.status != "PENDING_CANCEL" {
                    Button("Cancel") { Task { await ws.send("cancel limit orders id \(o.id)") } }.buttonStyle(.borderless).foregroundStyle(Brand.loss)
                }
            }
            if let market = o.market, market > 0 {
                distance(o, market: market)
            } else {
                Text("1Click gives no price for it now").font(.ui(12)).foregroundStyle(quiet)
            }
            // Only once something filled: an empty bar under the price track read as a placeholder.
            if o.filled > 0 {
                ProgressView(value: min(max(done, 0), 1)).tint(Brand.privacy)
            }
            HStack {
                Text(o.filled > 0 ? "\(o.state) · filled \(Fmt.num(o.filled, maxFraction: 6)) of \(Fmt.num(o.coins, maxFraction: 6))" : o.state).monospacedDigit()
                Spacer()
                if let until = o.until { Text("until \(Fmt.date(until))") }
            }
            .font(.ui(12)).foregroundStyle(quiet)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.primary.opacity(0.04)))
    }

    /// 1Click's price for this order now against the order's own: a track with the dot where the price is («now») and the
    /// tick where the order fills (its price; 10% away or more sits at the end), and a line with how far. Not Hyperliquid's
    /// mark: 1Click fills by its own price, and a buy at $83.70 rested while Hyperliquid read $83.72, then filled at
    /// ≈ $82.6 there (2026-11-12).
    private func distance(_ o: Executor.LimitOrderView, market: Decimal) -> some View {
        let gap = NSDecimalNumber(decimal: (o.price - market) / market * 100).doubleValue
        let there = (o.sell ? gap <= 0 : gap >= 0) || abs(gap) < 0.05
        let words = there ? "1Click is at the order's price: it fills soon"
            : "1Click's price for this order · fills when it's \(Fmt.num(Decimal(abs(gap)), maxFraction: 1))% \(gap > 0 ? "higher" : "lower")"
        return VStack(alignment: .leading, spacing: 6) {
            GeometryReader { g in
                let mid = g.size.width / 2, x = mid + CGFloat(min(max(gap / 10, -1), 1)) * mid * 0.9
                ZStack(alignment: .topLeading) {
                    Capsule().fill(Color.primary.opacity(0.08)).frame(height: 4).offset(y: 5)
                    Capsule().fill(Brand.privacy.opacity(0.35)).frame(width: abs(x - mid), height: 4).offset(x: min(x, mid), y: 5)
                    Circle().fill(Color.primary).frame(width: 10, height: 10).offset(x: mid - 5, y: 2)
                    RoundedRectangle(cornerRadius: 1.5).fill(Brand.privacy).frame(width: 3, height: 14).offset(x: x - 1.5)
                    trackLabel("now \(Fmt.usd(market))", at: mid, width: g.size.width)
                    // Two labels a few points apart would overlap: the order's price is in the row's title anyway.
                    if abs(x - mid) > 110 { trackLabel(Fmt.usd(o.price), at: x, width: g.size.width, bold: true) }
                }
            }
            .frame(height: 33)
            Text(words).font(.ui(12)).foregroundStyle(quiet)
        }
    }

    /// A price under the track, kept inside the card at its ends.
    private func trackLabel(_ text: String, at x: CGFloat, width: CGFloat, bold: Bool = false) -> some View {
        Text(text).font(.ui(11.5, bold ? .semibold : .regular)).foregroundStyle(bold ? Color.primary : quiet).monospacedDigit()
            .fixedSize().position(x: min(max(x, 44), width - 44), y: 25)
    }
}
