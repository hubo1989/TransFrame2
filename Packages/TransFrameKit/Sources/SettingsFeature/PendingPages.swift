import AppKit
import Observation
import SwiftUI
import TFDesignSystem
import TFDomain
import TFLocalization
import TFWorkspaceUI

/// State for the engine, prompt, AI, glossary and image-host pages (SET-05, SET-09, OCR-06/07/14, TRN-03…13, AI-08, N-08).
@MainActor
@Observable
public final class EnginesModel {
    @ObservationIgnored let deps: SettingsDependencies
    var health: [EngineID: EngineHealth] = [:]
    var secrets: [CredentialRef: String] = [:]
    /// Secrets the keychain would not hand out (locked): never shown as empty and never saved over with an empty value.
    var unreadableSecrets: Set<CredentialRef> = []
    @ObservationIgnored private var requestedSecrets: Set<CredentialRef> = []
    var analysisModels: [AnalysisProvider: [String]] = [:]
    var fetchingAnalysisModels: Set<AnalysisProvider> = []
    var models: [EngineID: [String]] = [:]
    var fetchingModels: Set<EngineID> = []
    var speedResults: [EngineID: [ModelSpeedResult]] = [:]
    var speedProgress: [EngineID: (done: Int, total: Int)] = [:]
    @ObservationIgnored private var speedTasks: [EngineID: Task<Void, Never>] = [:]
    var testResult: [String: String] = [:]
    var paddle: PaddleInstallation?
    var paddleDownloadState: PaddleDownloadState = .idle
    @ObservationIgnored private var paddleDownloadTask: Task<Void, Never>?
    var paddleServerDownloadState: PaddleDownloadState = .idle
    @ObservationIgnored private var paddleServerDownloadTask: Task<Void, Never>?
    var glossaryEntries: [GlossaryEntry] = []
    var generators: [EngineDescriptor] = []
    var locked = false

    init(dependencies: SettingsDependencies) { deps = dependencies }

    var settings: any SettingsProviding { deps.settings }
    var l10n: Localizer { deps.localizer }
    var bindings: SettingsBindings { SettingsBindings(settings: deps.settings) }

    var descriptors: [EngineDescriptor] { deps.catalog?.translationEngines(settings: settings.snapshot) ?? [] }

    func load() async {
        locked = !deps.unlocker.isUnlocked
        await refreshHealth(force: false)
        await refreshPaddleStatus()
        generators = await deps.catalog?.generators(settings: settings.snapshot) ?? []
        glossaryEntries = (try? await deps.glossary?.entries()) ?? []
    }

    func refreshPaddleStatus() async {
        paddle = await deps.catalog?.paddleStatus(settings: settings.snapshot)
        if let state = paddle?.downloadState {
            paddleDownloadState = state
        }
        if let serverState = paddle?.serverDownloadState {
            paddleServerDownloadState = serverState
        }
    }

