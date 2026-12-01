import CoreGraphics
import Testing
import TFDomain
import TFDomainTestSupport
@testable import TFPipelines

@Suite("Tiled recognition: cuts that clip lines")
struct ImageTilingTests {
    private let left = CGRect(x: 0, y: 0, width: 2000, height: 2000)
    private let right = CGRect(x: 1952, y: 0, width: 1888, height: 2000)

    private func frame(_ box: CGRect) -> FrameRect {
        FrameRect(x: Double(box.minX), y: Double(box.minY), width: Double(box.width), height: Double(box.height))
    }

    /// Observations in the coordinates of the part that read them.
    private func lines(_ items: (String, CGRect)...) -> RawRecognition {
        RawRecognition(observations: items.map { text, box in RawObservation(text: text, box: frame(box)) })
    }

    /// A paragraph holding every line of `raw`.
    private func paragraph(_ raw: RawRecognition, box: CGRect) -> RawRecognition {
        var structured = raw
        structured.blocks = [RawBlock(kind: .paragraph, box: frame(box))]
        structured.observations = raw.observations.map { observation in
            var observation = observation
            observation.blockIndex = 0
            return observation
        }
        return structured
    }

    private func box(_ observation: RawObservation) -> CGRect { observation.box.raw }

    /// Left tile x 1497..1997, right tile x 1952 (its edge)..2066: the line at x 1497..2102 is cut.
    private var cutLine: (tiles: [(CGRect, RawRecognition)], seam: ImageTiling.Seam) {
        let tiles: [(CGRect, RawRecognition)] = [
            (left, lines(
                ("任务 TF-3000已完成，等待复核后归档到季", CGRect(x: 1497, y: 70, width: 500, height: 32)),
                ("Job TF-3002 completed", CGRect(x: 1520, y: 113, width: 279, height: 29)))),
            (right, lines(("小季度报表", CGRect(x: 0, y: 66, width: 114, height: 34)))),
        ]
        let seam = ImageTiling.Seam(rect: CGRect(x: 1465, y: 34, width: 633, height: 100), vertical: true, cut: 1952...2000)
        return (tiles, seam)
    }

    @Test func linesCrossingACutGetAStripThatHoldsThemWhole() {
        #expect(ImageTiling.seams(cutLine.tiles, maxEdge: 2000) == [cutLine.seam])
    }

