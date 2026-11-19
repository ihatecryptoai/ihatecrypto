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

// The chat composer's suggestions and the model menu under it (Studio.swift's FloatingChat).

/// A row over the chat's field. «/» lists the blocks (BlockCatalog): a pick puts its example in the field to finish.
/// «@» at the start of a word lists the address book and the favorite tokens: a pick puts the name in its place. A contract
/// or mint after «@» is looked up (DexScreener) and a pick puts the address in, now known by its ticker.
struct ComposerSuggestion: Identifiable, Equatable {
    var id: String { icon + title + detail }
    let icon: String
    let title: String
    let detail: String
    /// The field's text once it's picked, and where the caret goes then (UTF-16 offset).
    let draft: String
    var caret = 0
    /// A small logo in place of the symbol: TokenLogo's name, or a token's picture.
    var logo: String?
    var image: URL?

    /// The word the caret is in, with the text before and after it.
    static func word(_ draft: String, caret: Int?) -> (text: Substring, before: String, after: String) {
        let at = String.Index(utf16Offset: min(max(0, caret ?? draft.utf16.count), draft.utf16.count), in: draft)
        let start = draft[..<at].lastIndex(where: \.isWhitespace).map { draft.index(after: $0) } ?? draft.startIndex
        let end = draft[at...].firstIndex(where: \.isWhitespace) ?? draft.endIndex
        return (draft[start..<end], String(draft[..<start]), String(draft[end...]))
    }

    /// The contract or mint typed after «@» or «$» in the word at the caret, as typed (a mint's case matters).
    static func mentionedAddress(_ draft: String, caret: Int?) -> String? {
        let w = word(draft, caret: caret).text
        guard w.hasPrefix("@") || w.hasPrefix("$") else { return nil }
        let address = String(w.dropFirst())
        return address.wholeMatch(of: /0x[0-9a-fA-F]{40}|[1-9A-HJ-NP-Za-km-z]{32,44}/) != nil ? address : nil
    }

    static func `for`(_ draft: String, caret: Int?, ws: Workspace) -> [ComposerSuggestion] {
        let w = word(draft, caret: caret)
        // A pick replaces the word; the rest of the text stays, the caret after what went in.
        // `space`: a space after it even alone in the field — «$SOL » becomes its chip only once something closes it.
        func row(_ icon: String, _ title: String, _ detail: String, put text: String, space: Bool = false, logo: String? = nil, image: URL? = nil) -> ComposerSuggestion {
            let alone = w.before.isEmpty && w.after.isEmpty
            let head = w.before + text + (alone && !space ? "" : " ")
            let tail = w.after.hasPrefix(" ") ? String(w.after.dropFirst()) : w.after
            return ComposerSuggestion(icon: icon, title: title, detail: detail, draft: head + tail, caret: head.utf16.count, logo: logo, image: image)
        }
        if w.text.hasPrefix("/") {
            let q = w.text.dropFirst().lowercased()
            return BlockCatalog.all.filter { !$0.automatic && !$0.example.isEmpty }
                .filter { q.isEmpty || "\($0.title) \($0.group) \($0.example)".lowercased().contains(q) }
                .map { row("square.grid.2x2", $0.title, $0.example, put: $0.example, logo: $0.logo) }
        }
        // A contract or mint after «@» or «$»: one row per network it trades on, the deepest pool first. «$» puts
        // «$0x… » in, drawn as the token's chip with its market's picture; «@» the bare address.
        if let address = mentionedAddress(draft, caret: caret) {
            let dollar = w.text.hasPrefix("$"), put = (dollar ? "$" : "") + address
            let short = "\(address.prefix(6))…\(address.suffix(4))"
            guard let found = ws.contractLookups[address] else { return [row("magnifyingglass", short, "looking it up…", put: put, space: dollar)] }
            guard !found.isEmpty else { return [row("questionmark.circle", short, "no market knows it", put: put, space: dollar)] }
            var chains = Set<String>()
            return found.filter { chains.insert($0.chain).inserted }.map { t in
                let net = ModuleNetwork(place: t.chain)
                let detail = [t.name, net?.name ?? t.chain.capitalized, t.priceUSD.map { Fmt.usd($0) }, t.liquidityUSD.map { "liquidity \(Fmt.usd($0))" }]
                    .compactMap { $0 }.joined(separator: " · ")
                return row("circle.dotted", t.symbol, detail, put: (dollar ? "$" : "") + t.address, space: dollar,
                           logo: t.imageURL == nil ? net?.logo : nil, image: t.imageURL)
            }
        }
        // «$» lists the tokens: what the wallet holds first, then the usual ones and the favorites. «$5» is dollars.
        if w.text.hasPrefix("$"), !(w.text.dropFirst().first?.isNumber ?? false) {
            let q = w.text.dropFirst().lowercased()
            return tokens(ws).filter { q.isEmpty || $0.symbol.lowercased().hasPrefix(q) || $0.detail.lowercased().contains(q) }
                .prefix(40).map { t in
                    // The app's own logo first, the token's picture from the network when it has none.
                    let own = TokenLogo.name(forAsset: t.symbol)
                    return row("dollarsign.circle", t.symbol, t.detail, put: "$" + t.symbol, space: true, logo: own, image: own == nil ? t.image : nil)
                }
        }
        guard w.text.hasPrefix("@") else { return [] }
        let q = w.text.dropFirst().lowercased()
        let names = ws.addressBook.map { row("person.crop.circle", $0.name, $0.network.title, put: $0.name, logo: $0.network.logo) }
            + ws.favoriteTokens.map { row("star", $0.symbol, "\($0.name) · \($0.chainTitle)", put: $0.symbol, logo: $0.image == nil ? $0.chainLogo : nil, image: $0.image) }
        return names.filter { q.isEmpty || $0.title.lowercased().contains(q) }
    }

