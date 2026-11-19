import DeFiKamino
import EVMChain
import Foundation
import IhatecryptoCore
import JupiterSwap
import LLMCatalog
import SwiftUI
import TradeExecution
import WalletCore

/// Which copy this is. The working one is the release, app.ihatecrypto.mac. Anything else — «ihatecrypto Dev»
/// (app.ihatecrypto.mac.dev, what build-app.sh makes) or a `swift run` — is a development copy that runs beside it and
/// shares nothing with it: the bundle id gives it its own settings, model logins and signer Keychain group (so its own
/// wallets), and from here its own data folder, debug port and Keep running agent.
enum Flavor {
    nonisolated static let id = Bundle.main.bundleIdentifier ?? "app.ihatecrypto.mac.dev"
    nonisolated static let dev = id != "app.ihatecrypto.mac"
    /// The Metal experiment (`build-app.sh` with IHATECRYPTO_COPY=Metal): a third copy beside Dev and the working one.
    nonisolated static let metal = id == "app.ihatecrypto.mac.metal"
    /// Application Support/ihatecrypto, ihatecrypto-dev or ihatecrypto-metal.
    nonisolated static let folder = metal ? "ihatecrypto-metal" : dev ? "ihatecrypto-dev" : "ihatecrypto"
    /// What the rail, Dock and menu bar call a copy that isn't the working one.
    nonisolated static let tag = metal ? "METAL" : "DEV"
}

/// Owner-only JSON files in Application Support/ihatecrypto (`Flavor.folder`).
///
/// A chat reply changes activity.json and canvases.json several times in one go: each file is encoded once, half a
/// second after the first change, and encoded and written off the main thread. On main the two (≈ 1.3 MB) took tens of
/// milliseconds a save, two to four times a message, right as the reply animated in. The saved types are `nonisolated`
/// for that: a main-actor type's Codable conformance can't run elsewhere.
enum LocalStore {
    /// Encodes and writes go one at a time, in order.
    private static let queue = DispatchQueue(label: "app.ihatecrypto.localstore")
    /// Values saved meanwhile, by file: only the last one of each is encoded.
    private static var pending: [String: @Sendable () -> Data?] = [:]
    /// The bytes each file last got: an unchanged value isn't written again. Touched on `queue` only.
    nonisolated(unsafe) private static var written: [String: Data] = [:]

    nonisolated static func url(_ name: String) -> URL {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: Flavor.folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: name)
    }

    static func load<T: Decodable>(_ name: String) -> T? {
        // A save still on its way would be read stale (flows.json is read, added to and saved).
        flush()
        let file = url(name)
        guard let data = try? Data(contentsOf: file) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do { return try decoder.decode(T.self, from: data) } catch {
            // Written by a newer build or damaged: put aside, or the next save writes an empty list over the user's
            // canvases, history or addresses. «canvases.json.unreadable-2026-10-03T104809» can be read back by hand.
            let aside = URL(fileURLWithPath: file.path + ".unreadable-"
                + Date().formatted(.iso8601.year().month().day().dateSeparator(.dash).time(includingFractionalSeconds: false).timeSeparator(.omitted)))
            try? FileManager.default.moveItem(at: file, to: aside)
            FileHandle.standardError.write(Data("ihatecrypto: \(name) couldn't be read (\(error)); kept as \(aside.lastPathComponent)\n".utf8))
            return nil
        }
    }

    /// A file gone for good (a removed wallet's): what still waits to be written goes first, so it can't come back.
    static func remove(_ name: String) {
        flush()
        queue.sync { written[name] = nil }
        try? FileManager.default.removeItem(at: url(name))
    }

    static func save<T: Encodable & Sendable>(_ value: T, _ name: String) {
        if pending.isEmpty { Task { try? await Task.sleep(for: .milliseconds(500)); writePending() } }
        pending[name] = {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            return try? encoder.encode(value)
        }
    }

    /// Hands what was saved to the queue, which encodes and writes it.
    private static func writePending() {
        let jobs = pending
        pending = [:]
        guard !jobs.isEmpty else { return }
        queue.async {
            for (name, encode) in jobs {
                guard let data = encode(), written[name] != data else { continue }
                let file = url(name)
                if !FileManager.default.fileExists(atPath: file.path) {
                    FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
                }
                // Not on disk (a full disk): the same value saved again has to be written, not skipped as unchanged.
                do { try data.write(to: file, options: .atomic); written[name] = data } catch { written[name] = nil }
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            }
        }
    }

    /// Everything saved so far is on disk when this returns: at quit, and before a read.
    static func flush() {
        writePending()
        queue.sync {}
    }
}

/// One canvas: its chat, its plan, the model it was talked through and the bubbles last on it.
/// Kept on this Mac (canvases.json, owner-only); the canvas open at quit opens again at launch.
nonisolated struct CanvasSession: Codable, Identifiable, Equatable {
    var id = UUID()
    var updated = Date()
    var title = ""
    var providerID: String
    var model: String
    var messages: [Message]
    var intent: TradeIntent
    /// The plan was carried out: the canvas shows the position, not a new trade.
    var executed = false
    var bubbles: [ActivityBubble] = []
    /// The user's own name for it; wins over the title ihatecrypto keeps updating. Optional, so older files still load.
    var name: String?
    /// The folder it sits in, by name; nil = no folder. A folder exists while a canvas is in it.
    var folder: String?
    /// The money move on its board was carried out: when, and whether it went through.
    var outcome: CanvasOutcome?
    /// Moves already carried out on this canvas before the one on its board, oldest first: a canvas can hold
    /// several steps in a row («out of Jupiter», then «out of Kamino»). Optional, so older files still load.
    var earlier: [DoneBoard]?
    /// When the board was last live.
    var boardAt: Date?
    /// The chart on it, candles included: reopened, it shows this snapshot until Refresh.
    var chart: ChartState?
    /// When it was pinned to the top of the list; nil = not pinned. Pinned ones keep the order they were pinned in.
    var pinnedAt: Date?
    /// A note written from the chat («запиши в папку ideas: …»): shown as a card on this canvas.
    var note: String?
    /// The notes written to it after the first, oldest first: a card each.
    var moreNotes: [String]?
    var notes: [String] { (note.map { [$0] } ?? []) + (moreNotes ?? []) }

    /// Picked from the icon library (the row's «Change icon…»); nil = the sign of what the canvas holds.
    var icon: AddressIcon?
    /// A scheduled item's own canvas («task:<id>», «buy:SOL», «perp:BTC»): its card shows on it, like a chat's board.
    var schedule: String?
    /// What its chat filled of the model's window and what its answers cost, as of its last message (ContextMeter.swift).
    var meter: ContextMeter?
    /// The skills loaded on it (Workspace.activeSkills).
    var skills: [String]?
    var displayTitle: String { name ?? (title.isEmpty ? "Canvas" : title) }
}

/// A money move carried out from a canvas.
nonisolated struct CanvasOutcome: Codable, Equatable {
    var at: Date
    var ok: Bool
    /// Not ok, but not failed either: sent with no outcome back (Execution.swift unsettled); never offered again.
    var unknown: Bool?
}

/// A finished move kept on its canvas once the next one begins.
nonisolated struct DoneBoard: Codable, Equatable {
    var title: String
    var bubbles: [ActivityBubble]
    var outcome: CanvasOutcome
}

extension Workspace {
    /// Keeps the open canvas: after every message and reply, and at quit. An empty canvas (no message, nothing
    /// on the board) is not kept.
    func saveCanvas() {
        guard messages.contains(where: \.fromUser) || canvasBubbles() != nil else { return }
        let old = canvases.first { $0.id == canvasID }
        var c = old ?? CanvasSession(providerID: providerID, model: model, messages: [], intent: intent, folder: newCanvasFolder)
        c.providerID = providerID
        c.model = model
        c.messages = messages
        c.intent = intent
        c.executed = executed != nil && executed == intent
        c.chart = chart
        c.meter = meter == ContextMeter() ? nil : meter
        c.skills = activeSkills.isEmpty ? nil : activeSkills
        if let board = canvasBubbles() {
            // A new move after a finished one: the finished one stays on the canvas, above it.
            if let done = old?.outcome, let old, finishedAction?.outcome != done {
                c.earlier = (c.earlier ?? []) + [DoneBoard(title: old.title, bubbles: old.bubbles, outcome: done)]
            }
            c.title = board.title
            c.bubbles = board.bubbles
            c.outcome = finishedAction?.outcome
            c.boardAt = Date()
            savedBoard = nil
        } else if c.title.isEmpty, let first = messages.first(where: \.fromUser)?.text {
            c.title = first.count > 48 ? String(first.prefix(48)) + "…" : first
        }
        // The list is ordered by what the user did on a canvas: opening it, or prices moving on its board, doesn't lift it.
        if old.map({ $0.messages != c.messages || $0.intent != c.intent || $0.providerID != c.providerID || $0.model != c.model
                     || $0.title != c.title || $0.outcome != c.outcome }) ?? true {
            c.updated = Date()
        }
        // Nothing new but the board's time (a reply saves, then the message's end saves again): `canvases` is left
        // alone, so what reads it doesn't redraw and the file isn't written.
        var unchanged = c
        unchanged.boardAt = old?.boardAt
        if unchanged == old { return }
        canvasID = c.id
        if let i = canvases.firstIndex(where: { $0.id == c.id }) { canvases[i] = c } else { canvases.append(c) }
    }

    /// Another canvas may open: nothing is being answered or carried out. A move saves its outcome, title, replies and
    /// «Try again» to the canvas open when it ends, so that canvas can't change under it.
    var canSwitchCanvas: Bool { !busy && !executing && !moveRunning }

    func openCanvas(_ c: CanvasSession) {
        // The open canvas clicked again: its board back as it was kept, when nothing on it runs or waits for Confirm —
        // its boards closed had left it bare and the click did nothing («при повторном нажатии на этот канвас ничего
        // не происходит»).
        if c.id == canvasID {
            guard canSwitchCanvas, pendingAction == nil, pendingAllocation == nil, awaitingAmount == nil else { return }
            saveCanvas()
            if let kept = canvases.first(where: { $0.id == c.id }) { load(kept) }
            return
        }
        guard canSwitchCanvas else { return }
        saveCanvas()
        load(c)
        Task { await refreshQuote() }
    }

    func newCanvas() {
        guard canSwitchCanvas else { return }
        saveCanvas()
        clearCanvas()
        canvasID = nil
        messages = Array(messages.prefix(1))
        intent = TradeIntent()
        executed = nil
    }

    /// An empty name gives the canvas back its automatic title.
    func setCanvasIcon(_ id: UUID, _ icon: AddressIcon?) {
        guard let i = canvases.firstIndex(where: { $0.id == id }) else { return }
        canvases[i].icon = icon
    }

    func renameCanvas(_ id: UUID, to name: String) {
        guard let i = canvases.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        canvases[i].name = trimmed.isEmpty ? nil : String(trimmed.prefix(80))
    }

    /// A fresh canvas that goes into `folder` as soon as it's kept.
    func newCanvas(in folder: String) {
        guard canSwitchCanvas else { return }
        newCanvas()
        newCanvasFolder = folder
    }

    /// nil takes it out of its folder. Both folders stay in the list, even emptied.
    func moveCanvas(_ id: UUID, to folder: String?) {
        guard let i = canvases.firstIndex(where: { $0.id == id }) else { return }
        let to = folder.flatMap(Self.folderName)
        for f in [canvases[i].folder, to].compactMap({ $0 }) where !folders.contains(f) { folders.append(f) }
        canvases[i].folder = to
    }

    /// «save this canvas to folder X» moves the open canvas there; «write to folder X: …» keeps the text there as a note: a
    /// card on a canvas of its own, titled by it. Written on a new canvas, that canvas becomes the note; otherwise the open
    /// canvas stays open and shows the card with «Open». The next note to the same folder from there is one more card on
    /// that note canvas, not a canvas of its own. A new folder name makes the folder.
    func folderCommand(_ command: FolderCommand, note: String? = nil) {
        // A typo of a folder that's there is that folder, not a new one beside it (route-check: «Resarch» made one).
        let command: FolderCommand = switch command {
        case .save(let f): .save(folder: FolderCommand.existing(f, among: canvasFolders) ?? f)
        case .note(let f, let text): .note(folder: FolderCommand.existing(f, among: canvasFolders) ?? f, text: text)
        }
        switch command {
        case .save(let folder):
            saveCanvas()
            guard let id = canvasID else {
                newCanvasFolder = folder
                createFolder(folder)
                reply(say("This canvas goes to «\(folder)» as soon as it has something on it.", "Холст попадёт в «\(folder)», как только на нём что-то появится."), note: note)
                return
            }
            moveCanvas(id, to: folder)
            reply(say("Saved this canvas to «\(folder)».", "Сохранил этот холст в папку «\(folder)»."), note: note)
        case .note(let folder, let text):
            createFolder(folder)
            let title = text.count > 48 ? String(text.prefix(48)) + "…" : text
            // This canvas is a note in that folder, or shows one: the note joins it as one more card.
            if let i = canvases.firstIndex(where: { c in c.note != nil && c.folder == folder && (c.id == canvasID || c.id == noteCard?.canvas) }) {
                canvases[i].moreNotes = (canvases[i].moreNotes ?? []) + [text]
                canvases[i].updated = Date()
                noteCard = NoteCard(canvas: canvases[i].id, folder: folder, texts: canvases[i].notes)
            } else if canvasID == nil, messages.filter(\.fromUser).count <= 1 {
                // A new canvas with only this message: it becomes the note, keeping the chat that wrote it.
                newCanvasFolder = folder
                saveCanvas()
                if let id = canvasID, let i = canvases.firstIndex(where: { $0.id == id }) {
                    canvases[i].note = text
                    canvases[i].title = title
                    noteCard = NoteCard(canvas: id, folder: folder, texts: [text])
                }
            } else {
                // Only the greeting, as on every canvas: the note is its card, not a message.
                var c = CanvasSession(providerID: providerID, model: model, messages: Array(messages.prefix(1)), intent: TradeIntent(), folder: folder)
                c.title = title
                c.note = text
                canvases.insert(c, at: 0)
                noteCard = NoteCard(canvas: c.id, folder: folder, texts: [text])
            }
            reply(say("Saved the note to «\(folder)» — it's on the canvas.", "Записал заметку в «\(folder)» — она на холсте."), note: note)
        }
    }

    /// An empty name makes nothing.
    func createFolder(_ name: String) {
        if let f = Self.folderName(name), !folders.contains(f) { folders.append(f) }
    }

    /// Its canvases go with it; merging into a folder of that name if one exists.
    func renameFolder(_ old: String, to name: String) {
        guard let new = Self.folderName(name), new != old else { return }
        for i in canvases.indices where canvases[i].folder == old { canvases[i].folder = new }
        folders = folders.filter { $0 != old && $0 != new } + [new]
        if let icon = folderIcons.removeValue(forKey: old), folderIcons[new] == nil { folderIcons[new] = icon }
        if newCanvasFolder == old { newCanvasFolder = new }
    }

    /// The folder goes; its canvases stay, out of any folder.
    func deleteFolder(_ name: String) {
        for i in canvases.indices where canvases[i].folder == name { canvases[i].folder = nil }
        folders.removeAll { $0 == name }
        folderIcons[name] = nil
        if newCanvasFolder == name { newCanvasFolder = nil }
    }

    private static func folderName(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : String(trimmed.prefix(40))
    }

    /// At most this many canvases stay pinned to the top of the list.
    static let maxPinned = 5

    /// Pinning past the limit does nothing; the menu says to unpin one first.
    func pinCanvas(_ id: UUID, _ on: Bool) {
        guard let i = canvases.firstIndex(where: { $0.id == id }),
              !on || canvases.filter({ $0.pinnedAt != nil }).count < Self.maxPinned else { return }
        canvases[i].pinnedAt = on ? Date() : nil
    }

    var canvasFolders: [String] { Array(Set(folders + canvases.compactMap(\.folder))).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }

    func deleteCanvas(_ id: UUID) {
        // The open one only when another can take its place: an answer still being written would save it back.
        if id == canvasID {
            guard canSwitchCanvas else { return }
            newCanvas()
        }
        canvases.removeAll { $0.id == id }
        // A price alert that waited to prepare its plan goes with it.
        alerts.removeAll { $0.plan == id }
    }

    /// The canvas that was open last time (else the one worked on last).
    func restoreLastCanvas() {
        let open = UserDefaults.standard.string(forKey: "openCanvas").flatMap(UUID.init(uuidString:))
        if let last = canvases.first(where: { $0.id == open }) ?? canvases.max(by: { $0.updated < $1.updated }) { load(last) }
    }

    private func load(_ c: CanvasSession) {
        clearCanvas()
        canvasID = c.id
        // A note is a card on the canvas. One written before 2026-10-01 was kept as the only message of a canvas in a folder.
        let oldNote = c.note == nil && c.folder != nil && c.messages.count == 1 && c.messages[0].fromUser ? c.messages[0].text : nil
        messages = oldNote == nil ? c.messages : Array(messages.prefix(1))
        let notes = oldNote.map { [$0] } ?? c.notes
        noteCard = notes.isEmpty ? nil : NoteCard(canvas: c.id, folder: c.folder, texts: notes)
        intent = c.intent
        executed = c.executed ? c.intent : nil
        meter = c.meter ?? ContextMeter()
        activeSkills = c.skills ?? []
        // The last reply's cards, nothing said after them and none picked, are live again: after a relaunch they stayed
        // drawn but faded and dead (the owner: «почему эти пункты блеклые»). Addresses the lookups had found aren't kept,
        // so a card naming one is checked against the user's own words only — refused rather than trusted.
        if let last = messages.last, !last.fromUser, last.picked == nil, let options = last.options, !options.isEmpty {
            nextSteps = NextSteps(options: options, userText: Message.lastTyped(messages), found: [], message: last.id)
        }
        if LLMCatalog.provider(id: c.providerID) != nil {
            providerID = c.providerID
            modelChoices[c.providerID] = c.model
        }
        // A chart comes back as the chart itself, from its snapshot; one saved before snapshots is loaded fresh.
        chart = c.chart ?? c.bubbles.first { $0.label.hasPrefix("Chart ·") && !$0.asset.isEmpty }.map { b in
            ChartState(coin: b.asset, range: ChartCommand.Range.allCases.first { b.label.hasSuffix($0.title) } ?? .day)
        }
        savedBoard = c.bubbles.isEmpty || chart != nil ? nil : c
        // A coin's chart opened from its row comes back where it opened, in the token cards' place.
        if chart?.network != nil { detail = "chart" }
        // A snapshot older than a few minutes is loaded again, its old candles shown until the new ones land: a canvas from
        // Oct 15 reopened on Oct 19 showed NEAR at $5.24 «today», and the model read it so, at $4.94 live.
        if let ch = chart, ch.candles.isEmpty || ch.stale { Task { await openChart(ch.coin, range: ch.range) } }
        // Back on a canvas whose move was waiting for Confirm: it waits again (its numbers are live on the card).
        if let parked = parkedPending.removeValue(forKey: c.id), Date().timeIntervalSince(parked.at) < 15 * 60 {
            pendingAction = parked.action
            pendingText = parked.text
            savedBoard = nil
        }
    }

