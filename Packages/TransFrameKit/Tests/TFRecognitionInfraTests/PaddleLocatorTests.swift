import CoreGraphics
import Foundation
import Testing
import TFDomain
@testable import TFRecognitionInfra

@Suite("PaddleOCR locator and model checks")
struct PaddleLocatorTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "tf2-paddle-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeExecutable(at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\necho 'paddleocr 3.4.0'\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    private func makeModelDir(at url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data("Global:\n  model_name: test\n".utf8).write(to: url.appending(path: "inference.yml"))
    }

    private func makeImage() throws -> PixelImage {
        let context = try #require(CGContext(
            data: nil, width: 16, height: 16, bitsPerComponent: 8, bytesPerRow: 64,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let cgImage = try #require(context.makeImage())
        return PixelImage(cgImage: cgImage, scale: 1)
    }

    @Test func pyenvVersionFileTakesPrecedenceOverOtherVersionsAndShim() throws {
        let home = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }

        let pyenv = home.appending(path: ".pyenv", directoryHint: .isDirectory)
        let active = pyenv.appending(path: "versions/3.12.12/bin/paddleocr")
        let newer = pyenv.appending(path: "versions/3.13.1/bin/paddleocr")
        let shim = pyenv.appending(path: "shims/paddleocr")
        try makeExecutable(at: active)
        try makeExecutable(at: newer)
        try makeExecutable(at: shim)
        try Data("3.12.12\n".utf8).write(to: pyenv.appending(path: "version"))

        let resolved = PaddleLocator.executable(preferred: nil, homeDirectory: home.path, pyenvRoot: pyenv.path, systemPaths: [])
        #expect(resolved == active.path)
    }

    @Test func pyenvFallsBackToScannedVersionsAndShim() throws {
        let home = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }

        let pyenv = home.appending(path: ".pyenv", directoryHint: .isDirectory)
        let shim = pyenv.appending(path: "shims/paddleocr")
        try makeExecutable(at: shim)
        #expect(PaddleLocator.executable(preferred: nil, homeDirectory: home.path, pyenvRoot: pyenv.path, systemPaths: []) == shim.path)

        let scanned = pyenv.appending(path: "versions/3.12.12/bin/paddleocr")
        try makeExecutable(at: scanned)
        #expect(PaddleLocator.executable(preferred: nil, homeDirectory: home.path, pyenvRoot: pyenv.path, systemPaths: []) == scanned.path)
    }

    @Test func libraryPython39IsSupported() throws {
        let home = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }

        let py39 = home.appending(path: "Library/Python/3.9/bin/paddleocr")
        try makeExecutable(at: py39)
        let resolved = PaddleLocator.executable(
            preferred: nil, homeDirectory: home.path, pyenvRoot: home.appending(path: ".pyenv").path, systemPaths: []
        )
        #expect(resolved == py39.path)
    }

    @Test func installationCheckDistinguishesFastAndAccurateMissingModels() async throws {
        let home = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }

        let exe = home.appending(path: ".pyenv/versions/3.12.12/bin/paddleocr")
        try makeExecutable(at: exe)
        let modelsRoot = home.appending(path: ".paddlex/official_models", directoryHint: .isDirectory)
        try makeModelDir(at: modelsRoot.appending(path: "PP-OCRv5_server_det"))
        try makeModelDir(at: modelsRoot.appending(path: "PP-OCRv5_server_rec"))

        let service = PaddleInstallationService(
            homeDirectory: home.path, pyenvRoot: home.appending(path: ".pyenv").path, systemPaths: []
        )

        var fastSettings = PaddleSettings()
        fastSettings.mode = .fast
        let fastStatus = await service.check(settings: fastSettings)
        #expect(fastStatus.isInstalled)
        #expect(fastStatus.executablePath == exe.path)
        #expect(fastStatus.mode == .fast)
        #expect(fastStatus.missingModels == ["PP-OCRv5_mobile_det", "PP-OCRv5_mobile_rec"])
        #expect(fastStatus.modelInstallCommand?.contains("PP-OCRv5_mobile_det") == true)
        #expect(fastStatus.modelInstallCommand?.contains("PP-OCRv5_mobile_rec") == true)

        var accurateSettings = PaddleSettings()
        accurateSettings.mode = .accurate
        let accurateStatus = await service.check(settings: accurateSettings)
        #expect(accurateStatus.isInstalled)
        #expect(accurateStatus.mode == .accurate)
        #expect(accurateStatus.missingModels.isEmpty)
        #expect(accurateStatus.isReady)

        var customMissing = PaddleSettings()
        customMissing.mode = .accurate
        customMissing.modelDirectory = home.appending(path: "custom-models").path
        let customStatus = await service.check(settings: customMissing)
        #expect(customStatus.isInstalled)
        #expect(customStatus.missingModels == ["det", "rec"])
        #expect(customStatus.modelInstallCommand == nil)
    }

    @Test func localEngineThrowsDistinctErrorsForMissingExecutableAndModeModels() async throws {
        let home = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }
        let image = try makeImage()
        let descriptor = EngineDescriptor(
            id: .paddleLocal, roles: [.recognition], name: .localized("engine.name.paddle.local"), locality: .onDevice
        )

        var settings = PaddleSettings()
        settings.mode = .fast
        let pyenvPath = home.appending(path: ".pyenv").path
        let missingExeEngine = PaddleLocalEngine(
            descriptor: descriptor, settings: settings, homeDirectory: home.path, pyenvRoot: pyenvPath, systemPaths: []
        )
        await #expect(throws: AppError.engine(.paddleNotInstalled)) {
            _ = try await missingExeEngine.recognize(image, hints: [], detail: .lines)
        }

        let exe = home.appending(path: ".pyenv/versions/3.12.12/bin/paddleocr")
        try makeExecutable(at: exe)
        settings.executablePath = exe.path

        let missingFastEngine = PaddleLocalEngine(
            descriptor: descriptor, settings: settings, homeDirectory: home.path, pyenvRoot: pyenvPath, systemPaths: []
        )
        await #expect(throws: AppError.engine(.paddleModelsMissing(.fast))) {
            _ = try await missingFastEngine.recognize(image, hints: [], detail: .lines)
        }

        settings.mode = .accurate
        let missingAccurateEngine = PaddleLocalEngine(
            descriptor: descriptor, settings: settings, homeDirectory: home.path, pyenvRoot: pyenvPath, systemPaths: []
        )
        await #expect(throws: AppError.engine(.paddleModelsMissing(.accurate))) {
            _ = try await missingAccurateEngine.recognize(image, hints: [], detail: .lines)
        }
    }
}
