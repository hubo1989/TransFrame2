import Foundation
import Testing
import TFDesignSystem
import TFDomain
import TFDomainTestSupport
import TFLocalization
import TFWorkspaceUI
@testable import SettingsFeature

@Suite("Searchable model picker matching and cache logic")
@MainActor
struct ModelPickerTests {
    @Test func prefersRemoteModelsAndDeduplicatesEntries() {
        let result = ModelPickerMatcher.evaluate(
            currentSelection: "gpt-4.1",
            remoteModels: ["  gpt-4.1  ", "", "gpt-4.1-mini", "gpt-4.1", "o4-mini"],
            suggestedModels: ["gpt-4o-mini", "gpt-4o"],
            defaultModel: nil,
            query: ""
        )
        #expect(!result.isUsingSuggested)
        #expect(result.filteredModels == ["gpt-4.1", "gpt-4.1-mini", "o4-mini"])
        #expect(result.customCurrentModel == nil)
        #expect(result.customOption == nil)
        #expect(result.initialHighlight == .model("gpt-4.1"))
    }

    @Test func fallsBackToSuggestedAndPinsUnknownCurrentModel() {
        let result = ModelPickerMatcher.evaluate(
            currentSelection: "custom/my-translator",
            remoteModels: [],
            suggestedModels: ["gpt-4o-mini", "gpt-4o"],
            defaultModel: nil,
            query: ""
        )
        #expect(result.isUsingSuggested)
        #expect(result.customCurrentModel == "custom/my-translator")
        #expect(result.filteredModels == ["custom/my-translator", "gpt-4o-mini", "gpt-4o"])
        #expect(result.initialHighlight == .model("custom/my-translator"))
    }

    @Test func ranksExactPrefixAndMultiTokenMatchesAndOffersCustomOption() {
        let result = ModelPickerMatcher.evaluate(
            currentSelection: "",
            remoteModels: ["my-qwen-2.5-vl", "Qwen2.5-VL-7B", "qwen2.5-vl", "qwen2.5-vl-32b", "llama3.2"],
            suggestedModels: [],
            defaultModel: nil,
            query: "qwen2.5-vl"
        )
        #expect(result.filteredModels == ["qwen2.5-vl", "Qwen2.5-VL-7B", "qwen2.5-vl-32b"])
        #expect(result.customOption == nil)
        #expect(result.initialHighlight == .model("qwen2.5-vl"))

        let multiToken = ModelPickerMatcher.evaluate(
            currentSelection: "",
            remoteModels: ["qwen2.5-vl-7b-instruct", "qwen2.5-coder-7b", "llama3.2-vision"],
            suggestedModels: [],
            defaultModel: nil,
            query: "qwen 7b vl"
        )
        #expect(multiToken.filteredModels == ["qwen2.5-vl-7b-instruct"])
        #expect(multiToken.customOption == "qwen 7b vl")
        #expect(multiToken.initialHighlight == .model("qwen2.5-vl-7b-instruct"))
    }

    @Test func offersAndHighlightsCustomOptionWhenNoModelsMatch() {
        let result = ModelPickerMatcher.evaluate(
            currentSelection: "gpt-4o-mini",
            remoteModels: ["gpt-4o-mini", "gpt-4o"],
            suggestedModels: [],
            defaultModel: nil,
            query: "  gpt-5-mini  "
        )
        #expect(result.filteredModels.isEmpty)
        #expect(result.customOption == "gpt-5-mini")
        #expect(result.navigableOptions == [.custom("gpt-5-mini")])
        #expect(result.initialHighlight == .custom("gpt-5-mini"))
        #expect(ModelPickerMatcher.value(for: .custom("gpt-5-mini")) == "gpt-5-mini")
    }

    @Test func showsAndFiltersDefaultOptionForPrivacyOverride() {
        let emptyQuery = ModelPickerMatcher.evaluate(
            currentSelection: "",
            remoteModels: ["gpt-4o-mini", "gpt-4.1-mini"],
            suggestedModels: [],
            defaultModel: "gpt-4o-mini",
            defaultLabel: "Use default (gpt-4o-mini)",
            query: ""
        )
        #expect(emptyQuery.showsDefaultOption)
        #expect(emptyQuery.initialHighlight == .useDefault)
        #expect(ModelPickerMatcher.value(for: .useDefault) == "")

        let matchingDefault = ModelPickerMatcher.evaluate(
            currentSelection: "gpt-4.1-mini",
            remoteModels: ["gpt-4o-mini", "gpt-4.1-mini"],
            suggestedModels: [],
            defaultModel: "gpt-4o-mini",
            defaultLabel: "Use default (gpt-4o-mini)",
            query: "default"
        )
        #expect(matchingDefault.showsDefaultOption)
        #expect(matchingDefault.filteredModels.isEmpty)
        #expect(matchingDefault.listOptions == [.useDefault])
        #expect(matchingDefault.initialHighlight == .custom("default"))

        let nonMatchingDefault = ModelPickerMatcher.evaluate(
            currentSelection: "gpt-4.1-mini",
            remoteModels: ["gpt-4o-mini", "gpt-4.1-mini"],
            suggestedModels: [],
            defaultModel: "gpt-4o-mini",
            defaultLabel: "Use default (gpt-4o-mini)",
            query: "claude"
        )
        #expect(!nonMatchingDefault.showsDefaultOption)
        #expect(nonMatchingDefault.navigableOptions == [.custom("claude")])
    }

