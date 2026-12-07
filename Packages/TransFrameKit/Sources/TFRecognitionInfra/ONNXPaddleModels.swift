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

public enum ONNXPaddleModelSpec {
    public static let detFileName = "PP-OCRv5_mobile_det.onnx"
    public static let recFileName = "PP-OCRv5_mobile_rec.onnx"
    public static let keysFileName = "ppocr_keys_v5.txt"

    public static let detURL = URL(string: "https://huggingface.co/PaddlePaddle/PP-OCRv5_mobile_det_onnx/resolve/main/inference.onnx")!
    public static let recURL = URL(string: "https://huggingface.co/PaddlePaddle/PP-OCRv5_mobile_rec_onnx/resolve/main/inference.onnx")!
    public static let recConfigURL = URL(string: "https://huggingface.co/PaddlePaddle/PP-OCRv5_mobile_rec_onnx/resolve/main/inference.yml")!

    public static let detSHA256 = "a431985659dc921974177a95adcfbb90fd9e51989a5e04d70d0b75f597b6e61d"
    public static let recSHA256 = "da72dc72ca4dc220df0dfde68c1dedc31c58d3e76a25871122e5056227d50092"
    public static let recConfigSHA256 = "5dfeb2777f6d0db8177d8128a8acfcf6e6276dc4ac73ea3bf0dc06d6a5e85d8e"
    public static let keysSHA256 = "d1979e9f794c464c0d2e0b70a7fe14dd978e9dc644c0e71f14158cdf8342af1b"

    public static var requiredFiles: [String] { [detFileName, recFileName, keysFileName] }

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
    private var state: PaddleDownloadState = .idle
    private var inFlightTask: Task<ONNXPaddleModelPaths, any Error>?
    private var progressListeners: [UUID: @Sendable (PaddleDownloadState) -> Void] = [:]

