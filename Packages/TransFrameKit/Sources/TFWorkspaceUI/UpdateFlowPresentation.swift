import AppKit
import Observation
import SwiftUI
import TFDesignSystem
import TFDomain
import TFLocalization

// MARK: - Inline update flow (HUBO-71)

/// Maps the shared `UpdateFlowModel` onto icon state and localized text so Settings → General → Updates and the
/// status bar menu render exactly the same flow.
@MainActor
public enum UpdateFlowPresentation {
    public static func iconState(for phase: UpdateFlowPhase) -> UpdateIconState {
        switch phase {
        case .idle: UpdateIconState(glyph: .check, isEnabled: true)
        case .checking: UpdateIconState(glyph: .spinning, isEnabled: false)
        case .available: UpdateIconState(glyph: .confirm, isEnabled: true)
        case .downloading(let progress): UpdateIconState(glyph: .downloading(progress), isEnabled: false)
        case .extracting(let progress): UpdateIconState(glyph: .downloading(progress), isEnabled: false)
        case .readyToRelaunch: UpdateIconState(glyph: .relaunch, isEnabled: true)
        case .installing: UpdateIconState(glyph: .spinning, isEnabled: false)
        }
    }

    public static func iconLabel(for phase: UpdateFlowPhase, localizer l10n: Localizer) -> String {
        switch phase {
        case .idle: l10n[.updateIconCheck]
        case .checking: l10n[.updateIconChecking]
        case .available: l10n[.updateIconAvailable]
        case .downloading: l10n[.updateIconDownloading]
        case .extracting: l10n[.updateIconExtracting]
        case .readyToRelaunch: l10n[.updateIconReady]
        case .installing: l10n[.updateIconInstalling]
        }
    }

    /// Tap on the icon: start a check, confirm the download, or confirm the relaunch.
    public static func performPrimaryAction(_ model: UpdateFlowModel) {
        switch model.phase {
        case .idle: model.check()
        case .available: model.confirmUpdate()
        case .readyToRelaunch: model.confirmRestart()
        case .checking, .downloading, .extracting, .installing: break
        }
    }

    /// Toast for a model notice; `nil` when there is nothing to show. `currentVersion` names the running build.
    public static func toast(for notice: UpdateFlowNotice, currentVersion: String, localizer l10n: Localizer) -> ToastModel? {
        switch notice.kind {
        case .upToDate: ToastModel(.success, message: l10n.string(.updateToastUpToDate, currentVersion))
        case .failed: ToastModel(.error, message: l10n.string(.updateToastFailed, notice.message))
        case .unavailable: ToastModel(.warning, message: l10n[.updateToastUnavailable])
        }
    }

    /// Short trailing note for the last finished outcome, shown by the menu row and the Settings row
    /// so the result stays readable after the icon has returned to idle.
    public static func outcomeNote(_ outcome: UpdateFlowNotice, currentVersion: String, localizer l10n: Localizer) -> (
        text: String, tint: Color, detail: String
    ) {
        let short: String = switch outcome.kind {
        case .upToDate: l10n[.updateOutcomeUpToDate]
        case .failed: l10n[.updateOutcomeFailed]
        case .unavailable: l10n[.updateOutcomeUnavailable]
        }
        let tint: Color = switch outcome.kind {
        case .upToDate: DS.Palette.statusOK
        case .failed: DS.Palette.statusError
        case .unavailable: DS.Palette.statusWarn
        }
        let detail = toast(for: outcome, currentVersion: currentVersion, localizer: l10n)?.message ?? short
        return (short, tint, detail)
    }

    public static func statusLevel(for kind: UpdateFlowNotice.Kind) -> StatusLevel {
        switch kind {
        case .upToDate: .ok
        case .failed: .error
        case .unavailable: .warn
        }
    }

