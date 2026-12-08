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

    func closeDrawer() {
        drawerPanel?.orderOut(nil)
        drawerPanel = nil
        toolbarPlacement = nil
        windows.first?.makeKey()
    }
}
