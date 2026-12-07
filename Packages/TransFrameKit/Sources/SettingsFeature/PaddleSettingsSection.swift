import SwiftUI
import TFDesignSystem
import TFDomain
import TFLocalization

struct PaddleSettingsSection: View {
    @Bindable var model: EnginesModel
    @Environment(Localizer.self) private var l10n

    var body: some View {
        let s = model.bindings
        let current = model.settings.snapshot
        if let paddle = model.paddle {
            LabeledContent(l10n[.enginesPaddleStatus]) {
                statusView(for: paddle)
            }
            .task(id: current.recognition.paddle) { await model.refreshPaddleStatus() }
            Picker(l10n[.enginesPaddleMode], selection: s.recognition.paddle.mode) {
                Text(l10n[.enginesPaddleFast]).tag(PaddleMode.fast)
                Text(l10n[.enginesPaddleAccurate]).tag(PaddleMode.accurate)
            }
            TextField(
                l10n[.enginesPaddleModels],
                text: Binding(
                    get: { current.recognition.paddle.modelDirectory ?? "" },
                    set: { model.settings.recognition.paddle.modelDirectory = $0.isEmpty ? nil : $0 })
            )
            .textFieldStyle(.roundedBorder)
            TextField(l10n[.enginesPaddleCloud], text: s.recognition.paddle.cloudEndpoint).textFieldStyle(.roundedBorder)
            HStack {
                SecretField(
                    l10n[.enginesApiKey], text: model.secretBinding(current.recognition.paddle.cloudCredential),
                    showLabel: l10n[.actionShow], hideLabel: l10n[.actionHide])
                Button(l10n[.actionSave]) { model.saveSecret(current.recognition.paddle.cloudCredential) }
            }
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
            }
        case .failed(let reason):
            VStack(alignment: .trailing, spacing: DS.Space.s1) {
                StatusDot(.error, label: l10n[.enginesPaddleDownloadFailed], detail: reason)
                Button(l10n[.actionRetry]) { model.downloadPaddleModels() }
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
                }
            } else {
                StatusDot(.ok, label: paddle.version ?? l10n[.healthAvailable], detail: paddle.executablePath)
            }
        }
    }
}
