import TFDesignSystem
import TFDomain
import TFLocalization

/// Shared confirmation + enqueue helper for background Markdown export (HUBO-25).
@MainActor
public enum MarkdownExportTrigger {
    @discardableResult
    public static func enqueue(image: PixelImage, services: WorkspaceServices) async -> Bool {
        guard let workflow = services.markdownExport else { return false }
        let settings = services.settings.snapshot
        if settings.recognition.markdownEngine == .localServer,
           services.isLocalMarkdownModelAvailable?(settings.recognition.paddle.modelDirectory) == false {
            guard confirmServerModelDownload(localizer: services.localizer) else {
                return false
            }
        }
        _ = await workflow.enqueue(image: image, settings: settings)
        return true
    }

    public static func confirmServerModelDownload(localizer l: Localizer) -> Bool {
        let choice = SystemAlert.present(
            title: l[.markdownServerDownloadConfirmTitle],
            message: l[.markdownServerDownloadConfirmMessage],
            buttons: [
                AlertButton(l[.enginesPaddleDownload]),
                AlertButton(l[.actionCancel], role: .cancel),
            ],
            style: .informational
        )
        return choice == 0
    }
}
