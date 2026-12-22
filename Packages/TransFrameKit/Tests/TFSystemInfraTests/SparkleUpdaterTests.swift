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