    /// The «$» list's tokens, each once: the wallet's (SOL and USDC on Solana, then the tokens on show by value), the
    /// usual ones, the favorites.
    static func tokens(_ ws: Workspace) -> [(symbol: String, detail: String, image: URL?)] {
        var seen = Set<String>(), out: [(symbol: String, detail: String, image: URL?)] = []
        func add(_ symbol: String, _ detail: String, image: URL? = nil) {
            guard !symbol.isEmpty, symbol.count <= 12, seen.insert(symbol.uppercased()).inserted else { return }
            out.append((symbol, detail, image))
        }
        if let s = ws.solana {
            add("SOL", "Solana · \(Fmt.num(s.sol, maxFraction: 4)) SOL")
            add("USDC", "Solana · \(Fmt.num(s.usdc, maxFraction: 2)) USDC")
        }
        for t in ws.shownTokens.sorted(by: { ($0.usd ?? 0) > ($1.usd ?? 0) }) {
            add(t.symbol, "\(ModuleNetwork(place: t.chain)?.name ?? t.chain.capitalized) · \(t.usd.map { Fmt.usd($0) } ?? Fmt.num(t.amount))", image: t.icon)
        }
        for (symbol, name) in [("SOL", "Solana"), ("USDC", "USD Coin"), ("ETH", "Ether"), ("BTC", "Bitcoin"), ("HYPE", "Hyperliquid"),
                               ("NEAR", "NEAR"), ("USDT", "Tether"), ("JUP", "Jupiter")] {
            add(symbol, name)
        }
        for f in ws.favoriteTokens { add(f.symbol, "\(f.name) · \(f.chainTitle)", image: f.image) }
        return out
    }
}

/// «[logo] GPT 6 SOL ▾»: the model for the chat, a chip above its field. The choice is kept per canvas.
/// The menu lists companies; one with several ways in (subscription, API key) always stands open, so the menu keeps
/// its height: a popover that resizes moves itself, and the row under the pointer with it.
struct ChatModelMenu: View {
    @Environment(Workspace.self) private var ws
    @State private var open = false
    /// The company whose ways in and models the right column shows: the one in use when the menu opens.
    @State private var shown: String?
    /// The companies' column height; the right column scrolls within it, so the menu never changes size.
    @State private var listHeight: CGFloat = 420
    /// When the popover last closed: a click on the chip closes it first, and the same click must not reopen it.
    @State private var closedAt = Date.distantPast
    /// Providers with a saved login, read once per opening: each Keychain read is a round trip to securityd.
    @State private var linked: Set<String> = []

