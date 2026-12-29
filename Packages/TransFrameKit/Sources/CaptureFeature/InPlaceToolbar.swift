import AppKit
import Observation
import SwiftUI
import TFDesignSystem
import TFDomain
import TFLocalization
import TFWorkspaceUI

@MainActor
@Observable
final class ToolbarModel {
    var editor: AnnotationEditor?
    var observer: DocumentObserver?
    var results: ResultsModel?
    var showsDrawer = false
    var beautify = false
    /// Smart mosaic is scanning (its button stays highlighted).
    var scanning = false
    var uploadEnabled = false
    var pipelineEnabled = false
    var markdownExportEnabled = false
    var scrollEnabled = false
    var scrollRunning = false
    var scrollHeight = 0
    var scrollAlignment = ScrollCaptureAlignment.waiting
    var onFinishScroll: (() -> Void)?
    var onCloseResults: (() -> Void)?
    var onToggleDrawer: (() -> Void)?
    /// The toolbar's size changed (the style bar opened or closed): the panel is re-laid out.
    @ObservationIgnored var onResize: ((NSSize) -> Void)?
}

/// Letters the capture overlay keeps for its own actions (T translates, P pins, C copies a color, M exports Markdown, S starts scroll capture).
let captureReservedKeys: Set<Character> = ["t", "p", "c", "m", "s"]

/// Floating toolbar under the selection (INP-01): tools, undo/redo, recognize, translate, smart mosaic,
/// save, copy and cancel stay visible; beautify, Markdown, scroll capture, pin and upload live in More actions.
/// The style bar opens under it for a tool or selection.
struct InPlaceToolbarView: View {
    let model: ToolbarModel
    let perform: (CaptureController.Action) -> Void
    @Environment(Localizer.self) private var l10n

    var body: some View {
        VStack(alignment: .trailing, spacing: DS.Space.s1) {
            FloatingToolbar {
                if model.scrollRunning {
                    ScrollCaptureGuide(model: model)
                    ToolbarDivider()
                    Button(l10n[.scrollCaptureFinish]) { model.onFinishScroll?() }.prominentActionStyle()
                        .disabled(model.onFinishScroll == nil)
                    IconButton(l10n[.actionCancel], systemImage: "xmark", shortcutHint: "Esc", detail: l10n[.actionCancelHint]) { perform(.cancel) }
                } else {
                    tools
                    ToolbarDivider()
                    actions
                }
            }
            if !model.scrollRunning, let editor = model.editor, editor.showsStyleBar {
                FloatingToolbar { AnnotationStyleBar(editor: editor) }
            }
            if !model.scrollRunning, let results = model.results {
                FloatingToolbar {
                    InPlaceResultsBar(
                        model: results,
                        showsDrawer: model.showsDrawer,
                        onToggleDrawer: { model.onToggleDrawer?() },
                        onClose: { model.onCloseResults?() }
                    )
                }
            }
        }
        .padding(DS.Space.s1)
        .fixedSize()
        .onGeometryChange(for: CGSize.self) { $0.size } action: { model.onResize?($0) }
        .hoverHintScope()
    }

    @ViewBuilder
    private var tools: some View {
        if let editor = model.editor {
            AnnotationToolbar(editor: editor, reservedKeys: captureReservedKeys)
        } else {
            AnnotationToolButtons(active: nil, reservedKeys: captureReservedKeys) { perform(.tool($0)) }
        }
        IconButton(l10n[.actionUndo], systemImage: "arrow.uturn.backward", shortcutHint: "⌘Z", detail: l10n[.actionUndoHint]) {
            model.observer?.undo()
        }
        .disabled(!(model.observer?.canUndo ?? false))
        IconButton(l10n[.actionRedo], systemImage: "arrow.uturn.forward", shortcutHint: "⇧⌘Z", detail: l10n[.actionRedoHint]) {
            model.observer?.redo()
        }
        .disabled(!(model.observer?.canRedo ?? false))
    }

