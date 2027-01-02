import AppKit
import Foundation
import SwiftUI
import Testing
import TFDesignSystem
import TFDomain
import TFDomainTestSupport
import TFLocalization
import TFWorkspaceUI
@testable import SettingsFeature

@Suite("Settings layout & rendering")
@MainActor
struct SettingsLayoutTests {
    @Test func allPagesRenderAtMinimumAndDefaultSizesInChineseAndEnglish() async throws {
        let snapshotDir = ProcessInfo.processInfo.environment["TF_SETTINGS_SNAPSHOT_DIR"]
        for language in ["zh-Hans", "en"] {
            let (model, _, _) = makePopulatedModel(language: language)
            await model.engines.load()
            for page in SettingsPage.allCases {
                for size in [NSSize(width: 760, height: 600), NSSize(width: 820, height: 640)] {
                    model.selection = page
                    let root = SettingsRootView(model: model)
                        .environment(model.l10n)
                        .frame(width: size.width, height: size.height)
                    let host = NSHostingView(rootView: root)
                    host.frame = NSRect(origin: .zero, size: size)
                    host.layoutSubtreeIfNeeded()
                    let fitting = host.fittingSize
                    #expect(fitting.width > 0 && fitting.height > 0, "\(page) \(language) \(size) failed fitting")
                    #expect(!fitting.width.isNaN && !fitting.height.isNaN)

                    if let snapshotDir, language == "zh-Hans", size.width == 820 {
                        try writeSnapshot(
                            page: page,
                            model: model,
                            size: NSSize(width: 820, height: page == .engines ? 1120 : 720),
                            to: snapshotDir
                        )
                    }
                }
            }
            if let snapshotDir, language == "zh-Hans" {
                try writeScrolledEnginesBottomSnapshot(model: model, to: snapshotDir)
                try writeScrolledPageSnapshot(page: .privacy, model: model, name: "privacy-bottom-dark.png", to: snapshotDir)
                try writeModelPickerSnapshots(model: model, to: snapshotDir)
            }
            verifyModelPickerPopoversFit(model: model)
        }
    }

    @Test func fetchingAnalysisModelsPreventsDuplicateConcurrentRequests() async throws {
        let gate = AsyncGate()
        let catalog = LayoutStubCatalog(modelsGate: gate)
        let (model, _, _) = makePopulatedModel(language: "en", catalog: catalog)

        model.engines.fetchAnalysisModels(.local)
        model.engines.fetchAnalysisModels(.local)
        #expect(model.engines.fetchingAnalysisModels.contains(.local))

        for _ in 0..<50 where catalog.modelFetchCount.calls.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(catalog.modelFetchCount.calls == [.openAICompatible])

        await gate.open()
        for _ in 0..<100 where model.engines.fetchingAnalysisModels.contains(.local) {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!model.engines.fetchingAnalysisModels.contains(.local))
        #expect(model.engines.analysisModels[.local] == ["qwen2.5vl", "llama3.2-vision"])
    }

    private func makePopulatedModel(
        language: String,
        catalog: (any EngineCatalogProviding)? = nil
    ) -> (SettingsViewModel, FakeSettings, LayoutStubCatalog) {
        let settings = FakeSettings()
        settings.export.format = .jpeg
        settings.recognition.analysisProvider = .local
        settings.recognition.analysisConfigs[.local] = ModelEndpointConfig(
            endpoint: "http://127.0.0.1:11434/v1",
            model: "qwen2.5vl",
            apiMode: .chat,
            credential: .analysis(.local)
        )
        settings.privacy.cloudEnhancedDetection = true
        settings.privacy.enhancedDetectionProvider = .openAI
        settings.recognition.analysisConfigs[.openAI] = ModelEndpointConfig(
            endpoint: "https://api.openai.com/v1",
            model: "gpt-4o-mini",
            apiMode: .chat,
            credential: .analysis(.openAI)
        )
        settings.imageHost.provider = .hostOSS
        settings.imageHost.setField("endpoint", "oss-cn-hangzhou.aliyuncs.com", for: .hostOSS)
        settings.imageHost.setField("bucket", "demo-bucket", for: .hostOSS)
        settings.imageHost.setField("accessKeyID", "LTAI-demo", for: .hostOSS)

        let stubCatalog = LayoutStubCatalog()
        let l10n = Localizer(preference: language)
        let router = FakeRouter()
        let deps = SettingsDependencies(
            settings: settings,
            localizer: l10n,
            permissions: FakePermissions(granted: [.screenRecording]),
            credentials: FakeCredentialStore([.analysis(.local): "sk-local-demo"]),
            unlocker: FakeUnlocker(),
            catalog: catalog ?? stubCatalog,
            glossary: LayoutStubGlossary(),
            errors: StandardErrorPresenter(localizer: l10n, feedback: FeedbackCenter(), permissions: FakePermissions(), router: router),
            router: router,
            updateFlow: UpdateFlowModel(),
            appVersion: "0.001.002"
        )
        let model = SettingsViewModel(dependencies: deps)
        model.engines.analysisModels[.local] = ["qwen2.5vl", "llama3.2-vision"]
        model.engines.analysisModels[.openAI] = ["gpt-4o-mini", "gpt-4.1-mini"]
        model.engines.testResult["analysis-local"] = "✓ qwen2.5vl"
        model.engines.testResult["privacyDetection"] = "✓ qwen2.5vl"
        model.startRecording(.fullScreen)
        _ = model.record(RecordedKey(keyCode: 0x15, carbonModifiers: 0x0100 | 0x0200), for: .fullScreen)
        model.cancelRecording()
        return (model, settings, stubCatalog)
    }

