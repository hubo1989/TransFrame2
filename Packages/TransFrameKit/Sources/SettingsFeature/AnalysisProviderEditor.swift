import SwiftUI
import TFDesignSystem
import TFDomain
import TFLocalization

/// Shared editor for a language-model analysis provider (OpenAI, Claude, Gemini, local loopback).
struct AnalysisProviderEditorBody: View {
    @Bindable var model: EnginesModel
    let provider: AnalysisProvider
    var showsModelField = true
    var showsTestButton = true
    @Environment(Localizer.self) private var l10n

    var body: some View {
        if let config = model.settings.recognition.config(for: provider) {
            VStack(alignment: .leading, spacing: DS.Space.s2) {
                if provider == .local {
                    LocalLoopbackEndpointField(model: model)
                } else {
                    TextField(
                        l10n[.enginesEndpoint],
                        text: Binding(get: { config.endpoint }, set: { value in model.updateAnalysis(provider) { $0.endpoint = value } })
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(DS.Typography.mono)
                }
                if showsModelField {
                    TextField(
                        l10n[.enginesModel],
                        text: Binding(get: { config.model }, set: { value in model.updateAnalysis(provider) { $0.model = value } })
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(DS.Typography.mono)
                    HStack {
                        Button(l10n[.enginesFetchModels]) { model.fetchAnalysisModels(provider) }
                        if let names = model.analysisModels[provider], !names.isEmpty {
                            Menu(l10n[.enginesModel]) {
                                ForEach(names, id: \.self) { name in Button(name) { model.updateAnalysis(provider) { $0.model = name } } }
                            }
                        }
                        if let message = model.testResult["analysisModels-" + provider.rawValue] {
                            Text(message).font(DS.Typography.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                if provider == .openAI || provider == .local {
                    Picker(
                        l10n[.enginesApiMode],
                        selection: Binding(get: { config.apiMode }, set: { value in model.updateAnalysis(provider) { $0.apiMode = value } })
                    ) {
                        Text(verbatim: "Chat Completions").tag(OpenAIAPIMode.chat)
                        Text(verbatim: "Responses").tag(OpenAIAPIMode.responses)
                    }
                }
                HStack {
                    SecretField(
                        l10n[.enginesApiKey],
                        text: model.secretBinding(config.credential),
                        showLabel: l10n[.actionShow],
                        hideLabel: l10n[.actionHide]
                    )
                    Button(l10n[.actionSave]) { model.saveSecret(config.credential) }
                }
                .task(id: config.credential) { model.loadSecret(config.credential) }
                if showsTestButton {
                    HStack {
                        Button(l10n[.enginesTest]) { model.testAnalysis(provider) }
                        if let result = model.testResult["analysis-" + provider.rawValue] {
                            Text(result).font(DS.Typography.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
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
            AnalysisProviderEditorBody(model: model, provider: provider)
                .padding(.vertical, DS.Space.s1)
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
