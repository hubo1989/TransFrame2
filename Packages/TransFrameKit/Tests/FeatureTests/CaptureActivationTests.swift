import AppKit
@testable import CaptureFeature
import Foundation
import Testing
import TFDesignSystem
import TFDomain
import TFDomainTestSupport
import TFLocalization
import TFPipelines
import TFWorkspaceUI

@MainActor
private final class RecordingActivationHandler: CaptureActivationHandling {
    enum Event: Equatable {
        case begin(hasOverlayWindow: Bool)
        case releaseFocusForScrollCapture
        case end(restorePreviousApp: Bool)
        case orderOutOverlays
    }

    var events: [Event] = []

    func beginCapture(activating overlayWindow: NSWindow?) {
        events.append(.begin(hasOverlayWindow: overlayWindow != nil))
    }

    func releaseFocusForScrollCapture() {
        events.append(.releaseFocusForScrollCapture)
    }

    func endCapture(restorePreviousApp: Bool, orderOutOverlays: () -> Void) {
        events.append(.end(restorePreviousApp: restorePreviousApp))
        orderOutOverlays()
        events.append(.orderOutOverlays)
    }
}

private final class ActivationTestErrors: ErrorPresenting, @unchecked Sendable {
    func present(_ error: AppError, near anchor: CGPoint?, retry: (() -> Void)?) {
        Issue.record("Unexpected capture error: \(error)")
    }

    func toast(_ model: ToastModel, near anchor: CGPoint?, action: (() -> Void)?) {}
}

private struct ActivationTestTopology: DisplayTopologyProviding {
    let frames: FrozenFrameSet
    func topology() async throws(AppError) -> DisplayTopology { frames.topology }
    @MainActor func pointerLocation() -> QuartzPoint { frames.request.pointer }
}

private final class ImmediateScrollWorkflow: ScrollCaptureWorkflow, @unchecked Sendable {
    let result: Result<SessionID, AppError>

    init(result: Result<SessionID, AppError>) {
        self.result = result
    }

    func begin(_ rect: QuartzRect, excluding: Set<WindowID>) async throws(AppError) -> AsyncStream<ScrollCaptureEvent> {
        AsyncStream { continuation in
            continuation.yield(.progress(height: 400))
            continuation.yield(.alignment(.aligned))
            continuation.finish()
        }
    }

    func finish() async throws(AppError) -> SessionID {
        try result.get()
    }

    func cancel() async {}
}

@MainActor
@Suite("Capture activation and focus restoration")
struct CaptureActivationTests {
    private func makeController(
        scroll: (any ScrollCaptureWorkflow)? = nil,
        activation: RecordingActivationHandler = RecordingActivationHandler(),
        onFinish: @escaping () -> Void = {}
    ) -> (CaptureController, FakePasteboard, FakeRouter, RecordingActivationHandler) {
        let display = TestImages.display(1, x: 0, y: 0, width: 1000, height: 700)
        let image = TestImages.solid(width: 2000, height: 1400, color: .white)
        let frozen = FrozenFrameSet(
            request: CaptureRequest(intent: .region, trigger: .programmatic, pointer: QuartzPoint(x: 200, y: 200)),
            topology: DisplayTopology(version: 1, displays: [display], primary: display.id),
            frames: [CapturedFrame(display: display, image: image, requestedAt: .now, completedAt: .now)],
            windows: []
        )
        let sessions = DocumentSessionStore(composer: FakeFrameComposer())
        let pasteboard = FakePasteboard()
        let sound = FakeSound()
        let performance = FakePerformanceRecorder()
        let router = FakeRouter()
        let render = RenderService(
            sessions: sessions, planner: RenderPlanner(measurer: FakeTextMeasurer()),
            executor: FakeRenderExecutor(), performance: performance
        )
        let export = ExportService(
            sessions: sessions, render: render, pasteboard: pasteboard, encoder: FakeImageCodec(),
            files: FakeFileExporter(), sound: sound, uploader: nil, history: nil, namer: FileNamer(),
            guardian: PrivacyGuard(detector: FakeSensitiveDetector([])),
            defaultDirectory: { FileManager.default.temporaryDirectory }
        )
        let workspace = WorkspaceServices(
            sessions: sessions, render: render, export: export, pipeline: nil, glossary: nil,
            colorPick: ColorPickService(sampler: FakeColorSampler(), pasteboard: pasteboard, history: FakeHistoryWorkflow()),
            pasteboard: pasteboard, settings: FakeSettings(), localizer: Localizer(preference: "en"),
            errors: ActivationTestErrors(), router: router, performance: performance
        )
        let deps = CaptureDependencies(
            workspace: workspace, capture: CaptureService(snapshotter: FakeSnapshotter(), blocks: nil, performance: performance),
            topology: ActivationTestTopology(frames: frozen), permissions: FakePermissions(granted: [.screenRecording]),
            scroll: scroll, sound: sound
        )
        let controller = CaptureController(
            frames: frozen, deps: deps, doubleClickInterval: .milliseconds(50),
            preRunDebounce: .milliseconds(25), shouldPreRun: { true }, activation: activation, onFinish: onFinish
        )
        return (controller, pasteboard, router, activation)
    }

