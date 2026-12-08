import AppKit
import Testing
import TFDesignSystem
import TFDomain
import TFDomainTestSupport
import TFWorkspaceUI
@testable import CaptureFeature

@Suite("Drawer 1:1 layout and scan overlay")
@MainActor
struct DrawerLayoutTests {
    private let display = QuartzRect(x: 0, y: 0, width: 1440, height: 900)

    @Test func regularSelectionMatchesOneToOneOnRight() {
        let selection = QuartzRect(x: 100, y: 120, width: 420, height: 340)
        let frame = DrawerLayout.frame(selection: selection, displayFrame: display)
        #expect(frame.width == 420)
        #expect(frame.height == 340)
        #expect(frame.minX == selection.maxX + DS.Space.s2)
        #expect(frame.minY == selection.minY)
        #expect(display.contains(frame))
    }

    @Test func tallSelectionExceedsOld520CapAndMatchesHeight() {
        let selection = QuartzRect(x: 80, y: 40, width: 460, height: 820)
        let frame = DrawerLayout.frame(selection: selection, displayFrame: display)
        #expect(frame.height == 820)
        #expect(frame.height >= selection.height)
        #expect(frame.width == 460)
        #expect(frame.minX == selection.maxX + DS.Space.s2)
        #expect(display.contains(frame))
    }

    @Test func narrowSelectionUsesMinimumWidth() {
        let selection = QuartzRect(x: 100, y: 100, width: 180, height: 600)
        let frame = DrawerLayout.frame(selection: selection, displayFrame: display)
        #expect(frame.width == DrawerLayout.minWidth)
        #expect(frame.height == 600)
        #expect(display.contains(frame))
    }

    @Test func ultraTallSelectionClampsToDisplayHeight() {
        let selection = QuartzRect(x: 100, y: 0, width: 400, height: 960)
        let frame = DrawerLayout.frame(selection: selection, displayFrame: display)
        #expect(frame.height == display.height - DS.Space.s1 * 2)
        #expect(display.contains(frame))
    }

    @Test func nearRightEdgeFlipsToLeftWithoutOverlap() {
        let selection = QuartzRect(x: 1000, y: 100, width: 400, height: 500)
        let frame = DrawerLayout.frame(selection: selection, displayFrame: display)
        #expect(frame.width == 400)
        #expect(frame.height == 500)
        #expect(frame.maxX <= selection.minX)
        #expect(display.contains(frame))
    }

    @Test func ultraWideSelectionClampsToMinimumWidthAtEdge() {
        let selection = QuartzRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = DrawerLayout.frame(selection: selection, displayFrame: display)
        #expect(frame.width == DrawerLayout.minWidth)
        #expect(frame.height == display.height - DS.Space.s1 * 2)
        #expect(display.contains(frame))
    }

    @Test func overlayViewTogglesScanEffectForSelection() {
        let frame = TestImages.frozen([TestImages.display(1, x: 0, y: 0, width: 800, height: 600, scale: 1)]).frames[0]
        let overlay = OverlayView(frame: frame)
        let region = QuartzRect(x: 100, y: 100, width: 300, height: 400)

        overlay.setScanning(true, selection: region, reduceMotion: false)
        let scanView = overlay.subviews.compactMap { $0 as? TFWorkspaceUI.ScanEffectView }.first
        #expect(scanView?.isScanning == true)

        overlay.setScanning(false, selection: region, reduceMotion: false)
        #expect(scanView?.isScanning == false)

        overlay.setScanning(true, selection: region, reduceMotion: true)
        #expect(scanView?.isScanning == true)
        overlay.setScanning(false, selection: region, reduceMotion: true)
        #expect(scanView?.isScanning == false)
    }
}
