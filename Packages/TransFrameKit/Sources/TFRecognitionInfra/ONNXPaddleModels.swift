import CryptoKit
import Foundation
import os
import TFDomain

public struct ONNXPaddleModelPaths: Sendable, Equatable {
    public let detModelPath: String
    public let recModelPath: String
    public let keysPath: String

    public init(detModelPath: String, recModelPath: String, keysPath: String) {
        self.detModelPath = detModelPath
        self.recModelPath = recModelPath
        self.keysPath = keysPath
    }
}

public struct ONNXPaddleProfileSpec: Sendable, Equatable {
    public let profile: ONNXPaddleModelProfile
    public let detFileName: String
    public let recFileName: String
    public let keysFileName: String
    public let detURLs: [URL]
    public let recURLs: [URL]
    public let recConfigURLs: [URL]
    public let detSHA256: String
    public let recSHA256: String
    public let recConfigSHA256: String
    public let keysSHA256: String

    public var requiredFiles: [String] { [detFileName, recFileName, keysFileName] }

    public static let mobile = ONNXPaddleProfileSpec(
        profile: .mobile,
        detFileName: "PP-OCRv5_mobile_det.onnx",
        recFileName: "PP-OCRv5_mobile_rec.onnx",
        keysFileName: "ppocr_keys_v5.txt",
        detURLs: [
            URL(string: "https://huggingface.co/PaddlePaddle/PP-OCRv5_mobile_det_onnx/resolve/main/inference.onnx")!,
            URL(string: "https://hf-mirror.com/PaddlePaddle/PP-OCRv5_mobile_det_onnx/resolve/main/inference.onnx")!,
        ],
        recURLs: [
            URL(string: "https://huggingface.co/PaddlePaddle/PP-OCRv5_mobile_rec_onnx/resolve/main/inference.onnx")!,
            URL(string: "https://hf-mirror.com/PaddlePaddle/PP-OCRv5_mobile_rec_onnx/resolve/main/inference.onnx")!,
        ],
        recConfigURLs: [
            URL(string: "https://huggingface.co/PaddlePaddle/PP-OCRv5_mobile_rec_onnx/resolve/main/inference.yml")!,
            URL(string: "https://hf-mirror.com/PaddlePaddle/PP-OCRv5_mobile_rec_onnx/resolve/main/inference.yml")!,
        ],
        detSHA256: "a431985659dc921974177a95adcfbb90fd9e51989a5e04d70d0b75f597b6e61d",
        recSHA256: "da72dc72ca4dc220df0dfde68c1dedc31c58d3e76a25871122e5056227d50092",
        recConfigSHA256: "5dfeb2777f6d0db8177d8128a8acfcf6e6276dc4ac73ea3bf0dc06d6a5e85d8e",
        keysSHA256: "d1979e9f794c464c0d2e0b70a7fe14dd978e9dc644c0e71f14158cdf8342af1b"
    )

    public static let server = ONNXPaddleProfileSpec(
        profile: .server,
        detFileName: "PP-OCRv5_server_det.onnx",
        recFileName: "PP-OCRv5_server_rec.onnx",
        keysFileName: "ppocr_keys_v5.txt",
        detURLs: [
            URL(string: "https://huggingface.co/PaddlePaddle/PP-OCRv5_server_det_onnx/resolve/main/inference.onnx")!,
            URL(string: "https://hf-mirror.com/PaddlePaddle/PP-OCRv5_server_det_onnx/resolve/main/inference.onnx")!,
        ],
        recURLs: [
            URL(string: "https://huggingface.co/PaddlePaddle/PP-OCRv5_server_rec_onnx/resolve/main/inference.onnx")!,
            URL(string: "https://hf-mirror.com/PaddlePaddle/PP-OCRv5_server_rec_onnx/resolve/main/inference.onnx")!,
        ],
        recConfigURLs: [
            URL(string: "https://huggingface.co/PaddlePaddle/PP-OCRv5_server_rec_onnx/resolve/main/inference.yml")!,
            URL(string: "https://hf-mirror.com/PaddlePaddle/PP-OCRv5_server_rec_onnx/resolve/main/inference.yml")!,
        ],
        detSHA256: "10803475a591f7dc623e24670fb5752ec94d39a1f8cf069aac1b6f0ce19cfc85",
        recSHA256: "d9dc333c9c7b042c6dffb8e33d72b6f65c9c1d463d0a3c2f78174fea55e94752",
        recConfigSHA256: "2c719dba044c4e2228aef8ff92f5f575394d75d24c16de096a33b7cfd902f66d",
        keysSHA256: "d1979e9f794c464c0d2e0b70a7fe14dd978e9dc644c0e71f14158cdf8342af1b"
    )

