import CoreGraphics
import Foundation
import Testing
import TFDomain
import TFDomainTestSupport
@testable import TFPipelines

private final class FakeMarkdownEngine: MarkdownExportEngine, @unchecked Sendable {
    let kind: MarkdownExportEngineKind
    var delay: Duration = .zero
    var result: Result<MarkdownExportResult, AppError>
    private let lock = NSLock()
    private var _activeCount = 0
    private var _maxConcurrent = 0
    private var _callCount = 0

    init(kind: MarkdownExportEngineKind, result: Result<MarkdownExportResult, AppError>) {
        self.kind = kind
        self.result = result
    }

    var maxConcurrent: Int { lock.withLock { _maxConcurrent } }
    var callCount: Int { lock.withLock { _callCount } }

    func exportMarkdown(
        image: PixelImage,
        hints: [LanguageCode],
        settings: SettingsSnapshot,
        onProgress: @escaping @Sendable (Double, String?) -> Void
    ) async throws(AppError) -> MarkdownExportResult {
        lock.withLock {
            _callCount += 1
            _activeCount += 1
            _maxConcurrent = max(_maxConcurrent, _activeCount)
        }
        defer {
            lock.withLock { _activeCount -= 1 }
        }
        onProgress(0.5, nil)
        if delay > .zero {
            do { try await Task.sleep(for: delay) } catch { throw .cancelled }
        }
        return try result.get()
    }
}

private struct FakeMarkdownEngineProvider: MarkdownExportEngineProviding {
    let local: any MarkdownExportEngine
    let cloud: any MarkdownExportEngine
    let serverAvailable: Bool

    func engine(for kind: MarkdownExportEngineKind, settings: SettingsSnapshot) -> (any MarkdownExportEngine)? {
        switch kind {
        case .localServer: local
        case .cloudVLM: cloud
        }
    }

    func isLocalServerModelAvailable(customDirectory: String?) -> Bool {
        serverAvailable
    }
}

@Suite("Background Markdown export queue")
struct BackgroundMarkdownExportTests {
    private func makeTestImage() -> PixelImage {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(
            data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return PixelImage(cgImage: ctx.makeImage()!, scale: 1)
    }

    @Test func serializesConcurrentJobsAndDoesNotOverwritePasteboard() async throws {
        let localEngine = FakeMarkdownEngine(
            kind: .localServer,
            result: .success(MarkdownExportResult(
                markdown: "# Exported\n\nBody",
                engineID: .paddleLocal,
                engineName: "PP-OCRv5_server (ONNX)",
                duration: .milliseconds(12),
                usedCloud: false
            ))
        )
        localEngine.delay = .milliseconds(40)
        let cloudEngine = FakeMarkdownEngine(kind: .cloudVLM, result: .failure(.engine(.notConfigured(.openAICompatible))))
        let pasteboard = FakePasteboard()
        let files = FakeFileExporter()
        let history = FakeHistoryWorkflow()
        let service = BackgroundMarkdownExportService(
            engines: FakeMarkdownEngineProvider(local: localEngine, cloud: cloudEngine, serverAvailable: true),
            guardian: PrivacyGuard(detector: nil),
            pasteboard: pasteboard,
            files: files,
            sound: FakeSound(),
            history: history,
            defaultDirectory: { FileManager.default.temporaryDirectory }
        )

        let settings = SettingsSnapshot()
        _ = await service.enqueue(image: makeTestImage(), settings: settings)
        _ = await service.enqueue(image: makeTestImage(), settings: settings)

        let stream = await service.updates()
        var finalSnap: BackgroundExportQueueSnapshot?
        for await snap in stream {
            if !snap.isActive, snap.lastCompleted != nil {
                finalSnap = snap
                break
            }
        }

        let completed = try #require(finalSnap?.lastCompleted)
        #expect(completed.markdown == "# Exported\n\nBody")
        #expect(localEngine.callCount == 2)
        #expect(localEngine.maxConcurrent == 1)
        #expect(history.recorded.calls.count == 2)
        #expect(history.recorded.calls.allSatisfy { $0.kind == .markdownExport })
        // Must not overwrite clipboard automatically.
        #expect(pasteboard.contents.current.isEmpty)

        // Explicit copy & save work on demand.
        try await service.copyMarkdown(completed.markdown)
        #expect(pasteboard.lastString == "# Exported\n\nBody")
        let receipt = try await service.saveMarkdown(completed, settings: settings)
        #expect(receipt.url.pathExtension == "md")
    }

    @Test func cancelsActiveJobCleanly() async {
        let localEngine = FakeMarkdownEngine(
            kind: .localServer,
            result: .success(MarkdownExportResult(
                markdown: "Done", engineID: .paddleLocal, engineName: "PP-OCRv5_server (ONNX)", duration: .zero, usedCloud: false
            ))
        )
        localEngine.delay = .seconds(5)
        let service = BackgroundMarkdownExportService(
            engines: FakeMarkdownEngineProvider(local: localEngine, cloud: localEngine, serverAvailable: true),
            guardian: PrivacyGuard(detector: nil),
            pasteboard: FakePasteboard(),
            files: FakeFileExporter(),
            sound: FakeSound(),
            history: nil,
            defaultDirectory: { FileManager.default.temporaryDirectory }
        )

        _ = await service.enqueue(image: makeTestImage(), settings: SettingsSnapshot())
        try? await Task.sleep(for: .milliseconds(30))
        await service.cancelCurrent()

        let stream = await service.updates()
        for await snap in stream where !snap.isActive {
            #expect(snap.lastCompleted == nil)
            #expect(snap.lastError == nil)
            break
        }
    }

    @Test func surfacesCloudVLMConfigurationFailure() async {
        let localEngine = FakeMarkdownEngine(kind: .localServer, result: .failure(.cancelled))
        let cloudEngine = FakeMarkdownEngine(kind: .cloudVLM, result: .failure(.engine(.notConfigured(.openAICompatible))))
        let service = BackgroundMarkdownExportService(
            engines: FakeMarkdownEngineProvider(local: localEngine, cloud: cloudEngine, serverAvailable: true),
            guardian: PrivacyGuard(detector: nil),
            pasteboard: FakePasteboard(),
            files: FakeFileExporter(),
            sound: FakeSound(),
            history: nil,
            defaultDirectory: { FileManager.default.temporaryDirectory }
        )

        var settings = SettingsSnapshot()
        settings.recognition.markdownEngine = .cloudVLM
        _ = await service.enqueue(image: makeTestImage(), settings: settings)

        let stream = await service.updates()
        for await snap in stream {
            if !snap.isActive, let err = snap.lastError {
                #expect(err == .engine(.notConfigured(.openAICompatible)))
                break
            }
        }
    }
}
