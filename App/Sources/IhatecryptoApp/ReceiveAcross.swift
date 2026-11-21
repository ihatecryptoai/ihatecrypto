import CoreImage.CIFilterBuiltins
import IhatecryptoCore
import Ledger
import OneClickKit
import SignerAPI
import SwiftUI
import TradeExecution
import WalletCore

/// A deposit address 1Click opened for money coming from a network ihatecrypto has no wallet on.
struct AcrossDeposit: Equatable {
    let network: String
    let token: String
    let amount: Decimal
    let minimum: Decimal
    let address: String
    /// USDC that lands on Solana for `amount`, as 1Click quoted it.
    let arrives: String
    let until: Date
    /// The wallet's own Bitcoin address, not 1Click's: what arrives stays BTC, with no minimum or deadline.
    var own = false
    /// Where 1Click returns what it can't swap: the sender's own address on the network they send from.
    var refund = ""
    /// The own address's place on the wallet's receive chain (m/84'/0'/0'/0/index): «Show on Ledger» asks the device for it.
    var index: UInt32 = 0
}

extension Workspace {
    /// The wallet's own Bitcoin address, asked of the signer every time (the one a buy pays and the deposit guard binds):
    /// derived there the first time for a phrase wallet added before Bitcoin (one unlock), then kept with the wallet.
    func ownBitcoinAddress() async throws -> String {
        // A Ledger: its own Bitcoin app's account, read once from the device.
        if ledgerActive {
            let account = try await ledgerBitcoinAccount()
            let key = try account.key
            guard let a = try key.receive(0..<1).first else { throw ExecutionError("The Ledger's Bitcoin account gave no address.") }
            if bitcoinAddress != a || bitcoinXpub != key.hex {
                bitcoinAddress = a
                bitcoinXpub = key.hex
                await loadBitcoin()
            }
            return a
        }
        // A key wallet has none: only a recovery phrase makes one.
        guard activeWallet?.kind ?? "phrase" == "phrase" else {
            throw ExecutionError("This wallet has no Bitcoin address of its own: only a recovery phrase makes one.")
        }
        let r = try await SignerClient().send(.bitcoinAddress)
        guard let a = r.bitcoinAddress, AddressCheck.problem(a, network: .bitcoin) == nil else {
            throw ExecutionError(r.error ?? "The signer has no Bitcoin address for this wallet.")
        }
        let xpub = r.bitcoinXpub.flatMap(BitcoinXpub.init(hex:))?.hex
        if bitcoinAddress != a || bitcoinXpub != xpub {
            bitcoinAddress = a
            bitcoinXpub = xpub
            await loadBitcoin()
        }
        return a
    }

    /// «my bitcoin address», «получи 0.01 BTC с биткоина»: the wallet's own bc1q… address on the canvas with its QR. A
    /// wallet without one (a key wallet) gets 1Click's deposit address instead, which lands as USDC on Solana.
    func prepareReceiveBitcoin(_ amount: Decimal?, note: String?) async {
        // The Bitcoin switch off, or no address of its own: as before, 1Click's deposit address, landing as USDC on Solana.
        func across(_ why: String) async {
            if let off = Modules.current.refusal(.receiveAcross(network: "bitcoin", token: "BTC", amount: amount), ru: modulesRussian) { reply(off, note: note); return }
            if let amount { await prepareReceiveAcross("bitcoin", "BTC", amount, note: note); return }
            awaitingAmount = .receiveAcross(network: "bitcoin", token: "BTC", amount: nil)
            reply(why + " " + say("How much BTC will you send from Bitcoin? It lands as USDC on Solana through NEAR Intents.",
                                  "Сколько BTC отправишь из сети Bitcoin? Через NEAR Intents они придут как USDC на Solana."), note: note)
        }
        guard Modules.current.isOn(ModuleNetwork.bitcoin) else {
            await across(say("Bitcoin is off in Settings › Modules.", "Bitcoin выключен в Settings › Modules."))
            return
        }
        // A new address once something arrived at the last one shown: deposits aren't tied together on chain.
        let place: BitcoinPlace
        do { place = try await receiveBitcoinPlace() } catch {
            await across(error.localizedDescription)
            return
        }
        acrossDeposit = AcrossDeposit(network: "bitcoin", token: "BTC", amount: amount ?? 0, minimum: 0, address: place.address, arrives: "",
                                      until: .distantFuture, own: true, index: place.index)
        withAnimation(StudioView.spring) { detail = "receive-across" }
        // One line: the board says how (the owner, 2026-11-19).
        reply(say("Your Bitcoin address is on the canvas.", "Твой биткоин-адрес на холсте."), note: note ?? "Bitcoin")
    }

