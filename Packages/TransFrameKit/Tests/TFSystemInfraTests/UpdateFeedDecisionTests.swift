import Foundation
import Testing
import TFDomain
@testable import TFSystemInfra

@Suite("Update check outcome (ONB-05)")
struct UpdateFeedDecisionTests {
    private func feed(_ builds: [Int]) -> Data {
        let items = builds.map { "<item><sparkle:version>\($0)</sparkle:version><enclosure url=\"x\" /></item>" }.joined()
        return Data("<?xml version=\"1.0\"?><rss><channel>\(items)</channel></rss>".utf8)
    }

    @Test func missingFeedBeforeFirstReleaseIsUpToDate() {
        #expect(UpdateFeedDecision.outcome(status: 404, body: Data(), currentBuild: 40, currentVersion: "2.0.0") == .upToDate(version: "2.0.0"))
    }

    @Test func sameOrOlderBuildIsUpToDate() {
        #expect(UpdateFeedDecision.outcome(status: 200, body: feed([38, 40]), currentBuild: 40, currentVersion: "2.0.0") == .upToDate(version: "2.0.0"))
        #expect(UpdateFeedDecision.outcome(status: 200, body: feed([]), currentBuild: 40, currentVersion: "2.0.0") == .upToDate(version: "2.0.0"))
    }

    @Test func newerBuildHandsOverToSparkle() {
        #expect(UpdateFeedDecision.outcome(status: 200, body: feed([41]), currentBuild: 40, currentVersion: "2.0.0") == .updateAvailable)
        let attribute = Data("<rss><channel><item><enclosure sparkle:version=\"50\" url=\"x\"/></item></channel></rss>".utf8)
        #expect(UpdateFeedDecision.outcome(status: 200, body: attribute, currentBuild: 40, currentVersion: "2.0.0") == .updateAvailable)
    }

    @Test func serverErrorsAndNonFeedsAreUnavailable() {
        #expect(UpdateFeedDecision.outcome(status: 503, body: Data(), currentBuild: 1, currentVersion: "2.0.0") == .unavailable)
        let portal = Data("<html>captive portal</html>".utf8)
        #expect(UpdateFeedDecision.outcome(status: 200, body: portal, currentBuild: 1, currentVersion: "2.0.0") == .unavailable)
    }

    @Test func appcastWithShortVersionStringMatchesCurrentOrNewerBuild() {
        let appcast = Data("""
        <?xml version="1.0" encoding="utf-8"?>
        <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
          <channel>
            <title>TransFrame 2</title>
            <item>
              <title>0.0.005</title>
              <sparkle:version>90</sparkle:version>
              <sparkle:shortVersionString>0.0.005</sparkle:shortVersionString>
              <enclosure url="https://github.com/hubo1989/TransFrame2/releases/download/v0.0.005/TransFrame2.dmg" />
            </item>
          </channel>
        </rss>
        """.utf8)
        #expect(UpdateFeedDecision.outcome(status: 200, body: appcast, currentBuild: 90, currentVersion: "0.0.005") == .upToDate(version: "0.0.005"))
        #expect(UpdateFeedDecision.outcome(status: 200, body: appcast, currentBuild: 91, currentVersion: "0.0.006") == .upToDate(version: "0.0.006"))
        #expect(UpdateFeedDecision.outcome(status: 200, body: appcast, currentBuild: 89, currentVersion: "0.0.004") == .updateAvailable)
    }

    @Test func derivesGitHubLatestReleaseURLFromFeed() {
        let feedURL = URL(string: "https://github.com/hubo1989/TransFrame2/releases/latest/download/appcast.xml")!
        #expect(UpdateFeedDecision.githubLatestReleaseURL(for: feedURL)?.absoluteString == "https://github.com/hubo1989/TransFrame2/releases/latest")
        #expect(UpdateFeedDecision.devFeedURL(for: feedURL)?.absoluteString == "https://github.com/hubo1989/TransFrame2/releases/download/dev-channel/appcast.xml")
        #expect(UpdateFeedDecision.githubReleasesAPIURL(for: feedURL)?.absoluteString == "https://api.github.com/repos/hubo1989/TransFrame2/releases?per_page=10")
        let nonGitHub = URL(string: "https://example.com/appcast.xml")!
        #expect(UpdateFeedDecision.githubLatestReleaseURL(for: nonGitHub) == nil)
        #expect(UpdateFeedDecision.devFeedURL(for: nonGitHub) == nil)
        #expect(UpdateFeedDecision.githubReleasesAPIURL(for: nonGitHub) == nil)
    }