    /// What belongs to one canvas only: boards, waiting confirmations, the draft.
    private func clearCanvas() {
        if let pendingAction, let canvasID { parkedPending[canvasID] = (pendingAction, pendingText, Date()) }
        newCanvasFolder = nil
        meter = ContextMeter()
        activeSkills = []
        takeChoices = nil
        nextSteps = nil
        yieldOptions = nil
        allocationPreview = nil
        pendingAllocation = nil
        pendingAction = nil
        pendingText = nil
        // «How much SOL into Kamino?» was asked here: a bare number on the next canvas answers something else.
        awaitingAmount = nil
        finishedAction = nil
        planReview = nil
        savedBoard = nil
        noteCard = nil
        chart = nil
        currentActivity = nil
        draft = ""
        // What the rail opened belongs to the canvas it was opened on; the next one starts clean, scrolled to its start at
        // the zoom the user set (zooming is theirs: the buttons and the pinch, never a canvas switch).
        detail = nil
        tokenCard = nil
        showReceive = false
        showMovers = false
        serviceAnswer = nil
        showAlerts = false
        showHistory = false
        showFavorites = false
        showSchedule = false
        UserDefaults.standard.set("plan", forKey: "canvasMode")
        if !keepViewport { NotificationCenter.default.post(name: .canvasFit, object: "home") }
    }
}

/// A canvas opened again whose board isn't a live plan: its bubbles as they were.
struct SavedBoard: View {
    @Environment(Workspace.self) private var ws
    let canvas: CanvasSession

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let o = canvas.outcome {
                HStack(spacing: 12) {
                    Label("\(o.ok ? "Executed" : o.unknown == true ? "Sent, status unknown" : "Failed") · \(Fmt.date(o.at))", systemImage: o.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .font(.ui(13, .semibold)).foregroundStyle(o.ok ? Brand.profit : Brand.loss)
                    // The same move again: a fresh card with new quotes, waiting for Confirm like the first time. What the
                    // failed run already did stays done (USDC it bridged waits on that network; the chat said so).
                    if !o.ok, let retry = ws.retryCommand, retry.canvas == canvas.id {
                        Button { Task { await ws.handleWallet(retry.command) } } label: {
                            Label("Try again", systemImage: "arrow.clockwise").font(.ui(12, .semibold))
                        }
                        .buttonStyle(.bordered).controlSize(.small)
                        .help("Lays the same move out again with fresh quotes; nothing moves until you Confirm. What the failed run already did stays done.")
                    }
                }
            } else {
                // Its Refresh is at the header's top right, where a live board has Cancel and Confirm.
                Label("As it was · \(Fmt.date(canvas.boardAt ?? canvas.updated))", systemImage: "clock.arrow.circlepath")
                    .font(.ui(10)).foregroundStyle(.secondary)
            }
            if !canvas.bubbles.isEmpty, let steps = ActivityBubble.route(canvas.bubbles) {
                RouteCards(steps: steps, outcome: canvas.outcome?.ok, asItWas: canvas.outcome == nil)
                if let answer = canvas.bubbles.last?.answer { ServiceAnswerBoard(answer: answer, closable: false) }
            } else {
                LazyVGrid(columns: [GridItem(.fixed(220), alignment: .top), GridItem(.fixed(220), alignment: .top)], alignment: .leading, spacing: 14) {
                    ForEach(canvas.bubbles, id: \.self) { HistoryBubble(bubble: $0) }
                }
            }
        }
        // It leaves at once: the board taking its place (the running one) is already drawn, and a removal caught in
        // someone's repeating animation would keep both on screen.
        .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.96, anchor: .topLeading)), removal: .identity))
    }
}

extension Workspace {
    /// Why a plan can't go, in a few words for its status and a sentence for the chat. nil when nothing stops it (or a
    /// detail is still missing: that has its own «By the book»).
    /// The plan's loss at the stop is past the risk-per-trade limit.
    var overRiskLimit: Bool {
        guard let s = evaluation.sizing, let equity, equity > 0 else { return false }
        return s.lossAtStopUSD / equity * 100 > policy.maxRiskPct
    }

    var planBlocker: (short: String, sentence: String)? {
        guard intent != TradeIntent(), !managesPosition, missingDetails == nil else { return nil }
        let b = blocks, e = evaluation
        if let s = e.sizing, s.notional < 10, e.problem != nil {
            return (say("order under the $10 minimum", "ордер меньше $10"),
                    say("The order is \(Fmt.usd(s.notional)), under Hyperliquid’s $10 minimum.", "Ордер \(Fmt.usd(s.notional)) — меньше минимума Hyperliquid $10."))
        }
        if let p = e.problem { return (say("the position can’t be placed", "позицию не выставить"), p) }
        if let source = b.first(where: { $0.id == "source" }), source.status == .blocked, let short = source.lines.last?.dropLast() {
            let place = fundingNet?.name ?? "Solana"
            return (say("not enough USDC", "не хватает USDC"), say("\(short) on \(place).", "\(short.replacingOccurrences(of: "Short by", with: "Не хватает")) на \(place)."))
        }
        if policy.limitMode == .block, overRiskLimit, let s = e.sizing, let equity {
            return (say("risk over the \(Fmt.pct(policy.maxRiskPct)) limit", "риск выше лимита \(Fmt.pct(policy.maxRiskPct))"),
                    say("At the stop \(Fmt.usd(s.lossAtStopUSD)) is lost, over the limit of \(Fmt.pct(policy.maxRiskPct)) of capital (\(Fmt.usd(equity * policy.maxRiskPct / 100))).",
                        "На стопе теряется \(Fmt.usd(s.lossAtStopUSD)) — больше лимита \(Fmt.pct(policy.maxRiskPct)) капитала (\(Fmt.usd(equity * policy.maxRiskPct / 100)))."))
        }
        guard let stopped = b.first(where: { $0.status == .blocked }) else { return nil }
        let line = stopped.lines.first { $0.hasPrefix("✗") }.map { String($0.dropFirst(2)) } ?? stopped.lines.first ?? stopped.title
        return (say("a rule stops it", "его стопорит правило"), line)
    }

    /// For a plan the rules stop: the one change that passes every rule, the $10 minimum and the money (Plan.fix), as a
    /// card or button says it.
    var planFix: (title: String, detail: String, command: String)? {
        guard planBlocker != nil, let m = market else { return nil }
        // ponytail: the richest source (Solana or an EVM network the plan can bridge from) less a bridge-fee cushion, plus
        // what is free on Hyperliquid; the confirm step re-quotes exactly.
        let richest = ([solana?.usdc] + EVMNetwork.searched.map { usdc(on: $0.key) }).compactMap { $0 }.max() ?? 0
        let available = max(0, richest - Decimal(string: "0.1")!) + (hl.map { $0.withdrawable + (m.dex.flatMap { dexBalances[$0]?.withdrawable } ?? 0) } ?? 0)
        let key = FixKey(intent: intent, market: m, equity: equity, policy: policy,
                         openRisk: HyperliquidAccount.riskAtStops(positions: positions, orders: orders, spot: shortsCovered), available: available)
        if fixMemo?.key != key { fixMemo = (key, Plan.fix(key.intent, market: m, equity: key.equity, policy: key.policy, openRisk: key.openRisk, available: available)) }
        guard let f = fixMemo?.fix else { return nil }
        // Said as what changes in the trade, not as a sum: «Risk $0.33» read like something to pay.
        let s = f.sizing, now = evaluation.sizing
        let title = f.command.hasSuffix("USDC")
            ? say("Put \(f.command) in the trade", "Вложить \(f.command) в сделку")
            : (now.map { s.notional > $0.notional } ?? true)
                ? say("Raise the order to \(Fmt.usd(s.notional))", "Поднять ордер до \(Fmt.usd(s.notional))")
                : say("Cut the order to \(Fmt.usd(s.notional))", "Уменьшить ордер до \(Fmt.usd(s.notional))")
        let was = now.map { " " + say("instead of", "вместо") + " −\(Fmt.usd($0.lossAtStopUSD))" } ?? ""
        return (title, say("At the stop −\(Fmt.usd(s.lossAtStopUSD))\(was), margin \(Fmt.usd(s.margin)) — passes every rule.",
                           "На стопе −\(Fmt.usd(s.lossAtStopUSD))\(was), маржа \(Fmt.usd(s.margin)) — проходит все правила."), f.command)
    }
}

struct QuoteRun: Equatable { let command: WalletCommand; let round: Int }

/// Confirm and Cancel under a board waiting for «do it»: the same path as typing «do it» or «cancel» in the chat,
/// so the signer, the guard and Jev see exactly what they would. A priced swap's Confirm holds 15 s after its quote,
/// then turns into Refresh (Workspace.quoteState).
struct PendingButtons: View {
    @Environment(Workspace.self) private var ws
    var confirm = "Confirm"

    var body: some View {
        // Cancel first, Confirm last: the macOS order, and at a board's top right Confirm sits at the corner.
        HStack(spacing: 8) {
            Button("Cancel") { Task { await ws.send("cancel") } }
                .buttonStyle(.bordered).controlSize(.large)
            // Once a second only while a quote counts down: otherwise nothing on it changes with the time, and each tick
            // redraws the window.
            if case .fresh = ws.quoteState(at: Date()) {
                TimelineView(.periodic(from: .now, by: 1)) { context in confirmButton(ws.quoteState(at: context.date)) }
            } else {
                confirmButton(ws.quoteState(at: Date()))
            }
        }
        // Whole, always: beside a long title it's the title that wraps («Confi…» was cut, 2026-10-14).
        .fixedSize()
        .disabled(ws.busy)
    }

    @ViewBuilder private func confirmButton(_ state: Workspace.QuoteState) -> some View {
        switch state {
        case .stale:
            Button { ws.requoteSwap() } label: {
                Label("Refresh", systemImage: "arrow.clockwise").font(.ui(13, .semibold)).padding(.horizontal, 6)
            }
            .buttonStyle(.borderedProminent).controlSize(.large).help("The price is over 15 seconds old: ask for it again")
        case .quoting:
            Label("Quoting…", systemImage: "hourglass").font(.ui(13, .semibold)).padding(.horizontal, 6)
                .foregroundStyle(.secondary).frame(height: 28)
        case .fresh(let left):
            Button { Task { await ws.pressConfirm() } } label: {
                Label("\(confirm) · \(left)", systemImage: Presence.signIcon).font(.ui(13, .semibold)).monospacedDigit().padding(.horizontal, 6)
            }
            .buttonStyle(.borderedProminent).controlSize(.large).accessibilityLabel(confirm)
        case .none:
            Button { Task { await ws.pressConfirm() } } label: {
                Label(confirm, systemImage: Presence.signIcon).font(.ui(13, .semibold)).padding(.horizontal, 6)
            }
            .buttonStyle(.borderedProminent).controlSize(.large)
        }
    }
}

/// What the steps before one in a chain do to a network's dollars: `by` more of them (or fewer), `unpriced` when one
/// of those steps brings an amount no price tells, `counted` when any of them touches them at all (a sale and a buy
/// may come to nothing more, and the figure is an estimate all the same).
struct DollarsAhead {
    var by: Decimal = 0
    var unpriced = false
    var counted = false
}

/// What the steps of a chain do, one after another, to each network's dollars (Workspace.chainCards): a later step
/// that moves «all» of them is drawn by the balance it will find, not today's (the owner, 2026-11-14: five sales into
/// USDG, then «move all USDG», drawn as the USDG held before any of them).
/// ponytail: today's prices, no fee or slippage taken off (the card says «≈», or «≥» when a token has no price); a buy
/// or a deposit its own network can't pay takes the rest from Solana or another network, and that payer isn't taken
/// off; a paid request, a contract call and a repay of «all» aren't counted.
@MainActor struct ChainDollars {
    /// What the steps counted add to a network's dollars (or take off them).
    private(set) var ahead: [String: Decimal] = [:]
    /// The networks where a step counted brings dollars no price tells (a sale of a token without one).
    private(set) var unpriced = Set<String>()
    /// The networks where a step counted sells or sends away the network's own coin, all of it or down to under twice
    /// the gas floor. What's left may be less than the next step there needs, and then that step brings gas with half
    /// a dollar from Solana: a buy or a deposit there is drawn by today's balance, not as paid by the sale (`paying`).
    private(set) var gasSold = Set<String>()
    /// `ahead` for a buy or a deposit: without the networks in `gasSold`.
    var paying: [String: Decimal] { ahead.filter { !gasSold.contains($0.key) } }
    /// What the steps counted already sold of each token: one sold twice isn't counted twice.
    private var sold: [String: Decimal] = [:]
    /// A network's dollars as last read.
    let usdc: (String) -> Decimal?
    /// What the wallet holds of a token (a ticker or a contract) on a network, with its price where one is known. `id`:
    /// the token whichever way it was named (its contract), so one sold by ticker and then by contract is one token.
    let held: (_ token: String, _ place: String) -> (id: String, held: Decimal, price: Decimal?)?
    /// The network a saved address is on, for a transfer to it that names none.
    let sendsOn: (_ name: String) -> String?

    init(usdc: @escaping (String) -> Decimal?, held: @escaping (_ token: String, _ place: String) -> (id: String, held: Decimal, price: Decimal?)?,
         sendsOn: @escaping (_ name: String) -> String? = { _ in nil }) {
        self.usdc = usdc
        self.held = held
        self.sendsOn = sendsOn
    }

    /// A network's dollars as the steps counted leave them: nil when its balance isn't read.
    func there(_ place: String) -> Decimal? { usdc(place).map { max(0, $0 + (ahead[place] ?? 0)) } }

    /// `quote`: what the step's own card says it brings, for the one that waits: that figure, not an estimate beside it.
    mutating func count(_ c: WalletCommand, quote: Decimal? = nil) {
        let sent: Decimal?? = switch c {
        case .bridge(_, _, let a), .cctp(_, _, let a), .intents(_, _, let a), .evmToSolana(_, let a), .solanaTo(_, let a), .baseToSolana(let a),
             .arbitrumToSolana(let a), .robinhoodToSolana(let a), .withdrawToSolana(let a): a
        default: nil
        }
        // A move: its amount, never more than will be there (unless a step before brings dollars no price tells), or
        // all of it, as the steps before leave it.
        if let sent, let from = Workspace.source(c),
           let moved = sent.map({ a in unpriced.contains(from) ? a : min(a, there(from) ?? a) }) ?? there(from) {
            // Circle's burn lands as its mint (the move waits for it), like a bridge's deposit.
            let to: String? = if case .cctp(_, let to, _) = c { to } else { Workspace.arrives(c) }
            ahead[from, default: 0] -= moved
            if let to { ahead[to, default: 0] += moved }
            // «All» of dollars no price tells leaves none behind and is no exact figure where it lands either.
            if sent == nil, unpriced.remove(from) != nil, let to { unpriced.insert(to) }
        } else if let spent = Workspace.solanaUSDC(c) {
            ahead["solana", default: 0] -= spent
        } else if let place = Workspace.spends(c), place != "solana", let asked = c.editableAmount {
            // A buy or a deposit on a network. One that names where its money comes from spends there. Else the network's
            // own dollars pay first: a deposit or a stock takes what is there and brings only the rest
            // (Executor.ensureEVM), a token is bought there only when the network holds it all (WalletCommand.buyOn).
            // After a sale no price tells, it is taken off whole: the «≥» stays true whoever pays.
            let have = there(place) ?? 0
            let (payer, spent): (String, Decimal) = switch c {
            case .buyOn(_, _, _, let from?): (from, asked)
            case _ where unpriced.contains(place): (place, asked)
            case .buyOn: (place, have >= asked ? asked : 0)
            default: (place, min(asked, have))
            }
            if spent > 0 { ahead[payer, default: 0] -= spent }
        }
        switch c {
        case .swapOn(let place, let coin, _, let amount), .sellOn(let place, let coin, let amount, _), .crossSwap(let coin, let place, _, _, let amount),
             .sendToken(_, let coin, let amount, let place?):
            // «All» keeps only that sale's own fees. An amount leaves the rest: enough at twice the network's floor.
            if let net = EVMNetwork.named(place), net.gasFloor > 0, coin.uppercased() == net.gasCoin.uppercased(),
               amount.map({ (held(coin, place)?.held ?? 0) - $0 < Decimal(net.gasFloor) / 1_000_000_000_000_000_000 * 2 }) ?? true {
                gasSold.insert(place)
            }
        default: break
        }
        // What a sale into a network's dollar brings there, and what a swap out of it takes. Dollars out of a vault or
        // a loan, and dollars sent away: «all» out of a vault is an amount this doesn't know, «at least» from there on.
        switch c {
        case .lendWithdraw("USDC", let a), .kamino(deposit: false, symbol: "USDC", amount: let a), .aave(deposit: false, amount: let a, network: _),
             .morpho(deposit: false, amount: let a, network: _):
            if let a { ahead["solana", default: 0] += a } else { unpriced.insert("solana") }
        case .aaveBorrow(let a?, let place): ahead[place, default: 0] += a
        case .aaveRepay(let a?, let place): ahead[place, default: 0] -= a
        case .sendTo(let name, let amount, let place): ahead[place ?? sendsOn(name) ?? "solana", default: 0] -= amount
        case .sendToken(let name, let token, let amount, let net):
            let place = net ?? sendsOn(name) ?? "solana"
            if Workspace.isNetworkDollar(token, on: place), let spent = amount ?? there(place) { ahead[place, default: 0] -= spent }
        case .swapOn(let place, let from, let to, let amount):
            if Workspace.isNetworkDollar(to, on: place) { brings(amount, of: from, on: place, to: place, quote: quote) }
            if Workspace.isNetworkDollar(from, on: place), let spent = amount ?? there(place) { ahead[place, default: 0] -= spent }
        case .crossSwap(let from, let place, let to, let at, let amount):
            if Workspace.isNetworkDollar(to, on: at) { brings(amount, of: from, on: place, to: at, quote: quote) }
            if Workspace.isNetworkDollar(from, on: place), let spent = amount ?? there(place) { ahead[place, default: 0] -= spent }
        case .sellStock(let symbol, let amount): brings(amount, of: symbol, on: "robinhood", to: "robinhood", quote: quote)
        // Sold on its network, the dollars stay there or come to Solana.
        case .sellOn(let place, let token, let amount, let keep): brings(amount, of: token, on: place, to: keep ? place : "solana", quote: quote)
        // A ticker the app hasn't looked up has no mint yet: the wallet's token of that ticker.
        case .sell(let asset, let amount):
            let token = asset.mint.isEmpty ? asset.symbol : asset.mint == SpotAsset.bySymbol("SOL").mint ? "SOL" : asset.mint
            brings(amount, of: token, on: "solana", to: "solana", quote: quote)
        default: break
        }
    }

