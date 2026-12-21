import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import LocalAuthentication
import os
import PermissionFlow
import Sparkle
import TFDomain

// MARK: - Permissions (SET-02, ONB-02, ONB-03, CAP-20, TXT-13)

@MainActor
public final class PermissionService: PermissionChecking, PermissionGuiding {
    private var controllers: [PermissionKind: PermissionFlowController] = [:]
    private let appURL: URL

    public init(appURL: URL) {
        self.appURL = appURL
    }

    public func isGranted(_ kind: PermissionKind) async -> Bool { Self.check(kind) }

    public static func check(_ kind: PermissionKind) -> Bool {
        switch kind {
        case .screenRecording: CGPreflightScreenCaptureAccess()
        case .accessibility: AXIsProcessTrusted()
        }
    }

    /// Drag-to-authorize guide; polls until granted (the only allowed polling, SPEC §01 §6) for up to 60 s.
    public func guide(_ kind: PermissionKind, from sourceFrame: CGRect?) async -> Bool {
        if Self.check(kind) { return true }
        if kind == .screenRecording { CGRequestScreenCaptureAccess() }
        let controller = controllers[kind] ?? PermissionFlowController()
        controllers[kind] = controller
        controller.authorize(pane: kind.pane, suggestedAppURLs: [appURL], sourceFrameInScreen: sourceFrame)
        for _ in 0..<300 {
            do { try await Task.sleep(for: .milliseconds(200)) } catch { break }
            if Self.check(kind) {
                controller.closePanel(returnToPreviousApp: true)
                return true
            }
        }
        controller.closePanel()
        return Self.check(kind)
    }

    public func openSystemSettings(_ pane: SystemSettingsPane) {
        let kind: PermissionKind = pane == .screenRecording ? .screenRecording : .accessibility
        NSWorkspace.shared.open(kind.pane.settingsURL)
    }
}

private extension PermissionKind {
    var pane: PermissionFlowPane { self == .screenRecording ? .screenRecording : .accessibility }
}

// MARK: - Updates (ONB-05). Sparkle starts only after onboarding (APP-07) and only with a configured feed.

private final class SparkleFeedDelegate: NSObject, SPUUpdaterDelegate, Sendable {
    private let feedURLStringBox: OSAllocatedUnfairLock<String?>

    init(initialFeedURL: URL?) {
        feedURLStringBox = OSAllocatedUnfairLock(initialState: initialFeedURL?.absoluteString)
    }

    func updateFeedURL(_ url: URL?) {
        feedURLStringBox.withLock { $0 = url?.absoluteString }
    }

    func feedURLString(for updater: SPUUpdater) -> String? {
        feedURLStringBox.withLock { $0 }
    }
}

@MainActor
public final class SparkleUpdater: AppUpdating {
    private var controller: SPUStandardUpdaterController?
    private let delegate: SparkleFeedDelegate
    private let isConfigured: Bool
    private let stableFeedURL: URL?
    private let devFeedURL: URL?
    public private(set) var channel: UpdateChannel
    private let currentBuild: Int
    private let currentVersion: String
    private let transport: (any HTTPTransport)?
    private let enableSparkleController: Bool
    private let retryDelay: Duration

    public init(bundle: Bundle, channel: UpdateChannel = .stable, transport: (any HTTPTransport)? = nil) {
        let feed = bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String ?? ""
        let key = bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
        isConfigured = !feed.isEmpty && !key.isEmpty
        let stableURL = URL(string: feed)
        stableFeedURL = stableURL
        let explicitDevFeed = (bundle.object(forInfoDictionaryKey: "TFDevUpdateFeedURL") as? String)
            .flatMap { $0.isEmpty ? nil : URL(string: $0) }
        devFeedURL = explicitDevFeed ?? stableURL.flatMap(UpdateFeedDecision.devFeedURL(for:))
        self.channel = channel
        delegate = SparkleFeedDelegate(initialFeedURL: channel == .dev ? (devFeedURL ?? stableURL) : stableURL)
        currentBuild = Int(bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "") ?? 0
        currentVersion = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        self.transport = transport
        enableSparkleController = true
        retryDelay = .milliseconds(400)
    }

    init(
        feedURL: URL?,
        devFeedURL: URL? = nil,
        channel: UpdateChannel = .stable,
        currentBuild: Int,
        currentVersion: String,
        transport: (any HTTPTransport)?,
        enableSparkleController: Bool = false,
        retryDelay: Duration = .zero
    ) {
        isConfigured = feedURL != nil
        stableFeedURL = feedURL
        self.devFeedURL = devFeedURL ?? feedURL.flatMap(UpdateFeedDecision.devFeedURL(for:))
        self.channel = channel
        delegate = SparkleFeedDelegate(initialFeedURL: channel == .dev ? (self.devFeedURL ?? feedURL) : feedURL)
        self.currentBuild = currentBuild
        self.currentVersion = currentVersion
        self.transport = transport
        self.enableSparkleController = enableSparkleController
        self.retryDelay = retryDelay
    }

