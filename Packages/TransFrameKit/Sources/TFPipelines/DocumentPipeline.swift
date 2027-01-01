import CoreGraphics
import Foundation
import os
import TFDomain

/// Recognize / translate actions on a session (INP-05/06, EDT-10…13, CAP-21, N-01…N-05, N-16, N-17, AI-01/02/04).
/// Orchestration lives here, never in views; history is written after success (ADR-0009 §4).
public struct DocumentPipelineService: DocumentPipelineWorkflow {
    private let sessions: DocumentSessionStore
    private let recognition: RecognitionService
    private let translation: TranslationService
    private let history: any HistoryWorkflow
    private let thumbnails: any Thumbnailing
    private let glossary: (any GlossaryStoring)?
    private let codes: (any CodeDetecting)?
    private let detector: (any SensitiveContentDetecting)?
    private let render: RenderService?
    private let enhancedDetector: (any EnhancedSensitiveContentDetecting)?
    private let preferredLanguages: @Sendable () -> [String]

    public init(
        sessions: DocumentSessionStore, recognition: RecognitionService, translation: TranslationService, history: any HistoryWorkflow,
        thumbnails: any Thumbnailing, glossary: (any GlossaryStoring)?, codes: (any CodeDetecting)?, detector: (any SensitiveContentDetecting)?,
        render: RenderService? = nil, enhancedDetector: (any EnhancedSensitiveContentDetecting)? = nil,
        preferredLanguages: @escaping @Sendable () -> [String] = { Locale.preferredLanguages }
    ) {
        self.sessions = sessions
        self.recognition = recognition
        self.translation = translation
        self.history = history
        self.thumbnails = thumbnails
        self.glossary = glossary
        self.codes = codes
        self.detector = detector
        self.render = render
        self.enhancedDetector = enhancedDetector
        self.preferredLanguages = preferredLanguages
    }

    public func preRunRecognition(_ id: SessionID, settings: SettingsSnapshot) async {
        guard recognition.isOnDevice(settings.recognition.ocrEngine, settings: settings),
              let (_, revision) = try? await sessions.analysisSnapshot(of: id)
        else { return }
        let request = AnalysisRequest(
            operation: OperationID(), session: id, inputRevision: revision, engine: settings.recognition.ocrEngine,
            languageHints: settings.languages.capture.source.map { [$0] } ?? [], detail: .lines, cache: .normal
        )
        _ = try? await recognition.recognize(request, settings: settings, provider: nil, overridePrivacy: false, sampleStyle: false)
    }

    public func prepareOverlayStyles(_ id: SessionID) async {
        guard let (session, _) = try? await sessions.analysisSnapshot(of: id),
              let analysis = session.analysis,
              Self.needsOverlayStyleSampling(analysis),
              let styled = await recognition.annotateOverlayStyles(analysis, in: id, settings: SettingsSnapshot())
        else { return }
        await sessions.updateAnalysisStyles(styled, in: id)
    }

    private static func needsOverlayStyleSampling(_ analysis: AnalysisResult) -> Bool {
        analysis.segments.contains { $0.style?.background == nil || $0.style?.foreground == nil }
    }

    // MARK: Recognize

    public func recognize(_ id: SessionID, options: DocumentPipelineOptions) -> AsyncThrowingStream<DocumentPipelineEvent, any Error> {
        stream(id, kind: .recognition) { operation, revision, emit in
            emit(.stage(.recognizing))
            let settings = options.settings
            let request = AnalysisRequest(
                operation: operation, session: id, inputRevision: revision, engine: settings.recognition.ocrEngine,
                languageHints: settings.languages.capture.source.map { [$0] } ?? [], detail: .lines, cache: options.cache
            )
            let outcome = try await recognition.recognize(
                request, settings: settings, provider: nil, overridePrivacy: options.overridePrivacyGuard, sampleStyle: false)
            try await sessions.writeAnalysis(outcome.result, kind: .recognition, operation: operation)
            if let privacy = outcome.privacy { emit(.privacy(privacy)) }
            emit(.recognized(outcome.result))
        }
    }

    // MARK: Translate

