import AppKit
import CoreGraphics
import Foundation
import Testing
import TFDomain
import TFDomainTestSupport
@testable import TFRecognitionInfra

/// Real Vision OCR on a rendered fixture (no permissions needed): proves the on-device recognition path end to end.
@Suite("Vision OCR integration")
struct VisionIntegrationTests {
    // Like the app, concurrent OCR and privacy requests share the first initialization.
    private static let preparation = VisionTextPreparation()

    static func fixture(_ text: String, size: CGSize = CGSize(width: 800, height: 200)) -> CGImage {
        let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        let attributed = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 48), .foregroundColor: NSColor.black])
        let line = CTLineCreateWithAttributedString(attributed)
        context.textPosition = CGPoint(x: 40, y: 80)
        CTLineDraw(line, context)
        return context.makeImage()!
    }

    @Test func recognizesRenderedText() async throws {
        let engine = VisionTextEngine(
            descriptor: RecognitionEngineFactory(transport: NoTransport(), secrets: { _ throws(AppError) in nil }).descriptor(
                .visionText, settings: SettingsSnapshot()), preparation: Self.preparation)
        let raw = try await engine.recognize(PixelImage(cgImage: Self.fixture("Hello TransFrame 2025"), scale: 1), hints: [.english], detail: .lines)
        let text = raw.observations.map(\.text).joined(separator: " ")
        #expect(text.contains("Hello"))
        #expect(text.contains("2025"))
        let box = try #require(raw.observations.first?.box)
        #expect(box.minY < 120 && box.maxY > 60) // top-left origin: text drawn ~80 px from the bottom of a 200 px image
    }

    @Test func sensitiveDetectorFindsCardNumber() async throws {
        let findings = try await LocalSensitiveContentDetector(preparation: Self.preparation).detect(
            in: PixelImage(cgImage: Self.fixture("Card 4111 1111 1111 1111", size: CGSize(width: 1000, height: 200)), scale: 1))
        #expect(findings.contains { $0.category == .paymentCard })
    }

    @Test func smartSnappingFindsTheTextOnAnOffsetRetinaDisplay() async throws {
        let size = CGSize(width: 800, height: 200)
        let image = PixelImage(cgImage: Self.fixture("截图 TransFrame", size: size), scale: 2)
        let display = TestImages.display(7, x: -400, y: 100, width: 400, height: 100)
        let frame = CapturedFrame(display: display, image: image, requestedAt: .now, completedAt: .now)
        let blocks = try await LocalContentBlockDetector().blocks(in: frame)
        // The text starts at pixel x=40 and the baseline is 80 px above the bottom.
        #expect(blocks.contains { $0.rect.contains(QuartzPoint(x: -364, y: 151)) && $0.rect.height < 55 })
    }

    @Test func foregroundCanCancelWhileAnotherRequestWaitsForPreparation() async throws {
        let preparation = VisionTextPreparation()
        let (entered, enter) = AsyncStream<Void>.makeStream()
        let (release, finish) = AsyncStream<Void>.makeStream()
        let ready = Locked(false)
        let warmup = Task {
            try await preparation.prepare {
                enter.finish()
                for await _ in release {}
                ready.current = true
            }
        }
        for await _ in entered {}
        let cancelled = Task { try await preparation.recognize { ["cancelled"] } }
        let foreground = Task {
            try await preparation.recognize {
                #expect(ready.current)
                return ["foreground"]
            }
        }
        cancelled.cancel()
        await #expect(throws: AppError.cancelled) { _ = try await cancelled.value }
        #expect(!ready.current)
        finish.finish()
        try await warmup.value
        #expect(try await foreground.value == ["foreground"])
        try await preparation.prepare { Issue.record("Repeated launch preparation") }
    }

    @Test func earlyForegroundOwnsInitialization() async throws {
        let preparation = VisionTextPreparation()
        let (entered, enter) = AsyncStream<Void>.makeStream()
        let (release, finish) = AsyncStream<Void>.makeStream()
        let ready = Locked(false)
        let first = Task {
            try await preparation.recognize {
                enter.finish()
                for await _ in release {}
                ready.current = true
                return ["first"]
            }
        }
        for await _ in entered {}
        let second = Task {
            try await preparation.recognize {
                #expect(ready.current)
                return ["second"]
            }
        }
        let speculative = Task { try await preparation.prepare { Issue.record("Duplicate initialization") } }
        finish.finish()
        #expect(try await first.value == ["first"])
        #expect(try await second.value == ["second"])
        try await speculative.value
    }

    @Test func failedPreparationAndBlankFirstCaptureAllowAnotherInitialization() async throws {
        let preparation = VisionTextPreparation()
        await #expect(throws: AppError.recognition(.imageUnreadable)) {
            try await preparation.prepare { () throws(AppError) in throw .recognition(.imageUnreadable) }
        }
        #expect(try await preparation.recognize { [String]() }.isEmpty)
        let ran = Locked(false)
        try await preparation.prepare { ran.current = true }
        #expect(ran.current)
        #expect(try await preparation.recognize { ["actual text"] } == ["actual text"])
    }

    @Test func withRetryRecoversFromOneTransientFailure() async throws {
        let calls = Locked(0)
        let value = try await VisionOCR.withRetry { () async throws -> String in
            calls.current += 1
            if calls.current == 1 { throw AppError.recognition(.imageUnreadable) }
            return "recognized"
        }
        #expect(value == "recognized")
        #expect(calls.current == 2)
    }

    @Test func withRetryPropagatesFailureAfterOneRetry() async throws {
        let calls = Locked(0)
        do {
            _ = try await VisionOCR.withRetry { () async throws -> String in
                calls.current += 1
                throw AppError.recognition(.imageUnreadable)
            }
            Issue.record("Expected the second failure to propagate")
        } catch {
            #expect(calls.current == 2)
        }
    }

    @Test func withRetryWaitsForTheLoadToSettleBeforeTryingAgain() async throws {
        let calls = Locked(0)
        let started = ContinuousClock.now
        let value = try await VisionOCR.withRetry { () async throws -> String in
            if calls.mutate({ $0 += 1; return $0 }) == 1 { throw AppError.recognition(.imageUnreadable) }
            #expect(started.duration(to: .now) >= VisionOCR.retryDelay)
            return "recognized"
        }
        #expect(value == "recognized" && calls.current == 2)
    }

    @Test func withRetryStopsWhenCancelledWhileWaiting() async throws {
        let calls = Locked(0)
        let (failed, note) = AsyncStream<Void>.makeStream()
        let task = Task {
            try await VisionOCR.withRetry { () async throws -> String in
                if calls.mutate({ $0 += 1; return $0 }) == 1 {
                    note.finish()
                    throw AppError.recognition(.imageUnreadable)
                }
                return "recognized"
            }
        }
        for await _ in failed {}
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("Expected the cancelled retry to fail")
        } catch {
            #expect(calls.current == 1)
        }
    }

    @Test func withRetryDoesNotRetryCancellation() async throws {
        let calls = Locked(0)
        do {
            _ = try await VisionOCR.withRetry { () async throws -> String in
                calls.current += 1
                throw CancellationError()
            }
            Issue.record("Expected cancellation to propagate")
        } catch is CancellationError {
            #expect(calls.current == 1)
        }
    }

    @Test func emptyHintsKeepsAutomaticLanguageDetectionEnabled() {
        let auto = VisionOCR.makeRequest(hints: [])
        #expect(auto.automaticallyDetectsLanguage)
        #expect(auto.recognitionLevel == .accurate)
        #expect(auto.usesLanguageCorrection)

        let hinted = VisionOCR.makeRequest(hints: [.english])
        #expect(!hinted.automaticallyDetectsLanguage)
        #expect(!hinted.recognitionLanguages.isEmpty)
    }

    @Test func autoLanguageDetectionRecognizesSmallMixedTextAndCodeLayout() async throws {
        let width = 1400, height = 360
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let rows: [(String, CGFloat, CGFloat)] = [
            ("let result = try await service.recognize(request)", 20, 280),
            ("选区落定后静默预跑：自动语种识别保持开启", 20, 220),
            ("Small 10pt caption: P50 latency < 80 ms on M4 Pro", 20, 160),
            ("Column B: { \"status\": \"ok\", \"count\": 42 }", 740, 280),
            ("日本語混在テスト：精度劣化なし", 740, 220),
        ]
        for (text, x, y) in rows {
            let size: CGFloat = text.hasPrefix("Small") ? 18 : 24
            let attr = NSAttributedString(
                string: text,
                attributes: [.font: NSFont.monospacedSystemFont(ofSize: size, weight: .regular), .foregroundColor: NSColor.black]
            )
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(attr), context)
        }
        let image = PixelImage(cgImage: context.makeImage()!, scale: 2)
        let engine = VisionTextEngine(
            descriptor: RecognitionEngineFactory(transport: NoTransport(), secrets: { _ throws(AppError) in nil })
                .descriptor(.visionText, settings: SettingsSnapshot()),
            preparation: Self.preparation
        )
        let raw = try await engine.recognize(image, hints: [], detail: .lines)
        let joined = raw.observations.map(\.text).joined(separator: "\n")
        #expect(joined.contains("service.recognize"))
        #expect(joined.contains("自动语种识别"))
        #expect(joined.contains("P50 latency"))
        #expect(joined.contains("status"))
        #expect(joined.contains("日本語"))
    }
}

struct NoTransport: HTTPTransport {
    func send(_ request: HTTPRequest, engine: EngineID) async throws(AppError) -> HTTPResponse { throw .invariant("no network in tests") }
}
