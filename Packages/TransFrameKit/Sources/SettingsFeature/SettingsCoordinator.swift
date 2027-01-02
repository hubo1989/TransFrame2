import AppKit
import SwiftUI
import TFDesignSystem
import TFDomain
import TFLocalization
import TFWorkspaceUI

@MainActor
public protocol SettingsCoordinating: AnyObject {
    func show(page: SettingsPage?)
    func show(page: SettingsPage?, section: SettingsSection?)
}

public extension SettingsCoordinating {
    func show(page: SettingsPage?, section: SettingsSection?) {
        show(page: page)
    }
}

/// Dependencies of the settings window, all Domain protocols (SPEC §01 §3.3).
@MainActor
public struct SettingsDependencies {
    public let settings: any SettingsProviding
    public let localizer: Localizer
    public let permissions: any PermissionChecking & PermissionGuiding
    public let credentials: any CredentialStoring
    public let unlocker: any CredentialUnlocking
    public let catalog: (any EngineCatalogProviding)?
    public let glossary: (any GlossaryWorkflow)?
    public let errors: any ErrorPresenting
    public let router: any AppRouting
    public let pasteboard: (any PasteboardAccessing)?
    public let osVersion: OSVersion
    /// Inline update flow shared with the status bar menu (HUBO-71); `nil` hides the check icon.
    public let updateFlow: UpdateFlowModel?
    /// Version of the running build, shown in the "up to date" toast.
    public let appVersion: String

    public init(
        settings: any SettingsProviding, localizer: Localizer, permissions: any PermissionChecking & PermissionGuiding,
        credentials: any CredentialStoring, unlocker: any CredentialUnlocking, catalog: (any EngineCatalogProviding)?,
        glossary: (any GlossaryWorkflow)?, errors: any ErrorPresenting, router: any AppRouting,
        pasteboard: (any PasteboardAccessing)? = nil, osVersion: OSVersion = .current,
        updateFlow: UpdateFlowModel? = nil, appVersion: String = ""
    ) {
        self.settings = settings
        self.localizer = localizer
        self.permissions = permissions
        self.credentials = credentials
        self.unlocker = unlocker
        self.catalog = catalog
        self.glossary = glossary
        self.errors = errors
        self.router = router
        self.pasteboard = pasteboard
        self.osVersion = osVersion
        self.updateFlow = updateFlow
        self.appVersion = appVersion
    }
}

@MainActor
public final class SettingsCoordinator: NSObject, SettingsCoordinating, NSWindowDelegate {
    private let dependencies: SettingsDependencies
    private var window: NSWindow?
    private var model: SettingsViewModel?

    public init(dependencies: SettingsDependencies) {
        self.dependencies = dependencies
    }

    public func show(page: SettingsPage?) {
        show(page: page, section: nil)
    }

    public func show(page: SettingsPage?, section: SettingsSection?) {
        if let window, let model {
            if let page { model.selection = page }
            if let section { model.requestScroll(to: section) }
            WindowFactory.present(window)
            if section == .updates { scrollDetailToUpdates() }
            return
        }
        let model = SettingsViewModel(dependencies: dependencies)
        if let page { model.selection = page }
        if let section { model.requestScroll(to: section) }
        let root = SettingsRootView(model: model).localized(dependencies.localizer)
        let window = WindowFactory.makeWindow(
            title: dependencies.localizer[.settingsTitle], content: root, size: NSSize(width: 820, height: 640),
            minSize: NSSize(width: 760, height: 500), autosaveName: "TF2.SettingsWindow"
        )
        window.delegate = self
        window.toolbarStyle = .unified
        self.window = window
        self.model = model
        WindowFactory.present(window)
        if section == .updates { scrollDetailToUpdates() }
        observeTitle()
    }

    /// Scrolls the detail grouped `Form` to its bottom where the Updates section lives, since SwiftUI's
    /// `ScrollViewReader` does not reliably scroll `Form(.grouped)` on macOS.
    private func scrollDetailToUpdates() {
        Task { @MainActor [weak self] in
            for delay in [120, 220] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard let self, let content = self.window?.contentView else { return }
                guard let scrollView = Self.detailScrollView(in: content), let document = scrollView.documentView else { continue }
                let maxY = max(0, document.bounds.height - scrollView.contentView.bounds.height)
                guard maxY > 0 else { continue }
                let bottomRect = NSRect(x: 0, y: document.isFlipped ? max(0, document.bounds.height - 40) : 0, width: 1, height: 40)
                document.scrollToVisible(bottomRect)
                scrollView.contentView.scroll(to: NSPoint(x: 0, y: document.isFlipped ? maxY : 0))
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
        }
    }

    private static func detailScrollView(in root: NSView) -> NSScrollView? {
        var found: [NSScrollView] = []
        func walk(_ view: NSView) {
            if let scroll = view as? NSScrollView { found.append(scroll) }
            for sub in view.subviews { walk(sub) }
        }
        walk(root)
        return found.max { $0.bounds.width < $1.bounds.width }
    }

    private func observeTitle() {
        withObservationTracking { [weak self] in
            guard let self else { return }
            window?.title = dependencies.localizer[.settingsTitle]
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeTitle() }
        }
    }

    public func windowWillClose(_ notification: Notification) {
        model?.cancelRecording()
        model = nil
        window = nil
    }

    /// UI-test hook: makes the window very tall and scrolls the detail pane fully down so bottom
    /// sections (e.g. Paddle) are visible in screenshots. Never runs in production launches.
    public func scrollDetailToBottomForTesting() {
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1200))
            guard let self, let window, let content = window.contentView else { return }
            var frame = window.frame
            frame.size.height = 2000
            window.setFrame(frame, display: true)
            try? await Task.sleep(for: .milliseconds(800))
            func deepestScrollView(in view: NSView) -> NSScrollView? {
                for sub in view.subviews {
                    if let found = deepestScrollView(in: sub) { return found }
                }
                return (view as? NSScrollView).flatMap { $0 }
            }
            guard let scrollView = deepestScrollView(in: content), let document = scrollView.documentView else { return }
            let maxY = max(0, document.bounds.height - scrollView.contentView.bounds.height)
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: maxY))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }
}
