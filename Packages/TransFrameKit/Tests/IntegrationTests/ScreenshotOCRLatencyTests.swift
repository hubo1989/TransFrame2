import AppKit
import Foundation
import Testing
import TFDomain
import TFDomainTestSupport
import TFPipelines
import TFRecognitionInfra
import TFRenderInfra

/// Release benchmark from a frozen screenshot through the same result event consumed by the drawer.
/// TF_OCR_BENCH selects the JSON output file. Each invocation measures one size in a fresh process.
/// TF_OCR_NEW_CAPTURES=1 makes a new session for every action and changes a few background pixels on every cache miss.
/// TF_OCR_PREPARE=overlap triggers the first action immediately after scheduling launch preparation.
/// TF_OCR_PROFILE=display or p3 exercises monitor colour management on the synthetic image.
@Suite("Screenshot OCR latency")
struct ScreenshotOCRLatencyTests {
    private struct Sample: Codable {
        let mode: String
        let preparationMS: Double?
        let resultMS: Double
        let composeMS: Double
        let engineMS: Double
        let segments: Int
        let fromCache: Bool
        let preRunCompletedBeforeClick: Bool?
        let textDigest: String
    }

    private static func frames(size: String?, marker: Int = 0) -> FrozenFrameSet {
        let (width, height, rows) = switch size {
        case "small": (800, 240, 3)
        case "4k": (3840, 2160, 38)
        case "4k-odd": (3839, 2159, 38)
        default: (1920, 1080, 12)
        }
        let display = TestImages.display(1, x: 0, y: 0, width: Double(width) / 2, height: Double(height) / 2)
        let space = switch ProcessInfo.processInfo.environment["TF_OCR_PROFILE"] {
        case "display": CGDisplayCopyColorSpace(CGMainDisplayID())
        case "p3": CGColorSpace(name: CGColorSpace.displayP3)!
        default: CGColorSpace(name: CGColorSpace.sRGB)!
        }
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if marker > 0 {
            context.setFillColor(CGColor(gray: 0.5, alpha: 1))
            context.fill(CGRect(x: marker % width, y: marker / width, width: 1, height: 1))
        }
        for row in 0..<rows {
            let label = row.isMultiple(of: 2) ? "Build report \(row) ready" : "截图文字识别 \(row)"
            let text = NSAttributedString(string: label, attributes: [.font: NSFont.systemFont(ofSize: 26), .foregroundColor: NSColor.black])
            context.textPosition = CGPoint(x: 28, y: height - 40 - row * 40)
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
        }
        let image = PixelImage(cgImage: context.makeImage()!, scale: 2)
        return FrozenFrameSet(
            request: CaptureRequest(intent: .region, trigger: .programmatic, pointer: QuartzPoint(x: 0, y: 0)),
            topology: DisplayTopology(version: 1, displays: [display], primary: display.id),
            frames: [CapturedFrame(display: display, image: image, requestedAt: .now, completedAt: .now)], windows: []
        )
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["TF_OCR_BENCH"] != nil))
    func frozenSelectionToResult() async throws {
        let env = ProcessInfo.processInfo.environment
        let output = try #require(env["TF_OCR_BENCH"])
        let count = max(Int(env["TF_OCR_ITERATIONS"] ?? "") ?? 50, 0)
        let newCaptures = env["TF_OCR_NEW_CAPTURES"] == "1"
        var frames = Self.frames(size: env["TF_OCR_SIZE"])
        let selection = SelectionGeometry(rect: frames.topology.bounds, source: .freeform, topologyVersion: 1)
        let sessions = DocumentSessionStore(composer: FrameComposer())
        let perf = PerformanceRecorder()
        let renderer = CoreGraphicsRenderer()
        let render = RenderService(sessions: sessions, planner: RenderPlanner(measurer: renderer), executor: renderer, performance: perf)
        let preparation = VisionTextPreparation()
        let factory = RecognitionEngineFactory(transport: NoTransport(), secrets: { _ throws(AppError) in nil }, preparation: preparation)
        let recognition = RecognitionService(sessions: sessions, render: render, engines: factory, guardian: PrivacyGuard(detector: nil), performance: perf)
        let pipeline = DocumentPipelineService(
            sessions: sessions, recognition: recognition, translation: TranslationService(engines: FakeTranslationEngines([]), performance: perf),
            history: FakeHistoryWorkflow(), thumbnails: ImageCodec(), glossary: nil, codes: nil, detector: nil
        )
        let preparationMode = env["TF_OCR_PREPARE"] ?? "1"
        let warmup: Task<Double, any Error>? = preparationMode == "0" ? nil : Task(priority: .utility) {
            let start = ContinuousClock.now
            if preparationMode == "overlap" {
                try await preparation.prepareAtLaunch(hints: [])
            } else {
                try await preparation.prepare(hints: [])
            }
            return PerformanceSample(budget: "", duration: .now - start).milliseconds
        }
        defer { warmup?.cancel() }
        if preparationMode != "overlap" { _ = try await warmup?.value }
        var previousSession: SessionID?
        var samples: [Sample] = []
        var reference: String?
        let preRun = env["TF_OCR_PRERUN"] == "1"
        let preRunWaitMS = Int(env["TF_OCR_PRERUN_WAIT_MS"] ?? "") ?? 300
        for index in 0..<(1 + 2 * count) {
            let miss = index > 0 && index.isMultiple(of: 2)
            let options = DocumentPipelineOptions(settings: SettingsSnapshot(), cache: miss && !newCaptures ? .forceRefresh : .normal)
            if newCaptures, miss { frames = Self.frames(size: env["TF_OCR_SIZE"], marker: index / 2) }
            let composeStart = ContinuousClock.now
            let id: SessionID
            if let previousSession, !newCaptures { id = previousSession } else {
                id = try await sessions.create(from: frames, selection: selection)
                await sessions.retain(id, by: .capture(frames.request.id))
                previousSession = id
            }
            let preRunFinished = Locked(false)
            var preRunTask: Task<Void, Never>?
            var completedBeforeClick: Bool?
            if preRun, miss {
                preRunTask = Task(priority: .userInitiated) {
                    await pipeline.preRunRecognition(id, settings: options.settings)
                    preRunFinished.current = true
                }
                if preRunWaitMS > 0 { try? await Task.sleep(for: .milliseconds(preRunWaitMS)) }
                completedBeforeClick = preRunFinished.current
            }
            let start = ContinuousClock.now
            let composeMS = PerformanceSample(budget: "", duration: start - composeStart).milliseconds
            var received = false
            for try await event in pipeline.recognize(id, options: options) {
                guard case .recognized(let result) = event else { continue }
                let elapsed = ContinuousClock.now - start
                let mode = index == 0 ? "first" : miss ? "fresh" : "cached"
                let engineMS = PerformanceSample(budget: "", duration: result.provenance.duration).milliseconds
                let resultMS = PerformanceSample(budget: "", duration: elapsed).milliseconds
                let preparationMS = index == 0 ? try await warmup?.value : nil
                samples.append(Sample(mode: mode, preparationMS: preparationMS, resultMS: resultMS, composeMS: composeMS, engineMS: engineMS,
                                      segments: result.segments.count, fromCache: result.provenance.fromCache,
                                      preRunCompletedBeforeClick: completedBeforeClick, textDigest: CacheKey.digest([result.plainText])))
                if preRun && mode == "fresh" {
                    #expect(result.provenance.fromCache == (completedBeforeClick == true))
                } else {
                    #expect(result.provenance.fromCache == (mode == "cached"))
                }
                if let reference { #expect(result.plainText == reference) } else {
                    reference = result.plainText
                    #expect(result.plainText.contains("Build report"))
                    #expect(result.plainText.contains("文字"))
                }
                received = true
            }
            await preRunTask?.value
            #expect(received)
            if newCaptures || index == 2 * count { await sessions.release(id, by: .capture(frames.request.id)) }
        }
        try JSONEncoder().encode(samples).write(to: URL(fileURLWithPath: output), options: .atomic)
    }
}
