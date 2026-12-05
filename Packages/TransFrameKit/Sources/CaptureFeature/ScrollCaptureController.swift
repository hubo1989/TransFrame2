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
