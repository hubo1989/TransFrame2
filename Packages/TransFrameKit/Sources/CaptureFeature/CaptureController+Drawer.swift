import AppKit
import SwiftUI
import TFDesignSystem
import TFDomain
import TFLocalization
import TFWorkspaceUI

/// Computes the 1:1 side-by-side frame for the recognition/translation results drawer.
struct DrawerLayout: Equatable, Sendable {
    static let minWidth: Double = 360
    static let minHeight: Double = 280

    static func frame(
        selection rect: QuartzRect,
        displayFrame: QuartzRect,
        gap: Double = DS.Space.s2,
        margin: Double = DS.Space.s1
    ) -> QuartzRect {
        let maxAvailableHeight = max(minHeight, displayFrame.height - margin * 2)
        let height = min(max(rect.height, minHeight), maxAvailableHeight)
        let desiredWidth = max(rect.width, minWidth)

        let rightX = rect.maxX + gap
        let rightSpace = displayFrame.maxX - margin - rightX
        let leftSpace = rect.minX - gap - (displayFrame.minX + margin)

        let width: Double
        let x: Double
        if rightSpace >= desiredWidth {
            width = desiredWidth
            x = rightX
        } else if leftSpace >= desiredWidth {
            width = desiredWidth
            x = rect.minX - gap - width
        } else if rightSpace >= leftSpace && rightSpace >= minWidth {
            width = rightSpace
            x = rightX
        } else if leftSpace >= minWidth {
            width = leftSpace
            x = rect.minX - gap - width
        } else {
            // Ultra-wide or full-screen selection: keep a readable minimum width hugging the visible edge.
            width = min(minWidth, max(1, displayFrame.width - margin * 2))
            x = displayFrame.maxX - margin - width
        }

        let maxY = max(displayFrame.minY + margin, displayFrame.maxY - margin - height)
        let y = min(max(rect.minY, displayFrame.minY + margin), maxY)
        return QuartzRect(x: x, y: y, width: width, height: height)
    }
}

extension CaptureController {
    // MARK: Drawer (INP-05, INP-06, INP-11, INP-12)

    func openDrawer(_ start: @escaping (ResultsModel) -> Void) {
        Task {
            guard let id = await ensureSession(), services.pipeline != nil else { return }
            let model = results ?? ResultsModel(services: services, sessionID: id)
            model.onRunningChanged = { [weak self] running in
                self?.updateScanning(running)
            }
            if let session = observer?.session { model.update(session) }
            results = model
            start(model)
            showDrawerPanel(model)
        }
    }

    func showDrawerPanel(_ model: ResultsModel) {
        let panel = drawerPanel ?? KeyPanel(above: windows.first?.level ?? .floating)
        panel.contentView = NSHostingView(rootView: ResultsDrawerView(model: model) { [weak self] in self?.closeDrawer() }.localized(l10n))
        drawerPanel = panel
        toolbarPlacement = nil
        layoutToolbar()
        panel.orderFrontRegardless()
    }

    /// `C` copies the HEX color of the frozen pixel under the pointer (CAP-12).
    func copyPixelColor() {
        guard let hex = overlays.lazy.compactMap({ $0.hex(at: self.selection.pointer) }).first else { return }
        let pasteboard = services.pasteboard, errors = services.errors, message = l10n.string(.feedbackColorCopied, hex)
        Task {
            try? await pasteboard.write(.string(hex))
            errors.toast(ToastModel(message: message), near: nil)
        }
    }

    func triggerMarkdownExport() {
        run(retry: .exportMarkdown) { id in
            let image = try await self.services.render.image(for: id, purpose: .analysisInput(.safe))
            let services = self.services
            self.finish()
            await MarkdownExportTrigger.enqueue(image: image, services: services)
        }
    }

    func closeDrawer() {
        updateScanning(false)
        drawerPanel?.orderOut(nil)
        drawerPanel = nil
        toolbarPlacement = nil
        windows.first?.makeKey()
    }

    func updateScanning(_ active: Bool) {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        for overlay in overlays {
            overlay.setScanning(active, selection: selection.rect, reduceMotion: reduceMotion)
        }
    }
}
