import Foundation
import TFDomain
import TFWorkspaceUI

/// Debounced background recognition pre-run once a selection settles on screen.
@MainActor
final class CapturePreRun {
    private let debounce: Duration
    private var task: Task<Void, Never>?

    init(debounce: Duration = .milliseconds(200)) {
        self.debounce = debounce
    }

    func schedule(
        isActive: @escaping @MainActor () -> Bool,
        currentGeometry: SelectionGeometry?,
        matchesGeometry: @escaping @MainActor (SelectionGeometry?) -> Bool,
        onReady: @escaping @MainActor () async -> Void
    ) {
        cancel()
        task = Task(priority: .userInitiated) { [debounce] in
            do { try await Task.sleep(for: debounce) } catch { return }
            guard !Task.isCancelled, isActive(), matchesGeometry(currentGeometry) else { return }
            await onReady()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}
