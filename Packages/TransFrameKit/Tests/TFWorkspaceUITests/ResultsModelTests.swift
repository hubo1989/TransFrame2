import AppKit
import Foundation
import SwiftUI
import Testing
import TFDesignSystem
import TFDomain
import TFDomainTestSupport
import TFLocalization
import TFPipelines
import TFRenderInfra
@testable import TFWorkspaceUI

@Suite("ResultsModel duration, hover scope, and auto-copy")
@MainActor
struct ResultsModelTests {
    private final class StubPipeline: DocumentPipelineWorkflow, @unchecked Sendable {
        let store: DocumentSessionStore
        let id: SessionID
        let cached: Bool
        let delay: Duration
        var recordedOptions: [DocumentPipelineOptions] = []

        init(store: DocumentSessionStore, id: SessionID, cached: Bool = false, delay: Duration = .milliseconds(15)) {
            self.store = store
            self.id = id
            self.cached = cached
            self.delay = delay
        }

        func recognize(_ id: SessionID, options: DocumentPipelineOptions) -> AsyncThrowingStream<DocumentPipelineEvent, any Error> {
            AsyncThrowingStream { continuation in
                Task {
                    let op = (try? await store.beginOperation(.recognition, on: id))?.0 ?? OperationID()
                    continuation.yield(.stage(.recognizing))
                    if !cached { try? await Task.sleep(for: delay) }
                    let segment = TextSegment(id: SegmentID(), kind: .text, text: "Recognized line", box: DocumentRect(x: 10, y: 10, width: 200, height: 24))
                    let analysis = AnalysisResult(
                        session: id, inputRevision: 0, inputFingerprint: ContentHash(sha256: Data()),
                        region: DocumentRect(x: 0, y: 0, width: 300, height: 200), segments: [segment],
                        provenance: Provenance(engine: .visionText, configDigest: "", locality: .onDevice, fromCache: cached, duration: delay, sent: .nothing)
                    )
                    try? await store.writeAnalysis(analysis, kind: .recognition, operation: op)
                    continuation.yield(.recognized(analysis))
                    continuation.finish()
                }
            }
        }

        func translate(_ id: SessionID, options: DocumentPipelineOptions) -> AsyncThrowingStream<DocumentPipelineEvent, any Error> {
            recordedOptions.append(options)
            return AsyncThrowingStream { continuation in
                Task {
                    let op = (try? await store.beginOperation(.translation, on: id))?.0 ?? OperationID()
                    continuation.yield(.stage(.recognizing))
                    let segment = TextSegment(
                        id: SegmentID(), kind: .text, text: "Hello",
                        box: DocumentRect(x: 10, y: 10, width: 200, height: 24)
                    )
                    let analysis = AnalysisResult(
                        session: id, inputRevision: 0, inputFingerprint: ContentHash(sha256: Data()),
                        region: DocumentRect(x: 0, y: 0, width: 300, height: 200), segments: [segment],
                        provenance: Provenance(
                            engine: .visionText, configDigest: "", locality: .onDevice,
                            fromCache: cached, duration: .milliseconds(10), sent: .nothing
                        )
                    )
                    try? await store.writeAnalysis(analysis, kind: .translation, operation: op)
                    continuation.yield(.recognized(analysis))
                    continuation.yield(.stage(.translating))
                    let bilingual = BilingualSegment(
                        id: segment.id, source: "Hello", translated: "你好",
                        status: .translated, from: .english, to: .simplifiedChinese
                    )
                    let outcome = TranslationOutcome(
                        operation: op, routing: .ordered([.mtran]),
                        results: [EngineResult(id: .mtran, segments: [bilingual])], effective: .mtran, target: .simplifiedChinese
                    )
                    try? await store.writeTranslation(
                        outcome, to: id, inputRevision: 0, kind: .translation, operation: op,
                        analysisID: analysis.id, analysisRevision: 1, defaultOverlay: nil
                    )
                    continuation.finish()
                }
            }
        }

        func cancel(_ id: SessionID) async {}
        func selectEffectiveEngine(_ engine: EngineID, in id: SessionID) async throws(AppError) {}
        func smartActions(for id: SessionID) async -> [SmartAction] { [] }
        func restoreExcluded(_ segment: SegmentID, in id: SessionID) async throws(AppError) {}
        func smartMosaic(_ id: SessionID, settings: SettingsSnapshot) async throws(AppError) -> Int { 0 }
    }

