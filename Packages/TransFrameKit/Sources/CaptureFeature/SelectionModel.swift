import CoreGraphics
import Foundation
import Observation
import TFDomain

/// Selection handles on the frozen overlay (CAP-08).
public enum SelectionHandle: CaseIterable, Sendable, Hashable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

    var opposite: Self {
        switch self {
        case .topLeft: .bottomRight
        case .top: .bottom
        case .topRight: .bottomLeft
        case .right: .left
        case .bottomRight: .topLeft
        case .bottom: .top
        case .bottomLeft: .topRight
        case .left: .right
        }
    }
}

/// A hover/snap candidate: a window or a local content block (CAP-05, AI-03).
public struct SnapCandidate: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case window(WindowID), block(BlockID) }
    public let kind: Kind
    public let rect: QuartzRect
    public let title: String

    public var source: SelectionSource {
        switch kind {
        case .window(let id): .window(id)
        case .block(let id): .contentBlock(id)
        }
    }
}

/// Pure selection state for one capture session (CAP-04…CAP-13). Everything is in Quartz global points.
@MainActor
@Observable
public final class SelectionModel {
    public enum Phase: Equatable { case choosing, dragging, selected }

    public private(set) var phase: Phase = .choosing
    public private(set) var rect: QuartzRect?
    public private(set) var source: SelectionSource = .freeform
    public private(set) var hovered: SnapCandidate?
    public private(set) var pointer: QuartzPoint
    public var snapsToWindows = true
    /// Locked once the selection has a document with content (annotations or results).
    public var isLocked = false

    public let bounds: QuartzRect
    public let topology: DisplayTopology
    private let ratio: CaptureAspectRatio?
    private let isRuler: Bool
    private let frameScales: [DisplayID: Double]
    @ObservationIgnored private var windowCandidates: [SnapCandidate]
    @ObservationIgnored private(set) var blockCandidates: [SnapCandidate] = []
    @ObservationIgnored private var dragStart: QuartzPoint?
    @ObservationIgnored private var moveOrigin: (pointer: QuartzPoint, rect: QuartzRect)?
    @ObservationIgnored private var resizing: (handle: SelectionHandle, rect: QuartzRect)?
    @ObservationIgnored private var cycledCandidate: (point: QuartzPoint, kind: SnapCandidate.Kind)?

    public static let dragThreshold = 3.0

    /// `snapsToWindows` follows the "detect windows" setting; Space still toggles it for one capture.
    public init(frames: FrozenFrameSet, snapsToWindows: Bool = true, ratio: CaptureAspectRatio? = nil) {
        topology = frames.topology
        bounds = frames.topology.bounds
        pointer = frames.request.pointer
        self.ratio = ratio
        self.isRuler = frames.request.intent == .screenRuler
        self.snapsToWindows = snapsToWindows && ratio == nil && frames.request.intent != .screenRuler
        frameScales = Dictionary(frames.frames.map { ($0.display.id, $0.pixelScale) }, uniquingKeysWith: { first, _ in first })
        windowCandidates = frames.windows.filter { $0.isStable }.map {
            SnapCandidate(kind: .window($0.id), rect: $0.frame, title: $0.title.flatMap { $0.isEmpty ? nil : $0 } ?? $0.ownerName)
        }
        updateHover()
    }

    public func setBlocks(_ blocks: [SelectionCandidate]) {
        blockCandidates = blocks.map { SnapCandidate(kind: .block($0.id), rect: $0.rect, title: "") }
        updateHover()
    }

    // MARK: Candidates

    /// Candidates under a point: topmost window, then content blocks inside it (smallest first), then windows behind.
    public func candidates(at point: QuartzPoint) -> [SnapCandidate] {
        let windows = windowCandidates.filter { $0.rect.contains(point) }
        let top = windows.first
        let blocks = blockCandidates.filter { block in block.rect.contains(point) && (top.map { w in w.rect.contains(block.rect) } ?? true) }
            .sorted { $0.rect.area < $1.rect.area }
        return (top.map { [$0] } ?? []) + blocks + windows.dropFirst()
    }

    private func updateHover() {
        guard phase == .choosing, snapsToWindows else { hovered = nil; return }
        let list = candidates(at: pointer)
        let index = cycledIndex(in: list, at: pointer)
        if index == nil { cycledCandidate = nil }
        hovered = index.map { list[$0] } ?? list.first
    }

    private func cycledIndex(in candidates: [SnapCandidate], at point: QuartzPoint) -> Int? {
        guard let cycledCandidate, abs(cycledCandidate.point.x - point.x) <= 2, abs(cycledCandidate.point.y - point.y) <= 2 else { return nil }
        return candidates.firstIndex { $0.kind == cycledCandidate.kind }
    }

