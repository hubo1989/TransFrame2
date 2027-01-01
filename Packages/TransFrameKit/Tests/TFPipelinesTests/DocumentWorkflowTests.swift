import Foundation
import Testing
import TFDomain
import TFDomainTestSupport
@testable import TFPipelines

struct DocumentWorkflowFixture {
    let sessions = DocumentSessionStore(composer: FakeFrameComposer())
    let executor = FakeRenderExecutor()
    let performance = FakePerformanceRecorder()
    let history = FakeHistoryWorkflow()

    var render: RenderService {
        RenderService(sessions: sessions, planner: RenderPlanner(measurer: FakeTextMeasurer()), executor: executor, performance: performance)
    }

    func recognition(_ engines: [FakeRecognitionEngine], detector: (any SensitiveContentDetecting)? = nil) -> RecognitionService {
        RecognitionService(
            sessions: sessions, render: render, engines: FakeRecognitionEngines(engines),
            guardian: PrivacyGuard(detector: detector), performance: performance
        )
    }

    func pipeline(
        recognition: RecognitionService, translators: [FakeTranslationEngine] = [], glossary: (any GlossaryStoring)? = nil,
        codes: (any CodeDetecting)? = nil, detector: (any SensitiveContentDetecting)? = nil,
        render: RenderService? = nil, enhancedDetector: (any EnhancedSensitiveContentDetecting)? = nil
    ) -> DocumentPipelineService {
        DocumentPipelineService(
            sessions: sessions, recognition: recognition,
            translation: TranslationService(engines: FakeTranslationEngines(translators), performance: performance),
            history: history, thumbnails: FakeImageCodec(), glossary: glossary, codes: codes, detector: detector,
            render: render, enhancedDetector: enhancedDetector, preferredLanguages: { ["fr-FR"] }
        )
    }

    func session(segments: [TextSegment]? = nil, context: CaptureContext? = nil) -> DocumentSession {
        var session = DocumentSession(origin: .importedFile(name: "fixture"), baseImage: TestImages.solid(width: 100, height: 80), context: context)
        if let segments {
            session.analysis = AnalysisResult(
                session: session.id, inputRevision: 0, inputFingerprint: CacheKey.fingerprint(session.baseImage),
                region: session.imageBounds, segments: segments,
                provenance: Provenance(engine: .visionText, configDigest: "fixture", locality: .onDevice, duration: .zero, sent: .nothing)
            )
        }
        return session
    }
}

private func line(_ text: String, y: Double = 10) -> RawObservation {
    RawObservation(text: text, box: FrameRect(x: 4, y: y, width: 32, height: 12), language: .english)
}

private func collect(_ stream: AsyncThrowingStream<DocumentPipelineEvent, any Error>) async throws -> [DocumentPipelineEvent] {
    var events: [DocumentPipelineEvent] = []
    for try await event in stream { events.append(event) }
    return events
}

@Suite("Document recognition and translation stages")
struct DocumentWorkflowTests {
    private let fixture = DocumentWorkflowFixture()

    @Test func recognizesPersistsResultsAndRestoresExcludedNoise() async throws {
        let engine = FakeRecognitionEngine(.visionText) { _ in RawRecognition(observations: [line("Welcome"), line("!", y: 36)]) }
        let id = await fixture.sessions.insert(fixture.session())
        let pipeline = fixture.pipeline(recognition: fixture.recognition([engine]))
        var settings = SettingsSnapshot()
        settings.languages.capture.source = .english
        let events = try await collect(pipeline.recognize(id, options: DocumentPipelineOptions(settings: settings, overridePrivacyGuard: true)))
        guard case .stage(.preparing) = events.first, case .finished = events.last else {
            Issue.record("Recognition events did not bracket the operation")
            return
        }
        let snapshot = try await fixture.sessions.snapshot(of: id)
        let result = try #require(snapshot.analysis)
        #expect(result.plainText == "Welcome")
        #expect(events.contains { if case .recognized(result) = $0 { true } else { false } })
        #expect(events.contains { if case .privacy(let report) = $0 { report.overriddenByUser } else { false } })
        #expect(engine.calls.calls.first?.hints == [.english])
        let excluded = try #require(result.excluded.first)
        try await pipeline.restoreExcluded(excluded.segment.id, in: id)
        let restored = try await fixture.sessions.snapshot(of: id)
        #expect(restored.analysis?.excluded.isEmpty == true)
        #expect(restored.analysis?.segments.contains { $0.id == excluded.segment.id } == true)
        await #expect(throws: AppError.invariant("not excluded")) { try await pipeline.restoreExcluded(SegmentID(), in: SessionID()) }
    }