    public func translate(_ id: SessionID, options: DocumentPipelineOptions) -> AsyncThrowingStream<DocumentPipelineEvent, any Error> {
        stream(id, kind: .translation) { operation, revision, emit in
            let settings = options.settings
            let sourceLanguages = options.sourceLanguages ?? (settings.languages.capture.source.map { [$0] } ?? [])
            var (session, analysisRevision) = try await sessions.analysisSnapshot(of: id)
            var analysisInput: PixelImage?
            var privacy: PrivacyReport?
            let needsOverlayStyles = settings.presentation.defaultDisplay == .inPlace || session.presentation.showsTranslationOverlay
            let sourcesChanged = options.selectedSegments == nil && options.sourceLanguages != nil &&
                session.analysis?.languages != sourceLanguages
            if session.analysis == nil || (options.cache == .forceRefresh && options.selectedSegments == nil) || sourcesChanged {
                emit(.stage(.recognizing))
                let provider = settings.recognition.analysisProvider
                let structured = settings.ai.structuredRecognition && (provider == .visionDocument || provider.isLanguageModel)
                let request = AnalysisRequest(
                    operation: operation, session: id, inputRevision: revision, engine: provider.engineID,
                    languageHints: sourceLanguages, detail: structured ? .structured : .lines, cache: options.cache
                )
                let outcome = try await recognition.recognize(
                    request, settings: settings, provider: provider, overridePrivacy: options.overridePrivacyGuard, sampleStyle: needsOverlayStyles)
                try await sessions.writeAnalysis(outcome.result, kind: .translation, operation: operation)
                analysisInput = outcome.input
                privacy = outcome.privacy
                if let privacy { emit(.privacy(privacy)) }
                emit(.recognized(outcome.result))
                (session, analysisRevision) = try await sessions.analysisSnapshot(of: id)
            } else if needsOverlayStyles, let existing = session.analysis, Self.needsOverlayStyleSampling(existing),
                      let styled = await recognition.annotateOverlayStyles(existing, in: id, settings: settings) {
                await sessions.updateAnalysisStyles(styled, in: id)
                (session, analysisRevision) = try await sessions.analysisSnapshot(of: id)
            }
            guard let analysis = session.analysis else { throw AppError.cancelled }
            // JSON lines send only the string value; the key and punctuation are put back afterwards.
            var templates: [SegmentID: (prefix: String, suffix: String, source: String)] = [:]
            let units = analysis.segments.filter { segment in
                segment.translatability.isTranslatable && (options.selectedSegments?.contains(segment.id) ?? true)
            }.map { segment -> TranslationUnit in
                if let template = CodeLines.jsonValueTemplate(segment.effectiveText) {
                    templates[segment.id] = (template.prefix, template.suffix, segment.effectiveText)
                    return TranslationUnit(id: segment.id, text: template.value, kind: segment.kind)
                }
                return TranslationUnit(id: segment.id, text: segment.effectiveText, kind: segment.kind)
            }
            guard !units.isEmpty else { throw AppError.translation(.noTranslatableText) }
            emit(.stage(.translating))
            let target = options.target ?? settings.languages.capture.target.resolved(preferred: preferredLanguages())
            let routing = options.engine.map { EngineRouting.ordered([$0]) }
            let singleFrom = sourceLanguages.count == 1 ? sourceLanguages[0] : nil
            let job = try await makeJob(
                operation: operation, source: .analysis(id, analysis.id), units: units, from: singleFrom,
                sourceLanguages: sourceLanguages, to: target, settings: settings, scene: .screenshot,
                context: session.context, routing: routing, cache: options.cache
            )
            try Task.checkCancellation()
            var outcome: TranslationOutcome?
            for try await event in translation.translate(job, settings: settings, overridePrivacy: options.overridePrivacyGuard) {
                if case .segmentCompleted(let engine, let segment) = event, !templates.isEmpty {
                    let preview = TranslationOutcome(
                        operation: operation, routing: .ordered([engine]),
                        results: [EngineResult(id: engine, segments: [segment])], effective: engine, target: target
                    )
                    let restored = Self.reassemble(preview, templates: templates)
                    if let item = restored.effectiveResult?.segments.first { emit(.translation(.segmentCompleted(engine, item))) }
                } else {
                    emit(.translation(event))
                }
                if case .finished(let finished) = event { outcome = finished }
            }
            guard var outcome else { throw AppError.cancelled }
            if !templates.isEmpty { outcome = Self.reassemble(outcome, templates: templates) }
            if outcome.privacy == nil { outcome.privacy = privacy }
            try await sessions.writeTranslation(
                outcome, to: id, inputRevision: revision, kind: .translation, operation: operation,
                analysisID: analysis.id, analysisRevision: analysisRevision, selectedSegments: options.selectedSegments,
                defaultOverlay: settings.presentation.defaultDisplay == .inPlace && !session.presentation.showsTranslationOverlay
                    ? (settings.presentation.automaticOverlay ? OverlayModeAdvisor.mode(for: analysis) : settings.presentation.overlayMode) : nil
            )
            await recordHistory(session: session, analysis: analysis, outcome: outcome, input: analysisInput, settings: settings)
        }
    }

