import AboutFeature
import AppKit
import CaptureFeature
import ColorFeature
import EditorFeature
import HistoryFeature
import MenuBarFeature
import PinFeature
import OnboardingFeature
import SettingsFeature
import TextTranslationFeature
import TFAIInfra
import TFDesignSystem
import TFDomain
import TFCaptureInfra
import TFLocalization
import TFNetworkInfra
import TFPersistenceInfra
import TFPipelines
import TFRecognitionInfra
import TFRenderInfra
import TFSystemInfra
import TFTranslationInfra
import TFUploadInfra
import TFWorkspaceUI

/// The only place that names concrete Infrastructure types (SPEC §01 §4, ADR-0003).
/// Order: infrastructure → pipelines → feature coordinators → app coordinator.
@MainActor
final class CompositionRoot {
    let environment: AppEnvironment
    let coordinator: AppCoordinator

    // Process-wide single instances, created here and injected (no singletons outside App/).
    let settings: SettingsStore
    let localizer: Localizer
    let feedback = FeedbackCenter()
    let permissions: PermissionService
    let hotkeys = HotkeyCenter()
    let unlocker = SessionUnlocker()
    let credentials: KeychainCredentialStore
    let updater: SparkleUpdater
    let runningApps = RunningAppService()
    let logger: OSEventLogger
    let errors: StandardErrorPresenter
    let performance = PerformanceRecorder()
    let topology = DisplayTopologyService()
    let pasteboard = SystemPasteboard()
    let transport = URLSessionTransport()
    let sound = SystemSound()
    let renderer = CoreGraphicsRenderer()
    let codec = ImageCodec()
    let files = FileExporter()
    let sessions = DocumentSessionStore(composer: FrameComposer())
    private let visionPreparation = VisionTextPreparation()
    private let paddleModelStore = ONNXPaddleModelStore()
    private let onnxPaddleRuntime = ONNXPaddleRuntime()
    private let onnxPaddleServerRuntime = ONNXPaddleRuntime()
    private var markdownObserverTask: Task<Void, Never>?

    func prepareScreenshotOCR() async {
        if settings.recognition.ocrEngine == .visionText || settings.recognition.analysisProvider == .vision {
            let start = ContinuousClock.now
            do {
                try await visionPreparation.prepareAtLaunch(hints: settings.languages.capture.source.map { [$0] } ?? [])
                performance.record(PerformanceSample(budget: "vision-preparation", duration: .now - start, engine: EngineID.visionText.raw))
            } catch {
                if !Task.isCancelled { logger.log(.error, category: "recognition", "Vision text preparation failed") }
            }
        }
        await preparePaddleOCR(atLaunch: true)
    }

    func preparePaddleOCR(atLaunch: Bool = false) async {
        guard settings.recognition.ocrEngine == .paddleLocal || settings.recognition.analysisProvider == .paddle else { return }
        let customDir = settings.recognition.paddle.modelDirectory
        guard paddleModelStore.missingModels(in: customDir).isEmpty, paddleModelStore.isRuntimeInstalled() else { return }
        let start = ContinuousClock.now
        do {
            let paths = try await paddleModelStore.ensureModels(customDirectory: customDir, onProgress: { _ in })
            if atLaunch {
                try await onnxPaddleRuntime.prepareAtLaunch(paths: paths)
            } else {
                try await onnxPaddleRuntime.prepare(paths: paths)
            }
            performance.record(PerformanceSample(budget: "paddle-preparation", duration: .now - start, engine: EngineID.paddleLocal.raw))
        } catch {
            if !Task.isCancelled { logger.log(.error, category: "recognition", "ONNX PaddleOCR preparation failed") }
        }
    }