    func choosePaddleModelDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if let existing = settings.recognition.paddle.modelDirectory, !existing.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: existing, isDirectory: true)
        }
        panel.prompt = l10n[.settingsGeneralChoose]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        settings.recognition.paddle.modelDirectory = url.path
    }

    func resetPaddleModelDirectory() {
        settings.recognition.paddle.modelDirectory = nil
    }

    func ensurePaddleModelsIfNeeded() {
        let snapshot = settings.snapshot
        let usesPaddle = snapshot.recognition.ocrEngine == .paddleLocal || snapshot.recognition.analysisProvider == .paddle
        guard usesPaddle, paddle?.missingModels.isEmpty != false else { return }
        if case .downloading = paddleDownloadState { return }
        downloadPaddleModels()
    }

    func downloadPaddleModels() {
        guard paddleDownloadTask == nil, let catalog = deps.catalog else { return }
        let snapshot = settings.snapshot
        paddleDownloadState = .downloading(progress: 0, file: nil)
        paddleDownloadTask = Task {
            defer { paddleDownloadTask = nil }
            do {
                try await catalog.downloadPaddleModels(settings: snapshot) { state in
                    Task { @MainActor in
                        self.paddleDownloadState = state
                    }
                }
                await refreshPaddleStatus()
            } catch {
                paddleDownloadState = .failed(LocalizedErrorText(AppError.from(error), localizer: l10n).title)
                await refreshPaddleStatus()
            }
        }
    }

    func downloadPaddleServerModels() {
        guard paddleServerDownloadTask == nil, let catalog = deps.catalog else { return }
        let snapshot = settings.snapshot
        paddleServerDownloadState = .downloading(progress: 0, file: nil)
        paddleServerDownloadTask = Task {
            defer { paddleServerDownloadTask = nil }
            do {
                try await catalog.downloadPaddleServerModels(settings: snapshot) { state in
                    Task { @MainActor in
                        self.paddleServerDownloadState = state
                    }
                }
                await refreshPaddleStatus()
            } catch {
                paddleServerDownloadState = .failed(LocalizedErrorText(AppError.from(error), localizer: l10n).title)
                await refreshPaddleStatus()
            }
        }
    }

    func refreshHealth(force: Bool) async {
        guard let catalog = deps.catalog else { return }
        let snapshot = settings.snapshot
        for descriptor in descriptors {
            health[descriptor.id] = .checking
            health[descriptor.id] = await catalog.health(of: descriptor.id, settings: snapshot, forceRefresh: force)
        }
    }

    func unlock() async {
        locked = !(await deps.unlocker.unlock(reason: l10n[.unlockReason]))
        guard !locked else { return }
        // Fields loaded while locked are read again now that the keychain answers.
        let reload = requestedSecrets
        secrets = [:]
        unreadableSecrets = []
        for ref in reload { loadSecret(ref) }
    }

    // MARK: Secrets (never stored in settings)

    func secretBinding(_ ref: CredentialRef) -> Binding<String> {
        Binding(get: { self.secrets[ref] ?? "" }, set: { self.secrets[ref] = $0 })
    }

    func saveSecret(_ ref: CredentialRef) {
        let value = secrets[ref] ?? ""
        // An empty field means "remove"; when the stored value could not even be read, an empty field means nothing.
        if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, unreadableSecrets.contains(ref) || secrets[ref] == nil { return }
        let credentials = deps.credentials, errors = deps.errors
        Task {
            do {
                try await credentials.store(value, for: ref)
                clearEmptyModelCache(for: ref)
                await refreshHealth(force: true)
            } catch {
                errors.present(error, near: nil)
            }
        }
    }

    private func clearEmptyModelCache(for ref: CredentialRef) {
        for id in models.keys where ref == .engine(id) && models[id]?.isEmpty == true {
            models[id] = nil
            testResult["models-" + id.raw] = nil
        }
        for provider in analysisModels.keys where ref == .analysis(provider) && analysisModels[provider]?.isEmpty == true {
            analysisModels[provider] = nil
            testResult["analysisModels-" + provider.rawValue] = nil
        }
    }

    func loadSecret(_ ref: CredentialRef) {
        requestedSecrets.insert(ref)
        guard secrets[ref] == nil else { return }
        let credentials = deps.credentials
        Task {
            do {
                let value = try await credentials.secret(for: ref)
                secrets[ref] = value ?? ""
                unreadableSecrets.remove(ref)
            } catch {
                unreadableSecrets.insert(ref)
                if !deps.unlocker.isUnlocked { locked = true }
            }
        }
    }

    // MARK: Engine configuration

    func config(_ id: EngineID) -> EngineConfig { settings.engines.config(for: id) }

    static func suggestedModels(for id: EngineID, config: EngineConfig) -> [String] {
        switch id {
        case .openAICompatible:
            if config.preset == .ollama { return ["qwen2.5", "llama3.2", "gemma3"] }
            if config.preset == .openAI || config.host?.lowercased() == "api.openai.com" {
                return ["gpt-4o-mini", "gpt-4o", "gpt-4.1-mini", "gpt-4.1"]
            }
            return []
        case .claude:
            return ["claude-sonnet-4-5", "claude-haiku-4-5", "claude-opus-4-1"]
        case .gemini:
            return ["gemini-2.5-flash", "gemini-2.5-pro", "gemini-2.5-flash-lite"]
        default:
            return []
        }
    }

    static func suggestedAnalysisModels(for provider: AnalysisProvider) -> [String] {
        switch provider {
        case .openAI: ["gpt-4o-mini", "gpt-4o", "gpt-4.1-mini", "gpt-4.1"]
        case .claude: ["claude-sonnet-4-5", "claude-haiku-4-5", "claude-opus-4-1"]
        case .gemini: ["gemini-2.5-flash", "gemini-2.5-pro", "gemini-2.5-flash-lite"]
        case .local: ["qwen2.5vl", "llama3.2-vision", "gemma3"]
        default: []
        }
    }

    func update(_ id: EngineID, _ body: (inout EngineConfig) -> Void) {
        let previousEndpoint = config(id).endpoint
        if let index = settings.engines.compatibleInstances.firstIndex(where: { $0.engineID == id }) {
            body(&settings.engines.compatibleInstances[index].config)
        } else {
            var config = config(id)
            body(&config)
            settings.engines.builtins[id] = config
        }
        if config(id).endpoint != previousEndpoint {
            models[id] = nil
            testResult["models-" + id.raw] = nil
        }
    }

    func moveInChain(_ id: EngineID, by offset: Int) {
        guard let index = settings.engines.orderedChain.firstIndex(of: id) else { return }
        let target = index + offset
        guard settings.engines.orderedChain.indices.contains(target) else { return }
        settings.engines.orderedChain.swapAt(index, target)
    }

    func toggleInChain(_ id: EngineID) {
        if let index = settings.engines.orderedChain.firstIndex(of: id) {
            guard settings.engines.orderedChain.count > 1 else { return }
            settings.engines.orderedChain.remove(at: index)
        } else if settings.engines.orderedChain.count < EngineRouting.maxOrdered {
            settings.engines.orderedChain.append(id)
        }
    }

    func toggleInCompare(_ id: EngineID) {
        if let index = settings.engines.compareGroup.firstIndex(of: id) {
            guard settings.engines.compareGroup.count > EngineRouting.compareRange.lowerBound else { return }
            settings.engines.compareGroup.remove(at: index)
        } else if settings.engines.compareGroup.count < EngineRouting.compareRange.upperBound {
            settings.engines.compareGroup.append(id)
        }
    }

    func addInstance() {
        guard settings.engines.compatibleInstances.count < CompatibleInstance.maximumCount else { return }
        settings.engines.compatibleInstances.append(CompatibleInstance(name: l10n.string(.enginesInstanceName, settings.engines.compatibleInstances.count + 1)))
    }

    func removeInstance(_ id: UUID) {
        let engineID = EngineID.compatible(id)
        settings.engines.compatibleInstances.removeAll { $0.id == id }
        settings.engines.orderedChain.removeAll { $0 == engineID }
        if settings.engines.orderedChain.isEmpty { settings.engines.orderedChain = [.appleTranslation] }
        settings.engines.compareGroup.removeAll { $0 == engineID }
        let credentials = deps.credentials
        Task { try? await credentials.remove(.engine(engineID)) }
    }

    func fetchModelsIfNeeded(_ id: EngineID) {
        let config = config(id)
        let endpoint = config.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard models[id] == nil, !fetchingModels.contains(id), !endpoint.isEmpty else { return }
        if EngineLocality.classify(host: config.host) != .onDevice,
           let stored = secrets[.engine(id)],
           stored.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !unreadableSecrets.contains(.engine(id)) {
            return
        }
        fetchModels(id, endpoint: config.endpoint, credential: .engine(id))
    }

    /// Loads the free `/models` list; the outcome is shown next to the field (count, empty, or the error).
    func fetchModels(_ id: EngineID, endpoint: String, credential: CredentialRef?) {
        guard let catalog = deps.catalog, !fetchingModels.contains(id) else { return }
        let key = "models-" + id.raw
        fetchingModels.insert(id)
        testResult[key] = nil
        Task {
            defer { fetchingModels.remove(id) }
            do {
                let names = try await catalog.models(for: id, endpoint: endpoint, credential: credential)
                guard config(id).endpoint == endpoint else { return }
                models[id] = names
                testResult[key] = names.isEmpty ? l10n[.enginesModelsEmpty] : l10n.string(.enginesModelsLoaded, names.count)
            } catch {
                guard config(id).endpoint == endpoint else { return }
                models[id] = []
                testResult[key] = "✗ " + LocalizedErrorText(AppError.from(error), localizer: l10n).title
            }
        }
    }

    // MARK: Model speed test

    func isSpeedTesting(_ id: EngineID) -> Bool { speedTasks[id] != nil }

    func runSpeedTest(_ id: EngineID, models candidates: [String]) {
        guard let catalog = deps.catalog, speedTasks[id] == nil, !candidates.isEmpty else { return }
        speedResults[id] = []
        speedProgress[id] = (0, candidates.count)
        let snapshot = settings.snapshot
        speedTasks[id] = Task { [weak self] in
            for await result in catalog.benchmarkModels(id, models: candidates, settings: snapshot) {
                guard let self else { return }
                self.speedResults[id, default: []].append(result)
                self.speedProgress[id] = (self.speedResults[id]?.count ?? 0, candidates.count)
            }
            self?.speedTasks[id] = nil
        }
    }

    func cancelSpeedTest(_ id: EngineID) {
        speedTasks[id]?.cancel()
        speedTasks[id] = nil
    }

    func useModel(_ name: String, for id: EngineID) {
        update(id) { $0.model = name }
        Task { await refreshHealth(force: true) }
    }

    func test(_ id: EngineID) {
        guard let catalog = deps.catalog else { return }
        testResult[id.raw] = l10n[.enginesTesting]
        let snapshot = settings.snapshot
        Task {
            do { testResult[id.raw] = "✓ " + (try await catalog.testTranslation(id, settings: snapshot)) } catch {
                testResult[id.raw] = "✗ " + LocalizedErrorText(AppError.from(error), localizer: l10n).title
            }
        }
    }

    var resolvedPrivacyModel: ResolvedPrivacyModel? {
        PrivacyModelResolver.resolve(settings: settings.snapshot)
    }

    func isPrivacyCredentialMissing(for resolved: ResolvedPrivacyModel) -> Bool {
        guard resolved.locality != .onDevice, let stored = secrets[resolved.credential] else { return false }
        return stored.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !unreadableSecrets.contains(resolved.credential)
    }

    @discardableResult
    func updateLocalAnalysisEndpoint(portText: String, pathText: String) -> Bool {
        let trimmedPort = portText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let port = Int(trimmedPort), let parsed = LocalLoopbackEndpoint.make(port: port, path: pathText) else {
            return false
        }
        updateAnalysis(.local) { $0.endpoint = parsed.urlString }
        testResult["privacyDetection"] = nil
        return true
    }

    func fetchAnalysisModelsIfNeeded(_ provider: AnalysisProvider) {
        guard analysisModels[provider] == nil,
              !fetchingAnalysisModels.contains(provider),
              let config = settings.recognition.config(for: provider) else { return }
        let endpoint = config.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !endpoint.isEmpty else { return }
        if provider == .local {
            guard LocalLoopbackEndpoint.validatedURLString(config.endpoint) != nil else { return }
        } else if config.locality != .onDevice,
                  let stored = secrets[config.credential],
                  stored.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !unreadableSecrets.contains(config.credential) {
            return
        }
        fetchAnalysisModels(provider)
    }

    func fetchAnalysisModels(_ provider: AnalysisProvider) {
        guard let catalog = deps.catalog,
              !fetchingAnalysisModels.contains(provider),
              let config = settings.recognition.config(for: provider) else { return }
        let key = "analysisModels-" + provider.rawValue
        let endpoint: String
        if provider == .local {
            guard let normalized = LocalLoopbackEndpoint.validatedURLString(config.endpoint) else {
                testResult[key] = "✗ " + l10n[.enginesLocalLoopbackInvalid]
                return
            }
            endpoint = normalized
        } else {
            endpoint = config.endpoint
        }
        fetchingAnalysisModels.insert(provider)
        testResult[key] = nil
        Task {
            defer { fetchingAnalysisModels.remove(provider) }
            do {
                let models = try await catalog.models(for: provider.engineID, endpoint: endpoint, credential: config.credential)
                guard settings.recognition.config(for: provider)?.endpoint == config.endpoint else { return }
                analysisModels[provider] = models
                testResult[key] = models.isEmpty ? l10n[.enginesModelsEmpty] : nil
            } catch {
                guard settings.recognition.config(for: provider)?.endpoint == config.endpoint else { return }
                analysisModels[provider] = []
                testResult[key] = "✗ " + LocalizedErrorText(AppError.from(error), localizer: l10n).title
            }
        }
    }

    func updateAnalysis(_ provider: AnalysisProvider, _ update: (inout ModelEndpointConfig) -> Void) {
        guard var config = settings.recognition.config(for: provider) else { return }
        let endpoint = config.endpoint
        update(&config)
        settings.recognition.analysisConfigs[provider] = config
        if config.endpoint != endpoint {
            analysisModels[provider] = nil
            testResult["analysisModels-" + provider.rawValue] = nil
        }
        testResult["analysis"] = nil
        testResult["analysis-" + provider.rawValue] = nil
        testResult["privacyDetection"] = nil
    }

    func testAnalysis(_ target: AnalysisProvider? = nil) {
        guard let catalog = deps.catalog else { return }
        let provider = target ?? settings.recognition.analysisProvider
        let key = target.map { "analysis-" + $0.rawValue } ?? "analysis"
        let snapshot = settings.snapshot
        testResult[key] = l10n[.enginesTesting]
        Task {
            do {
                let result = try await catalog.testAnalysis(provider, settings: snapshot)
                let stillMatches = target == nil
                    ? settings.recognition == snapshot.recognition
                    : settings.recognition.config(for: provider) == snapshot.recognition.config(for: provider)
                if stillMatches { testResult[key] = "✓ " + result }
            } catch {
                let stillMatches = target == nil
                    ? settings.recognition == snapshot.recognition
                    : settings.recognition.config(for: provider) == snapshot.recognition.config(for: provider)
                if stillMatches {
                    testResult[key] = "✗ " + LocalizedErrorText(AppError.from(error), localizer: l10n).title
                }
            }
        }
    }

    func testPrivacyDetection() {
        guard let catalog = deps.catalog else { return }
        let snapshot = settings.snapshot
        testResult["privacyDetection"] = l10n[.enginesTesting]
        Task {
            do {
                let modelName = try await catalog.testPrivacyDetection(settings: snapshot)
                if settings.privacy == snapshot.privacy && settings.recognition == snapshot.recognition {
                    testResult["privacyDetection"] = "✓ " + modelName
                }
            } catch {
                if settings.privacy == snapshot.privacy && settings.recognition == snapshot.recognition {
                    testResult["privacyDetection"] = "✗ " + LocalizedErrorText(AppError.from(error), localizer: l10n).title
                }
            }
        }
    }

    func testUpload() {
        guard let catalog = deps.catalog else { return }
        let snapshot = settings.snapshot
        testResult["upload"] = l10n[.enginesTesting]
        Task {
            do { testResult["upload"] = "✓ " + (try await catalog.testUpload(settings: snapshot)).url.absoluteString } catch {
                testResult["upload"] = "✗ " + LocalizedErrorText(AppError.from(error), localizer: l10n).title
            }
        }
    }

    func copy(_ text: String) {
        guard let pasteboard = deps.pasteboard else { return }
        Task { try? await pasteboard.write(.string(text)) }
    }

    // MARK: Glossary

    func saveGlossary(_ entry: GlossaryEntry) {
        guard let glossary = deps.glossary else { return }
        Task {
            do {
                try await glossary.save(entry)
                glossaryEntries = try await glossary.entries()
            } catch {
                deps.errors.present(error, near: nil)
            }
        }
    }

    func removeGlossary(_ id: GlossaryEntryID) {
        guard let glossary = deps.glossary else { return }
        Task {
            do {
                try await glossary.remove(id)
                glossaryEntries = try await glossary.entries()
            } catch {
                deps.errors.present(error, near: nil)
            }
        }
    }
}