    /// 16 pt menu image mirroring `UpdateFlowIcon` (same glyph and ring) for the native status bar menu row.
    /// AppKit drawing avoids SwiftUI's Metal-backed renderer on headless Intel Macs.
    public static func menuImage(for state: UpdateIconState) -> NSImage {
        let side: CGFloat = 16
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in
            let bounds = NSRect(x: 0, y: 0, width: side, height: side)
            switch state.glyph {
            case .check:
                drawMenuSymbol("arrow.down.circle", in: bounds.insetBy(dx: 0.8, dy: 0.8))
            case .spinning:
                drawMenuSpinner(in: bounds)
            case .confirm:
                drawMenuSymbol("checkmark.circle", in: bounds.insetBy(dx: 0.8, dy: 0.8))
            case .downloading(let progress):
                drawMenuProgressRing(progress: progress, in: bounds)
                drawMenuSymbol("arrow.down", in: bounds.insetBy(dx: 4.8, dy: 4))
            case .relaunch:
                drawMenuSymbol("arrow.clockwise.circle", in: bounds.insetBy(dx: 0.8, dy: 0.8))
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    private static func drawMenuSymbol(_ name: String, in rect: NSRect) {
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil) else { return }
        symbol.isTemplate = true
        let scale = min(rect.width / symbol.size.width, rect.height / symbol.size.height)
        let size = NSSize(width: symbol.size.width * scale, height: symbol.size.height * scale)
        symbol.draw(in: NSRect(
            x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height
        ))
    }

    private static func drawMenuSpinner(in rect: NSRect) {
        let center = NSPoint(x: rect.midX, y: rect.midY)
        let innerRadius = rect.width * 0.275
        let outerRadius = rect.width * 0.4
        for index in 0..<8 {
            let angle = Double(index) * .pi / 4
            let tick = NSBezierPath()
            tick.move(to: NSPoint(x: center.x + innerRadius * cos(angle), y: center.y + innerRadius * sin(angle)))
            tick.line(to: NSPoint(x: center.x + outerRadius * cos(angle), y: center.y + outerRadius * sin(angle)))
            tick.lineWidth = rect.width * 0.075
            tick.lineCapStyle = .round
            NSColor.black.withAlphaComponent(0.35 + 0.65 * Double(index) / 7).setStroke()
            tick.stroke()
        }
    }

    private static func drawMenuProgressRing(progress: Double?, in rect: NSRect) {
        let lineWidth = rect.width * 0.075
        let ringRect = rect.insetBy(dx: lineWidth * 1.5, dy: lineWidth * 1.5)
        let base = NSBezierPath(ovalIn: ringRect)
        base.lineWidth = lineWidth
        NSColor.black.withAlphaComponent(0.25).setStroke()
        base.stroke()
        guard let progress else { return }
        let value = min(max(progress, 0), 1)
        guard value > 0 else { return }
        NSColor.black.setStroke()
        if value == 1 {
            let complete = NSBezierPath(ovalIn: ringRect)
            complete.lineWidth = lineWidth
            complete.stroke()
            return
        }
        let arc = NSBezierPath()
        arc.lineWidth = lineWidth
        arc.lineCapStyle = .round
        arc.appendArc(
            withCenter: NSPoint(x: rect.midX, y: rect.midY), radius: ringRect.width / 2,
            startAngle: 90, endAngle: 90 - 360 * value, clockwise: true
        )
        arc.stroke()
    }

    /// Restart confirmation shown when the user taps the relaunch icon; `install` runs the relaunch.
    public static func confirmRestart(_ model: UpdateFlowModel, localizer l10n: Localizer) {
        let version = model.availableVersion ?? ""
        let choice = SystemAlert.present(
            title: l10n[.updateRestartTitle],
            message: l10n.string(.updateRestartMessage, version),
            buttons: [AlertButton(l10n[.updateRestartConfirm]), AlertButton(l10n[.actionCancel], role: .cancel)]
        )
        if choice == 0 { model.confirmRestart() }
    }
}

// MARK: - Status bar menu row (HUBO-71)

/// Native-styled status bar menu row for updates: no leading icon (aligns with macOS 27 text-only
/// menu items), secondary monochrome trailing status (with a 6 pt status dot when helpful), and
/// AppKit-tracked hover highlight. Clicking confirms restart in place when `readyToRelaunch`;
/// otherwise dismisses the menu and routes to Settings → General → Updates.
@MainActor
public final class UpdateMenuItem: NSObject {
    public let item: NSMenuItem
    private let model: UpdateFlowModel
    private let localizer: Localizer
    private let appVersion: String
    private let onToast: (ToastModel) -> Void
    private let onSelect: (() -> Void)?
    private let onRestart: (() -> Void)?
    private let highlight = MenuRowHighlight()
    private let container: MenuRowHostView