    private func makeServices(
        settings: FakeSettings,
        pasteboard: FakePasteboard,
        cached: Bool = false,
        markdownExport: (any BackgroundMarkdownExportWorkflow)? = nil
    ) async -> (WorkspaceServices, SessionID) {
        let store = DocumentSessionStore(composer: FakeFrameComposer())
        let id = await store.create(importing: TestImages.solid(width: 300, height: 200), name: "test")
        let renderer = CoreGraphicsRenderer()
        let render = RenderService(sessions: store, planner: RenderPlanner(measurer: renderer), executor: renderer, performance: FakePerformanceRecorder())
        let l10n = Localizer(preference: "en")
        let router = FakeRouter()
        let errors = StandardErrorPresenter(localizer: l10n, feedback: FeedbackCenter(), permissions: FakePermissions(), router: router)
        let pipeline = StubPipeline(store: store, id: id, cached: cached)
        let services = WorkspaceServices(
            sessions: store, render: render, export: UnusedExport(), pipeline: pipeline, glossary: nil,
            colorPick: UnusedColorPick(), pasteboard: pasteboard, settings: settings, localizer: l10n,
            errors: errors, router: router, performance: FakePerformanceRecorder(),
            markdownExport: markdownExport
        )
        return (services, id)
    }

    @Test func recognizeRecordsDurationAndAutoCopiesWhenEnabled() async throws {
        let settings = FakeSettings()
        let pasteboard = FakePasteboard()
        let (services, id) = await makeServices(settings: settings, pasteboard: pasteboard)
        let model = ResultsModel(services: services, sessionID: id)
        var runningStates: [Bool] = []
        model.onRunningChanged = { runningStates.append($0) }

        model.recognize()
        for _ in 0..<100 where model.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(30))