    public var activeFeedURL: URL? {
        switch channel {
        case .stable: stableFeedURL
        case .dev: devFeedURL ?? stableFeedURL
        }
    }

    public func setChannel(_ channel: UpdateChannel) {
        guard self.channel != channel else { return }
        self.channel = channel
        delegate.updateFeedURL(activeFeedURL)
    }

    public func start() {
        guard enableSparkleController, isConfigured, controller == nil else { return }
        delegate.updateFeedURL(activeFeedURL)
        controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: delegate, userDriverDelegate: nil)
    }

    /// Reads the active channel feed first; Sparkle's UI is shown only when a newer build exists. A missing feed (no
    /// release yet) means up to date, so the user never sees Sparkle's "error retrieving update information" for a
    /// normal "no update". Retries once on transient network errors and falls back to GitHub release metadata when the
    /// asset CDN redirect fails, so an already-current installation does not falsely report an error.
    public func checkForUpdates() async -> UpdateCheckOutcome {
        start()
        delegate.updateFeedURL(activeFeedURL)
        guard let feedURL = activeFeedURL, let transport else {
            controller?.checkForUpdates(nil)
            return .updateAvailable
        }
        var outcome = await fetchAppcast(feedURL: feedURL, transport: transport)
        if outcome == .unavailable, let baseFeedURL = stableFeedURL {
            switch channel {
            case .stable:
                if let latestURL = UpdateFeedDecision.githubLatestReleaseURL(for: baseFeedURL) {
                    outcome = await fetchGitHubLatest(latestURL: latestURL, transport: transport)
                }
            case .dev:
                if let releasesAPIURL = UpdateFeedDecision.githubReleasesAPIURL(for: baseFeedURL) {
                    outcome = await fetchGitHubReleases(releasesAPIURL: releasesAPIURL, includePrereleases: true, transport: transport)
                }
            }
        }
        if outcome == .updateAvailable { controller?.checkForUpdates(nil) }
        return outcome
    }

    private func fetchAppcast(feedURL: URL, transport: any HTTPTransport) async -> UpdateCheckOutcome {
        let request = HTTPRequest(url: feedURL, timeout: .seconds(15))
        for attempt in 0..<2 {
            do {
                let response = try await transport.send(request, engine: .updateFeed)
                let outcome = UpdateFeedDecision.outcome(
                    status: response.status,
                    body: response.body,
                    currentBuild: currentBuild,
                    currentVersion: currentVersion
                )
                if outcome != .unavailable || attempt == 1 { return outcome }
            } catch {
                if attempt == 1 { return .unavailable }
            }
            if retryDelay > .zero { try? await Task.sleep(for: retryDelay) }
        }
        return .unavailable
    }

    private func fetchGitHubLatest(latestURL: URL, transport: any HTTPTransport) async -> UpdateCheckOutcome {
        let request = HTTPRequest(
            url: latestURL,
            headers: ["Accept": "application/json"],
            timeout: .seconds(15)
        )
        for attempt in 0..<2 {
            do {
                let response = try await transport.send(request, engine: .updateFeed)
                let outcome = UpdateFeedDecision.outcomeFromGitHubLatest(
                    status: response.status,
                    body: response.body,
                    currentVersion: currentVersion
                )
                if outcome != .unavailable || attempt == 1 { return outcome }
            } catch {
                if attempt == 1 { return .unavailable }
            }
            if retryDelay > .zero { try? await Task.sleep(for: retryDelay) }
        }
        return .unavailable
    }

    private func fetchGitHubReleases(
        releasesAPIURL: URL,
        includePrereleases: Bool,
        transport: any HTTPTransport
    ) async -> UpdateCheckOutcome {
        let request = HTTPRequest(
            url: releasesAPIURL,
            headers: ["Accept": "application/vnd.github+json"],
            timeout: .seconds(15)
        )
        for attempt in 0..<2 {
            do {
                let response = try await transport.send(request, engine: .updateFeed)
                let outcome = UpdateFeedDecision.outcomeFromGitHubReleases(
                    status: response.status,
                    body: response.body,
                    currentVersion: currentVersion,
                    includePrereleases: includePrereleases
                )
                if outcome != .unavailable || attempt == 1 { return outcome }
            } catch {
                if attempt == 1 { return .unavailable }
            }
            if retryDelay > .zero { try? await Task.sleep(for: retryDelay) }
        }
        return .unavailable
    }

    public var canCheckForUpdates: Bool { isConfigured }
}

