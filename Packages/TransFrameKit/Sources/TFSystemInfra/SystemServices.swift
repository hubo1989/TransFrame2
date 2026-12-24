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
protocol SparkleUpdateControlling: AnyObject {
    var canCheckForUpdates: Bool { get }
    var isSessionInProgress: Bool { get }
    func checkForUpdates(_ sender: Any?)
}

extension SPUUpdater: SparkleUpdateControlling {
    var isSessionInProgress: Bool { sessionInProgress }
    func checkForUpdates(_ sender: Any?) { checkForUpdates() }
}

@MainActor
public final class SparkleUpdater: AppUpdating, UpdateFlowDriving {
    private var controller: (any SparkleUpdateControlling)?
    private let delegate: SparkleFeedDelegate
    private let isConfigured: Bool
    private let stableFeedURL: URL?
    private let devFeedURL: URL?
    public private(set) var channel: UpdateChannel
    private let enableSparkleController: Bool
    /// Inline icon flow shared by Settings → General → Updates and the status bar menu (HUBO-71).
    public let updateFlow = UpdateFlowModel()
    private var userDriver: SparkleUserDriver?
    private var hostBundle: Bundle?

    public init(bundle: Bundle, channel: UpdateChannel = .stable) {
        let feed = bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String ?? ""
        let key = bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
        isConfigured = !feed.isEmpty && !key.isEmpty
        let stableURL = URL(string: feed)
        stableFeedURL = stableURL
        let explicitDevFeed = (bundle.object(forInfoDictionaryKey: "TFDevUpdateFeedURL") as? String)
            .flatMap { $0.isEmpty ? nil : URL(string: $0) }
        devFeedURL = explicitDevFeed ?? stableURL.flatMap(UpdateFeed.devFeedURL(for:))
        self.channel = channel
        delegate = SparkleFeedDelegate(initialFeedURL: channel == .dev ? (devFeedURL ?? stableURL) : stableURL)
        enableSparkleController = true
        hostBundle = bundle
        updateFlow.attach(driver: self)
    }

    init(
        feedURL: URL?,
        devFeedURL: URL? = nil,
        channel: UpdateChannel = .stable,
        enableSparkleController: Bool = false,
        controller: (any SparkleUpdateControlling)? = nil
    ) {
        isConfigured = feedURL != nil
        stableFeedURL = feedURL
        self.devFeedURL = devFeedURL ?? feedURL.flatMap(UpdateFeed.devFeedURL(for:))
        self.channel = channel
        delegate = SparkleFeedDelegate(initialFeedURL: channel == .dev ? (self.devFeedURL ?? feedURL) : feedURL)
        self.enableSparkleController = enableSparkleController
        self.controller = controller
        updateFlow.attach(driver: self)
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
        let bundle = hostBundle ?? .main
        let driver = SparkleUserDriver(hostBundle: bundle, model: updateFlow)
        let updater = SPUUpdater(hostBundle: bundle, applicationBundle: bundle, userDriver: driver, delegate: delegate)
        userDriver = driver
        controller = updater
        try? updater.start()
    }

    /// About window and app menu: Sparkle's standard update UI (unchanged, HUBO-68).
    public func checkForUpdates() {
        start()
        guard let controller, !controller.isSessionInProgress else { return }
        userDriver?.pendingMode = .standard
        controller.checkForUpdates(nil)
    }

    // MARK: Inline flow (HUBO-71)

    public func checkForUpdatesInline() {
        start()
        guard let controller, controller.canCheckForUpdates, !controller.isSessionInProgress else {
            updateFlow.unavailable()
            return
        }
        userDriver?.pendingMode = .inline
        controller.checkForUpdates(nil)
    }

    public func installAvailableUpdate() {
        userDriver?.confirmInstall()
    }

    public func relaunchToInstallUpdate() {
        userDriver?.confirmRelaunch()
    }

    public var canCheckForUpdates: Bool { controller?.canCheckForUpdates ?? isConfigured }
}

/// Maps a stable GitHub release asset feed to its `dev-channel` counterpart.
enum UpdateFeed {
    /// Maps `https://github.com/<owner>/<repo>/releases/latest/download/<asset>` to
    /// `https://github.com/<owner>/<repo>/releases/download/dev-channel/<asset>`.
    static func devFeedURL(for stableFeedURL: URL) -> URL? {
        guard let repo = githubRepo(for: stableFeedURL) else { return nil }
        let asset = stableFeedURL.lastPathComponent.isEmpty ? "appcast.xml" : stableFeedURL.lastPathComponent
        return URL(string: "https://github.com/\(repo.owner)/\(repo.name)/releases/download/dev-channel/\(asset)")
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