    /// A sale of `amount` of `token` on `place` (nil: all that's left of it) lands its dollars on `network`: at `quote`
    /// when there is one, else at the price last read. Neither: the network's dollars are «at least» from here on.
    private mutating func brings(_ amount: Decimal?, of token: String, on place: String, to network: String, quote: Decimal?) {
        let h = held(token, place), key = place + ":" + (h?.id ?? token).lowercased()
        let selling = h.map { Workspace.selling(amount, held: $0.held, sold: sold[key] ?? 0) }
        if let selling { sold[key, default: 0] += selling }
        if let dollars = quote ?? selling.flatMap({ s in h?.price.map { s * $0 } }) { ahead[network, default: 0] += dollars } else { unpriced.insert(network) }
    }
}

/// A money move's route as the canvas draws it (S10). The steps are data, so the canvas keeps the route after the move
/// and shows it as it was, with Done or Failed and the time.
struct MoveRoute {
    var title: String
    let footer: String
    var steps: [ActivityBubble]
    var warning: String?

    /// A footer counts an approve and what spends it as two transactions; with Settings › Wallet › «One transaction for
    /// approve and swap» on, Touch ID signs them as one (EIP-7702), and the card says so.
    init(title: String, footer: String, steps: [ActivityBubble], warning: String? = nil) {
        self.title = title
        self.footer = Executor.batchesOn && footer.contains("approve")
            ? footer + " With «One transaction for approve and swap» on, the approve and what spends it go out as one transaction under one \(Presence.short)."
            : footer
        self.steps = steps
        self.warning = warning
    }
}

/// A Hyperliquid send's recipient there: a new account keeps 1 USDC of the first transfer to it (Executor.sendUSDC).
enum HLRecipient: String { case checking, open, new, unknown }