    @Test func translationPublishesStagesUsesTargetOverrideAndWritesHistory() async throws {
        let engine = FakeRecognitionEngine(.openAICompatible, locality: .cloud) { _ in
            RawRecognition(observations: [line("Welcome")], sent: .image)
        }
        let primary = FakeTranslationEngine(.mtran, behavior: .translate { _ in "Bienvenue" })
        let secondary = FakeTranslationEngine(.deepl, behavior: .translate { _ in "Salut" })
        let pipeline = fixture.pipeline(recognition: fixture.recognition([engine]), translators: [primary, secondary])
        var session = fixture.session()
        session.suggestedName = "Release notes"
        let id = await fixture.sessions.insert(session)
        var settings = SettingsSnapshot()
        settings.recognition.analysisProvider = .openAI
        settings.engines.mode = .compare
        settings.engines.compareGroup = [.mtran, .deepl]
        settings.presentation.overlayMode = .replaceOriginal
        settings.presentation.automaticOverlay = false

        let options = DocumentPipelineOptions(settings: settings, target: LanguageCode("fr"), overridePrivacyGuard: true)
        let events = try await collect(pipeline.translate(id, options: options))
        let stages = events.compactMap { event in if case .stage(let stage) = event { stage } else { nil } }
        #expect(stages == [.preparing, .recognizing, .translating])
        #expect(events.contains { if case .translation(.finished) = $0 { true } else { false } })
        #expect(engine.calls.calls.first?.detail == .structured)
        #expect(primary.calls.calls.first?.to == LanguageCode("fr"))
        let translated = try await fixture.sessions.snapshot(of: id)
        #expect(translated.translation?.effective == .mtran)
        #expect(translated.translation?.privacy?.overriddenByUser == true)
        #expect(translated.presentation.showsTranslationOverlay)
        #expect(translated.presentation.overlayMode == .replaceOriginal)
        #expect(translated.editRevision == 0)
        let entry = try #require(fixture.history.recorded.calls.first)
        #expect(entry.kind == .screenshotTranslation)
        #expect(entry.source == "Welcome")
        #expect(entry.result == "Bienvenue")
        #expect(entry.tags == ["Release notes"])
        #expect(entry.thumbnail?.isEmpty == false)

        try await pipeline.selectEffectiveEngine(.deepl, in: id)
        #expect(try await fixture.sessions.snapshot(of: id).translation?.effectiveResult?.segments.first?.displayText == "Salut")
        #expect(primary.calls.count == 1)
        #expect(secondary.calls.count == 1)
        await #expect(throws: AppError.invariant("engine has no result")) {
            try await pipeline.selectEffectiveEngine(.google, in: id)
        }
    }

    @Test func translationReusesRevisedAnalysisAndScopesGlossaryAndContext() async throws {
        let translation = FakeTranslationEngine(.openAICompatible, capabilities: [.context, .glossary, .segmentIDs], behavior: .translate { _ in "OK" })
        let scoped = GlossaryEntry(source: "Release notes", target: "Notes", from: .english, to: LanguageCode("fr"), scope: .app(bundleID: "fixture.app"))
        let unrelated = GlossaryEntry(source: "Release", target: "Never", to: LanguageCode("fr"), scope: .app(bundleID: "other.app"))
        let glossary = FakeGlossaryStore([scoped, unrelated])
        let pipeline = fixture.pipeline(recognition: fixture.recognition([]), translators: [translation], glossary: glossary)
        let box = DocumentRect(x: 4, y: 4, width: 50, height: 16)
        let revised = TextSegment(text: "Notes", revisedText: "Release notes", box: box)
        let code = TextSegment(kind: .code(language: nil), text: "let a = 1", box: box, translatability: .keepOriginal(.code))
        let context = CaptureContext(appBundleID: "fixture.app", appName: "Notes", windowTitle: "Changelog")
        let id = await fixture.sessions.insert(fixture.session(segments: [revised, code], context: context))
        var settings = SettingsSnapshot()
        settings.languages.capture.source = .english
        settings.languages.capture.target = .specific(LanguageCode("fr"))
        settings.engines.orderedChain = [.openAICompatible]
        settings.prompts.custom[PromptKey(engine: .openAICompatible, scene: .screenshot)] = "Use concise translations"
        settings.presentation.defaultDisplay = .textDrawer
        let events = try await collect(pipeline.translate(id, options: DocumentPipelineOptions(settings: settings)))
        #expect(!events.contains { if case .stage(.recognizing) = $0 { true } else { false } })
        let batch = try #require(translation.calls.calls.first)
        #expect(batch.units.map(\.id) == [revised.id])
        #expect(batch.units.map(\.text) == ["Release notes"])
        #expect(batch.prompt?.template == "Use concise translations")
        #expect(batch.glossary == [scoped])
        #expect(batch.context?.windowTitle == "Changelog")
        #expect(try await fixture.sessions.snapshot(of: id).presentation.showsTranslationOverlay == false)
        #expect(fixture.history.recorded.calls.first?.thumbnail == nil)
    }

    @Test func noTranslatableUnitsFailWithoutHistory() async throws {
        let id = await fixture.sessions.insert(fixture.session(segments: []))
        let pipeline = fixture.pipeline(recognition: fixture.recognition([]))
        await #expect(throws: AppError.translation(.noTranslatableText)) {
            _ = try await collect(pipeline.translate(id, options: DocumentPipelineOptions(settings: SettingsSnapshot())))
        }
        #expect(fixture.history.recorded.calls.isEmpty)
        #expect(try await fixture.sessions.snapshot(of: id).translation == nil)
        await #expect(throws: AppError.cancelled) {
            _ = try await collect(pipeline.recognize(SessionID(), options: DocumentPipelineOptions(settings: SettingsSnapshot())))
        }
    }

    @Test func cancellationDiscardsAnInFlightRecognition() async throws {
        let (started, signal) = AsyncStream<Void>.makeStream()
        let engine = FakeRecognitionEngine(.visionText) { _ throws(AppError) in
            signal.yield()
            signal.finish()
            do { try await Task.sleep(for: .seconds(30)) } catch { throw .cancelled }
            return RawRecognition(observations: [line("Unwanted")])
        }
        let id = await fixture.sessions.insert(fixture.session())
        let pipeline = fixture.pipeline(recognition: fixture.recognition([engine]))
        let stream = pipeline.recognize(id, options: DocumentPipelineOptions(settings: SettingsSnapshot()))
        var iterator = started.makeAsyncIterator()
        _ = await iterator.next()
        await pipeline.cancel(id)
        await #expect(throws: AppError.cancelled) { _ = try await collect(stream) }
        #expect(try await fixture.sessions.snapshot(of: id).analysis == nil)
    }

    @Test func mosaicClipsFindingsAndUndoesAsOnePrivacyEdit() async throws {
        let findings = [
            SensitiveFinding(category: .email, box: FrameRect(x: 0, y: 2, width: 12, height: 10), confidence: 0.9),
            SensitiveFinding(category: .apiKey, box: FrameRect(x: 32, y: 12, width: 10, height: 12), confidence: 1),
            SensitiveFinding(category: .password, box: FrameRect(x: 20, y: 20, width: 10, height: 10), confidence: 0.2),
            SensitiveFinding(category: .face, box: FrameRect(x: 50, y: 40, width: 20, height: 20), confidence: 0.9),
        ]
        var session = fixture.session(segments: [])
        session.crop = DocumentRect(x: 8, y: 8, width: 62, height: 52)
        let id = await fixture.sessions.insert(session)
        let detector = FakeSensitiveDetector(findings)
        let pipeline = fixture.pipeline(recognition: fixture.recognition([]), detector: detector, render: fixture.render)
        #expect(try await pipeline.smartMosaic(id, settings: SettingsSnapshot()) == 3)
        let after = try await fixture.sessions.snapshot(of: id)
        #expect(after.annotations.map(\.bounds) == [
            DocumentRect(x: 40, y: 20, width: 10, height: 12),
            DocumentRect(x: 8, y: 10, width: 12, height: 10),
            DocumentRect(x: 58, y: 48, width: 12, height: 12),
        ])
        #expect(after.annotations.allSatisfy { $0.role == .redaction })
        #expect(after.analysis == nil)
        #expect(after.analysisInputRevision == 1)
        #expect(detector.calls.calls.first?.pixelSize == PixelSize(width: 62, height: 52))
        #expect(await fixture.sessions.undo(id))
        #expect(try await fixture.sessions.snapshot(of: id).annotations.isEmpty)
        #expect(await fixture.sessions.undo(id) == false)
        let noFindings = fixture.pipeline(recognition: fixture.recognition([]), detector: FakeSensitiveDetector([]), render: fixture.render)
        #expect(try await noFindings.smartMosaic(id, settings: SettingsSnapshot()) == 0)
        #expect(try await fixture.pipeline(recognition: fixture.recognition([])).smartMosaic(id, settings: SettingsSnapshot()) == 0)
    }

    @Test func smartMosaicMergesDeduplicatesMasksCloudInputAndFallsBack() async throws {
        let localKey = SensitiveFinding(category: .apiKey, box: FrameRect(x: 10, y: 10, width: 20, height: 10), confidence: 0.99)
        let localLow = SensitiveFinding(category: .email, box: FrameRect(x: 50, y: 10, width: 20, height: 10), confidence: 0.3)
        let enhancedOverlap = SensitiveFinding(category: .apiKey, box: FrameRect(x: 12, y: 10, width: 20, height: 10), confidence: 0.95)
        let enhancedNew = SensitiveFinding(category: .personalInfo, box: FrameRect(x: 50, y: 40, width: 25, height: 12), confidence: 0.9)
        let merged = SensitiveFindingMerger.merge(
            local: [localKey, localLow], enhanced: [enhancedOverlap, enhancedNew],
            allowed: SensitiveCategory.defaultSmartMosaic, minimumConfidence: 0.5
        )
        #expect(merged == [localKey, enhancedNew])

        let session = fixture.session(segments: [])
        let id = await fixture.sessions.insert(session)
        let local = FakeSensitiveDetector([localKey])
        let enhanced = FakeEnhancedDetector(result: .success([enhancedOverlap, enhancedNew]))
        let pipeline = fixture.pipeline(recognition: fixture.recognition([]), detector: local, render: fixture.render, enhancedDetector: enhanced)

        var cloudSettings = SettingsSnapshot()
        cloudSettings.privacy.cloudEnhancedDetection = true
        cloudSettings.privacy.enhancedDetectionProvider = .openAI
        let cloudOutcome = try await pipeline.smartMosaicDetailed(id, settings: cloudSettings)
        #expect(cloudOutcome.count == 2)
        #expect(cloudOutcome.usedModel == "gpt-4o-mini")
        #expect(cloudOutcome.enhancedFallbackError == nil)
        let cloudImage = try #require(enhanced.images.calls.first)
        #expect(TestImages.pixel(cloudImage, x: 15, y: 15).r == 0)
        #expect(TestImages.pixel(cloudImage, x: 15, y: 15).g == 0)
        #expect(TestImages.pixel(cloudImage, x: 15, y: 15).b == 0)
        #expect(TestImages.pixel(cloudImage, x: 80, y: 60).r == 255)

        var localSettings = SettingsSnapshot()
        localSettings.privacy.cloudEnhancedDetection = true
        localSettings.privacy.enhancedDetectionProvider = .local
        let localOutcome = try await pipeline.smartMosaicDetailed(id, settings: localSettings)
        #expect(localOutcome.usedModel == "qwen2.5vl")
        let localImage = try #require(enhanced.images.calls.last)
        #expect(TestImages.pixel(localImage, x: 15, y: 15).r == 255)

        let failing = FakeEnhancedDetector(result: .failure(.engine(.timedOut(.openAICompatible))))
        let fallbackPipeline = fixture.pipeline(recognition: fixture.recognition([]), detector: local, render: fixture.render, enhancedDetector: failing)
        let fallbackOutcome = try await fallbackPipeline.smartMosaicDetailed(id, settings: cloudSettings)
        #expect(fallbackOutcome.count == 1)
        #expect(fallbackOutcome.usedModel == nil)
        #expect(fallbackOutcome.enhancedFallbackError == .engine(.timedOut(.openAICompatible)))

        let cancelling = FakeEnhancedDetector(result: .failure(.cancelled))
        let cancelPipeline = fixture.pipeline(recognition: fixture.recognition([]), detector: local, render: fixture.render, enhancedDetector: cancelling)
        await #expect(throws: AppError.cancelled) {
            _ = try await cancelPipeline.smartMosaicDetailed(id, settings: cloudSettings)
        }
    }

    @Test func translationSupportsEngineOverrideAndMultiSourceLanguages() async throws {
        let ocr = FakeRecognitionEngine(.visionText) { _ in
            RawRecognition(observations: [line("Hello こんにちは")])
        }
        let defaultEngine = FakeTranslationEngine(.mtran, behavior: .translate { _ in "MTran" })
        let overrideEngine = FakeTranslationEngine(.deepl, behavior: .translate { _ in "DeepL" })
        let pipeline = fixture.pipeline(recognition: fixture.recognition([ocr]), translators: [defaultEngine, overrideEngine])
        let id = await fixture.sessions.insert(fixture.session())
        var settings = SettingsSnapshot()
        settings.engines.mode = .ordered
        settings.engines.orderedChain = [.mtran]

        let sources = [LanguageCode.english, LanguageCode("ja")]
        let options = DocumentPipelineOptions(
            settings: settings, sourceLanguages: sources, target: .simplifiedChinese, engine: .deepl
        )
        _ = try await collect(pipeline.translate(id, options: options))

        // OCR received both source languages as hints and persisted them on the analysis.
        #expect(ocr.calls.calls.first?.hints == sources)
        let snapshot = try await fixture.sessions.snapshot(of: id)
        #expect(snapshot.analysis?.languages == sources)

        // Override engine ran instead of the default orderedChain engine.
        #expect(defaultEngine.calls.calls.isEmpty)
        #expect(overrideEngine.calls.count == 1)
        let batch = try #require(overrideEngine.calls.calls.first)
        #expect(batch.from == nil)
        #expect(batch.sourceLanguages == sources)
        #expect(batch.to == .simplifiedChinese)
        #expect(snapshot.translation?.effective == .deepl)

        // Changing source languages triggers re-recognition with the new language hints.
        let newSources = [LanguageCode("fr")]
        _ = try await collect(pipeline.translate(
            id, options: DocumentPipelineOptions(settings: settings, sourceLanguages: newSources, target: .simplifiedChinese, engine: .deepl)
        ))
        #expect(ocr.calls.count == 2)
        #expect(ocr.calls.calls.last?.hints == newSources)
    }

    @Test func glossaryMatchesMultipleSourceLanguages() {
        let enEntry = GlossaryEntry(source: "frame", target: "帧", from: .english, to: .simplifiedChinese)
        let jaEntry = GlossaryEntry(source: "翻訳", target: "译文", from: LanguageCode("ja"), to: .simplifiedChinese)
        let deEntry = GlossaryEntry(source: "Hallo", target: "你好", from: LanguageCode("de"), to: .simplifiedChinese)
        let matched = GlossaryMatcher.matches(
            [enEntry, jaEntry, deEntry],
            in: ["frame 翻訳 Hallo"],
            sourceLanguages: [.english, LanguageCode("ja")],
            to: .simplifiedChinese,
            app: nil
        )
        #expect(matched == [enEntry, jaEntry])
    }

    @Test func textTranslationSupportsSourceLanguagesTargetAndEngineOverride() async throws {
        let defaultEngine = FakeTranslationEngine(.mtran, behavior: .translate { _ in "MTran" })
        let customEngine = FakeTranslationEngine(.google, behavior: .translate { _ in "Google" })
        let pipeline = fixture.pipeline(recognition: fixture.recognition([]), translators: [defaultEngine, customEngine])
        let translation = TranslationService(engines: FakeTranslationEngines([defaultEngine, customEngine]), performance: fixture.performance)
        let fakeText = FakeSelectedText(text: "Hello")
        let service = TextTranslationService(
            capturer: fakeText, inserter: fakeText, pasteboard: FakePasteboard(),
            translation: translation, pipeline: pipeline, history: fixture.history, generators: nil
        )
        var settings = SettingsSnapshot()
        settings.engines.orderedChain = [.mtran]

        let sources = [LanguageCode.english, LanguageCode("ja")]
        let result = try await service.translate(
            text: "Hello こんにちは", anchor: nil, sourceLanguages: sources, target: LanguageCode("fr"),
            engine: .google, settings: settings
        )
        #expect(defaultEngine.calls.calls.isEmpty)
        #expect(customEngine.calls.count == 1)
        #expect(customEngine.calls.calls.first?.sourceLanguages == sources)
        #expect(customEngine.calls.calls.first?.to == LanguageCode("fr"))
        #expect(result.sourceLanguages == sources)
        #expect(result.to == LanguageCode("fr"))
        #expect(result.outcome.effective == EngineID.google)
    }

    @Test func partialRetranslateAfterAddingCompareEngineKeepsUnselectedSegmentsOutOfNewEngine() async throws {
        let mtran = FakeTranslationEngine(.mtran, behavior: .translate { "mtran:\($0)" })
        let deepl = FakeTranslationEngine(.deepl, behavior: .translate { "deepl:\($0)" })
        let pipeline = fixture.pipeline(recognition: fixture.recognition([]), translators: [mtran, deepl])
        let first = TextSegment(text: "One", box: DocumentRect(x: 4, y: 4, width: 40, height: 14))
        let second = TextSegment(text: "Two", box: DocumentRect(x: 4, y: 24, width: 40, height: 14))
        let id = await fixture.sessions.insert(fixture.session(segments: [first, second]))

        var settings = SettingsSnapshot()
        settings.languages.capture.source = .english
        settings.languages.capture.target = .specific(LanguageCode("ja"))
        settings.engines.mode = .ordered
        settings.engines.orderedChain = [.mtran]
        _ = try await collect(pipeline.translate(id, options: DocumentPipelineOptions(settings: settings)))

        settings.engines.mode = .compare
        settings.engines.compareGroup = [.mtran, .deepl]
        let partialOptions = DocumentPipelineOptions(
            settings: settings, cache: .forceRefresh, selectedSegments: [first.id]
        )
        _ = try await collect(pipeline.translate(id, options: partialOptions))

        let snapshot = try await fixture.sessions.snapshot(of: id)
        let mtranResult = try #require(snapshot.translation?.results.first { $0.id == .mtran })
        let deeplResult = try #require(snapshot.translation?.results.first { $0.id == .deepl })
        #expect(Set(mtranResult.segments.map(\.id)) == [first.id, second.id])
        #expect(mtranResult.segments.first { $0.id == second.id }?.translated == "mtran:Two")
        #expect(deeplResult.segments.map(\.id) == [first.id])
        #expect(deeplResult.segments.map(\.translated) == ["deepl:One"])

        try await pipeline.selectEffectiveEngine(.deepl, in: id)
        let switched = try await fixture.sessions.snapshot(of: id)
        #expect(switched.effectiveTranslation?.map(\.id) == [first.id])
        #expect(switched.effectiveTranslation?.map(\.translated) == ["deepl:One"])

        try await pipeline.selectEffectiveEngine(.mtran, in: id)
        let restored = try await fixture.sessions.snapshot(of: id)
        #expect(Set(restored.effectiveTranslation?.map(\.id) ?? []) == [first.id, second.id])
    }
}

private struct FakeEnhancedDetector: EnhancedSensitiveContentDetecting {
    let images = CallLog<PixelImage>()
    let result: Result<[SensitiveFinding], AppError>

    func detect(
        in image: PixelImage, categories: Set<SensitiveCategory>, settings: SettingsSnapshot
    ) async throws(AppError) -> [SensitiveFinding] {
        images.append(image)
        return try result.get()
    }
}
