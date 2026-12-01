import TFDomain

/// Smart snapping is useful only while choosing a region on the frozen screen.
@MainActor
final class CaptureBlockDetection {
    private var task: Task<Void, Never>?
    private var completed = false

    func update(for selection: SelectionModel, frames: FrozenFrameSet, capture: any CaptureWorkflow, onChange: @escaping () -> Void) {
        guard !completed else { return }
        guard selection.phase == .choosing, selection.snapsToWindows else {
            cancel()
            return
        }
        guard task == nil else { return }
        task = Task(priority: .utility) { [weak self] in
            let candidates = await capture.contentBlocks(in: frames)
            guard !Task.isCancelled, let self else { return }
            self.task = nil
            self.completed = true
            selection.setBlocks(candidates)
            onChange()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}
