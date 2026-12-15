import AppKit
@testable import CaptureFeature
import SwiftUI
import Testing
import TFDesignSystem
import TFDomain
import TFDomainTestSupport

@MainActor
@Suite("Quick access thumbnail layout")
struct QuickAccessPreviewTests {
    @Test func thumbnailSizeFitsWideAndTallScreenshotsWithinBounds() {
        let wide = QuickAccessPreview.thumbnailSize(for: CGSize(width: 1920, height: 1080))
        #expect(wide == CGSize(width: 160, height: 90))

        let tall = QuickAccessPreview.thumbnailSize(for: CGSize(width: 300, height: 1200))
        #expect(tall == CGSize(width: 64, height: 104))

        let square = QuickAccessPreview.thumbnailSize(for: CGSize(width: 500, height: 500))
        #expect(square == CGSize(width: 104, height: 104))
    }

    @Test func largeScreenshotThumbnailFitsInsideBoundedFrameWithoutOverflow() {
        let largeImage = TestImages.solid(width: 2400, height: 1600, color: .white)
        let thumbnail = DraggableCapture(image: largeImage, encoder: FakeImageCodec())

        #expect(thumbnail.intrinsicContentSize == NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric))
        #expect(thumbnail.imageScaling == .scaleProportionallyUpOrDown)
        #expect(thumbnail.layer?.masksToBounds == true)

        let expectedSize = QuickAccessPreview.thumbnailSize(for: largeImage.pointSize)
        let hosting = NSHostingView(
            rootView: CaptureThumbnail(view: thumbnail)
                .frame(width: expectedSize.width, height: expectedSize.height)
                .fixedSize()
        )
        let fitted = hosting.fittingSize
        #expect(fitted == expectedSize)

        hosting.frame = NSRect(origin: .zero, size: fitted)
        hosting.layoutSubtreeIfNeeded()
        #expect(thumbnail.frame.size == expectedSize)
    }
}
