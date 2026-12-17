import Foundation
import TFDomain

/// Recognizes a double-click from AppKit's `clickCount` or from two presses at nearly the same spot.
/// AppKit can reset `clickCount` when successive presses land on different views (the overlay's
/// selection-aware hitTest and the session canvas), so the time + distance check is the reliable signal (CAP-13).
struct DoubleClickDetector {
    private let interval: Duration
    private let distance: Double
    private var lastPress: (at: ContinuousClock.Instant, point: QuartzPoint)?
    private var dragged = false

    init(interval: Duration, distance: Double = 8) {
        self.interval = interval
        self.distance = distance
    }

    mutating func press(at point: QuartzPoint, clickCount: Int) -> Bool {
        let now = ContinuousClock.now
        let previous = lastPress
        let wasDragged = dragged
        lastPress = (now, point)
        dragged = false
        if clickCount >= 2 {
            lastPress = nil
            return true
        }
        guard let previous, !wasDragged, now - previous.at <= interval,
              hypot(point.x - previous.point.x, point.y - previous.point.y) <= distance else { return false }
        lastPress = nil
        return true
    }

    mutating func markDragged() { dragged = true }

    mutating func markDragged(to point: QuartzPoint, threshold: Double = SelectionModel.dragThreshold) {
        guard let previous = lastPress else {
            dragged = true
            return
        }
        if hypot(point.x - previous.point.x, point.y - previous.point.y) >= threshold {
            dragged = true
        }
    }
}
