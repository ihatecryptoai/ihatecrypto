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

// The chat floating over the canvas (Studio.swift's StudioView places it); its field is ChatComposer.

// MARK: Floating chat

/// Where the chat is scrolled, for following its end.
private struct ChatScroll: Equatable {
    var y: CGFloat
    var height: CGFloat
    var atEnd: Bool
    /// How much of it shows: less when the receipt under it grows.
    var visible: CGFloat = 0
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
                    ChatScroll(y: g.contentOffset.y, height: g.contentSize.height, atEnd: g.visibleRect.maxY >= g.contentSize.height - 24,
                               visible: g.visibleRect.height)
                } action: { old, new in
                    // The view itself got shorter (a chain's receipt under it grew): still at the end for a follower, or the
                    // reply's last line sat under the model row (design review).
                    if follow, new.visible != old.visible, new.height == old.height { proxy.scrollTo(ChatHistory.end, anchor: .bottom); return }
                    if new.atEnd { follow = true }
                    else if new.height == old.height, new.y < old.y - 1 { follow = false }
                    else if follow, new.height != old.height { proxy.scrollTo(ChatHistory.end, anchor: .bottom) }
                }
                // Not animated: a scroll animation redraws the whole window every frame, and execution adds a line at a time.
                // Their own message always brings the end back.
                .onChange(of: ws.messages.count) {
                    if ws.messages.last?.fromUser == true { follow = true }
                    guard follow else { return }
                    proxy.scrollTo(ChatHistory.end, anchor: .bottom)
                    // Again once the new message is laid out: a finished reply replacing its draft grew after this turn's
                    // scroll and left its last line under the field (seen 2026-11-19), as cards did (below).
                    DispatchQueue.main.async { proxy.scrollTo(ChatHistory.end, anchor: .bottom) }
                }
                // Cards come under a reply already shown: in view with it, and when they don't all fit, the question
                // they answer stays in view from its top — but never past its first card: a long reply left that card cut
                // by the model row, the way on unreadable (design review, 2026-12-05). A reply grouped into steps has no
                // id here: the end it is.
                .onChange(of: ws.nextSteps?.message) {
                    guard follow, let id = ws.nextSteps?.message else { return }
                    proxy.scrollTo(ChatHistory.end, anchor: .bottom)
                    // After the cards are laid out: in this turn the bottom anchor pulled it back to the end as they grew.
                    DispatchQueue.main.async {
                        proxy.scrollTo(id, anchor: .top)
                        // No anchor: only as far as the first card needs to show whole.
                        DispatchQueue.main.async { proxy.scrollTo(Answers.cardID(id, 0)) }
                    }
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
        case .thinking: ws.executing ? "Carrying it out" : ws.followUp ?? "Working on it"
        case .listening: "Listening…"
        case .tuning: ws.tuning ?? ""
        case .waiting: "Waiting for your Confirm"
        case .done: "Done"
        case .idle, .asleep: "Waiting for you"
        }
    }
}
