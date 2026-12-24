import AppKit
import SwiftUI
import TFDesignSystem
import TFDomain
import TFLocalization
import TFWorkspaceUI

// MARK: - Menu model (pure; APP-02, APP-03, N-12)

public struct MenuItemModel: Equatable {
    public enum Kind: Equatable {
        case action(AppRoute)
        case submenu([MenuItemModel])
        case separator
        case info
    }

    public let title: String
    public let kind: Kind
    /// Display string of the global shortcut (shown as a key equivalent).
    public let shortcut: GlobalShortcut?
    /// Local key equivalent (for items without a global shortcut, e.g. ⌘O, ⌘,).
    public let keyEquivalent: (key: String, modifiers: ShortcutModifiers)?
    public let isEnabled: Bool
    /// Leading SF Symbol (minimal style); every row carries one (HUBO-71 follow-up).
    public let systemImage: String

    public init(
        title: String, kind: Kind, shortcut: GlobalShortcut? = nil,
        keyEquivalent: (key: String, modifiers: ShortcutModifiers)? = nil, isEnabled: Bool = true,
        systemImage: String? = nil
    ) {
        self.title = title
        self.kind = kind
        self.shortcut = shortcut
        self.keyEquivalent = keyEquivalent
        self.isEnabled = isEnabled
        self.systemImage = systemImage ?? Self.defaultSystemImage(for: kind)
    }

    /// Icons for action rows and submenu parents; separators and info rows have none.
    static func defaultSystemImage(for kind: Kind) -> String {
        switch kind {
        case .separator, .info: ""
        case .action(let route): MenuIcons.symbol(for: route)
        case .submenu(let children): children.first?.systemImage ?? ""
        }
    }

    public static let separator = MenuItemModel(title: "", kind: .separator)

    public static func == (lhs: MenuItemModel, rhs: MenuItemModel) -> Bool {
        lhs.title == rhs.title && lhs.kind == rhs.kind && lhs.shortcut == rhs.shortcut && lhs.isEnabled == rhs.isEnabled
            && lhs.keyEquivalent?.key == rhs.keyEquivalent?.key && lhs.keyEquivalent?.modifiers == rhs.keyEquivalent?.modifiers
            && lhs.systemImage == rhs.systemImage
    }

    public var route: AppRoute? { if case .action(let route) = kind { route } else { nil } }
}

public struct BackgroundExportMenuStatus: Equatable, Sendable {
    public let statusText: String
    public let canCancel: Bool

    public init(statusText: String, canCancel: Bool = true) {
        self.statusText = statusText
        self.canCancel = canCancel
    }
}

