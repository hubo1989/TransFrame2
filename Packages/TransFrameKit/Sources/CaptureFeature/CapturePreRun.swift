import Foundation
import TFDomain
import TFWorkspaceUI

/// Debounced background recognition pre-run once a selection settles on screen.
@MainActor
final class CapturePreRun {
    private let debounce: Duration
    private var task: Task<Void, Never>?
    private let shouldPreRun: @MainActor () -> Bool

    init(debounce: Duration = .milliseconds(200), shouldPreRun: @MainActor @escaping () -> Bool = {
        !ProcessInfo.processInfo.isLowPowerModeEnabled
    }) {
        self.debounce = debounce
        self.shouldPreRun = shouldPreRun
    }

    func schedule(
        isActive: @escaping @MainActor () -> Bool,
        currentGeometry: SelectionGeometry?,
        matchesGeometry: @escaping @MainActor (SelectionGeometry?) -> Bool,
        onReady: @escaping @MainActor () async -> Void
    ) {
        cancel()
        guard shouldPreRun() else { return }
        task = Task(priority: .userInitiated) { [debounce] in
            do { try await Task.sleep(for: debounce) } catch { return }
            guard !Task.isCancelled, shouldPreRun(), isActive(), matchesGeometry(currentGeometry) else { return }
            await onReady()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}