/// A route step's color, by place; kept by name, so a saved route draws the same.
nonisolated enum RouteFill: String, Codable, Hashable, Sendable {
    case solana, relay, hyperliquid, hlp, jupiter, kamino, jito, aave, morpho, base, arbitrum, robinhood, near, tempo, hyperevm
    /// A plan's checks and its result: no place of their own, a grey card.
    case check

    /// A place a newer build added reads as a grey card: one unknown card would leave the whole file unreadable.
    init(from decoder: Decoder) throws {
        self = RouteFill(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .check
    }

    @MainActor var color: Color {
        switch self {
        case .solana: Brand.solanaTint
        case .relay: Brand.relay
        case .hyperliquid: Brand.hl
        case .hlp: Brand.hlChip
        case .jupiter: Color(hex: 0x131D27)
        case .kamino: Color(hex: 0x082A56)
        case .jito: Color(hex: 0x1F9D6A)
        case .aave: Color(hex: 0x2B2D3C)
        case .morpho: Color(hex: 0x1D4FC4)
        case .base: Color(hex: 0x0052FF)
        case .arbitrum: Color(hex: 0x213147)
        case .robinhood: Color(hex: 0x3A4A00)
        case .near: Color(hex: 0x10231C)
        case .tempo: Color(hex: 0x111111)
        case .hyperevm: Color(hex: 0x0E2B26)
        case .check: Color(light: 0xF7F7F8, dark: 0x26262B)
        }
    }
    var dark: Bool { self != .solana && self != .check }
}

extension Workspace {
    /// The route of a money move waiting for «do it»: a withdrawal to Solana, USDC into Aave on Base, a stock token,
    /// a way back to Solana, or any move between the user's own places. nil for commands that aren't drawn as one.
    /// `ahead`: for a step of a chain, the USDC the steps before it add to a network (or take off it), see `chainSteps`.
    /// The move's card, with what the research's E-7 and E-8 found on top of its own warning: the user decides, Confirm
    /// stays (variant B, 2026-11-05).
    /// `unpriced`: the networks where a step before brings dollars no price tells (a sale of a token without one).
    func route(_ command: WalletCommand, ahead: [String: Decimal] = [:], unpriced: Set<String> = [], paying: [String: Decimal]? = nil) -> MoveRoute? {
        guard var r = drawnRoute(command, ahead: ahead, unpriced: unpriced, paying: paying ?? ahead).map(Self.withHeld) else { return nil }
        let extra = [Self.delegationWarning(command, foreignDelegates), boughtTokenWarning(command)].compactMap { $0 }
        if !extra.isEmpty { r.warning = ([r.warning].compactMap { $0 } + extra).joined(separator: " ") }
        return r
    }

    /// The EVM network a move leaves money on at this wallet's own address; nil for any other move.
    static func lands(_ c: WalletCommand) -> String? {
        switch c {
        case .bridge(_, let to, _), .cctp(_, let to, _), .usdt(_, let to, _, _), .solanaTo(let to, _): to
        case .buyOn(let n, _, _, _), .swapOn(let n, _, _, _), .gas(let n, _), .crossSwap(_, _, _, let n, _): n
        // Aave's and Morpho's deposits pass through the address and leave their receipt tokens on it; a loan pays out to it.
        case .aave(_, _, let n), .morpho(_, _, let n), .aaveBorrow(_, let n), .aaveCollateral(_, let n), .sellOn(let n, _, _, _): n
        case .buyStock, .sellStock: "robinhood"
        case .sellNear(_, let to?): to
        default: nil
        }
    }

    /// Money a move brings to an address of ours that runs someone else's EIP-7702 contract there (readDelegations).
    static func delegationWarning(_ c: WalletCommand, _ delegates: [String: String]) -> String? {
        guard let net = lands(c), let delegate = delegates[net] else { return nil }
        return "Your \(EVMNetwork.named(net)?.name ?? net) address runs someone else's contract (\(delegate.prefix(6))…\(delegate.suffix(4))), set up outside ihatecrypto. "
            + "Money arriving there can be taken by it. Confirm only if you set it up yourself, in MetaMask for example."
    }

    /// A Solana token's risks (TokenResearch.SolanaToken.warnings, Token-2022's extensions among them) on its buy's card.
    func boughtTokenWarning(_ c: WalletCommand) -> String? {
        let asset: SpotAsset? = switch c {
        case .buy(let a, _), .jupiterDCA(let a, _, _, _): a
        case .swapOn("solana", _, let to, _), .crossSwap(_, _, let to, "solana", _): spotAssets[to]
        default: nil
        }
        guard let asset, let w = tokenWarnings[asset.mint], !w.isEmpty else { return nil }
        return "\(asset.symbol): " + w.map { $0.prefix(1).uppercased() + $0.dropFirst() + "." }.joined(separator: " ")
    }

    /// `paying`: `ahead` as a buy or a deposit counts it (ChainDollars.paying).
    private func drawnRoute(_ command: WalletCommand, ahead: [String: Decimal] = [:], unpriced: Set<String> = [], paying: [String: Decimal] = [:]) -> MoveRoute? {
        // What the steps before leave of a network's dollars, for a step that moves «all» of them.
        func left(_ place: String) -> DollarsAhead { DollarsAhead(by: ahead[place] ?? 0, unpriced: unpriced.contains(place), counted: ahead[place] != nil) }
        return switch command {
        case .withdrawToSolana(let asked): withdrawRoute(asked)
        case .aave(deposit: true, amount: let amount?, network: let net): aaveRoute(amount, network: net, ahead: paying)
        case .aave(deposit: false, amount: let amount, network: let net): backRoute(from: "aave", amount: amount, network: net)
        case .morpho(deposit: true, amount: let amount?, network: let net): aaveRoute(amount, morpho: true, network: net, ahead: paying)
        case .morpho(deposit: false, amount: let amount, network: let net): backRoute(from: "morpho", amount: amount, network: net)
        case .evmToSolana(let net, let amount): backRoute(from: net, amount: amount, network: net, ahead: left(net))
        case .baseToSolana(let amount): backRoute(from: "base", amount: amount, ahead: left("base"))
        case .arbitrumToSolana(let amount): backRoute(from: "arbitrum", amount: amount, ahead: left("arbitrum"))
        case .robinhoodToSolana(let amount): backRoute(from: "robinhood", amount: amount, ahead: left("robinhood"))
        case .solanaTo(let place, let amount?): outRoute(to: place, amount: amount)
        case .buyStock(let symbol, let usdc?): stockRoute(symbol, usdc, ahead: paying)
        case .buyOn(let place, let token, let usdc?, let from): swapRoute(place, token, usdc: usdc, sell: nil, from: from, ahead: paying)
        case .sellOn(let place, let token, let amount, let keep): swapRoute(place, token, usdc: nil, sell: amount, keep: keep)
        case .swapOn(let place, let from, let to, let amount): pairRoute(place, from, to, amount)
        case .crossSwap(let a, let from, let b, let to, let amount): crossRoute(a, from, b, to, amount)
        case .swapPrivately(let a, let from, let b, let to, let amount): privateSwapRoute(command, a, from, b, to, amount)
        case .limitOrder(let sell, let coin, let on, let price, let amount, let usdcOn, let days):
            limitRoute(command, sell: sell, coin: coin, on: on, price: price, amount: amount, usdcOn: usdcOn, days: days)
        case .limitCancel(let coin): limitCancelRoute(coin)
        case .sweepDust(let under): dustRoute(under)
        case .revokeApproval(let place, let token, let spender, let permit2): revokeRoute(place, token, spender, permit2)
        case .hlSpotBuy(let symbol, let usdc?): hlSpotRoute(symbol, usdc: usdc, sell: nil)
        case .hlSpotSell(let symbol, let amount): hlSpotRoute(symbol, usdc: nil, sell: amount)
        case .sellNear(let asked, let to): sellNearRoute(asked, to: to)
        case .buyNear(let usdc?): buyNearRoute(usdc)
        case .sendNear(let name, let asked): nearOutRoute(to: name, amount: asked, close: false)
        case .closeNear(let name): nearOutRoute(to: name, amount: nil, close: true)
        case .sendSol(let name, let amount): solOutRoute(to: name, amount: amount)
        case .sendToken(let name, let token, let amount, let network):
            if let r = try? acrossRecipient(name, token: token, network: network) { acrossRoute(command, r, amount) }
            else { tokenOutRoute(to: name, token: token, amount: amount, network: network) }
        case .agentCreate, .agentFund, .agentSend, .agentFreeze: agentRoute(command)
        case .sendPrivately(let name, let token, let amount, let network):
            (try? privateRecipient(name, token: token, network: network)).map { acrossRoute(command, ($0.entry, $0.symbol, $0.address), amount, privateOn: $0.network) }
        case .pay: payRoute(command)
        case .contractCall: callRoute(command)
        case .multisigCreate, .multisigSend: multisigRoute(command)
        case .bridge(let from, let to, let amount): bridgeRoute(from, to, amount, ahead: left(from))
        case .cctp(let from, let to, let amount): bridgeRoute(from, to, amount, cctp: true, ahead: left(from))
        case .intents(let from, let to, let amount): intentsRoute(from, to, amount, ahead: left(from))
        case .usdt(let from, let to, let amount, let layerZero): usdtRoute(command, from, to, amount, layerZero: layerZero)
        case .aaveBorrow(let x?, let net), .aaveCollateral(let x?, let net): aaveDebtRoute(command, x, net)
        case .aaveRepay(let x, let net): aaveDebtRoute(command, x, net)
        case .kaminoBorrow(let x?, let stock, let adding): kaminoDebtRoute(command, x, stock, adding)
        case .kaminoRepay(let x, _): kaminoDebtRoute(command, x, nil, nil)
        case .gas(let place, let usd): gasRoute(place, usd ?? 1)
        case .claimRewards, .sweepRewards: claimRoute()
        default: ends(command).map { from, to in
            let footer = if case .sellStock = command {
                "Two Robinhood Chain transactions: an exact approve and the Uniswap swap, which may only pay this wallet. Press Confirm; Cancel or “cancel” drops it."
            } else if case .buy(let a, _) = command, a.ondo {
                "One Solana signature, checked and simulated before it’s signed. " + Ondo.terms(russian: false) + " Press Confirm; Cancel or “cancel” drops it."
            } else {
                "One Solana signature, checked and simulated before it’s signed. Press Confirm; Cancel or “cancel” drops it."
            }
            // «Sell all USDT» reads as the amount its first step found held: «Sell 0.999604 USDT».
            // «all 0.034429 SPCX» (all, with its number) replaces it too: «all» alone never stands on a card.
            let held = from.title.hasPrefix("all") && !from.title.contains(where: \.isNumber) ? nil : from.title.split(separator: " ").last.map { "all \($0)" }
            let title = readable(command.summary.prefix(1).uppercased() + command.summary.dropFirst())
            return MoveRoute(title: held.map { title.replacingOccurrences(of: $0, with: from.title) } ?? title, footer: footer, steps: around(command, [from, to]))
        }
        }
    }

    /// «all» alone never stands on a card (the owner's rule): where the route's first step found the amount held, its
    /// title and any other step still saying «all X» say that amount too («Swap all SPCX → USDG on Robinhood» was the
    /// title over a card that had the number). «all available» stays as the small line under it.
    nonisolated static func withHeld(_ route: MoveRoute) -> MoveRoute {
        guard let from = route.steps.first, saysAmount(from.title), let symbol = from.title.split(separator: " ").last else { return route }
        var r = route
        // The ticker as the command wrote it («all CBBTC») for the one the wallet holds («cbBTC»).
        let bare = "all \(symbol)"
        r.title = r.title.replacingOccurrences(of: bare, with: from.title, options: .caseInsensitive)
        for i in r.steps.indices where r.steps[i].title.caseInsensitiveCompare(bare) == .orderedSame { r.steps[i].title = from.title }
        return r
    }

    /// A card's title that opens with an amount («0.5 TSLA», «≈ 12 USDC»), not one that only has a digit in a ticker («USDT0», «1INCH»).
    nonisolated static func saysAmount(_ title: String) -> Bool { title.wholeMatch(of: /(≈ )?[0-9][0-9.,]* \S.*/) != nil }

    /// A Backpack stock's bundled logo, else Kamino's.
    func stockLogo(_ stock: String?) -> String {
        stock.map { TokenLogo.image($0.lowercased()) != nil ? $0.lowercased() : "kamino" } ?? "kamino"
    }

    /// Borrowing USDC on Kamino against a stock — put up first when the command brings it — or paying it back: the
    /// collateral, the loan with the health factor before and after (quoted while the card waits), where the USDC ends.
    private func kaminoDebtRoute(_ command: WalletCommand, _ amount: Decimal?, _ stock: String?, _ adding: Decimal?) -> MoveRoute {
        let q = swapQuote.flatMap { $0.command == command ? $0.ways : nil }
        func line(_ way: String) -> String? { q?.first(where: { $0.way == way }).map(\.gets) }
        let what = amount.map { Fmt.num($0, maxFraction: 6) } ?? "all"
        let free = solana.map { "free: \(Fmt.num($0.usdc)) USDC" } ?? ""
        if case .kaminoRepay = command {
            // «All» is what's owed, not all the wallet's USDC: the debt as quoted, a tenth of a percent over.
            let out = amount ?? q?.first { $0.way == "debt" }.map { ($0.worth * Decimal(string: "1.001")!).rounded(6, .up) }
            return MoveRoute(title: "Repay \(amount == nil ? out.map { "all ≈ \(Fmt.num($0, maxFraction: 6))" } ?? "all" : what) USDC on Kamino",
                             footer: "One transaction: the USDC goes back to Kamino against this wallet's own loan, never anyone else's, and Kamino takes no more than is owed. "
                                + "The collateral stays until you withdraw it. Press Confirm.",
                             steps: [step("usdc", "FROM · SOLANA", out.map { "\(amount == nil ? "all ≈ " : "")\(Fmt.num($0, maxFraction: 6)) USDC" } ?? "all owed · reading…", free, .solana,
                                          money: out.map { moneyMove("USDC", on: "solana", by: -$0) } ?? []),
                                     step("kamino", "REPAY · KAMINO", line("debt").map { "debt \($0)" } ?? "\(what) USDC",
                                          (line("market").map { "\($0) · " } ?? "") + "the debt goes down, the collateral stays", .kamino)])
        }
        let logo = stockLogo(stock)
        // SOL stands on Kamino's main market, a Backpack stock on its own one.
        let sol = stock == "SOL", position = kaminoPosition(stock)
        // What Kamino holds of the collateral and what the wallet owes there now, and after: the cards' was → after boxes.
        let up = position?.collateral.first { $0.symbol == stock }?.tokens ?? 0, owed = position?.debts.first { $0.symbol == "USDC" }?.tokens ?? 0
        var steps: [ActivityBubble] = []
        if let stock, let adding {
            steps.append(step(logo, "FROM · SOLANA", "\(Fmt.num(adding, maxFraction: 6)) \(stock)", "", .solana, money: moneyMove(stock, on: "solana", by: -adding)))
        }
        // On the main market every deposit is collateral: savings there (USDC) hold the loan too, and count in the total.
        let savings = sol && position?.collateral.contains { $0.symbol != "SOL" && $0.valueUSD > 0 } == true
        let held = stock == nil ? "what you put up on Kamino" : savings ? "Kamino Lend · your savings there count as collateral too"
            : sol ? "Kamino Lend · not sold" : "Backpack market · not sold"
        steps += [step(logo, "COLLATERAL · KAMINO", line("collateral") ?? "reading…", held, .kamino,
                       money: stock.map { vaultMove("Kamino", $0, was: up, by: adding ?? 0) } ?? []),
                  step("kamino", "BORROW · KAMINO", "\(what) USDC", line("health").map { "health factor \($0)" } ?? "health factor: reading…", .kamino,
                       money: vaultMove("Kamino debt", "USDC", was: owed, by: amount)),
                  step("usdc", "TO · SOLANA", "\(what) USDC", line("rate").map { "your wallet · \($0)" } ?? "your wallet", .solana,
                       money: amount.map { moneyMove("USDC", on: "solana", by: $0) } ?? [])]
        // A loan the executor would refuse says so on the card, with how much it would take.
        let health = q?.first { $0.way == "health" }?.worth, available = q?.first { $0.way == "available" }?.worth
        let rent = q?.first { $0.way == "rent" }?.worth, back = q?.first { $0.way == "rentBack" }?.worth
        let kept = Decimal(TopUpOrder.solanaFeeFloor) / 1_000_000_000
        let refused: String? = if let amount, let available, amount > available {
            "Kamino lends at most \(Fmt.usd(available)) against this collateral: ihatecrypto won't sign \(what) USDC. Borrow less, or put more up."
        } else if let health, health > 0, health < Executor.minimumHealth {
            "That leaves a health factor of \(Fmt.num(health, maxFraction: 2)), under ihatecrypto's 1.5: it won't sign this. Borrow less, or put more up."
        } else if sol, let adding, let have = solana?.sol, adding + (rent ?? 0) + kept > have {
            // SOL put up leaves the wallet its fees and the first deposit's rent: the move refuses what doesn't fit.
            "The wallet has \(Fmt.num(have, maxFraction: 4)) SOL: \(Fmt.num(adding, maxFraction: 6)) SOL put up" + (rent.map { ", ≈ \(Fmt.num($0, maxFraction: 4)) of Kamino's rent" } ?? "")
                + " and \(Fmt.num(kept, maxFraction: 3)) SOL for later fees don't all fit. Put up at most \(Fmt.num(max(0, have - (rent ?? 0) - kept).rounded(4, .down), maxFraction: 4)) SOL."
        } else { nil }
        // A first deposit opens the wallet's Kamino accounts: SOL's rent as simulated now, and what comes back.
        let rentWords = !sol ? " (the first time ≈ 0.023 SOL of rent, most of it back when all comes out)"
            : rent.map { r in " (the first time ≈ \(Fmt.num(r, maxFraction: 4)) SOL of rent and fee" + (back.map { ", ≈ \(Fmt.num($0, maxFraction: 4)) of it back when all comes out" } ?? "") + ")" }
            ?? (up > 0 ? "" : " (the first time's rent: reading…)")
        let first = stock.flatMap { s in adding.map { _ in "Two transactions: the \(s) goes in as collateral, then Kamino lends \(what) USDC against it, nothing sold\(rentWords). " } }
        return MoveRoute(title: "Borrow \(what) USDC on Kamino" + (stock.map { " against \($0)" } ?? ""),
                         footer: (first ?? "Kamino lends \(what) USDC against what's up there, nothing sold. ")
                            + "ihatecrypto stops at a health factor of 1.5. " + (stock != nil && !sol ? "Stock prices stand still while US markets are closed. " : "") + "Press Confirm.",
                         steps: steps,
                         warning: refused ?? line("liquidation").flatMap { $0.isEmpty ? nil : "Liquidation if \($0): Kamino sells your \(stock ?? "collateral") at a penalty. Keep an eye on it, or borrow less." })
    }

    func step(_ logo: String, _ label: String, _ title: String, _ line: String, _ fill: RouteFill, money: [MoneyMove] = [],
                      address: String? = nil) -> ActivityBubble {
        let money = money.isEmpty ? nil : money
        // «all USDT» reads as the amount itself, «all available» small under it: the user wants the number, not «all».
        if title.hasPrefix("all "), let (x, symbol) = heldForAll(String(title.dropFirst(4)), fill: fill, label: label) {
            let all = label.hasPrefix("APPROVE") || line.hasPrefix("all available") ? line : line.isEmpty ? "all available" : "all available · \(line)"
            return ActivityBubble(kind: "step", label: label, title: "\(Fmt.num(x, maxFraction: 8)) \(symbol)", lines: [all], logo: logo, fill: fill, money: money, address: address)
        }
        return ActivityBubble(kind: "step", label: label, title: title, lines: [line], logo: logo, fill: fill, money: money, address: address)
    }

    /// A Solana buy's coin now → after, by the quote the card shows; none until it's quoted.
    func boughtMove(_ c: WalletCommand, _ a: SpotAsset) -> [MoneyMove] {
        guard let shown = jupiterShown, shown.command == c, a.resolved else { return [] }
        let was = holdings.first { $0.chain == "solana" && $0.contract == a.mint }?.amount ?? 0
        return [MoneyMove(place: "Solana", symbol: a.symbol, was: was, after: was + Decimal(shown.out) / pow(10, a.decimals), approx: true)]
    }

    /// A balance a step changes, read now: `symbol` on `place` and what `delta` makes of it (nil delta: all of it
    /// leaves). Empty when the balance can't be read: a card shows no number rather than a guess.
    func moneyMove(_ symbol: String, on place: String, by delta: Decimal?, approx: Bool = false) -> [MoneyMove] {
        if place == "robinhood", ["USDC", "USDG"].contains(symbol.uppercased()), let usdg = robinhood?.usdg {
            return [MoneyMove(place: "Robinhood", symbol: "USDG", was: usdg, after: max(0, usdg + (delta ?? -usdg)), approx: approx)]
        }
        guard let (was, held) = heldForAll(symbol, fill: RouteFill(rawValue: place) ?? .check, label: "· " + WalletCommand.placeName(place).uppercased())
                ?? nativeHeld(symbol, on: place) else { return [] }
        return [MoneyMove(place: WalletCommand.placeName(place), symbol: held, was: was, after: max(0, was + (delta ?? -was)), approx: approx)]
    }

    /// A network's own coin as its balance holds it (ETH on Base and Robinhood Chain, the others' native token).
    func nativeHeld(_ symbol: String, on place: String) -> (Decimal, String)? {
        let coin = symbol.uppercased()
        guard coin == (EVMNetwork.named(place)?.gasCoin ?? "ETH") else { return nil }
        if place == "base", let eth = base?.eth { return (eth, coin) }
        if place == "robinhood", let eth = robinhood?.eth { return (eth, coin) }
        return (holdings + otherTokens).first { $0.chain == place && $0.native }.map { ($0.amount, coin) }
    }

    /// Aave's or Morpho's deposit on a network other than Base, as the portfolio last read it.
    func lentElsewhere(_ protocolName: String, on network: String) -> Decimal {
        lendingElsewhere.first { $0.place.hasPrefix(protocolName) && $0.network == WalletCommand.placeName(network) }?.usdc ?? 0
    }

    /// The NEAR account's own NEAR and what `delta` makes of it.
    func nearMove(by delta: Decimal, approx: Bool = false) -> [MoneyMove] {
        [MoneyMove(place: "NEAR", symbol: "NEAR", was: near, after: max(0, near + delta), approx: approx)]
    }

    /// What's in a place the rates name («Kamino Lend», «Aave on Base», «Morpho · Arbitrum», «HLP») now; nil when it
    /// isn't read.
    func deposited(in place: String) -> Decimal? {
        let n = place.lowercased()
        if n.contains("kamino") { return kamino }
        if n.contains("jupiter") { return lent("USDC") }
        if n.contains("hlp") { return hlp.equity }
        for name in ["Aave", "Morpho"] where n.contains(name.lowercased()) {
            if n.contains("base") || !n.contains("·") && !n.contains(" on ") { return name == "Aave" ? base?.aave : base?.morpho }
            return lendingElsewhere.first { $0.place.lowercased() == n }?.usdc ?? 0
        }
        return nil
    }

    /// A vault's own balance and what `delta` makes of it.
    func vaultMove(_ name: String, _ symbol: String, was: Decimal, by delta: Decimal?) -> [MoneyMove] {
        delta.map { [MoneyMove(place: name, symbol: symbol, was: was, after: max(0, was + $0))] } ?? []
    }

    /// What «all» of a token is on a card's step, and its ticker as held: the place from the step's color, else from its
    /// label («FROM · POLYGON»), else the one place the wallet holds that ticker. nil when it can't be told.
    func heldForAll(_ symbol: String, fill: RouteFill, label: String = "") -> (Decimal, String)? {
        let want = symbol.uppercased()
        let place: String? = switch fill {
        case .solana, .jupiter, .kamino, .jito: "solana"
        case .hyperliquid, .hlp: "hyperliquid"
        case .base, .arbitrum, .robinhood, .near, .tempo, .hyperevm: fill.rawValue
        default: EVMNetwork.all.map(\.key).first { label.hasSuffix("· " + WalletCommand.placeName($0).uppercased()) }
        }
        // Robinhood Chain's dollar is USDG, whichever of the two the command wrote.
        if place == "robinhood", ["USDC", "USDG"].contains(want), let x = robinhood?.usdg { return (x, "USDG") }
        if want == "USDC", let place, let x = usdc(on: place) { return (x, "USDC") }
        if want == "SOL", place == "solana", let x = solana?.sol { return (x, "SOL") }
        // Robinhood's stock tokens are kept apart from the other holdings: «swap all SPCX → USDG on Robinhood» found
        // nothing held, so its cards and title said a bare «all SPCX».
        return Self.held(want, place: place, among: Self.heldTokens(holdings + (solana?.tokens ?? []), stocks: robinhood?.stocks ?? []))
    }

    /// Everything «all X» may mean: the wallet's tokens and, with them, Robinhood's stock tokens.
    nonisolated static func heldTokens(_ holdings: [Holding], stocks: [StockHolding]) -> [(chain: String, contract: String, amount: Decimal, symbol: String)] {
        holdings.map { (chain: $0.chain, contract: $0.contract, amount: $0.amount, symbol: $0.symbol) }
            + stocks.map { (chain: "robinhood", contract: $0.address, amount: $0.amount, symbol: $0.symbol) }
    }

    /// The one token called `want` among what the wallet holds, on `place` when the step names one: nil when it holds
    /// none, or holds that ticker as two different tokens (then «all» can't be told from here).
    nonisolated static func held(_ want: String, place: String?, among all: [(chain: String, contract: String, amount: Decimal, symbol: String)]) -> (Decimal, String)? {
        heldToken(want, place: place, among: all).map { ($0.amount, $0.symbol) }
    }

    nonisolated static func heldToken(_ want: String, place: String?, among all: [(chain: String, contract: String, amount: Decimal, symbol: String)])
        -> (chain: String, contract: String, amount: Decimal, symbol: String)? {
        let found = all.filter { $0.symbol.uppercased() == want.uppercased() && $0.amount > 0 && (place == nil || $0.chain == place) }
        guard let h = found.first, found.allSatisfy({ $0.chain == h.chain && $0.contract.lowercased() == h.contract.lowercased() }) else { return nil }
        return h
    }

    /// «Sell all USDT» with the amount held for each «all X» the wallet holds in one place only: «Sell 0.999604 USDT».
    func withAmounts(_ text: String) -> String {
        text.replacing(/\ball ([A-Za-z][A-Za-z0-9₮.]*)/) { m in
            heldForAll(String(m.1), fill: .check).map { "\(Fmt.num($0.0, maxFraction: 8)) \($0.1)" } ?? String(m.0)
        }
    }

    /// A route's title for `amount` of `label` on `place`: the number, «all» only when what's held can't be read.
    func amountOrAll(_ amount: Decimal?, _ label: String, on place: String) -> String {
        if let amount { return "\(Fmt.num(amount, maxFraction: 8)) \(label)" }
        return (heldForAll(label, fill: RouteFill(rawValue: place) ?? .check, label: "· " + WalletCommand.placeName(place).uppercased()) ?? nativeHeld(label, on: place))
            .map { "\(Fmt.num($0.0, maxFraction: 8)) \($0.1)" } ?? "all \(label)"
    }

    /// An exact approve on an EVM chain as a step of its own: this much, for this contract, nothing more.
    func approve(_ amount: String, for spender: String, logo: String, _ fill: RouteFill, line: String? = nil) -> ActivityBubble {
        step(logo, "APPROVE · EXACT", amount, line ?? "exactly this · only \(spender) may take it", fill)
    }

    /// What a move between two places has besides its ends: a stock token sold on Robinhood Chain is approved exactly
    /// first, and HLP keeps a deposit for 4 days.
    private func around(_ command: WalletCommand, _ ends: [ActivityBubble]) -> [ActivityBubble] {
        switch command {
        case .sellStock(let s, let x):
            let name = s.hasPrefix("0x") ? (favoriteToken(s)?.symbol ?? tokenLabel(s)) : s.uppercased()
            return [approve(x.map { "\(Fmt.num($0, maxFraction: 6)) \(name)" } ?? "all \(name)", for: "Uniswap", logo: "uni", .robinhood)] + ends
        case .hlp(true, _):
            let out = Calendar.current.date(byAdding: .day, value: 4, to: Date()) ?? Date()
            return ends + [step("hype", "LOCKED · 4 DAYS", ends.last?.title ?? "USDC", "HLP lets it out from \(Fmt.date(out))", .hlp)]
        default:
            return ends
        }
    }

    /// The way that leaves more right now, what it gives and by how much it beats the other; `ways` is nil while both
    /// are being quoted.
    /// What the move waiting as `c` gets by its best way now («0.00826 SOL»), from its quote: the card's last step says
    /// it, not only the chat. nil until quoted, and on a board shown as it was.
    func quotedGets(_ c: WalletCommand) -> String? { swapQuote.flatMap { $0.command == c ? $0.ways.first?.gets : nil } }

    /// The way the card showed for the move (Executor.holdsShownWay): the one picked on the route's step as quoted, else
    /// the best one; nil while unquoted.
    func shownWay(_ c: WalletCommand, prefer: String?) -> String? {
        guard let ways = swapQuote.flatMap({ $0.command == c ? $0.ways : nil }) else { return nil }
        guard let prefer else { return ways.first?.way }
        return ways.first { $0.way == prefer || $0.way.hasPrefix(prefer + ":") }?.way
    }

    func bestWay(_ ways: [(way: String, gets: String, worth: Decimal)]?) -> ActivityBubble {
        guard let ways else { return step("relay", "RELAY OR BRIDGE · COMPARING", "comparing…", "Relay swap vs Relay + Uniswap or KyberSwap", .relay) }
        guard let best = ways.first else { return step("relay", "RELAY OR BRIDGE · COMPARING", "no quote now", "asking again every 30 s", .relay) }
        let other = ways.dropFirst().first.map { Self.wayName($0.way) } ?? (best.way == "relay" ? "Relay + an exchange" : "Relay swap")
        let margin = ways.dropFirst().first.map { best.worth - $0.worth }
        let line = switch margin {
        case nil: "\(other) doesn't quote it now"
        case let m? where m < Decimal(string: "0.01")!: "about the same as \(other)"
        case let m?: "\(Fmt.usd(m)) more than \(other)"
        }
        // The bridge's way says «RELAY + KYBERSWAP» alone: with «· BEST NOW» after it the name was cut («RELAY + UNISW…»),
        // and its line says it leaves more. It starts with RELAY: that's what makes it the step whose way can be picked.
        let bridged = best.way.hasPrefix("bridge:")
        return step("relay", "\(Self.wayName(best.way).uppercased())\(bridged ? "" : " · BEST NOW")", "≈ \(best.gets)", line, .relay)
    }

    /// A swap's price while its card waits for Confirm: quoted once (both ways of a Base or Arbitrum trade, the better
    /// first), and again on Refresh — Confirm holds `quoteLife` after a quote (quoteState). Nothing is signed; the executor
    /// quotes once more right before signing. A quote that fails is asked again every 15 s.
    func quoteSwap(_ command: WalletCommand) async {
        pricedCommand = nil
        let (place, token, usdc, sell): (String, String, Decimal?, Decimal?)
        switch command {
        case .buyOn(let p, let t, let u?, _): (place, token, usdc, sell) = (p, t, u, nil)
        case .sellOn(let p, let t, let a, _): (place, token, usdc, sell) = (p, t, nil, a)
        case .buyStock(let s, let u?): await quoteStock(command, s, usdc: u, sell: nil); return
        case .sellStock(let s, let a): await quoteStock(command, s, usdc: nil, sell: a); return
        // Solana through Jupiter, Hyperliquid's spot book at its mids: the other two «token for token» places.
        case .swapOn("solana", let a, let b, let x?):
            if let from = await solanaAsset(a, note: nil, quiet: true), let to = await solanaAsset(b, note: nil, quiet: true) {
                await quoteJupiter(command, from: from, to: to, amount: x)
            }
            return
        case .swapOn("near", let a, let b, let x?):
            await quoteCross(command, a, "near", b, "near", x)
            return
        case .swapOn("hyperliquid", let a, let b, let x?):
            while !Task.isCancelled {
                if let gets = try? await Executor.spotSwapQuote(from: a, to: b, amount: x) {
                    guard !Task.isCancelled else { return }
                    swapQuote = (command, [("Hyperliquid", gets, 0)])
                    return
                }
                try? await Task.sleep(for: .seconds(15))
            }
            return
        case .swapOn(let p, let a, let b, let x): await quotePair(command, p, a, b, x); return
        case .crossSwap(let a, let from, let b, let to, let x): await quoteCross(command, a, from, b, to, x); return
        case .swapPrivately(let a, let from, let b, let to, let x): await quotePrivateSwap(command, a, from, b, to, x); return
        case .limitOrder(let sell, let coin, let on, let price, let x, let usdcOn, _): await quoteLimit(command, sell, coin, on, price, x, usdcOn); return
        // A move between networks: what each bridge lands, costs and takes, the one it goes by first. Not a priced swap:
        // Confirm doesn't wait for it, and the executor asks them all again before signing.
        case .usdt(let from, let to, let x, let layerZero):
            if let a = EVMNetwork.named(from), let b = EVMNetwork.named(to) { await quoteBridges(command) { try await $0.usdtWays(from: a, to: b, usdt: x, layerZero: layerZero) } }
            return
        case .bridge(let from, let to, let x):
            if let a = EVMNetwork.named(from), let b = EVMNetwork.named(to) { await quoteBridges(command) { try await $0.bridgeWays(from: a, to: b, usdc: x) } }
            return
        // Solana through Jupiter: what the buy gets, or the sale leaves.
        case .buy(let asset, let u?): await quoteJupiter(command, from: .usdc, to: asset, amount: u); return
        case .sell(let asset, let a?): await quoteJupiter(command, from: asset, to: .usdc, amount: a); return
        // Hyperliquid's spot book at its mid: an estimate for the card, the order keeps within 1% of it.
        case .hlSpotBuy(let s, let u?): await quoteSpot(command, s, usdc: u, sell: nil); return
        case .hlSpotSell(let s, let x?): await quoteSpot(command, s, usdc: nil, sell: x); return
        case .aaveBorrow(let x?, let net):
            // The health factor after the borrow and the price of ETH that would liquidate it, read again every 30 s.
            guard let wallet = previewWallet, let m = AaveV3.markets.first(where: { $0.chain == net }) else { return }
            while !Task.isCancelled {
                let p = try? await executor(wallet).aaveBorrowPreview(m, usdc: x)
                guard !Task.isCancelled else { return }
                if let p {
                    let now = p.now.health.map { Fmt.num($0, maxFraction: 2) } ?? "∞", after = p.after.map { Fmt.num($0, maxFraction: 2) } ?? "∞"
                    swapQuote = (command, [("health", "\(now) → \(after)", p.after ?? 0), ("liquidation", p.liquidation.map { "ETH ≤ \(Fmt.usd($0))" } ?? "", 0),
                                           ("collateral", Fmt.usd(p.now.collateral), p.now.collateral)])
                }
                try? await Task.sleep(for: .seconds(30))
            }
            return
        case .kaminoBorrow(let x?, let stock, let adding):
            // The health factor after the borrow, the stock's price that would liquidate it and the rate, every 30 s.
            guard let wallet = previewWallet else { return }
            while !Task.isCancelled {
                let p = try? await executor(wallet).kaminoBorrowPreview(usdc: x, against: stock, adding: adding)
                guard !Task.isCancelled else { return }
                if let p {
                    let now = p.healthNow.map { Fmt.num($0, maxFraction: 2) } ?? "∞", after = p.healthAfter.map { Fmt.num($0, maxFraction: 2) } ?? "∞"
                    swapQuote = (command, [("health", "\(now) → \(after)", p.healthAfter ?? 0),
                                           ("liquidation", p.liquidationPrice.map { "\(p.stock ?? "the collateral") ≤ \(Fmt.usd($0))" } ?? "", 0),
                                           ("collateral", p.stock.map { "\(Fmt.num(p.stockTokens, maxFraction: 6)) \($0) · \(Fmt.usd(p.collateralUSD))" } ?? Fmt.usd(p.collateralUSD), p.collateralUSD),
                                           ("rate", "\(Fmt.num(p.borrowAPY.rounded(2, .plain)))% a year", p.borrowAPY),
                                           ("available", Fmt.usd(p.availableUSD), p.availableUSD)]
                                          + (p.firstRentSOL.map { [("rent", "≈ \(Fmt.num($0, maxFraction: 4)) SOL", $0)] } ?? [])
                                          + (p.rentBackSOL.map { [("rentBack", "≈ \(Fmt.num($0, maxFraction: 4)) SOL", $0)] } ?? []))
                }
                try? await Task.sleep(for: .seconds(30))
            }
            return
        case .aaveRepay(nil, let net):
            // «Repay all»: the debt now, for the card's number.
            guard let wallet = previewWallet, let m = AaveV3.markets.first(where: { $0.chain == net }),
                  let a = try? await executor(wallet).aaveAccount(m), !Task.isCancelled else { return }
            swapQuote = (command, [("debt", Fmt.usd(a.debt), a.debt)])
            return
        case .kaminoRepay(_, let against):
            // What is owed now, on the market that holds the loan.
            let owner = solanaAddress
            for m in Kamino.markets(against: against) {
                if let loan = try? await Kamino.loan(wallet: owner, market: m), loan.debtUSD > 0 {
                    guard !Task.isCancelled else { return }
                    swapQuote = (command, [("debt", Fmt.usd(loan.debtUSD), loan.debtUSD),
                                           ("market", m == Kamino.backpackMarket ? "Backpack market" : "main market", 0)])
                    return
                }
            }
            return
        case .sendToken(let name, let token, let x?, let network):
            if let r = try? acrossRecipient(name, token: token, network: network) { await quoteAcross(command, r.symbol, x, r.entry.network.rawValue, r.address) }
            return
        case .sendPrivately(let name, let token, let x, let network):
            if let r = try? privateRecipient(name, token: token, network: network) { await quoteAcross(command, r.symbol, x, r.network, r.address, confidential: true) }
            return
        case .intents(let from, let to, let x):
            // What lands, every 30 s while the card waits: the executor holds the move to it (within 1%).
            guard let wallet = previewWallet, let amount = x ?? (from == "solana" ? solana?.usdc : self.usdc(on: from)), amount > 0 else { return }
            while !Task.isCancelled {
                let q = await executor(wallet).intentsQuote(from: from, to: to, usdc: amount)
                guard !Task.isCancelled else { return }
                if let q { swapQuote = (command, [("arrives", "\(Fmt.num(q.out, maxFraction: 4)) USDC on \(WalletCommand.placeName(to))" + (q.seconds.map { " · ≈ \($0) s" } ?? ""), q.out)]) }
                try? await Task.sleep(for: .seconds(30))
            }
            return
        default: return
        }
        var from: String?, keep = false
        if case .buyOn(_, _, _, let f) = command { from = f }
        if case .sellOn(_, _, _, let k) = command { keep = k }
        guard let wallet = previewWallet, let net = EVMNetwork.named(place) else { return }
        pricedCommand = command
        while !Task.isCancelled {
            let ways = try? await executor(wallet).swapQuotes(net, token, usdc: usdc, sell: sell, from: from, keep: keep)
            guard !Task.isCancelled else { return }
            // A failed quote keeps the last good one.
            if let ways, !ways.isEmpty { swapQuote = (command, ways); return }
            if swapQuote?.command != command { swapQuote = (command, []) }
            try? await Task.sleep(for: .seconds(15))
        }
    }

    /// A Solana buy or sale through Jupiter: its quote for the amount said.
    private func quoteSpot(_ command: WalletCommand, _ symbol: String, usdc: Decimal?, sell: Decimal?) async {
        while !Task.isCancelled {
            if let gets = try? await Executor.spotQuote(symbol, usdc: usdc, sell: sell) {
                guard !Task.isCancelled else { return }
                swapQuote = (command, [("Hyperliquid", gets, 0)])
                return
            }
            try? await Task.sleep(for: .seconds(15))
        }
    }

    private func quoteJupiter(_ command: WalletCommand, from: SpotAsset, to: SpotAsset, amount: Decimal) async {
        let units = NSDecimalNumber(decimal: (amount * Decimal(sign: .plus, exponent: from.decimals, significand: 1)).rounded(0, .down)).uint64Value
        guard units > 0 else { return }
        pricedCommand = command
        while !Task.isCancelled {
            // The pools' route and JupiterZ's market makers, the better of the two: what the swap takes (Executor.convert).
            async let pools = try? Jupiter.quote(input: from.mint, output: to.mint, amount: units)
            async let makers = try? Jupiter.orderQuote(input: from.mint, output: to.mint, amount: units)
            let (p, z) = await (pools, makers)
            guard !Task.isCancelled else { return }
            let q: (out: UInt64, impact: Decimal, way: String)? = if let z, z.router == "jupiterz", z.out > p?.outAmount ?? 0 { (z.out, z.impact, "JupiterZ") }
                else { p.map { ($0.outAmount, $0.impact, "Jupiter") } }
            if let q {
                let out = Decimal(q.out) / Decimal(sign: .plus, exponent: to.decimals, significand: 1)
                jupiterShown = (command, q.out)
                // As Uniswap's cards say it (UniRoute.impactText): from a tenth of a percent up.
                let impact = q.impact >= Decimal(string: "0.001")! ? " · price impact \(Fmt.num((q.impact * 100).rounded(q.impact < Decimal(string: "0.1")! ? 2 : 1, .plain)))%" : ""
                swapQuote = (command, [(q.way, "\(Fmt.num(out, maxFraction: 6)) \(to.symbol)\(impact)", 0)])
                return
            }
            if swapQuote?.command != command { swapQuote = (command, []) }
            try? await Task.sleep(for: .seconds(15))
        }
    }

    enum QuoteState: Equatable { case none, quoting, fresh(seconds: Int), stale }

    /// Where Confirm stands on a priced swap waiting for it: still quoting, fresh for so many seconds, or stale (Refresh).
    /// `none`: not a priced swap, Confirm as always.
    func quoteState(at now: Date) -> QuoteState {
        guard case .wallet(let c)? = pendingAction, pricedCommand == c else { return .none }
        guard let q = swapQuote, q.command == c else { return .quoting }
        guard !q.ways.isEmpty else { return .stale }
        guard let at = swapQuotedAt else { return .quoting }
        let left = Self.quoteLife - now.timeIntervalSince(at)
        return left > 0 ? .fresh(seconds: Int(left.rounded(.up))) : .stale
    }

    /// Refresh on a stale swap: quoted again, Confirm back for `quoteLife`.
    func requoteSwap() {
        swapQuotedAt = nil
        quoteRound += 1
    }

    /// What the swap waiting for Confirm gets and at what rate, from its quote: «You get ≈ 23.01 SPX · 1 SPX ≈ $0.4346».
    func swapLine(_ c: WalletCommand) -> String? {
        guard let q = swapQuote, q.command == c, let best = q.ways.first else { return nil }
        if case .sendToken = c { return best.gets }   // a coin bought on the way: its cost in USDC, the fees, the time
        if case .sendPrivately = c { return best.gets }
        if case .limitOrder = c { return best.gets }   // it rests: nothing is got now, the market is the line
        // A loan's card is quoted with its health and debt, not with a coin it gets: «You get ≈ ∞ → 3.82» was the health.
        switch c {
        case .kaminoBorrow, .aaveBorrow, .aaveCollateral:
            if let h = q.ways.first(where: { $0.way == "health" }) { return "Health factor \(h.gets)" }
        case .kaminoRepay, .aaveRepay:
            if let d = q.ways.first(where: { $0.way == "debt" }) { return "Owed \(d.gets)" }
        default: break
        }
        guard let m = best.gets.firstMatch(of: /([\d,]+(?:\.\d+)?)\s+([^\s·≈(]+)/),
              let out = Decimal(string: String(m.1).replacingOccurrences(of: ",", with: "")), out > 0 else { return "You get ≈ \(best.gets)" }
        let got = String(m.2)
        let pays: (amount: Decimal, symbol: String)? = switch c {
        case .buy(_, let u?), .buyOn(_, _, let u?, _), .buyStock(_, let u?): (u, "USDC")
        case .sell(let a, let x?): (x, a.symbol)
        case .sellOn(_, let t, let x?, _): (x, tokenSymbol(t) ?? (t.hasPrefix("0x") ? "\(t.prefix(6))…" : t))
        case .sellStock(let s, let x?): (x, s)
        case .swapOn(_, let a, _, let x?), .crossSwap(let a, _, _, _, let x?), .swapPrivately(let a, _, _, _, let x): (x, a)
        default: nil
        }
        var line = "You get ≈ \(Fmt.num(out, maxFraction: 6)) \(got)"
        if let pays, pays.amount > 0 {
            let dollars = Stablecoins.dollars
            if dollars.contains(pays.symbol.uppercased()) { line += " · 1 \(got) ≈ $\(Fmt.price(pays.amount / out))" }
            else if dollars.contains(got.uppercased()) { line += " · 1 \(pays.symbol) ≈ $\(Fmt.price(out / pays.amount))" }
            else { line += " · 1 \(pays.symbol) ≈ \(Fmt.price(out / pays.amount)) \(got)" }
            // Dollars in, and what arrives valued in dollars (the way's worth, or a cross-network quote's «≈ $X»).
            let worth = best.worth > 0 ? best.worth
                : best.gets.firstMatch(of: /≈\s*\$([\d,]+(?:\.\d+)?)/).flatMap { Decimal(string: String($0.1).replacingOccurrences(of: ",", with: "")) }
            if dollars.contains(pays.symbol.uppercased()), let worth, let warning = Fmt.feeWarning(paid: pays.amount, worth: worth) { line += " · " + warning }
        }
        return line
    }

    /// A token-for-token swap: Uniswap's best route quoted while the card waits, again every 30 s; nothing is signed.
    private func quotePair(_ command: WalletCommand, _ place: String, _ from: String, _ to: String, _ amount: Decimal?) async {
        guard let wallet = previewWallet, let net = EVMNetwork.named(place) else { return }
        pricedCommand = command
        while !Task.isCancelled {
            let q = try? await executor(wallet).pairQuote(net, from: from, to: to, amount: amount)
            guard !Task.isCancelled else { return }
            if let q { swapQuote = (command, [(q.way, q.gets, 0)]); return }
            if swapQuote?.command != command { swapQuote = (command, []) }
            try? await Task.sleep(for: .seconds(15))
        }
    }

    /// A coin to an address on a network only NEAR Intents reaches: what it costs in USDC and where that comes from, again
    /// every 30 s.
    private func quoteAcross(_ command: WalletCommand, _ symbol: String, _ amount: Decimal, _ network: String, _ address: String,
                             confidential: Bool = false) async {
        guard let wallet = previewWallet else { return }
        pricedCommand = command
        while !Task.isCancelled {
            let q = try? await executor(wallet).acrossQuote(symbol, amount: amount, network: network, to: address, confidential: confidential)
            guard !Task.isCancelled else { return }
            if let q {
                // What it's worth there, and what 1Click and the network keep: a small BTC send loses a fifth to fees.
                let cost = Decimal(string: q.quote.amountInFormatted) ?? 0, worth = q.quote.amountOutUSD
                let fees = worth.map { cost - $0 }.map { $0 > 0 ? " · fees ≈ \(Fmt.usd($0)) (\(Fmt.num($0 / cost * 100, maxFraction: 0))%)" : "" } ?? ""
                let time = q.quote.timeEstimate.map { $0 >= 120 ? " · ≈ \($0 / 60) min" : " · ≈ \($0) s" } ?? ""
                acrossReceipt = (command, symbol.uppercased(), network, cost, q.source?.name ?? "Solana", worth, q.quote.timeEstimate)
                swapQuote = (command, [(q.source?.name ?? "Solana", "≈ \(Fmt.num(cost)) USDC for \(worth.map(Fmt.usd) ?? "?") of it\(fees)\(time)", 0)])
                return
            }
            if swapQuote?.command != command { swapQuote = (command, []) }
            try? await Task.sleep(for: .seconds(15))
        }
    }

    /// A private swap: Confidential Intents' quote, asked again until it answers.
    private func quotePrivateSwap(_ command: WalletCommand, _ a: String, _ from: String, _ b: String, _ to: String, _ amount: Decimal) async {
        guard let wallet = previewWallet else { return }
        pricedCommand = command
        while !Task.isCancelled {
            let q = try? await executor(wallet).intentQuoteText(a, on: from, for: b, on: to, amount: amount, near: nearAddress, confidential: true)
            guard !Task.isCancelled else { return }
            if let q { swapQuote = (command, [(q.way, q.gets, 0)]); return }
            if swapQuote?.command != command { swapQuote = (command, []) }
            try? await Task.sleep(for: .seconds(15))
        }
    }

    /// A limit order's market: what 1Click gives for this size now, again every 30 s while the card waits — the order rests
    /// at its own price, so Confirm doesn't wait for it, and the executor asks again and refuses a price through the market.
    private func quoteLimit(_ command: WalletCommand, _ sell: Bool, _ coin: String, _ on: String, _ price: Decimal, _ amount: Decimal, _ usdcOn: String) async {
        guard let wallet = previewWallet else { return }
        while !Task.isCancelled {
            if let plan = try? await executor(wallet).limitOrderText(sell: sell, coin: coin, on: on, price: price, amount: amount, usdcOn: usdcOn, near: nearAddress),
               let market = plan.market {
                guard !Task.isCancelled else { return }
                let atOnce = Executor.limitFillsAtOnce(sell: sell, price: price, market: market)
                let gap = (price - market) / market * 100
                swapQuote = (command, [("1Click", "\(coin) ≈ \(Fmt.usd(market)) now" + (atOnce ? " · fills at once: that's a swap" : " · \(gap > 0 ? "+" : "")\(Fmt.num(gap, maxFraction: 1))% away"), 0)])
            }
            try? await Task.sleep(for: .seconds(30))
        }
    }

    /// A swap between networks: Relay's quote, again every 30 s.
    private func quoteCross(_ command: WalletCommand, _ a: String, _ from: String, _ b: String, _ to: String, _ amount: Decimal?) async {
        guard let wallet = previewWallet else { return }
        pricedCommand = command
        while !Task.isCancelled {
            let q = try? await executor(wallet).crossQuoteText(a, on: from, for: b, on: to, amount: amount, near: nearAddress)
            guard !Task.isCancelled else { return }
            if let q { swapQuote = (command, [(q.way, q.gets, 0)]); return }
            if swapQuote?.command != command { swapQuote = (command, []) }
            try? await Task.sleep(for: .seconds(15))
        }
    }

    /// The bridges of a move between networks as they quote it now (Executor.usdtWays, bridgeWays); asked again every
    /// 15 s until they answer.
    private func quoteBridges(_ command: WalletCommand, _ ways: (Executor) async throws -> [BridgeWay]) async {
        guard let wallet = previewWallet else { return }
        while !Task.isCancelled {
            let quoted = try? await ways(executor(wallet))
            guard !Task.isCancelled else { return }
            if let quoted, !quoted.isEmpty { swapQuote = (command, quoted); return }
            try? await Task.sleep(for: .seconds(15))
        }
    }

    /// A Robinhood Chain buy or sale: Uniswap v4, v3 and Relay's swap quoted, again every 30 s, the best first.
    private func quoteStock(_ command: WalletCommand, _ symbol: String, usdc: Decimal?, sell: Decimal?) async {
        guard let wallet = previewWallet else { return }
        pricedCommand = command
        while !Task.isCancelled {
            let ways = try? await executor(wallet).stockQuotes(symbol, usdc: usdc, sell: sell)
            guard !Task.isCancelled else { return }
            if let ways, !ways.isEmpty { swapQuote = (command, ways); return }
            if swapQuote?.command != command { swapQuote = (command, []) }
            try? await Task.sleep(for: .seconds(15))
        }
    }

    /// What a deposit or a buy spends and where, and how much of it that place lacks; nil when it has it, or the move
    /// brings its own money (a source the user named).
    private func fundingNeed(_ c: WalletCommand) -> (short: Decimal, net: String)? {
        let amount: Decimal, net: String
        switch c {
        case .aave(true, let a?, let n), .morpho(true, let a?, let n), .buyOn(let n, _, let a?, nil): (amount, net) = (a, n)
        case .buyStock(_, let a?): (amount, net) = (a, "robinhood")
        case .lendDeposit("USDC", let a?), .kamino(true, "USDC", let a?), .buy(_, let a?), .jupiterDCA(_, let a?, _, _): (amount, net) = (a, "solana")
        default: return nil
        }
        let short = amount - (usdc(on: net) ?? 0)
        return short > 0 ? (short, net) : nil
    }

    /// One place pays all of it inside the move itself, one card: Solana for a move elsewhere, or one EVM network sending
    /// straight (EVMNetwork.source, as Executor.ensureEVM and buyOn sign it).
    private func oneSource(_ short: Decimal, _ net: String) -> Bool {
        net != "solana" && ((solana?.usdc ?? 0) >= short + Decimal(string: "0.1")!
            || EVMNetwork.source(arrive: short, onSolana: solana?.usdc ?? 0, target: net, held: { self.usdc(on: $0) }) != nil)
    }

    /// `intents`: every leg through NEAR Intents (a loan guard's top-up).
    func fundingLegs(_ short: Decimal, _ net: String, intents: Bool = false) -> [String]? {
        let evm = EVMNetwork.searched.map { FundingPlan.Place(key: $0.key, name: $0.name, usdc: usdc(on: $0.key) ?? 0) }
        return FundingPlan.legs(short: short, target: net, targetName: WalletCommand.placeName(net), solana: solana?.usdc ?? 0, evm: evm,
                                hyperliquid: hl?.withdrawable ?? 0, near: near, nearPrice: markets["NEAR"]?.markPx,
                                intents: intents ? Set(["base", "arbitrum", "ethereum"]) : nil)   // OneClick.Asset.usdc(onEVM:)
    }

    /// A move asking for more than its place holds, as the person said it: what there is in a line, and the ways on as
    /// cards — bring the rest from elsewhere first (the legs FundingPlan finds), take all there is, or top up. A buy or a
    /// deposit is counted in USDC; a swap or a sale in the token it gives. nil when there's enough, the move pays it
    /// within itself (one place sends straight), or the holding isn't known.
    func shortChoices(_ c: WalletCommand) -> (line: String, options: [ChatRouter.Option])? {
        if let (short, net) = fundingNeed(c), !oneSource(short, net) {
            let have = usdc(on: net) ?? 0, place = WalletCommand.placeName(net)
            var options: [ChatRouter.Option] = []
            if let legs = fundingLegs(short, net), !legs.isEmpty, WalletCommand.parse(c.summary) == c {
                options.append(ChatRouter.Option(title: say("Bring \(Fmt.num(short)) USDC to \(place) first", "Сначала довезти \(Fmt.num(short)) USDC на \(place)"),
                                                 comment: (legs + [c.summary]).joined(separator: " → "), command: (legs + [c.summary]).joined(separator: " then "),
                                                 recommended: true))
            }
            options += allThere(c, have: have, unit: "USDC", recommended: options.isEmpty)
            options.append(topUp(place))
            return (say("On \(place) there's \(Fmt.num(have)) USDC, and this asks \(Fmt.num(have + short)). Pick a way below.",
                        "На \(place) \(Fmt.num(have)) USDC, а нужно \(Fmt.num(have + short)). Выбери ниже, как быть."), options)
        }
        // «send all USDT on solana to …» with none there: said at once, not a card that fails at the signature.
        if case .sendToken(_, let token, nil, let net?) = c, held(token, on: net) == 0 {
            let place = WalletCommand.placeName(net)
            return (say("There's no \(token.uppercased()) on \(place) to send.", "На \(place) нет \(token.uppercased()) — отправлять нечего."), [topUp(place)])
        }
        let asked: (symbol: String, amount: Decimal, net: String)
        switch c {
        case .swapOn(let net, let from, _, let x?): asked = (from, x, net)
        case .sellOn(let net, let token, let x?, _): asked = (token, x, net)
        case .crossSwap(let from, let on, _, _, let x?): asked = (from, x, on)
        case .sell(let a, let x?): asked = (a.symbol, x, "solana")
        // «send 40 USDT on solana to Bybit» with no USDT there: said before a card that could only fail after Touch ID.
        case .sendToken(_, let token, let x?, let net?): asked = (token, x, net)
        default: return nil
        }
        guard let have = held(asked.symbol, on: asked.net), asked.amount > have else { return nil }
        let place = WalletCommand.placeName(asked.net), symbol = asked.symbol.uppercased()
        // USDC short on that network can be brought from elsewhere first, as for a buy.
        var bring: [ChatRouter.Option] = []
        if symbol == "USDC", let legs = fundingLegs(asked.amount - have, asked.net), !legs.isEmpty {
            bring = [ChatRouter.Option(title: say("Bring \(Fmt.num(asked.amount - have)) USDC to \(place) first", "Сначала довезти \(Fmt.num(asked.amount - have)) USDC на \(place)"),
                                       comment: (legs + [c.summary]).joined(separator: " → "), command: (legs + [c.summary]).joined(separator: " then "), recommended: true)]
        }
        // Dollars short on Solana where its USDC can buy them: the buy first, then the same move (it spends what the buy gave).
        let missing = (asked.amount - have).rounded(2, .up)
        if symbol != "USDC", Stablecoins.isDollar(symbol), asked.net == "solana", (solana?.usdc ?? 0) >= missing {
            let buy = "buy \(symbol) on solana for \(Fmt.num(missing)) USDC"
            bring = [ChatRouter.Option(title: say("Buy \(Fmt.num(missing)) \(symbol) for USDC first", "Сначала купить \(Fmt.num(missing)) \(symbol) за USDC"),
                                       comment: buy + " → " + c.summary, command: buy + " then " + c.summary, recommended: true)]
        }
        return (say("On \(place) there's \(Fmt.num(have, maxFraction: 6)) \(symbol), and this asks \(Fmt.num(asked.amount, maxFraction: 6)). Pick a way below.",
                    "На \(place) \(Fmt.num(have, maxFraction: 6)) \(symbol), а нужно \(Fmt.num(asked.amount, maxFraction: 6)). Выбери ниже, как быть."),
                bring + allThere(c, have: have, unit: symbol, recommended: bring.isEmpty) + [topUp(place)])
    }

    /// «All there is»: the same move for what the place holds, when that's worth a move.
    private func allThere(_ c: WalletCommand, have: Decimal, unit: String, recommended: Bool) -> [ChatRouter.Option] {
        let amount = unit == "USDC" ? have.rounded(2, .down) : have
        guard amount > 0, unit != "USDC" || amount >= Decimal(string: "0.5")! else { return [] }
        let all = c.with(amount: amount)
        guard all != c else { return [] }
        return [ChatRouter.Option(title: say("All there is: \(Fmt.num(amount, maxFraction: 6)) \(unit)", "Всё, что есть: \(Fmt.num(amount, maxFraction: 6)) \(unit)"),
                                  comment: all.summary, command: all.summary, recommended: recommended)]
    }

    private func topUp(_ place: String) -> ChatRouter.Option {
        ChatRouter.Option(title: say("Top up first", "Сначала пополнить"),
                          comment: say("Your addresses on the canvas; send the rest to \(place) and ask again.", "Адреса на холсте: пришли недостающее на \(place) и попроси снова."),
                          command: "top up", recommended: false)
    }

    /// What the wallet holds of a token at a place, as last read; nil when not known (a balance that isn't read here).
    func held(_ symbol: String, on net: String) -> Decimal? {
        let s = symbol.uppercased()
        if s == "USDC" { return usdc(on: net) }
        switch (net, s) {
        case ("solana", "SOL"): return solana?.sol
        case ("base", "ETH"): return base?.eth
        case ("robinhood", "ETH"): return robinhood?.eth
        // Solana's read lists every token held: one missing from it is none.
        case ("solana", _) where solana != nil: return solana?.tokens.first { $0.symbol.uppercased() == s || $0.contract == symbol }?.amount ?? 0
        default: return holdings.first { $0.chain == net && ($0.symbol.uppercased() == s || $0.contract.lowercased() == symbol.lowercased()) }?.amount
        }
    }

    /// All the wallet's free money together can't pay the move: said before a card that would fail.
    func fundingShortfall(_ c: WalletCommand) -> String? {
        guard let (short, net) = fundingNeed(c), !oneSource(short, net), fundingLegs(short, net) == nil else { return nil }
        var free: [(String, Decimal)] = [("Solana", solana?.usdc ?? 0)]
        free += EVMNetwork.searched.compactMap { n in usdc(on: n.key).flatMap { $0 > 0 ? (n.name, $0) : nil } }
        free.append(("Hyperliquid", hl?.withdrawable ?? 0))
        if let price = markets["NEAR"]?.markPx, near > 0 { free.append(("NEAR", near * price)) }
        let listed = free.filter { $0.1 >= Decimal(string: "0.01")! }.map { "\($0.0) \(Fmt.usd($0.1))" }.joined(separator: ", ")
        return say("This needs \(Fmt.num(short)) USDC more on \(WalletCommand.placeName(net)), and all the free money together isn't enough: \(listed). Top up, or say a smaller amount.",
                   "Нужно ещё \(Fmt.num(short)) USDC на \(WalletCommand.placeName(net)), а всех свободных денег не хватает: \(listed). Пополни или назови сумму меньше.")
    }

    /// USDC free at a place: Solana, Hyperliquid's withdrawable, each EVM network (Ethereum and Polygon from the tokens read).
    func usdc(on place: String) -> Decimal? {
        switch place {
        case "solana": solana?.usdc
        case "base": base?.usdc
        case "ethereum": heldUSDC("ethereum", EVMRPC.ethereumUSDC)
        case "polygon": heldUSDC("polygon", EVMRPC.polygonUSDC)
        case "arbitrum": arbitrumUSDC
        case "robinhood": robinhood?.usdg
        case "tempo": tempoUSDC
        case "hyperevm": hyperevmUSDC
        case "optimism": optimismUSDC
        case "bnb": bnbUSDC
        case "hyperliquid": hl?.withdrawable
        default: nil
        }
    }

    /// USDC read with the other networks' tokens; nil until they've been read.
    /// The USDT on one of USDT0's networks, for a move's card and its «none there»: what the node said before the card
    /// (`freshenSource`, kept 5 min), else the portfolio's. A wallet holding no token at all has no portfolio row to go
    /// by: its card for 5 USDT was drawn with none to move (found on the development copy's new wallet, 2026-10-13).
    func heldUSDT(_ chain: String) -> Decimal? {
        if let r = usdtRead, r.place == chain, Date().timeIntervalSince(r.at) < 300 { return r.amount }
        return EVMNetwork.named(chain).flatMap { USDT0.on($0.rpc.chainId) }.flatMap { heldUSDC(chain, $0.token) }
    }

    func heldUSDC(_ chain: String, _ contract: String) -> Decimal? {
        otherTokens.first { $0.chain == chain && $0.contract == contract }?.amount ?? (otherTokens.isEmpty ? nil : 0)
    }

    /// Gas for a network: Solana's USDC → Relay → the network's own coin at our address (half a dollar of USDC comes along).
    private func gasRoute(_ place: String, _ usd: Decimal) -> MoveRoute {
        // The network's own coin: HYPE on HyperEVM, POL on Polygon (the card said «ETH» on HyperEVM).
        let name = WalletCommand.placeName(place), coin = EVMNetwork.named(place)?.gasCoin ?? (place == "polygon" ? "POL" : "ETH")
        let fill: RouteFill = ["base": .base, "arbitrum": .arbitrum, "robinhood": .robinhood][place] ?? .relay
        return MoveRoute(title: "Gas · \(Fmt.usd(usd)) of \(coin) on \(name)",
                         footer: "One Solana signature for the Relay bridge: \(Fmt.usd(usd)) of \(coin) and half a dollar of USDC arrive at your own address on \(name). "
                            + "When Solana is short, Relay swaps \(name)'s own USDC for it there. Press Confirm.",
                         steps: [
            step("sol", "FROM · SOLANA", "\(Fmt.num(usd + Decimal(string: "0.58")!)) USDC", solana.map { "free: \(Fmt.num($0.usdc)) USDC" } ?? "", .solana,
                 money: moneyMove("USDC", on: "solana", by: -(usd + Decimal(string: "0.58")!))),
            step("relay", "BRIDGE · RELAY", "\(Fmt.usd(usd)) of \(coin)", "+ 0.5 USDC along · a few seconds", .relay),
            step(ModuleNetwork(place: place)?.logo ?? "eth", "GAS · \(name.uppercased())", "≈ \(Fmt.usd(usd)) of \(coin)", "for the fees of the next moves there", fill,
                 money: markets[coin].flatMap { $0.markPx > 0 ? moneyMove(coin, on: place, by: usd / $0.markPx, approx: true) : nil } ?? []),
        ])
    }

    /// One EVM network → Relay → another, both our own address: no stop on Solana.
    /// `cctp`: through Circle's CCTP as asked, whatever Relay would land.
    /// `ahead`: for a step of a chain, what the steps before it add to the dollars on `from` (or take off them): «all»
    /// is then what will be there at its turn, said with «≈».
    private func bridgeRoute(_ from: String, _ to: String, _ amount: Decimal?, cctp: Bool = false, ahead: DollarsAhead = DollarsAhead()) -> MoveRoute {
        let a = WalletCommand.placeName(from), b = WalletCommand.placeName(to), stable = to == "robinhood" ? "USDG" : "USDC"
        let quoted = cctp ? nil : swapQuote.flatMap { $0.command == .bridge(from: from, to: to, amount) ? $0.ways : nil }
        // Marked when the figure is what the steps before leave: «all» of it, or an amount they don't cover.
        let (moving, mark) = Self.movingAtTurn(amount, held: usdc(on: from), ahead: ahead)
        func fill(_ place: String) -> RouteFill { RouteFill(rawValue: place) ?? .relay }
        let shown = moving.map { mark + Fmt.num($0) } ?? "all"
        return MoveRoute(title: "Move \(shown) USDC · \(a) → \(b)",
                         footer: (cctp ? "Circle's CCTP: an exact approve and the burn on \(a) (one transaction where it batches); Circle mints on \(b) itself, "
                                       + "fast-transfer fee plus its gas, a minute or so. "
                                       : "An exact approve and the bridge's deposit on \(a), checked field by field before signing: Relay, unless NEAR Intents' 1Click "
                                       + "or Circle's CCTP lands more right then. ")
                            + "It pays only your own address on \(b). Press Confirm.",
                         steps: [
            step(ModuleNetwork(place: from)?.logo ?? "eth", "FROM · \(a.uppercased())", "\(shown) USDC", "USDC on \(a)", fill(from),
                 money: moneyMove("USDC", on: from, by: moving.map { -$0 })),
            cctp ? step("usdc", "BURN & MINT · CIRCLE'S CCTP", "\(shown) USDC", "≈ 1.3 bp + ≈ $0.08 of gas · Circle mints there", .relay)
                 : bridgeStep(quoted, title: "\(shown) USDC", fallback: ("relay", "BRIDGE · RELAY", "≈ $0.03 · a few seconds · no stop on Solana")),
            step(ModuleNetwork(place: to)?.logo ?? "eth", "TO · \(b.uppercased())", bridgeLands(quoted) ?? "\(Self.landsMark(mark))\(moving.map { Fmt.num($0) } ?? "all") \(stable)", "your own address ✓", fill(to),
                 money: moving.map { moneyMove(stable, on: to, by: $0, approx: true) } ?? []),
        ])
    }

    /// «move N USDC from A to B via NEAR Intents»: 1Click's deposit address, checked against what 1Click bound to it.
    private func intentsRoute(_ from: String, _ to: String, _ amount: Decimal?, ahead: DollarsAhead = DollarsAhead()) -> MoveRoute {
        let a = WalletCommand.placeName(from), b = WalletCommand.placeName(to)
        // The amount asked is the amount signed (a step before it in a chain may bring it); all of it = what's there
        // at its turn: now, or with what the steps before it bring.
        let (have, mark) = Self.dollarsAtTurn(held: usdc(on: from), ahead: ahead), moving = amount ?? have
        let shown = moving.map { (amount == nil ? mark : "") + Fmt.num($0) } ?? "all"
        func fill(_ place: String) -> RouteFill { RouteFill(rawValue: place) ?? .relay }
        return MoveRoute(title: "Move \(shown) USDC · \(a) → \(b) · NEAR Intents",
                         footer: "NEAR Intents' 1Click: USDC goes to a deposit address its quote names, after 1Click confirms that address pays "
                            + "your own address on \(b) and refunds to \(a). Its solvers deliver in about a minute. Press Confirm.",
                         steps: [
            step(ModuleNetwork(place: from)?.logo ?? "eth", "FROM · \(a.uppercased())", "\(shown) USDC", "USDC on \(a)", fill(from),
                 money: moneyMove("USDC", on: from, by: moving.map { -$0 })),
            step("near", "BRIDGE · NEAR INTENTS", "\(shown) USDC", "1Click · ≈ a minute · deposit checked first", .near),
            step(ModuleNetwork(place: to)?.logo ?? "eth", "TO · \(b.uppercased())", "\(Self.landsMark(amount == nil ? mark : ""))\(moving.map { Fmt.num($0) } ?? "all") USDC", "your own address ✓", fill(to),
                 money: moving.map { moneyMove("USDC", on: to, by: $0, approx: true) } ?? []),
        ])
    }

    static func bridgeName(_ way: String) -> String { ["relay": "Relay", "cctp": "CCTP", "1click": "NEAR Intents", "layerzero": "LayerZero"][way] ?? way }

    /// What the bridge a move goes by lands, once quoted («≈ 0.9785 USDC»): the route's last step says it.
    private func bridgeLands(_ ways: [BridgeWay]?) -> String? { ways?.first?.gets.components(separatedBy: " · ").first }

    /// The bridge step of a move between networks, once its bridges are quoted (quoteBridges): the one the move goes by
    /// with what it lands, then a row for each bridge — what it costs and how long it takes. `fallback` until then.
    private func bridgeStep(_ ways: [BridgeWay]?, title: String, fallback: (logo: String, label: String, line: String)) -> ActivityBubble {
        guard let ways, let taken = ways.first else { return step(fallback.logo, fallback.label, title, fallback.line, .relay) }
        // «≈ 99.96 USDT · $0.04 · ≈ 3 s»: what lands is the step's title, the rest the bridge's row.
        func parts(_ w: BridgeWay) -> [String] { w.gets.components(separatedBy: " · ") }
        let rows = ways.map { "\(Self.bridgeName($0.way))\t" + parts($0).dropFirst().joined(separator: " · ") }
        return ActivityBubble(kind: "step", label: "BRIDGE · \(Self.bridgeName(taken.way).uppercased())", title: parts(taken).first ?? title,
                              lines: rows + ["prices now · asked again before signing"],
                              logo: ["cctp": "usdc", "1click": "near", "layerzero": "usdt"][taken.way] ?? "relay", fill: .relay, money: nil)
    }

    /// USDT from one of USDT0's networks to another, both our own address: Relay's swap of it, or — asked for by name —
    /// Tether's own bridge on LayerZero, the same amount for cents of gas after its wait.
    private func usdtRoute(_ command: WalletCommand, _ from: String, _ to: String, _ amount: Decimal?, layerZero: Bool) -> MoveRoute {
        let a = WalletCommand.placeName(from), b = WalletCommand.placeName(to)
        let source = EVMNetwork.named(from), usdt0 = source.flatMap { USDT0.on($0.rpc.chainId) }
        let have = heldUSDT(from), moving = amount.map { min($0, have ?? $0) } ?? have
        let there = EVMNetwork.named(to).flatMap { USDT0.on($0.rpc.chainId) }.flatMap { heldUSDC(to, $0.token) }
        func fill(_ place: String) -> RouteFill { RouteFill(rawValue: place) ?? .relay }
        let shown = moving.map { Fmt.num($0) } ?? "all", wait = usdt0.map { USDT0.wait($0.minutes) } ?? "a while"
        let footer = layerZero
            ? "Tether's own bridge, USDT0 on LayerZero: \(usdt0?.approves == true ? "an exact approve, then " : "")one call on \(a) sends the USDT with LayerZero's fee in "
                + "\(source?.gasCoin ?? "ETH"), and the same amount is minted on \(b) in \(wait) — in transit on the portfolio until then. "
            : "Relay's swap of USDT for USDT: an exact approve and its deposit on \(a), checked before signing, seconds. Tether's own bridge on LayerZero "
                + "moves it for cents of gas but takes \(wait): say «via LayerZero» for it. "
        let quoted = swapQuote.flatMap { $0.command == command ? $0.ways : nil }
        return MoveRoute(title: "Move \(shown) USDT · \(a) → \(b)", footer: footer + "It pays only your own address on \(b). Press Confirm.", steps: [
            step(ModuleNetwork(place: from)?.logo ?? "eth", "FROM · \(a.uppercased())", "\(shown) USDT", "USDT on \(a)", fill(from),
                 money: have.flatMap { h in moving.map { [MoneyMove(place: a, symbol: "USDT", was: h, after: max(0, h - $0))] } } ?? []),
            bridgeStep(quoted, title: "\(shown) USDT",
                       fallback: layerZero ? ("usdt", "BRIDGE · LAYERZERO", "Tether's USDT0 · cents of gas · \(wait)") : ("relay", "BRIDGE · RELAY", "a few cents · seconds")),
            step(ModuleNetwork(place: to)?.logo ?? "eth", "TO · \(b.uppercased())", bridgeLands(quoted) ?? "≈ \(shown) USDT", "your own address ✓", fill(to),
                 money: there.flatMap { t in moving.map { [MoneyMove(place: b, symbol: "USDT", was: t, after: t + $0, approx: !layerZero)] } } ?? []),
        ])
    }

    /// Solana → Relay → our own address on Base, Arbitrum or Robinhood Chain.
    private func outRoute(to place: String, amount: Decimal) -> MoveRoute {
        let name = WalletCommand.placeName(place)
        let stable = place == "robinhood" ? "USDG" : "USDC"
        let there = place == "robinhood" ? robinhood?.usdg : place == "hyperliquid" ? hl.map { $0.withdrawable + $0.spotUSDC } : usdc(on: place)
        let fill = RouteFill(rawValue: place) ?? .relay
        return MoveRoute(title: "Move \(Fmt.num(amount)) USDC · Solana → \(name)",
                         footer: "One Solana signature for the Relay bridge, checked and simulated before it’s signed; it pays only your own address on \(name). Press Confirm.",
                         steps: [
            step("sol", "FROM · SOLANA", "\(Fmt.num(amount)) USDC", "USDC on Solana", .solana, money: moneyMove("USDC", on: "solana", by: -amount)),
            step("relay", "BRIDGE · RELAY", "\(Fmt.num(amount)) USDC", place == "tempo" ? "a few seconds · fees there come out of the USDC"
                 : place == "hyperliquid" ? "a few seconds · a first deposit pays Hyperliquid's ≈ $1 opening fee"
                 : "a few seconds · + \(EVMNetwork.named(place)?.gasCoin ?? "ETH") for gas when there's none", .relay),
            step(ModuleNetwork(place: place)?.logo ?? place, "TO · \(name.uppercased())", "≈ \(Fmt.num(amount)) \(stable)",
                 "your own address ✓", fill, money: there == nil ? [] : moneyMove(stable, on: place, by: amount, approx: true)),
        ])
    }

    /// Aave or Morpho on a network other than Base: USDC and gas already there are used, Solana brings only what's
    /// missing (ensureEVM); the executor checks everything before signing.
    func lendingRoute(_ amount: Decimal, morpho: Bool, network: String, ahead: [String: Decimal] = [:]) -> MoveRoute {
        let name = WalletCommand.placeName(network), coin = network == "polygon" ? "POL" : "ETH"
        let protocolName = morpho ? "Morpho" : "Aave"
        let (have, later) = dollars(on: network, ahead), short = max(0, amount - have)
        let gas = otherTokens.first { $0.chain == network && $0.native }?.amount ?? 0
        let needGas = gas < EVMNetwork.named(network).map { Decimal($0.gasFloor) / 1_000_000_000_000_000_000 } ?? 0
        let from = short > 0 || needGas
            ? [step("sol", "FROM · SOLANA", "\(Fmt.num(max(short, Decimal(string: "0.5")!))) USDC",
                    (have > 0 ? "\(Fmt.num(have)) \(later ? "on \(name) by its turn" : "already on \(name)") · " : "") + (solana.map { "free: \(Fmt.num($0.usdc)) USDC" } ?? ""), .solana,
                    money: moneyMove("USDC", on: "solana", by: -max(short, Decimal(string: "0.5")!))),
               step("relay", "BRIDGE · RELAY", "USDC → \(name)", needGas ? "+ \(coin) for gas · ≈ 2 s" : "≈ 2 s", .relay,
                    money: later ? [] : moneyMove("USDC", on: network, by: max(short, Decimal(string: "0.5")!), approx: true))]
            : [step(ModuleNetwork(place: network)?.logo ?? "eth", "ON \(name.uppercased())", "\(later ? "≈ " : "")\(Fmt.num(have)) USDC", later ? "there by its turn, gas too" : "already there, gas too",
                    RouteFill(rawValue: network) ?? .relay, money: later ? [] : moneyMove("USDC", on: network, by: -amount))]
        return MoveRoute(title: "\(protocolName) · \(morpho ? "deposit" : "lend") \(Fmt.num(amount)) USDC on \(name)",
                         footer: (from.count > 1 ? "What's missing on \(name) comes from Solana over Relay, with \(coin) for gas when there's none; then two" : "Two")
                            + " \(name) transactions: approve exactly \(Fmt.num(amount)) USDC, then \(morpho ? "deposit; the shares come to this wallet only" : "supply"). "
                            + "\(morpho ? "The vault's asset is" : "Pool and aToken are") re-read from \(name) first"
                            + (network == "ethereum" ? "; Ethereum's gas changes by the hour (cents to dollars): ask the chat «how much is gas?» for today's" : "") + ". Press Confirm.",
                         steps: from + [
            approve("\(Fmt.num(amount)) USDC", for: protocolName, logo: morpho ? "morpho" : "aave", morpho ? .morpho : .aave),
            morpho ? step("morpho", "MORPHO · \(name.uppercased())", "\(Fmt.num(amount)) USDC", "rate from the vault", .morpho,
                          money: vaultMove("Morpho", "USDC", was: lentElsewhere("Morpho", on: network), by: amount))
                   : step("aave", "AAVE V3 · \(name.uppercased())", "\(Fmt.num(amount)) USDC", "rate from the pool", .aave,
                          money: vaultMove("Aave", "USDC", was: lentElsewhere("Aave", on: network), by: amount)),
        ])
    }

    /// `ahead`: for a step of a chain that moves the network's own idle dollars, what the steps before it leave of them.
    private func backRoute(from place: String, amount: Decimal?, network: String = "base", ahead: DollarsAhead = DollarsAhead()) -> MoveRoute {
        if network != "base" {
            let name = WalletCommand.placeName(network), lending = place == "aave" || place == "morpho"
            let what = place == "aave" ? "Aave" : "Morpho"
            let held = lending ? nil : usdc(on: network).map { max(0, $0 + ahead.by) }
            let lent = lending ? lentElsewhere(what, on: network) : 0
            let (x, mark) = lending ? (amount ?? (lent > 0 ? lent : nil), "") : Self.movingAtTurn(amount, held: usdc(on: network), ahead: ahead)
            let moving = x.map { mark + Fmt.num($0) } ?? "all"
            let from = lending
                ? step(place, "FROM · \(what.uppercased()) ON \(name.uppercased())", "\(moving) USDC", "with the interest", place == "aave" ? .aave : .morpho,
                       money: vaultMove(what, "USDC", was: lent, by: x.map { -$0 }))
                : step(ModuleNetwork(place: network)?.logo ?? "eth", "FROM · \(name.uppercased())", "\(moving) USDC",
                       held.map { "free there: \(Fmt.num($0)) USDC" } ?? "free USDC", RouteFill(rawValue: network) ?? .relay,
                       money: moneyMove("USDC", on: network, by: x.map { -$0 }))
            return MoveRoute(title: lending ? "\(what) · withdraw \(moving) USDC on \(name) to Solana" : "\(name) · \(moving) USDC to Solana",
                             footer: (lending ? "Three \(name) transactions: withdraw from \(what), an exact approve and Relay’s deposit"
                                              : "Two \(name) transactions: an exact approve and Relay’s deposit")
                                + " — checked field by field before signing. Press Confirm.", steps: [
                from,
                approve("\(moving) USDC", for: "Relay", logo: "relay", .relay),
                step("relay", "BRIDGE · RELAY", "\(moving) USDC", "a few seconds", .relay),
                step("sol", "TO · SOLANA", "\(Self.landsMark(mark))\(x.map { Fmt.num($0) } ?? "all") USDC", "your own address ✓", .solana, money: x.map { moneyMove("USDC", on: "solana", by: $0, approx: true) } ?? []),
            ])
        }
        // A network's own idle dollars are what the steps before leave of them; a deposit is what it is.
        let idle = place != "aave" && place != "morpho"
        let free = place == "arbitrum" ? arbitrumUSDC : place == "robinhood" ? robinhood?.usdg : base?.usdc
        let available = idle ? free.map { max(0, $0 + ahead.by) } : place == "aave" ? base?.aave : base?.morpho
        // «≈» or «≥» before a figure the steps before make: «all» of it, or an amount they don't cover.
        let (moving, est) = idle ? Self.movingAtTurn(amount, held: free, ahead: ahead) : (amount.map { min($0, available ?? $0) } ?? available, "")
        let chainName = place == "arbitrum" ? "Arbitrum" : place == "robinhood" ? "Robinhood Chain" : "Base"
        // What leaves: the amount moved, the place's balance now → after in the money box.
        let stable = place == "robinhood" ? "USDG" : "USDC"
        let leaves = available.flatMap { a in moving.map { [MoneyMove(place: place == "aave" ? "Aave" : place == "morpho" ? "Morpho" : chainName, symbol: stable, was: a, after: max(0, a - $0))] } } ?? []
        let from = place == "morpho"
            ? step("morpho", "FROM · MORPHO ON BASE", moving.map { "\(Fmt.num($0)) USDC" } ?? "—",
                   morphoAPY.map { "earning ≈ \(Fmt.num($0))% until now" } ?? "with the interest", .morpho, money: leaves)
            : place == "aave"
            ? step("aave", "FROM · AAVE ON BASE", moving.map { "\(Fmt.num($0)) USDC" } ?? "—",
                   aaveAPY.map { "earning ≈ \(Fmt.num($0.rounded(2, .plain)))% until now" } ?? "with the interest", .aave, money: leaves)
            : step(place == "arbitrum" ? "arb" : place == "robinhood" ? "robinhood" : "base", "FROM · \(chainName.uppercased())",
                   moving.map { "\(est)\(Fmt.num($0)) \(stable)" } ?? "—",
                   "idle \(stable)", place == "arbitrum" ? .arbitrum : place == "robinhood" ? .robinhood : .base, money: leaves)
        return MoveRoute(title: place == "aave" || place == "morpho" ? "\(place == "aave" ? "Aave" : "Morpho") · withdraw \(moving.map { Fmt.num($0) } ?? "all") USDC to Solana" : "\(chainName) · \(moving.map { est + Fmt.num($0) } ?? "all") USDC to Solana",
                         footer: (place == "aave" || place == "morpho" ? "Three Base transactions: withdraw from \(place == "aave" ? "Aave" : "Morpho"), an exact approve and Relay’s deposit" : "Two \(chainName) transactions: an exact approve and Relay’s deposit")
                            + " — checked field by field before signing. Press Confirm.", steps: [
            from,
            approve(moving.map { "\(est)\(Fmt.num($0)) \(stable)" } ?? "all of it", for: "Relay", logo: "relay", .relay),
            step("relay", "BRIDGE · RELAY", moving.map { "\(est)\(Fmt.num($0)) \(stable)" } ?? "—", "≈ $0.02 · a few seconds", .relay),
            step("sol", "TO · SOLANA", moving.map { "\(Self.landsMark(est))\(Fmt.num($0)) USDC" } ?? "—",
                 "your own address ✓", .solana, money: moving.map { moneyMove("USDC", on: "solana", by: $0, approx: true) } ?? []),
        ])
    }
}

/// A confirmed move while it runs: the route as it was confirmed, pulsing, and the step ihatecrypto is on. It turns into
/// the executed (or failed) board when the move ends, so the canvas never goes blank in between.
struct RunningBoard: View {
    @Environment(Workspace.self) private var ws

    var body: some View {
        if let run = ws.runningAction {
            // The chain's steps still to come stay after this move's cards, as they were drawn under Confirm: the
            // route doesn't lose its tail and re-lay its cards smaller or bigger while the move runs.
            let ahead = ws.chainSteps()
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text((ws.chainProgress.map { ws.say("Step \($0.step) of \($0.of) · ", "Шаг \($0.step) из \($0.of) · ", "Paso \($0.step) de \($0.of) · ") } ?? "") + run.title).font(.ui(14, .semibold))
                    StatusChip(text: "in progress", tint: Brand.accentInk)
                    ProgressView().controlSize(.small)
                }
                if !run.steps.isEmpty {
                    RouteCards(steps: run.steps + ahead, current: Self.currentStep(run.steps, run.lines))
                }
                if let prompt = SignerActivity.shared.ledger {
                    // The Ledger's turn: what to do on the device, in the words of the step it is on.
                    HStack(spacing: 12) {
                        LedgerGlyph(size: 34).colorInvert()
                        VStack(alignment: .leading, spacing: 1) {
                            Text(ws.say("Confirm on your Ledger: \(run.title)", "Подтверди на Ledger: \(run.title)")).font(.ui(13, .semibold)).lineLimit(1)
                            Text(prompt).font(.ui(10.5)).opacity(0.85).lineLimit(2)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "hand.point.up.left.fill").font(.system(size: 20, weight: .medium))
                    }
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .frame(maxWidth: 560, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.black))
                    .transition(.opacity)
                } else if SignerActivity.shared.waiting > 0 {
                    // What is being signed, with the coin: the system's own window says it in the signer's words.
                    HStack(spacing: 10) {
                        BrandLogo(size: 30, mood: .waiting)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(ws.say("Sign with \(Presence.signName): \(run.title)", "Подпиши \(Presence.signRuIns): \(run.title)")).font(.ui(13, .semibold)).lineLimit(1)
                            Text(AppLock.shared.codeSigns ? ws.say("Type your 6-digit code in the chat field. It covers this move only.",
                                                                   "Введи 6-значный код в поле чата. Подпись — только на это действие.")
                                 : Presence.touchID ? ws.say("Touch the sensor, or type your Mac password if it asks. It covers this move only.",
                                                         "Приложи палец к датчику или введи пароль Mac, если спросит. Подпись — только на это действие.")
                                 : ws.say("Type your Mac password when macOS asks. It covers this move only.",
                                          "Введи пароль от Mac, когда macOS спросит. Подпись — только на это действие."))
                                .font(.ui(10.5)).opacity(0.85).lineLimit(2)
                        }
                        Spacer(minLength: 0)
                        Image(systemName: Presence.signIcon).font(.system(size: 22, weight: .medium))
                    }
                    .foregroundStyle(Brand.onAccent)
                    .padding(.horizontal, 12).padding(.vertical, 9)
                    .frame(maxWidth: 560, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Brand.accent))
                    .transition(.opacity)
                }
                TimelineView(.periodic(from: run.started, by: 1)) { t in
                    Label("\(run.lines.last ?? "Signing") · \(Int(t.date.timeIntervalSince(run.started))) s", systemImage: "bolt.fill")
                        .font(.ui(10)).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            .frame(width: max(470, RouteCards.width(run.steps.count + ahead.count)), alignment: .leading)
            .transition(.opacity)
            .animation(.snappy, value: SignerActivity.shared.atDevice)
        }
    }

    /// The step the move is on: the furthest one whose place («Morpho», «Relay», «Solana») a report has named.
    // ponytail: matches place names in the executor's lines; a line quoting the destination early lights it up early.
    static func currentStep(_ steps: [ActivityBubble], _ lines: [String]) -> Int {
        let said = lines.joined(separator: " ").lowercased()
        var current = 0
        for (i, step) in steps.enumerated() {
            let place = step.label.components(separatedBy: "·").last?.trimmingCharacters(in: .whitespaces)
                .split(separator: " ").first.map { $0.lowercased() } ?? ""
            // A place, not a number: «LOCKED · 4 DAYS» or «ARRIVES · ≈ 30–40 S» mustn't light up at any «4» in a report.
            if place.first?.isLetter == true, said.contains(place) { current = i }
        }
        return current
    }
}

