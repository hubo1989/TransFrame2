import SwiftUI
import TFDesignSystem
import TFDomain
import TFLocalization
import TFWorkspaceUI

// MARK: - Engines (SET-05, SET-09, TRN-03…TRN-12, OCR-06/07/14, N-11)

struct EnginesPage: View {
    @Bindable var model: EnginesModel
    @Environment(Localizer.self) private var l10n

    var body: some View {
        let s = model.bindings
        let current = model.settings
        Form {
            if model.locked {
                Section {
                    HStack(spacing: DS.Space.s2) {
                        Label(l10n[.enginesLocked], systemImage: "lock.fill")
                        Spacer()
                        Button(l10n[.enginesUnlock]) { Task { await model.unlock() } }
                            .fixedSize()
                    }
                }
            }
            routingSection(s: s, current: current)
            Section {
                ForEach(model.descriptors) { descriptor in
                    EngineCard(model: model, descriptor: descriptor)
                }
                Button(l10n[.enginesAddInstance], systemImage: "plus") { model.addInstance() }
                    .disabled(current.engines.compatibleInstances.count >= CompatibleInstance.maximumCount)
            } header: {
                HStack {
                    Text(l10n[.enginesTranslation])
                    Spacer()
                    Button(l10n[.enginesRefresh]) { Task { await model.refreshHealth(force: true) } }
                        .controlSize(.small)
                        .fixedSize()
                }
            }
            recognitionSections(s: s, current: current)
        }
        .formStyle(.grouped)
        .task { await model.load() }
    }