    /// Wraps value-only translations back into their JSON line (`"key": "<translation>",`), keeping the full source line.
    static func reassemble(_ outcome: TranslationOutcome, templates: [SegmentID: (prefix: String, suffix: String, source: String)]) -> TranslationOutcome {
        let results = outcome.results.map { result -> EngineResult in
            let segments = result.segments.map { segment -> BilingualSegment in
                guard let template = templates[segment.id] else { return segment }
                let translated = segment.translated.map { template.prefix + $0.replacingOccurrences(of: "\"", with: "\\\"") + template.suffix }
                return BilingualSegment(
                    id: segment.id, source: template.source, translated: translated, status: segment.status, from: segment.from, to: segment.to,
                    glossaryHits: segment.glossaryHits
                )
            }
            return EngineResult(
                id: result.id, segments: segments, error: result.error, skipped: result.skipped, duration: result.duration, fromCache: result.fromCache
            )
        }
        return TranslationOutcome(
            operation: outcome.operation, routing: outcome.routing, results: results, effective: outcome.effective, target: outcome.target,
            privacy: outcome.privacy
        )
    }

    func makeJob(
        operation: OperationID, source: TranslationSource, units: [TranslationUnit], from: LanguageCode?,
        sourceLanguages: [LanguageCode]? = nil, to: LanguageCode,
        settings: SettingsSnapshot, scene: TranslationScene, context: CaptureContext?, tone: ToneStyle? = nil, routing: EngineRouting? = nil,
        cache: CachePolicy = .normal
    ) async throws(AppError) -> TranslationJob {
        let resolvedSources = sourceLanguages ?? (from.map { [$0] } ?? [])
        let singleFrom = resolvedSources.count == 1 ? resolvedSources[0] : nil
        let routing = routing ?? settings.engines.routing
        let template = settings.prompts.template(for: routing.engines.first ?? .openAICompatible, scene: scene)
        let prompt = PromptSnapshot(template: template, digest: CacheKey.digest([template]))
        var glossarySnapshot: GlossarySnapshot?
        if let glossary {
            let entries = (try? await glossary.entries()) ?? []
            let matched = GlossaryMatcher.matches(entries, in: units.map(\.text), sourceLanguages: resolvedSources, to: to, app: context?.appBundleID)
            glossarySnapshot = GlossarySnapshot(version: await glossary.version(), matched: matched)
        }
        let translationContext = settings.privacy.sendContext ? context.map { TranslationContext(appName: $0.appName, windowTitle: $0.windowTitle) } : nil
        return TranslationJob(
            operation: operation, source: source, units: units, from: singleFrom, sourceLanguages: resolvedSources, to: to, routing: routing,
            prompt: prompt, glossary: glossarySnapshot, context: translationContext, tone: tone, cache: cache, scene: scene
        )
    }