/// Closing an open position, waiting for «do it»: the price line runs to its flag with what it comes to, and the USDC
/// goes back to the trading balance.
struct PositionMoveBoard: View {
    @Environment(Workspace.self) private var ws

    var body: some View {
        if case .position(.close(let share), let coin)? = ws.pendingAction, let route = ws.closeRoute(share, coin: coin) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text(route.title).font(.ui(14, .semibold))
                    StatusChip(text: "waiting for the signature", tint: Brand.profit).fixedSize()
                    Spacer(minLength: 12)
                    PendingButtons()
                }
                RouteCards(steps: route.steps, build: true)
            }
            .transition(.opacity)
        }
    }
}

extension Workspace {
    /// A close as the canvas draws it: waiting for Confirm, while it goes through, and as Done or Failed after.
    func closeRoute(_ share: Decimal, coin: String) -> (title: String, steps: [ActivityBubble])? {
        guard let p = positions.first(where: { $0.coin == coin }) else { return nil }
        let name = coin.hasPrefix("xyz:") ? String(coin.dropFirst(4)) : coin
        let side = p.size > 0 ? "long" : "short"
        let pnl = p.unrealizedPnl * share
        return ("Close \(share == 1 ? "" : Fmt.pct(share * 100) + " of ")\(name) \(side)", [
            ActivityBubble(kind: "step", label: "CLOSE · \(name.uppercased()) \(side.uppercased())", title: "\(pnl < 0 ? "−" : "+")\(Fmt.usd(abs(pnl)))",
                           lines: ["share\t\(Fmt.pct(share * 100))", "size\t\(Fmt.num(abs(p.size) * share, maxFraction: 6)) \(name)", "entry\t\(Fmt.price(p.entry))"]
                               + (markets[coin].map { ["now\t≈ \(Fmt.price($0.markPx))"] } ?? []),
                           logo: TokenLogo.name(forAsset: coin) ?? "hype", fill: .hyperliquid),
            ActivityBubble(kind: "step", label: "TO · HYPERLIQUID", title: "USDC", lines: ["back to the trading balance"], logo: "hype", fill: .hyperliquid),
        ])
    }
}

