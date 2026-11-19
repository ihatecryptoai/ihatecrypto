import AppKit
import SwiftUI
import DeFiJupiterLend
import DeFiKamino
import DeFiYields
import EVMChain
import ExecutionCore
import Foundation
import GuardJev
import HelperAPI
import IhatecryptoCore
import JupiterSwap
import LLMCatalog
import LLMCore
import Observation
import os
import Security
import SignerAPI
import TradeExecution
import TxGuard
import WalletCore

// The chat's model accounts: which provider and model, logins in the Keychain, the model check, the lists of
// models. Their stored settings stay in Workspace.swift.
extension Workspace {
    // The account the chat uses is `providerID`; the functions that take an `id` work on any account, so Settings can
    // connect one without the chat switching to it.
    var provider: any LLMProvider { provider(providerID) }

    func provider(_ id: String) -> any LLMProvider { LLMCatalog.provider(id: id) ?? LLMCatalog.all[0] }

    var model: String {
        get { model(providerID) }
        set { modelChoices[providerID] = newValue }
    }

    func model(_ id: String) -> String {
        let info = provider(id).info, chosen = modelChoices[id] ?? info.defaultModel
        // A subscription that doesn't offer the chosen model now answers 400 for it (a lapsed ChatGPT plan lists only
        // gpt-6-luna and 5.6): its first listed model stands in, and the choice comes back once the list has it again.
        // ponytail: the list kept is its first four; a choice further down would be stood in for too.
        if info.kind == .subscription, let live = liveModels[id], let first = live.first, !live.contains(chosen) { return first }
        return chosen
    }

    var credential: Credential? { credential(providerID) }

    func credential(_ id: String) -> Credential? {
        _ = credentialVersion
        return Keychain.load(id)
    }

    /// Whether the chosen provider has a login, for views: a Keychain read is a round trip to securityd (≈ 4 ms) and
    /// the rail redraws with every balance refresh. A login found is remembered (a token refresh never removes one);
    /// «none» is read again, since a read can fail once (a fresh build's Keychain prompt) and must not stick.
    var signedIn: Bool { signedIn(providerID) }

    func signedIn(_ id: String) -> Bool {
        _ = credentialVersion
        if signedInCache.contains(id) { return true }
        guard Keychain.load(id) != nil else { return false }
        signedInCache.insert(id)
        return true
    }

    /// A model can read the chat: a subscription or a key signed in, or on this Mac a downloaded model of a server that
    /// answers. Without one the chat isn't offered: keyword guesses misread free words, and people took that for the product.
    var hasModel: Bool { hasModel(providerID) }

    func hasModel(_ id: String) -> Bool {
        let info = provider(id).info, model = self.model(id)
        guard info.unavailable == nil, LLMCatalog.chatRefusal(model: model) == nil else { return false }
        guard info.kind == .local else { return signedIn(id) }
        return localServers[info.id] != false && liveModels[info.id].map { $0.contains(model) } != false
    }

    /// The chat goes on with this account, as the profile menu and Settings' «Switch» do it; its model stays as
    /// chosen for it.
    func useAccount(_ id: String) {
        providerID = id
        // A server on this Mac runs only what it has downloaded: its first chat model stands in for one that isn't there.
        if provider.info.kind == .local, let live = liveModels[id], !live.contains(model),
           let first = live.first(where: { LLMCatalog.chatRefusal(model: $0) == nil }) { model = first }
        // Loaded into memory now, so the first answer doesn't wait for it.
        if id == "ollama" { OllamaModels.preload(model) }
        saveCanvas()
    }

    func score(_ provider: String, _ model: String) -> ModelExam.Result? { modelScores["\(provider)/\(model)"] }

    /// Runs the exam on an account's chosen model (the chat's by default): its score shows in Settings and in the model menu.
    func checkModel(_ id: String? = nil) async {
        let id = id ?? providerID
        guard let client = llmClient(id), examProgress == nil else { llmStatus = "Connect \(provider(id).info.name) first."; return }
        let model = self.model(id), key = "\(id)/\(model)"
        examProgress = 0
        defer { examProgress = nil }
        let result = await ModelExam.run(client: client, model: model) { n in await MainActor.run { self.examProgress = n } }
        modelScores[key] = result
        llmStatus = result.good
            ? "\(LLMCatalog.displayName(model: model)) understood \(result.passed) of \(result.total) requests, \(String(format: "%.1f", result.seconds)) s a reply — good for the chat."
            : "\(LLMCatalog.displayName(model: model)) understood only \(result.passed) of \(result.total) — it will misread requests. A bigger model or a subscription reads better. Missed: " + result.misses.prefix(3).joined(separator: "; ")
    }

    /// Saves an account's login (the chat's by default). Adding one doesn't switch the chat to it (the owner, 2026-10-20:
    /// «я просто хотел подключить другой аккаунт»), unless the chat has no model to go on with.
    func setCredential(_ credential: Credential?, for id: String? = nil) {
        let id = id ?? providerID
        Keychain.save(credential, for: id)
        signedInCache.remove(id)
        credentialVersion += 1
        if credential != nil, id != providerID, !hasModel { useAccount(id) }
    }

    /// Signs out of one account, in use or not: its login leaves the Keychain. A chat that used it asks for a model
    /// again (ConnectModelBar), as with no login at all.
    func signOut(_ id: String) {
        Keychain.save(nil, for: id)
        signedInCache.remove(id)
        credentialVersion += 1
    }

    /// The chat accounts connected now, in the catalog's order (the profile menu): a subscription or key with a saved
    /// login, or a server on this Mac with a model downloaded that isn't known to be down (as `hasModel` reads it).
    var accounts: [ProviderInfo] {
        _ = credentialVersion
        return Self.accounts(LLMCatalog.all.map(\.info), hasLogin: { Keychain.load($0) != nil }, localServers: localServers, liveModels: liveModels)
    }

