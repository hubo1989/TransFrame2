import Foundation
import Testing
import TFDomain
import TFDomainTestSupport
@testable import TFRecognitionInfra

@Suite("Privacy VLM detector and loopback enforcement")
struct PrivacyVLMDetectorTests {
    @Test func parserHandlesFencesAliasesFilteringAndBounds() throws {
        let output = """
        ```json
        {"findings":[
          {"category":"api_key","bbox":[100,200,300,260],"confidence":0.95},
          {"category":"avatar","bbox":[0,0,100,100],"confidence":0.9},
          {"category":"pii","bbox":[500,500,600,550]},
          {"category":"phone","bbox":[10,10,50,50],"confidence":0.99},
          {"category":"email","bbox":[200,200,200,240],"confidence":0.99},
          {"category":"unknown","bbox":[10,10,50,50],"confidence":0.99}
        ]}
        ```
        """
        let allowed: Set<SensitiveCategory> = [.apiKey, .face, .personalInfo, .email]
        let findings = try PrivacyVLMResponseParser.parse(output, width: 1000, height: 500, allowed: allowed, engine: .openAICompatible)
        #expect(findings.map(\.category) == [.apiKey, .face, .personalInfo])
        #expect(findings[0].box == FrameRect(x: 98, y: 98, width: 204, height: 34))
        #expect(findings[1].box == FrameRect(x: 0, y: 0, width: 102, height: 52))
        #expect(findings[2].confidence == 0.85)
    }

    @Test func parserRejectsInvalidJSON() {
        #expect(throws: AppError.engine(.invalidResponse(.openAICompatible, detail: "invalid privacy output"))) {
            _ = try PrivacyVLMResponseParser.parse("not json at all", width: 100, height: 100, allowed: [.apiKey], engine: .openAICompatible)
        }
    }

    @Test func detectorReusesAnalysisCredentialAndModelOverride() async throws {
        let transport = FakeHTTPTransport()
        let reply = #"{"choices":[{"message":{"content":"#
            + #""{\"findings\":[{\"category\":\"face\",\"bbox\":[100,100,500,500],\"confidence\":0.9}]}"}"#
            + #","finish_reason":"stop"}]}"#
        transport.on(pathSuffix: "/chat/completions", json: reply)
        let lookedUp = CallLog<CredentialRef>()
        let detector = VLMSensitiveContentDetector(transport: transport) { ref throws(AppError) in
            lookedUp.append(ref)
            return "secret-key"
        }
        var settings = SettingsSnapshot()
        settings.recognition.analysisProvider = .openAI
        settings.privacy.enhancedDetectionModelOverride = "gpt-4.1-mini"
        let findings = try await detector.detect(in: TestImages.solid(width: 100, height: 100), categories: [.face], settings: settings)
        #expect(findings.map(\.category) == [.face])
        #expect(lookedUp.calls == [.analysis(.openAI)])
        let request = try #require(transport.requests.calls.first)
        #expect(request.headers["Authorization"] == "Bearer secret-key")
        let body = try #require(request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        #expect(body["model"] as? String == "gpt-4.1-mini")
    }

    @Test func localDetectorAppendsV1AndRejectsNonLoopback() async throws {
        let transport = FakeHTTPTransport()
        transport.onAny(json: #"{"choices":[{"message":{"content":"{\"findings\":[]}"},"finish_reason":"stop"}]}"#)
        let detector = VLMSensitiveContentDetector(transport: transport) { _ throws(AppError) in nil }
        var settings = SettingsSnapshot()
        settings.privacy.enhancedDetectionProvider = .local
        settings.recognition.analysisConfigs[.local]?.endpoint = "http://127.0.0.1:11434"
        _ = try await detector.detect(in: TestImages.solid(width: 32, height: 32), categories: [.face], settings: settings)
        let url = try #require(transport.requests.calls.first?.url.absoluteString)
        #expect(url == "http://127.0.0.1:11434/v1/chat/completions")

        settings.recognition.analysisConfigs[.local]?.endpoint = "http://192.168.1.5:11434/v1"
        await #expect(throws: AppError.engine(.notConfigured(.openAICompatible))) {
            _ = try await detector.detect(in: TestImages.solid(width: 32, height: 32), categories: [.face], settings: settings)
        }
        #expect(transport.requests.calls.count == 1)
    }

    @Test func recognitionFactoryEnforcesLoopbackForLocalAnalysis() {
        let transport = FakeHTTPTransport()
        let factory = RecognitionEngineFactory(transport: transport, secrets: { _ throws(AppError) in nil })
        var settings = SettingsSnapshot()
        settings.recognition.analysisConfigs[.local]?.endpoint = "http://127.0.0.1:11434"
        #expect(factory.analysisEngine(.local, settings: settings) != nil)
        settings.recognition.analysisConfigs[.local]?.endpoint = "https://example.com/v1"
        #expect(factory.analysisEngine(.local, settings: settings) == nil)
    }
}
