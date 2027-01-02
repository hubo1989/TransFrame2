import SwiftUI
import TFDesignSystem
import TFDomain
import TFLocalization
import TFWorkspaceUI

struct PaddleSettingsSection: View {
    @Bindable var model: EnginesModel
    @Environment(Localizer.self) private var l10n

    var body: some View {
        let s = model.bindings
        let current = model.settings.snapshot
        if let paddle = model.paddle {
            Section(l10n[.enginesPaddleStatus]) {
                LabeledContent(l10n[.enginesPaddleStatus]) {
                    statusView(for: paddle)
                }
                .task(id: current.recognition.paddle) { await model.refreshPaddleStatus() }
                Picker(l10n[.enginesPaddleMode], selection: s.recognition.paddle.mode) {
                    Text(l10n[.enginesPaddleFast]).tag(PaddleMode.fast)
                    Text(l10n[.enginesPaddleAccurate]).tag(PaddleMode.accurate)
                }
                SettingsTextFieldRow(
                    l10n[.enginesPaddleModels],
                    text: Binding(
                        get: { current.recognition.paddle.modelDirectory ?? "" },
                        set: { model.settings.recognition.paddle.modelDirectory = $0.isEmpty ? nil : $0 }
                    ),
                    monospaced: true
                ) {
                    Button(l10n[.enginesPaddleBrowse]) { model.choosePaddleModelDirectory() }
                        .fixedSize()
                    if let directory = current.recognition.paddle.modelDirectory, !directory.isEmpty {
                        IconButton(l10n[.enginesPaddleResetDirectory], systemImage: "arrow.counterclockwise") {
                            model.resetPaddleModelDirectory()
                        }
                    }
                }
                SettingsTextFieldRow(
                    l10n[.enginesPaddleCloud],
                    text: s.recognition.paddle.cloudEndpoint,
                    monospaced: true
                )
                SettingsSecretRow(
                    title: l10n[.enginesApiKey],
                    text: model.secretBinding(current.recognition.paddle.cloudCredential),
                    showLabel: l10n[.actionShow],
                    hideLabel: l10n[.actionHide],
                    saveLabel: l10n[.actionSave]
                ) {
                    model.saveSecret(current.recognition.paddle.cloudCredential)
                }
                .task(id: current.recognition.paddle.cloudCredential) {
                    model.loadSecret(current.recognition.paddle.cloudCredential)
                }
            }
            Section(l10n[.actionExportMarkdown]) {
                markdownExportRows(s: s, current: current, paddle: paddle)
            }
        }
    }

    @ViewBuilder
    private func markdownExportRows(s: SettingsBindings, current: SettingsSnapshot, paddle: PaddleInstallation) -> some View {
        Picker(l10n[.enginesMarkdownEngine], selection: s.recognition.markdownEngine) {
            Text(l10n[.enginesMarkdownLocalServer]).tag(MarkdownExportEngineKind.localServer)
            Text(l10n[.enginesMarkdownCloudVlm]).tag(MarkdownExportEngineKind.cloudVLM)
        }
        switch current.recognition.markdownEngine {
        case .localServer:
            LabeledContent(l10n[.enginesMarkdownServerStatus]) {
                serverStatusView(for: paddle)
            }
        case .cloudVLM:
            Picker(l10n[.enginesMarkdownVlmProvider], selection: s.recognition.markdownVLMProvider) {
                ForEach(AnalysisProvider.languageModels, id: \.self) { provider in
                    Text(l10n.string(rawKey: "analysis.\(provider.rawValue)")).tag(provider)
                }
            }
            if let config = current.recognition.config(for: current.recognition.markdownVLMProvider),
               config.locality != .onDevice,
               (model.secrets[config.credential] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                StatusDot(.warn, label: l10n[.enginesMarkdownVlmUnconfigured])
                    .fixedSize(horizontal: false, vertical: true)
                    .task(id: config.credential) { model.loadSecret(config.credential) }
            }
        }
    }

    @ViewBuilder
    private func serverStatusView(for paddle: PaddleInstallation) -> some View {
        switch model.paddleServerDownloadState {
        case .downloading(let progress, let file):
            VStack(alignment: .trailing, spacing: DS.Space.s1) {
                StatusDot(.busy, label: l10n.string(.enginesPaddleDownloading, file ?? "PP-OCRv5_server"))
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .frame(width: DS.Size.formLabel)
            }
        case .failed(let reason):
            VStack(alignment: .trailing, spacing: DS.Space.s1) {
                StatusDot(.error, label: l10n[.enginesPaddleDownloadFailed], detail: reason)
                Button(l10n[.actionRetry]) { requestServerModelDownload() }
                    .fixedSize()
            }
        case .idle:
            if !paddle.missingServerModels.isEmpty {
                VStack(alignment: .trailing, spacing: DS.Space.s1) {
                    StatusDot(
                        .warn,
                        label: l10n.string(.enginesPaddleModelsMissing, paddle.missingServerModels.joined(separator: ", ")),
                        detail: paddle.executablePath
                    )
                    Button(l10n[.enginesPaddleDownload]) { requestServerModelDownload() }
                        .fixedSize()
                }
            } else {
                StatusDot(.ok, label: l10n[.enginesMarkdownServerReady], detail: paddle.executablePath)
            }
        }
    }

    private func requestServerModelDownload() {
        if MarkdownExportTrigger.confirmServerModelDownload(localizer: l10n) {
            model.downloadPaddleServerModels()
        }
    }

    @ViewBuilder
    private func statusView(for paddle: PaddleInstallation) -> some View {
        switch model.paddleDownloadState {
        case .downloading(let progress, let file):
            VStack(alignment: .trailing, spacing: DS.Space.s1) {
                StatusDot(.busy, label: l10n.string(.enginesPaddleDownloading, file ?? "PP-OCRv5_mobile"))
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .frame(width: DS.Size.formLabel)
            }
        case .failed(let reason):
            VStack(alignment: .trailing, spacing: DS.Space.s1) {
                StatusDot(.error, label: l10n[.enginesPaddleDownloadFailed], detail: reason)
                Button(l10n[.actionRetry]) { model.downloadPaddleModels() }
                    .fixedSize()
            }
        case .idle:
            if !paddle.missingModels.isEmpty {
                VStack(alignment: .trailing, spacing: DS.Space.s1) {
                    StatusDot(
                        .warn,
                        label: l10n.string(.enginesPaddleModelsMissing, paddle.missingModels.joined(separator: ", ")),
                        detail: paddle.executablePath
                    )
                    Button(l10n[.enginesPaddleDownload]) { model.downloadPaddleModels() }
                        .fixedSize()
                }
            } else {
                StatusDot(.ok, label: paddle.version ?? l10n[.healthAvailable], detail: paddle.executablePath)
            }
        }
    }
}
