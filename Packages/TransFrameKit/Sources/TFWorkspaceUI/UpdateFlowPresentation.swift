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

/// Native menu row that mirrors the Settings icon: same glyph, same ring, same tap semantics.
///
/// Unlike every other row, tapping it must **not** dismiss the menu — the user wants to watch the check
/// finish and then confirm, download and restart in place. `NSMenuItem.view` gives the row its own
/// gesture handling, so the click never reaches the menu's dismiss-on-action path. The row is a
/// view item (not `NSMenuItem.image`) because it has to re-render live from the shared model.
@MainActor
public final class UpdateMenuItem: NSObject {
    public let item: NSMenuItem
    private let model: UpdateFlowModel
    private let localizer: Localizer
    private let appVersion: String
    private let onToast: (ToastModel) -> Void
    private let hosting: NSHostingView<UpdateMenuRow>
    @ObservationIgnored private var observation: Any?

    public init(
        model: UpdateFlowModel, localizer: Localizer, appVersion: String, onToast: @escaping (ToastModel) -> Void
    ) {
        self.model = model
        self.localizer = localizer
        self.appVersion = appVersion
        self.onToast = onToast
        let row = UpdateMenuRow(model: model, localizer: localizer, appVersion: appVersion)
        hosting = NSHostingView(rootView: row)
        hosting.frame.size = NSSize(width: MenuRowMetrics.width, height: MenuRowMetrics.height)
        item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        super.init()
        item.view = hosting
        observe()
    }

    private func observe() {
        observation = withObservationTracking {
            _ = model.phase
            _ = model.notice
            return Any.self
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // Every outcome is readable in the row: the model keeps it as `outcome` (rendered as the
                // trailing note) until the next check starts. `notice` is the one-shot toast channel — a
                // failure also leaves the menu as a toast, the other outcomes are consumed silently here.
                if let notice = self.model.notice {
                    if notice.kind == .failed,
                       let toast = UpdateFlowPresentation.toast(for: notice, currentVersion: self.appVersion, localizer: self.localizer)
                    {
                        self.onToast(toast)
                    }
                    self.model.clearNotice()
                }
                self.observe()
            }
        }
    }
}

enum MenuRowMetrics {
    /// Matches the native menu row footprint (icon column + title + trailing state).
    static let width: CGFloat = 260
    static let height: CGFloat = 22
}

/// The live row: leading icon, title that follows the phase, and a trailing progress percentage.
struct UpdateMenuRow: View {
    let model: UpdateFlowModel
    let localizer: Localizer
    let appVersion: String

    var body: some View {
        let phase = model.phase
        HStack(spacing: DS.Space.s2) {
            UpdateFlowIcon(
                state: UpdateFlowPresentation.iconState(for: phase),
                label: UpdateFlowPresentation.iconLabel(for: phase, localizer: localizer),
                size: .compact
            ) { tap() }
            .disabled(false)
            Text(UpdateFlowPresentation.iconLabel(for: phase, localizer: localizer))
                .font(DS.Typography.body)
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 0)
            trailing(for: phase)
        }
        .padding(.horizontal, DS.Space.s3)
        .frame(width: MenuRowMetrics.width, height: MenuRowMetrics.height)
        .contentShape(Rectangle())
        .onTapGesture(perform: tap)
    }

    @ViewBuilder private func trailing(for phase: UpdateFlowPhase) -> some View {
        switch phase {
        case .downloading(let progress):
            if let progress {
                Text(verbatim: "\(Int((progress * 100).rounded()))%")
                    .font(DS.Typography.secondary.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        case .extracting(let progress):
            Text(verbatim: "\(Int((progress * 100).rounded()))%")
                .font(DS.Typography.secondary.monospacedDigit())
                .foregroundStyle(.secondary)
        case .available:
            if let version = model.availableVersion {
                Text(verbatim: version).font(DS.Typography.secondary).foregroundStyle(.secondary)
            }
        case .idle:
            if let outcome = model.outcome {
                let note = UpdateFlowPresentation.outcomeNote(outcome, currentVersion: appVersion, localizer: localizer)
                Text(note.text)
                    .font(DS.Typography.caption)
                    .foregroundStyle(note.tint)
                    .lineLimit(1)
                    .help(note.detail)
            }
        default:
            EmptyView()
        }
    }

    private func tap() {
        switch model.phase {
        case .readyToRelaunch: UpdateFlowPresentation.confirmRestart(model, localizer: localizer)
        default: UpdateFlowPresentation.performPrimaryAction(model)
        }
    }
}