    private func verifyModelPickerPopoversFit(model: SettingsViewModel) {
        let customConfig = ModelPickerConfig(
            title: model.l10n[.enginesModel],
            selection: "gpt-4o-mini",
            remoteModels: ["gpt-4o-mini", "gpt-4o", "gpt-4.1-mini", "gpt-4.1"],
            suggestedModels: [],
            defaultModel: nil,
            isLoading: false,
            statusMessage: nil
        )
        let customView = ModelPickerPopoverContent(
            config: customConfig,
            defaultLabel: nil,
            initialQuery: "gpt-5-mini",
            onSelect: { _ in },
            onRefresh: {},
            onClose: {}
        )
        .environment(model.l10n)
        let customHost = NSHostingView(rootView: customView)
        customHost.layoutSubtreeIfNeeded()
        #expect(customHost.fittingSize.width > 0 && customHost.fittingSize.height > 0)

        let privacyConfig = ModelPickerConfig(
            title: model.l10n[.privacyModelOverride],
            selection: "",
            remoteModels: ["gpt-4o-mini", "gpt-4.1-mini", "gpt-4o"],
            suggestedModels: [],
            defaultModel: "gpt-4o-mini",
            isLoading: false,
            statusMessage: nil
        )
        let privacyView = ModelPickerPopoverContent(
            config: privacyConfig,
            defaultLabel: model.l10n.string(.enginesModelUseDefault, "gpt-4o-mini"),
            onSelect: { _ in },
            onRefresh: {},
            onClose: {}
        )
        .environment(model.l10n)
        let privacyHost = NSHostingView(rootView: privacyView)
        privacyHost.layoutSubtreeIfNeeded()
        #expect(privacyHost.fittingSize.width > 0 && privacyHost.fittingSize.height > 0)
    }

    private func writeModelPickerSnapshots(model: SettingsViewModel, to dir: String) throws {
        let customConfig = ModelPickerConfig(
            title: model.l10n[.enginesModel],
            selection: "gpt-4o-mini",
            remoteModels: ["gpt-4o-mini", "gpt-4o", "gpt-4.1-mini", "gpt-4.1"],
            suggestedModels: [],
            defaultModel: nil,
            isLoading: false,
            statusMessage: nil
        )
        let customPopover = ModelPickerPopoverContent(
            config: customConfig,
            defaultLabel: nil,
            initialQuery: "gpt-5-mini",
            onSelect: { _ in },
            onRefresh: {},
            onClose: {}
        )
        .environment(model.l10n)
        .background(DS.Palette.surfaceWindow)
        let customHost = NSHostingView(rootView: customPopover)
        customHost.layoutSubtreeIfNeeded()
        let customSize = NSSize(width: DS.Size.settingsModelPopoverWidth, height: max(customHost.fittingSize.height, 140))
        try capturePNG(view: customPopover, size: customSize, path: "\(dir)/model-picker-popover-dark.png")

        let privacyConfig = ModelPickerConfig(
            title: model.l10n[.privacyModelOverride],
            selection: "",
            remoteModels: ["gpt-4o-mini", "gpt-4.1-mini", "gpt-4o"],
            suggestedModels: [],
            defaultModel: "gpt-4o-mini",
            isLoading: false,
            statusMessage: nil
        )
        let privacyPopover = ModelPickerPopoverContent(
            config: privacyConfig,
            defaultLabel: model.l10n.string(.enginesModelUseDefault, "gpt-4o-mini"),
            onSelect: { _ in },
            onRefresh: {},
            onClose: {}
        )
        .environment(model.l10n)
        .background(DS.Palette.surfaceWindow)
        let privacyHost = NSHostingView(rootView: privacyPopover)
        privacyHost.layoutSubtreeIfNeeded()
        let privacySize = NSSize(width: DS.Size.settingsModelPopoverWidth, height: max(privacyHost.fittingSize.height, 180))
        try capturePNG(view: privacyPopover, size: privacySize, path: "\(dir)/model-picker-privacy-default-dark.png")
    }

    private func writeSnapshot(page: SettingsPage, model: SettingsViewModel, size: NSSize, to dir: String) throws {
        model.selection = page
        let root = SettingsRootView(model: model)
            .environment(model.l10n)
            .frame(width: size.width, height: size.height)
        try capturePNG(view: root, size: size, path: "\(dir)/\(page.rawValue).png")
    }

