import AppKit
import Testing
import TFDesignSystem
import TFDomain
import TFDomainTestSupport
import TFLocalization
import TFWorkspaceUI
@testable import MenuBarFeature

@MainActor
private final class MenuRouter: AppRouting {
    func route(_ route: AppRoute) {}
}

@MainActor
private final class StubUpdateDriver: UpdateFlowDriving {
    var relaunchCount = 0
    func checkForUpdatesInline() {}
    func installAvailableUpdate() {}
    func relaunchToInstallUpdate() { relaunchCount += 1 }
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
        var restarted = 0
        let controller = UpdateMenuItem(
            model: model, localizer: Localizer(preference: "en"), appVersion: "1.0",
            onSelect: { selected += 1 },
            onRestart: { restarted += 1 }
        )

        controller.activate()

        #expect(selected == 1)
        #expect(restarted == 0)
    }

    @Test func readyToRelaunchActivatesRestartInPlaceWithoutOpeningSettings() {
        let model = UpdateFlowModel()
        var selected = 0
        var restarted = 0
        let controller = UpdateMenuItem(
            model: model, localizer: Localizer(preference: "en"), appVersion: "0.0.012",
            onSelect: { selected += 1 },
            onRestart: { restarted += 1 }
        )

        model.updateFound(version: "0.0.013")
        model.readyToRelaunch()
        controller.activate()

        #expect(restarted == 1)
        #expect(selected == 0)
    }

    @Test func readyToRelaunchTriggersDirectRelaunchWithoutAlert() {
        let driver = StubUpdateDriver()
        let model = UpdateFlowModel(driver: driver)
        let l10n = Localizer(preference: "en")
        var selected = 0
        let controller = UpdateMenuItem(
            model: model, localizer: l10n, appVersion: "0.001.001",
            onSelect: { selected += 1 }
        )

        model.updateFound(version: "0.001.002")
        model.readyToRelaunch()
        controller.activate()

        #expect(driver.relaunchCount == 1)
        #expect(selected == 0)

        UpdateFlowPresentation.confirmRestart(model, localizer: l10n)
        #expect(driver.relaunchCount == 2)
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

    @Test func accessibleRowExposesLabelAndPressAction() throws {
        let model = UpdateFlowModel()
        let l10n = Localizer(preference: "en")
        var selected = 0
        let controller = UpdateMenuItem(
            model: model, localizer: l10n, appVersion: "0.0.012",
            onSelect: { selected += 1 }
        )
        let hostView = try #require(controller.item.view)

        #expect(controller.item.title == l10n[.updateIconCheck])
        #expect(controller.item.target === controller)
        #expect(controller.item.action != nil)
        #expect(hostView.isAccessibilityElement())
        #expect(hostView.accessibilityRole() == .menuItem)
        #expect(hostView.accessibilityLabel() == l10n[.updateIconCheck])

        model.checkStarted()
        model.upToDate()
        #expect(hostView.accessibilityLabel() == "\(l10n[.updateIconCheck]), \(l10n[.updateOutcomeUpToDate])")

        #expect(hostView.accessibilityPerformPress())
        #expect(selected == 1)

        if let action = controller.item.action {
            _ = (controller.item.target as AnyObject?)?.perform(action, with: controller.item)
        }
        #expect(selected == 2)
    }

    @Test func failureNoticeStillProducesToastWithoutSettingsOpen() async {
        let model = UpdateFlowModel()
        let l10n = Localizer(preference: "en")
        var toasts: [ToastModel] = []
        let controller = UpdateMenuItem(
            model: model, localizer: l10n, appVersion: "0.0.012",
            onToast: { toasts.append($0) }
        )

        model.checkStarted()
        model.failed("network offline")
        for _ in 0..<50 where toasts.isEmpty { await Task.yield() }

        #expect(toasts.count == 1)
        #expect(toasts.first?.kind == .error)
        #expect(toasts.first?.message.contains("network offline") == true)
        #expect(model.notice == nil)
        #expect(model.outcome?.kind == .failed)

        // Non-failure notices stay available for Settings → General when open.
        model.checkStarted()
        model.upToDate()
        for _ in 0..<10 { await Task.yield() }
        #expect(toasts.count == 1)
        #expect(model.notice?.kind == .upToDate)
        withExtendedLifetime(controller) {}
    }
}
