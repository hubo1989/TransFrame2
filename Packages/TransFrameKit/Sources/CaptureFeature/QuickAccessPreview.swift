import AppKit
import SwiftUI
import TFDesignSystem
import TFDomain
import TFWorkspaceUI
import UniformTypeIdentifiers

@MainActor
final class QuickAccessPreview {
    private let encoder: any ImageEncoding
    private var panel: NSPanel?
    private var renderTask: Task<Void, Never>?
    private var expiration: Task<Void, Never>?

    init(encoder: any ImageEncoding) {
        self.encoder = encoder
    }

    func show(_ session: SessionID, using services: WorkspaceServices, near point: CGPoint? = nil) {
        dismiss()
        let owner = SessionOwner.workflow(OperationID())
        renderTask = Task { [weak self] in
            await services.sessions.retain(session, by: owner)
            let image = try? await services.render.image(for: session, purpose: .clipboard)
            await services.sessions.release(session, by: owner)
            guard let self, let image, !Task.isCancelled else { return }
            present(image, closeTitle: services.localizer[.actionClose], near: point)
        }
    }

    func dismiss() {
        renderTask?.cancel()
        renderTask = nil
        expiration?.cancel()
        expiration = nil
        panel?.orderOut(nil)
        panel = nil
    }

    private func present(_ image: PixelImage, closeTitle: String, near point: CGPoint?) {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        let thumbnail = DraggableCapture(image: image, encoder: encoder)
        thumbnail.dragBegan = { [weak self] in self?.expiration?.cancel() }
        thumbnail.dragEnded = { [weak self, weak panel] accepted in
            guard let self, let panel, self.panel === panel else { return }
            if accepted { self.dismiss() } else { self.scheduleExpiration() }
        }
        let thumbSize = Self.thumbnailSize(for: image.pointSize)
        let content = CaptureThumbnail(view: thumbnail)
            .frame(width: thumbSize.width, height: thumbSize.height)
            .overlay(alignment: .topTrailing) {
                IconButton(closeTitle, systemImage: "xmark.circle.fill") { [weak self] in self?.dismiss() }
                    .padding(DS.Space.s1)
            }
            .padding(DS.Space.s1)
            .chrome(.floating, shape: .rounded(DS.Radius.l))
            .chromeGroup()
            .padding(DS.Space.s1)
            .fixedSize()
        let view = NSHostingView(rootView: content)
        panel.contentView = view
        let size = view.fittingSize
        let anchor = point ?? NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(anchor) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        panel.setFrame(NSRect(
            x: visible.maxX - size.width - DS.Space.s5, y: visible.minY + DS.Space.s5,
            width: size.width, height: size.height
        ), display: true)
        self.panel = panel
        panel.orderFrontRegardless()
        scheduleExpiration()
    }

    private func scheduleExpiration() {
        expiration?.cancel()
        expiration = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            self?.dismiss()
        }
    }

    static func thumbnailSize(
        for imageSize: CGSize,
        maxSize: CGSize = CGSize(width: 160, height: 104),
        minSize: CGSize = CGSize(width: 64, height: 48)
    ) -> CGSize {
        guard imageSize.width > 0, imageSize.height > 0 else { return maxSize }
        let scale = min(maxSize.width / imageSize.width, maxSize.height / imageSize.height)
        let fittedWidth = min(maxSize.width, max(minSize.width, (imageSize.width * scale).rounded()))
        let fittedHeight = min(maxSize.height, max(minSize.height, (imageSize.height * scale).rounded()))
        return CGSize(width: fittedWidth, height: fittedHeight)
    }
}

struct CaptureThumbnail: NSViewRepresentable {
    let view: DraggableCapture
    func makeNSView(context: Context) -> DraggableCapture { view }
    func updateNSView(_ nsView: DraggableCapture, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: DraggableCapture, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 160, height: proposal.height ?? 104)
    }
}

@MainActor
final class DraggableCapture: NSImageView, NSDraggingSource {
    private let promise: ScreenshotFilePromise
    var dragBegan: (() -> Void)?
    var dragEnded: ((Bool) -> Void)?

    init(image: PixelImage, encoder: any ImageEncoding) {
        promise = ScreenshotFilePromise(image: image, encoder: encoder)
        super.init(frame: .zero)
        let pointSize = image.pointSize
        self.image = NSImage(cgImage: image.cgImage, size: NSSize(width: pointSize.width, height: pointSize.height))
        imageScaling = .scaleProportionallyUpOrDown
        imageAlignment = .alignCenter
        wantsLayer = true
        layer?.cornerRadius = DS.Radius.m
        layer?.masksToBounds = true
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(.defaultLow, for: .vertical)
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func mouseDown(with event: NSEvent) {}

    override func mouseDragged(with event: NSEvent) {
        guard let image else { return }
        let provider = NSFilePromiseProvider(fileType: UTType.png.identifier, delegate: promise)
        provider.userInfo = promise
        let item = NSDraggingItem(pasteboardWriter: provider)
        item.setDraggingFrame(bounds, contents: image)
        dragBegan?()
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        dragEnded?(operation.contains(.copy))
    }
}

private final class ScreenshotFilePromise: NSObject, NSFilePromiseProviderDelegate {
    private let image: PixelImage
    private let encoder: any ImageEncoding
    private let queue = OperationQueue()
    private let name = "Screenshot-\(UUID().uuidString.prefix(8)).png"

    init(image: PixelImage, encoder: any ImageEncoding) {
        self.image = image
        self.encoder = encoder
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        name
    }

    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue { queue }

    nonisolated func filePromiseProvider(
        _ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping (Error?) -> Void
    ) {
        do {
            let data = try encoder.encode(image, format: .png, quality: 1)
            try data.write(to: url, options: .atomic)
            completionHandler(nil)
        } catch {
            completionHandler(error)
        }
    }
}