    /// `accounts` without the Keychain, for tests.
    static func accounts(_ infos: [ProviderInfo], hasLogin: (String) -> Bool, localServers: [String: Bool], liveModels: [String: [String]]) -> [ProviderInfo] {
        infos.filter { info in
            guard info.unavailable == nil else { return false }
            guard info.kind == .local else { return hasLogin(info.id) }
            return localServers[info.id] != false && liveModels[info.id]?.isEmpty == false
        }
    }

    /// nil until the account (the chat's by default) is connected.
    func llmClient(_ id: String? = nil) -> (any LLMClient)? {
        let p = provider(id ?? providerID)
        let id = p.info.id, credential = self.credential(id)
        guard p.info.unavailable == nil, credential != nil || p.info.kind == .local,
              let client = try? p.client(credential, save: { Keychain.save($0, for: id) }) else { return nil }
        // Settings › Models › «Think before answering»: every request reasons first.
        let asked: any LLMClient = UserDefaults.standard.bool(forKey: "modelThinking") ? ThinkingClient(client) : client
        // Every answer says what it read and cost: the chip over the chat's field (ContextMeter.swift).
        return MeteredClient(asked) { [weak self] usage, request in
            Task { @MainActor in await self?.count(usage, for: request, provider: id) }
        }
    }

    func signIn(_ id: String? = nil) async {
        let id = id ?? providerID
        llmBusy = true
        defer { llmBusy = false }
        llmStatus = "Waiting for the sign-in in the browser…"
        do {
            setCredential(try await provider(id).signIn(open: { url in Task { @MainActor in NSWorkspace.shared.open(url) } }), for: id)
            llmStatus = "Signed in."
        } catch {
            llmStatus = error.localizedDescription
        }
    }

    /// Jev's own sign-in: an OpenRouter key, without making OpenRouter the chat's model.
    func signInJev() async {
        guard let openRouter = LLMCatalog.provider(id: "openrouter") else { return }
        jevStatus = say("Waiting for the sign-in in the browser…", "Жду входа в браузере…")
        do {
            Keychain.save(try await openRouter.signIn(open: { url in Task { @MainActor in NSWorkspace.shared.open(url) } }), for: "openrouter")
            jevOpenRouter = true
            signedInCache.remove("openrouter")
            credentialVersion += 1
            jevStatus = say("Connected: a separate model now checks every command and plan too.", "Подключено: теперь каждую команду и план проверяет ещё и отдельная модель.")
            jevNote = nil
            planReview = nil
            reviewedIntent = nil
        } catch {
            jevStatus = error.localizedDescription
        }
    }

    func useExistingLogin(_ id: String? = nil) {
        let id = id ?? providerID
        guard let login = provider(id).existingLogin() else {
            llmStatus = "No sign-in found on this Mac."
            return
        }
        setCredential(login, for: id)
        llmStatus = "Connected."
    }

    func testModel() async {
        guard let client = llmClient() else { llmStatus = "Connect \(provider.info.name) first."; return }
        llmBusy = true
        defer { llmBusy = false }
        do {
            let started = Date()
            let reply = try await client.complete(LLMRequest(model: model, messages: [LLMMessage(.user, "Reply with one word: works")]))
            llmStatus = "\(model) answered in \(String(format: "%.1f", Date().timeIntervalSince(started))) s: \(reply.prefix(80))"
        } catch {
            llmStatus = error.localizedDescription
        }
    }

    func refreshLiveModels() async {
        let p = provider, id = p.info.id
        guard p.info.kind == .subscription, let list = try? await p.models(credential), !list.isEmpty else { return }
        if liveModels[id] != Array(list.prefix(4)) { liveModels[id] = Array(list.prefix(4)) }
    }

    /// The chat models downloaded in Ollama and LM Studio, for the menu: a listed one that isn't downloaded answers 404.
    /// A server that isn't running leaves its list as it was; embedding models can't chat and stay out.
    func refreshLocalModels() async {
        for p in LLMCatalog.all where p.info.kind == .local && p.info.unavailable == nil && p.info.id != "apple" {
            // Ollama's own list says how big each downloaded model is: what it takes in memory to run.
            if p.info.id == "ollama", let tags = await OllamaModels.downloaded() {
                for (name, gb) in tags { modelSizes[name] = gb }
                // An updated Ollama may take the model now.
                let version = await OllamaModels.version()
                if version != ollamaVersion { ollamaVersion = version; ollamaOutdated = false }
                if ollamaLatest == nil { ollamaLatest = await OllamaInstaller.latest() }
            }
            guard let list = try? await p.models(nil) else { localServers[p.info.id] = false; continue }
            localServers[p.info.id] = true
            let chat = list.filter { !$0.lowercased().contains("embed") }
            if liveModels[p.info.id] != chat { liveModels[p.info.id] = chat }
            // What a download would take, for the suggested Ollama models not there yet.
            if p.info.id == "ollama" {
                for m in p.info.models where !chat.contains(m) && modelSizes[m] == nil { modelSizes[m] = await OllamaModels.sizeGB(m) }
            }
        }
    }

    func loadModels(_ id: String? = nil) async {
        let p = provider(id ?? providerID)
        do {
            availableModels = try await p.models(credential(p.info.id))
        } catch {
            llmStatus = error.localizedDescription
        }
        // Not listed live (no key yet, a subscription): the models checked for it.
        if availableModels.isEmpty { availableModels = p.info.models }
        if availableModels.isEmpty { llmStatus = "This provider does not list its models; type the name." }
    }
}