    public static func spec(for profile: ONNXPaddleModelProfile) -> ONNXPaddleProfileSpec {
        switch profile {
        case .mobile: .mobile
        case .server: .server
        }
    }
}

public enum ONNXPaddleModelSpec {
    public static let detFileName = ONNXPaddleProfileSpec.mobile.detFileName
    public static let recFileName = ONNXPaddleProfileSpec.mobile.recFileName
    public static let keysFileName = ONNXPaddleProfileSpec.mobile.keysFileName

    public static let detURL = ONNXPaddleProfileSpec.mobile.detURLs[0]
    public static let recURL = ONNXPaddleProfileSpec.mobile.recURLs[0]
    public static let recConfigURL = ONNXPaddleProfileSpec.mobile.recConfigURLs[0]

    public static let detSHA256 = ONNXPaddleProfileSpec.mobile.detSHA256
    public static let recSHA256 = ONNXPaddleProfileSpec.mobile.recSHA256
    public static let recConfigSHA256 = ONNXPaddleProfileSpec.mobile.recConfigSHA256
    public static let keysSHA256 = ONNXPaddleProfileSpec.mobile.keysSHA256

    public static var requiredFiles: [String] { ONNXPaddleProfileSpec.mobile.requiredFiles }

    public static func defaultDirectory(fileManager: FileManager = .default) -> URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appending(path: "Library/Application Support", directoryHint: .isDirectory)
        return appSupport.appending(path: "TransFrame2/Models/paddle-onnx", directoryHint: .isDirectory)
    }
}