/// Pure decision for a fetched update feed (testable without Sparkle or network).
public enum UpdateFeedDecision {
    public static func outcome(status: Int, body: Data, currentBuild: Int, currentVersion: String) -> UpdateCheckOutcome {
        if status == 404 { return .upToDate(version: currentVersion) }
        guard (200..<300).contains(status) else { return .unavailable }
        let xml = String(bytes: body, encoding: .utf8) ?? ""
        guard xml.contains("<rss") || xml.contains("<channel") else { return .unavailable }
        let builds = newestBuilds(in: xml)
        guard let newest = builds.max() else { return .upToDate(version: currentVersion) }
        return newest > currentBuild ? .updateAvailable : .upToDate(version: currentVersion)
    }

    /// Maps `https://github.com/<owner>/<repo>/releases/latest/download/<asset>` to
    /// `https://github.com/<owner>/<repo>/releases/download/dev-channel/<asset>`.
    public static func devFeedURL(for stableFeedURL: URL) -> URL? {
        guard let repo = githubRepo(for: stableFeedURL) else { return nil }
        let asset = stableFeedURL.lastPathComponent.isEmpty ? "appcast.xml" : stableFeedURL.lastPathComponent
        return URL(string: "https://github.com/\(repo.owner)/\(repo.name)/releases/download/dev-channel/\(asset)")
    }

    /// Maps `https://github.com/<owner>/<repo>/releases/latest/download/<asset>` to
    /// `https://github.com/<owner>/<repo>/releases/latest` for CDN-independent version verification.
    public static func githubLatestReleaseURL(for feedURL: URL) -> URL? {
        guard let repo = githubRepo(for: feedURL) else { return nil }
        return URL(string: "https://github.com/\(repo.owner)/\(repo.name)/releases/latest")
    }

    /// Maps a GitHub release feed URL to `https://api.github.com/repos/<owner>/<repo>/releases?per_page=10`.
    public static func githubReleasesAPIURL(for feedURL: URL) -> URL? {
        guard let repo = githubRepo(for: feedURL) else { return nil }
        return URL(string: "https://api.github.com/repos/\(repo.owner)/\(repo.name)/releases?per_page=10")
    }

    private static func githubRepo(for feedURL: URL) -> (owner: String, name: String)? {
        guard feedURL.scheme?.lowercased() == "https",
              feedURL.host?.lowercased() == "github.com" else { return nil }
        let parts = feedURL.pathComponents.filter { $0 != "/" }
        guard parts.count >= 6,
              parts[2] == "releases",
              parts[3] == "latest",
              parts[4] == "download" else { return nil }
        return (parts[0], parts[1])
    }