    @Test func suggestedListsStartWithDomainDefaults() {
        let recognition = RecognitionSettings.defaultAnalysisConfigs
        #expect(EnginesModel.suggestedAnalysisModels(for: .openAI).first == recognition[.openAI]?.model)
        #expect(EnginesModel.suggestedAnalysisModels(for: .claude).first == recognition[.claude]?.model)
        #expect(EnginesModel.suggestedAnalysisModels(for: .gemini).first == recognition[.gemini]?.model)
        #expect(EnginesModel.suggestedAnalysisModels(for: .local).first == recognition[.local]?.model)
        #expect(EnginesModel.suggestedAnalysisModels(for: .vision).isEmpty)

        #expect(EnginesModel.suggestedModels(for: .openAICompatible, config: .defaults(for: .openAICompatible)).first == "gpt-4o-mini")
        let ollama = EngineConfig(endpoint: "http://localhost:11434/v1", preset: .ollama)
        #expect(EnginesModel.suggestedModels(for: .openAICompatible, config: ollama) == ["qwen2.5", "llama3.2", "gemma3"])
        let custom = EngineConfig(endpoint: "https://proxy.example.invalid/v1", preset: .custom)
        #expect(EnginesModel.suggestedModels(for: .openAICompatible, config: custom).isEmpty)
        #expect(EnginesModel.suggestedModels(for: .claude, config: .defaults(for: .claude)).first == "claude-sonnet-4-5")
        #expect(EnginesModel.suggestedModels(for: .gemini, config: .defaults(for: .gemini)).first == "gemini-2.5-flash")
        #expect(EnginesModel.suggestedModels(for: .compatible(UUID()), config: EngineConfig()).isEmpty)
    }

    @Test func endpointChangeAndSecretSaveInvalidateModelCacheProperly() async throws {
        let credentials = FakeCredentialStore()
        let catalog = StubPickerCatalog()
        let (model, _, _) = makeEnginesModel(catalog: catalog, credentials: credentials)

        model.models[.openAICompatible] = ["gpt-4o-mini"]
        model.testResult["models-openai-compatible"] = "1 model"
        model.update(.openAICompatible) { $0.model = "gpt-4o" }
        #expect(model.models[.openAICompatible] == ["gpt-4o-mini"])
        #expect(model.testResult["models-openai-compatible"] == "1 model")

        model.update(.openAICompatible) { $0.endpoint = "https://other.example.invalid/v1" }
        #expect(model.models[.openAICompatible] == nil)
        #expect(model.testResult["models-openai-compatible"] == nil)

        model.models[.claude] = []
        model.testResult["models-claude"] = "✗ Missing key"
        model.analysisModels[.openAI] = []
        model.testResult["analysisModels-openAI"] = "✗ Missing key"
        model.analysisModels[.gemini] = ["gemini-2.5-flash"]

        model.secrets[.engine(.claude)] = "sk-claude"
        model.saveSecret(.engine(.claude))
        model.secrets[.analysis(.openAI)] = "sk-openai"
        model.saveSecret(.analysis(.openAI))
        model.secrets[.analysis(.gemini)] = "sk-gemini"
        model.saveSecret(.analysis(.gemini))

        for _ in 0..<100 where model.models[.claude] != nil || model.analysisModels[.openAI] != nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(model.models[.claude] == nil)
        #expect(model.testResult["models-claude"] == nil)
        #expect(model.analysisModels[.openAI] == nil)
        #expect(model.testResult["analysisModels-openAI"] == nil)
        #expect(model.analysisModels[.gemini] == ["gemini-2.5-flash"])
    }

