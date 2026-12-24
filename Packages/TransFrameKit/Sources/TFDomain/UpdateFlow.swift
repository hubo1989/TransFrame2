import Foundation
import Observation

/// Phase of the inline update flow shared by Settings → General → Updates and the status bar menu (HUBO-71).
///
/// The About window keeps Sparkle's standard update UI; this model only drives the inline icon flow.
public enum UpdateFlowPhase: Equatable, Sendable {
    /// Nothing in flight: the check-for-updates icon is shown.
    case idle
    /// A user-initiated check is running (spinning icon).
    case checking
    /// An update was found and waits for the user to confirm the download.
    case available
    /// The update is downloading; `nil` progress means the total size is still unknown.
    case downloading(progress: Double?)
    /// The download finished and Sparkle is extracting the archive.
    case extracting(progress: Double)
    /// The update is installed on disk and waits for the user to confirm the relaunch.
    case readyToRelaunch
    /// Sparkle is installing/relaunching; no further interaction is possible.
    case installing

    /// `true` while the icon must not start another action.
    public var isBusy: Bool {
        switch self {
        case .idle, .available, .readyToRelaunch: false
        case .checking, .downloading, .extracting, .installing: true
        }
    }
}

/// Transient feedback (toast) emitted by the inline flow; hosting UIs present and clear it.
public struct UpdateFlowNotice: Equatable, Identifiable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// The installed version is already the latest one.
        case upToDate
        /// The check, download or installation failed; `message` carries the underlying error.
        case failed
        /// Updates are not configured (or another session is running), so no check could start.
        case unavailable
    }

    public let id: Int
    public let kind: Kind
    public let message: String

    public init(id: Int, kind: Kind, message: String = "") {
        self.id = id
        self.kind = kind
        self.message = message
    }
}

/// Intents the inline UI forwards to the updater implementation (Sparkle in `TFSystemInfra`).
@MainActor
public protocol UpdateFlowDriving: AnyObject {
    func checkForUpdatesInline()
    func installAvailableUpdate()
    func relaunchToInstallUpdate()
}

/// Observable state of the inline update flow. One instance per app, shared by every surface.
@MainActor
@Observable
public final class UpdateFlowModel {
    public private(set) var phase: UpdateFlowPhase = .idle
    /// Version Sparkle reported for the pending update (used by labels and the restart prompt).
    public private(set) var availableVersion: String?
    public private(set) var notice: UpdateFlowNotice?
    /// Last finished outcome, kept on display (as a quiet trailing note) until the next check starts.
    /// Without it the row would snap back to "Check for Updates" and the user would never see the result.
    public private(set) var outcome: UpdateFlowNotice?

    @ObservationIgnored private var driver: (any UpdateFlowDriving)?
    @ObservationIgnored private var noticeID = 0
    @ObservationIgnored private var expectedLength: UInt64?
    @ObservationIgnored private var receivedLength: UInt64 = 0

    public init(driver: (any UpdateFlowDriving)? = nil) {
        self.driver = driver
    }

    public func attach(driver: (any UpdateFlowDriving)?) {
        self.driver = driver
    }

    // MARK: Intents (icon taps)

    public func check() {
        guard phase == .idle else { return }
        notice = nil
        driver?.checkForUpdatesInline()
    }

    public func confirmUpdate() {
        guard phase == .available else { return }
        driver?.installAvailableUpdate()
    }

    public func confirmRestart() {
        guard phase == .readyToRelaunch else { return }
        driver?.relaunchToInstallUpdate()
    }

    public func clearNotice() {
        notice = nil
    }

    // MARK: Driver events

    public func checkStarted() {
        phase = .checking
        availableVersion = nil
        notice = nil
        outcome = nil
    }

    public func updateFound(version: String) {
        availableVersion = version
        phase = .available
    }

    public func downloadStarted() {
        expectedLength = nil
        receivedLength = 0
        phase = .downloading(progress: nil)
    }

    /// `received` is the length of the chunk Sparkle just delivered (its callbacks are incremental).
    public func downloadProgress(received: UInt64, expected: UInt64?) {
        if let expected { expectedLength = expected }
        receivedLength += received
        guard let expectedLength, expectedLength > 0 else {
            phase = .downloading(progress: nil)
            return
        }
        let progress = min(max(Double(receivedLength) / Double(expectedLength), 0), 1)
        phase = .downloading(progress: progress)
    }

    public func extractionStarted() {
        phase = .extracting(progress: 0)
    }

    public func extractionProgress(_ progress: Double) {
        phase = .extracting(progress: min(max(progress, 0), 1))
    }

    public func readyToRelaunch() {
        phase = .readyToRelaunch
    }

    public func installing() {
        phase = .installing
    }

    public func upToDate() {
        phase = .idle
        availableVersion = nil
        post(.upToDate)
    }

    public func failed(_ message: String) {
        phase = .idle
        post(.failed, message: message)
    }

    public func unavailable() {
        phase = .idle
        post(.unavailable)
    }

    /// Returns to the idle icon without feedback (session dismissed, installation finished).
    public func reset() {
        phase = .idle
        availableVersion = nil
    }

    private func post(_ kind: UpdateFlowNotice.Kind, message: String = "") {
        noticeID += 1
        let notice = UpdateFlowNotice(id: noticeID, kind: kind, message: message)
        self.notice = notice
        outcome = notice
    }
}
