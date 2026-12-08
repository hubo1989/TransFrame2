import AppKit
import SwiftUI
import TFDesignSystem
import TFDomain
import TFLocalization
import TFWorkspaceUI

extension CaptureController {
    // MARK: Drawer (INP-05, INP-06, INP-11, INP-12)

    func openDrawer(_ start: @escaping (ResultsModel) -> Void) {
        Task {
            guard let id = await ensureSession(), services.pipeline != nil else { return }
            let model = results ?? ResultsModel(services: services, sessionID: id)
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
        drawerPanel?.orderOut(nil)
        drawerPanel = nil
        toolbarPlacement = nil
        windows.first?.makeKey()
    }
}
