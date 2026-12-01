import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Testing
import TFDomain
import TFDomainTestSupport
import TFPipelines
import TFRecognitionInfra

/// Opt-in accuracy report for tiled recognition (OCR-10).
/// TF_TILE_ACCURACY=<folder> renders 4K fixtures whose text crosses tile edges and runs the production path,
/// `ImageTiling.recognize`, with the real Vision engine behind a recorder. What every part looked like to the
/// engine, and what one request for the whole untiled image returns (the app's Vision path), go to
/// `<fixture>.requests.json`. TF_TILE_REPLAY=<folder> answers the saved requests again and merges them, so the
/// merge rules are compared on identical input. Both write `<fixture>.report.json`, pictures and `summary.json`.
/// TF_TILE_LANGUAGE=<BCP-47> sets the hint every request gets; the default is language auto-detection.
@Suite(
    "Tiled recognition accuracy",
    .enabled(if: ProcessInfo.processInfo.environment["TF_TILE_ACCURACY"] != nil || ProcessInfo.processInfo.environment["TF_TILE_REPLAY"] != nil)
)
struct TiledRecognitionAccuracyTests {
    private struct Text {
        let value: String
        let x: CGFloat
        /// Distance from the top of the image to the baseline.
        let baseline: CGFloat
    }

    private struct Fixture {
        let name: String
        let size: CGFloat
        let dark: Bool
        let texts: [Text]
    }

    private struct Line {
        let text: String
        let frame: CGRect
    }

    private struct Recognized: Codable {
        let text: String
        let box: [Double]
        let confidence: Double?
        var rect: CGRect { CGRect(x: box[0], y: box[1], width: box[2], height: box[3]) }
    }

    /// What one request sent and got back, in the coordinates of the part it sent.
    private struct Answer: Codable {
        let width: Int
        let height: Int
        let milliseconds: Double
        let lines: [Recognized]
    }

    private struct Recording: Codable {
        /// Tiles in `ImageTiling.tiles` order, then the strips.
        var requests: [Answer]
        var whole: [Recognized]
        var wholeMilliseconds: Double
    }

    private struct Metrics: Codable {
        let returned: Int
        /// Reference lines returned as a single observation with matching text.
        let correct: Int
        /// Reference lines that came back as more than one piece.
        let cut: Int
        /// Everything that is not the correct reading of a reference line: pieces of cut lines and misreadings.
        let extra: [Recognized]
        let missing: [String]

        var counts: [Int] { [returned, correct, cut, extra.count, missing.count] }
    }

    private struct Report: Codable {
        let fixture: String
        let reference: Int
        let truth: [Recognized]
        let tiles: [[Double]]
        let raw: [[Recognized]]
        let seams: [[Double]]
        let requests: Int
        let strips: Int
        let legacy: Metrics
        let current: Metrics
        let production: Metrics
        let productionLines: [Recognized]
        let whole: Metrics
        let tileMilliseconds: Double
        let stripMilliseconds: Double
        let wholeMilliseconds: Double
    }

    private struct Tally: Codable {
        let reference: Int
        let requests: Int
        let strips: Int
        let tileMilliseconds: Double
        let stripMilliseconds: Double
        let wholeMilliseconds: Double
        /// Returned, correct, cut, extra, missing.
        let legacy: [Int]
        let current: [Int]
        let production: [Int]
        let whole: [Int]
    }

    /// How a reference line came back: read whole and right, in more than one piece, or wrong.
    private enum Status: Equatable { case whole, cut, wrong }

    private static let width = 3840
    private static let height = 2160

    /// The real engine behind a tape: every part as it was sent, and what came back.
    private final class Recorder: RecognitionEngine, Sendable {
        let engine: any RecognitionEngine
        private let tape = Locked<[Answer]>([])

        init(engine: any RecognitionEngine) { self.engine = engine }

        var descriptor: EngineDescriptor { engine.descriptor }
        var answers: [Answer] { tape.current }

