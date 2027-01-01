import SwiftUI
import TFDesignSystem
import TFDomain
import TFLocalization

// MARK: - Loopback-only local model endpoint

struct LocalLoopbackEndpointField: View {
    @Bindable var model: EnginesModel
    @Environment(Localizer.self) private var l10n
    @State private var portText = ""
    @State private var pathText = ""
    @State private var lastAppliedPort = ""
    @State private var lastAppliedPath = ""
    @State private var isValid = true
    @State private var syncedEndpoint = ""

    private var storedEndpoint: String {
        model.settings.recognition.config(for: .local)?.endpoint ?? ""
    }

    private var previewURL: String? {
        guard let port = Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return LocalLoopbackEndpoint.make(port: port, path: pathText)?.urlString
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s1) {
            HStack(spacing: DS.Space.s1) {
                Text(verbatim: "http://127.0.0.1:")
                    .font(DS.Typography.mono)
                    .foregroundStyle(.secondary)
                TextField(l10n[.enginesLocalPort], text: $portText)
                    .textFieldStyle(.roundedBorder)
                    .font(DS.Typography.mono)
                    .frame(width: 78)
                    .onChange(of: portText) { _, _ in applyIfValid() }
                TextField(l10n[.enginesLocalPath], text: $pathText)
                    .textFieldStyle(.roundedBorder)
                    .font(DS.Typography.mono)
                    .onChange(of: pathText) { _, _ in applyIfValid() }
            }
            if isValid, let previewURL {
                Text(verbatim: previewURL).font(DS.Typography.monoCaption).foregroundStyle(.secondary)
                Text(l10n[.enginesLocalLoopbackNote]).font(DS.Typography.caption).foregroundStyle(.secondary)
            } else {
                Text(l10n[.enginesLocalLoopbackInvalid]).font(DS.Typography.caption).foregroundStyle(.secondary)
            }
        }
        .onAppear { syncFromSettings(force: true) }
        .onChange(of: storedEndpoint) { _, _ in syncFromSettings(force: false) }
    }

    private func syncFromSettings(force: Bool) {
        let current = storedEndpoint
        guard force || current != syncedEndpoint else { return }
        syncedEndpoint = current
        let parts = LocalLoopbackEndpoint.componentsForEditing(current)
        lastAppliedPort = parts.portText
        lastAppliedPath = parts.pathText
        portText = parts.portText
        pathText = parts.pathText
        isValid = LocalLoopbackEndpoint.parse(current) != nil
    }

    private func applyIfValid() {
        guard portText != lastAppliedPort || pathText != lastAppliedPath else { return }
        lastAppliedPort = portText
        lastAppliedPath = pathText
        let valid = model.updateLocalAnalysisEndpoint(portText: portText, pathText: pathText)
        isValid = valid
        if valid { syncedEndpoint = storedEndpoint }
    }
}

// MARK: - Privacy (ADR-0010)

struct PrivacyPage: View {
    @Bindable var model: SettingsViewModel

    var body: some View {
        Form {
            PrivacyGuardSection(model: model)
            SmartMosaicSection(model: model, engines: model.engines)
        }
        .formStyle(.grouped)
        .task { await model.engines.load() }
    }
}

private struct PrivacyGuardSection: View {
    @Bindable var model: SettingsViewModel
    @Environment(Localizer.self) private var l10n

    var body: some View {
        let s = model.bindings
        let current = model.settings
        Section {
            Toggle(l10n[.privacyGuardEnabled], isOn: s.privacy.guardEnabled)
            Text(l10n[.privacyGuardNote]).font(DS.Typography.caption).foregroundStyle(.secondary)
        }
        Section(l10n[.privacyCategories]) {
            ForEach(SensitiveCategory.allCases, id: \.self) { category in
                Toggle(l10n.string(rawKey: "sensitive.\(category.rawValue)"), isOn: Binding(
                    get: { current.privacy.redactedCategories.contains(category) },
                    set: { on in
                        if on {
                            current.privacy.redactedCategories.insert(category)
                        } else {
                            current.privacy.redactedCategories.remove(category)
                        }
                    }
                ))
            }
            LabeledSlider(
                title: l10n[.privacyThreshold],
                value: Binding(get: { current.privacy.confidenceThreshold * 100 }, set: { current.privacy.confidenceThreshold = $0 / 100 }),
                range: 50...99, step: 1)
            Toggle(l10n[.privacyLocalNetwork], isOn: s.privacy.guardLocalNetwork)
            Toggle(l10n[.privacySendContext], isOn: s.privacy.sendContext)
        }
    }
}

private struct SmartMosaicSection: View {
    @Bindable var model: SettingsViewModel
    @Bindable var engines: EnginesModel
    @Environment(Localizer.self) private var l10n
    @State private var categoriesExpanded = false

