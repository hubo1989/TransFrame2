import AppKit
import Foundation
import Sparkle
import TFDomain

/// Routes Sparkle's user-driver callbacks either to Sparkle's standard UI (About window, app menu and
/// background checks, unchanged since HUBO-68) or to the inline icon flow used by Settings → General →
/// Updates and the status bar menu (HUBO-71).
@MainActor
final class SparkleUserDriver: NSObject, SPUUserDriver {
    enum Mode {
        case standard
        case inline
    }

    private let standard: SPUStandardUserDriver
    private let model: UpdateFlowModel

    /// Mode requested for the next `checkForUpdates` call; consumed when the session starts.
    var pendingMode: Mode = .standard
    private var sessionMode: Mode?

    private var installReply: ((SPUUserUpdateChoice) -> Void)?
    private var relaunchReply: ((SPUUserUpdateChoice) -> Void)?
    private var expectedLength: UInt64?
    private var receivedLength: UInt64 = 0

    init(hostBundle: Bundle, model: UpdateFlowModel) {
        standard = SPUStandardUserDriver(hostBundle: hostBundle, delegate: nil)
        self.model = model
        super.init()
    }

    // MARK: Inline intents

    func confirmInstall() {
        guard let reply = installReply else {
            model.reset()
            return
        }
        installReply = nil
        reply(.install)
    }

    func confirmRelaunch() {
        guard let reply = relaunchReply else {
            model.reset()
            return
        }
        relaunchReply = nil
        reply(.install)
    }

    // MARK: Session routing

    private var isInline: Bool { sessionMode == .inline }

    private func beginSessionIfNeeded() {
        if sessionMode == nil { sessionMode = .standard }
    }

    private func endSession() {
        sessionMode = nil
        installReply = nil
        relaunchReply = nil
        expectedLength = nil
        receivedLength = 0
    }

    // MARK: SPUUserDriver

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        standard.show(request, reply: reply)
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        sessionMode = pendingMode
        pendingMode = .standard
        if isInline {
            model.checkStarted()
        } else {
            standard.showUserInitiatedUpdateCheck(cancellation: cancellation)
        }
    }

    func showUpdateFound(
        with appcastItem: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void
    ) {
        beginSessionIfNeeded()
        if isInline {
            installReply = reply
            model.updateFound(version: appcastItem.displayVersionString)
        } else {
            standard.showUpdateFound(with: appcastItem, state: state, reply: reply)
        }
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {
        beginSessionIfNeeded()
        if !isInline { standard.showUpdateReleaseNotes(with: downloadData) }
    }

    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {
        beginSessionIfNeeded()
        if !isInline { standard.showUpdateReleaseNotesFailedToDownloadWithError(error) }
    }

    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        beginSessionIfNeeded()
        if isInline {
            model.upToDate()
            acknowledgement()
        } else {
            standard.showUpdateNotFoundWithError(error, acknowledgement: acknowledgement)
        }
        endSession()
    }

    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        beginSessionIfNeeded()
        if isInline {
            model.failed(error.localizedDescription)
            acknowledgement()
        } else {
            standard.showUpdaterError(error, acknowledgement: acknowledgement)
        }
        endSession()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        beginSessionIfNeeded()
        if isInline {
            expectedLength = nil
            receivedLength = 0
            model.downloadStarted()
        } else {
            standard.showDownloadInitiated(cancellation: cancellation)
        }
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        beginSessionIfNeeded()
        if isInline {
            expectedLength = expectedContentLength
            model.downloadProgress(received: 0, expected: expectedContentLength)
        } else {
            standard.showDownloadDidReceiveExpectedContentLength(expectedContentLength)
        }
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        beginSessionIfNeeded()
        if isInline {
            receivedLength += length
            model.downloadProgress(received: length, expected: expectedLength)
        } else {
            standard.showDownloadDidReceiveData(ofLength: length)
        }
    }

    func showDownloadDidStartExtractingUpdate() {
        beginSessionIfNeeded()
        if isInline {
            model.extractionStarted()
        } else {
            standard.showDownloadDidStartExtractingUpdate()
        }
    }

    func showExtractionReceivedProgress(_ progress: Double) {
        beginSessionIfNeeded()
        if isInline {
            model.extractionProgress(progress)
        } else {
            standard.showExtractionReceivedProgress(progress)
        }
    }

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        beginSessionIfNeeded()
        if isInline {
            relaunchReply = reply
            model.readyToRelaunch()
        } else {
            standard.showReady(toInstallAndRelaunch: reply)
        }
    }

    func showInstallingUpdate(
        withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void
    ) {
        beginSessionIfNeeded()
        if isInline {
            model.installing()
        } else {
            standard.showInstallingUpdate(
                withApplicationTerminated: applicationTerminated, retryTerminatingApplication: retryTerminatingApplication
            )
        }
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        beginSessionIfNeeded()
        if isInline {
            model.reset()
            acknowledgement()
        } else {
            standard.showUpdateInstalledAndRelaunched(relaunched, acknowledgement: acknowledgement)
        }
        endSession()
    }

    func dismissUpdateInstallation() {
        beginSessionIfNeeded()
        if isInline {
            model.reset()
        } else {
            standard.dismissUpdateInstallation()
        }
        endSession()
    }
}