    /// «receive 50 USDC from Sui»: 1Click's deposit address there, on the canvas with what lands on Solana and until when;
    /// the in-transit row follows it until it lands. Nothing is signed. What 1Click can't swap goes back to `refundTo`, an
    /// address of the sender's on that network: without one the chat asks for it first (`awaitingRefund`).
    func prepareReceiveAcross(_ network: String, _ token: String, _ amount: Decimal, refundTo: String? = nil, note: String?) async {
        guard let wallet = previewWallet else { return }
        let title = AddressCheck.Network(rawValue: network)?.title ?? network
        guard let refundTo else {
            awaitingRefund = .receiveAcross(network: network, token: token, amount: amount)
            let saved = refundCandidates(network).map(\.name)
            let names = saved.isEmpty ? "" : say(" Or a saved name: \(saved.joined(separator: ", ")).", " Или имя из книги: \(saved.joined(separator: ", ")).")
            // An XRP refund carries no destination tag: an exchange wouldn't credit it, so only the person's own wallet there.
            let exchange = network == "xrp" ? say(" Your own wallet, not an exchange: a refund there carries no destination tag.", " Свой кошелёк, не биржа: возврат туда идёт без тега получателя.")
                : say(" An exchange's deposit address on \(title) works too.", " Подойдёт и адрес пополнения на бирже в сети \(title).")
            reply(say("Which \(title) address will you send from? If 1Click can't swap the money, it goes back there.",
                      "С какого адреса в сети \(title) отправишь? Если 1Click не сможет обменять, деньги вернутся туда.") + exchange + names,
                  note: note ?? "NEAR Intents · \(title)")
            return
        }
        do {
            let r = try await executor(wallet).receiveAcross(token, amount: amount, network: network, refundTo: refundTo)
            acrossDeposit = AcrossDeposit(network: network, token: token.uppercased(), amount: amount, minimum: r.minimum, address: r.deposit,
                                          arrives: r.quote.amountOutFormatted, until: Date().addingTimeInterval(3600), refund: refundTo)
            withAnimation(StudioView.spring) { detail = "receive-across" }
            reply(say("Send \(Fmt.num(amount)) \(token.uppercased()) on \(title) to the address on the canvas within an hour: ≈ \(r.quote.amountOutFormatted) USDC lands on Solana. What 1Click can't swap goes back to \(refundTo).",
                      "Отправь \(Fmt.num(amount)) \(token.uppercased()) в сети \(title) на адрес на холсте в течение часа: на Solana придёт ≈ \(r.quote.amountOutFormatted) USDC. Что 1Click не сможет обменять, вернётся на \(refundTo)."),
                  note: note ?? "NEAR Intents · \(title)")
        } catch {
            reply(error.localizedDescription, note: note)
        }
    }

    /// Saved addresses on `network` a refund can go to: no memo (1Click's refund carries none, so an exchange that needs
    /// one wouldn't credit it).
    func refundCandidates(_ network: String) -> [SavedAddress] {
        addressBook.filter { $0.network.rawValue == network && $0.memo.isEmpty }
    }

    /// The reply to «Which address will you send from?»: an address of that network, or a saved name there. nil when the
    /// message is neither (it is then read as a new request).
    func refundAnswer(_ text: String, network: String) -> Result<String, ExecutionError>? {
        Self.refundAnswer(text, network: network, saved: refundCandidates(network))
    }

    nonisolated static func refundAnswer(_ text: String, network: String, saved: [SavedAddress]) -> Result<String, ExecutionError>? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "«»\"'.")))
        if let e = saved.first(where: { $0.name.lowercased() == t.lowercased() }) { return .success(e.address) }
        guard let net = AddressCheck.Network(rawValue: network), !t.contains(" "), t.count >= 25 else { return nil }
        if let problem = AddressCheck.problem(t, network: net) { return .failure(ExecutionError(problem)) }
        return .success(t)
    }
}

