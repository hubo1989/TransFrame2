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

    /// 16 pt menu image mirroring `UpdateFlowIcon` (same glyph and ring) for the native status bar menu row.
    public static func menuImage(for state: UpdateIconState) -> NSImage {
        let side: CGFloat = 16
        let renderer = ImageRenderer(content: UpdateFlowIcon(state: state, label: "", size: .compact, action: {}))
        renderer.scale = 2
        guard let cg = renderer.cgImage else { return NSImage(size: NSSize(width: side, height: side), flipped: false) { _ in false } }
        let image = NSImage(cgImage: cg, size: NSSize(width: side, height: side))
        image.isTemplate = false
        return image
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
/// Menu bar extras do not reliably dispatch clicks to embedded SwiftUI (`NSMenuItem.view`), so the row keeps the
/// native item and re-renders its `image` from the shared icon state whenever the phase changes.
@MainActor
public final class UpdateMenuItem: NSObject {
    public let item: NSMenuItem
    private let model: UpdateFlowModel
    private let localizer: Localizer
    private let appVersion: String
    private let onToast: (ToastModel) -> Void
    @ObservationIgnored private var observation: Any?

    public init(
        model: UpdateFlowModel, localizer: Localizer, appVersion: String, onToast: @escaping (ToastModel) -> Void
    ) {
        self.model = model
        self.localizer = localizer
        self.appVersion = appVersion
        self.onToast = onToast
        item = NSMenuItem(title: "", action: #selector(activate), keyEquivalent: "")
        super.init()
        item.target = self
        render()
        observe()
    }

    @objc private func activate() {
        switch model.phase {
        case .readyToRelaunch: UpdateFlowPresentation.confirmRestart(model, localizer: localizer)
        default: UpdateFlowPresentation.performPrimaryAction(model)
        }
    }

    private func render() {
        let state = UpdateFlowPresentation.iconState(for: model.phase)
        item.title = UpdateFlowPresentation.iconLabel(for: model.phase, localizer: localizer)
        item.image = UpdateFlowPresentation.menuImage(for: state)
        item.isEnabled = state.isEnabled
    }

    private func observe() {
        observation = withObservationTracking {
            _ = model.phase
            _ = model.notice
            return Any.self
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.render()
                if let notice = self.model.notice,
                   let toast = UpdateFlowPresentation.toast(for: notice, currentVersion: self.appVersion, localizer: self.localizer)
                {
                    self.onToast(toast)
                    self.model.clearNotice()
                }
                self.observe()
            }
        }
    }
}