public actor ONNXPaddleModelStore {
    public typealias FileFetcher = @Sendable (URL) async throws -> URL

    public nonisolated let directory: URL
    private let fetcher: FileFetcher
    private var states: [ONNXPaddleModelProfile: PaddleDownloadState] = [:]
    private var inFlightTasks: [ONNXPaddleModelProfile: Task<ONNXPaddleModelPaths, any Error>] = [:]
    private var progressListeners: [ONNXPaddleModelProfile: [UUID: @Sendable (PaddleDownloadState) -> Void]] = [:]

    public init(directory: URL? = nil, fetcher: FileFetcher? = nil) {
        self.directory = directory ?? ONNXPaddleModelSpec.defaultDirectory()
        self.fetcher = fetcher ?? { url in
            var request = URLRequest(url: url)
            request.timeoutInterval = 30
            let (tempURL, response) = try await URLSession.shared.download(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw AppError.engine(.unreachable(.paddleLocal))
            }
            return tempURL
        }
    }

    public func currentState(profile: ONNXPaddleModelProfile = .mobile) -> PaddleDownloadState {
        states[profile] ?? .idle
    }

    public nonisolated func missingModels(
        profile: ONNXPaddleModelProfile = .mobile,
        in customDirectory: String? = nil,
        fileManager: FileManager = .default
    ) -> [String] {
        let spec = ONNXPaddleProfileSpec.spec(for: profile)
        let dir = resolvedDirectory(customDirectory: customDirectory)
        return spec.requiredFiles.filter { name in
            let path = dir.appending(path: name).path
            guard fileManager.fileExists(atPath: path),
                  let attrs = try? fileManager.attributesOfItem(atPath: path),
                  let size = attrs[.size] as? NSNumber else {
                return true
            }
            return size.int64Value <= 0
        }
    }

    public func ensureModels(
        profile: ONNXPaddleModelProfile = .mobile,
        customDirectory: String? = nil,
        onProgress: @escaping @Sendable (PaddleDownloadState) -> Void
    ) async throws(AppError) -> ONNXPaddleModelPaths {
        let spec = ONNXPaddleProfileSpec.spec(for: profile)
        if let customDirectory, !customDirectory.isEmpty {
            let dir = URL(fileURLWithPath: customDirectory, isDirectory: true)
            if let verified = verifiedPaths(in: dir, spec: spec) {
                states[profile] = .idle
                onProgress(.idle)
                return verified
            }
            let existingAny = spec.requiredFiles.contains { FileManager.default.fileExists(atPath: dir.appending(path: $0).path) }
            if existingAny {
                let err = AppError.engine(.invalidResponse(.paddleLocal, detail: "SHA-256 mismatch in custom model directory"))
                publish(.failed(String(describing: err)), profile: profile)
                throw err
            }
        }

        if let existing = verifiedPaths(in: directory, spec: spec) {
            states[profile] = .idle
            onProgress(.idle)
            return existing
        }

        let listenerID = UUID()
        var listeners = progressListeners[profile] ?? [:]
        listeners[listenerID] = onProgress
        progressListeners[profile] = listeners
        defer {
            var current = progressListeners[profile] ?? [:]
            current.removeValue(forKey: listenerID)
            progressListeners[profile] = current
        }

        onProgress(states[profile] ?? .idle)

        let task: Task<ONNXPaddleModelPaths, any Error>
        if let current = inFlightTasks[profile] {
            task = current
        } else {
            let created = Task { try await self.downloadAllModels(spec: spec) }
            inFlightTasks[profile] = created
            task = created
        }

        do {
            let paths = try await task.value
            inFlightTasks[profile] = nil
            return paths
        } catch {
            inFlightTasks[profile] = nil
            throw AppError.from(error)
        }
    }

    private nonisolated func resolvedDirectory(customDirectory: String?) -> URL {
        if let customDirectory, !customDirectory.isEmpty {
            return URL(fileURLWithPath: customDirectory, isDirectory: true)
        }
        return directory
    }

    private func verifiedPaths(in dir: URL, spec: ONNXPaddleProfileSpec) -> ONNXPaddleModelPaths? {
        let detURL = dir.appending(path: spec.detFileName)
        let recURL = dir.appending(path: spec.recFileName)
        let keysURL = dir.appending(path: spec.keysFileName)
        guard Self.verifyFile(detURL, expectedSHA256: spec.detSHA256),
              Self.verifyFile(recURL, expectedSHA256: spec.recSHA256),
              Self.verifyFile(keysURL, expectedSHA256: spec.keysSHA256) else {
            return nil
        }
        return ONNXPaddleModelPaths(detModelPath: detURL.path, recModelPath: recURL.path, keysPath: keysURL.path)
    }

    private func publish(_ newState: PaddleDownloadState, profile: ONNXPaddleModelProfile) {
        states[profile] = newState
        for listener in (progressListeners[profile] ?? [:]).values {
            listener(newState)
        }
    }

    private func fetchWithMirrors(_ urls: [URL]) async throws -> URL {
        var lastError: (any Error)?
        for url in urls {
            try Task.checkCancellation()
            do {
                return try await fetcher(url)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }
        throw lastError ?? AppError.engine(.unreachable(.paddleLocal))
    }

    private func downloadAllModels(spec: ONNXPaddleProfileSpec) async throws -> ONNXPaddleModelPaths {
        let fileManager = FileManager.default
        let profile = spec.profile
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

            let detURL = directory.appending(path: spec.detFileName)
            if !Self.verifyFile(detURL, expectedSHA256: spec.detSHA256) {
                publish(.downloading(progress: 0.05, file: spec.detFileName), profile: profile)
                let tmp = try await fetchWithMirrors(spec.detURLs)
                defer { try? fileManager.removeItem(at: tmp) }
                guard Self.verifyFile(tmp, expectedSHA256: spec.detSHA256) else {
                    throw AppError.engine(.invalidResponse(.paddleLocal, detail: "SHA-256 mismatch for \(spec.detFileName)"))
                }
                try Self.replaceFile(at: detURL, with: tmp, fileManager: fileManager)
            }

            try Task.checkCancellation()

            let recURL = directory.appending(path: spec.recFileName)
            if !Self.verifyFile(recURL, expectedSHA256: spec.recSHA256) {
                publish(.downloading(progress: 0.45, file: spec.recFileName), profile: profile)
                let tmp = try await fetchWithMirrors(spec.recURLs)
                defer { try? fileManager.removeItem(at: tmp) }
                guard Self.verifyFile(tmp, expectedSHA256: spec.recSHA256) else {
                    throw AppError.engine(.invalidResponse(.paddleLocal, detail: "SHA-256 mismatch for \(spec.recFileName)"))
                }
                try Self.replaceFile(at: recURL, with: tmp, fileManager: fileManager)
            }

            try Task.checkCancellation()

            let keysURL = directory.appending(path: spec.keysFileName)
            if !Self.verifyFile(keysURL, expectedSHA256: spec.keysSHA256) {
                publish(.downloading(progress: 0.90, file: spec.keysFileName), profile: profile)
                let tmp = try await fetchWithMirrors(spec.recConfigURLs)
                defer { try? fileManager.removeItem(at: tmp) }
                guard Self.verifyFile(tmp, expectedSHA256: spec.recConfigSHA256) else {
                    throw AppError.engine(.invalidResponse(.paddleLocal, detail: "SHA-256 mismatch for rec config"))
                }
                let extracted = try Self.extractKeysFromYAML(at: tmp)
                let tmpKeys = directory.appending(path: "\(spec.keysFileName).tmp-\(UUID().uuidString)")
                defer { try? fileManager.removeItem(at: tmpKeys) }
                try extracted.write(to: tmpKeys, atomically: true, encoding: .utf8)
                guard Self.verifyFile(tmpKeys, expectedSHA256: spec.keysSHA256) else {
                    throw AppError.engine(.invalidResponse(.paddleLocal, detail: "SHA-256 mismatch for \(spec.keysFileName)"))
                }
                try Self.replaceFile(at: keysURL, with: tmpKeys, fileManager: fileManager)
            }

            publish(.idle, profile: profile)
            return ONNXPaddleModelPaths(detModelPath: detURL.path, recModelPath: recURL.path, keysPath: keysURL.path)
        } catch is CancellationError {
            publish(.idle, profile: profile)
            throw AppError.cancelled
        } catch {
            let appError = AppError.from(error)
            publish(.failed(String(describing: appError)), profile: profile)
            throw appError
        }
    }

    static func verifyFile(_ url: URL, expectedSHA256: String) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = (try? handle.read(upToCount: 1024 * 1024)) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        let digest = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        return digest == expectedSHA256
    }

    static func replaceFile(at destination: URL, with source: URL, fileManager: FileManager) throws {
        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: source)
        } else {
            try fileManager.moveItem(at: source, to: destination)
        }
    }

    static func extractKeysFromYAML(at url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        let prefix = Data("  - ".utf8)
        let header = Data("character_dict:".utf8)
        let lines = data.split(separator: 0x0A, omittingEmptySubsequences: false)
        guard let startIndex = lines.firstIndex(where: { $0.contains(header) }) else {
            throw AppError.engine(.invalidResponse(.paddleLocal, detail: "missing character_dict"))
        }
        var out = Data()
        for line in lines[(startIndex + 1)...] {
            if line.isEmpty { continue }
            guard line.starts(with: prefix) else {
                if line.first != 0x20 { break }
                continue
            }
            var valueBytes = line.dropFirst(4)
            if valueBytes.last == 0x0D { valueBytes = valueBytes.dropLast() }
            if valueBytes.count >= 2, valueBytes.first == 0x27, valueBytes.last == 0x27 {
                let inner = (String(bytes: valueBytes.dropFirst().dropLast(), encoding: .utf8) ?? "")
                    .replacingOccurrences(of: "''", with: "'")
                out.append(contentsOf: inner.utf8)
            } else if valueBytes.count >= 2, valueBytes.first == 0x22, valueBytes.last == 0x22 {
                let inner = (String(bytes: valueBytes.dropFirst().dropLast(), encoding: .utf8) ?? "")
                    .replacingOccurrences(of: "\\\"", with: "\"")
                    .replacingOccurrences(of: "\\\\", with: "\\")
                out.append(contentsOf: inner.utf8)
            } else {
                out.append(contentsOf: valueBytes)
            }
            out.append(0x0A)
        }
        return String(bytes: out, encoding: .utf8) ?? ""
    }
}