    var body: some View {
        let s = model.bindings
        let current = model.settings
        Section(l10n[.privacySmartMosaicSection]) {
            DisclosureGroup(isExpanded: $categoriesExpanded) {
                ForEach(SensitiveCategory.allCases, id: \.self) { category in
                    Toggle(l10n.string(rawKey: "sensitive.\(category.rawValue)"), isOn: Binding(
                        get: { current.privacy.smartMosaicCategories.contains(category) },
                        set: { on in
                            if on {
                                current.privacy.smartMosaicCategories.insert(category)
                            } else {
                                current.privacy.smartMosaicCategories.remove(category)
                            }
                        }
                    ))
                }
                Button(l10n[.privacySmartMosaicSelectAll]) {
                    current.privacy.smartMosaicCategories = SensitiveCategory.defaultSmartMosaic
                }
                .disabled(current.privacy.smartMosaicCategories == SensitiveCategory.defaultSmartMosaic)
            } label: {
                HStack {
                    Text(l10n[.privacySmartMosaicCategories])
                    Spacer()
                    Text(l10n.string(
                        .privacySmartMosaicCategoriesCount,
                        current.privacy.smartMosaicCategories.count,
                        SensitiveCategory.allCases.count
                    ))
                    .font(DS.Typography.caption)
                    .foregroundStyle(.secondary)
                }
            }
            Toggle(l10n[.privacyCloudDetection], isOn: s.privacy.cloudEnhancedDetection)
            if current.privacy.cloudEnhancedDetection {
                PrivacyModelConfigRows(model: model, engines: engines)
            }
        }
    }
}

private struct PrivacyModelConfigRows: View {
    @Bindable var model: SettingsViewModel
    @Bindable var engines: EnginesModel
    @Environment(Localizer.self) private var l10n
    @State private var connectionExpanded = false

    var body: some View {
        let s = model.bindings
        let resolved = engines.resolvedPrivacyModel
        Picker(l10n[.privacyModelProvider], selection: s.privacy.enhancedDetectionProvider) {
            ForEach(PrivacyDetectionProvider.allCases, id: \.self) { choice in
                if let provider = choice.analysisProvider {
                    Text(l10n.string(rawKey: "analysis.\(provider.rawValue)")).tag(choice)
                } else {
                    Text(l10n[.privacyModelProviderFollowAnalysis]).tag(choice)
                }
            }
        }
        .task(id: resolved?.credential) {
            if let credential = resolved?.credential { engines.loadSecret(credential) }
        }
        Text(l10n[.privacyModelReuseNote]).font(DS.Typography.caption).foregroundStyle(.secondary)
        if let resolved {
            if resolved.provider == .local {
                LocalLoopbackEndpointField(model: engines)
            }
            if !resolved.isEndpointValid {
                Label(l10n[.privacyModelEndpointInvalid], systemImage: "exclamationmark.triangle")
                    .font(DS.Typography.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text(l10n.string(.privacyModelActive, resolved.model, localityLabel(resolved.locality)))
                    .font(DS.Typography.caption)
                    .foregroundStyle(.secondary)
            }
            if resolved.provider != .local {
                DisclosureGroup(l10n[.privacyModelConnection], isExpanded: $connectionExpanded) {
                    AnalysisProviderEditorBody(model: engines, provider: resolved.provider, showsModelField: false, showsTestButton: false)
                        .padding(.vertical, DS.Space.s1)
                }
                .onAppear { syncConnectionExpansion(for: resolved) }
                .onChange(of: resolved.provider) { _, _ in syncConnectionExpansion(for: resolved) }
                .onChange(of: resolved.isEndpointValid) { _, _ in syncConnectionExpansion(for: resolved) }
                .onChange(of: engines.isPrivacyCredentialMissing(for: resolved)) { _, missing in
                    if missing { connectionExpanded = true }
                }
            }
            HStack {
                TextField(l10n[.privacyModelOverride], text: s.privacy.enhancedDetectionModelOverride)
                    .textFieldStyle(.roundedBorder)
                    .font(DS.Typography.mono)
                IconButton(l10n[.enginesFetchModelsAction], systemImage: "arrow.clockwise") {
                    engines.fetchAnalysisModels(resolved.provider)
                }
                if let names = engines.analysisModels[resolved.provider], !names.isEmpty {
                    Menu(l10n[.enginesModelsChoose]) {
                        ForEach(names, id: \.self) { name in
                            Button(name) { model.settings.privacy.enhancedDetectionModelOverride = name }
                        }
                    }
                    .fixedSize()
                }
                if !model.settings.privacy.enhancedDetectionModelOverride.isEmpty {
                    Button(l10n[.privacyModelOverrideClear]) {
                        model.settings.privacy.enhancedDetectionModelOverride = ""
                    }
                }
            }
            if let message = engines.testResult["analysisModels-" + resolved.provider.rawValue] {
                Text(message).font(DS.Typography.caption).foregroundStyle(.secondary)
            }
            if engines.isPrivacyCredentialMissing(for: resolved) {
                HStack {
                    Label(l10n[.privacyModelMissingKey], systemImage: "key")
                        .font(DS.Typography.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button(l10n[.actionOpenSettings]) { model.deps.router.route(.openSettings(.engines)) }
                }
            }
            HStack {
                Button(l10n[.privacyTestDetection]) { engines.testPrivacyDetection() }
                if let result = engines.testResult["privacyDetection"] {
                    Text(result).font(DS.Typography.caption).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        } else {
            HStack {
                Label(l10n[.privacyModelFollowUnavailable], systemImage: "exclamationmark.triangle")
                    .font(DS.Typography.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(l10n[.actionOpenSettings]) { model.deps.router.route(.openSettings(.engines)) }
            }
        }
    }

    private func syncConnectionExpansion(for resolved: ResolvedPrivacyModel) {
        if !resolved.isEndpointValid || engines.isPrivacyCredentialMissing(for: resolved) {
            connectionExpanded = true
        }
    }

    private func localityLabel(_ locality: EngineLocality) -> String {
        switch locality {
        case .onDevice: l10n[.privacyLocalityOnDevice]
        case .localNetwork: l10n[.privacyLocalityLocalNetwork]
        case .cloud: l10n[.privacyLocalityCloud]
        }
    }
}
