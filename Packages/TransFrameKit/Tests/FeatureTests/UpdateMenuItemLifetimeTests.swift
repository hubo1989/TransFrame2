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
        // The row is a view item (it must not dismiss the menu on tap); its hosted view is what stays alive.
        #expect(weakController?.item.view != nil)
        withExtendedLifetime(coordinator) {}
    }
}
