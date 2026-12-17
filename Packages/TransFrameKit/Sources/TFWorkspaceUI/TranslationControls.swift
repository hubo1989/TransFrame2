import SwiftUI
import TFDesignSystem
import TFDomain
import TFLocalization

/// Multi-select source language menu shared by in-place results bar, results drawer, and text translation popup.
public struct SourceLanguagesMenu: View {
    public let selected: [LanguageCode]
    public let onSet: ([LanguageCode]) -> Void
    public let onToggle: (LanguageCode) -> Void
    @Environment(Localizer.self) private var l10n

    public init(
        selected: [LanguageCode],
        onSet: @escaping ([LanguageCode]) -> Void,
        onToggle: @escaping (LanguageCode) -> Void
    ) {
        self.selected = selected
        self.onSet = onSet
        self.onToggle = onToggle
    }

    public var body: some View {
        Menu {
            Toggle(l10n[.languageAuto], isOn: Binding(
                get: { selected.isEmpty },
                set: { if $0 { onSet([]) } }
            ))
            Divider()
            ForEach(TranslationLanguages.all, id: \.self) { code in
                Toggle(l10n.languageName(code.bcp47), isOn: Binding(
                    get: { selected.contains(code) },
                    set: { _ in onToggle(code) }
                ))
            }
        } label: {
            Text(summaryLabel)
                .font(DS.Typography.caption)
                .lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .hoverHint(l10n[.resultsSource], detail: detailHint)
    }

    private var summaryLabel: String {
        switch selected.count {
        case 0:
            return l10n[.languageAuto]
        case 1:
            return l10n.languageName(selected[0].bcp47)
        default:
            return "\(l10n.languageName(selected[0].bcp47)) +\(selected.count - 1)"
        }
    }

    private var detailHint: String? {
        guard selected.count > 1 else { return nil }
        return selected.map { l10n.languageName($0.bcp47) }.joined(separator: ", ")
    }
}

/// Target language menu showing the currently selected target language with a checkmark.
public struct TargetLanguageMenu: View {
    public let selected: LanguageCode
    public let onSelect: (LanguageCode) -> Void
    @Environment(Localizer.self) private var l10n

    public init(selected: LanguageCode, onSelect: @escaping (LanguageCode) -> Void) {
        self.selected = selected
        self.onSelect = onSelect
    }

    public var body: some View {
        Menu {
            ForEach(TranslationLanguages.all, id: \.self) { code in
                Toggle(l10n.languageName(code.bcp47), isOn: Binding(
                    get: { selected.isSameLanguage(as: code) },
                    set: { if $0 { onSelect(code) } }
                ))
            }
        } label: {
            Text(l10n.languageName(selected.bcp47))
                .font(DS.Typography.caption)
                .lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .hoverHint(l10n[.resultsTarget])
    }
}

/// Translation engine menu listing Default (configured routing) plus all enabled translation engines.
public struct TranslationEngineMenu: View {
    public let engines: [EngineID]
    public let selected: EngineID?
    public let effective: EngineID?
    public let instances: [CompatibleInstance]
    public let onSelect: (EngineID?) -> Void
    @Environment(Localizer.self) private var l10n

    public init(
        engines: [EngineID],
        selected: EngineID?,
        effective: EngineID?,
        instances: [CompatibleInstance],
        onSelect: @escaping (EngineID?) -> Void
    ) {
        self.engines = engines
        self.selected = selected
        self.effective = effective
        self.instances = instances
        self.onSelect = onSelect
    }

    public var body: some View {
        Menu {
            Toggle(l10n[.resultsEngineDefault], isOn: Binding(
                get: { selected == nil },
                set: { if $0 { onSelect(nil) } }
            ))
            if !engines.isEmpty {
                Divider()
                ForEach(engines, id: \.self) { id in
                    Toggle(EngineNames.name(id, localizer: l10n, instances: instances), isOn: Binding(
                        get: { selected == id },
                        set: { if $0 { onSelect(id) } }
                    ))
                }
            }
        } label: {
            Label(activeLabel, systemImage: "cpu")
                .font(DS.Typography.caption)
                .lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .hoverHint(l10n[.resultsEngine])
    }

    private var activeLabel: String {
        if let id = selected ?? effective {
            return EngineNames.name(id, localizer: l10n, instances: instances)
        }
        return l10n[.resultsEngineDefault]
    }
}

/// Compact language-direction pair: `[Source (multi-select)] → [Target]`.
public struct LanguageDirectionControl: View {
    public let sourceLanguages: [LanguageCode]
    public let targetLanguage: LanguageCode
    public let onSetSources: ([LanguageCode]) -> Void
    public let onToggleSource: (LanguageCode) -> Void
    public let onSelectTarget: (LanguageCode) -> Void

    public init(
        sourceLanguages: [LanguageCode],
        targetLanguage: LanguageCode,
        onSetSources: @escaping ([LanguageCode]) -> Void,
        onToggleSource: @escaping (LanguageCode) -> Void,
        onSelectTarget: @escaping (LanguageCode) -> Void
    ) {
        self.sourceLanguages = sourceLanguages
        self.targetLanguage = targetLanguage
        self.onSetSources = onSetSources
        self.onToggleSource = onToggleSource
        self.onSelectTarget = onSelectTarget
    }

    public var body: some View {
        HStack(spacing: DS.Space.s1 / 2) {
            SourceLanguagesMenu(selected: sourceLanguages, onSet: onSetSources, onToggle: onToggleSource)
            Image(systemName: "arrow.right")
                .font(DS.Typography.micro)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TargetLanguageMenu(selected: targetLanguage, onSelect: onSelectTarget)
        }
    }
}