/// A move of money waiting for «do it», drawn as its route; a USDC transfer to a saved address too.
struct WithdrawBoard: View {
    @Environment(Workspace.self) private var ws

    var body: some View {
        switch ws.pendingAction {
        case .wallet(let command)?:
            board(ws.route(command) ?? ws.fallbackRoute(command), command)
                // Again on Refresh (quoteRound).
                .task(id: QuoteRun(command: command, round: ws.quoteRound)) { await ws.quoteSwap(command) }
                // P3: what a swap through NEAR Intents would get privately, for the switch over Confirm.
                .task(id: command.summary) { await ws.quotePrivateTwin() }
        case .transfer(let entry, let amount)?:
            board(ws.transferRoute(entry, amount), nil)
                // P3: what the same send would cost privately, for the switch over Confirm.
                .task(id: "\(entry.id) \(amount)") { await ws.quotePrivateTwin() }
        default:
            EmptyView()
        }
    }

    private func board(_ route: MoveRoute, _ command: WalletCommand?) -> some View {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        // A chain says which of its steps this card is, in the title's own size: the chat says «five
                        // steps», and the canvas showed one move with nothing to tell it was the first of them.
                        // It takes the row's width before the gap does, and wraps whole when it still doesn't fit:
                        // two lines cut in the middle read «≈ 0.001…Arbitrum».
                        Text((ws.chainProgress.map { "Step \($0.step) of \($0.of) · " } ?? "") + route.title).font(.ui(14, .semibold))
                            .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
                        StatusChip(text: "waiting for the signature", tint: Brand.profit).fixedSize()
                        Spacer(minLength: 12)
                        PendingButtons()
                    }
                    if case .multisigCreate? = command { MultisigSetupCard() } else {
                        RouteCards(steps: route.steps + ws.chainSteps() + ws.agentNextSteps(), footer: route.footer, pending: command, build: true)
                    }
                    // What will be signed and what's checked: read before Confirm, so it reads as text, not as fine print.
                    Label(route.footer, systemImage: "signature").font(.ui(12)).foregroundStyle(.primary.opacity(0.78)).lineSpacing(2)
                        .frame(maxWidth: 560, alignment: .leading)
                }
                if let warning = route.warning {
                    Label(warning, systemImage: "exclamationmark.triangle").font(.ui(10)).foregroundStyle(Brand.jevInk)
                }
            }
            .frame(width: max(470, RouteCards.width(route.steps.count)), alignment: .leading)
            .transition(.opacity)
    }
}