    /// Evaluates GitHub's `releases/latest` JSON (`Accept: application/json`) containing `tag_name`.
    public static func outcomeFromGitHubLatest(status: Int, body: Data, currentVersion: String) -> UpdateCheckOutcome {
        if status == 404 { return .upToDate(version: currentVersion) }
        guard (200..<300).contains(status) else { return .unavailable }
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let tag = (json["tag_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !tag.isEmpty else { return .unavailable }
        return isNewerVersion(tag, than: currentVersion) ? .updateAvailable : .upToDate(version: currentVersion)
    }

    /// Evaluates GitHub's `/repos/<owner>/<repo>/releases` JSON array. Skips drafts and non-version utility tags (e.g. `dev-channel`).
    public static func outcomeFromGitHubReleases(
        status: Int,
        body: Data,
        currentVersion: String,
        includePrereleases: Bool
    ) -> UpdateCheckOutcome {
        if status == 404 { return .upToDate(version: currentVersion) }
        guard (200..<300).contains(status) else { return .unavailable }
        guard let items = try? JSONSerialization.jsonObject(with: body) as? [[String: Any]] else { return .unavailable }
        var hasNewer = false
        for item in items {
            if (item["draft"] as? Bool) == true { continue }
            let isPrerelease = (item["prerelease"] as? Bool) == true
            if !includePrereleases && isPrerelease { continue }
            guard let tag = (item["tag_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !tag.isEmpty,
                  parseVersion(tag) != nil else { continue }
            if isNewerVersion(tag, than: currentVersion) {
                hasNewer = true
                break
            }
        }
        return hasNewer ? .updateAvailable : .upToDate(version: currentVersion)
    }

    /// Compares dotted numeric versions (`v0.0.008` == `0.0.8`; stable > `-rc.N`).
    static func isNewerVersion(_ candidate: String, than current: String) -> Bool {
        guard let lhs = parseVersion(candidate), let rhs = parseVersion(current) else { return false }
        let count = max(lhs.core.count, rhs.core.count)
        for index in 0..<count {
            let a = index < lhs.core.count ? lhs.core[index] : 0
            let b = index < rhs.core.count ? rhs.core[index] : 0
            if a != b { return a > b }
        }
        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, .some): return true
        case (.some, nil), (nil, nil): return false
        case let (.some(a), .some(b)): return a.localizedStandardCompare(b) == .orderedDescending
        }
    }

    private static func parseVersion(_ raw: String) -> (core: [Int], prerelease: String?)? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") { trimmed.removeFirst() }
        guard !trimmed.isEmpty else { return nil }
        let split = trimmed.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let coreParts = split[0].split(separator: ".")
        guard !coreParts.isEmpty else { return nil }
        var nums: [Int] = []
        nums.reserveCapacity(coreParts.count)
        for part in coreParts {
            guard let n = Int(part) else { return nil }
            nums.append(n)
        }
        let prerelease = split.count > 1 && !split[1].isEmpty ? String(split[1]) : nil
        return (nums, prerelease)
    }

    /// `<sparkle:version>` values (build numbers) of every item.
    static func newestBuilds(in xml: String) -> [Int] {
        var result: [Int] = []
        var rest = xml[...]
        while let open = rest.range(of: "<sparkle:version>"), let close = rest.range(of: "</sparkle:version>", range: open.upperBound..<rest.endIndex) {
            if let value = Int(rest[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)) { result.append(value) }
            rest = rest[close.upperBound...]
        }
        for match in xml.matches(of: /sparkle:version="([0-9]+)"/) {
            if let value = Int(match.1) { result.append(value) }
        }
        return result
    }
}

// MARK: - Session unlock (APP-06)

@MainActor
public final class SessionUnlocker: CredentialUnlocking {
    public private(set) var isUnlocked = false

    public init() {}

    /// Touch ID or the login password once per run.
    public func unlock(reason: String) async -> Bool {
        if isUnlocked { return true }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            // Without system authentication the session stays locked (APP-06); keys remain unreadable.
            isUnlocked = false
            return false
        }
        do {
            isUnlocked = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        } catch {
            isUnlocked = false
        }
        return isUnlocked
    }
}

// MARK: - Running apps (N-14)

public struct RunningAppService: RunningAppDetecting {
    public init() {}

    public func running(bundleIDs: [String]) async -> [RunningAppInfo] {
        await MainActor.run {
            bundleIDs.flatMap { id in
                NSRunningApplication.runningApplications(withBundleIdentifier: id).map {
                    RunningAppInfo(bundleID: id, name: $0.localizedName ?? id, processID: $0.processIdentifier)
                }
            }
        }
    }

    public func terminate(processID: Int32) async -> Bool {
        await MainActor.run { NSRunningApplication(processIdentifier: processID)?.terminate() ?? false }
    }
}

// MARK: - Sound (CAP-19)

@MainActor
public final class SystemSound: SoundPlaying {
    private var sound: NSSound?

    public init() {}

    public func play(_ effect: SoundEffect) async {
        if sound == nil {
            let path = "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif"
            sound = NSSound(contentsOfFile: path, byReference: true) ?? NSSound(named: "Grab")
        }
        sound?.stop()
        sound?.play()
    }
}

// MARK: - Color sampler (COL-01)

@MainActor
public final class ScreenColorSampler: ColorSampling {
    public init() {}

    public func pickColor() async -> RGBA? {
        await withCheckedContinuation { continuation in
            NSColorSampler().show { color in
                guard let color = color?.usingColorSpace(.sRGB) else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: RGBA(
                    red: color.redComponent, green: color.greenComponent, blue: color.blueComponent, alpha: color.alphaComponent
                ))
            }
        }
    }
}

// MARK: - Logging (no user content, SPEC §01 §7.6)

public struct OSEventLogger: EventLogging {
    private let subsystem: String
    public init(subsystem: String) { self.subsystem = subsystem }

    public func log(_ level: LogLevel, category: String, _ message: String) {
        let logger = Logger(subsystem: subsystem, category: category)
        switch level {
        case .debug: logger.debug("\(message, privacy: .public)")
        case .info: logger.info("\(message, privacy: .public)")
        case .error: logger.error("\(message, privacy: .public)")
        }
    }
}