    var body: some View {
        Button {
            if open { open = false; return }
            guard Date.now.timeIntervalSince(closedAt) > 0.3 else { return }
            linked = Set(LLMCatalog.all.map(\.info.id).filter { Keychain.load($0) != nil })
            shown = (ModelCompany.of(ws.providerID) ?? ModelCompany.all.first)?.name
            open = true
        } label: {
            // A chip above the chat's field, next to the networks.
            HStack(spacing: 6) {
                if let c = ModelCompany.of(ws.providerID) { ModelCompanyLogo(company: c, size: 20).clipShape(Circle()) }
                Text(ws.model.isEmpty ? ws.provider.info.name : LLMCatalog.displayName(model: ws.model)).lineLimit(1)
                    .font(.ui(12, .semibold))
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
            }
            .padding(.leading, 5).padding(.trailing, 9).frame(height: 30)
            .background(Capsule().fill(open ? Brand.accent.opacity(0.14) : Brand.glassFill))
            .overlay(Capsule().strokeBorder(Brand.glassRim))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("\(ws.provider.info.name) · \(ws.model). The model for this canvas; it never sees your wallet key.")
        .popover(isPresented: $open, arrowEdge: .top) { menu }
        // The live list is read when the chip appears and after the menu closes — never while it's open, where a new list
        // swapped the rows under the pointer («модели прыгают»).
        .task { await ws.refreshLiveModels() }
        .onChange(of: open) {
            if !open { closedAt = .now; Task { await ws.refreshLiveModels() } }
            // Closing doesn't clear what Settings, opened from this menu, has just set.
            if open { ws.tuning = "Picking a model" } else if ws.tuning == "Picking a model" { ws.tuning = nil }
        }
    }

    private var menu: some View {
        VStack(alignment: .leading, spacing: 2) {
            // Two columns, so nothing opens between the rows and nothing moves under the pointer: the companies on the
            // left, the chosen one's ways in and models on the right.
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    caption("MODEL FOR THIS CANVAS")
                    ForEach(ModelCompany.all.filter { !$0.local }) { companyRow($0) }
                    caption("ON THIS MAC · NO INTERNET").padding(.top, 6)
                    ForEach(ModelCompany.all.filter(\.local)) { companyRow($0) }
                }
                .frame(width: 230)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
                Divider()
                ScrollView {
                    if let c = ModelCompany.all.first(where: { $0.name == shown }) {
                        ways(c).id(c.name).transition(.opacity)
                    }
                }
                .frame(width: 260, height: listHeight)
            }
            Divider().padding(.vertical, 4)
            HStack {
                Label("The model never sees your wallet key.", systemImage: "lock.shield").font(.ui(10)).foregroundStyle(.secondary)
                Spacer()
                Button("Sign-ins…") {
                    open = false
                    ws.openSettings(.signIns)
                }
                .buttonStyle(.borderless).font(.ui(10))
            }
            .padding(.horizontal, 10).padding(.bottom, 4)
        }
        .padding(8)
        // What Ollama and LM Studio have downloaded, read as the menu opens.
        .task { await ws.refreshLocalModels() }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.ui(10, .semibold)).tracking(1.2).foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.top, 6).padding(.bottom, 4)
    }

    /// A company on the left: a tap shows its ways in on the right; nothing is picked until a model is.
    private func companyRow(_ c: ModelCompany) -> some View {
        let ways = c.ids.compactMap { LLMCatalog.provider(id: $0)?.info }
        let current = ways.first { $0.id == ws.providerID }
        return CompanyRow(company: c, detail: summary(ways, current: current), current: current != nil, selected: shown == c.name) {
            withAnimation(.easeOut(duration: 0.12)) { shown = c.name }
        }
    }

    /// The company's ways in, each with its models. Only the model in use is checked.
    private func ways(_ c: ModelCompany) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            caption(c.name.uppercased())
            if c.sealed {
                VStack(alignment: .leading, spacing: 4) {
                    PrivateTag()
                    Text("Runs in sealed hardware: NEAR can't read your chat or balances. Checked before every message.")
                        .font(.ui(10.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 10).padding(.bottom, 6)
            }
            ForEach(c.ids.compactMap { LLMCatalog.provider(id: $0)?.info }) { way($0) }
        }
    }

    /// A subscription stands out in the menu: its models come with what's already paid for, no key and no per-request bill.
    static let subscriptionInk = Color(light: 0x1F7A4A, dark: 0x6FD39C)

    @ViewBuilder private func way(_ info: ProviderInfo) -> some View {
        let icon = info.kind == .subscription ? "person.crop.circle.fill" : info.kind == .local ? "desktopcomputer" : "key"
        let iconTint = info.kind == .subscription ? Self.subscriptionInk : nil
        let list = connected(info) && info.unavailable == nil ? models(info) : []
        if list.isEmpty {
            // Nothing to choose inside it: the way in is the choice, or its sign-in.
            MenuRow(title: info.name, detail: info.unavailable == nil ? detail(info) : "not open to apps yet — use the API key",
                    icon: icon, iconTint: iconTint, checked: info.id == ws.providerID) { pick(info) }
                .disabled(info.unavailable != nil)
                .opacity(info.unavailable != nil ? 0.5 : 1)
                .help(info.unavailable ?? info.note)
        } else {
            HStack(spacing: 10) {
                Image(systemName: icon).frame(width: 18).foregroundStyle(iconTint ?? .secondary)
                Text(info.name).font(.ui(11, .semibold))
                Spacer(minLength: 8)
                Text(info.kind == .local ? "this Mac · \(Int(OllamaModels.memoryGB.rounded())) GB memory" : "connected").font(.ui(10))
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 2)
            .help(info.note)
            // Ollama that didn't answer: open it, or get it — models on this Mac need it running.
            if info.id == "ollama", ws.localServers["ollama"] == false {
                if OllamaModels.installed {
                    MenuRow(title: "Ollama isn't running", detail: "start it, then open this menu again", icon: "exclamationmark.triangle") { OllamaModels.start() }
                    .padding(.leading, 28)
                } else {
                    MenuRow(title: ws.ollamaInstall ?? "Get Ollama", detail: "free · the newest release, then a model that fits this Mac", icon: "arrow.down.circle") {
                        Task { await ws.setUpLocal() }
                    }
                    .disabled(ws.ollamaInstall != nil)
                    .padding(.leading, 28)
                }
            }
            ForEach(list, id: \.self) { id in
                // A model too small for the chat's brief stays listed, faded, with the reason.
                let off = LLMCatalog.chatRefusal(model: id), absent = missing(info, id)
                // Not downloaded in Ollama: a click downloads it here, with its progress; one too big for this Mac stays faded.
                let loading = ws.modelDownloads[id], size = ws.modelSizes[id]
                let pullable = absent && info.id == "ollama" && ws.localServers["ollama"] == true
                let tooBig = pullable && size.map { !OllamaModels.fits(sizeGB: $0) } == true
                MenuRow(title: LLMCatalog.displayName(model: id),
                        detail: loading.map { "downloading · \(Int($0 * 100))%" }
                            ?? (tooBig ? "≈ \(Fmt.num(Decimal(size ?? 0), maxFraction: 1)) GB · too big for this Mac"
                                : pullable ? "Download · \(size.map { "≈ \(Fmt.num(Decimal($0), maxFraction: 1)) GB" } ?? "not on this Mac yet")"
                                : absent ? "not downloaded" : off != nil ? "too small for the chat"
                                : details(info, id)),
                        icon: pullable && loading == nil && !tooBig ? "arrow.down.circle" : nil, iconTint: Brand.accentInk,
                        // Not on this Mac: greyed like a disabled row — it can't be picked, only downloaded.
                        checked: info.id == ws.providerID && id == chosen(info), tint: absent ? .secondary : .primary) {
                    if pullable { Task { await ws.downloadModel(id) } } else { pick(info, model: id) }
                }
                    .padding(.leading, 28)
                    .disabled(off != nil || (absent && (!pullable || tooBig || loading != nil)))
                    .opacity(off != nil || (absent && (!pullable || tooBig)) ? 0.5 : 1)
                    .help(tooBig ? "Needs about \(Fmt.num(Decimal((size ?? 0) * 1.2), maxFraction: 0)) GB of memory; this Mac has \(Int(OllamaModels.memoryGB.rounded())) GB."
                          : pullable ? "Downloads \(id) into Ollama on this Mac; then pick it here." : absent ? "Not downloaded in \(info.name) yet." : off ?? id)
            }
        }
    }

    /// A way's models: the live list for a subscription, else the checked one. A model typed in Settings goes last,
    /// so the listed ones keep their places.
    private func models(_ info: ProviderInfo) -> [String] {
        let chosen = chosen(info)
        var listed = ws.liveModels[info.id] ?? info.models
        // On this Mac the downloaded models come first; the suggested ones not downloaded stay, marked (`missing`).
        if info.kind == .local, ws.liveModels[info.id] != nil { listed += info.models.filter { !listed.contains($0) } }
        return listed.contains(chosen) || chosen.isEmpty ? listed : listed + [chosen]
    }

    /// What a model row says: recommended, the memory a model on this Mac takes, and how it did in the chat's exam.
    private func details(_ info: ProviderInfo, _ id: String) -> String? {
        // On this Mac: the biggest model that fits its memory, not one name for every Mac.
        let parts = [id == (info.kind == .local ? ws.localPick ?? info.defaultModel : info.defaultModel) ? "recommended" : nil,
                     info.kind == .local ? ws.modelSizes[id].map { "≈ \(Fmt.num(Decimal($0 * 1.2), maxFraction: 0)) GB memory" } : nil,
                     ws.score(info.id, id).map { ($0.good ? "✓ " : "⚠︎ ") + $0.short }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Listed for a server on this Mac that answered, but not downloaded there.
    private func missing(_ info: ProviderInfo, _ id: String) -> Bool {
        info.kind == .local && ws.liveModels[info.id].map { !$0.contains(id) } == true
    }

    private func chosen(_ info: ProviderInfo) -> String { ws.modelChoices[info.id] ?? info.defaultModel }

    /// Under the company, short enough to stay whole: its model, or else how to get in. The accent ink says which one
    /// the chat uses and the section says «on this Mac», so neither is spelled out («in use», «· connected» got cut).
    private func summary(_ ways: [ProviderInfo], current: ProviderInfo?) -> String {
        if let current {
            let model = chosen(current)
            return model.isEmpty ? current.name : LLMCatalog.displayName(model: model)
        }
        if ways.count == 1, let only = ways.first {
            guard connected(only) else { return only.takesKey && only.signInLabel == nil ? "needs an API key" : "sign-in needed" }
            let model = chosen(only)
            return model.isEmpty ? "pick a model" : LLMCatalog.displayName(model: model)
        }
        return ways.filter { $0.unavailable == nil }.map { $0.kind == .subscription ? "Subscription" : "API key" }
            .joined(separator: " or ")
    }

    private func pick(_ info: ProviderInfo, model: String? = nil) {
        ws.providerID = info.id
        if let model { ws.model = model }
        // Loaded into memory now, so the first answer doesn't wait for it.
        if info.id == "ollama", let model { OllamaModels.preload(model) }
        ws.saveCanvas()
        open = false
        if !connected(info) { ws.openSettings(.signIns) }
    }

    private func connected(_ info: ProviderInfo) -> Bool { info.kind == .local || linked.contains(info.id) }

    private func detail(_ info: ProviderInfo) -> String {
        let model = chosen(info)
        if info.takesKey, info.signInLabel == nil, !connected(info) { return "needs an API key" }
        let state = info.kind == .local ? "on this Mac" : connected(info) ? "connected" : "sign-in needed"
        let shown = model.isEmpty ? "" : LLMCatalog.displayName(model: model)
        return [shown, state].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// A model maker in the chat's model menu: its logo on a brand tile and its ways in (catalog ids).
struct ModelCompany: Identifiable {
    let name: String
    /// Logos/<logo>.png
    let logo: String
    let tile: UInt32
    /// The color for a one-color logo; nil keeps the logo's own colors.
    var ink: UInt32?
    let ids: [String]
    /// The model runs in attested hardware the provider can't read (NEAR AI Cloud): the menu and Settings say «Private».
    var sealed = false
    var id: String { name }
    var local: Bool { LLMCatalog.provider(id: ids[0])?.info.kind == .local }

    static let known: [ModelCompany] = [
        .init(name: "OpenAI", logo: "llm-openai", tile: 0x000000, ink: 0xFFFFFF, ids: ["chatgpt", "openai"]),
        .init(name: "Anthropic", logo: "llm-claude", tile: 0xF4F3EE, ids: ["claude-code", "anthropic"]),
        .init(name: "Google", logo: "llm-gemini", tile: 0xFFFFFF, ids: ["gemini-subscription", "gemini"]),
        .init(name: "xAI", logo: "llm-grok", tile: 0x000000, ink: 0xFFFFFF, ids: ["grok-subscription", "xai"]),
        .init(name: "DeepSeek", logo: "llm-deepseek", tile: 0xFFFFFF, ids: ["deepseek"]),
        // The network's own logo (Logos/near.png) is already its green square: the tile is that same green.
        .init(name: "NEAR AI", logo: "near", tile: 0x01EC97, ids: ["nearai"], sealed: true),
        .init(name: "OpenRouter", logo: "llm-openrouter", tile: 0x6566F1, ink: 0xFFFFFF, ids: ["openrouter"]),
        .init(name: "Ollama", logo: "llm-ollama", tile: 0xFFFFFF, ink: 0x000000, ids: ["ollama"]),
        .init(name: "LM Studio", logo: "llm-lmstudio", tile: 0x4338CA, ink: 0xFFFFFF, ids: ["lmstudio"]),
        // Apple's logo is a system symbol, not a file: «sf:» names it.
        .init(name: "Apple", logo: "sf:apple.logo", tile: 0x000000, ink: 0xFFFFFF, ids: ["apple"]),
    ]
    /// A provider added to the catalog but not to a company above still shows, as its own company with a lettered tile.
    static let all = known + LLMCatalog.all.map(\.info).filter { info in !known.contains { $0.ids.contains(info.id) } }
        .map { ModelCompany(name: $0.name, logo: "", tile: 0x8E8E93, ids: [$0.id]) }

    static func of(_ providerID: String) -> ModelCompany? { all.first { $0.ids.contains(providerID) } }
}

/// The company's logo on its brand tile, like an app icon.
struct ModelCompanyLogo: View {
    let company: ModelCompany
    var size: CGFloat = 28

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
        shape.fill(Color(hex: company.tile))
            .overlay { glyph.frame(width: size * 0.64, height: size * 0.64) }
            .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
            .frame(width: size, height: size)
    }

    @ViewBuilder private var glyph: some View {
        if company.logo.hasPrefix("sf:") {
            Image(systemName: String(company.logo.dropFirst(3))).resizable().aspectRatio(contentMode: .fit)
                .foregroundStyle(Color(hex: company.ink ?? 0xFFFFFF))
        } else if !company.logo.isEmpty, let image = TokenLogo.image(company.logo) {   // "" found a token's logo (a Shiba Inu)
            if let ink = company.ink {
                Image(nsImage: image).renderingMode(.template).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .foregroundStyle(Color(hex: ink))
            } else {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            }
        } else {
            Text(company.name.prefix(1)).font(.ui(size * 0.5, .bold)).foregroundStyle(.white)
        }
    }
}

private struct CompanyRow: View {
    let company: ModelCompany
    let detail: String
    /// The model in use is this company's.
    let current: Bool
    /// Its ways in are the ones on the right.
    let selected: Bool
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ModelCompanyLogo(company: company)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(company.name).font(.ui(13, .semibold))
                        if company.sealed { PrivateTag() }
                    }
                    // Never cut with «…»: a long model name takes a second line.
                    Text(detail).font(.ui(10)).foregroundStyle(current ? AnyShapeStyle(Brand.accentInk) : AnyShapeStyle(.secondary))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .bold))
                    .foregroundStyle(selected ? .secondary : .tertiary)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(selected ? 0.08 : hover ? 0.05 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}