extension Workspace {
    static let help = "I didn’t catch what to do. For example: “deposit 1 USDC into Jupiter”, “long ETH risk $5 by the book”, “send 5 USDC to Bybit”, “where to keep USDC”, “alert me when ETH is below 2,500”."

    /// Why a move can't go to the recipient it names, said before any card: the name isn't in Addresses, is saved on
    /// another network, needs a memo, isn't confirmed, or the way there is switched off. nil for a move that can be
    /// paid, or has no recipient. It reads no balance.
    func recipientRefusal(_ command: WalletCommand) -> String? {
        do {
            switch command {
            case .sendPrivately(let name, let token, _, let network):
                _ = try privateRecipient(name, token: token, network: network)
            case .swapPrivately, .limitOrder, .limitOrders, .limitCancel:
                return privateSwapRefusal(command)
            case .agentCreate:
                // This Mac keeps one agent wallet (agentwallet.json): a second one was drawn as a card and refused only
                // after Confirm (agentCreate refuses the same two cases).
                if let a = agentWallet {
                    if let near = nearAddress, a.owner != near {
                        return say("This Mac's one agent wallet belongs to another wallet: switch to it to use it.",
                                   "Кошелёк агента на этом Mac один, и он у другого кошелька: переключись на него.")
                    }
                    if NodeStore.agentGrant != nil {
                        return say("You already have an agent wallet, $\(Fmt.num(a.dailyUSD)) a day, the one this Mac keeps: fund it, send from it or freeze it.",
                                   "Кошелёк агента уже есть, $\(Fmt.num(a.dailyUSD)) в день, на этом Mac он один: пополни его, отправь с него или заморозь.")
                    }
                }
            case .sendToken(let name, let token, let amount, let network):
                if try acrossRecipient(name, token: token, network: network) != nil {
                    guard amount != nil else { throw ExecutionError("Say how much \(token.uppercased()): there's none in this wallet to send all of — it's bought with USDC on the way.") }
                } else {
                    _ = try tokenRecipient(name, network: network)
                }
            case .sendNear(let name, _), .closeNear(let name), .sendSol(let name, _):
                let network: AddressCheck.Network = if case .sendSol = command { .solana } else { .near }
                guard let entry = savedAddress(name, on: network) else {
                    return "There’s no \(network.title) address “\(name)” in Addresses. Save it first, e.g. “save <address> as \(name) on \(network.rawValue)”."
                }
                guard entry.memo.isEmpty else {
                    return "“\(entry.name)” needs a memo / tag, and ihatecrypto can’t add one to this transfer — send it from the exchange’s app instead."
                }
                try requireConfirmed(entry)
            default:
                break
            }
        } catch {
            return error.localizedDescription
        }
        return nil
    }

