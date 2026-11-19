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

// Small pieces of the floating chat: the voice level, the bar that connects a model, the panel's top corners.

/// The voice as bars, the newest on the left: taller the louder, a dot in silence. Heights flow into each other as
/// the row moves right instead of jumping, and the older half fades out.
struct VoiceBars: View {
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
struct ConnectModelBar: View {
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
nonisolated struct TopCorners: Shape {
    let radius: CGFloat
    func path(in r: CGRect) -> Path {
        Path(CGRect(x: r.minX, y: r.minY, width: r.width, height: radius))
            .subtracting(Path(roundedRect: r, cornerRadius: radius, style: .continuous))
    }
}