    /// Tab cycles overlapping candidates under the pointer (CAP-06).
    public func cycleCandidates() {
        guard phase == .choosing, snapsToWindows else { return }
        let list = candidates(at: pointer)
        guard list.count > 1 else { return }
        let current = cycledIndex(in: list, at: pointer) ?? 0
        let next = list[(current + 1) % list.count]
        cycledCandidate = (pointer, next.kind)
        hovered = next
    }

    /// Space toggles window snapping and free selection (CAP-07).
    public func toggleSnapping() {
        guard ratio == nil, !isRuler else { return }
        snapsToWindows.toggle()
        updateHover()
    }

    // MARK: Pointer

    public func pointerMoved(to point: QuartzPoint) {
        pointer = point
        if phase == .choosing { updateHover() }
    }

    public func handle(at point: QuartzPoint, tolerance: Double = 6) -> SelectionHandle? {
        guard let rect, !isLocked else { return nil }
        return Self.handlePoints(rect).first { hypot($0.value.x - point.x, $0.value.y - point.y) <= tolerance }?.key
    }

    public static func handlePoints(_ r: QuartzRect) -> [SelectionHandle: QuartzPoint] {
        [
            .topLeft: QuartzPoint(x: r.minX, y: r.minY), .top: QuartzPoint(x: r.midX, y: r.minY), .topRight: QuartzPoint(x: r.maxX, y: r.minY),
            .right: QuartzPoint(x: r.maxX, y: r.midY), .bottomRight: QuartzPoint(x: r.maxX, y: r.maxY), .bottom: QuartzPoint(x: r.midX, y: r.maxY),
            .bottomLeft: QuartzPoint(x: r.minX, y: r.maxY), .left: QuartzPoint(x: r.minX, y: r.midY),
        ]
    }

    public func mouseDown(at point: QuartzPoint) {
        pointer = point
        if isRuler {
            dragStart = point
            return
        }
        switch phase {
        case .choosing, .dragging:
            dragStart = point
        case .selected:
            if let handle = handle(at: point), let rect {
                resizing = (handle, rect)
            } else if let rect, rect.contains(point) {
                if !isLocked { moveOrigin = (point, rect) }
            } else {
                dragStart = point
            }
        }
    }

    public func mouseDragged(to point: QuartzPoint) {
        pointer = point
        if let resizing {
            if let ratio, let anchor = Self.handlePoints(resizing.rect)[resizing.handle.opposite],
               let display = display(atCenterOf: resizing.rect) {
                let centeredX = resizing.handle == .top || resizing.handle == .bottom
                let centeredY = resizing.handle == .left || resizing.handle == .right
                if let resized = ratioRect(ratio, anchor: anchor, target: point, on: display, centeredX: centeredX, centeredY: centeredY) {
                    setRect(resized, source: .freeform)
                }
                return
            }
            let resized = Self.resized(resizing.rect, handle: resizing.handle, to: point)
            if let clipped = resized.intersection(bounds), clipped.width >= SelectionGeometry.minimumPointSize,
                clipped.height >= SelectionGeometry.minimumPointSize
            {
                setRect(clipped, source: .freeform)
            }
        } else if let moveOrigin {
            let dx = point.x - moveOrigin.pointer.x, dy = point.y - moveOrigin.pointer.y
            setRect(clampedMove(moveOrigin.rect, dx: dx, dy: dy), source: source)
        } else if let start = dragStart, hypot(point.x - start.x, point.y - start.y) >= Self.dragThreshold {
            if isLocked {
                dragStart = nil
                return
            }
            phase = .dragging
            hovered = nil
            if let ratio, let display = topology.display(containing: start) {
                rect = ratioRect(ratio, anchor: start, target: point, on: display)
            } else if isRuler, let display = topology.display(containing: start) {
                rect = rulerRect(from: start, to: point, on: display)
            } else {
                let r = CGRect(
                    x: min(start.x, point.x), y: min(start.y, point.y), width: abs(point.x - start.x), height: abs(point.y - start.y)
                )
                rect = QuartzRect(r).intersection(bounds)
            }
            source = .freeform
        }
    }