    /// The first later step of a chain that can never run, by its number in the chain, and why: its recipient can't be
    /// paid (recipientRefusal; a plain transfer's own checks, transferRecipient). The chain's one Confirm would carry
    /// out the steps before it and stop there, so the chain is refused before its first card (the owner, 2026-11-10).
    /// The first step says its own refusal when it runs. Nothing is judged after a step that may make the recipient a
    /// later one names: a multisig being made, or a step that isn't a money move (an address being saved): «make a
    /// multisig then send 10 USDC to Multisig» goes on as before.
    /// ponytail: only recipients are judged; a later step whose module is off or whose key is missing still stops the
    /// chain when it's reached (moduleRefusal, missingKey could join here).
    func unrunnableStep(_ steps: [String]) -> (number: Int, why: String)? {
        for (k, step) in steps.enumerated() {
            guard let command = WalletCommand.parse(step) else { return nil }
            if case .multisigCreate = command { return nil }
            guard k > 0 else { continue }
            if let why = recipientRefusal(command) { return (k + 1, why) }
            if case .sendTo(let name, let amount, let network) = command {
                do { _ = try transferRecipient(amount, to: name, network: network) } catch { return (k + 1, error.localizedDescription) }
            }
        }
        return nil
    }

    /// One path for every wallet command, typed or read by the model: a missing amount is asked for and remembered;
    /// money moves only after «do it» on the drawn route.
    /// `quiet`: a step of a chain; its card shows, the chain's own line already said what it is.
    func handleWallet(_ command: WalletCommand, note: String? = nil, quiet: Bool = false) async {
        // A Solana token named by its mint: looked up first, and only with Safe search off (TokensUI.swift).
        var command = command
        switch command {
        case .buy(let a, let u) where !a.resolved:
            guard let token = await spotToken(a, note: note) else { return }
            command = .buy(token, usdc: u)
        case .sell(let a, let x) where !a.resolved:
            guard let token = await spotToken(a, note: note) else { return }
            command = .sell(token, amount: x)
        case .jupiterDCA(let a, let u, let o, let e) where !a.resolved:
            guard let token = await spotToken(a, note: note) else { return }
            command = .jupiterDCA(token, usdc: u, orders: o, every: e)
        case .jupiterDCACancel(let a?) where !a.resolved:
            guard let token = await spotToken(a, note: note) else { return }
            command = .jupiterDCACancel(token)
        // Both sides of a Solana swap checked as a buy is, before the card draws.
        case .swapOn("solana", let a, let b, _):
            guard await solanaAsset(a, note: note) != nil, await solanaAsset(b, note: note) != nil else { return }
        default: break
        }
        updateActivity { $0.understood = command.summary }
        if let missing = missingKey(for: command) { reply(missing, note: note); return }   // a key wallet without this chain (Wallets.swift)
        if let off = moduleRefusal(command) { reply(off, note: note); return }   // switched off in Settings › Modules
        if case .sendTo(let name, let amount, let net) = command { prepareTransfer(amount, to: name, network: net, note: note, quiet: quiet); return }
        if case .pay = command { await preparePayment(command, note: note); return }
        if case .claimRewards = command { await prepareClaim(command, note: note); return }
        if case .sweepRewards = command { await prepareClaim(command, note: note); return }
        if case .multisigCreate = command { await prepareMultisig(command, note: note); return }
        if case .multisigSend = command { await prepareMultisigSend(command, note: note); return }
        if case .multisigShow = command { showMultisig(note: note); return }
        if case .showApprovals = command {
            withAnimation(StudioView.spring) { detail = "approvals" }
            reply(say("Your token approvals are on the canvas: who may still spend what, on each network. Revoke sets one to zero.",
                      "Разрешения на холсте: кто ещё может тратить твои токены, по сетям. Revoke обнуляет одно."), note: note)
            return
        }
        if case .receive = command {
            withAnimation(StudioView.spring) { showReceive = true }
            // Short: the board holds the networks, the ways and the whole address (a cut «…» address read as one to copy).
            reply(say("The top-up board is on the canvas: pick the network and the way, then send from an exchange or another wallet on that network. I’ll tell you when it arrives, usually within 30 s.",
                      "Доска пополнения на холсте: выбери сеть и способ и отправь с биржи или другого кошелька именно в этой сети. Скажу, когда деньги придут, обычно за 30 с.",
                      "El panel para recargar está en el lienzo: elige la red y la forma, y envía desde un exchange u otra billetera en esa red. Te aviso cuando llegue, normalmente en 30 s."), note: note)
            return
        }
        if let why = recipientRefusal(command) { reply(why, note: note); return }
        if let question = command.amountQuestion {
            awaitingAmount = command
            reply(say(question, "Сколько? Напиши число.") + amountHint(command), note: note)
            return
        }
        // Nothing to sign: 1Click's deposit address goes on the canvas at once.
        if case .receiveAcross(let net, let token, let amount?) = command { await prepareReceiveAcross(net, token, amount, note: note); return }
        // Jupiter's DCA: the swaps when none were named, and Jupiter's own minimums before a card that would fail.
        if case .jupiterDCA(let a, let u?, let o, let e) = command {
            let orders = o ?? WalletCommand.jupiterDCAOrders(for: u)
            if let problem = WalletCommand.jupiterDCAProblem(usdc: u, orders: orders) { reply(problem, note: note); return }
            command = .jupiterDCA(a, usdc: u, orders: orders, every: e)
        }
        // A deposit into Aave or Morpho takes the USDC on its own network first, then Solana's. When neither has enough
        // but another EVM network does, that money comes straight from there, the way a trade's does: the move, then the
        // deposit, one Confirm. «положи 300 в aave на арбитруме» with the USDC on Ethereum made a card that could only fail.
        // Asked for more than is there («swap 150» with 100): the facts in a line and the ways on as cards, not a chain of
        // moves drawn at once. A step of a chain or a task — already chosen — goes on as it was.
        if !quiet, TaskRun.automation == nil, let short = shortChoices(command) {
            reply(short.line, note: note)
            offerCards(short.options)
            return
        }
        // A recurring buy can run two ways: both are offered, in a line each, before either starts. Jupiter's DCA named
        // outright, a step of a chain or a task, and the way already picked go straight.
        if case .schedule(let asset, let usdc, let days) = command, !quiet, TaskRun.automation == nil, dcaChoice != command,
           Modules.current.allows(.jupiterDCA) {
            offerDCAChoice(asset, usdc: usdc, days: days, note: note)
            return
        }
        if case .schedule = command { dcaChoice = nil }
        // It reads the active wallet's balances: a task on the automation wallet leaves the check to the move itself.
        if TaskRun.automation == nil { await freshenSource(command) }
        if TaskRun.automation == nil, let why = refusalBeforeCard(command, inChain: quiet) {
            reply(why, note: note)
            if !quiet { noteFailure(command.summary, ExecutionError(why)) }
            return
        }
        switch command {
        case .yields, .allocate, .rebalance, .schedule, .stopSchedules, .jupiterDCAOrders, .limitOrders:
            // Read-only, or with a board and a step of their own.
            await move(command)
        default:
            await learnTokenNames(in: command.summary)
            pendingAction = .wallet(command)
            pendingText = readable(command.summary)
            if quiet { return }
            reply(say("Understood: \(readable(command.summary)). It’s on the canvas — Sign it",
                      "Понял: \(readable(command.summary)). Карточка на холсте — нажми Confirm",
                      "Entendido: \(readable(command.summary)). Está en el lienzo: confírmalo")
                  + orCancel(say(", or say anything else to cancel.", " или напиши что-нибудь другое, чтобы отменить.", ", o di otra cosa para cancelar.")), note: note)
        }
    }

    /// Buying over time, the two ways as cards: Jupiter's DCA on-chain (a budget in rounds of at least 50, runs with the
    /// app closed) or the app's own recurring buys (the money stays in the wallet, no minimum, the app must run).
    private func offerDCAChoice(_ asset: SpotAsset, usdc: Decimal, days: Int, note: String?) {
        let period = ScheduleCanvas.period(days), periodRU = ScheduleCanvas.periodRU(days)
        // Jupiter takes a budget: four rounds of this amount, or its least (2 × 50) when the amount is under a round.
        let (total, rounds) = usdc >= WalletCommand.jupiterDCAMinimum / 2 ? (usdc * 4, 4) : (WalletCommand.jupiterDCAMinimum, 2)
        let jupiter = WalletCommand.jupiterDCA(asset, usdc: total, orders: rounds, every: days * 86400)
        let app = WalletCommand.schedule(asset, usdc: usdc, days: days)
        dcaChoice = app
        let each = Fmt.num(total / Decimal(rounds))
        reply(say("\(asset.symbol) over time can be bought two ways — pick one below.", "Покупать \(asset.symbol) регулярно можно двумя способами — выбери ниже."), note: note)
        offerCards([
                ChatRouter.Option(title: say("Jupiter DCA: \(rounds) × \(each) USDC → \(asset.symbol)", "Jupiter DCA: \(rounds) × \(each) USDC → \(asset.symbol)"),
                                  comment: say("On-chain: \(Fmt.num(total)) USDC goes in now and Jupiter buys every \(period), even with the app closed. From 100 USDC, 50 a round; 0.1% fee; cancel returns the rest.",
                                               "На блокчейне: \(Fmt.num(total)) USDC вносятся сразу, Jupiter покупает раз в \(periodRU), даже при закрытом приложении. От 100 USDC, по 50 за раз; комиссия 0.1%; отмена вернёт остаток."),
                                  command: jupiter.summary, recommended: usdc >= WalletCommand.jupiterDCAMinimum / 2),
                ChatRouter.Option(title: say("In the app: \(Fmt.num(usdc)) USDC → \(asset.symbol) every \(period)", "В приложении: \(Fmt.num(usdc)) USDC → \(asset.symbol) раз в \(periodRU)"),
                                  comment: say("The money stays in your wallet until each buy; no minimum. Buys while ihatecrypto runs (Keep running), each signed with \(Presence.name) or by the automation wallet.",
                                               "Деньги лежат у тебя до каждой покупки; минимума нет. Покупает, пока ihatecrypto работает (Keep running); каждая покупка — с \(Presence.ruIns) или с кошелька автоматизации."),
                                  command: app.summary, recommended: usdc < WalletCommand.jupiterDCAMinimum / 2),
        ])
    }

    /// How a card waiting for Confirm is dropped, after the line that lays it out. With a model a question about the
    /// card keeps it (send()): only Cancel or «cancel» drops it. Without one, `withoutModel`: anything else said does.
    func orCancel(_ withoutModel: String) -> String {
        llmClient() == nil ? withoutModel
            : say(". To cancel, press Cancel or say “cancel”.", ". Чтобы отменить, нажми Cancel или скажи «отмена».", ". Para cancelar, pulsa Cancel o di «cancelar».")
    }

    /// What there is to use, so the answer to «How much?» is easy.
    private func amountHint(_ command: WalletCommand) -> String {
        switch command {
        case .lendDeposit("SOL", _), .kamino(_, "SOL", _), .stake:
            return solana.map { say(" You have \(Fmt.num($0.sol, maxFraction: 4)) SOL on Solana — answer with a number, e.g. “0.01”.", " На Solana \(Fmt.num($0.sol, maxFraction: 4)) SOL — ответь числом, например «0.01».") } ?? ""
        case .hlp: return hl.map { say(" \(Fmt.usd($0.withdrawable)) is free on Hyperliquid — answer with a number, e.g. “5”.", " На Hyperliquid свободно \(Fmt.usd($0.withdrawable)) — ответь числом, например «5».") } ?? ""
        default: return solana.map { say(" You have \(Fmt.num($0.usdc)) USDC on Solana — answer with a number, e.g. “1”.", " На Solana \(Fmt.num($0.usdc)) USDC — ответь числом, например «1».") } ?? ""
        }
    }

    /// This canvas's chat as a model is given it, oldest first, a line a message.
    func chatLines() -> [String] {
        let chat = Array(messages.dropFirst())
        // A message the guard stopped never reaches a model, not even as history behind a «pass it»: only the guard's reply stays.
        let stopped = Set(chat.indices.dropLast().filter { chat[$0].fromUser && Message.stopsSteering(chat[$0 + 1].note) })
        // A long message the person wrote is read whole (up to 3000 characters); our own replies only need their gist.
        return Self.chatLines(chat.indices.filter { !stopped.contains($0) }.map { chat[$0] })
    }

    /// A line a message, as a model reads them. A crash report's line is left out: it is said in ihatecrypto's voice in
    /// words of a file another program can write (Message.crash).
    nonisolated static func chatLines(_ chat: [Message]) -> [String] {
        chat.filter { $0.fromUser || $0.note != Message.crash }.map { m in
            m.fromUser ? "user: " + m.text.prefix(3000) : "ihatecrypto: " + m.text.prefix(600)
        }
    }

    /// The chat that goes with a message: all of it while it's short, its newest lines once it's long or the model's
    /// window is small (ChatRecall), so a follow-up like «1», «yes» or «as last time» is read by what was said before
    /// and a long chat goes on. It was the last 12 lines until 2026-10-13.
    func recentChat() -> [String] {
        sentChat(chatLines())
    }
}
