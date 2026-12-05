import CoreGraphics
import Testing
import TFDomain
import TFDomainTestSupport
import TFRenderInfra

@Suite("Image retouching")
struct RetouchRenderTests {
    private let frame = CanvasRect(x: 0, y: 0, width: 120, height: 80)
    private let area = DocumentRect(x: 24, y: 20, width: 70, height: 32)

    @Test func erasingRepairsAnObjectAndKeepsSurroundingPixels() async throws {
        let output = try await render(RetouchAnnotation(rect: area))
        #expect(TestImages.pixel(output, x: 27, y: 25).r == 255)
        #expect(TestImages.pixel(output, x: 56, y: 40).g == 255)
        #expect(TestImages.pixel(output, x: 4, y: 4).b == 255)
    }

    @Test func replacementPaintsNewGlyphsWithoutLeavingOriginalPixels() async throws {
        let output = try await render(RetouchAnnotation(rect: area, replacement: "New", fontSize: 20))
        let pixels = TestImages.bytes(output)
        let rowBytes = pixels.count / output.pixelSize.height
        var original = 0
        var replacement = 0
        for row in 0..<output.pixelSize.height {
            for column in 0..<output.pixelSize.width {
                let offset = row * rowBytes + column * 4
                if pixels[offset] > 200, pixels[offset + 1] < 45, pixels[offset + 2] < 45 { original += 1 }
                if pixels[offset] < 20, pixels[offset + 1] < 20, pixels[offset + 2] < 20 { replacement += 1 }
            }
        }
        #expect(original == 0)
        #expect(replacement > 15)
    }

    private func render(_ retouch: RetouchAnnotation) async throws -> PixelImage {
        let context = try #require(TestImages.context(width: 120, height: 80))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(frame.raw)
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 27, y: 80 - 49, width: 57, height: 24))
        let image = PixelImage(cgImage: try #require(context.makeImage()), scale: 1)
        let plan = RenderPlan(
            session: SessionID(), editRevision: 1, canvas: image.pixelSize, scale: 1, background: .transparent,
            layers: [
                .base(source: DocumentRect(frame.raw), destination: frame),
                .retouches([PlacedAnnotation(annotation: .retouch(retouch), offsetX: 0, offsetY: 0)]),
            ],
            contentFrame: frame
        )
        return try await CoreGraphicsRenderer().image(for: plan, base: image)
    }
}
