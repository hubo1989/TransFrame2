import AppKit
import Testing
import TFDomain
import TFDomainTestSupport
import TFLocalization
@testable import MenuBarFeature

/// Every status bar row (except separators/info) carries a leading minimal icon (HUBO-71 follow-up).
@Suite("Menu leading icons")
@MainActor
struct MenuIconsTests {
    @Test func everyActionAndSubmenuRowHasAnIcon() {
        let items = MenuBuilder.build(shortcuts: ShortcutSettings(), pinCount: 1, localizer: Localizer(preference: "en"))
        let missing = items.filter { model in
            switch model.kind {
            case .separator, .info: false
            case .action, .submenu: model.systemImage.isEmpty
            }
        }
        #expect(missing.isEmpty, Comment(rawValue: "rows without an icon: \(missing.map(\.title))"))
        // Every symbol must be a real SF Symbol so NSImage actually renders it.
        for model in items where !model.systemImage.isEmpty {
            #expect(NSImage(systemSymbolName: model.systemImage, accessibilityDescription: nil) != nil, Comment(rawValue: model.systemImage))
        }
    }

    @Test func submenusInheritAStableIconAndTimedCapturesUseTheTimer() {
        let items = MenuBuilder.build(shortcuts: ShortcutSettings(), pinCount: 0, localizer: Localizer(preference: "en"))
        let timer = items.first { $0.route == nil && $0.title == Localizer(preference: "en")[.menuCaptureTimer] }
        #expect(timer?.systemImage == "timer")
        let pins = items.first { $0.title == Localizer(preference: "en")[.menuPins] }
        #expect(pins?.systemImage == "pin")
    }
}
