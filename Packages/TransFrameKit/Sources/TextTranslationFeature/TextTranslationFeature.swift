import AppKit
import Observation
import SwiftUI
import TFDesignSystem
import TFDomain
import TFLocalization
import TFWorkspaceUI

@MainActor
public protocol TextTranslationCoordinating: AnyObject {
    func translateSelection()
    func translateAndInsert()
    func polishSelection()
}

/// Selected-text popup and translate-and-insert progress (TXT-01…TXT-16).
@MainActor
public final class TextTranslationCoordinator: TextTranslationCoordinating {
    private let workflow: any TextTranslationWorkflow
    private let settings: any SettingsProviding
    private let localizer: Localizer
    private let feedback: FeedbackCenter
    private let errors: any ErrorPresenting
    private let permissions: any PermissionChecking & PermissionGuiding
    private let pasteboard: any PasteboardAccessing
    private var busy = false
    private var lastTrigger = ContinuousClock.now - .seconds(1)
    private var popup: NSPanel?

    public init(
        workflow: any TextTranslationWorkflow, settings: any SettingsProviding, localizer: Localizer, feedback: FeedbackCenter,
        errors: any ErrorPresenting, permissions: any PermissionChecking & PermissionGuiding, pasteboard: any PasteboardAccessing
    ) {
        self.workflow = workflow
        self.settings = settings
        self.localizer = localizer
        self.feedback = feedback
        self.errors = errors
        self.permissions = permissions
        self.pasteboard = pasteboard
    }

    /// Ignores re-triggers while busy and within 0.3 s (TXT-14).
    private func begin() -> Bool {
        guard !busy, ContinuousClock.now - lastTrigger > .milliseconds(300) else { return false }
        lastTrigger = .now
        busy = true
        return true
    }

    private func ensureAccessibility() async -> Bool {
        if await permissions.isGranted(.accessibility) { return true }
        _ = await permissions.guide(.accessibility, from: nil)
        return false
    }

    public func translateSelection() {
        guard begin() else { return }
        feedback.showHUD(localizer[.textTranslating], near: nil)
        Task {
            defer { busy = false; feedback.hideHUD() }
            guard await ensureAccessibility() else { return }
            do {
                let result = try await workflow.translateSelection(settings: settings.snapshot)
                feedback.hideHUD()
                showPopup(result)
            } catch {
                errors.present(error, near: nil) { [weak self] in self?.translateSelection() }
            }
        }
    }

    public func translateAndInsert() { insert(polishOnly: false) }

    public func polishSelection() { insert(polishOnly: true) }

    private func insert(polishOnly: Bool) {
        guard begin() else { return }
        feedback.showHUD(localizer[.textCapturing], near: nil)
        let tone = settings.ai.defaultTone
        Task {
            defer { busy = false }
            guard await ensureAccessibility() else { feedback.hideHUD(); return }
            var anchor: CGRect?
            do {
                let snapshot = settings.snapshot
                for try await progress in workflow.translateAndInsert(tone: tone, polishOnly: polishOnly, settings: snapshot) {
                    switch progress {
                    case .capturing: feedback.showHUD(localizer[.textCapturing], near: anchor)
                    case .captured(let rect): anchor = rect.map(Self.cocoa)
                    case .translating: feedback.showHUD(localizer[.textTranslating], near: anchor)
                    case .inserting: feedback.showHUD(localizer[.textInserting], near: anchor)
                    case .inserted:
                        feedback.showHUD(localizer[.textInserted], systemImage: "checkmark.circle.fill", near: anchor)
                        try? await Task.sleep(for: .milliseconds(700))
                    case .copiedToClipboard(let error):
                        feedback.hideHUD()
                        let text = LocalizedErrorText(error, localizer: localizer)
                        errors.toast(ToastModel(.warning, message: "\(text.title) — \(localizer[.textCopiedInstead])"), near: nil)
                    }
                }
            } catch {
                errors.present(error, near: nil) { [weak self] in self?.insert(polishOnly: polishOnly) }
            }
            feedback.hideHUD()
        }
    }