    @Test func linesOneTileReadsWholeNeedNoStrip() {
        // The line begins 4 px inside the shared band and the right tile reads all of it.
        #expect(ImageTiling.seams([
            (left, lines(("任务", CGRect(x: 1948, y: 860, width: 49, height: 30)))),
            (right, lines(("任务TF-3018 已完成，等待复核后归档到季度报表", CGRect(x: 0, y: 857, width: 555, height: 41)))),
        ], maxEdge: 2000).isEmpty)
        // The line begins after the band and the left tile reported the same start.
        #expect(ImageTiling.seams([
            (left, lines(("Jo", CGRect(x: 1975, y: 907, width: 23, height: 26)))),
            (right, lines(("Job TF-3019 completed", CGRect(x: 23, y: 907, width: 276, height: 26)))),
        ], maxEdge: 2000).isEmpty)
        // The line ends inside the band; the right tile sees its last letters and nothing past the cut.
        #expect(ImageTiling.seams([
            (left, lines(("Hello world", CGRect(x: 1900, y: 907, width: 98, height: 26)))),
            (right, lines(("rld", CGRect(x: 0, y: 907, width: 46, height: 26)))),
        ], maxEdge: 2000).isEmpty)
    }

    @Test func aLineOnlyOneTileReportedGetsTheWholeBudgetOnItsOpenSide() {
        let nothing = RawRecognition(observations: [])
        let tail = ImageTiling.seams([
            (left, lines(("Job TF-", CGRect(x: 1907, y: 1811, width: 90, height: 26)))), (right, nothing),
        ], maxEdge: 2000)
        #expect(tail == [ImageTiling.Seam(rect: CGRect(x: 1875, y: 1779, width: 1965, height: 90), vertical: true, cut: 1952...2000)])
        let head = ImageTiling.seams([
            (left, nothing), (right, lines(("TF-4050 completed", CGRect(x: 0, y: 1811, width: 235, height: 29)))),
        ], maxEdge: 2000)
        #expect(head == [ImageTiling.Seam(rect: CGRect(x: 219, y: 1779, width: 2000, height: 93), vertical: true, cut: 1952...2000)])
    }

    @Test func cutsAreSharedByEveryTilePairAlongThem() {
        // A 3840 x 2600 image: two rows of two tiles. The cut column has clipped lines in both rows.
        let top = CGRect(x: 0, y: 0, width: 2000, height: 2000), bottom = CGRect(x: 0, y: 1952, width: 2000, height: 648)
        let parts: [(CGRect, RawRecognition)] = [
            (top, lines(("Job TF-", CGRect(x: 1907, y: 1811, width: 90, height: 26)))),
            (top.offsetBy(dx: 1952, dy: 0), lines(("TF-4050 completed", CGRect(x: 0, y: 1811, width: 235, height: 29)))),
            (bottom, lines(("Job", CGRect(x: 1907, y: 548, width: 91, height: 26)))),
            (bottom.offsetBy(dx: 1952, dy: 0), lines(("TF-4056 completed", CGRect(x: 0, y: 548, width: 236, height: 28)))),
        ]
        #expect(ImageTiling.seams(parts, maxEdge: 2000) == [
            ImageTiling.Seam(rect: CGRect(x: 1875, y: 1779, width: 345, height: 781), vertical: true, cut: 1952...2000),
        ])
        // Text set top to bottom is cut by the lower horizontal cut in the same way.
        let column: [(CGRect, RawRecognition)] = [
            (top, lines(("第一季度营收", CGRect(x: 100, y: 1500, width: 30, height: 500)))),
            (top.offsetBy(dx: 1952, dy: 0), RawRecognition(observations: [])),
            (bottom, lines(("增长两成", CGRect(x: 100, y: 0, width: 30, height: 100)))),
            (bottom.offsetBy(dx: 1952, dy: 0), RawRecognition(observations: [])),
        ]
        #expect(ImageTiling.seams(column, maxEdge: 2000) == [
            ImageTiling.Seam(rect: CGRect(x: 68, y: 1468, width: 94, height: 616), vertical: false, cut: 1952...2000),
        ])
    }

    @Test func stripLinesReplaceBothHalvesOfACutLine() {
        let fixture = cutLine
        let strip = lines(
            ("任务 TF-3000已完成，等待复核后归档到季度报表", CGRect(x: 32, y: 36, width: 569, height: 34)),
            // Read the same as the left tile: already present.
            ("Job TF-3002 completed", CGRect(x: 55, y: 79, width: 279, height: 29)),
            // Cut by the strip's own top edge: left to the tiles.
            ("季", CGRect(x: 32, y: 0, width: 50, height: 9)),
        )
        let merged = ImageTiling.merge(fixture.tiles, strips: [(fixture.seam, strip)])
        #expect(merged.observations.map(\.text) == ["任务 TF-3000已完成，等待复核后归档到季度报表", "Job TF-3002 completed"])
        #expect(box(merged.observations[0]) == CGRect(x: 1497, y: 70, width: 569, height: 34))
        #expect(box(merged.observations[1]) == CGRect(x: 1520, y: 113, width: 279, height: 29))
        // Without the strip the clipped line and its detached end both stay.
        #expect(ImageTiling.merge(fixture.tiles).observations.map(\.text) == [
            "任务 TF-3000已完成，等待复核后归档到季", "Job TF-3002 completed", "小季度报表",
        ])
    }

    @Test func twoHalvesTheTilesKeptBecomeOneLine() {
        let tiles: [(CGRect, RawRecognition)] = [
            (left, lines(("Job TF-", CGRect(x: 1907, y: 1811, width: 90, height: 26)))),
            (right, lines(("TF-4050 completed", CGRect(x: 0, y: 1811, width: 235, height: 29)))),
        ]
        #expect(ImageTiling.merge(tiles).observations.map(\.text) == ["Job TF-", "TF-4050 completed"])
        let seam = ImageTiling.seams(tiles, maxEdge: 2000)[0]
        let strip = lines(("Job TF-4050 completed", CGRect(x: 32, y: 32, width: 283, height: 29)))
        let merged = ImageTiling.merge(tiles, strips: [(seam, strip)])
        #expect(merged.observations.map(\.text) == ["Job TF-4050 completed"])
        #expect(box(merged.observations[0]) == CGRect(x: 1907, y: 1811, width: 283, height: 29))
    }

    @Test func neighboringColumnsDoNotHideATextLineCrossingTheCut() throws {
        let tiles = [
            (left, lines(
                ("Job TF-4040 completed", CGRect(x: 1537, y: 1807, width: 280, height: 26)),
                ("Job TF-", CGRect(x: 1907, y: 1811, width: 90, height: 26)))),
            (right, lines(
                ("TF-4050 completed", CGRect(x: 0, y: 1811, width: 235, height: 29)),
                ("Job TF-4060 completed", CGRect(x: 325, y: 1815, width: 280, height: 29)))),
        ]
        let seam = try #require(ImageTiling.seams(tiles, maxEdge: 2000).first)
        #expect(seam.rect == CGRect(x: 1875, y: 1779, width: 344, height: 93))
        let strip = lines(("Job TF-4050 completed", CGRect(x: 32, y: 32, width: 283, height: 29)))
        let merged = ImageTiling.merge(tiles, strips: [(seam, strip)])
        #expect(Set(merged.observations.map(\.text)) == ["Job TF-4040 completed", "Job TF-4050 completed", "Job TF-4060 completed"])
    }

    @Test func aStripThatSharesATileRectKeepsBothReadings() {
        let tiles = [(left, lines(("First reading", CGRect(x: 400, y: 90, width: 115, height: 20)))), (right, lines())]
        let seam = ImageTiling.Seam(rect: left, vertical: true, cut: 1952...2000)
        let strip = lines(("Recovered text", CGRect(x: 1800, y: 140, width: 140, height: 20)))
        let merged = ImageTiling.merge(tiles, strips: [(seam, strip)])
        #expect(merged.observations.map(\.text) == ["First reading", "Recovered text"])
    }

    @Test func aReadingTheTileGotWholeIsKeptOverTheStrip() {
        let variant = lines(("Job TF-3002 completec", CGRect(x: 55, y: 79, width: 279, height: 29)))
        let kept = ImageTiling.merge(cutLine.tiles, strips: [(cutLine.seam, variant)])
        #expect(kept.observations.map(\.text) == ["任务 TF-3000已完成，等待复核后归档到季", "Job TF-3002 completed", "小季度报表"])
    }

    @Test func aStripLineThatHoldsLessThanTheTileLeavesTheTilesReading() {
        // The strip split the line where the left tile's fragment ends, and read less of the end than the right tile did.
        let end = lines(("度报表", CGRect(x: 532, y: 36, width: 69, height: 34)))
        let merged = ImageTiling.merge(cutLine.tiles, strips: [(cutLine.seam, end)])
        #expect(merged.observations.map(\.text) == ["任务 TF-3000已完成，等待复核后归档到季", "Job TF-3002 completed", "小季度报表"])
    }

    @Test func aLineOnlyTheStripSawIsAdded() {
        // At y 2044 the right tile read a line whose beginning the left tile did not report.
        let nothing = RawRecognition(observations: [])
        let tiles: [(CGRect, RawRecognition)] = [
            (left, lines(("Job TF-", CGRect(x: 1907, y: 1811, width: 90, height: 26)))),
            (right, lines(
                ("TF-4050 completed", CGRect(x: 0, y: 1811, width: 235, height: 29)),
                ("TF-4056 completed", CGRect(x: 0, y: 2044, width: 235, height: 26)),
            )),
            (left.offsetBy(dx: 0, dy: 1952), nothing), (right.offsetBy(dx: 0, dy: 1952), nothing),
        ]
        #expect(ImageTiling.merge(tiles).observations.map(\.text) == ["Job TF-", "TF-4050 completed", "TF-4056 completed"])
        let seam = ImageTiling.seams(tiles, maxEdge: 2000)[0]
        // Nothing pairs the second line, so the strip takes the engine's whole budget to the left of it.
        #expect(seam.rect == CGRect(x: 219, y: 1779, width: 2000, height: 323))
        let strip = lines(
            ("Job TF-4050 completed", CGRect(x: 1688, y: 32, width: 283, height: 29)),
            ("Job TF-4056 completed", CGRect(x: 1688, y: 265, width: 283, height: 26)),
            ("任务 TF-4055已完成", CGRect(x: 1688, y: 225, width: 244, height: 32)))
        let merged = ImageTiling.merge(tiles, strips: [(seam, strip)])
        #expect(merged.observations.map(\.text) == ["Job TF-4050 completed", "Job TF-4056 completed", "任务 TF-4055已完成"])
        #expect(box(merged.observations[1]) == CGRect(x: 1907, y: 2044, width: 283, height: 26))
        #expect(box(merged.observations[2]) == CGRect(x: 1907, y: 2004, width: 244, height: 32))
    }

    @Test func emptiedBlocksGoAndStripBlocksTakeTheirPlace() {
        var strip = lines(
            ("任务 TF-3000已完成，等待复核后归档到季度报表", CGRect(x: 32, y: 36, width: 569, height: 34)),
            ("季", CGRect(x: 0, y: 0, width: 50, height: 9)))
        strip.blocks = [
            RawBlock(kind: .paragraph, box: frame(CGRect(x: 32, y: 36, width: 569, height: 34))),
            RawBlock(kind: .figure, box: frame(CGRect(x: 0, y: 0, width: 50, height: 9))),
        ]
        strip.observations = zip(strip.observations, [0, 1]).map { observation, index in
            var observation = observation
            observation.blockIndex = index
            return observation
        }
        let parts: [(CGRect, RawRecognition)] = [
            (left, paragraph(lines(
                ("任务 TF-3000已完成，等待复核后归档到季", CGRect(x: 1497, y: 70, width: 500, height: 32)),
                ("Job TF-3002 completed", CGRect(x: 1520, y: 113, width: 279, height: 29))), box: CGRect(x: 1497, y: 70, width: 500, height: 72))),
            (right, paragraph(lines(("小季度报表", CGRect(x: 0, y: 66, width: 114, height: 34))), box: CGRect(x: 0, y: 66, width: 114, height: 34))),
        ]
        let merged = ImageTiling.merge(parts, strips: [(cutLine.seam, strip)])
        // The right tile's paragraph lost its only line and the strip's figure lost its clipped line.
        #expect(merged.blocks == [
            RawBlock(kind: .paragraph, box: frame(CGRect(x: 1497, y: 70, width: 500, height: 72))),
            RawBlock(kind: .paragraph, box: frame(CGRect(x: 1497, y: 70, width: 569, height: 34))),
        ])
        #expect(merged.observations.map(\.text) == ["任务 TF-3000已完成，等待复核后归档到季度报表", "Job TF-3002 completed"])
        #expect(merged.observations.map(\.blockIndex) == [1, 0])
    }

    @Test func aParagraphThatLosesItsOnlyLineToAStripGoes() {
        let parts: [(CGRect, RawRecognition)] = [
            (left, paragraph(lines(("任务 TF-3000已完成，等待复核后归档到季", CGRect(x: 1497, y: 70, width: 500, height: 32))),
                             box: CGRect(x: 1497, y: 70, width: 500, height: 32))),
            (right, paragraph(lines(("小季度报表", CGRect(x: 0, y: 66, width: 114, height: 34))), box: CGRect(x: 0, y: 66, width: 114, height: 34))),
        ]
        let strip = paragraph(
            lines(("任务 TF-3000已完成，等待复核后归档到季度报表", CGRect(x: 32, y: 36, width: 569, height: 34))),
            box: CGRect(x: 32, y: 36, width: 569, height: 34))
        let merged = ImageTiling.merge(parts, strips: [(cutLine.seam, strip)])
        #expect(merged.blocks == [RawBlock(kind: .paragraph, box: frame(CGRect(x: 1497, y: 70, width: 569, height: 34)))])
        #expect(merged.observations.map(\.blockIndex) == [0])
    }

    @Test func recognizeReadsEveryTileThenTheStripAndMerges() async throws {
        let fixture = cutLine
        let responses = [
            fixture.tiles[0].1, fixture.tiles[1].1, RawRecognition(observations: []), RawRecognition(observations: []),
            lines(("任务 TF-3000已完成，等待复核后归档到季度报表", CGRect(x: 32, y: 36, width: 569, height: 34))),
        ]
        let calls = Locked(0)
        let engine = FakeRecognitionEngine(.paddleCloud, locality: .cloud, maxImageEdge: 2000) { _ in
            let index = calls.mutate { $0 += 1; return $0 }
            return responses[index - 1]
        }
        let merged = try await RecognitionService.run(engine, image: TestImages.solid(width: 3840, height: 2160, scale: 2), hints: [], detail: .lines)
        #expect(engine.calls.calls.map(\.image.pixelSize) == [
            PixelSize(width: 2000, height: 2000), PixelSize(width: 1888, height: 2000), PixelSize(width: 2000, height: 208),
            PixelSize(width: 1888, height: 208), PixelSize(width: 633, height: 100),
        ])
        #expect(engine.calls.calls.last?.image.scale == 2)
        #expect(merged.observations.map(\.text) == ["任务 TF-3000已完成，等待复核后归档到季度报表", "Job TF-3002 completed"])
    }

    @Test func aLineLongerThanTheEngineAcceptsIsReadFromAShrunkStrip() async throws {
        let tail = lines(("Job TF-3015 comp", CGRect(x: 100, y: 113, width: 1898, height: 29)))
        let head = lines(("leted", CGRect(x: 0, y: 113, width: 348, height: 29)))
        let calls = Locked(0)
        let engine = FakeRecognitionEngine(.paddleCloud, locality: .cloud, maxImageEdge: 2000) { call in
            let index = calls.mutate { $0 += 1; return $0 }
            guard index == 5 else { return index == 1 ? tail : index == 2 ? head : RawRecognition(observations: []) }
            // The strip is x 68..2332 and y 81..174. Its width shrinks to 2000 px while its height stays at 93 px.
            let zoom = ImageTiling.Zoom(x: CGFloat(call.image.cgImage.width) / 2264, y: CGFloat(call.image.cgImage.height) / 93)
            return RawRecognition(observations: [RawObservation(
                text: "Job TF-3015 completed",
                box: FrameRect(x: 32 * Double(zoom.x), y: 32 * Double(zoom.y), width: 2200 * Double(zoom.x), height: 29 * Double(zoom.y)),
                style: SegmentStyleHint(fontSize: 29 * 0.82 * Double(zoom.y)))])
        }
        let merged = try await RecognitionService.run(engine, image: TestImages.solid(width: 3840, height: 2160), hints: [], detail: .lines)
        #expect(engine.calls.calls.last?.image.pixelSize == PixelSize(width: 2000, height: 93))
        #expect(merged.observations.map(\.text) == ["Job TF-3015 completed"])
        let line = merged.observations[0]
        #expect(abs(box(line).minX - 100) < 0.01 && abs(box(line).minY - 113) < 0.01)
        #expect(abs(box(line).width - 2200) < 0.01 && abs(box(line).height - 29) < 0.01)
        #expect(abs((line.style?.fontSize ?? 0) - 29 * 0.82) < 0.01)
    }

    @Test func anImageTheEngineTakesWholeIsSentOnce() async throws {
        let engine = FakeRecognitionEngine(.paddleCloud, locality: .cloud, maxImageEdge: 2000) { _ in
            RawRecognition(observations: [RawObservation(text: "Hello", box: FrameRect(x: 4, y: 4, width: 50, height: 12))])
        }
        let image = TestImages.solid(width: 1500, height: 900)
        let merged = try await RecognitionService.run(engine, image: image, hints: [], detail: .lines)
        #expect(engine.calls.count == 1 && engine.calls.calls[0].image.cgImage === image.cgImage)
        #expect(merged.observations.map(\.text) == ["Hello"])
    }
}