        func recognize(_ image: PixelImage, hints: [LanguageCode], detail: AnalysisDetail) async throws(AppError) -> RawRecognition {
            let start = ContinuousClock.now
            let raw = try await engine.recognize(image, hints: hints, detail: detail)
            let milliseconds = TiledRecognitionAccuracyTests.elapsed(since: start)
            let lines = TiledRecognitionAccuracyTests.taped(raw)
            let answer = Answer(width: image.cgImage.width, height: image.cgImage.height, milliseconds: milliseconds, lines: lines)
            tape.mutate { $0.append(answer) }
            return raw
        }
    }

    /// Answers the saved parts again, in order, and checks that each is asked for at the size it was saved at.
    private final class Replayer: RecognitionEngine, Sendable {
        let descriptor: EngineDescriptor
        private let tape: Locked<[Answer]>

        init(descriptor: EngineDescriptor, answers: [Answer]) {
            self.descriptor = descriptor
            tape = Locked(answers)
        }

        func recognize(_ image: PixelImage, hints: [LanguageCode], detail: AnalysisDetail) async throws(AppError) -> RawRecognition {
            var answer: Answer?
            tape.mutate { tape in
                if !tape.isEmpty { answer = tape.removeFirst() }
            }
            guard let answer else {
                Issue.record("a \(image.pixelSize) part was asked for after the saved ones ran out")
                throw AppError.recognition(.imageUnreadable)
            }
            #expect(image.pixelSize == PixelSize(width: answer.width, height: answer.height))
            return TiledRecognitionAccuracyTests.raw(answer.lines)
        }
    }

