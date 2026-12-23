import AppKit
import TFDomain

@MainActor
final class ScrollCaptureController {
    private let workflow: any ScrollCaptureWorkflow
    private let toolbar: ToolbarModel
    private var eventsTask: Task<Void, Never>?
    private var finishTask: Task<Void, Never>?

    init(workflow: any ScrollCaptureWorkflow, toolbar: ToolbarModel) {
        self.workflow = workflow
        self.toolbar = toolbar
    }

    func start(_ rect: QuartzRect, excluding: Set<WindowID>, complete: @escaping (Result<SessionID, AppError>) -> Void) {
        toolbar.scrollHeight = 0
        toolbar.scrollAlignment = .waiting
        toolbar.scrollRunning = true
        eventsTask = Task { [self] in
            guard !Task.isCancelled else { return }
            do {
                let events = try await workflow.begin(rect, excluding: excluding)
                for await event in events {
                    guard !Task.isCancelled else { break }
                    switch event {
                    case .progress(let height):
                        toolbar.scrollHeight = height
                        if finishTask == nil, toolbar.onFinishScroll == nil {
                            toolbar.onFinishScroll = { [weak self] in self?.finish(complete) }
                        }
                    case .alignment(let alignment):
                        toolbar.scrollAlignment = alignment
                    case .reachedLimit:
                        finish(complete)
                    }
                }
            } catch {
                if !Task.isCancelled { complete(.failure(AppError.from(error))) }
            }
        }
    }

    private func finish(_ complete: @escaping (Result<SessionID, AppError>) -> Void) {
        guard toolbar.onFinishScroll != nil, finishTask == nil else { return }
        toolbar.onFinishScroll = nil
        finishTask = Task { [workflow] in
            guard !Task.isCancelled else { return }
            do {
                let id = try await workflow.finish()
                if !Task.isCancelled { complete(.success(id)) }
            } catch {
                if !Task.isCancelled { complete(.failure(AppError.from(error))) }
            }
        }
    }

    func cancel() {
        eventsTask?.cancel()
        eventsTask = nil
        finishTask?.cancel()
        finishTask = nil
        toolbar.onFinishScroll = nil
    }
}

extension CaptureController {
    // MARK: Scroll capture (N-09)

    func startScrollCapture() {
        guard let workflow = deps.scroll, let rect = selection.rect else { return }
        guard selection.topology.displays.contains(where: { $0.frame.contains(rect) }) else {
            services.errors.present(.capture(.selectionOutOfBounds), near: selection.cocoaCenter)
            return
        }
        blockDetection.cancel()
        if sessionID != nil { discardSession() }
        closeDrawer()
        let captureWindows: [NSWindow] = windows + [toolbarPanel, drawerPanel].compactMap { $0 }
        let excluded = Set(captureWindows.compactMap { window in UInt32(exactly: window.windowNumber).map(WindowID.init) })
        for window in windows { window.enterScrollCapturePassthrough() }
        for overlay in overlays { overlay.enterScrollCaptureMode() }
        activation.releaseFocusForScrollCapture()
        busy = true
        let scrolling = ScrollCaptureController(workflow: workflow, toolbar: toolbarModel)
        self.scrolling = scrolling
        scrolling.start(rect, excluding: excluded) { [weak self] result in
            guard let self, !finished else { return }
            switch result {
            case .success(let id):
                services.router.route(.openEditor(id, focus: nil))
                deps.preview?.show(id, using: services, near: selection.cocoaCenter)
                finish(restorePreviousApp: false)
            case .failure(let error):
                services.errors.present(error, near: nil)
                finish()
            }
        }
    }
}