    static func cocoa(_ rect: QuartzRect) -> CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return QuartzConversion.cocoaRect(fromQuartz: rect, primaryHeight: primaryHeight)
    }

    // MARK: Popup (TXT-02…TXT-05)

    private func showPopup(_ result: TextTranslationResult) {
        popup?.close()
        let model = PopupModel(result: result, workflow: workflow, settings: settings)
        let panel = PopupPanel(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 300),
            styleMask: [.titled, .closable, .resizable, .utilityWindow, .fullSizeContentView], backing: .buffered, defer: false)
        panel.title = localizer[.textPopupTitle]
        panel.level = .normal
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.contentView = NSHostingView(rootView: PopupView(model: model) { [weak self, weak panel] text in
            self?.copy(text)
            _ = panel
        } close: { [weak panel] in panel?.close() }.localized(localizer))
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        var frame = NSRect(x: mouse.x + 12, y: mouse.y - 300, width: 420, height: 280)
        if let visible = screen?.visibleFrame {
            frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
            frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
        }
        panel.setFrame(frame, display: true)
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        popup = panel
    }

    private func copy(_ text: String) {
        let pasteboard = pasteboard, errors = errors, message = localizer[.feedbackCopied]
        Task {
            try? await pasteboard.write(.string(text))
            errors.toast(ToastModel(message: message), near: nil)
        }
    }
}

final class PopupPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { close() }
}

@MainActor
@Observable
final class PopupModel {
    private(set) var result: TextTranslationResult
    var selected: EngineID?
    var selectedSourceLanguages: [LanguageCode]
    var selectedTargetLanguage: LanguageCode
    var selectedEngine: EngineID?
    private(set) var isTranslating = false
    private(set) var error: AppError?
    @ObservationIgnored private let workflow: any TextTranslationWorkflow
    @ObservationIgnored private let settings: any SettingsProviding
    @ObservationIgnored private var task: Task<Void, Never>?

    init(result: TextTranslationResult, workflow: any TextTranslationWorkflow, settings: any SettingsProviding) {
        self.result = result
        self.workflow = workflow
        self.settings = settings
        selected = result.outcome.effective
        selectedSourceLanguages = result.sourceLanguages
        selectedTargetLanguage = result.to
    }

    var instances: [CompatibleInstance] { settings.engines.compatibleInstances }
    var enabledEngines: [EngineID] { settings.engines.enabledTranslationEngines }

    var translation: String {
        let segments = result.outcome.results.first { $0.id == selected }?.segments ?? []
        return segments.map(\.displayText).joined(separator: "\n\n")
    }

    func setSourceLanguages(_ languages: [LanguageCode]) {
        guard selectedSourceLanguages != languages else { return }
        selectedSourceLanguages = languages
        retranslate()
    }

    func toggleSourceLanguage(_ language: LanguageCode) {
        if let index = selectedSourceLanguages.firstIndex(of: language) {
            selectedSourceLanguages.remove(at: index)
        } else {
            selectedSourceLanguages.append(language)
        }
        retranslate()
    }

    func setTargetLanguage(_ language: LanguageCode) {
        guard selectedTargetLanguage != language else { return }
        selectedTargetLanguage = language
        retranslate()
    }

    func chooseEngine(_ engine: EngineID?) {
        selectedEngine = engine
        if let engine,
           result.outcome.results.contains(where: { $0.id == engine && $0.succeeded }),
           result.to == selectedTargetLanguage,
           result.sourceLanguages == selectedSourceLanguages {
            selected = engine
            return
        }
        retranslate()
    }

    func dismissError() { error = nil }