    public init(
        model: UpdateFlowModel, localizer: Localizer, appVersion: String,
        onToast: @escaping (ToastModel) -> Void = { _ in },
        onSelect: (() -> Void)? = nil,
        onRestart: (() -> Void)? = nil
    ) {
        self.model = model
        self.localizer = localizer
        self.appVersion = appVersion
        self.onToast = onToast
        self.onSelect = onSelect
        self.onRestart = onRestart
        let row = UpdateMenuRow(model: model, localizer: localizer, appVersion: appVersion, highlight: highlight)
        let hosting = NSHostingView(rootView: row)
        let container = MenuRowHostView(contentView: hosting, highlight: highlight)
        self.container = container
        item = NSMenuItem(
            title: UpdateFlowPresentation.iconLabel(for: model.phase, localizer: localizer),
            action: #selector(handleMenuAction),
            keyEquivalent: ""
        )
        super.init()
        item.target = self
        container.onActivate = { [weak self] in self?.activate() }
        container.accessibleLabel = { [weak self] in self?.accessibleTitle }
        item.view = container
        consumeFailureNoticeIfNeeded()
        observe()
    }

    /// Invoked on click, VoiceOver press, menu action, or tests: closes the menu, confirms restart
    /// in place when `readyToRelaunch`, and otherwise opens Settings → General → Updates.
    public func activate() {
        highlight.isHighlighted = false
        item.menu?.cancelTracking()
        if model.phase == .readyToRelaunch {
            if let onRestart {
                onRestart()
            } else {
                UpdateFlowPresentation.confirmRestart(model, localizer: localizer)
            }
            return
        }
        if let onSelect {
            onSelect()
        } else {
            UpdateFlowPresentation.performPrimaryAction(model)
        }
    }

    @objc private func handleMenuAction() {
        activate()
    }

    private var accessibleTitle: String {
        let title = UpdateFlowPresentation.iconLabel(for: model.phase, localizer: localizer)
        let detail: String? = switch model.phase {
        case .downloading(let progress):
            progress.map { "\(Int(($0 * 100).rounded()))%" }
        case .extracting(let progress):
            "\(Int((progress * 100).rounded()))%"
        case .available, .readyToRelaunch:
            model.availableVersion
        case .idle:
            model.outcome.map {
                UpdateFlowPresentation.outcomeNote($0, currentVersion: appVersion, localizer: localizer).text
            }
        case .checking, .installing:
            nil
        }
        if let detail, !detail.isEmpty { return "\(title), \(detail)" }
        return title
    }

    private func syncAccessibility() {
        item.title = UpdateFlowPresentation.iconLabel(for: model.phase, localizer: localizer)
    }

    private func consumeFailureNoticeIfNeeded() {
        guard let notice = model.notice, notice.kind == .failed else { return }
        if let toast = UpdateFlowPresentation.toast(for: notice, currentVersion: appVersion, localizer: localizer) {
            onToast(toast)
        }
        model.clearNotice()
    }

    private func observe() {
        withObservationTracking {
            _ = model.phase
            _ = model.notice
            _ = model.availableVersion
            _ = model.outcome
            _ = localizer.language
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.syncAccessibility()
                self.consumeFailureNoticeIfNeeded()
                self.observe()
            }
        }
    }
}

@MainActor
@Observable
final class MenuRowHighlight {
    var isHighlighted = false
}

/// Hosts the SwiftUI menu row with an `NSTrackingArea` so hover highlight works reliably inside
/// `NSMenu`'s event-tracking loop, and stretches to the menu's actual width.
@MainActor
final class MenuRowHostView: NSView {
    private let content: NSView
    private let highlight: MenuRowHighlight
    var onActivate: (() -> Void)?
    var accessibleLabel: (() -> String?)?

