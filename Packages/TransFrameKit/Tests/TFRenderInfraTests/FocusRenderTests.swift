import CoreGraphics
import Testing
import TFDomain
import TFDomainTestSupport
import TFRenderInfra

@Suite("Focus annotations")
struct FocusRenderTests {
    private let canvas = CanvasRect(x: 0, y: 0, width: 100, height: 100)

    @Test func spotlightDimmingLeavesItsInteriorUnchanged() async throws {
        let annotation = Annotation.spotlight(FocusAnnotation(rect: DocumentRect(x: 30, y: 30, width: 40, height: 40)))
        let output = try await render(annotation, base: TestImages.solid(width: 100, height: 100), protected: [])
        #expect(TestImages.pixel(output, x: 50, y: 50).r == 255)
        #expect(TestImages.pixel(output, x: 10, y: 10).r < 150)
    }

    @Test func lensDoublesSourcePixelsAndKeepsProtectedPixelsCovered() async throws {
        let context = try #require(TestImages.context(width: 100, height: 100))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(canvas.raw)
        context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        context.fill(CGRect(x: 40, y: 0, width: 6, height: 100))
        let base = PixelImage(cgImage: try #require(context.makeImage()), scale: 1)
        let annotation = Annotation.magnifier(FocusAnnotation(rect: DocumentRect(x: 20, y: 20, width: 60, height: 60)))
        let raw = try await render(annotation, base: base, protected: [])
        let guarded = try await render(annotation, base: base, protected: [DocumentRect(x: 40, y: 0, width: 6, height: 100)])
        #expect(TestImages.pixel(raw, x: 36, y: 50).g == 0)
        #expect(TestImages.pixel(raw, x: 36, y: 50).r == 255)
        #expect(TestImages.pixel(guarded, x: 36, y: 50).r == 0)
        #expect(TestImages.pixel(guarded, x: 66, y: 50).r == 255)
    }

    private func render(_ annotation: Annotation, base: PixelImage, protected: [DocumentRect]) async throws -> PixelImage {
        let plan = RenderPlan(
            session: SessionID(), editRevision: 0, canvas: base.pixelSize, scale: 1, background: .transparent,
            layers: [
                .base(source: DocumentRect(canvas.raw), destination: canvas),
                .decorations([PlacedAnnotation(annotation: annotation, offsetX: 0, offsetY: 0)]),
            ],
            contentFrame: canvas, protectedSource: protected
        )
        return try await CoreGraphicsRenderer().image(for: plan, base: base)
    }
}