    @Test func githubReleasesArrayEvaluatesStableAndDevChannels() {
        let payload = Data("""
        [
          {"tag_name": "dev-channel", "draft": false, "prerelease": true},
          {"tag_name": "v0.0.010", "draft": true, "prerelease": true},
          {"tag_name": "v0.0.009", "draft": false, "prerelease": true},
          {"tag_name": "v0.0.008", "draft": false, "prerelease": false}
        ]
        """.utf8)
        #expect(UpdateFeedDecision.outcomeFromGitHubReleases(
            status: 200, body: payload, currentVersion: "0.0.008", includePrereleases: false
        ) == .upToDate(version: "0.0.008"))
        #expect(UpdateFeedDecision.outcomeFromGitHubReleases(
            status: 200, body: payload, currentVersion: "0.0.008", includePrereleases: true
        ) == .updateAvailable)
        #expect(UpdateFeedDecision.outcomeFromGitHubReleases(
            status: 200, body: payload, currentVersion: "0.0.009", includePrereleases: true
        ) == .upToDate(version: "0.0.009"))
        #expect(UpdateFeedDecision.outcomeFromGitHubReleases(
            status: 404, body: Data(), currentVersion: "0.0.009", includePrereleases: true
        ) == .upToDate(version: "0.0.009"))
        #expect(UpdateFeedDecision.outcomeFromGitHubReleases(
            status: 500, body: Data(), currentVersion: "0.0.009", includePrereleases: true
        ) == .unavailable)
    }

    @Test @MainActor func updaterSwitchesBetweenStableAndDevFeedsAndFallbacks() async {
        let feedURL = URL(string: "https://github.com/hubo1989/TransFrame2/releases/latest/download/appcast.xml")!
        let stub = StubUpdateTransport { request throws(AppError) in
            if request.url.absoluteString.contains("/releases/download/dev-channel/appcast.xml") {
                throw AppError.engine(.unreachable(.updateFeed))
            }
            #expect(request.url.absoluteString == "https://api.github.com/repos/hubo1989/TransFrame2/releases?per_page=10")
            #expect(request.headers["Accept"] == "application/vnd.github+json")
            let releases = Data(#"[{"tag_name":"v0.0.009","draft":false,"prerelease":true}]"#.utf8)
            return HTTPResponse(status: 200, headers: [:], body: releases)
        }
        let updater = SparkleUpdater(feedURL: feedURL, channel: .stable, currentBuild: 102, currentVersion: "0.0.008", transport: stub)
        #expect(updater.activeFeedURL?.absoluteString == "https://github.com/hubo1989/TransFrame2/releases/latest/download/appcast.xml")
        updater.setChannel(.dev)
        #expect(updater.channel == .dev)
        #expect(updater.activeFeedURL?.absoluteString == "https://github.com/hubo1989/TransFrame2/releases/download/dev-channel/appcast.xml")
        let outcome = await updater.checkForUpdates()
        #expect(outcome == .updateAvailable)
        #expect(stub.requestURLs.count == 3) // 2 dev appcast attempts + 1 GitHub releases API fallback
    }

    @Test func githubLatestJSONComparesVersionsAccurately() {
        let latest8 = Data(#"{"id":1,"tag_name":"v0.0.008"}"#.utf8)
        let latest9 = Data(#"{"id":2,"tag_name":"v0.0.009"}"#.utf8)
        let latestRC = Data(#"{"id":3,"tag_name":"v0.0.008-rc.1"}"#.utf8)
        #expect(UpdateFeedDecision.outcomeFromGitHubLatest(status: 200, body: latest8, currentVersion: "0.0.008") == .upToDate(version: "0.0.008"))
        #expect(UpdateFeedDecision.outcomeFromGitHubLatest(status: 200, body: latest8, currentVersion: "0.0.8") == .upToDate(version: "0.0.8"))
        #expect(UpdateFeedDecision.outcomeFromGitHubLatest(status: 200, body: latest8, currentVersion: "0.0.009") == .upToDate(version: "0.0.009"))
        #expect(UpdateFeedDecision.outcomeFromGitHubLatest(status: 200, body: latest9, currentVersion: "0.0.008") == .updateAvailable)
        #expect(UpdateFeedDecision.outcomeFromGitHubLatest(status: 200, body: latestRC, currentVersion: "0.0.008") == .upToDate(version: "0.0.008"))
        #expect(UpdateFeedDecision.outcomeFromGitHubLatest(status: 200, body: latest8, currentVersion: "0.0.008-rc.1") == .updateAvailable)
        #expect(UpdateFeedDecision.outcomeFromGitHubLatest(status: 404, body: Data(), currentVersion: "0.0.008") == .upToDate(version: "0.0.008"))
        #expect(UpdateFeedDecision.outcomeFromGitHubLatest(status: 503, body: Data(), currentVersion: "0.0.008") == .unavailable)
    }

    @Test @MainActor func updaterFallsBackToGitHubLatestWhenAppcastCDNFails() async {
        let feedURL = URL(string: "https://github.com/hubo1989/TransFrame2/releases/latest/download/appcast.xml")!
        let stub = StubUpdateTransport { request throws(AppError) in
            if request.url.path.hasSuffix("/appcast.xml") {
                throw AppError.engine(.unreachable(.updateFeed))
            }
            #expect(request.url.absoluteString == "https://github.com/hubo1989/TransFrame2/releases/latest")
            #expect(request.headers["Accept"] == "application/json")
            return HTTPResponse(status: 200, headers: [:], body: Data(#"{"tag_name":"v0.0.008"}"#.utf8))
        }
        let updater = SparkleUpdater(feedURL: feedURL, currentBuild: 102, currentVersion: "0.0.008", transport: stub)
        let outcome = await updater.checkForUpdates()
        #expect(outcome == .upToDate(version: "0.0.008"))
        #expect(stub.requestURLs.count == 3) // 2 appcast attempts + 1 GitHub latest fallback
    }

    @Test @MainActor func updaterRetriesTransientAppcastFailureBeforeFallback() async {
        let feedURL = URL(string: "https://github.com/hubo1989/TransFrame2/releases/latest/download/appcast.xml")!
        let appcast = feed([102])
        let stub = StubUpdateTransport { request throws(AppError) in
            if request.attempt == 1 { throw AppError.engine(.unreachable(.updateFeed)) }
            return HTTPResponse(status: 200, headers: [:], body: appcast)
        }
        let updater = SparkleUpdater(feedURL: feedURL, currentBuild: 102, currentVersion: "0.0.008", transport: stub)
        let outcome = await updater.checkForUpdates()
        #expect(outcome == .upToDate(version: "0.0.008"))
        #expect(stub.requestURLs.count == 2)
    }
}

private final class StubUpdateTransport: HTTPTransport, @unchecked Sendable {
    struct Call {
        let url: URL
        let headers: [String: String]
        let attempt: Int
    }
    private let handler: @Sendable (Call) throws(AppError) -> HTTPResponse
    private(set) var requestURLs: [URL] = []

    init(handler: @escaping @Sendable (Call) throws(AppError) -> HTTPResponse) {
        self.handler = handler
    }

    func send(_ request: HTTPRequest, engine: EngineID) async throws(AppError) -> HTTPResponse {
        requestURLs.append(request.url)
        return try handler(Call(url: request.url, headers: request.headers, attempt: requestURLs.count))
    }
}
