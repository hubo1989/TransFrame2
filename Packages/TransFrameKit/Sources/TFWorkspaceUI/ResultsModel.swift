import AppKit
import Observation
import SwiftUI
import TFDesignSystem
import TFDomain
import TFLocalization

/// Dependencies shared by the capture overlay, editor and pins.
@MainActor
public struct WorkspaceServices {
    public let sessions: any SessionManaging
    public let render: any RenderWorkflow
    public let export: any ExportWorkflow
    public let pipeline: (any DocumentPipelineWorkflow)?
    public let glossary: (any GlossaryWorkflow)?
    public let colorPick: any ColorPickWorkflow
    public let pasteboard: any PasteboardAccessing
    public let settings: any SettingsProviding
    public let localizer: Localizer
    public let errors: any ErrorPresenting
    public let router: any AppRouting
    public let performance: any PerformanceRecording
    public let markdownExport: (any BackgroundMarkdownExportWorkflow)?
    public let isLocalMarkdownModelAvailable: (@Sendable (String?) -> Bool)?

    public init(
        sessions: any SessionManaging, render: any RenderWorkflow, export: any ExportWorkflow, pipeline: (any DocumentPipelineWorkflow)?,
        glossary: (any GlossaryWorkflow)?, colorPick: any ColorPickWorkflow, pasteboard: any PasteboardAccessing, settings: any SettingsProviding,
        localizer: Localizer, errors: any ErrorPresenting, router: any AppRouting, performance: any PerformanceRecording,
        markdownExport: (any BackgroundMarkdownExportWorkflow)? = nil,
        isLocalMarkdownModelAvailable: (@Sendable (String?) -> Bool)? = nil
    ) {
        self.sessions = sessions
        self.render = render
        self.export = export
        self.pipeline = pipeline
        self.glossary = glossary
        self.colorPick = colorPick
        self.pasteboard = pasteboard
        self.settings = settings
        self.localizer = localizer
        self.errors = errors
        self.router = router
        self.performance = performance
        self.markdownExport = markdownExport
        self.isLocalMarkdownModelAvailable = isLocalMarkdownModelAvailable
    }

    /// The scan stays up at least this long, so a fast detection still reads as a scan instead of a flash.
    static let minimumScan: Duration = .milliseconds(800)

    /// Smart mosaic with feedback (INP-08): the canvas scans while detection runs, the areas it found light up, and a
    /// toast says how many were pixelated or that nothing private was found. Returns the number of areas.
    @discardableResult
    public func smartMosaic(_ id: SessionID, on canvas: DocumentCanvasView?, near anchor: CGPoint? = nil) async throws(AppError) -> Int {
        guard let pipeline else { return 0 }
        // The sweep starts on the click; the baseline snapshot is read afterwards.
        let started = ContinuousClock.now
        canvas?.beginScanning()
        if let canvas {
            NSAccessibility.post(
                element: canvas, notification: .announcementRequested, userInfo: [.announcement: localizer[.feedbackSmartMosaicScanning]])
        }
        let before = Set(((try? await sessions.snapshot(of: id))?.annotations ?? []).map(\.id))
        let outcome: SmartMosaicOutcome
        do {
            outcome = try await pipeline.smartMosaicDetailed(id, settings: settings.snapshot)
        } catch {
            canvas?.finishScanning(found: [])
            throw error
        }
        let count = outcome.count
        let remaining = Self.minimumScan - (ContinuousClock.now - started)
        if remaining > .zero { try? await Task.sleep(for: remaining) }
        let found = ((try? await sessions.snapshot(of: id))?.annotations ?? []).filter { !before.contains($0.id) }.map(\.bounds)
        canvas?.finishScanning(found: found)
        let toast: ToastModel
        if outcome.enhancedFallbackError != nil {
            toast = count > 0
                ? ToastModel(.info, message: localizer.string(.feedbackSmartMosaicFallback, count))
                : ToastModel(.info, message: localizer[.feedbackSmartMosaicFallbackNone])
        } else {
            toast = count > 0
                ? ToastModel(.success, message: localizer.string(.feedbackSmartMosaic, count))
                : ToastModel(.info, message: localizer[.feedbackSmartMosaicNone])
        }
        errors.toast(toast, near: anchor)
        return count
    }

