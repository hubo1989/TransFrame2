import Foundation
import Testing
import TFDomain

@Suite("Translation engine & multi-source language options")
struct TranslationOptionsTests {
    @Test func enabledTranslationEnginesRespectsBuiltInAndCompatibleFlags() {
        var settings = EngineSettings()
        // By default all built-in engines are enabled.
        #expect(settings.enabledTranslationEngines == EngineID.builtInTranslation)

        var disabledDeepL = EngineConfig.defaults(for: .deepl)
        disabledDeepL.isEnabled = false
        settings.builtins[.deepl] = disabledDeepL

        let enabledCustom = CompatibleInstance(name: "Local LLM", config: EngineConfig(isEnabled: true, endpoint: "http://localhost:11434/v1"))
        let disabledCustom = CompatibleInstance(name: "Disabled LLM", config: EngineConfig(isEnabled: false, endpoint: "http://localhost:11435/v1"))
        settings.compatibleInstances = [enabledCustom, disabledCustom]

        let enabled = settings.enabledTranslationEngines
        #expect(!enabled.contains(.deepl))
        #expect(enabled.contains(.openAICompatible))
        #expect(enabled.contains(enabledCustom.engineID))
        #expect(!enabled.contains(disabledCustom.engineID))
    }

    @Test func translationJobAndBatchNormalizeMultiSourceLanguages() {
        let single = TranslationJob(
            source: .plainText(purpose: .popup), units: [TranslationUnit(text: "Hello")],
            from: nil, sourceLanguages: [.english], to: .simplifiedChinese, routing: .ordered([.mtran])
        )
        #expect(single.from == .english)
        #expect(single.sourceLanguages == [.english])

        let multi = TranslationJob(
            source: .plainText(purpose: .popup), units: [TranslationUnit(text: "Hello こんにちは")],
            from: nil, sourceLanguages: [.english, LanguageCode("ja")], to: .simplifiedChinese, routing: .ordered([.mtran])
        )
        #expect(multi.from == nil)
        #expect(multi.sourceLanguages == [.english, LanguageCode("ja")])

        let batch = TranslationBatch(
            units: [TranslationUnit(text: "Hello")], from: nil,
            sourceLanguages: [.english, LanguageCode("ja")], to: .simplifiedChinese
        )
        #expect(batch.from == nil)
        #expect(batch.sourceLanguages == [.english, LanguageCode("ja")])
    }
}
