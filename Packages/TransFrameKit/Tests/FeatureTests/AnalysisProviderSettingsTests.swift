import Foundation
import Testing
import TFDesignSystem
import TFDomain
import TFDomainTestSupport
import TFLocalization
import TFWorkspaceUI
@testable import SettingsFeature

@Suite("Analysis provider configuration while using Vision")
@MainActor
struct AnalysisProviderSettingsTests {
    @Test func configuresAndTestsOpenAIWithoutChangingActiveVisionProvider() async throws {
        let settings = FakeSettings()
        settings.recognition.analysisProvider = .vision
        settings.privacy.enhancedDetectionProvider = .openAI

        let ref = CredentialRef.analysis(.openAI)
        let credentials = FakeCredentialStore()
        let catalog = StubAnalysisCatalog()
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
        let model = EnginesModel(dependencies: deps)

        model.secrets[ref] = ""
        let initialResolved = try #require(model.resolvedPrivacyModel)
        #expect(initialResolved.provider == .openAI)
        #expect(model.isPrivacyCredentialMissing(for: initialResolved))

        model.updateAnalysis(.openAI) {
            $0.endpoint = "https://proxy.example.invalid/v1"
            $0.model = "gpt-4.1-mini"
            $0.apiMode = .responses
        }
        model.secrets[ref] = "sk-fixture-key"
        model.saveSecret(ref)
        for _ in 0..<100 where credentials.secrets.current[ref] != "sk-fixture-key" {
            try await Task.sleep(for: .milliseconds(5))
        }

        #expect(settings.recognition.analysisProvider == .vision)
        #expect(credentials.secrets.current[ref] == "sk-fixture-key")

        let updatedResolved = try #require(model.resolvedPrivacyModel)
        #expect(updatedResolved.endpoint == "https://proxy.example.invalid/v1")
        #expect(updatedResolved.model == "gpt-4.1-mini")
        #expect(updatedResolved.apiMode == .responses)
        #expect(!model.isPrivacyCredentialMissing(for: updatedResolved))

        model.testAnalysis(.openAI)
        for _ in 0..<100 where model.testResult["analysis-openAI"] == l10n[.enginesTesting] {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(catalog.testedProviders.calls == [.openAI])
        #expect(model.testResult["analysis-openAI"] == "✓ gpt-4.1-mini")
        #expect(model.testResult["analysis"] == nil)
        #expect(settings.recognition.analysisProvider == .vision)
    }
}

private struct StubAnalysisCatalog: EngineCatalogProviding {
    let testedProviders = CallLog<AnalysisProvider>()

    func translationEngines(settings: SettingsSnapshot) -> [EngineDescriptor] { [] }
    func health(of id: EngineID, settings: SettingsSnapshot, forceRefresh: Bool) async -> EngineHealth { .unverified }
    func testTranslation(_ id: EngineID, settings: SettingsSnapshot) async throws(AppError) -> String { "" }

    func testAnalysis(_ provider: AnalysisProvider, settings: SettingsSnapshot) async throws(AppError) -> String {
        testedProviders.append(provider)
        return settings.recognition.config(for: provider)?.model ?? ""
    }

    func models(for id: EngineID, endpoint: String, credential: CredentialRef?) async throws(AppError) -> [String] { [] }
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