    /// Returns true when the gesture produced a (new) selection.
    @discardableResult
    public func mouseUp(at point: QuartzPoint) -> Bool {
        defer {
            dragStart = nil
            moveOrigin = nil
            resizing = nil
        }
        if resizing != nil || moveOrigin != nil { return false }
        if phase == .dragging {
            if let rect, isRuler || (rect.width >= SelectionGeometry.minimumPointSize && rect.height >= SelectionGeometry.minimumPointSize) {
                phase = .selected
                return true
            }
            rect = nil
            phase = .choosing
            updateHover()
            return false
        }
        if dragStart != nil, phase == .choosing, snapsToWindows {
            pointer = point
            updateHover()
            if let hovered {
                select(hovered.rect, source: hovered.source)
                return true
            }
        }
        return false
    }

    func isOutsideClick(at point: QuartzPoint) -> Bool {
        guard phase == .selected, let rect, let start = dragStart else { return false }
        return !rect.contains(point) && hypot(point.x - start.x, point.y - start.y) < Self.dragThreshold
    }

    /// Double-click copy target (CAP-13).
    public func doubleClickTarget(at point: QuartzPoint) -> (QuartzRect, SelectionSource)? {
        if phase == .selected, let rect {
            return rect.contains(point) ? (rect, source) : nil
        }
        guard ratio == nil, !isRuler else { return nil }
        if snapsToWindows {
            let list = candidates(at: point)
            if let candidate = cycledIndex(in: list, at: point).map({ list[$0] }) ?? list.first {
                return (candidate.rect, candidate.source)
            }
        }
        guard let display = topology.display(containing: point) else { return nil }
        return (display.frame, .display(display.id))
    }

    public func select(_ rect: QuartzRect, source: SelectionSource) {
        guard let clipped = rect.intersection(bounds) else { return }
        self.rect = clipped
        self.source = source
        phase = .selected
        hovered = nil
    }

    // MARK: Keyboard nudging (CAP-09)

    /// Moves by 1 pt (10 with Shift); with Option the size changes instead. Never leaves the displays.
    public func nudge(dx: Double, dy: Double, resize: Bool) {
        guard let rect, phase == .selected, !isLocked else { return }
        if resize {
            if let ratio, let display = display(atCenterOf: rect) {
                let scale = frameScales[display.id] ?? display.scale
                let proportions = ratio.proportions
                let change = dx != 0 ? dx / Double(proportions.width) : dy / Double(proportions.height)
                let steps = (change * scale).rounded(change < 0 ? .down : .up) / scale
                let target = QuartzPoint(
                    x: max(rect.minX, rect.maxX + steps * Double(proportions.width)),
                    y: max(rect.minY, rect.maxY + steps * Double(proportions.height))
                )
                if let resized = ratioRect(ratio, anchor: rect.origin, target: target, on: display) {
                    setRect(resized, source: .freeform)
                }
                return
            }
            let r = CGRect(
                x: rect.minX, y: rect.minY, width: max(rect.width + dx, SelectionGeometry.minimumPointSize),
                height: max(rect.height + dy, SelectionGeometry.minimumPointSize))
            setRect(QuartzRect(r).intersection(bounds) ?? rect, source: .freeform)
        } else {
            setRect(clampedMove(rect, dx: dx, dy: dy), source: source)
        }
    }

    private func clampedMove(_ rect: QuartzRect, dx: Double, dy: Double) -> QuartzRect {
        if ratio != nil, let display = display(atCenterOf: rect) {
            let scale = frameScales[display.id] ?? display.scale
            let size = CGSize(width: rect.width, height: rect.height)
            let origin = QuartzPoint(x: rect.minX + dx, y: rect.minY + dy)
            return pixelAlignedRect(origin: origin, size: size, on: display.frame, scale: scale)
        }
        let x = min(max(rect.minX + dx, bounds.minX), bounds.maxX - rect.width)
        let y = min(max(rect.minY + dy, bounds.minY), bounds.maxY - rect.height)
        return QuartzRect(x: x, y: y, width: rect.width, height: rect.height)
    }

    private func display(atCenterOf rect: QuartzRect) -> DisplayDescriptor? {
        topology.display(containing: QuartzPoint(x: rect.midX, y: rect.midY))
    }