    private func writeScrolledEnginesBottomSnapshot(model: SettingsViewModel, to dir: String) throws {
        try writeScrolledPageSnapshot(page: .engines, model: model, name: "engines-bottom-dark.png", to: dir)
    }

    private func writeScrolledPageSnapshot(page: SettingsPage, model: SettingsViewModel, name: String, to dir: String) throws {
        model.selection = page
        let size = NSSize(width: 820, height: 760)
        let root = SettingsRootView(model: model)
            .environment(model.l10n)
            .frame(width: size.width, height: size.height)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.35))

        if let scroll = widestScrollView(in: host), let doc = scroll.documentView {
            let maxY = max(0, doc.bounds.height - scroll.contentView.bounds.height)
            scroll.contentView.scroll(to: NSPoint(x: 0, y: doc.isFlipped ? maxY : 0))
            scroll.reflectScrolledClipView(scroll.contentView)
            RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        }
        try saveViewPNG(host, to: "\(dir)/\(name)")
    }

    private func capturePNG<V: View>(view: V, size: NSSize, path: String) throws {
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size)
        window.contentView = host
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.25))
        try saveViewPNG(host, to: path)
    }

    private func saveViewPNG(_ view: NSView, to path: String) throws {
        let fm = FileManager.default
        let dir = (path as NSString).deletingLastPathComponent
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            Issue.record("bitmapImageRepForCachingDisplay returned nil for \(path)")
            return
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else {
            Issue.record("PNG representation failed for \(path)")
            return
        }
        try png.write(to: URL(fileURLWithPath: path))
    }

    private func widestScrollView(in root: NSView) -> NSScrollView? {
        var found: [NSScrollView] = []
        func walk(_ view: NSView) {
            if let scroll = view as? NSScrollView { found.append(scroll) }
            for sub in view.subviews { walk(sub) }
        }
        walk(root)
        return found.max { $0.bounds.width < $1.bounds.width }
    }
}

private actor AsyncGate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var opened = false

    func wait() async {
        guard !opened else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        opened = true
        let list = waiters
        waiters.removeAll()
        for waiter in list { waiter.resume() }
    }
}

private struct LayoutStubCatalog: EngineCatalogProviding {
    let modelsGate: AsyncGate?
    let modelFetchCount = CallLog<EngineID>()

    init(modelsGate: AsyncGate? = nil) {
        self.modelsGate = modelsGate
    }

    func translationEngines(settings: SettingsSnapshot) -> [EngineDescriptor] {
        [
            EngineDescriptor(
                id: .appleTranslation,
                roles: [.translation],
                name: .localized("engine.name.apple.translation"),
                locality: .onDevice
            ),
            EngineDescriptor(
                id: .openAICompatible,
                roles: [.translation],
                name: .localized("engine.name.openai-compatible"),
                locality: .cloud,
                capabilities: [.context],
                requirements: EngineRequirements(needsCredential: true, needsEndpoint: true)
            ),
        ]
    }
    func health(of id: EngineID, settings: SettingsSnapshot, forceRefresh: Bool) async -> EngineHealth { .available }
    func testTranslation(_ id: EngineID, settings: SettingsSnapshot) async throws(AppError) -> String { "OK" }
    func testAnalysis(_ provider: AnalysisProvider, settings: SettingsSnapshot) async throws(AppError) -> String { "qwen2.5vl" }

    func models(for id: EngineID, endpoint: String, credential: CredentialRef?) async throws(AppError) -> [String] {
        modelFetchCount.append(id)
        if let modelsGate { await modelsGate.wait() }
        return ["qwen2.5vl", "llama3.2-vision"]
    }

    func benchmarkModels(_ id: EngineID, models: [String], settings: SettingsSnapshot) -> AsyncStream<ModelSpeedResult> {
        AsyncStream { $0.finish() }
    }

    func paddleStatus(settings: SettingsSnapshot) async -> PaddleInstallation {
        PaddleInstallation(isInstalled: true, version: "PP-OCRv5_mobile (ONNX)", executablePath: "/opt/paddleocr", installCommand: "")
    }

    func generators(settings: SettingsSnapshot) async -> [EngineDescriptor] { [] }

    func testUpload(settings: SettingsSnapshot) async throws(AppError) -> UploadReceipt {
        throw .upload(.notConfigured)
    }
}

private struct LayoutStubGlossary: GlossaryWorkflow {
    func entries() async throws(AppError) -> [GlossaryEntry] {
        [
            GlossaryEntry(source: "TransFrame", target: "TransFrame", to: .simplifiedChinese),
            GlossaryEntry(source: "Fallback Chain", target: "顺序退避", to: .simplifiedChinese),
        ]
    }

    func save(_ entry: GlossaryEntry) async throws(AppError) {}
    func remove(_ id: GlossaryEntryID) async throws(AppError) {}
    func correct(
        _ segment: SegmentID, in id: SessionID, expectedOperation: OperationID, translation: String, remember: Bool
    ) async throws(AppError) {}
}