    @Test func fetchIfNeededSkipsCachedAndKnownMissingCloudKeys() async throws {
        let catalog = StubPickerCatalog()
        let (model, settings, _) = makeEnginesModel(catalog: catalog)
        settings.recognition.analysisConfigs[.local] = ModelEndpointConfig(
            endpoint: "http://127.0.0.1:11434/v1", model: "qwen2.5vl", credential: .analysis(.local)
        )

        model.models[.openAICompatible] = ["gpt-4o-mini"]
        model.fetchModelsIfNeeded(.openAICompatible)
        model.secrets[.engine(.claude)] = ""
        model.fetchModelsIfNeeded(.claude)
        model.secrets[.analysis(.openAI)] = ""
        model.fetchAnalysisModelsIfNeeded(.openAI)
        try await Task.sleep(for: .milliseconds(25))
        #expect(catalog.modelCalls.calls.isEmpty)

        model.secrets[.analysis(.local)] = ""
        model.fetchAnalysisModelsIfNeeded(.local)
        for _ in 0..<100 where model.analysisModels[.local] == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(catalog.modelCalls.calls == [.openAICompatible])
        #expect(model.analysisModels[.local] == ["qwen2.5vl", "llama3.2-vision"])
    }

    @Test func fetchAnalysisModelsNormalizesEmptyAndErrorStates() async throws {
        let emptyCatalog = StubPickerCatalog(result: .success([]))
        let (emptyModel, _, l10n) = makeEnginesModel(catalog: emptyCatalog)

        emptyModel.fetchAnalysisModels(.openAI)
        for _ in 0..<100 where emptyModel.fetchingAnalysisModels.contains(.openAI) || emptyModel.analysisModels[.openAI] == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(emptyModel.analysisModels[.openAI] == [])
        #expect(emptyModel.testResult["analysisModels-openAI"] == l10n[.enginesModelsEmpty])

        let failingCatalog = StubPickerCatalog(result: .failure(.engine(.authenticationFailed(.claude))))
        let (failingModel, _, _) = makeEnginesModel(catalog: failingCatalog)
        failingModel.fetchAnalysisModels(.claude)
        for _ in 0..<100 where failingModel.fetchingAnalysisModels.contains(.claude) || failingModel.analysisModels[.claude] == nil {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(failingModel.analysisModels[.claude] == [])
        #expect(failingModel.testResult["analysisModels-claude"]?.hasPrefix("✗ ") == true)
    }

    private func makeEnginesModel(
        catalog: any EngineCatalogProviding,
        credentials: FakeCredentialStore = FakeCredentialStore()
    ) -> (EnginesModel, FakeSettings, Localizer) {
        let settings = FakeSettings()
        let l10n = Localizer(preference: "en")
        let router = FakeRouter()
        let deps = SettingsDependencies(
            settings: settings,
            localizer: l10n,
            permissions: FakePermissions(),
            credentials: credentials,
            unlocker: FakeUnlocker(),
            catalog: catalog,
            glossary: nil,
            errors: StandardErrorPresenter(localizer: l10n, feedback: FeedbackCenter(), permissions: FakePermissions(), router: router),
            router: router
        )
        return (EnginesModel(dependencies: deps), settings, l10n)
    }
}

private struct StubPickerCatalog: EngineCatalogProviding {
    let modelCalls = CallLog<EngineID>()
    let result: Result<[String], AppError>

    init(result: Result<[String], AppError> = .success(["qwen2.5vl", "llama3.2-vision"])) {
        self.result = result
    }

    func translationEngines(settings: SettingsSnapshot) -> [EngineDescriptor] { [] }
    func health(of id: EngineID, settings: SettingsSnapshot, forceRefresh: Bool) async -> EngineHealth { .available }
    func testTranslation(_ id: EngineID, settings: SettingsSnapshot) async throws(AppError) -> String { "OK" }
    func testAnalysis(_ provider: AnalysisProvider, settings: SettingsSnapshot) async throws(AppError) -> String { "qwen2.5vl" }
    func models(for id: EngineID, endpoint: String, credential: CredentialRef?) async throws(AppError) -> [String] {
        modelCalls.append(id)
        return try result.get()
    }
    func benchmarkModels(_ id: EngineID, models: [String], settings: SettingsSnapshot) -> AsyncStream<ModelSpeedResult> {
        AsyncStream { $0.finish() }
    }
    func paddleStatus(settings: SettingsSnapshot) async -> PaddleInstallation {
        PaddleInstallation(isInstalled: false, version: nil, executablePath: nil, installCommand: "")
    }
    func generators(settings: SettingsSnapshot) async -> [EngineDescriptor] { [] }
    func testUpload(settings: SettingsSnapshot) async throws(AppError) -> UploadReceipt {
        throw .upload(.notConfigured)
    }
}