        #expect(runningStates == [true, false])
        #expect(model.recognitionDuration != nil)
        #expect((model.recognitionDuration ?? .zero) >= .zero)
        let copied = await pasteboard.readString()
        #expect(copied == "Recognized line")
    }

    @Test func cacheHitStillRecordsNonNegativeDuration() async throws {
        let settings = FakeSettings()
        let pasteboard = FakePasteboard()
        let (services, id) = await makeServices(settings: settings, pasteboard: pasteboard, cached: true)
        let model = ResultsModel(services: services, sessionID: id)

        model.recognize()
        for _ in 0..<100 where model.isRunning { try await Task.sleep(for: .milliseconds(10)) }

        #expect(model.recognitionDuration != nil)
        #expect((model.recognitionDuration ?? .zero) >= .zero)
    }

    @Test func translateAutoCopiesTranslationAndRespectsToggleOff() async throws {
        let settings = FakeSettings()
        let pasteboard = FakePasteboard()
        let (services, id) = await makeServices(settings: settings, pasteboard: pasteboard)
        let model = ResultsModel(services: services, sessionID: id)

        model.translate()
        for _ in 0..<100 where model.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(30))
        let copied = await pasteboard.readString()
        #expect(copied == "你好")

        // Disable both auto-copy toggles
        let pasteboard2 = FakePasteboard()
        settings.recognition.autoCopyRecognition = false
        settings.recognition.autoCopyTranslation = false
        let (services2, id2) = await makeServices(settings: settings, pasteboard: pasteboard2)
        let model2 = ResultsModel(services: services2, sessionID: id2)

        model2.recognize()
        for _ in 0..<100 where model2.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(30))
        #expect(await pasteboard2.readString() == nil)

        model2.translate()
        for _ in 0..<100 where model2.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(30))
        #expect(await pasteboard2.readString() == nil)
    }

    @Test func durationFormatterHandlesMillisecondsAndSeconds() {
        let l10n = Localizer(preference: "en")
        #expect(ProvenanceFooter.formatDuration(.milliseconds(68), localizer: l10n) == "Recognized in 68 ms")
        #expect(ProvenanceFooter.formatDuration(.milliseconds(1240), localizer: l10n) == "Recognized in 1.24 s")
    }

    @Test func translationDrawerFitsWithinMinimumDrawerWidth() async throws {
        for locale in ["zh-Hans", "en"] {
            let settings = FakeSettings()
            let pasteboard = FakePasteboard()
            let (services, id) = await makeServices(settings: settings, pasteboard: pasteboard, markdownExport: StubMarkdownExport())
            let model = ResultsModel(services: services, sessionID: id)
            let session = try await services.sessions.snapshot(of: id)
            model.update(session)
            model.tab = .translation
            #expect(model.canExportMarkdown)
            let l10n = Localizer(preference: locale)
            let controller = NSHostingController(rootView: ResultsDrawerView(model: model, onClose: {}).localized(l10n))
            let fitted = controller.sizeThatFits(in: CGSize(width: 360, height: 280))
            #expect(fitted.width <= 360, "Locale \(locale) fitted width \(fitted.width) exceeds 360 pt")
        }
    }

    @Test func scanEffectRespectsMinimumDurationAndCancelsImmediately() async throws {
        let scan = ScanEffectView(frame: CGRect(x: 0, y: 0, width: 200, height: 120))
        scan.beginScanning(in: scan.bounds, reduceMotion: false)
        #expect(scan.isScanning)
        scan.finishScanning(found: [CGRect(x: 10, y: 10, width: 80, height: 20)], reduceMotion: false, minimumDuration: 0.15)
        // Still scanning immediately after an early finish call.
        #expect(scan.isScanning)
        for _ in 0..<40 where scan.isScanning { try await Task.sleep(for: .milliseconds(25)) }
        #expect(!scan.isScanning)

        scan.beginScanning(in: scan.bounds, reduceMotion: true)
        #expect(scan.isScanning)
        scan.cancelScanning()
        #expect(!scan.isScanning)
    }

    @Test func inPlaceCanvasSelectsAndCopiesRecognizedAndTranslatedText() async throws {
        let settings = FakeSettings()
        let pasteboard = FakePasteboard()
        let (services, id) = await makeServices(settings: settings, pasteboard: pasteboard)
        let model = ResultsModel(services: services, sessionID: id)
        model.translate()
        for _ in 0..<100 where model.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        let session = try await services.sessions.snapshot(of: id)

        let canvas = DocumentCanvasView(render: services.render, sessionID: id, editor: services.makeEditor(for: id))
        canvas.frame = CGRect(x: 0, y: 0, width: 300, height: 200)
        canvas.update(session)
        var copied: [String] = []
        canvas.onCopyText = { copied.append($0) }
        canvas.inPlaceTextMode = .recognition

        let selectAll = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: 0, context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0
        )!
        #expect(canvas.handleInPlaceKeyDown(selectAll))
        #expect(canvas.selectedSegmentIDs.count == 1)
        #expect(canvas.copySelectedInPlaceText())
        #expect(copied == ["Hello"])

        canvas.inPlaceTextMode = .translation
        #expect(canvas.copySelectedInPlaceText())
        #expect(copied == ["Hello", "你好"])

        let escape = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: 0, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53
        )!
        #expect(canvas.handleInPlaceKeyDown(escape))
        #expect(canvas.selectedSegmentIDs.isEmpty)
    }

    @Test func resultsModelSelectTabNotifiesAndTogglesOverlay() async throws {
        let settings = FakeSettings()
        let pasteboard = FakePasteboard()
        let (services, id) = await makeServices(settings: settings, pasteboard: pasteboard)
        let model = ResultsModel(services: services, sessionID: id)
        var tabs: [ResultsTab] = []
        model.onTabChanged = { tabs.append($0) }

        model.selectTab(.translation)
        for _ in 0..<100 where model.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        #expect(tabs.contains(.translation))

        model.selectTab(.recognition)
        #expect(tabs.last == .recognition)
    }

    @Test func resultsModelTracksOverflowCountAndCanvasResolvesPopoverContent() async throws {
        let settings = FakeSettings()
        let pasteboard = FakePasteboard()
        let (services, id) = await makeServices(settings: settings, pasteboard: pasteboard)
        let model = ResultsModel(services: services, sessionID: id)

        var session = try await services.sessions.snapshot(of: id)
        let seg1 = TextSegment(text: "Dense line 1", box: DocumentRect(x: 10, y: 10, width: 60, height: 14))
        let seg2 = TextSegment(text: "Dense line 2", box: DocumentRect(x: 10, y: 26, width: 60, height: 14))
        session.analysis = AnalysisResult(
            session: id, inputRevision: 0, inputFingerprint: ContentHash(sha256: Data()),
            region: DocumentRect(x: 0, y: 0, width: 300, height: 200), segments: [seg1, seg2],
            provenance: Provenance(engine: .visionText, configDigest: "", locality: .onDevice, duration: .zero, sent: .nothing)
        )
        let bi1 = BilingualSegment(id: seg1.id, source: seg1.text, translated: "非常长的第一行译文内容", status: .translated, from: .english, to: .simplifiedChinese)
        let bi2 = BilingualSegment(id: seg2.id, source: seg2.text, translated: "第二行译文", status: .translated, from: .english, to: .simplifiedChinese)
        session.translation = TranslationOutcome(
            operation: OperationID(), routing: .ordered([.mtran]),
            results: [EngineResult(id: .mtran, segments: [bi1, bi2])], effective: .mtran, target: .simplifiedChinese
        )
        session.presentation.showsTranslationOverlay = true
        model.update(session)

        let truncatedPlacement = TranslationPlacement(
            segment: seg1.id, text: "非常长的…", frame: CanvasRect(x: 10, y: 10, width: 60, height: 14),
            fontSize: 9, color: .black, backdrop: .fill(.white), fit: .truncated, coveredSegments: [seg1.id, seg2.id]
        )
        let plan = RenderPlan(
            session: id, editRevision: 0, canvas: PixelSize(width: 300, height: 200), scale: 1,
            background: .transparent, layers: [.translation(TranslationLayer(mode: .replaceOriginal, placements: [truncatedPlacement]))],
            contentFrame: CanvasRect(x: 0, y: 0, width: 300, height: 200)
        )
        model.updateRenderPlan(plan)
        #expect(model.overflowCount == 1)

        var hidden = session
        hidden.presentation.showsTranslationOverlay = false
        model.update(hidden)
        #expect(model.overflowCount == 0)

        let canvas = DocumentCanvasView(render: services.render, sessionID: id, editor: services.makeEditor(for: id))
        canvas.update(session)
        let resolved = try #require(canvas.inPlacePopoverContent(for: seg1.id))
        #expect(resolved.content.translated.contains("非常长的第一行译文内容"))
        #expect(resolved.content.source.contains("Dense line 1"))
    }

    @Test func resultsModelManagesMultiSourceTargetAndEngineOverrides() async throws {
        let settings = FakeSettings()
        var disabledBaidu = EngineConfig.defaults(for: .baidu)
        disabledBaidu.isEnabled = false
        settings.engines.builtins[.baidu] = disabledBaidu
        let pasteboard = FakePasteboard()
        let (services, id) = await makeServices(settings: settings, pasteboard: pasteboard)
        let pipeline = try #require(services.pipeline as? StubPipeline)
        let model = ResultsModel(services: services, sessionID: id)

        #expect(!model.enabledTranslationEngines.contains(.baidu))
        #expect(model.enabledTranslationEngines.contains(.deepl))

        model.toggleSourceLanguage(.english)
        for _ in 0..<100 where model.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        model.toggleSourceLanguage(LanguageCode("ja"))
        for _ in 0..<100 where model.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.effectiveSourceLanguages == [.english, LanguageCode("ja")])

        model.setTargetLanguage(LanguageCode("fr"))
        for _ in 0..<100 where model.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        model.chooseEngine(.deepl)
        for _ in 0..<100 where model.isRunning { try await Task.sleep(for: .milliseconds(10)) }

        // Force rerun preserves all user-selected overrides.
        model.translate(force: true)
        for _ in 0..<100 where model.isRunning { try await Task.sleep(for: .milliseconds(10)) }

        let last = try #require(pipeline.recordedOptions.last)
        #expect(last.sourceLanguages == [.english, LanguageCode("ja")])
        #expect(last.target == LanguageCode("fr"))
        #expect(last.engine == .deepl)
        #expect(last.cache == .forceRefresh)

        // Resetting source languages to auto clears multi-select.
        model.setSourceLanguages([])
        for _ in 0..<100 where model.isRunning { try await Task.sleep(for: .milliseconds(10)) }
        #expect(model.effectiveSourceLanguages.isEmpty)
        #expect(pipeline.recordedOptions.last?.sourceLanguages == [])
    }
}

