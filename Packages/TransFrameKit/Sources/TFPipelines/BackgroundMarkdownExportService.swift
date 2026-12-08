import CoreGraphics
import Foundation
import os
import TFDomain

/// Serial low-priority background queue for high-accuracy Markdown export (HUBO-25).
public actor BackgroundMarkdownExportService: BackgroundMarkdownExportWorkflow {
    private struct QueuedJob: Sendable {
        let id: UUID
        let image: PixelImage
        let settings: SettingsSnapshot
        let createdAt: Date
    }

    private static let logger = Logger(subsystem: "com.transframe.v2", category: "markdown-export")

    private let engines: any MarkdownExportEngineProviding
    private let guardian: PrivacyGuard
    private let pasteboard: any PasteboardAccessing
    private let files: any FileExporting
    private let sound: any SoundPlaying
    private let history: (any HistoryWorkflow)?
    private let defaultDirectory: @Sendable () -> URL
    private let now: @Sendable () -> Date

    private var queue: [QueuedJob] = []
    private var activeJob: QueuedJob?
    private var activeTask: Task<Void, Never>?
    private var activePhase: BackgroundExportPhase = .processing(progress: 0)
    private var lastCompleted: CompletedMarkdownExport?
    private var lastError: AppError?
    private var subscribers: [UUID: AsyncStream<BackgroundExportQueueSnapshot>.Continuation] = [:]

    public init(
        engines: any MarkdownExportEngineProviding,
        guardian: PrivacyGuard,
        pasteboard: any PasteboardAccessing,
        files: any FileExporting,
        sound: any SoundPlaying,
        history: (any HistoryWorkflow)?,
        defaultDirectory: @escaping @Sendable () -> URL,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.engines = engines
        self.guardian = guardian
        self.pasteboard = pasteboard
        self.files = files
        self.sound = sound
        self.history = history
        self.defaultDirectory = defaultDirectory
        self.now = now
    }

    public func enqueue(image: PixelImage, settings: SettingsSnapshot) async -> UUID {
        let id = UUID()
        let job = QueuedJob(id: id, image: image, settings: settings, createdAt: now())
        lastError = nil
        queue.append(job)
        publishSnapshot()
        startNextIfNeeded()
        return id
    }

    public func cancelCurrent() async {
        if let activeTask {
            activeTask.cancel()
        } else if !queue.isEmpty {
            queue.removeFirst()
            publishSnapshot()
        }
    }

    public func cancelAll() async {
        queue.removeAll()
        activeTask?.cancel()
        publishSnapshot()
    }

    public func dismissCompletion() async {
        lastCompleted = nil
        lastError = nil
        publishSnapshot()
    }

    public func snapshot() async -> BackgroundExportQueueSnapshot {
        currentSnapshot()
    }

    public func updates() async -> AsyncStream<BackgroundExportQueueSnapshot> {
        let id = UUID()
        let initial = currentSnapshot()
        return AsyncStream { continuation in
            subscribers[id] = continuation
            continuation.yield(initial)
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeSubscriber(id) }
            }
        }
    }

    public func copyMarkdown(_ markdown: String) async throws(AppError) {
        try await pasteboard.write(.string(markdown))
    }

    public func saveMarkdown(_ item: CompletedMarkdownExport, settings: SettingsSnapshot) async throws(AppError) -> SaveReceipt {
        let data = Data(item.markdown.utf8)
        let directory = settings.general.saveLocationPath.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? defaultDirectory()
        let url = try await files.write(data, baseName: item.suggestedBaseName, fileExtension: "md", to: directory)
        if settings.general.playsSound { await sound.play(.capture) }
        return SaveReceipt(url: url, usedSuggestedName: false)
    }

    // MARK: - Internal queue execution

    private func removeSubscriber(_ id: UUID) {
        subscribers.removeValue(forKey: id)
    }

    private func startNextIfNeeded() {
        guard activeJob == nil, !queue.isEmpty else { return }
        let job = queue.removeFirst()
        activeJob = job
        activePhase = .processing(progress: 0.02)
        publishSnapshot()

        activeTask = Task(priority: .utility) { [weak self] in
            await self?.run(job)
        }
    }

    private func run(_ job: QueuedJob) async {
        defer {
            activeJob = nil
            activeTask = nil
            publishSnapshot()
            startNextIfNeeded()
        }

        do {
            try Task.checkCancellation()
            let kind = job.settings.recognition.markdownEngine
            guard let engine = engines.engine(for: kind, settings: job.settings) else {
                throw AppError.engine(.notConfigured(.paddleLocal))
            }

            var inputImage = job.image
            if kind == .cloudVLM {
                let provider = job.settings.recognition.markdownVLMProvider
                let locality = job.settings.recognition.config(for: provider)?.locality ?? .cloud
                if PrivacyGuard.applies(to: locality, settings: job.settings.privacy, overridden: false) {
                    inputImage = try await guardian.protect(inputImage, settings: job.settings.privacy).0
                }
            }

            try Task.checkCancellation()
            let hints = job.settings.languages.capture.source.map { [$0] } ?? []
            let result = try await engine.exportMarkdown(
                image: inputImage,
                hints: hints,
                settings: job.settings
            ) { [weak self] progress, file in
                Task { await self?.updateActiveProgress(jobID: job.id, progress: progress, file: file) }
            }

            try Task.checkCancellation()
            let baseName = ScreenshotNaming.baseName(for: now())
            let completed = CompletedMarkdownExport(
                id: job.id,
                markdown: result.markdown,
                engineName: result.engineName,
                duration: result.duration,
                createdAt: now(),
                suggestedBaseName: baseName
            )
            lastCompleted = completed
            lastError = nil

            let preview = result.markdown
                .split(separator: "\n")
                .first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let entry = HistoryEntry(
                kind: .markdownExport,
                source: String(preview.prefix(120)),
                result: result.markdown,
                engine: result.engineID
            )
            await history?.record(entry, settings: job.settings)
            Self.logger.info("Background Markdown export finished via \(result.engineName) in \(result.duration)")
        } catch is CancellationError {
            Self.logger.info("Background Markdown export cancelled")
        } catch {
            let appError = AppError.from(error)
            if case .cancelled = appError {
                Self.logger.info("Background Markdown export cancelled")
            } else {
                lastError = appError
                Self.logger.error("Background Markdown export failed: \(String(describing: appError))")
            }
        }
    }

    private func updateActiveProgress(jobID: UUID, progress: Double, file: String?) {
        guard activeJob?.id == jobID else { return }
        if let file {
            activePhase = .downloadingModels(progress: progress, file: file)
        } else {
            activePhase = .processing(progress: progress)
        }
        publishSnapshot()
    }

    private func currentSnapshot() -> BackgroundExportQueueSnapshot {
        let activeItem = activeJob.map {
            BackgroundExportItem(id: $0.id, engineKind: $0.settings.recognition.markdownEngine, phase: activePhase, createdAt: $0.createdAt)
        }
        return BackgroundExportQueueSnapshot(
            active: activeItem,
            queuedCount: queue.count,
            lastCompleted: lastCompleted,
            lastError: lastError
        )
    }

    private func publishSnapshot() {
        let snap = currentSnapshot()
        for continuation in subscribers.values {
            continuation.yield(snap)
        }
    }
}
