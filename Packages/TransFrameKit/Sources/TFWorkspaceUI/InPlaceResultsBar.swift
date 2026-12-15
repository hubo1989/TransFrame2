import SwiftUI
import TFDesignSystem
import TFDomain
import TFLocalization

/// Compact in-place results control bar attached directly to the capture or editor toolbar.
/// Lets users switch Recognition / Translation, toggle in-place overlay modes (below original / replace original / hide),
/// pick target language, copy results, and optionally expand the side list panel without fragmenting the image canvas.
public struct InPlaceResultsBar: View {
    @Bindable var model: ResultsModel
    let showsDrawer: Bool
    let onToggleDrawer: (() -> Void)?
    let onClose: () -> Void
    @Environment(Localizer.self) private var l10n

    public init(
        model: ResultsModel,
        showsDrawer: Bool = false,
        onToggleDrawer: (() -> Void)? = nil,
        onClose: @escaping () -> Void
    ) {
        self.model = model
        self.showsDrawer = showsDrawer
        self.onToggleDrawer = onToggleDrawer
        self.onClose = onClose
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s1) {
            mainRow
            if let error = model.error {
                let text = LocalizedErrorText(error, localizer: l10n)
                HStack(spacing: DS.Space.s2) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(DS.Palette.statusError)
                    Text(text.title).font(DS.Typography.caption).lineLimit(1)
                    Spacer(minLength: 0)
                    Button(l10n[.actionRetry]) {
                        model.tab == .translation ? model.translate(force: true) : model.recognize(force: true)
                    }
                    .controlSize(.small)
                    IconButton(l10n[.actionClose], systemImage: "xmark") { model.dismissError() }
                }
            }
            if !model.actions.isEmpty {
                SmartActionsRow(model: model)
            }
        }
    }

    private var mainRow: some View {
        HStack(spacing: DS.Space.s1) {
            if let stage = model.stage {
                ProgressView().controlSize(.small)
                Text(l10n.string(rawKey: "stage.\(stage.rawValue)"))
                    .font(DS.Typography.secondary)
                    .foregroundStyle(.secondary)
                Button(l10n[.actionCancel]) { model.cancel() }.controlSize(.small)
            } else {
                Picker(
                    l10n[.resultsTabs],
                    selection: Binding(get: { model.tab }, set: { model.selectTab($0) })
                ) {
                    Text(l10n[.resultsRecognition]).tag(ResultsTab.recognition)
                    Text(l10n[.resultsTranslation]).tag(ResultsTab.translation)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 120)

                if model.tab == .translation {
                    ToolbarDivider()
                    overlayControls
                    if model.showsOverlay && model.overflowCount > 0 {
                        overflowIndicator
                    }
                    targetLanguageMenu
                    compareEngineMenu
                }

                if let duration = model.recognitionDuration {
                    Text(ProvenanceFooter.formatDuration(duration, localizer: l10n))
                        .font(DS.Typography.micro)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, DS.Space.s1)
                }

                ToolbarDivider()
                copyMenu
                IconButton(l10n[.resultsRerun], systemImage: "arrow.clockwise") {
                    model.tab == .translation ? model.translate(force: true) : model.recognize(force: true)
                }
                .disabled(model.isRunning)

                if model.canExportMarkdown {
                    IconButton(l10n[.actionExportMarkdown], systemImage: "doc.richtext", detail: l10n[.actionExportMarkdownHint]) {
                        model.exportMarkdown()
                    }
                }
            }

            if let onToggleDrawer {
                IconButton(l10n[.resultsTabs], systemImage: "sidebar.right", isActive: showsDrawer, action: onToggleDrawer)
            }
            IconButton(l10n[.actionClose], systemImage: "xmark", action: onClose)
        }
    }

    @ViewBuilder
    private var overlayControls: some View {
        Menu {
            Toggle(l10n[.resultsShowOnImage], isOn: Binding(get: { model.showsOverlay }, set: { model.setShowsOverlay($0) }))
            Picker(
                l10n[.resultsOverlayMode],
                selection: Binding(
                    get: { model.session?.presentation.overlayMode ?? .belowOriginal },
                    set: { mode in
                        model.setOverlayMode(mode)
                        if !model.showsOverlay { model.setShowsOverlay(true) }
                    }
                )
            ) {
                Text(l10n[.overlayBelowOriginal]).tag(OverlayMode.belowOriginal)
                Text(l10n[.overlayReplaceOriginal]).tag(OverlayMode.replaceOriginal)
            }
        } label: {
            Label(overlayLabel, systemImage: model.showsOverlay ? "rectangle.on.rectangle.fill" : "rectangle.on.rectangle")
                .font(DS.Typography.caption)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .hoverHint(l10n[.resultsDisplay])
    }

    private var overflowIndicator: some View {
        Button {
            if !showsDrawer { onToggleDrawer?() }
        } label: {
            HStack(spacing: DS.Space.s1) {
                Image(systemName: "exclamationmark.circle.fill")
                    .foregroundStyle(DS.Palette.statusWarn)
                Text(l10n.string(.resultsOverflowHint, model.overflowCount))
                    .font(DS.Typography.micro)
                    .foregroundStyle(DS.Palette.secondary)
            }
            .padding(.horizontal, DS.Space.s1)
        }
        .buttonStyle(.plain)
        .hoverHint(l10n[.resultsOverflowTooltip])
    }

    private var overlayLabel: String {
        guard model.showsOverlay else { return l10n[.resultsDisplay] }
        let mode = model.session?.presentation.overlayMode ?? .belowOriginal
        return mode == .belowOriginal ? l10n[.overlayBelowOriginal] : l10n[.overlayReplaceOriginal]
    }

    private var targetLanguageMenu: some View {
        Menu {
            ForEach(TranslationLanguages.all, id: \.self) { code in
                Button(l10n.languageName(code.bcp47)) { model.translate(target: code) }
            }
        } label: {
            Label(l10n[.resultsTarget], systemImage: "globe").labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .hoverHint(l10n[.resultsTarget])
    }

    @ViewBuilder
    private var compareEngineMenu: some View {
        if let outcome = model.session?.translation, outcome.results.count > 1 || outcome.routing.isCompare {
            Menu {
                ForEach(outcome.results) { result in
                    Button {
                        model.selectEngine(result.id)
                    } label: {
                        let name = EngineNames.name(result.id, localizer: l10n, instances: model.services.settings.engines.compatibleInstances)
                        if outcome.effective == result.id {
                            Label(name, systemImage: "checkmark")
                        } else {
                            Text(name)
                        }
                    }
                    .disabled(!result.succeeded)
                }
            } label: {
                Image(systemName: "arrow.left.arrow.right")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
    }

    private var copyMenu: some View {
        Menu {
            Button(l10n[.resultsCopyAll]) { model.copy(.all) }
            Button(l10n[.resultsCopySource]) { model.copy(.source) }
            Button(l10n[.resultsCopyTranslation]) { model.copy(.translation) }.disabled(model.session?.translation == nil)
        } label: {
            Label(l10n[.resultsCopy], systemImage: "doc.on.doc").labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .hoverHint(l10n[.resultsCopy])
    }
}
