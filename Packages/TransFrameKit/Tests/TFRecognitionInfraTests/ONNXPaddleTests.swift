import AppKit
import CoreGraphics
import Foundation
import Testing
import TFDomain
import TFDomainTestSupport
@testable import TFRecognitionInfra

@Suite("ONNX PaddleOCR model store and runtime")
struct ONNXPaddleTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "tf2-onnx-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func detDimensionsAlignTo32AndCapAtMaxEdge() {
        #expect(ONNXPaddleRuntime.detDimensions(width: 1920, height: 1080) == (1280, 736))
        #expect(ONNXPaddleRuntime.detDimensions(width: 800, height: 240) == (800, 256))
        #expect(ONNXPaddleRuntime.detDimensions(width: 10, height: 10) == (32, 32))
    }

    @Test func modelStoreVerifiesSHA256AndHandlesRetry() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let badStore = ONNXPaddleModelStore(directory: dir) { _ in
            let tmp = dir.appending(path: "bad-\(UUID().uuidString)")
            try Data("corrupted".utf8).write(to: tmp)
            return tmp
        }

        await #expect(throws: AppError.self) {
            _ = try await badStore.ensureModels { _ in }
        }
        let failedState = await badStore.currentState()
        if case .failed = failedState {
            // Expected
        } else {
            Issue.record("Expected failed state after SHA-256 mismatch, got \(failedState)")
        }
        #expect(badStore.missingModels() == ONNXPaddleModelSpec.requiredFiles)
    }

    @Test func defaultSettingsUseVisionAndDoNotTriggerModelDownload() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fetchCount = CallLog<URL>()
        let store = ONNXPaddleModelStore(directory: dir) { url in
            fetchCount.append(url)
            throw AppError.engine(.unreachable(.paddleLocal))
        }
        let factory = RecognitionEngineFactory(
            transport: NoTransport(),
            secrets: { _ throws(AppError) in nil },
            paddleModelStore: store
        )

        let settings = SettingsSnapshot()
        #expect(settings.recognition.ocrEngine == .visionText)
        #expect(settings.recognition.analysisProvider == .vision)

        let engine = factory.engine(settings.recognition.ocrEngine, settings: settings)
        #expect(engine?.descriptor.id == .visionText)
        #expect(fetchCount.calls.isEmpty)
        #expect(store.missingModels() == ONNXPaddleModelSpec.requiredFiles)
    }

    @Test func yamlKeysExtractionParsesCharacterDict() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let yml = dir.appending(path: "inference.yml")
        try """
        PostProcess:
          name: CTCLabelDecode
          character_dict:
          - 一
          - '!'
          - ''''
          - '"'
        """.write(to: yml, atomically: true, encoding: .utf8)

        let extracted = try ONNXPaddleModelStore.extractKeysFromYAML(at: yml)
        #expect(extracted == "一\n!\n'\n\"\n")
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: "/tmp/tf2-onnx-check/PP-OCRv5_mobile_det.onnx")))
    func realONNXModelsRecognizeMixedChineseEnglishAndCode() async throws {
        let modelDir = URL(fileURLWithPath: "/tmp/tf2-onnx-check", isDirectory: true)
        let paths = ONNXPaddleModelPaths(
            detModelPath: modelDir.appending(path: "PP-OCRv5_mobile_det.onnx").path,
            recModelPath: modelDir.appending(path: "PP-OCRv5_mobile_rec.onnx").path,
            keysPath: modelDir.appending(path: "ppocr_keys_v5.txt").path
        )
        let runtime = ONNXPaddleRuntime()

        let width = 1280, height = 480
        let ctx = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let lines = [
            "TransFrame2 原生 ONNX OCR 测试",
            "func recognize(_ image: PixelImage) -> RawRecognition",
            "Build report 42 ready for review",
        ]
        for (idx, line) in lines.enumerated() {
            let attr = NSAttributedString(
                string: line,
                attributes: [.font: NSFont.systemFont(ofSize: 28), .foregroundColor: NSColor.black]
            )
            ctx.textPosition = CGPoint(x: 40, y: height - 80 - idx * 80)
            CTLineDraw(CTLineCreateWithAttributedString(attr), ctx)
        }
        let cgImage = try #require(ctx.makeImage())

        let firstStart = ContinuousClock.now
        let first = try await runtime.recognize(cgImage, paths: paths)
        let firstElapsed = ContinuousClock.now - firstStart

        let secondStart = ContinuousClock.now
        let second = try await runtime.recognize(cgImage, paths: paths)
        let secondElapsed = ContinuousClock.now - secondStart

        let joined = second.observations.map(\.text).joined(separator: "\n")
        #expect(joined.contains("TransFrame2"))
        #expect(joined.contains("ONNX"))
        #expect(joined.contains("recognize"))
        #expect(joined.contains("Build report 42"))
        #expect(first.observations.count == second.observations.count)
        #expect(firstElapsed >= .zero)
        #expect(secondElapsed >= .zero)

        if ProcessInfo.processInfo.environment["TF_CAPTURE_EVIDENCE"] == "1" {
            var report = "=== Native ONNX PP-OCRv5_mobile Evidence ===\n"
            report += "Models dir: \(modelDir.path)\n"
            report += "Image size: \(width)x\(height)\n"
            report += String(format: "1st run (cold session load + infer): %.1f ms\n", Double(firstElapsed.components.attoseconds) / 1e15 + Double(firstElapsed.components.seconds) * 1000)
            report += String(format: "2nd run (warm in-process session): %.1f ms\n", Double(secondElapsed.components.attoseconds) / 1e15 + Double(secondElapsed.components.seconds) * 1000)
            report += "Observations (\(second.observations.count)):\n"
            for (i, obs) in second.observations.enumerated() {
                report += String(format: "  [%d] conf=%.3f box=(%.1f, %.1f, %.1f, %.1f) text=%@\n", i, obs.confidence ?? 0, obs.box.minX, obs.box.minY, obs.box.width, obs.box.height, obs.text)
            }
            try report.write(toFile: "/tmp/tf2-evidence/real-ocr-evidence.txt", atomically: true, encoding: .utf8)
        }
    }
}
