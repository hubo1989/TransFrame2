import AppKit
import QuartzCore
import TFDomain

/// What the image layer shows.
enum CanvasContents: Sendable {
    case surface(IOSurface)
    case image(CGImage)
}

/// Reusable IOSurfaces for canvas renders. A surface CoreAnimation still reads is never drawn into.
@MainActor
final class CanvasSurfacePool {
    /// Larger canvases (long scroll captures) exceed the GPU texture limit and fall back to a bitmap.
    static let maximumDimension = 16_384
    private var spare: [IOSurface] = []
    var spareCount: Int { spare.count }

    func acquire(width: Int, height: Int, space: CGColorSpace) -> IOSurface? {
        guard width > 0, height > 0, width <= Self.maximumDimension, height <= Self.maximumDimension else { return nil }
        spare.removeAll { $0.width != width || $0.height != height }
        let surface: IOSurface
        if let index = spare.firstIndex(where: { !$0.isInUse }) {
            surface = spare.remove(at: index)
        } else {
            let properties: [IOSurfacePropertyKey: any Sendable] = [.width: width, .height: height, .bytesPerElement: 4, .pixelFormat: Self.bgra]
            guard let created = IOSurface(properties: properties) else { return nil }
            surface = created
        }
        if let colorSpace = space.copyPropertyList() { IOSurfaceSetValue(surface, kIOSurfaceColorSpace, colorSpace) }
        return surface
    }

    func recycle(_ surface: IOSurface) {
        guard spare.count < 2,
              spare.allSatisfy({ $0.width == surface.width && $0.height == surface.height }) else { return }
        spare.append(surface)
    }

    func releaseSpare() { spare.removeAll() }

    private static let bgra: UInt32 = 0x4247_5241
}

/// Transparent, event-transparent layer for drafts and handles above the canvas image (ANN-09).
@MainActor
final class CanvasOverlayView: NSView {
    weak var canvas: DocumentCanvasView?
    init(canvas: DocumentCanvasView) {
        self.canvas = canvas
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = .clear
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.clear(dirtyRect)
        canvas?.drawOverlay(in: context)
        canvas?.overlayDidDraw()
    }
}

extension CanvasCursor {
    @MainActor
    var nsCursor: NSCursor {
        switch self {
        case .arrow: .arrow
        case .crosshair: .crosshair
        case .iBeam: .iBeam
        case .move: .openHand
        case .moving: .closedHand
        case .resize(let handle):
            switch handle {
            case .topLeft: .frameResize(position: .topLeft, directions: .all)
            case .top: .frameResize(position: .top, directions: .all)
            case .topRight: .frameResize(position: .topRight, directions: .all)
            case .right: .frameResize(position: .right, directions: .all)
            case .bottomRight: .frameResize(position: .bottomRight, directions: .all)
            case .bottom: .frameResize(position: .bottom, directions: .all)
            case .bottomLeft: .frameResize(position: .bottomLeft, directions: .all)
            case .left: .frameResize(position: .left, directions: .all)
            case .start, .end, .pointer: .crosshair
            }
        }
    }
}

@MainActor
extension DocumentCanvasView {
    /// Uncommitted segments render only here, never through the export session.
    public func setTranslationPreview(_ segments: [BilingualSegment]) {
        previewSegments = segments
        scheduleRender()
    }

    func renderSession(_ session: DocumentSession) -> DocumentSession {
        CanvasTranslationPreview.session(session, segments: previewSegments, operation: previewOperation)
    }

    nonisolated static func colorSpace(of base: PixelImage) -> CGColorSpace {
        base.cgImage.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
    }
}

@MainActor
enum CanvasTranslationPreview {
    static func session(_ session: DocumentSession, segments: [BilingualSegment], operation: OperationID) -> DocumentSession {
        guard let first = segments.first else { return session }
        var display = session
        let previous = session.translation?.target == first.to ? session.translation?.effectiveResult?.segments ?? [] : []
        let newIDs = Set(segments.map(\.id))
        let engine = session.translation?.effective ?? .openAICompatible
        let combined = previous.filter { !newIDs.contains($0.id) } + segments
        display.translation = TranslationOutcome(
            operation: operation, routing: .ordered([engine]),
            results: [EngineResult(id: engine, segments: combined)], effective: engine, target: first.to
        )
        display.presentation.showsTranslationOverlay = true
        return display
    }
}
