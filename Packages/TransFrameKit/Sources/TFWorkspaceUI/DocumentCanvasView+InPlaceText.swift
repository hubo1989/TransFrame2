import AppKit
import CoreGraphics
import TFDesignSystem
import TFDomain
import TFLocalization

/// Interactive Live-Text-style mode directly on `DocumentCanvasView`.
public enum InPlaceTextMode: Equatable, Sendable {
    case off
    case recognition
    case translation
}

@MainActor
final class InPlaceTextState {
    var mode: InPlaceTextMode = .off
    var selected: Set<SegmentID> = []
    var hovered: SegmentID?
    var dragOrigin: DocumentPoint?
    var dragRect: DocumentRect?
    var onCopyText: ((String) -> Void)?
    var onRequestTranslate: ((Set<SegmentID>) -> Void)?
    var onSelectionChange: ((Set<SegmentID>) -> Void)?
    var localizer: Localizer?
    let popover = InPlaceTranslationPopoverPresenter()
}

extension DocumentCanvasView {
    public var inPlaceTextMode: InPlaceTextMode {
        get { inPlaceText.mode }
        set {
            guard inPlaceText.mode != newValue else { return }
            inPlaceText.mode = newValue
            if newValue == .off {
                inPlaceText.selected = []
                inPlaceText.hovered = nil
                inPlaceText.dragOrigin = nil
                inPlaceText.dragRect = nil
                inPlaceText.onSelectionChange?([])
            }
            if newValue != .translation {
                inPlaceText.popover.dismiss()
            }
            invalidateOverlay(all: true)
            window?.invalidateCursorRects(for: self)
        }
    }

    public var selectedSegmentIDs: Set<SegmentID> { inPlaceText.selected }

    public var onCopyText: ((String) -> Void)? {
        get { inPlaceText.onCopyText }
        set { inPlaceText.onCopyText = newValue }
    }

    public var onRequestTranslate: ((Set<SegmentID>) -> Void)? {
        get { inPlaceText.onRequestTranslate }
        set { inPlaceText.onRequestTranslate = newValue }
    }

    public var onSelectionChange: ((Set<SegmentID>) -> Void)? {
        get { inPlaceText.onSelectionChange }
        set { inPlaceText.onSelectionChange = newValue }
    }

    public var inPlaceLocalizer: Localizer? {
        get { inPlaceText.localizer }
        set { inPlaceText.localizer = newValue }
    }

    public func clearInPlaceSelection() {
        guard !inPlaceText.selected.isEmpty else { return }
        inPlaceText.selected = []
        inPlaceText.onSelectionChange?([])
        invalidateOverlay(all: true)
    }

    var isInPlaceTextInteractive: Bool {
        guard inPlaceText.mode != .off, let session, !(session.analysis?.segments.isEmpty ?? true) else { return false }
        if let editor, editor.tool != nil || editor.textEditing != nil || !editor.imageTextSegments.isEmpty { return false }
        return true
    }

    /// Copies currently selected segments in reading order. Returns true if anything was copied.
    @discardableResult
    public func copySelectedInPlaceText() -> Bool {
        guard !inPlaceText.selected.isEmpty, let text = inPlaceTextForSegments(inPlaceText.selected, scope: nil), !text.isEmpty else {
            return false
        }
        inPlaceText.onCopyText?(text)
        return true
    }

    // MARK: Drawing