    @Test func linesCutByATileEdgeComeBackWhole() async throws {
        let env = ProcessInfo.processInfo.environment
        let folder = URL(fileURLWithPath: try #require(env["TF_TILE_ACCURACY"] ?? env["TF_TILE_REPLAY"]))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let hints = env["TF_TILE_LANGUAGE"].map { [LanguageCode($0)] } ?? []
        let preparation = VisionTextPreparation()
        let factory = RecognitionEngineFactory(transport: NoTransport(), secrets: { _ throws(AppError) in nil }, preparation: preparation)
        let vision = try #require(factory.engine(.visionText, settings: SettingsSnapshot()))
        try await preparation.prepare(hints: hints)
        var summary: [String: Tally] = [:]
        for fixture in Self.fixtures() {
            let rendered = Self.render(fixture)
            let image = PixelImage(cgImage: rendered.image, scale: 2)
            let file = folder.appending(path: "\(fixture.name).requests.json")
            var saved: Recording?
            if env["TF_TILE_REPLAY"] != nil { saved = try JSONDecoder().decode(Recording.self, from: Data(contentsOf: file)) }
            let recorder: Recorder? = saved == nil ? Recorder(engine: vision) : nil
            let engine: any RecognitionEngine
            if let recorder {
                engine = recorder
            } else {
                engine = Replayer(descriptor: vision.descriptor, answers: saved?.requests ?? [])
            }

            let start = ContinuousClock.now
            let production = try await ImageTiling.recognize(image, maxEdge: ImageTiling.maxEdge, hints: hints, detail: .lines, engine: engine)
            let recogniseMS = Self.elapsed(since: start)
            let tiles = ImageTiling.tiles(width: rendered.image.width, height: rendered.image.height)
            let requests = recorder?.answers ?? saved?.requests ?? []
            let parts = Self.parts(tiles, requests)
            let seams = ImageTiling.seams(parts, maxEdge: ImageTiling.maxEdge)
            #expect(requests.count == tiles.count + seams.count)
            #expect(production.observations.allSatisfy { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })

            var recording = Recording(requests: requests, whole: saved?.whole ?? [], wholeMilliseconds: saved?.wholeMilliseconds ?? 0)
            if saved == nil {
                let start = ContinuousClock.now
                recording.whole = Self.taped(try await vision.recognize(image, hints: hints, detail: .lines))
                recording.wholeMilliseconds = Self.elapsed(since: start)
                try Self.encode(recording, to: file)
                try Self.write(rendered.image, to: folder.appending(path: "\(fixture.name).png"))
            }
            let report = Self.report(fixture, truth: rendered.lines, tiles: tiles, parts: parts, seams: seams, production: production, recording: recording)
            try Self.encode(report, to: folder.appending(path: "\(fixture.name).report.json"))
            try Self.pictures(rendered.image, report: report, in: folder)
            summary[fixture.name] = Tally(
                reference: report.reference, requests: report.requests, strips: report.strips, tileMilliseconds: report.tileMilliseconds,
                stripMilliseconds: report.stripMilliseconds, wholeMilliseconds: report.wholeMilliseconds, legacy: report.legacy.counts,
                current: report.current.counts, production: report.production.counts, whole: report.whole.counts
            )
            // Returned, correct, cut, extra, missing: the tile merge alone, then with the strips, then one request for everything.
            print("TILE \(fixture.name) tiles-only=\(report.current.counts) production=\(report.production.counts) whole=\(report.whole.counts) "
                + "requests=\(report.requests) strips=\(report.strips) ms=\(Int(report.tileMilliseconds))/\(Int(report.stripMilliseconds))/"
                + "\(Int(recogniseMS))/\(Int(report.wholeMilliseconds))")
        }
        try Self.encode(summary, to: folder.appending(path: "summary.json"))
    }

    // MARK: - Fixtures

    private static func fixtures() -> [Fixture] {
        func dense(_ size: CGFloat, named name: String) -> Fixture {
            var texts: [Text] = []
            for column in 0..<2 {
                for row in 0..<18 {
                    let id = 1870 + 18 * column + row
                    let value = (row + column).isMultiple(of: 2) ? "Job TF-\(id) completed" : "任务 TF-\(id) 已完成"
                    texts.append(Text(value: value, x: 80 + 1900 * CGFloat(column), baseline: 90 + 105 * CGFloat(row)))
                }
            }
            return Fixture(name: name, size: size, dark: true, texts: texts)
        }
        // Every 25 px the cut falls somewhere else inside the line: at its start, past a few letters, near its end.
        let edge = (0..<41).map { index in
            let value = index.isMultiple(of: 2) ? "任务 TF-\(3000 + index) 已完成，等待复核后归档到季度报表" : "Job TF-\(3000 + index) completed"
            return Text(value: value, x: CGFloat(1500 + 25 * index), baseline: CGFloat(90 + 44 * index))
        }
        // Ten columns of short lines; the sixth crosses the vertical cut and the last rows the horizontal one.
        var crossed: [Text] = []
        for column in 0..<10 {
            for row in 0..<7 {
                let id = 4000 + column * 10 + row
                let value = row.isMultiple(of: 2) ? "Job TF-\(id) completed" : "任务 TF-\(id) 已完成"
                crossed.append(Text(value: value, x: 60 + 370 * CGFloat(column), baseline: CGFloat(1810 + 4 * column + 40 * row)))
            }
        }
        // Lines 2500 to 3400 px wide: a strip around the cut has to be shrunk to the engine's limit.
        let long = (0..<14).map { row in
            let value = row.isMultiple(of: 2)
                ? Array(repeating: "任务 TF-\(5000 + row) 已完成，等待复核后归档到季度报表", count: 4).joined(separator: "，")
                : Array(repeating: "Job TF-\(5000 + row) completed, waiting for review before archiving", count: 4).joined(separator: ", ")
            return Text(value: value, x: 120, baseline: CGFloat(120 + 110 * row))
        }
        return [
            dense(16, named: "dense16"), dense(26, named: "dense26"), Fixture(name: "edge26", size: 26, dark: false, texts: edge),
            Fixture(name: "cross26", size: 26, dark: false, texts: crossed), Fixture(name: "long26", size: 26, dark: true, texts: long),
        ]
    }

    private static func render(_ fixture: Fixture) -> (image: CGImage, lines: [Line]) {
        let context = bitmap(width: width, height: height)
        context.setFillColor(CGColor(gray: fixture.dark ? 0.11 : 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let color = NSColor(white: fixture.dark ? 0.94 : 0, alpha: 1)
        var lines: [Line] = []
        for text in fixture.texts {
            let attributed = NSAttributedString(string: text.value, attributes: [.font: NSFont.systemFont(ofSize: fixture.size), .foregroundColor: color])
            let line = CTLineCreateWithAttributedString(attributed)
            context.textPosition = CGPoint(x: text.x, y: CGFloat(height) - text.baseline)
            CTLineDraw(line, context)
            let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
            let frame = CGRect(x: text.x + bounds.minX, y: text.baseline - bounds.maxY, width: bounds.width, height: bounds.height)
            lines.append(Line(text: text.value, frame: frame))
        }
        return (context.makeImage()!, lines)
    }

    private static func bitmap(width: Int, height: Int) -> CGContext {
        CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
    }

    // MARK: - Report

    /// Tiles first, each with what the engine answered for it; then one entry per strip.
    private static func parts(_ tiles: [CGRect], _ requests: [Answer]) -> [(CGRect, RawRecognition)] {
        zip(tiles, requests).map { ($0, raw($1.lines)) }
    }

    private static func report(
        _ fixture: Fixture, truth: [Line], tiles: [CGRect], parts: [(CGRect, RawRecognition)], seams: [ImageTiling.Seam],
        production: RawRecognition, recording: Recording
    ) -> Report {
        // What the tiles saw, moved into the image, and the two ways of joining it.
        let seen = parts.map { ($0.0, taped($0.1)) }
        let moved = seen.flatMap { tile, lines in
            lines.map { Recognized(text: $0.text, box: [$0.box[0] + tile.minX, $0.box[1] + tile.minY, $0.box[2], $0.box[3]], confidence: $0.confidence) }
        }
        let joined = taped(RawRecognition(observations: ImageTiling.merge(parts).observations))
        let produced = taped(production)
        let milliseconds = recording.requests.map(\.milliseconds)
        return Report(
            fixture: fixture.name, reference: truth.count, truth: truth.map { Recognized(text: $0.text, box: box($0.frame), confidence: nil) },
            tiles: tiles.map(box), raw: seen.map(\.1), seams: seams.map { box($0.rect) }, requests: recording.requests.count,
            strips: recording.requests.count - tiles.count, legacy: metrics(Self.legacy(moved), truth), current: metrics(joined, truth),
            production: metrics(produced, truth), productionLines: produced, whole: metrics(recording.whole, truth),
            tileMilliseconds: milliseconds.prefix(tiles.count).reduce(0, +),
            stripMilliseconds: milliseconds.dropFirst(tiles.count).reduce(0, +), wholeMilliseconds: recording.wholeMilliseconds
        )
    }

    private static func taped(_ raw: RawRecognition) -> [Recognized] {
        raw.observations.map { Recognized(text: $0.text, box: box($0.box.raw), confidence: $0.confidence) }
    }

    private static func raw(_ lines: [Recognized]) -> RawRecognition {
        RawRecognition(observations: lines.map { line in
            RawObservation(
                text: line.text,
                box: FrameRect(x: Double(line.rect.minX), y: Double(line.rect.minY), width: Double(line.rect.width), height: Double(line.rect.height)),
                confidence: line.confidence
            )
        })
    }

    private static func box(_ rect: CGRect) -> [Double] { [rect.minX, rect.minY, rect.width, rect.height] }

    /// The first merge rule: lines with the same text on overlapping boxes are one.
    private static func legacy(_ lines: [Recognized]) -> [Recognized] {
        var kept: [Recognized] = []
        for line in lines {
            let duplicate = kept.contains { candidate in
                candidate.text == line.text && overlap(candidate.rect, line.rect, horizontal: false) > 0
                    && overlap(candidate.rect, line.rect, horizontal: true) > 0
            }
            if !duplicate { kept.append(line) }
        }
        return kept
    }

    private static func metrics(_ lines: [Recognized], _ truth: [Line]) -> Metrics {
        let statuses = truth.map { status($0, lines) }
        let right = lines.indices.filter { index in
            truth.contains { reads($0, lines[index]) && normalised(lines[index].text) == normalised($0.text) }
        }
        return Metrics(
            returned: lines.count, correct: statuses.filter { $0 == .whole }.count, cut: statuses.filter { $0 == .cut }.count,
            extra: lines.indices.filter { !right.contains($0) }.map { lines[$0] }, missing: zip(truth, statuses).filter { $0.1 == .wrong }.map { $0.0.text }
        )
    }

    private static func status(_ line: Line, _ lines: [Recognized]) -> Status {
        let pieces = lines.filter { reads(line, $0) }
        if pieces.count > 1 { return .cut }
        return pieces.contains { normalised($0.text) == normalised(line.text) } ? .whole : .wrong
    }

    private static func normalised(_ text: String) -> String {
        String(text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) })
    }

    /// Whether an observation lies on a reference line and covers more than half of the shorter of the two spans.
    private static func reads(_ line: Line, _ observation: Recognized) -> Bool {
        overlap(line.frame, observation.rect, horizontal: false) > 0.5 * min(line.frame.height, observation.rect.height)
            && overlap(line.frame, observation.rect, horizontal: true) > 0.5 * min(line.frame.width, observation.rect.width)
    }

    /// The length by which the two boxes overlap along one axis; negative when they are apart.
    private static func overlap(_ a: CGRect, _ b: CGRect, horizontal: Bool) -> CGFloat {
        horizontal ? min(a.maxX, b.maxX) - max(a.minX, b.minX) : min(a.maxY, b.maxY) - max(a.minY, b.minY)
    }

    // MARK: - Pictures

    /// The fixture with every reference line outlined by how the production path read it: green whole, red in pieces,
    /// orange otherwise wrong. Tile edges are grey and strips green. One picture of everything at half size, and the
    /// strips at full size.
    private static func pictures(_ image: CGImage, report: Report, in folder: URL) throws {
        let context = bitmap(width: image.width, height: image.height)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let production = report.productionLines
        func draw(_ box: [Double], _ color: CGColor, _ inset: CGFloat, _ weight: CGFloat) {
            let rect = CGRect(x: box[0] - inset, y: box[1] - inset, width: box[2] + 2 * inset, height: box[3] + 2 * inset)
            context.setStrokeColor(color)
            context.setLineWidth(weight)
            context.stroke(CGRect(x: rect.minX, y: CGFloat(height) - rect.maxY, width: rect.width, height: rect.height))
        }
        for tile in report.tiles { draw(tile, CGColor(gray: 0.5, alpha: 0.6), 0, 2) }
        for seam in report.seams { draw(seam, CGColor(red: 0, green: 0.8, blue: 0.3, alpha: 1), 0, 6) }
        for line in report.truth {
            let reference = Line(text: line.text, frame: line.rect)
            let color: CGColor = switch status(reference, production) {
            case .whole: CGColor(red: 0.05, green: 0.65, blue: 0.2, alpha: 1)
            case .cut: CGColor(red: 0.95, green: 0.1, blue: 0.1, alpha: 1)
            case .wrong: CGColor(red: 1, green: 0.6, blue: 0, alpha: 1)
            }
            draw(line.box, color, 3, 3)
        }
        let annotated = context.makeImage()!
        try Self.write(shrunk(annotated, 0.5), to: folder.appending(path: "\(report.fixture).annotated.png"))
        let strips = report.seams.map { CGRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) }.reduce(CGRect.null) { $0.union($1) }
        let area = strips.insetBy(dx: -80, dy: -40).intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        if !strips.isNull, let crop = annotated.cropping(to: area) {
            let scale = min(1, 1400 / CGFloat(max(crop.width, crop.height)))
            try Self.write(shrunk(crop, scale), to: folder.appending(path: "\(report.fixture).strips.png"))
        }
    }

    private static func shrunk(_ image: CGImage, _ scale: CGFloat) -> CGImage {
        let width = max(Int(CGFloat(image.width) * scale), 1), height = max(Int(CGFloat(image.height) * scale), 1)
        let context = bitmap(width: width, height: height)
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()!
    }

    // MARK: - Files

    private static func elapsed(since start: ContinuousClock.Instant) -> Double {
        PerformanceSample(budget: "", duration: .now - start).milliseconds
    }

    private static func encode(_ value: some Encodable, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(value).write(to: url, options: .atomic)
    }

    private static func write(_ image: CGImage, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }
}