    private func recordHistory(
        session: DocumentSession, analysis: AnalysisResult, outcome: TranslationOutcome, input: PixelImage?, settings: SettingsSnapshot
    ) async {
        guard let segments = outcome.effectiveResult?.segments else { return }
        let source = segments.map(\.source).joined(separator: "\n")
        let result = segments.map(\.displayText).joined(separator: "\n")
        let thumbnail = input.flatMap { thumbnails.thumbnail(of: $0, maxEdge: HistoryEntry.thumbnailMaxEdge, maxBytes: HistoryEntry.thumbnailMaxBytes) }
        let entry = HistoryEntry(
            kind: .screenshotTranslation, source: source, result: result, from: segments.first?.from ?? settings.languages.capture.source,
            to: outcome.target, engine: outcome.effective, thumbnail: thumbnail, tags: session.suggestedName.map { [$0] } ?? []
        )
        await history.record(entry, settings: settings)
    }

    // MARK: Other actions

    public func cancel(_ id: SessionID) async {
        await sessions.cancelOperations(on: id, kinds: [.recognition, .translation, .privacyScan])
    }

    public func selectEffectiveEngine(_ engine: EngineID, in id: SessionID) async throws(AppError) {
        try await sessions.setEffectiveEngine(engine, in: id)
    }

    public func restoreExcluded(_ segment: SegmentID, in id: SessionID) async throws(AppError) {
        try await sessions.restoreExcluded(segment, in: id)
    }

    /// Local derivation from the result, plus QR codes from the analysis input (AI-02).
    public func smartActions(for id: SessionID) async -> [SmartAction] {
        guard let session = try? await sessions.snapshot(of: id), let analysis = session.analysis else { return [] }
        var actions = SmartActionDeriver().actions(for: analysis)
        if let codes {
            for code in await codes.codes(in: session.baseImage) {
                if let url = URL(string: code.payload), url.scheme != nil {
                    actions.append(SmartAction(id: "qr-\(code.payload.hashValue)", kind: .openQRCode(url), target: .session))
                }
            }
        }
        return actions
    }

    /// Smart mosaic: local L1/L2 detection plus optional L3 VLM enhancement; findings become privacy mosaics in one transaction (INP-08).
    public func smartMosaic(_ id: SessionID, settings: SettingsSnapshot) async throws(AppError) -> Int {
        try await smartMosaicDetailed(id, settings: settings).count
    }

    public func smartMosaicDetailed(_ id: SessionID, settings: SettingsSnapshot) async throws(AppError) -> SmartMosaicOutcome {
        let categories = settings.privacy.smartMosaicCategories
        guard !categories.isEmpty else { return SmartMosaicOutcome(count: 0) }
        let session = try await sessions.snapshot(of: id)
        let visible = session.visibleRect.integralOutward.intersection(session.imageBounds) ?? session.imageBounds
        let safeInput: PixelImage
        let origin: CGPoint
        if let render {
            safeInput = try await render.image(of: session, purpose: .analysisInput(.safe))
            origin = CGPoint(x: visible.minX, y: visible.minY)
        } else {
            safeInput = session.baseImage
            origin = .zero
        }
        let localFindings: [SensitiveFinding] = if let detector {
            try await detector.detect(in: safeInput, options: SensitiveDetectionOptions(categories: categories))
        } else {
            []
        }
        var enhancedFindings: [SensitiveFinding] = []
        var usedModel: String?
        var fallbackError: AppError?
        if settings.privacy.cloudEnhancedDetection {
            if let enhancedDetector,
               let resolved = PrivacyModelResolver.resolve(settings: settings),
               resolved.isEndpointValid, !resolved.model.isEmpty {
                let vlmInput: PixelImage
                if PrivacyGuard.applies(to: resolved.locality, settings: settings.privacy, overridden: false) {
                    let sensitiveBoxes = localFindings
                        .filter { settings.privacy.redactedCategories.contains($0.category) && $0.confidence >= settings.privacy.confidenceThreshold }
                        .map(\.box)
                    vlmInput = try PrivacyGuard.redact(safeInput, boxes: sensitiveBoxes)
                } else {
                    vlmInput = safeInput
                }
                do {
                    enhancedFindings = try await enhancedDetector.detect(in: vlmInput, categories: categories, settings: settings)
                    usedModel = resolved.model
                } catch {
                    let appError = AppError.from(error)
                    if appError == .cancelled { throw .cancelled }
                    fallbackError = appError
                }
            } else {
                let engineID = PrivacyModelResolver.targetProvider(for: settings)?.engineID ?? .openAICompatible
                fallbackError = .engine(.notConfigured(engineID))
            }
        }
        let merged = SensitiveFindingMerger.merge(local: localFindings, enhanced: enhancedFindings, allowed: categories, minimumConfidence: 0.5)
        let block = max(12 * session.baseImage.scale, 8)
        let mosaics = merged.compactMap { finding -> Annotation? in
            let shifted = finding.box.raw.offsetBy(dx: origin.x, dy: origin.y)
            guard let rect = DocumentRect(shifted).intersection(visible), rect.width >= 1, rect.height >= 1 else { return nil }
            return .mosaic(MosaicAnnotation(rect: rect, blockSize: block, isPrivacy: true))
        }
        guard let transaction = EditTransaction.insertAll(mosaics, into: session, label: "undo.smartMosaic") else {
            return SmartMosaicOutcome(count: 0, usedModel: usedModel, enhancedFallbackError: fallbackError)
        }
        try await sessions.apply(transaction, to: id)
        return SmartMosaicOutcome(count: mosaics.count, usedModel: usedModel, enhancedFallbackError: fallbackError)
    }

