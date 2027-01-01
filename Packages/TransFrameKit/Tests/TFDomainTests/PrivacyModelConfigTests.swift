import Foundation
import Testing
import TFDomain

@Suite("Privacy model configuration and loopback rules")
struct PrivacyModelConfigTests {
    @Test(arguments: [
        (11434, "", "http://127.0.0.1:11434/v1"),
        (11434, "/", "http://127.0.0.1:11434/v1"),
        (11434, "///", "http://127.0.0.1:11434/v1"),
        (8080, "v1", "http://127.0.0.1:8080/v1"),
        (8080, "/v1", "http://127.0.0.1:8080/v1"),
        (8080, "/v1/", "http://127.0.0.1:8080/v1"),
        (1234, "/ollama", "http://127.0.0.1:1234/ollama"),
        (1234, "ollama/v1/", "http://127.0.0.1:1234/ollama/v1"),
    ])
    func loopbackNormalizesPortAndPath(port: Int, path: String, expected: String) {
        let endpoint = LocalLoopbackEndpoint.make(port: port, path: path)
        #expect(endpoint?.urlString == expected)
    }

    @Test(arguments: [
        (0, "/v1"),
        (65536, "/v1"),
        (11434, "/../admin"),
        (11434, "/v1?foo=bar"),
        (11434, "/v1#frag"),
        (11434, "/v1\\evil"),
        (11434, "/user@host"),
        (11434, "/has space"),
    ])
    func loopbackRejectsInvalidPortOrPath(port: Int, path: String) {
        #expect(LocalLoopbackEndpoint.make(port: port, path: path) == nil)
    }

    @Test func loopbackParsesLegacyHostsAndRejectsNonLoopback() {
        #expect(LocalLoopbackEndpoint.validatedURLString("http://localhost:11434") == "http://127.0.0.1:11434/v1")
        #expect(LocalLoopbackEndpoint.validatedURLString("http://localhost:11434/v1/") == "http://127.0.0.1:11434/v1")
        #expect(LocalLoopbackEndpoint.validatedURLString("http://[::1]:8080") == "http://127.0.0.1:8080/v1")
        #expect(LocalLoopbackEndpoint.validatedURLString("http://127.0.0.1:11434/custom") == "http://127.0.0.1:11434/custom")
        #expect(LocalLoopbackEndpoint.validatedURLString("https://api.openai.com/v1") == nil)
        #expect(LocalLoopbackEndpoint.validatedURLString("http://192.168.1.2:11434/v1") == nil)
        #expect(LocalLoopbackEndpoint.validatedURLString("http://u:p@127.0.0.1:11434/v1") == nil)
        #expect(LocalLoopbackEndpoint.validatedURLString("http://127.0.0.1/v1") == nil)
        #expect(LocalLoopbackEndpoint.validatedURLString("https://127.0.0.1:11434/v1") == nil)
        let parts = LocalLoopbackEndpoint.componentsForEditing("https://evil.example/v1")
        #expect(parts.portText == "11434" && parts.pathText == "/v1")
    }

    @Test func privacySettingsDecodesDefaultsForNewFields() throws {
        let decoded = try JSONDecoder().decode(PrivacySettings.self, from: Data("{}".utf8))
        #expect(decoded.redactedCategories == SensitiveCategory.defaultRedacted)
        #expect(decoded.smartMosaicCategories == SensitiveCategory.defaultSmartMosaic)
        #expect(decoded.smartMosaicCategories.contains(.face))
        #expect(decoded.smartMosaicCategories.contains(.personalInfo))
        #expect(decoded.enhancedDetectionProvider == .followAnalysis)
        #expect(decoded.enhancedDetectionModelOverride.isEmpty)
        #expect(!decoded.cloudEnhancedDetection)
    }

    @Test func resolverReusesAnalysisCredentialsAndSupportsOverride() {
        var settings = SettingsSnapshot()
        settings.recognition.analysisProvider = .vision
        #expect(PrivacyModelResolver.resolve(settings: settings) == nil)

        settings.recognition.analysisProvider = .openAI
        settings.recognition.analysisConfigs[.openAI]?.model = "gpt-4o-mini"
        let followed = PrivacyModelResolver.resolve(settings: settings)
        #expect(followed?.provider == .openAI)
        #expect(followed?.model == "gpt-4o-mini")
        #expect(followed?.credential == .analysis(.openAI))
        #expect(followed?.locality == .cloud)
        #expect(followed?.isEndpointValid == true)

        settings.privacy.enhancedDetectionModelOverride = "gpt-4.1-mini"
        #expect(PrivacyModelResolver.resolve(settings: settings)?.model == "gpt-4.1-mini")

        settings.privacy.enhancedDetectionProvider = .local
        settings.privacy.enhancedDetectionModelOverride = ""
        settings.recognition.analysisConfigs[.local]?.endpoint = "http://127.0.0.1:11434"
        let localValid = PrivacyModelResolver.resolve(settings: settings)
        #expect(localValid?.endpoint == "http://127.0.0.1:11434/v1")
        #expect(localValid?.locality == .onDevice)
        #expect(localValid?.isEndpointValid == true)

        settings.recognition.analysisConfigs[.local]?.endpoint = "http://192.168.1.9:11434/v1"
        let localInvalid = PrivacyModelResolver.resolve(settings: settings)
        #expect(localInvalid?.isEndpointValid == false)
        #expect(localInvalid?.locality == .onDevice)
    }

    @Test func classifierDetectsJWTBearerAndConnectionStrings() {
        let jwt = "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U"
        let bearer = "Bearer abcdefghijklmnopqrstuvwxyz012345"
        let conn = "postgres://admin:supersecret@db.example.com:5432/app"
        let text = "auth \(jwt)\nheader \(bearer)\ndb \(conn)"
        let matches = SensitiveTextClassifier.matches(in: text)
        #expect(matches.map(\.category) == [.apiKey, .apiKey, .password])
        #expect(SensitiveTextClassifier.matches(in: "Bearer token is short; see https://example.com").isEmpty)
    }
}