    public init(directory: URL? = nil, fetcher: FileFetcher? = nil) {
        self.directory = directory ?? ONNXPaddleModelSpec.defaultDirectory()
        self.fetcher = fetcher ?? { url in
            let (tempURL, response) = try await URLSession.shared.download(from: url)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw AppError.engine(.unreachable(.paddleLocal))
            }
            return tempURL
        }
    }

    public func currentState() -> PaddleDownloadState {
        state
    }

    public nonisolated func missingModels(in customDirectory: String? = nil, fileManager: FileManager = .default) -> [String] {
        let dir = resolvedDirectory(customDirectory: customDirectory)
        return ONNXPaddleModelSpec.requiredFiles.filter { name in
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
        customDirectory: String? = nil,
        onProgress: @escaping @Sendable (PaddleDownloadState) -> Void
    ) async throws(AppError) -> ONNXPaddleModelPaths {
        if let customDirectory, !customDirectory.isEmpty, missingModels(in: customDirectory).isEmpty {
            let dir = URL(fileURLWithPath: customDirectory, isDirectory: true)
            return ONNXPaddleModelPaths(
                detModelPath: dir.appending(path: ONNXPaddleModelSpec.detFileName).path,
                recModelPath: dir.appending(path: ONNXPaddleModelSpec.recFileName).path,
                keysPath: dir.appending(path: ONNXPaddleModelSpec.keysFileName).path
            )
        }

        if let existing = verifiedDefaultPaths() {
            state = .idle
            onProgress(.idle)
            return existing
        }

        let listenerID = UUID()
        progressListeners[listenerID] = onProgress
        defer { progressListeners.removeValue(forKey: listenerID) }

        onProgress(state)

        let task: Task<ONNXPaddleModelPaths, any Error>
        if let current = inFlightTask {
            task = current
        } else {
            let created = Task { try await self.downloadAllModels() }
            inFlightTask = created
            task = created
        }

        do {
            let paths = try await task.value
            if inFlightTask != nil { inFlightTask = nil }
            return paths
        } catch {
            if inFlightTask != nil { inFlightTask = nil }
            throw AppError.from(error)
        }
    }

    private nonisolated func resolvedDirectory(customDirectory: String?) -> URL {
        if let customDirectory, !customDirectory.isEmpty {
            return URL(fileURLWithPath: customDirectory, isDirectory: true)
        }
        return directory
    }

    private func verifiedDefaultPaths() -> ONNXPaddleModelPaths? {
        let detURL = directory.appending(path: ONNXPaddleModelSpec.detFileName)
        let recURL = directory.appending(path: ONNXPaddleModelSpec.recFileName)
        let keysURL = directory.appending(path: ONNXPaddleModelSpec.keysFileName)
        guard Self.verifyFile(detURL, expectedSHA256: ONNXPaddleModelSpec.detSHA256),
              Self.verifyFile(recURL, expectedSHA256: ONNXPaddleModelSpec.recSHA256),
              Self.verifyFile(keysURL, expectedSHA256: ONNXPaddleModelSpec.keysSHA256) else {
            return nil
        }
        return ONNXPaddleModelPaths(detModelPath: detURL.path, recModelPath: recURL.path, keysPath: keysURL.path)
    }

    private func publish(_ newState: PaddleDownloadState) {
        state = newState
        for listener in progressListeners.values {
            listener(newState)
        }
    }

    private func downloadAllModels() async throws -> ONNXPaddleModelPaths {
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)

            let detURL = directory.appending(path: ONNXPaddleModelSpec.detFileName)
            if !Self.verifyFile(detURL, expectedSHA256: ONNXPaddleModelSpec.detSHA256) {
                publish(.downloading(progress: 0.05, file: ONNXPaddleModelSpec.detFileName))
                let tmp = try await fetcher(ONNXPaddleModelSpec.detURL)
                defer { try? fileManager.removeItem(at: tmp) }
                guard Self.verifyFile(tmp, expectedSHA256: ONNXPaddleModelSpec.detSHA256) else {
                    throw AppError.engine(.invalidResponse(.paddleLocal, detail: "SHA-256 mismatch for \(ONNXPaddleModelSpec.detFileName)"))
                }
                try Self.replaceFile(at: detURL, with: tmp, fileManager: fileManager)
            }

            try Task.checkCancellation()

            let recURL = directory.appending(path: ONNXPaddleModelSpec.recFileName)
            if !Self.verifyFile(recURL, expectedSHA256: ONNXPaddleModelSpec.recSHA256) {
                publish(.downloading(progress: 0.30, file: ONNXPaddleModelSpec.recFileName))
                let tmp = try await fetcher(ONNXPaddleModelSpec.recURL)
                defer { try? fileManager.removeItem(at: tmp) }
                guard Self.verifyFile(tmp, expectedSHA256: ONNXPaddleModelSpec.recSHA256) else {
                    throw AppError.engine(.invalidResponse(.paddleLocal, detail: "SHA-256 mismatch for \(ONNXPaddleModelSpec.recFileName)"))
                }
                try Self.replaceFile(at: recURL, with: tmp, fileManager: fileManager)
            }

            try Task.checkCancellation()

            let keysURL = directory.appending(path: ONNXPaddleModelSpec.keysFileName)
            if !Self.verifyFile(keysURL, expectedSHA256: ONNXPaddleModelSpec.keysSHA256) {
                publish(.downloading(progress: 0.90, file: ONNXPaddleModelSpec.keysFileName))
                let tmp = try await fetcher(ONNXPaddleModelSpec.recConfigURL)
                defer { try? fileManager.removeItem(at: tmp) }
                guard Self.verifyFile(tmp, expectedSHA256: ONNXPaddleModelSpec.recConfigSHA256) else {
                    throw AppError.engine(.invalidResponse(.paddleLocal, detail: "SHA-256 mismatch for rec config"))
                }
                let extracted = try Self.extractKeysFromYAML(at: tmp)
                let tmpKeys = directory.appending(path: "\(ONNXPaddleModelSpec.keysFileName).tmp-\(UUID().uuidString)")
                defer { try? fileManager.removeItem(at: tmpKeys) }
                try extracted.write(to: tmpKeys, atomically: true, encoding: .utf8)
                guard Self.verifyFile(tmpKeys, expectedSHA256: ONNXPaddleModelSpec.keysSHA256) else {
                    throw AppError.engine(.invalidResponse(.paddleLocal, detail: "SHA-256 mismatch for \(ONNXPaddleModelSpec.keysFileName)"))
                }
                try Self.replaceFile(at: keysURL, with: tmpKeys, fileManager: fileManager)
            }

            publish(.idle)
            return ONNXPaddleModelPaths(detModelPath: detURL.path, recModelPath: recURL.path, keysPath: keysURL.path)
        } catch is CancellationError {
            publish(.idle)
            throw AppError.cancelled
        } catch {
            let appError = AppError.from(error)
            publish(.failed(String(describing: appError)))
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