    init(contentView: NSView, highlight: MenuRowHighlight) {
        self.content = contentView
        self.highlight = highlight
        super.init(frame: NSRect(x: 0, y: 0, width: MenuRowMetrics.minimumWidth, height: MenuRowMetrics.height))
        autoresizingMask = [.width]
        content.frame = bounds
        content.autoresizingMask = [.width, .height]
        addSubview(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point, from: superview)) ? self : nil
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .menuItem }
    override func accessibilityLabel() -> String? { accessibleLabel?() }
    override func accessibilityTitle() -> String? { accessibleLabel?() }
    override func accessibilityChildren() -> [Any]? { nil }

    override func accessibilityPerformPress() -> Bool {
        guard let onActivate else { return false }
        onActivate()
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil
        ))
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { highlight.isHighlighted = false }
    }

    override func mouseEntered(with event: NSEvent) { highlight.isHighlighted = true }
    override func mouseExited(with event: NSEvent) { highlight.isHighlighted = false }

    override func mouseDown(with event: NSEvent) {
        highlight.isHighlighted = true
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        highlight.isHighlighted = false
        if bounds.contains(point) { onActivate?() }
    }
}

enum MenuRowMetrics {
    /// Matches native macOS 27 status bar menu item metrics (14 pt text inset = 5 pt outer + 9 pt inner).
    static let minimumWidth: CGFloat = 240
    static let height: CGFloat = DS.Space.s6
    static let outerInset: CGFloat = DS.Space.s1 + 1
    static let innerInset: CGFloat = DS.Space.s2 + 1
    static let statusDotSize: CGFloat = 6
}

/// Text-aligned status bar update row: no leading icon, trailing secondary monochrome status, native hover pill.
struct UpdateMenuRow: View {
    let model: UpdateFlowModel
    let localizer: Localizer
    let appVersion: String
    var highlight: MenuRowHighlight = MenuRowHighlight()

    private var primaryColor: Color {
        highlight.isHighlighted ? Color(nsColor: .selectedMenuItemTextColor) : DS.Palette.primary
    }

    private var secondaryColor: Color {
        highlight.isHighlighted ? Color(nsColor: .selectedMenuItemTextColor).opacity(0.85) : DS.Palette.secondary
    }

    var body: some View {
        let phase = model.phase
        HStack(spacing: DS.Space.s2) {
            Text(UpdateFlowPresentation.iconLabel(for: phase, localizer: localizer))
                .font(DS.Typography.body)
                .foregroundStyle(primaryColor)
                .lineLimit(1)
            Spacer(minLength: DS.Space.s2)
            trailing(for: phase)
        }
        .padding(.horizontal, MenuRowMetrics.innerInset)
        .frame(maxWidth: .infinity, minHeight: MenuRowMetrics.height, maxHeight: MenuRowMetrics.height)
        .background(
            highlight.isHighlighted ? Color(nsColor: .selectedContentBackgroundColor) : .clear,
            in: Capsule(style: .continuous)
        )
        .padding(.horizontal, MenuRowMetrics.outerInset)
        .contentShape(Rectangle())
    }

    @ViewBuilder private func trailing(for phase: UpdateFlowPhase) -> some View {
        switch phase {
        case .checking, .installing:
            ProgressView().controlSize(.mini)
        case .downloading(let progress):
            if let progress {
                Text(verbatim: "\(Int((progress * 100).rounded()))%")
                    .font(DS.Typography.caption.monospacedDigit())
                    .foregroundStyle(secondaryColor)
            } else {
                ProgressView().controlSize(.mini)
            }
        case .extracting(let progress):
            Text(verbatim: "\(Int((progress * 100).rounded()))%")
                .font(DS.Typography.caption.monospacedDigit())
                .foregroundStyle(secondaryColor)
        case .available:
            if let version = model.availableVersion {
                trailingBadge(dot: DS.Palette.accent, text: version)
            }
        case .readyToRelaunch:
            if let version = model.availableVersion {
                trailingBadge(dot: DS.Palette.statusOK, text: version)
            }
        case .idle:
            if let outcome = model.outcome {
                let note = UpdateFlowPresentation.outcomeNote(outcome, currentVersion: appVersion, localizer: localizer)
                trailingBadge(dot: note.tint, text: note.text)
                    .help(note.detail)
            }
        }
    }

    private func trailingBadge(dot: Color, text: String) -> some View {
        HStack(spacing: DS.Space.s1 + 2) {
            Circle()
                .fill(highlight.isHighlighted ? Color(nsColor: .selectedMenuItemTextColor) : dot)
                .frame(width: MenuRowMetrics.statusDotSize, height: MenuRowMetrics.statusDotSize)
            Text(text)
                .font(DS.Typography.caption)
                .foregroundStyle(secondaryColor)
                .lineLimit(1)
        }
    }
}