    private func routingSection(s: SettingsBindings, current: any SettingsProviding) -> some View {
        Section {
            Picker(l10n[.enginesMode], selection: s.engines.mode) {
                Text(l10n[.enginesModeOrdered]).tag(TranslationMode.ordered)
                Text(l10n[.enginesModeCompare]).tag(TranslationMode.compare)
            }
            .pickerStyle(.segmented)
            if current.engines.mode == .ordered {
                ForEach(Array(current.engines.orderedChain.enumerated()), id: \.element) { index, id in
                    HStack(spacing: DS.Space.s2) {
                        Text(verbatim: "\(index + 1).")
                            .font(DS.Typography.mono)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .frame(width: DS.Size.settingsListIndex, alignment: .trailing)
                        Text(EngineNames.name(id, localizer: l10n, instances: current.engines.compatibleInstances))
                        Spacer()
                        HStack(spacing: DS.Space.s1) {
                            IconButton(l10n[.enginesMoveUp], systemImage: "chevron.up") { model.moveInChain(id, by: -1) }
                                .disabled(index == 0)
                            IconButton(l10n[.enginesMoveDown], systemImage: "chevron.down") { model.moveInChain(id, by: 1) }
                                .disabled(index == current.engines.orderedChain.count - 1)
                            IconButton(l10n[.enginesRemove], systemImage: "minus.circle") { model.toggleInChain(id) }
                                .disabled(current.engines.orderedChain.count == 1)
                        }
                    }
                }
                HStack {
                    Menu(l10n[.enginesAddToChain]) {
                        ForEach(model.descriptors.filter { !current.engines.orderedChain.contains($0.id) }) { d in
                            Button(EngineNames.name(d, localizer: l10n)) { model.toggleInChain(d.id) }
                        }
                    }
                    .fixedSize()
                    .disabled(current.engines.orderedChain.count >= EngineRouting.maxOrdered)
                    Spacer()
                }
            } else {
                ForEach(model.descriptors) { d in
                    Toggle(EngineNames.name(d, localizer: l10n), isOn: Binding(
                        get: { current.engines.compareGroup.contains(d.id) },
                        set: { _ in model.toggleInCompare(d.id) }
                    ))
                }
            }
        } header: {
            Text(l10n[.enginesRouting])
        } footer: {
            if current.engines.mode == .compare {
                Text(l10n[.enginesCompareHint])
                    .font(DS.Typography.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func recognitionSections(s: SettingsBindings, current: any SettingsProviding) -> some View {
        Section(l10n[.enginesRecognition]) {
            Picker(l10n[.enginesOcrEngine], selection: s.recognition.ocrEngine) {
                Text(l10n.string(rawKey: "engine.name.vision.text")).tag(EngineID.visionText)
                Text(l10n.string(rawKey: "engine.name.paddle.local")).tag(EngineID.paddleLocal)
                Text(l10n.string(rawKey: "engine.name.paddle.cloud")).tag(EngineID.paddleCloud)
            }
            .onChange(of: current.recognition.ocrEngine) { _, newValue in
                if newValue == .paddleLocal { model.ensurePaddleModelsIfNeeded() }
            }
            Picker(l10n[.enginesAnalysisProvider], selection: s.recognition.analysisProvider) {
                ForEach(AnalysisProvider.allCases, id: \.self) { provider in
                    Text(l10n.string(rawKey: "analysis.\(provider.rawValue)")).tag(provider)
                }
            }
            .onChange(of: current.recognition.analysisProvider) { _, newValue in
                if newValue == .paddle { model.ensurePaddleModelsIfNeeded() }
            }
            SettingsActionRow(status: model.testResult["analysis"]) {
                Button(l10n[.enginesTest]) { model.testAnalysis() }
            }
        }
        Section(l10n[.enginesAnalysisModels]) {
            ForEach(AnalysisProvider.languageModels, id: \.self) { provider in
                AnalysisProviderCard(model: model, provider: provider)
            }
        }
        PaddleSettingsSection(model: model)
    }
}

private struct EngineCard: View {
    @Bindable var model: EnginesModel
    let descriptor: EngineDescriptor
    @Environment(Localizer.self) private var l10n
    @State private var expanded = false

    var body: some View {
        let id = descriptor.id
        let config = model.config(id)
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: DS.Space.s3) {
                cardRows(id: id, config: config)
            }
            .padding(.top, DS.Space.s2)
            .padding(.bottom, DS.Space.s1)
        } label: {
            HStack {
                Text(EngineNames.name(descriptor, localizer: l10n))
                Spacer()
                HealthDot(health: model.health[id])
            }
        }
        .onChange(of: expanded) { _, isOpen in
            // Load the model list as soon as a language-model card opens.
            if isOpen, descriptor.isLanguageModel {
                model.fetchModelsIfNeeded(descriptor.id)
            }
        }
    }

    @ViewBuilder
    private func cardRows(id: EngineID, config: EngineConfig) -> some View {
        Toggle(l10n[.enginesEnabled], isOn: Binding(get: { config.isEnabled }, set: { v in model.update(id) { $0.isEnabled = v } }))
        if let uuid = id.compatibleInstanceID, let instance = model.settings.engines.compatibleInstances.first(where: { $0.id == uuid }) {
            SettingsTextFieldRow(
                l10n[.enginesInstanceNameLabel],
                text: Binding(
                    get: { instance.name },
                    set: { name in
                        if let index = model.settings.engines.compatibleInstances.firstIndex(where: { $0.id == uuid }) {
                            model.settings.engines.compatibleInstances[index].name = name
                        }
                    }
                )
            )
        }
        if id == .openAICompatible {
            Picker(l10n[.enginesPreset], selection: Binding(
                get: { config.preset ?? .custom },
                set: { preset in model.update(id) { $0.preset = preset; if preset != .custom { $0.endpoint = preset.defaultEndpoint } } }
            )) {
                Text(verbatim: "OpenAI").tag(OpenAIPreset.openAI)
                Text(verbatim: "Ollama").tag(OpenAIPreset.ollama)
                Text(l10n[.enginesPresetCustom]).tag(OpenAIPreset.custom)
            }
        }
        if descriptor.requirements.needsEndpoint || id == .deepl || id == .google || id == .baidu {
            SettingsTextFieldRow(
                l10n[.enginesEndpoint],
                text: Binding(get: { config.endpoint }, set: { v in model.update(id) { $0.endpoint = v } }),
                monospaced: true
            )
        }
        if descriptor.isLanguageModel {
            modelRows(id: id, config: config)
        }
        if id == .baidu {
            SettingsTextFieldRow(
                l10n[.enginesAppId],
                text: Binding(get: { config.options["appID"] ?? "" }, set: { v in model.update(id) { $0.options["appID"] = v } }),
                monospaced: true
            )
        }
        if descriptor.requirements.needsCredential || id == .mtran || descriptor.isLanguageModel {
            SettingsSecretRow(
                title: l10n[.enginesApiKey],
                text: model.secretBinding(.engine(id)),
                showLabel: l10n[.actionShow],
                hideLabel: l10n[.actionHide],
                saveLabel: l10n[.actionSave]
            ) {
                model.saveSecret(.engine(id))
            }
            .task(id: id) { model.loadSecret(.engine(id)) }
        }
        if descriptor.isLanguageModel, let names = model.models[id], !names.isEmpty {
            SpeedTestSection(model: model, id: id, names: names, current: config.model)
        }
        SettingsActionRow(status: model.testResult[id.raw]) {
            if let uuid = id.compatibleInstanceID {
                Button(l10n[.enginesRemoveInstance], role: .destructive) { model.removeInstance(uuid) }
                    .fixedSize()
            }
        } trailing: {
            Button(l10n[.enginesTest]) { model.test(id) }
        }
    }

    @ViewBuilder
    private func modelRows(id: EngineID, config: EngineConfig) -> some View {
        SettingsModelPickerRow(
            config: ModelPickerConfig(
                title: l10n[.enginesModel],
                selection: config.model,
                remoteModels: model.models[id],
                suggestedModels: EnginesModel.suggestedModels(for: id, config: config),
                defaultModel: nil,
                isLoading: model.fetchingModels.contains(id),
                statusMessage: model.testResult["models-" + id.raw]
            ),
            onSelect: { model.useModel($0, for: id) },
            onOpen: { model.fetchModelsIfNeeded(id) },
            onRefresh: { model.fetchModels(id, endpoint: config.endpoint, credential: .engine(id)) }
        )
        if id != .claude, id != .gemini {
            Picker(l10n[.enginesApiMode], selection: Binding(get: { config.apiMode }, set: { v in model.update(id) { $0.apiMode = v } })) {
                Text(verbatim: "Chat Completions").tag(OpenAIAPIMode.chat)
                Text(verbatim: "Responses").tag(OpenAIAPIMode.responses)
            }
        }
    }
}

/// Measures every candidate model with the same three-sentence translation and lists them fastest first.
private struct SpeedTestSection: View {
    @Bindable var model: EnginesModel
    let id: EngineID
    let names: [String]
    let current: String
    @Environment(Localizer.self) private var l10n
    @State private var filter = ""

    static let cap = 30

    private var matching: [String] {
        let query = filter.trimmingCharacters(in: .whitespaces)
        return query.isEmpty ? names : names.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        let candidates = Array(matching.prefix(Self.cap))
        let ranked = ModelSpeedResult.ranked(model.speedResults[id] ?? [])
        let fastest = ranked.first { $0.duration != nil }?.model
        VStack(alignment: .leading, spacing: DS.Space.s2) {
            HStack(spacing: DS.Space.s2) {
                Text(l10n[.enginesSpeedTest]).font(DS.Typography.section)
                Spacer()
                TextField(l10n[.enginesSpeedFilter], text: $filter, prompt: Text(l10n[.enginesSpeedFilter]))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.leading)
                    .accessibilityLabel(l10n[.enginesSpeedFilter])
                    .frame(width: DS.Size.settingsCompactField)
                    .disabled(model.isSpeedTesting(id))
                if model.isSpeedTesting(id) {
                    ProgressView().controlSize(.small)
                    if let progress = model.speedProgress[id] {
                        Text(l10n.string(.enginesSpeedProgress, progress.done, progress.total))
                            .font(DS.Typography.caption)
                            .monospacedDigit()
                    }
                    Button(l10n[.actionCancel]) { model.cancelSpeedTest(id) }
                        .fixedSize()
                } else {
                    Button(l10n.string(.enginesSpeedRun, candidates.count)) { model.runSpeedTest(id, models: candidates) }
                        .fixedSize()
                        .disabled(candidates.isEmpty)
                }
            }
            Text(l10n[.enginesSpeedHint]).font(DS.Typography.caption).foregroundStyle(.secondary)
            if matching.count > Self.cap {
                Text(l10n.string(.enginesSpeedCapped, Self.cap)).font(DS.Typography.caption).foregroundStyle(.secondary)
            }
            ForEach(ranked) { result in
                SpeedRow(result: result, isFastest: result.model == fastest, isCurrent: result.model == current) {
                    model.useModel(result.model, for: id)
                }
            }
        }
    }
}

private struct SpeedRow: View {
    let result: ModelSpeedResult
    let isFastest: Bool
    let isCurrent: Bool
    let use: () -> Void
    @Environment(Localizer.self) private var l10n

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.s2) {
            Image(systemName: isFastest ? "bolt.fill" : (result.duration == nil ? "xmark.circle" : "circle"))
                .foregroundStyle(isFastest ? DS.Palette.accent : .secondary)
                .frame(width: DS.Size.settingsStatusIcon)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: result.model).font(DS.Typography.mono).lineLimit(1)
                if case .success(_, let sample) = result.outcome {
                    Text(verbatim: sample).font(DS.Typography.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            Text(detail)
                .font(DS.Typography.caption)
                .monospacedDigit()
                .foregroundStyle(result.duration == nil ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.tail)
            if isCurrent {
                Text(l10n[.enginesSpeedCurrent])
                    .font(DS.Typography.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            } else {
                Button(l10n[.enginesSpeedUse], action: use)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(result.duration == nil)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var detail: String {
        switch result.outcome {
        case .success(let duration, _):
            let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
            return (isFastest ? l10n[.enginesSpeedFastest] + " · " : "") + l10n.string(.enginesSpeedSeconds, seconds)
        case .failure(let error):
            return LocalizedErrorText(error, localizer: l10n).title
        }
    }
}

struct HealthDot: View {
    let health: EngineHealth?
    @Environment(Localizer.self) private var l10n

    var body: some View {
        switch health {
        case .available?: StatusDot(.ok, label: l10n[.healthAvailable])
        case .failing(let reason)?: StatusDot(.error, label: l10n[.healthFailing], detail: l10n.string(rawKey: "error.\(reason).title"))
        case .unconfigured?: StatusDot(.warn, label: l10n[.healthUnconfigured])
        case .checking?: StatusDot(.busy, label: l10n[.healthChecking])
        case .unverified?, nil: StatusDot(.neutral, label: l10n[.healthUnverified])
        }
    }
}