/// The address to send to, its QR, what to send (and the least that's taken), what lands on Solana, the deadline, and
/// 1Click's state, asked every 10 s.
struct ReceiveAcrossBoard: View {
    @Environment(Workspace.self) private var ws
    @State private var state = "waiting for your deposit"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let d = ws.acrossDeposit, d.own { own(d) } else if let d = ws.acrossDeposit {
                let title = AddressCheck.Network(rawValue: d.network)?.title ?? d.network
                HStack(spacing: 10) {
                    TokenLogo(name: AddressCheck.Network(rawValue: d.network)?.logo ?? "near", size: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Receive \(Fmt.num(d.amount)) \(d.token) from \(title)").font(.ui(16, .bold))
                        Text("through NEAR Intents · lands as ≈ \(d.arrives) USDC on Solana").font(.ui(10)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { withAnimation(StudioView.spring) { ws.detail = nil } } label: { Image(systemName: "xmark") }.buttonStyle(.hoverIcon)
                }
                HStack(alignment: .top, spacing: 14) {
                    if let qr = Self.qr(d.address) {
                        Image(nsImage: qr).interpolation(.none).resizable().frame(width: 132, height: 132)
                            .padding(6).background(RoundedRectangle(cornerRadius: 10).fill(.white))
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Send \(d.token) on \(title) to").font(.ui(11)).foregroundStyle(.secondary)
                        Text(d.address).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        CopyButton(title: "Copy address", text: d.address, help: "Copy 1Click's deposit address")
                        Text("At least \(Fmt.num(d.minimum, maxFraction: 9)) \(d.token), until \(d.until.formatted(date: .omitted, time: .shortened)). Only \(d.token) on \(title) — anything else sent here is lost.")
                            .font(.ui(10.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Label("1Click · \(state)", systemImage: "arrow.down.circle").font(.ui(11.5))
                Text(Self.refundNote(d.refund)).font(.ui(11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .task(id: ws.acrossDeposit?.address) { await follow() }
    }

    /// The wallet's own Bitcoin address: its QR (a BIP-21 link, the amount in it when one was said), and what the network
    /// has seen arrive since the board opened.
    @ViewBuilder private func own(_ d: AcrossDeposit) -> some View {
        let link = "bitcoin:\(d.address)" + (d.amount > 0 ? "?amount=\(NSDecimalNumber(decimal: d.amount).stringValue)" : "")
        HStack(spacing: 10) {
            TokenLogo(name: "btc", size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(d.amount > 0 ? "Receive \(Fmt.num(d.amount, maxFraction: 8)) BTC" : "Receive BTC").font(.ui(16, .bold))
                Text("your own Bitcoin address · it stays BTC").font(.ui(11)).foregroundStyle(.secondary)
            }
            Spacer()
            Button { withAnimation(StudioView.spring) { ws.detail = nil } } label: { Image(systemName: "xmark") }.buttonStyle(.hoverIcon)
        }
        HStack(alignment: .top, spacing: 14) {
            if let qr = Self.qr(link) {
                Image(nsImage: qr).interpolation(.none).resizable().frame(width: 132, height: 132)
                    .padding(6).background(RoundedRectangle(cornerRadius: 10).fill(.white))
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Send BTC on the Bitcoin network to").font(.ui(11)).foregroundStyle(.secondary)
                // In groups of four, on two even lines, the way wallets show it to compare by eye: wrapped as one word, its last
                // character stood alone. The button copies it whole.
                Text(Self.grouped(d.address)).font(.system(size: 12, design: .monospaced)).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    CopyButton(title: "Copy address", text: d.address, help: "Copy your Bitcoin address")
                    // A Ledger shows it on its own screen: the address to send to is the device's, not only the app's.
                    if ws.ledgerActive {
                        Button {
                            Task {
                                state = "look at your Ledger"
                                do {
                                    let shown = try await ws.showBitcoinOnLedger(d.index)
                                    state = shown == d.address ? "the Ledger shows this same address ✓" : "the Ledger shows another address: don't send here"
                                } catch { state = error.localizedDescription }
                            }
                        } label: { Label("Show on Ledger", systemImage: "checkmark.shield") }
                        .controlSize(.small)
                    }
                }
                Text("Only BTC on the Bitcoin network. A new address after each deposit, all of them yours: any BIP-84 wallet with your phrase shows them.")
                    .font(.ui(11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Label(state, systemImage: "arrow.down.circle").font(.ui(11.5)).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// «bc1q up9c dcxs cv0f 7vc2 js2a\nh33j x5cw jlsx px6e 44»: groups of four, half of them on each line.
    static func grouped(_ address: String) -> String {
        let groups = stride(from: 0, to: address.count, by: 4).map { String(address.dropFirst($0).prefix(4)) }
        let half = (groups.count + 1) / 2
        return groups.prefix(half).joined(separator: " ") + "\n" + groups.dropFirst(half).joined(separator: " ")
    }

    /// The own address's balance every 15 s against the one when the board opened: seen, then confirmed.
    private func followOwn(_ address: String) async {
        state = "watching this address for a deposit"
        guard let start = try? await Esplora.balance(address) else { state = "the Bitcoin network didn't answer: the portfolio shows it when it lands"; return }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(15))
            guard let now = try? await Esplora.balance(address) else { continue }
            if now.confirmed > start.confirmed {
                state = "landed: \(BitcoinAccount.btc(now.confirmed - start.confirmed)) BTC confirmed"
                await ws.loadBitcoin()
                return
            }
            if now.pending > start.pending {
                state = "seen: \(BitcoinAccount.btc(UInt64(now.pending - start.pending))) BTC on its way, waiting for a confirmation"
                await ws.loadBitcoin()
            }
        }
    }

    /// Where a deposit 1Click can't swap goes: back to the sender's own address, said on the board before anything is sent.
    /// It used to land in the wallet's NEAR Intents account, which ihatecrypto can't withdraw from (the 2026-11-18 audit).
    static func refundNote(_ refund: String) -> String {
        "What 1Click can't swap (less than the least amount, after the time above) goes back to the address you send from: \(refund)"
    }

    private func follow() async {
        guard let address = ws.acrossDeposit?.address else { return }
        if ws.acrossDeposit?.own == true { await followOwn(address); return }
        while !Task.isCancelled {
            if let s = try? await OneClick.status(depositAddress: address) {
                state = Executor.oneClickWords[s.status] ?? s.status.lowercased()
                if s.status == "SUCCESS" { state = "done: \(s.amountOutFormatted ?? "?") USDC on Solana"; return }
                if s.isFinal { return }
            }
            try? await Task.sleep(for: .seconds(10))
        }
    }

    static func qr(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let image = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(image, from: image.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: image.extent.width, height: image.extent.height))
    }
}