    /// Annotation editor wired to defaults memory (ANN-15) and the annotation color picker (COL-11).
    public func makeEditor(for id: SessionID) -> AnnotationEditor {
        let editor = AnnotationEditor(sessions: sessions, sessionID: id, defaults: settings.annotationDefaults) { [localizer] key in
            localizer.string(rawKey: key)
        }
        let settings = settings, colorPick = colorPick
        editor.onStyleChange = { style in settings.annotationDefaults = style.asDefaults }
        editor.onPickColor = { await colorPick.pickForAnnotation(settings: settings.snapshot) }
        return editor
    }
}

public enum ResultsTab: String, CaseIterable, Sendable { case recognition, translation }

/// State of the results drawer (INP-05/06/11, EDT-10…13, N-03, N-15, AI-02).
@MainActor
@Observable
public final class ResultsModel {
    public var tab: ResultsTab = .recognition {
        didSet {
            if oldValue != tab { onTabChanged?(tab) }
        }
    }
    public private(set) var stage: DocumentPipelineStage? {
        didSet {
            let wasRunning = oldValue != nil
            let nowRunning = stage != nil
            if wasRunning != nowRunning { onRunningChanged?(nowRunning) }
        }
    }
    public private(set) var error: AppError?
    public private(set) var actions: [SmartAction] = []
    public private(set) var session: DocumentSession?
    public private(set) var recognitionDuration: Duration?
    public private(set) var overflowCount: Int = 0
    public var correcting: SegmentID?
    /// Per-session overrides chosen inside translation UI; nil follows settings.
    public private(set) var selectedSourceLanguages: [LanguageCode]?
    public private(set) var selectedTargetLanguage: LanguageCode?
    public private(set) var selectedEngine: EngineID?

    @ObservationIgnored public let services: WorkspaceServices
    @ObservationIgnored public let sessionID: SessionID
    @ObservationIgnored public var onRunningChanged: ((Bool) -> Void)?
    @ObservationIgnored public var onTabChanged: ((ResultsTab) -> Void)?
    @ObservationIgnored public var onTranslationPreview: (([BilingualSegment]) -> Void)?
    @ObservationIgnored private var previewSegments: [SegmentID: BilingualSegment] = [:]
    @ObservationIgnored private var lastTranslationSelection: Set<SegmentID>?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    public init(services: WorkspaceServices, sessionID: SessionID) {
        self.services = services
        self.sessionID = sessionID
    }

    public var isRunning: Bool { stage != nil }
    public var l10n: Localizer { services.localizer }
    public var analyzedSegmentBoxes: [DocumentRect] { session?.analysis?.segments.map(\.box) ?? [] }

    public var effectiveSourceLanguages: [LanguageCode] {
        selectedSourceLanguages ?? (services.settings.languages.capture.source.map { [$0] } ?? [])
    }

    public var effectiveTargetLanguage: LanguageCode {
        selectedTargetLanguage ?? session?.translation?.target
            ?? services.settings.languages.capture.target.resolved(preferred: Locale.preferredLanguages)
    }

    public var enabledTranslationEngines: [EngineID] {
        services.settings.engines.enabledTranslationEngines
    }

    public func setSourceLanguages(_ languages: [LanguageCode]) {
        guard effectiveSourceLanguages != languages || selectedSourceLanguages != languages else { return }
        selectedSourceLanguages = languages
        translate()
    }

    public func toggleSourceLanguage(_ language: LanguageCode) {
        var next = effectiveSourceLanguages
        if let index = next.firstIndex(of: language) {
            next.remove(at: index)
        } else {
            next.append(language)
        }
        selectedSourceLanguages = next
        translate()
    }

    public func setTargetLanguage(_ language: LanguageCode) {
        selectedTargetLanguage = language
        translate()
    }