    init(environment: AppEnvironment) {
        self.environment = environment
        settings = SettingsStore(defaults: .standard)
        localizer = Localizer(preference: settings.general.interfaceLanguage)
        permissions = PermissionService(appURL: environment.appURL)
        let unlocker = self.unlocker
        credentials = KeychainCredentialStore(service: environment.credentialService) {
            await MainActor.run { unlocker.isUnlocked }
        }
        updater = SparkleUpdater(bundle: .main, channel: settings.general.updateChannel)
        logger = OSEventLogger(subsystem: environment.bundleID)
        errors = StandardErrorPresenter(localizer: localizer, feedback: feedback, permissions: permissions, router: nil)

        let coordinator = AppCoordinator(environment: environment)
        self.coordinator = coordinator
        coordinator.onPrepareCaptureOCR = { [weak self] in
            guard let self else { return }
            Task(priority: .utility) { await self.preparePaddleOCR(atLaunch: false) }
        }

        let pipelines = makePipelines()
        let features = makeFeatures(pipelines)
        coordinator.onCancelMarkdownExport = {
            Task { await pipelines.markdownExport.cancelCurrent() }
        }
        errors.attach(router: coordinator)
        coordinator.attach(services: AppServices(
            settings: settings, localizer: localizer, hotkeys: hotkeys, permissions: permissions, unlocker: unlocker,
            credentials: credentials, updater: updater, runningApps: runningApps, errors: errors, feedback: feedback, logger: logger
        ), features: features)
        observeMarkdownExport(pipelines.markdownExport, menuBar: features.menuBar)
    }

    private struct Pipelines {
        let snapshotter: ScreenSnapshotter
        let capture: CaptureService
        let colorPick: ColorPickService
        let history: HistoryService
        let workspace: WorkspaceServices
        let glossary: GlossaryService
        let textTranslation: TextTranslationService
        let catalog: EngineCatalogService
        let markdownExport: BackgroundMarkdownExportService
    }

