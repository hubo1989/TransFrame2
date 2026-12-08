import CoreGraphics
import Foundation
import Testing
import TFDomain
import TFDomainTestSupport
@testable import TFPipelines

@Suite("Silent pre-run, cloud guard, and deferred StyleSampler")
struct PreRunAndStyleDeferralTests {
    private func makePipeline(
        engines: [FakeRecognitionEngine],
        translationEngines: [FakeTranslationEngine] = []
    ) -> (DocumentPipelineService, DocumentWorkflowFixture) {
        let fixture = DocumentWorkflowFixture()
        let recognition = fixture.recognition(engines)
        let translation = TranslationService(engines: FakeTranslationEngines(translationEngines), performance: fixture.performance)
        let pipeline = DocumentPipelineService(
            sessions: fixture.sessions, recognition: recognition, translation: translation,
            history: FakeHistoryWorkflow(), thumbnails: FakeImageCodec(), glossary: nil, codes: nil, detector: nil
        )
        return (pipeline, fixture)
    }

    @Test func localPreRunPopulatesCacheAndCoalescesInFlightRecognize() async throws {
        let (entered, enter) = AsyncStream<Void>.makeStream()
        let (release, finish) = AsyncStream<Void>.makeStream()
        let vision = FakeRecognitionEngine(.visionText, locality: .onDevice) { _ in
            enter.finish()
            for await _ in release {}
            return RawRecognition(observations: [RawObservation(text: "Pre-run text", box: FrameRect(x: 4, y: 4, width: 40, height: 14))])
        }
        let (pipeline, fixture) = makePipeline(engines: [vision])
        let id = await fixture.sessions.insert(fixture.session())
        let settings = SettingsSnapshot()

        let preRun = Task { await pipeline.preRunRecognition(id, settings: settings) }
        for await _ in entered {}

        let formal = Task<AnalysisResult?, any Error> {
            var found: AnalysisResult?
            for try await event in pipeline.recognize(id, options: DocumentPipelineOptions(settings: settings)) {
                if case .recognized(let result) = event { found = result }
            }
            return found
        }
        finish.finish()
        await preRun.value
        let recognized = try await formal.value

        #expect(vision.calls.count == 1)
        #expect(recognized?.plainText == "Pre-run text")

        var cachedResult: AnalysisResult?
        for try await event in pipeline.recognize(id, options: DocumentPipelineOptions(settings: settings)) {
            if case .recognized(let result) = event { cachedResult = result }
        }
        #expect(vision.calls.count == 1)
        #expect(cachedResult?.provenance.fromCache == true)
    }

    @Test(arguments: [EngineID.paddleCloud, EngineID.openAICompatible])
    func cloudAndVLMEnginesNeverTriggerSilentPreRun(engineID: EngineID) async throws {
        let cloud = FakeRecognitionEngine(engineID, locality: .cloud) { _ in
            RawRecognition(observations: [RawObservation(text: "Cloud", box: FrameRect(x: 0, y: 0, width: 20, height: 10))], sent: .image)
        }
        let (pipeline, fixture) = makePipeline(engines: [cloud])
        let id = await fixture.sessions.insert(fixture.session())
        var settings = SettingsSnapshot()
        settings.recognition.ocrEngine = engineID

        await pipeline.preRunRecognition(id, settings: settings)
        #expect(cloud.calls.calls.isEmpty)
        #expect(fixture.executor.plans.calls.isEmpty)
    }

    @Test func pureOCRSkipsStyleSamplerAndOverlayTranslationPopulatesColors() async throws {
        let vision = FakeRecognitionEngine(.visionText, locality: .onDevice) { _ in
            RawRecognition(observations: [RawObservation(text: "Hello world", box: FrameRect(x: 10, y: 10, width: 80, height: 16))])
        }
        let translator = FakeTranslationEngine(.appleTranslation, locality: .onDevice, behavior: .translate { _ in "你好世界" })
        let (pipeline, fixture) = makePipeline(engines: [vision], translationEngines: [translator])
        let id = await fixture.sessions.insert(DocumentSession(
            origin: .importedFile(name: "fixture"),
            baseImage: TestImages.solid(width: 120, height: 60, color: RGBA(red: 0.1, green: 0.2, blue: 0.3))
        ))
        var settings = SettingsSnapshot()
        settings.engines.orderedChain = [.appleTranslation]

        // 1. Pure OCR skips StyleSampler: foreground/background remain nil.
        var ocrResult: AnalysisResult?
        for try await event in pipeline.recognize(id, options: DocumentPipelineOptions(settings: settings)) {
            if case .recognized(let result) = event { ocrResult = result }
        }
        let segmentAfterOCR = try #require(ocrResult?.segments.first)
        #expect(segmentAfterOCR.style?.background == nil)
        #expect(segmentAfterOCR.style?.foreground == nil)

        // 2. Switching to in-place overlay translation populates sampled colors without re-running OCR.
        for try await _ in pipeline.translate(id, options: DocumentPipelineOptions(settings: settings)) {}
        let session = try await fixture.sessions.snapshot(of: id)
        let segmentAfterTranslate = try #require(session.analysis?.segments.first)
        #expect(vision.calls.count == 1)
        #expect(segmentAfterTranslate.style?.background != nil)
        #expect(segmentAfterTranslate.style?.foreground != nil)
    }

    @Test func togglingOverlayFromDrawerOnlyPopulatesColorsOnDemand() async throws {
        let vision = FakeRecognitionEngine(.visionText, locality: .onDevice) { _ in
            RawRecognition(observations: [RawObservation(text: "Hello world", box: FrameRect(x: 10, y: 10, width: 80, height: 16))])
        }
        let translator = FakeTranslationEngine(.appleTranslation, locality: .onDevice, behavior: .translate { _ in "你好世界" })
        let (pipeline, fixture) = makePipeline(engines: [vision], translationEngines: [translator])
        let id = await fixture.sessions.insert(DocumentSession(
            origin: .importedFile(name: "fixture"),
            baseImage: TestImages.solid(width: 120, height: 60, color: RGBA(red: 0.1, green: 0.2, blue: 0.3))
        ))
        var settings = SettingsSnapshot()
        settings.engines.orderedChain = [.appleTranslation]
        settings.presentation.defaultDisplay = .textDrawer

        for try await _ in pipeline.translate(id, options: DocumentPipelineOptions(settings: settings)) {}
        let beforeToggle = try await fixture.sessions.snapshot(of: id)
        #expect(beforeToggle.analysis?.segments.first?.style?.background == nil)

        await pipeline.prepareOverlayStyles(id)
        let afterToggle = try await fixture.sessions.snapshot(of: id)
        #expect(afterToggle.analysis?.segments.first?.style?.background != nil)
        #expect(afterToggle.analysis?.segments.first?.style?.foreground != nil)
    }
}