    public func chooseEngine(_ engine: EngineID?) {
        selectedEngine = engine
        let sourcesMatch = selectedSourceLanguages == nil || session?.analysis?.languages == effectiveSourceLanguages
        if let engine,
           let outcome = session?.translation,
           outcome.results.contains(where: { $0.id == engine && $0.succeeded }),
           outcome.target == effectiveTargetLanguage,
           sourcesMatch {
            selectEngine(engine)
            return
        }
        translate()
    }

    public func dismissError() { error = nil }

    /// Switches between in-place recognition and translation modes cleanly.
    public func selectTab(_ newTab: ResultsTab) {
        tab = newTab
        switch newTab {
        case .recognition:
            if showsOverlay { setShowsOverlay(false) }
            if session?.analysis == nil && !isRunning { recognize() }
        case .translation:
            if session?.translation == nil && !isRunning {
                translate()
            } else if !showsOverlay, services.settings.presentation.defaultDisplay == .inPlace {
                setShowsOverlay(true)
            }
        }
    }

    public func update(_ session: DocumentSession) {
        let analysisChanged = self.session?.analysis?.id != session.analysis?.id
        self.session = session
        if !session.presentation.showsTranslationOverlay || session.translation == nil {
            overflowCount = 0
        }
        if analysisChanged {
            lastTranslationSelection = nil
            refreshActions()
        }
    }

    public func updateRenderPlan(_ plan: RenderPlan) {
        overflowCount = plan.translationLayer?.overflowed.count ?? 0
    }

    // MARK: Running

    private enum RunKind { case recognition, translation }

    public func recognize(force: Bool = false) {
        tab = .recognition
        run(.recognition, { pipeline, options in pipeline.recognize(self.sessionID, options: options) }, force: force)
    }

    public func translate(
        force: Bool = false, sourceLanguages: [LanguageCode]? = nil, target: LanguageCode? = nil,
        engine: EngineID? = nil, overridePrivacy: Bool = false, selectedSegments: Set<SegmentID>? = nil
    ) {
        tab = .translation
        lastTranslationSelection = selectedSegments
        if let sourceLanguages { selectedSourceLanguages = sourceLanguages }
        if let target { selectedTargetLanguage = target }
        if let engine { selectedEngine = engine }
        run(
            .translation,
            { pipeline, options in pipeline.translate(self.sessionID, options: options) },
            force: force,
            sourceLanguages: selectedSourceLanguages,
            target: selectedTargetLanguage,
            engine: selectedEngine,
            overridePrivacy: overridePrivacy, selectedSegments: selectedSegments
        )
    }

    public func retryTranslation() {
        translate(force: true, selectedSegments: lastTranslationSelection)
    }

    private func run(
        _ kind: RunKind,
        _ start: @escaping (any DocumentPipelineWorkflow, DocumentPipelineOptions) -> AsyncThrowingStream<DocumentPipelineEvent, any Error>,
        force: Bool, sourceLanguages: [LanguageCode]? = nil, target: LanguageCode? = nil,
        engine: EngineID? = nil, overridePrivacy: Bool = false, selectedSegments: Set<SegmentID>? = nil
    ) {
        guard let pipeline = services.pipeline else { return }
        task?.cancel()
        previewSegments = [:]
        onTranslationPreview?([])
        error = nil
        if kind == .recognition { recognitionDuration = nil }
        let started = ContinuousClock.now
        stage = .preparing
        let options = DocumentPipelineOptions(
            settings: services.settings.snapshot,
            sourceLanguages: sourceLanguages,
            target: target,
            engine: engine,
            cache: force ? .forceRefresh : .normal,
            overridePrivacyGuard: overridePrivacy, selectedSegments: selectedSegments
        )
        let stream = start(pipeline, options)
        generation += 1
        let current = generation
        task = Task { [weak self] in
            do {
                for try await event in stream {
                    guard let self, self.generation == current else { return }
                    switch event {
                    case .stage(let stage): self.stage = stage
                    case .translation(.engineStarted):
                        self.previewSegments = [:]
                        self.onTranslationPreview?([])
                    case .translation(.segmentCompleted(_, let segment)):
                        self.previewSegments[segment.id] = segment
                        self.onTranslationPreview?(Array(self.previewSegments.values))
                    case .recognized:
                        if kind == .translation { self.recognitionDuration = ContinuousClock.now - started }
                    case .privacy(let report) where report.applied:
                        self.services.errors.toast(ToastModel(.info, message: self.l10n.string(.privacyGuardApplied, report.redactedCount)), near: nil)
                    default: break
                    }
                }
                guard let self, self.generation == current else { return }
                if let latest = try? await self.services.sessions.snapshot(of: self.sessionID) {
                    self.update(latest)
                }
                if kind == .recognition {
                    self.recognitionDuration = ContinuousClock.now - started
                }
                self.stage = nil
                self.previewSegments = [:]
                self.onTranslationPreview?([])
                if selectedSegments == nil { self.autoCopyIfEnabled(for: kind) }
            } catch {
                guard let self, self.generation == current else { return }
                self.stage = nil
                self.previewSegments = [:]
                self.onTranslationPreview?([])
                let appError = AppError.from(error)
                if appError != .cancelled { self.error = appError }
            }
        }
    }