    private func ratioRect(
        _ ratio: CaptureAspectRatio, anchor: QuartzPoint, target: QuartzPoint, on display: DisplayDescriptor,
        centeredX: Bool = false, centeredY: Bool = false
    ) -> QuartzRect? {
        let frame = display.frame
        let scale = frameScales[display.id] ?? display.scale
        let aligned = pixelAlignedRect(origin: anchor, size: .zero, on: frame, scale: scale).origin
        let width = Double(ratio.proportions.width), height = Double(ratio.proportions.height)
        let distanceX = target.x - aligned.x, distanceY = target.y - aligned.y
        let left = aligned.x - frame.minX, right = frame.maxX - aligned.x
        let top = aligned.y - frame.minY, bottom = frame.maxY - aligned.y
        let growsLeft = distanceX < 0 || (distanceX == 0 && left > right)
        let growsUp = distanceY < 0 || (distanceY == 0 && top > bottom)
        let allowedWidth = centeredX ? 2 * min(left, right) : (growsLeft ? left : right)
        let allowedHeight = centeredY ? 2 * min(top, bottom) : (growsUp ? top : bottom)
        let projectedWidth = centeredX ? 0 : width
        let projectedHeight = centeredY ? 0 : height
        let steps = (abs(distanceX) * projectedWidth + abs(distanceY) * projectedHeight) * scale
            / (projectedWidth * projectedWidth + projectedHeight * projectedHeight)
        let maxSteps = floor(min(allowedWidth * scale / width, allowedHeight * scale / height) + 1e-7)
        let units = min(steps.rounded(), maxSteps)
        let size = CGSize(width: units * width / scale, height: units * height / scale)
        guard min(size.width, size.height) >= SelectionGeometry.minimumPointSize else { return nil }
        let origin = QuartzPoint(
            x: aligned.x - (centeredX ? size.width / 2 : growsLeft ? size.width : 0),
            y: aligned.y - (centeredY ? size.height / 2 : growsUp ? size.height : 0)
        )
        return pixelAlignedRect(origin: origin, size: size, on: frame, scale: scale)
    }

    private func rulerRect(from start: QuartzPoint, to end: QuartzPoint, on display: DisplayDescriptor) -> QuartzRect {
        let scale = frameScales[display.id] ?? display.scale
        let start = pixelAlignedRect(origin: start, size: .zero, on: display.frame, scale: scale).origin
        let end = pixelAlignedRect(origin: end, size: .zero, on: display.frame, scale: scale).origin
        let size = CGSize(width: max(abs(start.x - end.x), 1 / scale), height: max(abs(start.y - end.y), 1 / scale))
        let origin = QuartzPoint(x: min(start.x, end.x), y: min(start.y, end.y))
        return pixelAlignedRect(origin: origin, size: size, on: display.frame, scale: scale)
    }

    private func pixelAlignedRect(origin: QuartzPoint, size: CGSize, on bounds: QuartzRect, scale: Double) -> QuartzRect {
        let x = ((origin.x - bounds.minX) * scale).rounded() / scale
        let y = ((origin.y - bounds.minY) * scale).rounded() / scale
        return QuartzRect(
            x: bounds.minX + min(max(x, 0), bounds.width - size.width),
            y: bounds.minY + min(max(y, 0), bounds.height - size.height),
            width: size.width, height: size.height
        )
    }

    private func setRect(_ newRect: QuartzRect, source: SelectionSource) {
        guard newRect != rect else { return }
        rect = newRect
        self.source = source
    }

    static func resized(_ r: QuartzRect, handle: SelectionHandle, to p: QuartzPoint) -> QuartzRect {
        var minX = r.minX, minY = r.minY, maxX = r.maxX, maxY = r.maxY
        switch handle {
        case .topLeft: minX = p.x; minY = p.y
        case .top: minY = p.y
        case .topRight: maxX = p.x; minY = p.y
        case .right: maxX = p.x
        case .bottomRight: maxX = p.x; maxY = p.y
        case .bottom: maxY = p.y
        case .bottomLeft: minX = p.x; maxY = p.y
        case .left: minX = p.x
        }
        return QuartzRect(x: min(minX, maxX), y: min(minY, maxY), width: max(abs(maxX - minX), 1), height: max(abs(maxY - minY), 1))
    }

    public func geometry() -> SelectionGeometry? {
        rect.map { SelectionGeometry(rect: $0, source: source, topologyVersion: topology.version) }
    }

    var cocoaCenter: CGPoint? {
        guard let rect else { return nil }
        let primaryHeight = topology.display(topology.primary)?.frame.height ?? 0
        return QuartzConversion.cocoaPoint(fromQuartz: QuartzPoint(x: rect.midX, y: rect.midY), primaryHeight: primaryHeight)
    }

    /// Size label text in pixels of the densest display under the selection (CAP-10).
    public var pixelSizeLabel: String? {
        guard let rect else { return nil }
        let scale = topology.displays.filter { $0.frame.intersects(rect) }.map { frameScales[$0.id] ?? $0.scale }.max() ?? 1
        let size = "\(Int((rect.width * scale).rounded())) × \(Int((rect.height * scale).rounded()))"
        return isRuler ? "\(size) px" : size
    }
}
