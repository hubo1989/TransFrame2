import CoreGraphics
import Testing
import TFDomain
import TFDomainTestSupport
@testable import TFPipelines

private struct ScriptedStrips: ScrollCapturing {
    let requests = CallLog<(QuartzRect, Set<WindowID>)>()
    let sequence: Locked<[Result<PixelImage, AppError>]>

    init(_ sequence: [Result<PixelImage, AppError>]) { self.sequence = Locked(sequence) }

    func captureStrip(_ rect: QuartzRect, excluding: Set<WindowID>) async throws(AppError) -> PixelImage {
        requests.append((rect, excluding))
        let next = sequence.mutate { $0.isEmpty ? .failure(.capture(.timedOut)) : $0.removeFirst() }
        return try next.get()
    }
}

@Suite("Scrolling capture")
struct ScrollCaptureWorkflowTests {
    private let rect = QuartzRect(x: -10, y: 20, width: 4, height: 12)
    private let sessions = DocumentSessionStore(composer: FakeFrameComposer())

    private func strip(_ rows: Range<Int>, width: Int = 8) throws -> PixelImage {
        let context = try #require(TestImages.context(width: width, height: rows.count))
        for (index, row) in rows.enumerated() {
            context.setFillColor(red: Double(row * 8) / 255, green: 0, blue: 0, alpha: 1)
            context.fill(CGRect(x: 0, y: rows.count - 1 - index, width: width, height: 1))
        }
        return PixelImage(cgImage: try #require(context.makeImage()), scale: 2)
    }

    private func nextEvent(
        _ iterator: inout AsyncStream<ScrollCaptureEvent>.AsyncIterator
    ) async -> ScrollCaptureEvent? {
        while let event = await iterator.next() {
            if case .alignment = event { continue }
            return event
        }
        return nil
    }

    @Test(.timeLimit(.minutes(1))) func skipsDuplicatesMismatchesAndFailedSamplesThenStitchesNewRows() async throws {
        let first = try strip(0..<24)
        let second = try strip(6..<30)
        let mismatch = try strip(0..<24, width: 12)
        let unrelated = TestImages.solid(width: 8, height: 24, color: .white, scale: 2)
        let strips = ScriptedStrips([
            .success(first), .success(first), .success(mismatch), .failure(.capture(.timedOut)), .success(unrelated), .success(second),
        ])
        let service = ScrollCaptureService(capturer: strips, sessions: sessions)
        let stream = try await service.begin(rect, excluding: [WindowID(4)])
        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next() == .progress(height: 24))
        #expect(await iterator.next() == .alignment(.waiting))
        #expect(await iterator.next() == .alignment(.needsAdjustment))
        #expect(await iterator.next() == .alignment(.aligned))
        #expect(await iterator.next() == .progress(height: 30))
        let id = try await service.finish()
        #expect(await iterator.next() == nil)
        let output = try await sessions.snapshot(of: id).baseImage
        #expect(output.pixelSize == PixelSize(width: 8, height: 30) && output.scale == 2)
        #expect(TestImages.bytes(output) == TestImages.bytes(try strip(0..<30)))
        #expect(strips.requests.calls.count == 6)
        #expect(strips.requests.calls.allSatisfy { $0.0 == rect && $0.1 == [WindowID(4)] })
        await #expect(throws: AppError.capture(.timedOut)) { _ = try await service.finish() }
    }

    @Test func oversizedFirstStripIsClippedAndSignalsLimit() async throws {
        let height = ScrollCaptureService.maxHeight
        let strips = ScriptedStrips([.success(TestImages.solid(width: 4, height: height + 11))])
        let service = ScrollCaptureService(capturer: strips, sessions: sessions)
        let stream = try await service.begin(rect, excluding: [])
        var iterator = stream.makeAsyncIterator()
        #expect(await nextEvent(&iterator) == .progress(height: height))
        #expect(await nextEvent(&iterator) == .reachedLimit)
        #expect(await nextEvent(&iterator) == nil)
        let id = try await service.finish()
        #expect(try await sessions.snapshot(of: id).baseImage.pixelSize == PixelSize(width: 4, height: height))
        #expect(strips.requests.count == 1)
    }