public enum MenuBuilder {
    /// Builds the native menu model from the current shortcuts, language and pin count.
    @MainActor
    public static func build(
        shortcuts: ShortcutSettings, pinCount: Int, localizer l: Localizer, polishEnabled: Bool? = nil,
        backgroundExport: BackgroundExportMenuStatus? = nil
    ) -> [MenuItemModel] {
        let pins: [MenuItemModel] = [
            MenuItemModel(title: l[.menuPinsRestoreInteractions], kind: .action(.restorePinInteractions), isEnabled: pinCount > 0),
            MenuItemModel(title: l[.menuPinsShowAll], kind: .action(.showAllPins), isEnabled: pinCount > 0),
        ]
        let timedCaptures = CaptureDelay.allCases.map { delay in
            MenuItemModel(title: l.string(.captureTimerSeconds, delay.rawValue), kind: .action(.captureAfter(delay)))
        }
        let aspectRatios = CaptureAspectRatio.allCases.map { ratio in
            MenuItemModel(title: ratio.rawValue, kind: .action(.captureWithRatio(ratio)))
        }
        let collageLayouts: [MenuItemModel] = [
            MenuItemModel(title: l[.menuCollageHorizontal], kind: .action(.openCollage(.horizontal))),
            MenuItemModel(title: l[.menuCollageVertical], kind: .action(.openCollage(.vertical))),
            MenuItemModel(title: l[.menuCollageGrid], kind: .action(.openCollage(.grid))),
        ]
        var items: [MenuItemModel] = [
            MenuItemModel(title: l[.menuCaptureRegion], kind: .action(.capture(.region)), shortcut: shortcuts[.selection]),
            MenuItemModel(title: l[.menuCaptureFullScreen], kind: .action(.capture(.fullDisplay)), shortcut: shortcuts[.fullScreen]),
            MenuItemModel(title: l[.menuCaptureTranslate], kind: .action(.capture(.regionThenTranslate)), shortcut: shortcuts[.translationMode]),
            MenuItemModel(title: l[.menuCaptureScroll], kind: .action(.capture(.scroll)), shortcut: shortcuts[.scrollCapture]),
            MenuItemModel(title: l[.menuCaptureTimer], kind: .submenu(timedCaptures), systemImage: "timer"),
            MenuItemModel(title: l[.menuCaptureRatio], kind: .submenu(aspectRatios)),
            MenuItemModel(title: l[.menuScreenRuler], kind: .action(.capture(.screenRuler))),
            .separator,
            MenuItemModel(title: l[.menuTranslateSelection], kind: .action(.translateSelectedText), shortcut: shortcuts[.textSelectionTranslation]),
            MenuItemModel(title: l[.menuTranslateAndInsert], kind: .action(.translateAndInsert), shortcut: shortcuts[.translateAndInsert]),
            .separator,
            MenuItemModel(title: l[.menuPickColor], kind: .action(.pickColor), shortcut: shortcuts[.pickColor]),
            MenuItemModel(title: l[.menuOpenImage], kind: .action(.openImage(nil)), keyEquivalent: ("o", [.command])),
            MenuItemModel(title: l[.menuCollage], kind: .submenu(collageLayouts)),
            .separator,
            MenuItemModel(title: l[.menuHistory], kind: .action(.openHistory(nil)), keyEquivalent: ("h", [.command, .shift])),
            MenuItemModel(title: l[.menuColorHistory], kind: .action(.openColorHistory)),
            MenuItemModel(title: pinCount > 0 ? l.string(.menuPinsCount, pinCount) : l[.menuPins], kind: .submenu(pins), systemImage: "pin"),
            .separator,
            MenuItemModel(title: l[.menuSettings], kind: .action(.openSettings(nil)), keyEquivalent: (",", [.command])),
            MenuItemModel(title: l[.menuAbout], kind: .action(.openAbout)),
            .separator,
            MenuItemModel(title: l[.menuQuit], kind: .action(.quit), keyEquivalent: ("q", [.command])),
        ]
        if let polishEnabled, let index = items.firstIndex(where: { $0.route == .translateAndInsert }) {
            items.insert(
                MenuItemModel(
                    title: l[.menuPolishSelection], kind: .action(.polishSelection),
                    shortcut: shortcuts[.polishSelection], isEnabled: polishEnabled
                ),
                at: index + 1
            )
        }
        if let backgroundExport {
            var prefix: [MenuItemModel] = [MenuItemModel(title: backgroundExport.statusText, kind: .info)]
            if backgroundExport.canCancel {
                prefix.append(MenuItemModel(title: l[.menuCancelMarkdownExport], kind: .action(.cancelMarkdownExport)))
            }
            prefix.append(.separator)
            items.insert(contentsOf: prefix, at: 0)
        }
        return items
    }
}

// MARK: - Coordinator

@MainActor
public protocol MenuBarCoordinating: AnyObject {
    func install()
    func rebuild()
    func updateBackgroundExport(_ status: BackgroundExportMenuStatus?)
}

public extension MenuBarCoordinating {
    func updateBackgroundExport(_ status: BackgroundExportMenuStatus?) {}
}

/// Keeps a native menu item's target/controller alive for as long as the coordinator owns the item.
public struct RetainedMenuItem {
    public let item: NSMenuItem
    private let owner: AnyObject

    public init(item: NSMenuItem, owner: AnyObject) {
        self.item = item
        self.owner = owner
    }
}

/// Owns the status item and its native menu (D14). The menu is rebuilt every time it opens, so
/// language and shortcut changes always show up immediately (APP-03).
@MainActor
public final class MenuBarCoordinator: NSObject, MenuBarCoordinating, NSMenuDelegate {
    private let settings: any SettingsProviding
    private let localizer: Localizer
    private let router: any AppRouting
    private let pinCount: () -> Int
    private let image: NSImage?
    private let canPolish: ((SettingsSnapshot) async -> Bool)?
    private var polishEnabled = false
    private var backgroundExportStatus: BackgroundExportMenuStatus?
    private var polishTask: Task<Void, Never>?
    private var statusItem: NSStatusItem?
    private let menu = NSMenu()
    public private(set) var currentModel: [MenuItemModel] = []

    /// Native row placed before "About" (HUBO-71); supplied by the composition root so this module stays
    /// agnostic of the update flow.
    private let updateItem: RetainedMenuItem?

    public init(
        settings: any SettingsProviding, localizer: Localizer, router: any AppRouting, image: NSImage?,
        pinCount: @escaping () -> Int, canPolish: ((SettingsSnapshot) async -> Bool)? = nil,
        updateItem: RetainedMenuItem? = nil
    ) {
        self.settings = settings
        self.localizer = localizer
        self.router = router
        self.image = image
        self.pinCount = pinCount
        self.canPolish = canPolish
        self.updateItem = updateItem
    }