private struct StubMarkdownExport: BackgroundMarkdownExportWorkflow {
    func enqueue(image: PixelImage, settings: SettingsSnapshot) async -> UUID { UUID() }
    func cancelCurrent() async {}
    func cancelAll() async {}
    func dismissCompletion() async {}
    func snapshot() async -> BackgroundExportQueueSnapshot { BackgroundExportQueueSnapshot() }
    func updates() async -> AsyncStream<BackgroundExportQueueSnapshot> { AsyncStream { $0.finish() } }
    func copyMarkdown(_ markdown: String) async throws(AppError) {}
    func saveMarkdown(_ item: CompletedMarkdownExport, settings: SettingsSnapshot) async throws(AppError) -> SaveReceipt { throw .cancelled }
}

private struct UnusedExport: ExportWorkflow {
    func copyImage(of id: SessionID, settings: SettingsSnapshot) async throws(AppError) {}
    func save(_ id: SessionID, as format: ExportFormat?, settings: SettingsSnapshot) async throws(AppError) -> SaveReceipt { throw .cancelled }
    func upload(_ id: SessionID, settings: SettingsSnapshot) async throws(AppError) -> UploadReceipt { throw .cancelled }
}
private struct UnusedColorPick: ColorPickWorkflow {
    func pickAndCopy(settings: SettingsSnapshot) async throws(AppError) -> RGBA? { nil }
    func pickForAnnotation(settings: SettingsSnapshot) async -> RGBA? { nil }
    func copy(_ color: RGBA, format: ColorCopyFormat) async throws(AppError) {}
}
