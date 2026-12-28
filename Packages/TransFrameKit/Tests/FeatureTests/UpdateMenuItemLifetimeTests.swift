import AppKit
import Testing
import TFDomain
import TFDomainTestSupport
import TFLocalization
import TFWorkspaceUI
@testable import MenuBarFeature

@MainActor
private final class MenuRouter: AppRouting {
    func route(_ route: AppRoute) {}
}

@Suite("Menu update item lifetime")
@MainActor
struct UpdateMenuItemLifetimeTests {
    @Test func coordinatorRetainsTheUpdateController() {
        let model = UpdateFlowModel()
        var controller: UpdateMenuItem? = UpdateMenuItem(
            model: model, localizer: Localizer(preference: "en"), appVersion: "1.0", onToast: { _ in }
        )
        weak let weakController = controller
        let coordinator = MenuBarCoordinator(
            settings: FakeSettings(), localizer: Localizer(preference: "en"), router: MenuRouter(), image: nil,
            pinCount: { 0 }, canPolish: { _ in false },
            updateItem: RetainedMenuItem(item: controller!.item, owner: controller!)
        )

        controller = nil

        #expect(weakController != nil)
        #expect(weakController?.item.view != nil)
        withExtendedLifetime(coordinator) {}
    }

    @Test func activatingUpdateRowInvokesSelectCallback() {
        let model = UpdateFlowModel()
        var selected = 0
        let controller = UpdateMenuItem(
            model: model, localizer: Localizer(preference: "en"), appVersion: "1.0",
            onSelect: { selected += 1 }
        )

        controller.activate()

        #expect(selected == 1)
    }

    @Test func statusBarMenuItemsStayIconlessForTextAlignment() {
        let coordinator = MenuBarCoordinator(
            settings: FakeSettings(), localizer: Localizer(preference: "en"), router: MenuRouter(), image: nil,
            pinCount: { 0 }, canPolish: { _ in false }
        )
        coordinator.rebuild()
        #expect(!coordinator.menu.items.isEmpty)
        #expect(coordinator.menu.items.allSatisfy { $0.image == nil })
    }
}