    @Test func copyToClipboardRestoresPreviousAppBeforeOrderingOutOverlays() async throws {
        var finished = false
        let (controller, pasteboard, _, activation) = makeController { finished = true }
        defer { controller.cancel() }

        controller.overlayMouseDown(QuartzPoint(x: 100, y: 100), clickCount: 1)
        controller.overlayMouseDragged(QuartzPoint(x: 400, y: 300))
        controller.overlayMouseUp(QuartzPoint(x: 400, y: 300))
        controller.perform(.copy)

        let deadline = ContinuousClock.now + .seconds(2)
        while !finished, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(finished)
        #expect(!pasteboard.contents.current.isEmpty)
        #expect(activation.events == [.end(restorePreviousApp: true), .orderOutOverlays])
    }

    @Test func cancelRestoresPreviousApp() {
        var finished = false
        let (controller, _, _, activation) = makeController { finished = true }

        controller.cancel()

        #expect(finished)
        #expect(activation.events == [.end(restorePreviousApp: true), .orderOutOverlays])
    }

    @Test func scrollCaptureOpeningEditorDoesNotRestorePreviousApp() async throws {
        var finished = false
        let expectedSession = SessionID()
        let scroll = ImmediateScrollWorkflow(result: .success(expectedSession))
        let (controller, _, router, activation) = makeController(scroll: scroll) { finished = true }
        defer { controller.cancel() }

        controller.overlayMouseDown(QuartzPoint(x: 100, y: 100), clickCount: 1)
        controller.overlayMouseDragged(QuartzPoint(x: 400, y: 300))
        controller.overlayMouseUp(QuartzPoint(x: 400, y: 300))
        controller.perform(.scroll)

        let startDeadline = ContinuousClock.now + .seconds(2)
        while controller.toolbarModel.onFinishScroll == nil || controller.toolbarModel.scrollAlignment != .aligned,
              ContinuousClock.now < startDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(controller.toolbarModel.scrollAlignment == .aligned)
        controller.toolbarModel.onFinishScroll?()

        let finishDeadline = ContinuousClock.now + .seconds(2)
        while !finished, ContinuousClock.now < finishDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(finished)
        #expect(router.routes.contains(.openEditor(expectedSession, focus: nil)))
        #expect(activation.events == [.releaseFocusForScrollCapture, .end(restorePreviousApp: false), .orderOutOverlays])
    }

    @Test func scrollCaptureMakesOverlayTransparentPassthroughAndReleasesFocus() async throws {
        let scroll = ImmediateScrollWorkflow(result: .success(SessionID()))
        let (controller, _, _, activation) = makeController(scroll: scroll)
        defer { controller.cancel() }

        controller.present()
        controller.overlayMouseDown(QuartzPoint(x: 100, y: 100), clickCount: 1)
        controller.overlayMouseDragged(QuartzPoint(x: 400, y: 300))
        controller.overlayMouseUp(QuartzPoint(x: 400, y: 300))

        let keyEvent = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
            context: nil, characters: "s", charactersIgnoringModifiers: "s", isARepeat: false, keyCode: 0x01
        ))
        #expect(controller.overlayKeyDown(keyEvent))
        #expect(controller.toolbarModel.scrollRunning)
        #expect(activation.events == [.begin(hasOverlayWindow: true), .releaseFocusForScrollCapture])
        #expect(!controller.windows.isEmpty)
        for window in controller.windows {
            #expect(window.ignoresMouseEvents)
            #expect(!window.isOpaque)
            #expect(window.backgroundColor == .clear)
            #expect(!window.acceptsMouseMovedEvents)
        }
    }
}