    func retranslate() {
        task?.cancel()
        error = nil
        isTranslating = true
        let sourceText = result.source
        let anchor = result.anchor
        let sources = selectedSourceLanguages
        let target = selectedTargetLanguage
        let engine = selectedEngine
        let snapshot = settings.snapshot
        let workflow = workflow
        task = Task { [weak self] in
            do {
                let updated = try await workflow.translate(
                    text: sourceText, anchor: anchor, sourceLanguages: sources, target: target, engine: engine, settings: snapshot
                )
                guard !Task.isCancelled, let self else { return }
                self.result = updated
                self.selected = updated.outcome.effective
                self.isTranslating = false
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.isTranslating = false
                let appError = AppError.from(error)
                if appError != .cancelled { self.error = appError }
            }
        }
    }
}

struct PopupView: View {
    @Bindable var model: PopupModel
    let copy: (String) -> Void
    let close: () -> Void
    @Environment(Localizer.self) private var l10n

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s2) {
            HStack(spacing: DS.Space.s2) {
                LanguageDirectionControl(
                    sourceLanguages: model.selectedSourceLanguages,
                    targetLanguage: model.selectedTargetLanguage,
                    onSetSources: { model.setSourceLanguages($0) },
                    onToggleSource: { model.toggleSourceLanguage($0) },
                    onSelectTarget: { model.setTargetLanguage($0) }
                )
                Spacer(minLength: 0)
                if model.isTranslating {
                    ProgressView().controlSize(.small)
                }
                TranslationEngineMenu(
                    engines: model.enabledEngines,
                    selected: model.selectedEngine,
                    effective: model.result.outcome.effective,
                    instances: model.instances,
                    onSelect: { model.chooseEngine($0) }
                )
            }
            if let error = model.error {
                let text = LocalizedErrorText(error, localizer: l10n)
                BannerView(title: text.title, message: text.suggestion, actionTitle: l10n[.actionRetry], action: {
                    model.retranslate()
                }, dismissTitle: l10n[.actionClose], onDismiss: { model.dismissError() })
            }
            Text(model.result.source)
                .font(DS.Typography.secondary).foregroundStyle(.secondary)
                .lineLimit(4).textSelection(.enabled)
                .environment(\.layoutDirection, (model.result.from?.isRightToLeft ?? false) ? .rightToLeft : .leftToRight)
            Divider()
            if model.result.outcome.routing.isCompare {
                Picker(l10n[.resultsTranslation], selection: $model.selected) {
                    ForEach(model.result.outcome.results) { result in
                        Text(verbatim: EngineNames.name(result.id, localizer: l10n, instances: model.instances) + " · " + summary(result)).tag(
                            EngineID?.some(result.id))
                    }
                }
                .labelsHidden()
            }
            ScrollView {
                Text(model.translation)
                    .font(DS.Typography.body)
                    .frame(maxWidth: .infinity, alignment: model.result.to.isRightToLeft ? .trailing : .leading)
                    .multilineTextAlignment(model.result.to.isRightToLeft ? .trailing : .leading)
                    .environment(\.layoutDirection, model.result.to.isRightToLeft ? .rightToLeft : .leftToRight)
                    .textSelection(.enabled)
            }
            HStack {
                Spacer()
                Button(l10n[.actionClose], action: close).keyboardShortcut(.cancelAction)
                Button(l10n[.actionCopy]) { copy(model.translation) }.keyboardShortcut("c", modifiers: .command).buttonStyle(.borderedProminent)
            }
        }
        .padding(DS.Space.s4)
        .padding(.top, DS.Space.s4)
        .hoverHintScope()
    }

    private func summary(_ result: EngineResult) -> String {
        if result.skipped != nil { return l10n[.engineSkipped] }
        if let error = result.error { return LocalizedErrorText(error, localizer: l10n).title }
        let ms = Int(Double(result.duration.components.seconds) * 1000 + Double(result.duration.components.attoseconds) / 1e15)
        return l10n.string(.engineDuration, ms)
    }
}