    @Test func initialFailureAndExplicitCancellationDoNotCreateSessions() async throws {
        let strips = ScriptedStrips([.failure(.capture(.timedOut)), .success(try strip(0..<24))])
        let service = ScrollCaptureService(capturer: strips, sessions: sessions)
        await #expect(throws: AppError.capture(.timedOut)) { _ = try await service.begin(rect, excluding: []) }
        let stream = try await service.begin(rect, excluding: [])
        var iterator = stream.makeAsyncIterator()
        #expect(await nextEvent(&iterator) == .progress(height: 24))
        await service.cancel()
        #expect(await nextEvent(&iterator) == nil)
        await #expect(throws: AppError.capture(.timedOut)) { _ = try await service.finish() }
        #expect(await sessions.sessionCount == 0)
    }

    // MARK: - Realistic scrolling regression tests (HUBO-63)

    /// Renders a textured multi-line document viewport at `scrollY` with optional scrollbar, subtle antialiasing noise,
    /// and optional sticky top header / fixed bottom footer.
    private func documentViewport(
        width: Int = 240,
        height: Int = 160,
        scrollY: Int,
        scale: Double = 2,
        scrollbarThumbY: Int? = nil,
        lumaJitter: Int = 0,
        headerHeight: Int = 0,
        footerHeight: Int = 0,
        sparseWhitespace: Bool = false
    ) throws -> PixelImage {
        let context = try #require(TestImages.context(width: width, height: height))
        // White page background.
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let dynamicTop = headerHeight
        let dynamicBottom = height - footerHeight
        let linePitch = sparseWhitespace ? 40 : 12

        for screenY in dynamicTop..<dynamicBottom {
            let docY = scrollY + (screenY - dynamicTop)
            let lineIndex = docY / linePitch
            let inLine = docY % linePitch
            let hasContent = inLine >= 2 && inLine < (sparseWhitespace ? 5 : 7)
            if hasContent {
                // Distinct deterministic horizontal bar pattern per document line.
                let barWidth = 40 + ((lineIndex * 37) % max(width - 90, 20))
                let shade = max(0.0, min(1.0, (Double(20 + (lineIndex * 19) % 120) + Double(lumaJitter)) / 255.0))
                context.setFillColor(red: shade, green: shade, blue: shade, alpha: 1)
                context.fill(CGRect(x: 16, y: height - 1 - screenY, width: barWidth, height: 1))
                // Second accent segment to make each line uniquely identifiable.
                let accentX = 16 + (lineIndex * 29) % max(barWidth - 12, 1)
                context.setFillColor(red: 0.15, green: 0.45, blue: 0.85, alpha: 1)
                context.fill(CGRect(x: accentX, y: height - 1 - screenY, width: 10, height: 1))
            }
        }

        // Optional sticky header (textured dark bar with light badge).
        if headerHeight > 0 {
            context.setFillColor(red: 0.12, green: 0.14, blue: 0.18, alpha: 1)
            context.fill(CGRect(x: 0, y: height - headerHeight, width: width, height: headerHeight))
            context.setFillColor(red: 0.9, green: 0.9, blue: 0.95, alpha: 1)
            context.fill(CGRect(x: 16, y: height - headerHeight / 2 - 2, width: 60, height: 4))
        }

        // Optional fixed footer (textured input bar).
        if footerHeight > 0 {
            context.setFillColor(red: 0.92, green: 0.93, blue: 0.95, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: footerHeight))
            context.setFillColor(red: 0.25, green: 0.28, blue: 0.35, alpha: 1)
            context.fill(CGRect(x: 20, y: footerHeight / 2 - 2, width: width - 60, height: 4))
        }

        // Optional macOS overlay scrollbar on the right ~12pt (24px @2x) edge.
        if let thumbY = scrollbarThumbY {
            context.setFillColor(red: 0.35, green: 0.35, blue: 0.38, alpha: 1)
            context.fill(CGRect(x: width - 16, y: height - thumbY - 40, width: 12, height: 40))
        }

        return PixelImage(cgImage: try #require(context.makeImage()), scale: scale)
    }

