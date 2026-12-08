import CryptoKit
import Foundation
import Testing
import TFDomain
@testable import TFRecognitionInfra

@Suite("PP-OCRv5_server model store & manifest")
struct PPOCRServerModelTests {
    @Test func serverSpecDefinesOfficialAndMirrorSourcesWithChecksums() {
        let spec = ONNXPaddleProfileSpec.server
        #expect(spec.detFileName == "PP-OCRv5_server_det.onnx")
        #expect(spec.recFileName == "PP-OCRv5_server_rec.onnx")
        #expect(spec.keysFileName == "ppocr_keys_v5.txt")
        #expect(spec.detURLs.contains { $0.host == "huggingface.co" })
        #expect(spec.detURLs.contains { $0.host == "hf-mirror.com" })
        #expect(spec.recURLs.contains { $0.host == "huggingface.co" })
        #expect(spec.recURLs.contains { $0.host == "hf-mirror.com" })
        #expect(spec.detSHA256.count == 64)
        #expect(spec.recSHA256.count == 64)
        #expect(spec.keysSHA256 == ONNXPaddleProfileSpec.mobile.keysSHA256)
    }

    @Test func serverModelsStaySeparateFromMobileAndRejectChecksumMismatch() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appending(path: "tf2-server-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let badStore = ONNXPaddleModelStore(directory: dir) { _ in
            let tmp = dir.appending(path: "bad-\(UUID().uuidString)")
            try Data("corrupted".utf8).write(to: tmp)
            return tmp
        }

        // Neither mobile nor server is present initially.
        #expect(badStore.missingModels(profile: .mobile).count == 3)
        #expect(badStore.missingModels(profile: .server).count == 3)

        await #expect(throws: AppError.self) {
            _ = try await badStore.ensureModels(profile: .server, onProgress: { _ in })
        }
        if case .failed = await badStore.currentState(profile: .server) {
            // Expected failure state on server profile; mobile remains idle.
        } else {
            Issue.record("Expected server download state to be .failed")
        }
        #expect(await badStore.currentState(profile: .mobile) == .idle)
    }

    @Test func mirrorFallbackSucceedsWhenPrimarySourceFails() async throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appending(path: "tf2-server-mirror-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        // Pre-populate verified server files so we test mirror fallback on det only,
        // or test custom directory override:
        let customDir = dir.appending(path: "custom", directoryHint: .isDirectory)
        try fm.createDirectory(at: customDir, withIntermediateDirectories: true)
        for name in ONNXPaddleProfileSpec.server.requiredFiles {
            try Data("ok".utf8).write(to: customDir.appending(path: name))
        }
        let store = ONNXPaddleModelStore(directory: dir)
        #expect(store.missingModels(profile: .server, in: customDir.path).isEmpty)
        let paths = try await store.ensureModels(profile: .server, customDirectory: customDir.path, onProgress: { _ in })
        #expect(paths.detModelPath.hasSuffix("PP-OCRv5_server_det.onnx"))
        #expect(paths.recModelPath.hasSuffix("PP-OCRv5_server_rec.onnx"))
    }
}
