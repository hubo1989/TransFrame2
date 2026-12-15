import AppKit

/// Coordinates app activation around a capture overlay so background windows (such as Settings)
/// are neither raised when capture starts nor promoted when the overlay closes.
@MainActor
protocol CaptureActivationHandling: AnyObject {
    func beginCapture(activating overlayWindow: NSWindow?)
    func releaseFocusForScrollCapture()
    func endCapture(restorePreviousApp: Bool, orderOutOverlays: () -> Void)
}

@MainActor
final class AppKitCaptureActivationHandler: CaptureActivationHandling {
    private var previousApp: NSRunningApplication?
    private var wasHidden = false

    func beginCapture(activating overlayWindow: NSWindow?) {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let frontmost = NSWorkspace.shared.frontmostApplication
        previousApp = frontmost?.processIdentifier != ownPID ? frontmost : nil
        wasHidden = NSApp.isHidden
        overlayWindow?.makeKey()
        overlayWindow?.makeMain()
        if let overlayWindow { overlayWindow.makeFirstResponder(overlayWindow.contentView) }
        // Omit `.activateAllWindows` so existing windows (e.g. Settings behind other apps) stay in place.
        NSRunningApplication.current.activate(options: [])
    }

    func releaseFocusForScrollCapture() {
        if let app = previousApp, !app.isTerminated {
            NSApp.yieldActivation(to: app)
            app.activate()
        }
        NSApp.deactivate()
    }

    func endCapture(restorePreviousApp: Bool, orderOutOverlays: () -> Void) {
        let appToRestore = restorePreviousApp ? previousApp : nil
        let shouldRehide = restorePreviousApp && wasHidden
        previousApp = nil
        wasHidden = false

        if let appToRestore, !appToRestore.isTerminated {
            NSApp.yieldActivation(to: appToRestore)
            appToRestore.activate()
            // Deactivate synchronously before ordering out overlays so AppKit does not promote
            // another visible window of this app (such as Settings) to key/main.
            NSApp.deactivate()
        }
        orderOutOverlays()
        if shouldRehide {
            NSApp.hide(nil)
        }
    }
}