    // MARK: Plumbing

    private func stream(
        _ id: SessionID, kind: SessionTaskKind,
        body: @escaping @Sendable (OperationID, Int, @escaping @Sendable (DocumentPipelineEvent) -> Void) async throws -> Void
    ) -> AsyncThrowingStream<DocumentPipelineEvent, any Error> {
        AsyncThrowingStream { continuation in
            let sessions = sessions
            let (handles, handle) = AsyncStream<Task<Void, Never>>.makeStream(bufferingPolicy: .bufferingNewest(1))
            let work = Task {
                do {
                    try Task.checkCancellation()
                    let (operation, revision) = try await sessions.beginOperation(kind, on: id)
                    var iterator = handles.makeAsyncIterator()
                    if let task = await iterator.next() { await sessions.attach(task, kind: kind, operation: operation, on: id) }
                    await withTaskCancellationHandler {
                        do {
                            try Task.checkCancellation()
                            continuation.yield(.stage(.preparing))
                            try await body(operation, revision) { continuation.yield($0) }
                            try Task.checkCancellation()
                            continuation.yield(.finished)
                            continuation.finish()
                        } catch {
                            continuation.finish(throwing: AppError.from(error))
                        }
                        await sessions.finishOperation(kind, operation: operation, on: id)
                    } onCancel: {
                        Task { await sessions.finishOperation(kind, operation: operation, on: id) }
                    }
                } catch {
                    continuation.finish(throwing: AppError.from(error))
                }
            }
            handle.yield(work)
            handle.finish()
            continuation.onTermination = { _ in work.cancel() }

        }
    }
}

/// Merges local and VLM privacy findings, preferring higher-precision local hits over overlapping candidates.
public enum SensitiveFindingMerger {
    public static func merge(
        local: [SensitiveFinding], enhanced: [SensitiveFinding], allowed: Set<SensitiveCategory>, minimumConfidence: Double = 0.5
    ) -> [SensitiveFinding] {
        func filtered(_ items: [SensitiveFinding]) -> [SensitiveFinding] {
            items
                .filter { allowed.contains($0.category) && $0.confidence >= minimumConfidence && $0.box.width > 0 && $0.box.height > 0 }
                .sorted { $0.confidence > $1.confidence }
        }
        var kept: [SensitiveFinding] = []
        for candidate in filtered(local) + filtered(enhanced) where !kept.contains(where: { overlaps($0.box.raw, candidate.box.raw) }) {
            kept.append(candidate)
        }
        return kept
    }

