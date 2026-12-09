import CoreGraphics
import CryptoKit
import Foundation
import Testing
import TFDomain
import TFDomainTestSupport
@testable import TFRecognitionInfra

@Suite("ONNX Runtime on-demand download & dlopen")
struct ONNXRuntimeDownloadTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "tf2-ort-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeTinyImage() throws -> CGImage {
        let ctx = try #require(CGContext(
            data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 32))
        return try #require(ctx.makeImage())
    }

    @Test func runtimeSpecDefinesArm64AndX8664WithChecksumsAndMirrors() {
        for arch in [ONNXRuntimeArch.arm64, .x8664] {
            let spec = ONNXRuntimeSpec.spec(for: arch)
            #expect(spec.urls.count >= 2)
            #expect(spec.urls.first?.host == "github.com")
            #expect(spec.archiveSHA256.count == 64)
            #expect(spec.dylibSHA256.count == 64)
            let dir = ONNXRuntimeSpec.defaultDirectory(arch: arch)
            #expect(dir.path.contains("TransFrame2/Runtime/onnxruntime-\(ONNXRuntimeSpec.version)/\(arch.directoryName)"))
        }
    }

    @Test func runtimeFailsCleanlyWhenLibraryMissingOrInvalid() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let missingDylib = dir.appending(path: "missing-libonnxruntime.dylib").path
        let paths = ONNXPaddleModelPaths(
            detModelPath: dir.appending(path: "det.onnx").path,
            recModelPath: dir.appending(path: "rec.onnx").path,
            keysPath: dir.appending(path: "keys.txt").path,
            runtimeLibraryPath: missingDylib
        )
        let runtime = ONNXPaddleRuntime(idleTimeout: nil)
        let image = try makeTinyImage()

        await #expect(throws: AppError.self) {
            _ = try await runtime.recognize(image, paths: paths)
        }
        #expect(await runtime.hasActiveSession == false)

        let emptyPaths = ONNXPaddleModelPaths(
            detModelPath: paths.detModelPath,
            recModelPath: paths.recModelPath,
            keysPath: paths.keysPath,
            runtimeLibraryPath: ""
        )
        await #expect(throws: AppError.self) {
            _ = try await runtime.recognize(image, paths: emptyPaths)
        }
    }

    @Test func runtimeDownloadRejectsBadArchiveSHA256AndCleansUp() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ONNXPaddleModelStore(directory: dir) { _ in
            let tmp = dir.appending(path: "bad-ort-\(UUID().uuidString).zip")
            try Data("corrupted-zip".utf8).write(to: tmp)
            return tmp
        }
        #expect(store.isRuntimeInstalled() == false)

        await #expect(throws: AppError.self) {
            _ = try await store.ensureModels { _ in }
        }
        #expect(store.isRuntimeInstalled() == false)
        let runtimeContents = (try? FileManager.default.contentsOfDirectory(atPath: store.runtimeDirectory.path)) ?? []
        #expect(runtimeContents.isEmpty)
    }

    @Test func runtimeDownloadExtractsVerifiesMirrorFallbackAndHitsCache() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let stagingRoot = dir.appending(path: "staging", directoryHint: .isDirectory)
        let entryRel = "onnxruntime-osx-arm64-1.31.0/lib/libonnxruntime.dylib"
        let stagedDylib = stagingRoot.appending(path: entryRel)
        try FileManager.default.createDirectory(at: stagedDylib.deletingLastPathComponent(), withIntermediateDirectories: true)
        let dylibPayload = Data("fake-macho-dylib-payload-for-sha256-test".utf8)
        try dylibPayload.write(to: stagedDylib)

        let archiveURL = dir.appending(path: "onnxruntime-test.zip")
        let zipResult = try await ProcessRunner.run(
            "/usr/bin/ditto",
            ["-ck", "--keepParent", stagingRoot.appending(path: "onnxruntime-osx-arm64-1.31.0").path, archiveURL.path],
            timeout: .seconds(15)
        )
        try #require(zipResult.status == 0)

        func sha256Hex(_ data: Data) -> String {
            SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
        let archiveSHA = sha256Hex(try Data(contentsOf: archiveURL))
        let dylibSHA = sha256Hex(dylibPayload)

        let primaryURL = URL(string: "https://example.invalid/primary/ort.zip")!
        let mirrorURL = URL(string: "https://example.invalid/mirror/ort.zip")!
        let testSpec = ONNXRuntimeSpec(
            arch: .arm64,
            urls: [primaryURL, mirrorURL],
            archiveSHA256: archiveSHA,
            dylibSHA256: dylibSHA,
            archiveDylibEntryPath: entryRel
        )

        let attemptedURLs = CallLog<URL>()
        let store = ONNXPaddleModelStore(directory: dir, runtimeSpecOverride: testSpec) { url in
            attemptedURLs.append(url)
            if url == primaryURL {
                throw AppError.engine(.unreachable(.paddleLocal))
            }
            if url == mirrorURL {
                let copy = dir.appending(path: "fetched-\(UUID().uuidString).zip")
                try FileManager.default.copyItem(at: archiveURL, to: copy)
                return copy
            }
            throw AppError.engine(.unreachable(.paddleLocal))
        }

        await #expect(throws: AppError.self) {
            _ = try await store.ensureModels { _ in }
        }
        #expect(attemptedURLs.calls.contains(primaryURL))
        #expect(attemptedURLs.calls.contains(mirrorURL))
        #expect(store.isRuntimeInstalled() == true)
        #expect(FileManager.default.fileExists(atPath: store.runtimeLibraryURL().path))

        let beforeSecondCount = attemptedURLs.calls.count
        await #expect(throws: AppError.self) {
            _ = try await store.ensureModels { _ in }
        }
        let secondCalls = Array(attemptedURLs.calls.dropFirst(beforeSecondCount))
        #expect(!secondCalls.contains(primaryURL))
        #expect(!secondCalls.contains(mirrorURL))
    }
}