    public func install() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = image
        item.button?.image?.isTemplate = true
        item.button?.imagePosition = .imageOnly
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        statusItem = item
        rebuild()
    }

    public func menuNeedsUpdate(_ menu: NSMenu) {
        rebuild()
        guard let canPolish else { return }
        polishTask?.cancel()
        let snapshot = settings.snapshot
        polishTask = Task { [weak self] in
            let available = await canPolish(snapshot)
            guard let self, !Task.isCancelled, self.settings.snapshot == snapshot else { return }
            self.polishEnabled = available
            let item = menu.items.first { ($0.representedObject as? RouteBox)?.route == .polishSelection }
            item?.isEnabled = available
            item?.toolTip = available ? nil : localizer[.aiUnavailable]
        }
    }

    public func updateBackgroundExport(_ status: BackgroundExportMenuStatus?) {
        guard backgroundExportStatus != status else { return }
        backgroundExportStatus = status
        if let status {
            statusItem?.button?.image = NSImage(systemSymbolName: "doc.text.magnifyingglass", accessibilityDescription: localizer[.appName])
            statusItem?.button?.image?.isTemplate = true
            statusItem?.button?.toolTip = status.statusText
        } else {
            statusItem?.button?.image = image
            statusItem?.button?.image?.isTemplate = true
            statusItem?.button?.toolTip = localizer[.appName]
        }
        rebuild()
    }

    public func rebuild() {
        currentModel = MenuBuilder.build(
            shortcuts: settings.shortcuts, pinCount: pinCount(), localizer: localizer,
            polishEnabled: canPolish.map { _ in polishEnabled },
            backgroundExport: backgroundExportStatus
        )
        statusItem?.button?.setAccessibilityLabel(localizer[.appName])
        if backgroundExportStatus == nil {
            statusItem?.button?.toolTip = localizer[.appName]
        }
        menu.removeAllItems()
        for model in currentModel {
            if let updateItem, model.route == .openAbout { menu.addItem(updateItem.item) }
            menu.addItem(makeItem(model))
        }
    }

    private func makeItem(_ model: MenuItemModel) -> NSMenuItem {
        switch model.kind {
        case .separator:
            return .separator()
        case .info:
            let item = NSMenuItem(title: model.title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            return item
        case .submenu(let children):
            let item = NSMenuItem(title: model.title, action: nil, keyEquivalent: "")
            item.image = MenuIcons.menuImage(model.systemImage)
            let submenu = NSMenu(title: model.title)
            submenu.autoenablesItems = false
            for child in children { submenu.addItem(makeItem(child)) }
            item.submenu = submenu
            return item
        case .action(let route):
            let item = NSMenuItem(title: model.title, action: #selector(performRoute(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = RouteBox(route)
            item.isEnabled = model.isEnabled
            item.image = MenuIcons.menuImage(model.systemImage)
            if let shortcut = model.shortcut, let key = shortcut.keyEquivalent {
                item.keyEquivalent = key
                item.keyEquivalentModifierMask = shortcut.modifiers.eventFlags
            } else if let equivalent = model.keyEquivalent {
                item.keyEquivalent = equivalent.key
                item.keyEquivalentModifierMask = equivalent.modifiers.eventFlags
            }
            return item
        }
    }

    @objc private func performRoute(_ sender: NSMenuItem) {
        guard let box = sender.representedObject as? RouteBox else { return }
        router.route(box.route)
    }

    /// Triggers a menu action by route; used by tests and accessibility automation.
    public func activate(_ route: AppRoute) { router.route(route) }
}

private final class RouteBox: NSObject {
    let route: AppRoute
    init(_ route: AppRoute) { self.route = route }
}

extension ShortcutModifiers {
    var eventFlags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if contains(.command) { flags.insert(.command) }
        if contains(.shift) { flags.insert(.shift) }
        if contains(.option) { flags.insert(.option) }
        if contains(.control) { flags.insert(.control) }
        return flags
    }
}

// MARK: - Leading icons (HUBO-71 follow-up)

/// One minimal, line-style SF Symbol per route so every status bar row carries a leading icon.
enum MenuIcons {
    static func symbol(for route: AppRoute) -> String {
        switch route {
        case .capture(.region): "viewfinder"
        case .capture(.fullDisplay): "rectangle.inset.filled"
        case .capture(.regionThenTranslate): "character.bubble"
        case .capture(.scroll): "arrow.up.arrow.down"
        case .captureAfter: "timer"
        case .capture: "viewfinder"
        case .captureWithRatio: "aspectratio"
        case .pickColor: "eyedropper"
        case .openImage: "photo"
        case .openCollage: "square.grid.2x2"
        case .translateSelectedText: "textformat"
        case .translateAndInsert: "text.insert"
        case .polishSelection: "sparkles"
        case .openEditor: "square.and.pencil"
        case .pin, .restorePinInteractions, .showAllPins: "pin"
        case .openHistory: "clock"
        case .openColorHistory: "paintpalette"
        case .openSettings: "gearshape"
        case .openOnboarding: "hand.wave"
        case .openAbout: "info.circle"
        case .checkForUpdates: "arrow.triangle.2.circlepath"
        case .cancelMarkdownExport: "xmark.circle"
        case .quit: "rectangle.portrait.and.arrow.right"
        }
    }

    static func menuImage(_ symbol: String) -> NSImage? {
        guard !symbol.isEmpty, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) else { return nil }
        image.isTemplate = true
        return image
    }
}