    private static func overlaps(_ a: CGRect, _ b: CGRect) -> Bool {
        let intersection = a.intersection(b)
        guard !intersection.isNull, !intersection.isEmpty else { return false }
        let interArea = intersection.width * intersection.height
        let areaA = a.width * a.height
        let areaB = b.width * b.height
        let unionArea = areaA + areaB - interArea
        if unionArea > 0, interArea / unionArea >= 0.45 { return true }
        let minArea = min(areaA, areaB)
        return minArea > 0 && interArea / minArea >= 0.8
    }
}

/// Pure smart-action derivation (AI-02): tables, formulas, code, links, emails, dates.
public struct SmartActionDeriver: SmartActionDeriving {
    public init() {}

    public func actions(for result: AnalysisResult) -> [SmartAction] {
        var actions: [SmartAction] = []
        for block in result.blocks {
            if case .table = block.kind {
                let cells = result.segments.filter { $0.parent == block.id }.compactMap { s in s.kind.tableCell.flatMap { $0.hasValidBounds ? (s, $0) : nil } }
                guard !cells.isEmpty else { continue }
                let rows = (cells.map { $0.1.row }.max() ?? 0) + 1, cols = (cells.map { $0.1.column }.max() ?? 0) + 1
                var grid = Array(repeating: Array(repeating: "", count: cols), count: rows)
                for (segment, ref) in cells { grid[ref.row][ref.column] = segment.effectiveText.replacingOccurrences(of: "\n", with: " ") }
                let markdown = ([ "| " + grid[0].joined(separator: " | ") + " |", "|" + String(repeating: " --- |", count: cols)]
                    + grid.dropFirst().map { "| " + $0.joined(separator: " | ") + " |" }).joined(separator: "\n")
                let csv = grid.map { $0.map(HistoryExporter.csvField).joined(separator: ",") }.joined(separator: "\n")
                actions.append(SmartAction(id: "table-md-\(block.id)", kind: .copyTableAsMarkdown, target: .block(block.id), payload: markdown))
                actions.append(SmartAction(id: "table-csv-\(block.id)", kind: .copyTableAsCSV, target: .block(block.id), payload: csv))
            }
        }
        for segment in result.segments {
            switch segment.kind {
            case .formula(let latex):
                actions.append(
                    SmartAction(id: "latex-\(segment.id)", kind: .copyFormulaAsLaTeX, target: .segments([segment.id]), payload: latex ?? segment.text)
                )
            case .code:
                actions.append(
                    SmartAction(
                        id: "code-\(segment.id)", kind: .copyCode, target: .segments([segment.id]), payload: Self.stripLineNumbers(segment.text)))
            default: break
            }
        }
        let text = result.plainText
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue | NSTextCheckingResult.CheckingType.date.rawValue) {
            var seen = Set<String>()
            for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if let url = match.url {
                    if url.scheme == "mailto" {
                        let address = url.absoluteString.replacingOccurrences(of: "mailto:", with: "")
                        if seen.insert("m:" + address).inserted {
                            actions.append(SmartAction(id: "mail-\(address)", kind: .composeEmail(address), target: .session))
                        }
                    } else if seen.insert("u:" + url.absoluteString).inserted {
                        actions.append(SmartAction(id: "link-\(url.absoluteString)", kind: .openLink(url), target: .session))
                    }
                } else if let date = match.date, seen.insert("d:\(date.timeIntervalSince1970)").inserted {
                    let duration = match.duration > 0 ? match.duration : 3600
                    let title = Range(match.range, in: text).map { String(text[$0]) } ?? ""
                    actions.append(
                        SmartAction(
                            id: "event-\(date.timeIntervalSince1970)", kind: .addEvent(DateInterval(start: date, duration: duration)),
                            target: .session, payload: title))
                }
            }
        }
        return actions
    }

    static func stripLineNumbers(_ code: String) -> String {
        let lines = code.split(separator: "\n", omittingEmptySubsequences: false)
        let numbered = lines.filter { $0.range(of: #"^\s*\d+[\s:|.]"#, options: .regularExpression) != nil }.count
        guard numbered * 2 > lines.count else { return code }
        return lines.map { $0.replacingOccurrences(of: #"^\s*\d+[\s:|.]\s?"#, with: "", options: .regularExpression) }.joined(separator: "\n")
    }
}
