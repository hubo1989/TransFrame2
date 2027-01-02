import SwiftUI
import TFDesignSystem
import TFDomain
import TFLocalization
import TFWorkspaceUI

// MARK: - Prompts (TRN-13)

struct PromptsPage: View {
    @Bindable var model: EnginesModel
    @Environment(Localizer.self) private var l10n
    @State private var engine: EngineID = .openAICompatible
    @State private var scene: TranslationScene = .screenshot

    var body: some View {
        let key = PromptKey(engine: engine, scene: scene)
        Form {
            Section {
                Picker(l10n[.promptsEngine], selection: $engine) {
                    ForEach(model.descriptors.filter(\.isLanguageModel)) { descriptor in
                        Text(EngineNames.name(descriptor, localizer: l10n)).tag(descriptor.id)
                    }
                }
                Picker(l10n[.promptsScene], selection: $scene) {
                    ForEach(TranslationScene.allCases, id: \.self) { item in
                        Text(l10n.string(rawKey: "prompts.scene.\(item.rawValue)")).tag(item)
                    }
                }
            }
            Section {
                TextEditor(text: Binding(
                    get: { model.settings.prompts.template(for: engine, scene: scene) },
                    set: { model.settings.prompts.custom[key] = $0 }
                ))
                .font(DS.Typography.mono)
                .scrollContentBackground(.hidden)
                .padding(DS.Space.s2)
                .frame(minHeight: DS.Size.settingsPromptMinHeight)
                .background(DS.Palette.surfaceControl, in: .rect(cornerRadius: DS.Radius.m))
                .overlay(RoundedRectangle(cornerRadius: DS.Radius.m).strokeBorder(DS.Palette.separator, lineWidth: 1))
                SettingsWrapLayout(spacing: DS.Space.s1, lineSpacing: DS.Space.s1) {
                    ForEach(PromptSettings.variables, id: \.self) { variable in
                        Button(variable) {
                            model.settings.prompts.custom[key, default: PromptSettings.defaultTemplate] += " " + variable
                        }
                        .controlSize(.small)
                    }
                }
                SettingsActionRow {
                    Button(l10n[.promptsReset]) { model.settings.prompts.custom[key] = nil }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - AI (AI-05…AI-08)

struct AIPage: View {
    @Bindable var model: EnginesModel
    @Environment(Localizer.self) private var l10n

    var body: some View {
        let s = model.bindings
        Form {
            Section {
                Picker(l10n[.aiEngine], selection: s.ai.generationEngine) {
                    Text(l10n[.aiAutomatic]).tag(AIEngineChoice.automatic)
                    ForEach(model.generators) { descriptor in
                        Text(EngineNames.name(descriptor, localizer: l10n)).tag(AIEngineChoice.engine(descriptor.id))
                    }
                }
                if model.generators.isEmpty {
                    HStack(spacing: DS.Space.s2) {
                        StatusDot(.warn, label: l10n[.aiUnavailable])
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button(l10n[.actionOpenSettings]) { model.deps.router.route(.openSettings(.engines)) }
                            .fixedSize()
                    }
                }
                Picker(l10n[.aiTone], selection: s.ai.defaultTone) {
                    Text(l10n[.aiToneNone]).tag(ToneStyle?.none)
                    ForEach(ToneStyle.allCases, id: \.self) { tone in
                        Text(l10n.string(rawKey: "tone.\(tone.rawValue)")).tag(ToneStyle?.some(tone))
                    }
                }
                .disabled(model.generators.isEmpty)
            }
            Section {
                Toggle(l10n[.aiAutoNaming], isOn: s.ai.autoNaming)
                Toggle(l10n[.aiAutoNamingCloud], isOn: s.ai.autoNamingAllowsCloud).disabled(!model.settings.ai.autoNaming)
                Toggle(l10n[.aiSemanticSearch], isOn: s.ai.semanticSearch)
                Toggle(l10n[.aiStructured], isOn: s.ai.structuredRecognition)
            }
        }
        .formStyle(.grouped)
        .task { await model.load() }
    }
}

// MARK: - Glossary (AI-04)

struct GlossaryPage: View {
    @Bindable var model: EnginesModel
    @Environment(Localizer.self) private var l10n
    @State private var source = ""
    @State private var target = ""
    @State private var language: LanguageCode = .simplifiedChinese

    var body: some View {
        Form {
            Section(l10n[.glossaryAdd]) {
                SettingsTextFieldRow(l10n[.glossarySource], text: $source)
                SettingsTextFieldRow(l10n[.glossaryTarget], text: $target)
                Picker(l10n[.settingsLanguagesTarget], selection: $language) {
                    ForEach(TranslationLanguages.all, id: \.self) { Text(l10n.languageName($0.bcp47)).tag($0) }
                }
                SettingsActionRow {
                    Button(l10n[.glossarySave]) {
                        model.saveGlossary(GlossaryEntry(source: source, target: target, to: language))
                        source = ""
                        target = ""
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(source.trimmingCharacters(in: .whitespaces).isEmpty || target.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            Section(l10n[.glossaryEntries]) {
                if model.glossaryEntries.isEmpty {
                    Text(l10n[.glossaryEmpty])
                        .font(DS.Typography.secondary)
                        .foregroundStyle(.secondary)
                }
                ForEach(model.glossaryEntries) { entry in
                    HStack(spacing: DS.Space.s2) {
                        Text(verbatim: entry.source)
                            .lineLimit(1)
                            .textSelection(.enabled)
                        Image(systemName: "arrow.right")
                            .font(DS.Typography.caption)
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                        Text(verbatim: entry.target)
                            .lineLimit(1)
                            .textSelection(.enabled)
                        Spacer(minLength: DS.Space.s2)
                        KeyCap(entry.to.bcp47)
                        IconButton(l10n[.actionDelete], systemImage: "trash", role: .destructive) {
                            model.removeGlossary(entry.id)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .task { await model.load() }
    }
}

// MARK: - Image hosting (N-08)

struct ImageHostPage: View {
    @Bindable var model: EnginesModel
    @Environment(Localizer.self) private var l10n

    private static let fields: [EngineID: [String]] = [
        .hostOSS: ["endpoint", "bucket", "accessKeyID", "domain", "pathPrefix"],
        .hostCOS: ["region", "bucket", "secretID", "domain", "pathPrefix"],
        .hostKodo: ["uploadHost", "bucket", "accessKey", "domain", "pathPrefix"],
    ]

    var body: some View {
        let current = model.settings
        Form {
            Section {
                Picker(
                    l10n[.imageHostProvider],
                    selection: Binding(get: { current.imageHost.provider }, set: { current.imageHost.provider = $0 })
                ) {
                    Text(l10n[.imageHostNone]).tag(EngineID?.none)
                    ForEach(ImageHostSettings.providers, id: \.self) { id in
                        Text(l10n.string(rawKey: "engine.name.\(id.raw)")).tag(EngineID?.some(id))
                    }
                }
            }
            if let provider = current.imageHost.provider {
                Section {
                    if provider == .hostPicGo {
                        SettingsTextFieldRow(
                            l10n[.enginesEndpoint],
                            text: Binding(
                                get: { current.imageHost.picgoEndpoint },
                                set: { current.imageHost.picgoEndpoint = $0 }
                            ),
                            monospaced: true
                        )
                    } else {
                        ForEach(Self.fields[provider] ?? [], id: \.self) { field in
                            SettingsTextFieldRow(
                                l10n.string(rawKey: "imageHost.field.\(field)"),
                                text: Binding(
                                    get: { current.imageHost.field(field, for: provider) },
                                    set: { current.imageHost.setField(field, $0, for: provider) }
                                ),
                                monospaced: true
                            )
                        }
                        SettingsSecretRow(
                            title: l10n[.imageHostSecret],
                            text: model.secretBinding(.imageHost(provider, "secret")),
                            showLabel: l10n[.actionShow],
                            hideLabel: l10n[.actionHide],
                            saveLabel: l10n[.actionSave]
                        ) {
                            model.saveSecret(.imageHost(provider, "secret"))
                        }
                        .task(id: provider) { model.loadSecret(.imageHost(provider, "secret")) }
                    }
                    SettingsActionRow(status: model.testResult["upload"]) {
                        Button(l10n[.imageHostTest]) { model.testUpload() }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}
