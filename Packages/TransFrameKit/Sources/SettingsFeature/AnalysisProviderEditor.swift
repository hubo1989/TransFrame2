import SwiftUI
import TFDesignSystem
import TFDomain
import TFLocalization

/// Shared editor for a language-model analysis provider (OpenAI, Claude, Gemini, local loopback).
/// Emits direct grouped-form rows so macOS `Form(.grouped)` applies uniform dividers and spacing.
struct AnalysisProviderEditorBody: View {
    @Bindable var model: EnginesModel
    let provider: AnalysisProvider
    var showsModelField = true
    var showsTestButton = true
    @Environment(Localizer.self) private var l10n

    var body: some View {
        if let config = model.settings.recognition.config(for: provider) {
            if provider == .local {
                LocalLoopbackEndpointField(model: model)
            } else {
                SettingsTextFieldRow(
                    l10n[.enginesEndpoint],
                    text: Binding(
                        get: { config.endpoint },
                        set: { value in model.updateAnalysis(provider) { $0.endpoint = value } }
                    ),
                    monospaced: true
                )
            }
            if showsModelField {
                SettingsModelPickerRow(
                    config: ModelPickerConfig(
                        title: l10n[.enginesModel],
                        selection: config.model,
                        remoteModels: model.analysisModels[provider],
                        suggestedModels: EnginesModel.suggestedAnalysisModels(for: provider),
                        defaultModel: nil,
                        isLoading: model.fetchingAnalysisModels.contains(provider),
                        statusMessage: model.testResult["analysisModels-" + provider.rawValue]
                    ),
                    onSelect: { value in model.updateAnalysis(provider) { $0.model = value } },
                    onOpen: { model.fetchAnalysisModelsIfNeeded(provider) },
                    onRefresh: { model.fetchAnalysisModels(provider) }
                )
            }
            if provider == .openAI || provider == .local {
                Picker(
                    l10n[.enginesApiMode],
                    selection: Binding(
                        get: { config.apiMode },
                        set: { value in model.updateAnalysis(provider) { $0.apiMode = value } }
                    )
                ) {
                    Text(verbatim: "Chat Completions").tag(OpenAIAPIMode.chat)
                    Text(verbatim: "Responses").tag(OpenAIAPIMode.responses)
                }
            }
            SettingsSecretRow(
                title: l10n[.enginesApiKey],
                text: model.secretBinding(config.credential),
                showLabel: l10n[.actionShow],
                hideLabel: l10n[.actionHide],
                saveLabel: l10n[.actionSave]
            ) {
                model.saveSecret(config.credential)
            }
            .task(id: config.credential) { model.loadSecret(config.credential) }
            if showsTestButton {
                SettingsActionRow(status: model.testResult["analysis-" + provider.rawValue]) {
                    Button(l10n[.enginesTest]) { model.testAnalysis(provider) }
                }
            }
        }
    }
}

/// Collapsible configuration card kept visible even when the active analysis provider is Vision or PaddleOCR.
struct AnalysisProviderCard: View {
    @Bindable var model: EnginesModel
    let provider: AnalysisProvider
    @Environment(Localizer.self) private var l10n
    @State private var expanded = false

    var body: some View {
        let modelName = model.settings.recognition.config(for: provider)?.model ?? ""
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: DS.Space.s3) {
                AnalysisProviderEditorBody(model: model, provider: provider)
            }
            .padding(.top, DS.Space.s2)
            .padding(.bottom, DS.Space.s1)
        } label: {
            HStack {
                Text(l10n.string(rawKey: "analysis.\(provider.rawValue)"))
                Spacer()
                if !modelName.isEmpty {
                    Text(verbatim: modelName)
                        .font(DS.Typography.monoCaption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .onAppear {
            if model.settings.recognition.analysisProvider == provider { expanded = true }
        }
        .onChange(of: model.settings.recognition.analysisProvider) { _, newValue in
            if newValue == provider { expanded = true }
        }
    }
}
