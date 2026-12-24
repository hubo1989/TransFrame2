import Foundation
import Testing
import TFDomain
@testable import TFSystemInfra

@Suite("Sparkle update flow and feed selection (ONB-05)")
struct SparkleUpdaterTests {
    @Test @MainActor func manualUpdateCheckUsesStandardController() {
        let controller = FakeSparkleUpdateController()
        let updater = SparkleUpdater(
            feedURL: URL(string: "https://example.com/appcast.xml")!,
            controller: controller
        )

        updater.checkForUpdates()

        #expect(controller.checkCount == 1)
    }

    @Test @MainActor func manualUpdateCheckDoesNotReenterAnActiveSparkleSession() {
        let controller = FakeSparkleUpdateController()
        controller.isSessionInProgress = true
        let updater = SparkleUpdater(
            feedURL: URL(string: "https://example.com/appcast.xml")!,
            controller: controller
        )

        updater.checkForUpdates()

        #expect(controller.checkCount == 0)
    }

    @Test func derivesOnlyTheDevFeedFromAStableGitHubFeed() {
        let feedURL = URL(string: "https://github.com/hubo1989/TransFrame2/releases/latest/download/appcast.xml")!
        #expect(UpdateFeed.devFeedURL(for: feedURL)?.absoluteString == "https://github.com/hubo1989/TransFrame2/releases/download/dev-channel/appcast.xml")
        let nonGitHub = URL(string: "https://example.com/appcast.xml")!
        #expect(UpdateFeed.devFeedURL(for: nonGitHub) == nil)
    }

    @Test @MainActor func channelSwitchOnlyChangesTheDelegateFeed() {
        let feedURL = URL(string: "https://github.com/hubo1989/TransFrame2/releases/latest/download/appcast.xml")!
        let controller = FakeSparkleUpdateController()
        let updater = SparkleUpdater(feedURL: feedURL, channel: .stable, controller: controller)
        #expect(updater.activeFeedURL?.absoluteString == "https://github.com/hubo1989/TransFrame2/releases/latest/download/appcast.xml")
        updater.setChannel(.dev)
        #expect(updater.channel == .dev)
        #expect(updater.activeFeedURL?.absoluteString == "https://github.com/hubo1989/TransFrame2/releases/download/dev-channel/appcast.xml")
        updater.setChannel(.stable)
        #expect(updater.activeFeedURL == feedURL)
        #expect(controller.checkCount == 0)
    }

    // MARK: Inline flow (HUBO-71)

    @Test @MainActor func inlineCheckRefusedWhileASessionIsRunningReportsUnavailable() {
        let controller = FakeSparkleUpdateController()
        controller.isSessionInProgress = true
        let updater = SparkleUpdater(feedURL: URL(string: "https://example.com/appcast.xml")!, controller: controller)

        updater.updateFlow.check()

        #expect(controller.checkCount == 0)
        #expect(updater.updateFlow.phase == .idle)
        #expect(updater.updateFlow.notice?.kind == .unavailable)
    }

    @Test @MainActor func standardCheckIgnoresTheInlineFlow() {
        let controller = FakeSparkleUpdateController()
        let updater = SparkleUpdater(feedURL: URL(string: "https://example.com/appcast.xml")!, controller: controller)

        updater.checkForUpdates()

        #expect(controller.checkCount == 1)
        #expect(updater.updateFlow.phase == .idle)
        #expect(updater.updateFlow.notice == nil)
    }
}

/// Pure state-machine coverage shared by both surfaces (Settings icon and status bar menu row).
@Suite("Update flow state machine (HUBO-71)")
struct UpdateFlowModelTests {
    @Test @MainActor func walksThroughCheckDownloadAndRelaunch() {
        let model = UpdateFlowModel()
        model.checkStarted()
        #expect(model.phase == .checking)
        model.updateFound(version: "0.0.011")
        #expect(model.phase == .available)
        #expect(model.availableVersion == "0.0.011")
        model.downloadStarted()
        #expect(model.phase == .downloading(progress: nil))
        model.downloadProgress(received: 250, expected: 1_000)
        #expect(model.phase == .downloading(progress: 0.25))
        // Sparkle repeats the callbacks; a missing expected length keeps the last known fraction.
        model.downloadProgress(received: 250, expected: nil)
        #expect(model.phase == .downloading(progress: 0.5))
        model.downloadProgress(received: 500, expected: 1_000)
        #expect(model.phase == .downloading(progress: 1))
        model.extractionStarted()
        model.extractionProgress(0.5)
        #expect(model.phase == .extracting(progress: 0.5))
        model.readyToRelaunch()
        #expect(model.phase == .readyToRelaunch)
        model.installing()
        #expect(model.phase == .installing)
    }

    @Test @MainActor func upToDateAndFailuresReturnToIdleWithANotice() {
        let model = UpdateFlowModel()
        model.checkStarted()
        model.upToDate()
        #expect(model.phase == .idle)
        #expect(model.notice?.kind == .upToDate)
        model.failed("offline")
        #expect(model.phase == .idle)
        #expect(model.notice?.kind == .failed)
        #expect(model.notice?.message == "offline")
        model.clearNotice()
        #expect(model.notice == nil)
    }

    @Test @MainActor func outcomeStaysOnDisplayAfterTheNoticeIsConsumedUntilTheNextCheck() {
        let model = UpdateFlowModel()
        model.checkStarted()
        model.upToDate()
        model.clearNotice() // a host consumed the toast
        #expect(model.phase == .idle)
        #expect(model.outcome?.kind == .upToDate, "the row still needs the result to show it")
        model.unavailable()
        #expect(model.outcome?.kind == .unavailable)
        model.checkStarted()
        #expect(model.outcome == nil, "a new check clears the previous result")
    }

    @Test @MainActor func iconTapsAreForwardedOnlyInTheMatchingPhase() {
        final class RecordingDriver: UpdateFlowDriving {
            var checks = 0, installs = 0, relaunches = 0
            func checkForUpdatesInline() { checks += 1 }
            func installAvailableUpdate() { installs += 1 }
            func relaunchToInstallUpdate() { relaunches += 1 }
        }
        let driver = RecordingDriver()
        let model = UpdateFlowModel(driver: driver)
        model.confirmUpdate()
        model.confirmRestart()
        #expect(driver.checks == 0 && driver.installs == 0 && driver.relaunches == 0)
        model.check()
        #expect(driver.checks == 1)
        // While the check runs (or an update waits), the icon never starts another check.
        model.checkStarted()
        model.check()
        model.updateFound(version: "1")
        model.check()
        #expect(driver.checks == 1)
        model.confirmUpdate()
        #expect(driver.installs == 1)
        model.readyToRelaunch()
        model.confirmRestart()
        #expect(driver.relaunches == 1)
    }
}

@MainActor
private final class FakeSparkleUpdateController: SparkleUpdateControlling {
    var canCheckForUpdates = true
    var isSessionInProgress = false
    private(set) var checkCount = 0

    func checkForUpdates(_ sender: Any?) {
        checkCount += 1
    }
}
