import AppKit
import SwiftUI
import Testing
import TFDesignSystem
import TFDomain
import TFLocalization
@testable import TFWorkspaceUI

/// Off-screen render of the status bar row in every phase (visual check for HUBO-71 follow-up).
@Suite("Update menu row render")
@MainActor
struct UpdateMenuRowRenderTests {
    /// Every finished outcome stays readable in the row after its toast has been consumed (Codex P2).
    @Test func everyOutcomeIsReadableAfterTheNoticeIsConsumed() {
        let l10n = Localizer(preference: "en")
        for kind in [UpdateFlowNotice.Kind.upToDate, .unavailable, .failed] {
            let model = UpdateFlowModel()
            model.checkStarted()
            switch kind {
            case .upToDate: model.upToDate()
            case .unavailable: model.unavailable()
            case .failed: model.failed("offline")
            }
            model.clearNotice()
            let note = UpdateFlowPresentation.outcomeNote(
                model.outcome ?? UpdateFlowNotice(id: 0, kind: kind), currentVersion: "1.0", localizer: l10n
            )
            #expect(model.phase == .idle)
            #expect(!note.text.isEmpty, "\(kind) must leave a readable note")
        }
    }

    @Test func renderPhases() throws {
        let l10n = Localizer(preference: "zh-Hans")
        func row(_ phase: UpdateFlowPhase) -> NSView {
            let model = UpdateFlowModel()
            switch phase {
            case .checking: model.checkStarted()
            case .available: model.checkStarted(); model.updateFound(version: "0.0.011")
            case .downloading:
                model.checkStarted()
                model.updateFound(version: "0.0.011")
                model.downloadStarted()
                model.downloadProgress(received: 600, expected: 1_000)
            case .extracting: model.extractionStarted(); model.extractionProgress(0.4)
            case .readyToRelaunch: model.readyToRelaunch()
            default: break
            }
            return NSHostingView(rootView: UpdateMenuRow(model: model, localizer: l10n, appVersion: "0.0.010"))
        }
        func outcomeRow(_ kind: UpdateFlowNotice.Kind) -> NSView {
            let model = UpdateFlowModel()
            model.checkStarted()
            switch kind {
            case .upToDate: model.upToDate()
            case .unavailable: model.unavailable()
            case .failed: model.failed("network unreachable")
            }
            model.clearNotice()
            return NSHostingView(rootView: UpdateMenuRow(model: model, localizer: l10n, appVersion: "0.0.010"))
        }
        let rows: [NSView] = [
            row(.idle), row(.checking), row(.available), row(.downloading(progress: nil)),
            row(.extracting(progress: 0)), row(.readyToRelaunch),
            outcomeRow(.upToDate), outcomeRow(.unavailable), outcomeRow(.failed),
        ]
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.frame = NSRect(x: 0, y: 0, width: 260, height: 22 * 9)
        let icons = NSHostingView(rootView: HStack(spacing: 8) {
            let iconPhases: [UpdateFlowPhase] = [
                .idle, .checking, .available, .downloading(progress: 0.5), .extracting(progress: 0.5), .readyToRelaunch,
            ]
            ForEach(Array(iconPhases.enumerated()), id: \.offset) { _, p in
                UpdateFlowIcon(state: UpdateFlowPresentation.iconState(for: p), label: "", action: {})
            }
        }.padding(6))
        icons.frame = NSRect(x: 0, y: 22 * 9, width: 260, height: 34)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 260, height: 22 * 9 + 34))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        container.addSubview(stack)
        container.addSubview(icons)
        container.layoutSubtreeIfNeeded()
        let rep = try #require(container.bitmapImageRepForCachingDisplay(in: container.bounds))
        container.cacheDisplay(in: container.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: "/tmp/row_render.png"))
    }
}
