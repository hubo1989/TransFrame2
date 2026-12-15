import AppKit
import SwiftUI
import TFDesignSystem

/// Content shown in the floating translation preview card when hovering dense or overflowed text.
struct InPlaceTranslationPopoverContent: Equatable, Sendable {
    let translated: String
    let source: String
    let isOverflowed: Bool
}

/// Non-activating floating card positioned beside a hovered in-place translation segment.
/// Mirrors `HoverHintPresenter` so it floats reliably above capture overlay windows without taking focus.
@MainActor
final class InPlaceTranslationPopoverPresenter {
    private static let normalDelay: Duration = .milliseconds(220)
    private static let warmWindow: Duration = .milliseconds(700)

    private var panel: NSPanel?
    private var host: NSHostingController<InPlaceTranslationPopoverView>?
    private var showTask: Task<Void, Never>?
    private var lastHidden: ContinuousClock.Instant?
    private(set) var shown: InPlaceTranslationPopoverContent?

    func present(_ content: InPlaceTranslationPopoverContent, anchorInView rect: CGRect, of view: NSView) {
        if shown == content { return }
        showTask?.cancel()
        showTask = nil
        let isWarm = shown != nil || lastHidden.map { ContinuousClock.now - $0 < Self.warmWindow } ?? false
        if content.isOverflowed || isWarm {
            showNow(content, anchorInView: rect, of: view)
            return
        }
        showTask = Task { [weak self, weak view] in
            try? await Task.sleep(for: Self.normalDelay)
            guard !Task.isCancelled, let self, let view else { return }
            self.showNow(content, anchorInView: rect, of: view)
        }
    }

    func dismiss() {
        showTask?.cancel()
        showTask = nil
        guard shown != nil else { return }
        shown = nil
        lastHidden = .now
        panel?.orderOut(nil)
    }

    private func showNow(_ content: InPlaceTranslationPopoverContent, anchorInView rect: CGRect, of view: NSView) {
        guard let window = view.window, window.isVisible else { return }
        let panel = self.panel ?? makePanel()
        let host = self.host ?? NSHostingController(rootView: InPlaceTranslationPopoverView(content: content))
        if self.host == nil {
            host.sizingOptions = []
            panel.contentViewController = host
            self.host = host
        }
        host.rootView = InPlaceTranslationPopoverView(content: content)
        let size = host.sizeThatFits(in: CGSize(width: 340, height: 320))
        let anchorRect = window.convertToScreen(view.convert(rect, to: nil))
        let screen = window.screen ?? NSScreen.screens.first { $0.frame.intersects(anchorRect) }
        let area = window.level.rawValue > NSWindow.Level.mainMenu.rawValue ? screen?.frame : screen?.visibleFrame
        let gap: CGFloat = DS.Space.s1
        var origin = CGPoint(x: anchorRect.midX - size.width / 2, y: anchorRect.maxY + gap)
        if let area {
            if origin.y + size.height > area.maxY {
                origin.y = anchorRect.minY - size.height - gap
            }
            if origin.y < area.minY {
                origin.y = max(area.minY, area.maxY - size.height)
            }
            origin.x = min(max(origin.x, area.minX + gap), area.maxX - size.width - gap)
        }
        panel.level = NSWindow.Level(rawValue: max(window.level.rawValue, NSWindow.Level.popUpMenu.rawValue) + 1)
        panel.setFrame(CGRect(origin: origin, size: size), display: true)
        panel.orderFrontRegardless()
        shown = content
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.setAccessibilityElement(false)
        self.panel = panel
        return panel
    }
}

private struct InPlaceTranslationPopoverView: View {
    let content: InPlaceTranslationPopoverContent

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s1) {
            Text(content.translated)
                .font(DS.Typography.body)
                .foregroundStyle(DS.Palette.primary)
                .fixedSize(horizontal: false, vertical: true)
            if !content.source.isEmpty && content.source != content.translated {
                Divider()
                Text(content.source)
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Palette.secondary)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, DS.Space.s3)
        .padding(.vertical, DS.Space.s2)
        .frame(maxWidth: 320, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous)
                .fill(DS.Palette.surfaceWindow)
                .overlay(
                    RoundedRectangle(cornerRadius: DS.Radius.m, style: .continuous)
                        .strokeBorder(DS.Palette.separator, lineWidth: 1)
                )
        )
        .dsShadow(DS.Shadow.floating)
        .padding(DS.Space.s2)
    }
}
