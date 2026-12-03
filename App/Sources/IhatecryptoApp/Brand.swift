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

// The brand: colors for both appearances, the fonts, the token logos.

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
    /// Nothing smaller than 11 pt: the owner's rule for anything a person reads (labels, captions, badges, axes;
    /// done.sh's rule 9, picked again 2026-11-19).
    static let minimumSize: CGFloat = 11

    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        let size = max(size, minimumSize)
        return BrandFonts.ready ? .custom("Onest", size: size).weight(weight) : .system(size: size, weight: weight)
    }

    /// The wordmark's face (DynaPuff): only the logo is cartoonish, the interface stays business-like.
    /// A letter or emoji sized to fit a mark (a logo's fallback initial, a ticker drawn on a picture): no 11 pt floor,
    /// it isn't text to read and must stay inside its shape.
    static func mark(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        BrandFonts.ready ? .custom("Onest", size: size).weight(weight) : .system(size: size, weight: weight)
    }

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
    /// Secondary text on the canvas's cards: ≈ 6:1 on white, ≈ 7:1 on a dark card (the system's grey is ≈ 3.9:1 on white).
    static let secondaryInk = Color(light: 0x5B616B, dark: 0xA7ACB6)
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
                .overlay(Text(name.prefix(1).uppercased()).font(.mark(size * 0.45, .bold)))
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
    static let aliases = ["ubtc": "btc", "cbbtc": "btc", "ueth": "eth", "usol": "sol", "usdt0": "usdt"]
}
