import AppKit
import Testing
import TFDomain
@testable import TFWorkspaceUI

@Suite("Update menu images")
@MainActor
struct UpdateFlowPresentationTests {
    @Test(arguments: [
        UpdateFlowPhase.idle, .checking, .available, .downloading(progress: nil),
        .downloading(progress: 0.42), .extracting(progress: 0.7), .readyToRelaunch, .installing,
    ])
    func rendersTemplateImageForEveryPhase(_ phase: UpdateFlowPhase) {
        let image = UpdateFlowPresentation.menuImage(for: UpdateFlowPresentation.iconState(for: phase))

        #expect(image.size == NSSize(width: 16, height: 16))
        #expect(image.isTemplate)
        #expect(image.cgImage(forProposedRect: nil, context: nil, hints: nil) != nil)
    }
}
