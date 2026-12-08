import CoreGraphics
import Foundation
import Testing
@testable import TFDomain

@Suite("Geometric Markdown builder")
struct GeometricMarkdownBuilderTests {
    @Test func ordersMultiColumnLayoutWithFullWidthHeader() {
        let observations: [RawObservation] = [
            // Full-width title
            obs("Annual Technical Report", x: 100, y: 20, w: 600, h: 32),
            // Right column (placed earlier in array to verify sorting)
            obs("Right column first paragraph.", x: 440, y: 100, w: 280, h: 16),
            obs("Right column second paragraph.", x: 440, y: 140, w: 280, h: 16),
            // Left column
            obs("Left column first paragraph.", x: 40, y: 100, w: 280, h: 16),
            obs("Left column second paragraph.", x: 40, y: 140, w: 280, h: 16),
        ]

        let markdown = GeometricMarkdownBuilder.build(from: observations)
        let lines = markdown.components(separatedBy: "\n\n")
        #expect(lines.count == 5)
        #expect(lines[0] == "# Annual Technical Report")
        #expect(lines[1] == "Left column first paragraph.")
        #expect(lines[2] == "Left column second paragraph.")
        #expect(lines[3] == "Right column first paragraph.")
        #expect(lines[4] == "Right column second paragraph.")
    }

    @Test func clustersHeadingHierarchy() {
        let observations: [RawObservation] = [
            obs("Document Title", x: 40, y: 20, w: 300, h: 28),
            obs("Section Header", x: 40, y: 70, w: 220, h: 22),
            obs("Subsection", x: 40, y: 110, w: 160, h: 19),
            obs("Body line one with regular size.", x: 40, y: 150, w: 300, h: 16),
            obs("Body line two with regular size.", x: 40, y: 175, w: 300, h: 16),
            obs("Body line three with regular size.", x: 40, y: 200, w: 300, h: 16),
        ]

        let markdown = GeometricMarkdownBuilder.build(from: observations)
        #expect(markdown.contains("# Document Title"))
        #expect(markdown.contains("## Section Header"))
        #expect(markdown.contains("### Subsection"))
        #expect(markdown.contains("Body line one with regular size."))
    }

    @Test func preservesListIndentationAndCodeBlocks() {
        let observations: [RawObservation] = [
            obs("• Top level item", x: 40, y: 20, w: 200, h: 16),
            obs("• Nested item", x: 60, y: 45, w: 200, h: 16),
            obs("1. Ordered item", x: 40, y: 70, w: 200, h: 16),
            obs("func greet(name: String) {", x: 40, y: 120, w: 260, h: 16),
            obs("return \"Hi, \\(name)\"", x: 58, y: 145, w: 220, h: 16),
            obs("}", x: 40, y: 170, w: 20, h: 16),
        ]

        let markdown = GeometricMarkdownBuilder.build(from: observations)
        #expect(markdown.contains("- Top level item\n  - Nested item\n1. Ordered item"))
        #expect(markdown.contains("```\nfunc greet(name: String) {\n  return \"Hi, \\(name)\"\n}\n```"))
    }

    @Test func convertsAlignedGridIntoMarkdownTable() {
        let observations: [RawObservation] = [
            obs("Name", x: 40, y: 20, w: 60, h: 16),
            obs("Role", x: 200, y: 20, w: 60, h: 16),
            obs("Score", x: 360, y: 20, w: 60, h: 16),
            obs("Alice", x: 40, y: 50, w: 60, h: 16),
            obs("Builder", x: 200, y: 50, w: 70, h: 16),
            obs("98", x: 360, y: 50, w: 30, h: 16),
            obs("Bob", x: 40, y: 80, w: 50, h: 16),
            obs("Reviewer", x: 200, y: 80, w: 80, h: 16),
            obs("95", x: 360, y: 80, w: 30, h: 16),
        ]

        let markdown = GeometricMarkdownBuilder.build(from: observations)
        let expected = """
        | Name | Role | Score |
        | --- | --- | --- |
        | Alice | Builder | 98 |
        | Bob | Reviewer | 95 |
        """
        #expect(markdown == expected)
    }

    @Test func recognitionSettingsDecodesMarkdownFieldsWithDefaults() throws {
        let legacyJSON = Data(#"{"ocrEngine":"visionText"}"#.utf8)
        let decoded = try JSONDecoder().decode(RecognitionSettings.self, from: legacyJSON)
        #expect(decoded.markdownEngine == .localServer)
        #expect(decoded.markdownVLMProvider == .openAI)
    }

    private func obs(_ text: String, x: Double, y: Double, w: Double, h: Double) -> RawObservation {
        RawObservation(text: text, box: FrameRect(x: x, y: y, width: w, height: h))
    }
}