    @ViewBuilder
    private var actions: some View {
        if model.pipelineEnabled {
            IconButton(
                l10n[.actionRecognize], systemImage: "text.viewfinder", detail: l10n[.actionRecognizeHint],
                isActive: model.results?.tab == .recognition
            ) { perform(.recognize) }
            IconButton(
                l10n[.actionTranslate], glyph: "T", shortcutHint: "T", detail: l10n[.actionTranslateHint],
                isActive: model.results?.tab == .translation
            ) { perform(.translate) }
            IconButton(
                l10n[.actionSmartMosaic], systemImage: "eye.trianglebadge.exclamationmark", detail: l10n[.actionSmartMosaicHint],
                isActive: model.scanning
            ) { perform(.smartMosaic) }
        }
        Menu {
            Toggle(isOn: Binding(get: { model.beautify }, set: { _ in perform(.beautify) })) {
                Label(l10n[.actionBeautify], systemImage: "sparkles.rectangle.stack")
            }
            .help(l10n[.actionBeautifyHint])
            if model.markdownExportEnabled {
                Button(l10n[.actionExportMarkdown], systemImage: "doc.richtext") { perform(.exportMarkdown) }
                    .keyboardShortcut("m", modifiers: [])
                    .help(l10n[.actionExportMarkdownHint])
            }
            if model.scrollEnabled {
                Button(l10n[.actionScrollCapture], systemImage: "arrow.down.doc") { perform(.scroll) }
                    .keyboardShortcut("s", modifiers: [])
                    .help(l10n[.actionScrollCaptureHint])
            }
            Button(l10n[.actionPin], systemImage: "pin") { perform(.pin) }
                .keyboardShortcut("p", modifiers: [])
                .help(l10n[.actionPinHint])
            if model.uploadEnabled {
                Button(l10n[.actionUpload], systemImage: "icloud.and.arrow.up") { perform(.upload) }
                    .help(l10n[.actionUploadHint])
            }
        } label: {
            Label(l10n[.actionMore], systemImage: "ellipsis.circle")
                .labelStyle(.iconOnly)
                .accessibilityLabel(l10n[.actionMore])
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .hoverHint(l10n[.actionMore])
        IconButton(l10n[.actionSave], systemImage: "square.and.arrow.down", shortcutHint: "⌘S", detail: l10n[.actionSaveHint]) { perform(.save) }
        IconButton(l10n[.actionCancel], systemImage: "xmark", shortcutHint: "Esc", detail: l10n[.actionCancelHint]) { perform(.cancel) }
        Button(l10n[.actionCopy]) { perform(.copy) }
            .prominentActionStyle()
            .hoverHint(l10n[.actionCopy], keys: ["↩", "⌘C"], detail: l10n[.actionCopyHint])
    }
}

/// Live instructions and stitching feedback while the frozen overlay lets the underlying page scroll.
private struct ScrollCaptureGuide: View {
    let model: ToolbarModel
    @Environment(Localizer.self) private var l10n

    private var statusText: String {
        switch model.scrollAlignment {
        case .waiting: l10n[.scrollCaptureAlignmentWaiting]
        case .aligned: l10n[.scrollCaptureAlignmentAligned]
        case .needsAdjustment: l10n[.scrollCaptureAlignmentNeedsAdjustment]
        }
    }

    private var statusIcon: String {
        switch model.scrollAlignment {
        case .waiting: "arrow.down.circle"
        case .aligned: "checkmark.circle.fill"
        case .needsAdjustment: "exclamationmark.triangle.fill"
        }
    }

    private var statusTint: Color {
        switch model.scrollAlignment {
        case .waiting: DS.Palette.statusNeutral
        case .aligned: DS.Palette.statusOK
        case .needsAdjustment: DS.Palette.statusWarn
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s1) {
            Text(l10n[.scrollCaptureGuide])
                .font(DS.Typography.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: DS.Space.s1) {
                Image(systemName: statusIcon)
                    .foregroundStyle(statusTint)
                    .accessibilityHidden(true)
                Text(statusText)
                    .font(DS.Typography.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Label(l10n.string(.scrollCaptureProgress, model.scrollHeight), systemImage: "arrow.down.to.line")
                .font(DS.Typography.monoCaption)
                .foregroundStyle(.secondary)
        }
        .frame(width: 320, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}