    func drawInPlaceTextOverlay(in context: CGContext) {
        guard isInPlaceTextInteractive, let segments = session?.analysis?.segments, !segments.isEmpty else { return }
        let accent = DS.Overlay.accent
        let visible = context.boundingBoxOfClipPath
        let translationLayer = inPlaceText.mode == .translation ? plan?.translationLayer : nil
        var overflowBySegment: [SegmentID: FitDecision] = [:]
        if let translationLayer {
            for placement in translationLayer.overflowed {
                for id in placement.allSegments { overflowBySegment[id] = placement.fit }
            }
        }
        context.saveGState()
        for segment in segments {
            let isSelected = inPlaceText.selected.contains(segment.id)
            let isHovered = inPlaceText.hovered == segment.id
            let overflowFit = overflowBySegment[segment.id]
            let shouldDraw = inPlaceText.mode == .recognition || isSelected || isHovered || overflowFit != nil
            guard shouldDraw else { continue }
            let box = viewRect(for: segment.box).insetBy(dx: -2, dy: -1)
            guard visible.intersects(box) else { continue }
            let path = CGPath(roundedRect: box, cornerWidth: 3, cornerHeight: 3, transform: nil)
            if isSelected {
                context.setFillColor(accent.withAlphaComponent(0.26).cgColor)
                context.setStrokeColor(accent.withAlphaComponent(0.88).cgColor)
                context.setLineWidth(1.5)
                context.addPath(path)
                context.drawPath(using: .fillStroke)
            } else if isHovered {
                context.setFillColor(accent.withAlphaComponent(0.14).cgColor)
                context.setStrokeColor(accent.withAlphaComponent(0.7).cgColor)
                context.setLineWidth(1.2)
                context.addPath(path)
                context.drawPath(using: .fillStroke)
            } else if let overflowFit {
                let warn = NSColor.systemOrange
                if overflowFit == .omitted {
                    context.saveGState()
                    context.setFillColor(warn.withAlphaComponent(0.10).cgColor)
                    context.setStrokeColor(warn.withAlphaComponent(0.65).cgColor)
                    context.setLineWidth(1)
                    context.setLineDash(phase: 0, lengths: [3, 2])
                    context.addPath(path)
                    context.drawPath(using: .fillStroke)
                    context.restoreGState()
                }
                let dotSize: CGFloat = 5
                let dotRect = CGRect(x: box.maxX - dotSize * 0.6, y: box.minY - dotSize * 0.4, width: dotSize, height: dotSize)
                context.setFillColor(warn.withAlphaComponent(0.9).cgColor)
                context.fillEllipse(in: dotRect)
            } else {
                context.setFillColor(accent.withAlphaComponent(0.06).cgColor)
                context.setStrokeColor(accent.withAlphaComponent(0.28).cgColor)
                context.setLineWidth(1)
                context.addPath(path)
                context.drawPath(using: .fillStroke)
            }
        }
        if let drag = inPlaceText.dragRect {
            let rect = viewRect(for: drag)
            context.setFillColor(accent.withAlphaComponent(0.12).cgColor)
            context.setStrokeColor(accent.withAlphaComponent(0.65).cgColor)
            context.setLineWidth(1)
            context.fill(rect)
            context.stroke(rect)
        }
        context.restoreGState()
    }

    // MARK: Pointer & keyboard interaction

    override public func mouseExited(with event: NSEvent) {
        dismissInPlacePopover()
        super.mouseExited(with: event)
    }