    private func makePipelines() -> Pipelines {
        // Pipelines over infrastructure.
        let snapshotter = ScreenSnapshotter(
            topology: topology, windows: WindowEnumerator(), performance: performance
        ) { [settings] in settings.general.hidesDesktopIcons }
        let render = RenderService(sessions: sessions, planner: RenderPlanner(measurer: renderer), executor: renderer, performance: performance)
        let history = makeHistory()
        let transport = transport
        let credentials = credentials
        let secrets: @Sendable (CredentialRef) async throws(AppError) -> String? = { ref throws(AppError) in try await credentials.secret(for: ref) }
        let detector = LocalSensitiveContentDetector(preparation: visionPreparation)
        let enhancedPrivacyDetector = VLMSensitiveContentDetector(transport: transport, secrets: secrets)
        let guardian = PrivacyGuard(detector: detector)
        let uploader = ImageUploader(transport: transport, secrets: secrets)
        let translationEngines = TranslationEngineFactory(transport: transport, secrets: secrets)
        let generators = TextGeneratorProvider(transport: transport, secrets: secrets) { [translationEngines] in translationEngines.descriptors(for: $0) }
        let namer = makeNamer(generators)
        let export = ExportService(
            sessions: sessions, render: render, pasteboard: pasteboard, encoder: codec, files: files, sound: sound,
            uploader: uploader, history: history, namer: namer,
            guardian: guardian, defaultDirectory: { FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0] }
        )
        let colorPick = ColorPickService(sampler: ScreenColorSampler(), pasteboard: pasteboard, history: history)
        let capture = CaptureService(snapshotter: snapshotter, blocks: LocalContentBlockDetector(), performance: performance)
        let recognitionEngines = RecognitionEngineFactory(
            transport: transport, secrets: secrets, preparation: visionPreparation,
            paddleModelStore: paddleModelStore, onnxPaddleRuntime: onnxPaddleRuntime
        )
        let recognition = RecognitionService(
            sessions: sessions, render: render, engines: recognitionEngines, guardian: guardian, performance: performance
        )
        let translation = TranslationService(
            engines: translationEngines, performance: performance, languageOf: { LanguageDetection.detect($0, minimumConfidence: 0.8) })
        let glossaryStore = GlossaryFileStore(url: environment.isUITest ? nil : environment.supportDirectory.appending(path: "Glossary.json"))
        let glossary = GlossaryService(store: glossaryStore, sessions: sessions)
        let pipeline = DocumentPipelineService(
            sessions: sessions, recognition: recognition, translation: translation, history: history, thumbnails: codec,
            glossary: glossaryStore, codes: VisionCodeDetector(), detector: detector, render: render, enhancedDetector: enhancedPrivacyDetector
        )
        Task { await snapshotter.prewarm() }
        let markdownEngines = MarkdownExportEngineFactory(
            modelStore: paddleModelStore, serverRuntime: onnxPaddleServerRuntime, transport: transport, secrets: secrets
        )
        let markdownExport = BackgroundMarkdownExportService(
            engines: markdownEngines, guardian: guardian, pasteboard: pasteboard, files: files, sound: sound,
            history: history, defaultDirectory: { FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0] }
        )
        let workspace = WorkspaceServices(
            sessions: sessions, render: render, export: export, pipeline: pipeline, glossary: glossary, colorPick: colorPick,
            pasteboard: pasteboard, settings: settings, localizer: localizer, errors: errors, router: coordinator,
            performance: performance, markdownExport: markdownExport,
            isLocalMarkdownModelAvailable: { [paddleModelStore] dir in
                paddleModelStore.missingModels(profile: .server, in: dir).isEmpty
            }
        )
        let textAccess = AccessibilityTextService(pasteboard: pasteboard)
        let textTranslation = TextTranslationService(
            capturer: textAccess, inserter: textAccess, pasteboard: pasteboard, translation: translation, pipeline: pipeline,
            history: history, generators: generators
        )
        let catalog = EngineCatalogService(
            translation: translationEngines, discovery: translationEngines,
            health: EngineHealthProber(factory: translationEngines, transport: transport), recognition: recognitionEngines,
            paddle: PaddleInstallationService(modelStore: paddleModelStore), generators: generators, uploader: uploader, encoder: codec,
            privacyDetector: enhancedPrivacyDetector
        )
        return Pipelines(
            snapshotter: snapshotter, capture: capture, colorPick: colorPick, history: history, workspace: workspace,
            glossary: glossary, textTranslation: textTranslation, catalog: catalog, markdownExport: markdownExport
        )
    }

    private func observeMarkdownExport(_ service: BackgroundMarkdownExportService, menuBar: any MenuBarCoordinating) {
        markdownObserverTask?.cancel()
        markdownObserverTask = Task { @MainActor [weak self] in
            let stream = await service.updates()
            for await snap in stream {
                guard let self, !Task.isCancelled else { return }
                self.presentMarkdownSnapshot(snap, service: service, menuBar: menuBar)
            }
        }
    }

    private func presentMarkdownSnapshot(
        _ snap: BackgroundExportQueueSnapshot,
        service: BackgroundMarkdownExportService,
        menuBar: any MenuBarCoordinating
    ) {
        let l = self.localizer
        if let active = snap.active {
            let queuedSuffix = snap.queuedCount > 0 ? " (\(l.string(.markdownExportQueued, snap.queuedCount)))" : ""
            switch active.phase {
            case .downloadingModels(let progress, let file):
                let pct = Int((progress * 100).rounded())
                let label = l.string(.enginesPaddleDownloading, file ?? "PP-OCRv5_server") + " \(pct)%" + queuedSuffix
                menuBar.updateBackgroundExport(BackgroundExportMenuStatus(statusText: label, canCancel: true))
                feedback.showBackgroundExport(
                    BackgroundExportBannerModel(
                        state: .downloading(progress: progress, file: file, queuedCount: snap.queuedCount),
                        cancelTitle: l[.actionCancel], copyTitle: l[.markdownExportCopy],
                        saveTitle: l[.markdownExportSave], settingsTitle: l[.menuSettings],
                        closeTitle: l[.actionClose],
                        queuedText: snap.queuedCount > 0 ? l.string(.markdownExportQueued, snap.queuedCount) : nil
                    ),
                    onCancel: { Task { await service.cancelCurrent() } }
                )
            case .processing(let progress):
                let pct = Int((progress * 100).rounded())
                let label = l.string(.markdownExportProcessing, pct) + queuedSuffix
                menuBar.updateBackgroundExport(BackgroundExportMenuStatus(statusText: label, canCancel: true))
                feedback.showBackgroundExport(
                    BackgroundExportBannerModel(
                        state: .processing(progress: progress, queuedCount: snap.queuedCount),
                        cancelTitle: l[.actionCancel], copyTitle: l[.markdownExportCopy],
                        saveTitle: l[.markdownExportSave], settingsTitle: l[.menuSettings],
                        closeTitle: l[.actionClose],
                        queuedText: label
                    ),
                    onCancel: { Task { await service.cancelCurrent() } }
                )
            case .queued:
                break
            }
        } else if let completed = snap.lastCompleted {
            presentMarkdownCompleted(completed, service: service, menuBar: menuBar)
        } else if let err = snap.lastError {
            presentMarkdownError(err, service: service, menuBar: menuBar)
        } else {
            menuBar.updateBackgroundExport(nil)
            feedback.dismissBackgroundExport()
        }
    }

    private func presentMarkdownCompleted(
        _ completed: CompletedMarkdownExport,
        service: BackgroundMarkdownExportService,
        menuBar: any MenuBarCoordinating
    ) {
        let l = self.localizer
        menuBar.updateBackgroundExport(nil)
        feedback.showBackgroundExport(
            BackgroundExportBannerModel(
                state: .completed(title: l[.markdownExportCompletedTitle], detail: completed.engineName),
                cancelTitle: l[.actionCancel], copyTitle: l[.markdownExportCopy],
                saveTitle: l[.markdownExportSave], settingsTitle: l[.menuSettings],
                closeTitle: l[.actionClose]
            ),
            autoDismissAfter: .seconds(12),
            onCopy: { [weak self] in
                guard let self else { return }
                Task {
                    do {
                        try await service.copyMarkdown(completed.markdown)
                        await service.dismissCompletion()
                        self.feedback.toast(ToastModel(message: l[.feedbackCopied]), near: nil)
                    } catch {
                        self.errors.present(error, near: nil)
                    }
                }
            },
            onSave: { [weak self] in
                guard let self else { return }
                Task {
                    do {
                        let receipt = try await service.saveMarkdown(completed, settings: self.settings.snapshot)
                        await service.dismissCompletion()
                        self.feedback.toast(ToastModel(message: l.string(.feedbackSaved, receipt.url.lastPathComponent)), near: nil)
                    } catch {
                        self.errors.present(error, near: nil)
                    }
                }
            },
            onClose: { Task { await service.dismissCompletion() } }
        )
    }

    private func presentMarkdownError(
        _ err: AppError,
        service: BackgroundMarkdownExportService,
        menuBar: any MenuBarCoordinating
    ) {
        let l = self.localizer
        menuBar.updateBackgroundExport(nil)
        let text = LocalizedErrorText(err, localizer: l)
        let needsSettings: Bool = switch err {
        case .engine(.notConfigured): true
        default: false
        }
        feedback.showBackgroundExport(
            BackgroundExportBannerModel(
                state: .failed(title: text.title, detail: text.suggestion, showSettings: needsSettings),
                cancelTitle: l[.actionCancel], copyTitle: l[.markdownExportCopy],
                saveTitle: l[.markdownExportSave], settingsTitle: l[.menuSettings],
                closeTitle: l[.actionClose]
            ),
            autoDismissAfter: .seconds(12),
            onOpenSettings: { [weak self] in
                Task { await service.dismissCompletion() }
                self?.coordinator.route(.openSettings(.engines))
            },
            onClose: { Task { await service.dismissCompletion() } }
        )
    }

    private func makeNamer(_ generators: TextGeneratorProvider) -> FileNamer {
        FileNamer { session, settings in
            guard let generator = await generators.generator(for: settings.ai.generationEngine, settings: settings),
                  generator.descriptor.locality == .onDevice || settings.ai.autoNamingAllowsCloud else { return nil }
            let input = PrivacyGuard.namingInput(session: session, settings: settings, locality: generator.descriptor.locality)
            guard !input.isEmpty else { return nil }
            return try? await generator.generate(GenerationRequest(task: .suggestFileName, input: input, maxOutputCharacters: 60))
        }
    }

    private func makeHistory() -> HistoryService {
        do {
            let directory = environment.isUITest ? nil : environment.supportDirectory
            let store = try SwiftDataHistoryStore.open(directory: directory)
            return HistoryService(
                store: store, files: files, embedding: NaturalLanguageEmbedding(),
                index: store, storeOwnsIndex: true, performance: performance
            )
        } catch {
            errors.present(error, near: nil)
            return HistoryService(store: InMemoryHistoryStore(), files: files, performance: performance)
        }
    }

    private func makeFeatures(_ pipelines: Pipelines) -> AppFeatures {
        let sessions = sessions, codec = codec, coordinator = coordinator
        let workspace = pipelines.workspace, textTranslation = pipelines.textTranslation
        let snapshotter = pipelines.snapshotter, capture = pipelines.capture
        let history = pipelines.history, colorPick = pipelines.colorPick
        let catalog = pipelines.catalog, glossary = pipelines.glossary
        // Status bar update row opens Settings → General → Updates and runs an inline check.
        let updateItem = UpdateMenuItem(
            model: updater.updateFlow, localizer: localizer, appVersion: environment.version,
            onToast: { [errors] toast in errors.toast(toast, near: nil) },
            onSelect: { [weak coordinator] in coordinator?.openUpdateSettingsAndCheck() }
        )
        return AppFeatures(
            menuBar: MenuBarCoordinator(
                settings: settings, localizer: localizer, router: coordinator,
                image: NSImage(systemSymbolName: "text.viewfinder", accessibilityDescription: nil),
                pinCount: { [weak coordinator] in coordinator?.pinCount ?? 0 },
                canPolish: { [textTranslation] settings in await textTranslation.canPolish(settings: settings) },
                updateItem: RetainedMenuItem(item: updateItem.item, owner: updateItem)
            ),
            settings: SettingsCoordinator(dependencies: SettingsDependencies(
                settings: settings, localizer: localizer, permissions: permissions, credentials: credentials,
                unlocker: unlocker, catalog: catalog, glossary: glossary, errors: errors, router: coordinator, pasteboard: pasteboard,
                updateFlow: updater.updateFlow, appVersion: environment.version
            )),
            onboarding: OnboardingCoordinator(
                permissions: permissions, settings: settings, localizer: localizer, appVersion: environment.version
            ),
            about: AboutCoordinator(
                info: AppInfo(version: environment.version, build: environment.build, copyright: environment.copyright, projectURL: environment.projectURL),
                localizer: localizer, router: coordinator, canCheckForUpdates: { [updater] in updater.canCheckForUpdates }
            ),
            capture: CaptureCoordinator(dependencies: CaptureDependencies(
                workspace: workspace, capture: capture, topology: topology, permissions: permissions,
                scroll: ScrollCaptureService(capturer: snapshotter, sessions: sessions), sound: sound, previewEncoder: codec
            )),
            editor: EditorCoordinator(
                services: workspace,
                importImage: { url throws(AppError) in
                    guard let data = try? Data(contentsOf: url) else { throw .recognition(.imageUnreadable) }
                    let image = try codec.decode(data)
                    return await sessions.create(importing: image, name: url.lastPathComponent)
                },
                importCollage: { [localizer] urls, layout throws(AppError) in
                    let image = try await Task.detached {
                        Result<PixelImage, AppError> { () throws(AppError) in
                            var images: [PixelImage] = []
                            for url in urls { images.append(try codec.decodeImage(at: url, maxEdge: 1_200)) }
                            return try ImageCanvas.collage(images, layout: layout)
                        }
                    }.value.get()
                    return await sessions.create(importing: image, name: localizer[.menuCollage])
                },
                makeSocialCanvas: { id, preset throws(AppError) in
                    let image = try await workspace.render.image(for: id, purpose: .clipboard)
                    let canvas = try await Task.detached {
                        Result<PixelImage, AppError> { () throws(AppError) in try ImageCanvas.fit(image, to: preset) }
                    }.value.get()
                    let size = preset.pixelSize
                    return await sessions.create(importing: canvas, name: "\(size.width) × \(size.height)")
                }
            ),
            pins: PinCoordinator(services: workspace),
            history: HistoryCoordinator(workflow: history, colors: colorPick, settings: settings, localizer: localizer, errors: errors, pasteboard: pasteboard),
            text: TextTranslationCoordinator(
                workflow: textTranslation, settings: settings, localizer: localizer, feedback: feedback, errors: errors,
                permissions: permissions, pasteboard: pasteboard
            ),
            color: ColorCoordinator(workflow: colorPick, settings: settings, localizer: localizer, errors: errors, router: coordinator)
        )
    }

}

struct AppServices {
    let settings: SettingsStore
    let localizer: Localizer
    let hotkeys: HotkeyCenter
    let permissions: PermissionService
    let unlocker: SessionUnlocker
    let credentials: KeychainCredentialStore
    let updater: SparkleUpdater
    let runningApps: RunningAppService
    let errors: StandardErrorPresenter
    let feedback: FeedbackCenter
    let logger: OSEventLogger
}

struct AppFeatures {
    let menuBar: MenuBarCoordinator
    let settings: SettingsCoordinator
    let onboarding: OnboardingCoordinator
    let about: AboutCoordinator
    let capture: CaptureCoordinator
    let editor: EditorCoordinator
    let pins: PinCoordinator
    let history: HistoryCoordinator
    let text: TextTranslationCoordinator
    let color: ColorCoordinator
}
