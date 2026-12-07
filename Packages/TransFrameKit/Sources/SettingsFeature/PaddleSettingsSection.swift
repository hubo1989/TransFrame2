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
        if !paddle.isInstalled {
            VStack(alignment: .trailing, spacing: DS.Space.s1) {
                StatusDot(.error, label: l10n[.enginesPaddleNotInstalled])
                commandRow(paddle.installCommand)
            }
        } else if !paddle.missingModels.isEmpty {
            VStack(alignment: .trailing, spacing: DS.Space.s1) {
                if let modelCmd = paddle.modelInstallCommand {
                    let missingKey: L10nKey = paddle.mode == .fast
                        ? .enginesPaddleModelsMissingFast
                        : .enginesPaddleModelsMissingAccurate
                    StatusDot(
                        .warn,
                        label: l10n.string(missingKey, paddle.missingModels.joined(separator: ", ")),
                        detail: paddle.executablePath
                    )
                    commandRow(modelCmd)
                } else {
                    StatusDot(
                        .warn,
                        label: l10n.string(.enginesPaddleCustomModelsMissing, paddle.missingModels.joined(separator: ", ")),
                        detail: paddle.executablePath
                    )
                    Text(l10n[.enginesPaddleCustomModelsHint])
                        .font(DS.Typography.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                }
            }
        } else {
            StatusDot(.ok, label: paddle.version ?? l10n[.healthAvailable], detail: paddle.executablePath)
        }
    }

    private func commandRow(_ command: String) -> some View {
        HStack {
            Text(verbatim: command).font(DS.Typography.monoCaption).textSelection(.enabled)
            Button(l10n[.actionCopy]) { model.copy(command) }
        }
    }
}