    private func autoCopyIfEnabled(for kind: RunKind) {
        let recognition = services.settings.recognition
        switch kind {
        case .recognition where recognition.autoCopyRecognition:
            copy(.source)
        case .translation where recognition.autoCopyTranslation:
            copy(.translation)
        default:
            break
        }
    }

    public func cancel() {
        generation += 1
        task?.cancel()
        previewSegments = [:]
        onTranslationPreview?([])
        stage = nil
        let pipeline = services.pipeline, id = sessionID
        Task { await pipeline?.cancel(id) }
    }

    public func selectEngine(_ engine: EngineID) {
        let pipeline = services.pipeline, id = sessionID
        Task { try? await pipeline?.selectEffectiveEngine(engine, in: id) }
    }

    public func restoreExcluded(_ segment: SegmentID) {
        let pipeline = services.pipeline, id = sessionID
        Task { try? await pipeline?.restoreExcluded(segment, in: id) }
    }

    public var canExportMarkdown: Bool { services.markdownExport != nil && session != nil }

    public func exportMarkdown() {
        guard canExportMarkdown else { return }
        let id = sessionID, services = services
        Task {
            do {
                let image = try await services.render.image(for: id, purpose: .analysisInput(.safe))
                await MarkdownExportTrigger.enqueue(image: image, services: services)
            } catch {
                services.errors.present(AppError.from(error), near: nil)
            }
        }
    }

    private func refreshActions() {
        guard let pipeline = services.pipeline else { actions = []; return }
        let id = sessionID
        Task { [weak self] in
            let derived = await pipeline.smartActions(for: id)
            self?.actions = derived
        }
    }

    // MARK: Display mode (N-03)

    public var showsOverlay: Bool { session?.presentation.showsTranslationOverlay ?? false }

    public func setShowsOverlay(_ on: Bool) {
        guard var presentation = session?.presentation else { return }
        presentation.showsTranslationOverlay = on
        guard let session, let transaction = EditTransaction.setPresentation(presentation, in: session, label: "undo.presentation") else { return }
        let sessions = services.sessions, pipeline = services.pipeline, id = sessionID
        Task {
            if on { await pipeline?.prepareOverlayStyles(id) }
            try? await sessions.apply(transaction, to: id)
        }
    }

    public func setOverlayMode(_ mode: OverlayMode) {
        guard var presentation = session?.presentation else { return }
        presentation.overlayMode = mode
        apply(presentation)
    }

    private func apply(_ presentation: PresentationOptions) {
        guard let session, let transaction = EditTransaction.setPresentation(presentation, in: session, label: "undo.presentation") else { return }
        let sessions = services.sessions, id = sessionID
        Task { try? await sessions.apply(transaction, to: id) }
    }

    // MARK: Copy (EDT-12)

    public enum CopyScope { case all, source, translation }

    public func copy(_ scope: CopyScope) {
        let lines = VisualLines.group(session)
        let text: String = switch scope {
        case .source: lines.map(\.source).joined(separator: "\n")
        case .translation: lines.compactMap { $0.status == .sameLanguageSkipped ? $0.source : $0.translation }.joined(separator: "\n")
        case .all: lines.map { [$0.source, $0.translation].compactMap { $0 }.joined(separator: "\n") }.joined(separator: "\n\n")
        }
        copyText(text)
    }