    @Test(.timeLimit(.minutes(1))) func stitchesAcrossScrollbarMovementAndSubpixelJitter() async throws {
        let f0 = try documentViewport(scrollY: 0, scrollbarThumbY: nil, lumaJitter: 0)
        let f1 = try documentViewport(scrollY: 50, scrollbarThumbY: 20, lumaJitter: 3)
        let f2 = try documentViewport(scrollY: 110, scrollbarThumbY: 60, lumaJitter: -2)
        let strips = ScriptedStrips([.success(f0), .success(f1), .success(f2)])
        let service = ScrollCaptureService(capturer: strips, sessions: sessions)
        let stream = try await service.begin(rect, excluding: [])
        var iterator = stream.makeAsyncIterator()
        #expect(await nextEvent(&iterator) == .progress(height: 160))
        #expect(await nextEvent(&iterator) == .progress(height: 210))
        #expect(await nextEvent(&iterator) == .progress(height: 270))
        let id = try await service.finish()
        let output = try await sessions.snapshot(of: id).baseImage
        #expect(output.pixelSize == PixelSize(width: 240, height: 270))
    }

    @Test(.timeLimit(.minutes(1))) func stitchesWithFixedHeaderAndFooterWithoutRepeatingFooter() async throws {
        let f0 = try documentViewport(scrollY: 0, headerHeight: 28, footerHeight: 24)
        let f1 = try documentViewport(scrollY: 40, headerHeight: 28, footerHeight: 24)
        let f2 = try documentViewport(scrollY: 85, headerHeight: 28, footerHeight: 24)
        let strips = ScriptedStrips([.success(f0), .success(f1), .success(f2)])
        let service = ScrollCaptureService(capturer: strips, sessions: sessions)
        let stream = try await service.begin(rect, excluding: [])
        var iterator = stream.makeAsyncIterator()
        #expect(await nextEvent(&iterator) == .progress(height: 160))
        #expect(await nextEvent(&iterator) == .progress(height: 200))
        #expect(await nextEvent(&iterator) == .progress(height: 245))
        let id = try await service.finish()
        let output = try await sessions.snapshot(of: id).baseImage
        #expect(output.pixelSize == PixelSize(width: 240, height: 245))
    }

    @Test(.timeLimit(.minutes(1))) func sparseWhitespacePageDoesNotFalseMatchShiftOne() async throws {
        let f0 = try documentViewport(height: 200, scrollY: 0, sparseWhitespace: true)
        let f1 = try documentViewport(height: 200, scrollY: 80, sparseWhitespace: true)
        let strips = ScriptedStrips([.success(f0), .success(f1)])
        let service = ScrollCaptureService(capturer: strips, sessions: sessions)
        let stream = try await service.begin(rect, excluding: [])
        var iterator = stream.makeAsyncIterator()
        #expect(await nextEvent(&iterator) == .progress(height: 200))
        #expect(await nextEvent(&iterator) == .progress(height: 280))
        let id = try await service.finish()
        #expect(try await sessions.snapshot(of: id).baseImage.pixelSize == PixelSize(width: 240, height: 280))
    }

    @Test(.timeLimit(.minutes(1))) func tracksLargeFastScrollJumpAndIgnoresUpwardRubberBand() async throws {
        let f0 = try documentViewport(height: 200, scrollY: 0)
        let f1 = try documentViewport(height: 200, scrollY: 165) // 82.5% of viewport height in one tick
        let bounceUp = try documentViewport(height: 200, scrollY: 140)
        let f2 = try documentViewport(height: 200, scrollY: 230)
        let strips = ScriptedStrips([.success(f0), .success(f1), .success(bounceUp), .success(f2)])
        let service = ScrollCaptureService(capturer: strips, sessions: sessions)
        let stream = try await service.begin(rect, excluding: [])
        var iterator = stream.makeAsyncIterator()
        #expect(await nextEvent(&iterator) == .progress(height: 200))
        #expect(await nextEvent(&iterator) == .progress(height: 365))
        #expect(await nextEvent(&iterator) == .progress(height: 430))
        let id = try await service.finish()
        #expect(try await sessions.snapshot(of: id).baseImage.pixelSize == PixelSize(width: 240, height: 430))
    }
}