    override public func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { dismissInPlacePopover() }
        super.viewWillMove(toWindow: newWindow)
    }

    func dismissInPlacePopover() {
        inPlaceText.popover.dismiss()
        if inPlaceText.hovered != nil {
            inPlaceText.hovered = nil
            invalidateOverlay(all: true)
        }
    }

    func handleInPlaceMouseMoved(at point: DocumentPoint) -> Bool {
        guard isInPlaceTextInteractive else {
            dismissInPlacePopover()
            return false
        }
        let hit = hitTestSegment(at: point)?.id
        if hit != inPlaceText.hovered {
            inPlaceText.hovered = hit
            invalidateOverlay(all: true)
            updateInPlacePopover(for: hit)
        }
        if hit != nil {
            NSCursor.iBeam.set()
            return true
        }
        return false
    }

    private func updateInPlacePopover(for segmentID: SegmentID?) {
        guard inPlaceText.mode == .translation, let segmentID,
              let resolved = inPlacePopoverContent(for: segmentID) else {
            inPlaceText.popover.dismiss()
            return
        }
        inPlaceText.popover.present(resolved.content, anchorInView: viewRect(for: resolved.anchor), of: self)
    }

    func inPlacePopoverContent(for segmentID: SegmentID) -> (content: InPlaceTranslationPopoverContent, anchor: DocumentRect)? {
        guard let session, let analysis = session.analysis, let translations = session.effectiveTranslation else { return nil }
        let placement = plan?.translationLayer?.placement(for: segmentID)
        let targetIDs = placement?.allSegments ?? [segmentID]
        let bySegmentID = Dictionary(uniqueKeysWithValues: analysis.segments.map { ($0.id, $0) })
        let byTransID = Dictionary(translations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let targetSegments = targetIDs.compactMap { bySegmentID[$0] }
        guard let first = targetSegments.first else { return nil }
        let translatedParts = targetIDs.compactMap { id -> String? in
            guard let item = byTransID[id], item.status == .translated,
                  let text = item.translated?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            return text
        }
        guard !translatedParts.isEmpty else { return nil }
        let translated = translatedParts.joined(separator: "\n")
        let source = targetSegments.map(\.effectiveText).joined(separator: "\n")
        let anchor = targetSegments.dropFirst().reduce(first.box) { $0.union($1.box) }
        let isOverflowed = placement?.fit == .omitted || placement?.fit == .truncated
        return (InPlaceTranslationPopoverContent(translated: translated, source: source, isOverflowed: isOverflowed), anchor)
    }

    func handleInPlaceMouseDown(_ event: NSEvent, at point: DocumentPoint) -> Bool {
        guard isInPlaceTextInteractive else { return false }
        if let editor, editor.hitTest(point) != nil { return false }
        inPlaceText.popover.dismiss()
        window?.makeFirstResponder(self)
        let additive = event.modifierFlags.contains(.command) || event.modifierFlags.contains(.shift)
        if let segment = hitTestSegment(at: point) {
            if event.clickCount >= 2 {
                inPlaceText.selected = [segment.id]
                inPlaceText.onSelectionChange?(inPlaceText.selected)
                invalidateOverlay(all: true)
                _ = copySelectedInPlaceText()
                return true
            }
            if additive {
                if inPlaceText.selected.contains(segment.id) {
                    inPlaceText.selected.remove(segment.id)
                } else {
                    inPlaceText.selected.insert(segment.id)
                }
            } else {
                inPlaceText.selected = [segment.id]
            }
            inPlaceText.dragOrigin = point
            inPlaceText.dragRect = nil
            inPlaceText.onSelectionChange?(inPlaceText.selected)
            invalidateOverlay(all: true)
            return true
        }
        if !additive, mouseDownHandler?(event, point) == true {
            return true
        }
        if !additive {
            inPlaceText.selected = []
            inPlaceText.onSelectionChange?([])
        }
        inPlaceText.dragOrigin = point
        inPlaceText.dragRect = nil
        invalidateOverlay(all: true)
        return true
    }

    func handleInPlaceMouseDragged(to point: DocumentPoint) -> Bool {
        guard isInPlaceTextInteractive, let origin = inPlaceText.dragOrigin else { return false }
        let rect = DocumentRect(
            x: min(origin.x, point.x), y: min(origin.y, point.y),
            width: abs(point.x - origin.x), height: abs(point.y - origin.y)
        )
        inPlaceText.dragRect = rect
        if let segments = session?.analysis?.segments {
            let matched = Set(segments.filter { $0.box.intersection(rect) != nil }.map(\.id))
            if matched != inPlaceText.selected {
                inPlaceText.selected = matched
                inPlaceText.onSelectionChange?(matched)
            }
        }
        invalidateOverlay(all: true)
        return true
    }

    func handleInPlaceMouseUp(at point: DocumentPoint) -> Bool {
        guard inPlaceText.dragOrigin != nil else { return false }
        inPlaceText.dragOrigin = nil
        inPlaceText.dragRect = nil
        invalidateOverlay(all: true)
        return true
    }

    func handleInPlaceKeyDown(_ event: NSEvent) -> Bool {
        guard isInPlaceTextInteractive else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags.contains(.command) {
            if key == "a", let segments = session?.analysis?.segments, !segments.isEmpty {
                inPlaceText.selected = Set(segments.map(\.id))
                inPlaceText.onSelectionChange?(inPlaceText.selected)
                invalidateOverlay(all: true)
                return true
            }
            if key == "c", !inPlaceText.selected.isEmpty {
                return copySelectedInPlaceText()
            }
        }
        if event.keyCode == 53, !inPlaceText.selected.isEmpty {
            clearInPlaceSelection()
            return true
        }
        return false
    }

    // MARK: Context menu

    func inPlaceContextMenu(for event: NSEvent) -> NSMenu? {
        guard isInPlaceTextInteractive else { return nil }
        let point = documentPoint(for: convert(event.locationInWindow, from: nil))
        let clicked = hitTestSegment(at: point)
        if let clicked, !inPlaceText.selected.contains(clicked.id) {
            inPlaceText.selected = [clicked.id]
            inPlaceText.onSelectionChange?(inPlaceText.selected)
            invalidateOverlay(all: true)
        }
        let l10n = inPlaceText.localizer
        let menu = NSMenu()
        let targets: Set<SegmentID> = !inPlaceText.selected.isEmpty
            ? inPlaceText.selected
            : Set(clicked.map { [$0.id] } ?? [])

        if inPlaceText.mode == .translation {
            if !targets.isEmpty, let trans = inPlaceTextForSegments(targets, scope: .translation), !trans.isEmpty {
                menu.addItem(makeMenuItem(l10n?[.resultsCopyTranslation] ?? "Copy Translation") { [weak self] in
                    self?.inPlaceText.onCopyText?(trans)
                })
            }
            if !targets.isEmpty, let src = inPlaceTextForSegments(targets, scope: .source), !src.isEmpty {
                menu.addItem(makeMenuItem(l10n?[.resultsCopySource] ?? "Copy Source") { [weak self] in
                    self?.inPlaceText.onCopyText?(src)
                })
            }
            if !targets.isEmpty, let both = inPlaceTextForSegments(targets, scope: .all), !both.isEmpty {
                menu.addItem(makeMenuItem(l10n?[.resultsCopyLine] ?? "Copy Bilingual") { [weak self] in
                    self?.inPlaceText.onCopyText?(both)
                })
            }
            menu.addItem(.separator())
            if let allTrans = inPlaceTextForAll(scope: .translation), !allTrans.isEmpty {
                menu.addItem(makeMenuItem(l10n?[.resultsCopyAll] ?? "Copy All") { [weak self] in
                    self?.inPlaceText.onCopyText?(allTrans)
                })
            }
            if !targets.isEmpty, inPlaceText.onRequestTranslate != nil {
                menu.addItem(.separator())
                menu.addItem(makeMenuItem(l10n?[.actionTranslate] ?? "Translate") { [weak self] in
                    self?.inPlaceText.onRequestTranslate?(targets)
                })
            }
        } else {
            if !targets.isEmpty, let text = inPlaceTextForSegments(targets, scope: .source), !text.isEmpty {
                menu.addItem(makeMenuItem(l10n?[.resultsCopyLine] ?? "Copy Line") { [weak self] in
                    self?.inPlaceText.onCopyText?(text)
                })
            }
            if let allSrc = inPlaceTextForAll(scope: .source), !allSrc.isEmpty {
                menu.addItem(makeMenuItem(l10n?[.resultsCopyAll] ?? "Copy All") { [weak self] in
                    self?.inPlaceText.onCopyText?(allSrc)
                })
            }
            if inPlaceText.onRequestTranslate != nil {
                menu.addItem(.separator())
                menu.addItem(makeMenuItem(l10n?[.actionTranslate] ?? "Translate") { [weak self] in
                    self?.inPlaceText.onRequestTranslate?(targets)
                })
            }
        }
        return menu.items.isEmpty ? nil : menu
    }

    // MARK: Helpers

    private func hitTestSegment(at point: DocumentPoint) -> TextSegment? {
        guard let segments = session?.analysis?.segments else { return nil }
        let slop = 3.0 / max(Double(contentScale), 0.25)
        let probe = DocumentRect(x: point.x - slop, y: point.y - slop, width: slop * 2, height: slop * 2)
        return segments
            .filter { $0.box.intersection(probe) != nil }
            .min { $0.box.area < $1.box.area }
    }

    private func inPlaceTextForSegments(_ ids: Set<SegmentID>, scope: ResultsModel.CopyScope?) -> String? {
        let rows = VisualLines.group(session).filter { ids.contains($0.id) }
        guard !rows.isEmpty else { return nil }
        let resolvedScope: ResultsModel.CopyScope = scope ?? (inPlaceText.mode == .translation ? .translation : .source)
        return formatRows(rows, scope: resolvedScope)
    }

    private func inPlaceTextForAll(scope: ResultsModel.CopyScope) -> String? {
        let rows = VisualLines.group(session)
        guard !rows.isEmpty else { return nil }
        return formatRows(rows, scope: scope)
    }

    private func formatRows(_ rows: [VisualLines.Row], scope: ResultsModel.CopyScope) -> String {
        switch scope {
        case .source:
            rows.map(\.source).joined(separator: "\n")
        case .translation:
            rows.compactMap { $0.status == .sameLanguageSkipped ? $0.source : ($0.translation ?? $0.source) }.joined(separator: "\n")
        case .all:
            rows.map { [$0.source, $0.translation].compactMap { $0 }.joined(separator: "\n") }.joined(separator: "\n\n")
        }
    }

    private func makeMenuItem(_ title: String, action: @escaping @MainActor () -> Void) -> NSMenuItem {
        let target = MenuActionTarget(action: action)
        let item = NSMenuItem(title: title, action: #selector(MenuActionTarget.invoke), keyEquivalent: "")
        item.target = target
        item.representedObject = target
        return item
    }
}

@MainActor
private final class MenuActionTarget: NSObject {
    let action: @MainActor () -> Void
    init(action: @escaping @MainActor () -> Void) { self.action = action }
    @objc func invoke() { action() }
}