    public func copyText(_ text: String) {
        guard !text.isEmpty else { return }
        let pasteboard = services.pasteboard, errors = services.errors, message = l10n[.feedbackCopied]
        Task {
            do {
                try await pasteboard.write(.string(text))
                errors.toast(ToastModel(message: message), near: nil)
            } catch {
                errors.present(.export(.clipboardWriteFailed), near: nil)
            }
        }
    }

    // MARK: Smart actions (AI-02)

    public func perform(_ action: SmartAction) {
        switch action.kind {
        case .copyTableAsMarkdown, .copyTableAsCSV, .copyFormulaAsLaTeX, .copyCode:
            copyText(action.payload ?? "")
        case .openLink(let url), .openQRCode(let url):
            NSWorkspace.shared.open(url)
        case .composeEmail(let address):
            if let url = URL(string: "mailto:\(address)") { NSWorkspace.shared.open(url) }
        case .addEvent(let interval):
            CalendarFile.open(interval: interval, title: action.payload ?? "")
        }
    }

    // MARK: Correct and remember (AI-04)

    public func correct(_ segment: SegmentID, translation: String, remember: Bool) {
        guard let glossary = services.glossary, let operation = session?.translation?.operation else { return }
        let id = sessionID, errors = services.errors
        Task {
            do {
                try await glossary.correct(segment, in: id, expectedOperation: operation, translation: translation, remember: remember)
            } catch {
                errors.present(error, near: nil)
            }
        }
        correcting = nil
    }
}

/// Bilingual rows grouped by visual line with CJK-aware joining (RES-01).
public enum VisualLines {
    public struct Row: Identifiable, Equatable {
        public let id: SegmentID
        public let source: String
        public let translation: String?
        public let status: SegmentStatus?
    }

    public static func group(_ session: DocumentSession?) -> [Row] {
        guard let analysis = session?.analysis else { return [] }
        let translations = Dictionary((session?.effectiveTranslation ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return analysis.segments.map { segment in
            let bilingual = translations[segment.id]
            return Row(id: segment.id, source: segment.effectiveText, translation: bilingual?.translated, status: bilingual?.status)
        }
    }

    /// Joins line fragments: no space between CJK characters or before closing punctuation; a space otherwise.
    public static func join(_ parts: [String]) -> String {
        var result = ""
        for part in parts.map({ $0.trimmingCharacters(in: .whitespaces) }) where !part.isEmpty {
            guard let last = result.last, let first = part.first else { result += part; continue }
            if result.hasSuffix("-"), first.isLetter, last == "-" {
                result.removeLast()
                result += part
            } else if isCJK(last) || isCJK(first) || ",.;:!?)]}%".contains(first) {
                result += part
            } else {
                result += " " + part
            }
        }
        return result
    }

    static func isCJK(_ c: Character) -> Bool {
        c.unicodeScalars.contains { (0x3000...0x9FFF).contains($0.value) || (0xAC00...0xD7AF).contains($0.value) || (0xFF00...0xFFEF).contains($0.value) }
    }
}

/// Writes a one-event .ics file and opens it with Calendar (no EventKit entitlement needed).
enum CalendarFile {
    static func open(interval: DateInterval, title: String) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let body = """
        BEGIN:VCALENDAR
        VERSION:2.0
        PRODID:-//TransFrame 2//EN
        BEGIN:VEVENT
        UID:\(UUID().uuidString)
        DTSTAMP:\(formatter.string(from: Date()))
        DTSTART:\(formatter.string(from: interval.start))
        DTEND:\(formatter.string(from: interval.end))
        SUMMARY:\(title.replacingOccurrences(of: "\n", with: " "))
        END:VEVENT
        END:VCALENDAR
        """
        let url = FileManager.default.temporaryDirectory.appending(path: "TransFrame-\(UUID().uuidString.prefix(8)).ics")
        guard (try? body.replacingOccurrences(of: "\n", with: "\r\n").write(to: url, atomically: true, encoding: .utf8)) != nil else { return }
        NSWorkspace.shared.open(url)
    }
}
