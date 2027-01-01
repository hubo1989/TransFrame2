import CoreGraphics
import Foundation
import ImageIO
import os
import TFDomain
import TFNetworkInfra

public typealias SecretReader = @Sendable (CredentialRef) async throws(AppError) -> String?

// MARK: - Vision language models (OCR-07, OCR-08, OCR-11, AI-01)

struct VLMRecognitionEngine: RecognitionEngine {
    let descriptor: EngineDescriptor
    let client: LLMClient

    func recognize(_ image: PixelImage, hints: [LanguageCode], detail: AnalysisDetail) async throws(AppError) -> RawRecognition {
        guard let jpeg = UploadImage.jpeg(image.cgImage, maxEdge: descriptor.limits.maxImageEdge ?? 2000) else { throw .recognition(.imageUnreadable) }
        let system = detail == .structured ? VLMPrompt.structured : VLMPrompt.lines
        let hint = hints.isEmpty ? "" : " The main language is likely \(hints.map(\.bcp47).joined(separator: ", "))."
        let output = try await client.completeWithContinuation(
            system: system, messages: [LLMMessage(role: .user, text: "Extract the text from this image.\(hint)", image: jpeg)], maxTokens: 8192
        )
        var raw = VLMResponseParser.parse(output, width: Double(image.cgImage.width), height: Double(image.cgImage.height))
        if !VLMResponseParser.isStructuredOutput(output) {
            throw .engine(.invalidResponse(descriptor.id, detail: "invalid OCR output"))
        }
        raw.sent = .image
        return raw
    }
}

enum VLMPrompt {
    static let lines = """
    You are an OCR engine. Return only JSON: {"items":[{"text":"...","bbox":[x0,y0,x1,y1]}]} with one item per visual text line \
    in reading order. bbox uses a 0–1000 scale relative to the image width and height, origin at the top-left. \
    Copy text exactly; do not translate, summarize or add commentary.
    """

    static let structured = """
    You are a document structure OCR engine. Return only JSON: {"items":[{"text":"...","bbox":[x0,y0,x1,y1],\
    "kind":"text|heading|list_item|table_cell|code|formula|handwriting|caption",\
    "table":0,"row":0,"col":0,"rowspan":1,"colspan":1,"header":false,"latex":"...","level":1}]} \
    in reading order. Use one item per paragraph, list item, table cell, code block or formula. bbox is on a 0–1000 scale, origin \
    top-left. For tables give each cell its table index, row and column. For formulas put LaTeX in "latex". Keep code whitespace. \
    Copy text exactly; never translate.
    """
}

/// Parses VLM JSON (tolerating fences) into raw observations in input-image pixels; empty when unparseable.
enum VLMResponseParser {
    static func isStructuredOutput(_ output: String) -> Bool { jsonItems(output) != nil }

    private static func jsonItems(_ output: String) -> [[String: Any]]? {
        var text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```"), let newline = text.firstIndex(of: "\n"), text.hasSuffix("```") {
            text = String(text[text.index(after: newline)...].dropLast(3))
        }
        guard let data = text.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return json["items"] as? [[String: Any]]
    }

    static func parse(_ output: String, width: Double, height: Double) -> RawRecognition {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let items = jsonItems(output) else {
            let structured = text.contains("{") || text.contains("}") || text.contains("[") || text.contains("]") || output.contains("```")
            guard !structured else { return RawRecognition(observations: []) }
            let lines = text.split(separator: "\n")
            let step = height / Double(max(lines.count, 1))
            return RawRecognition(observations: lines.enumerated().map { index, line in
                RawObservation(text: String(line), box: FrameRect(x: 0, y: Double(index) * step, width: width, height: step))
            })
        }
        var blocks: [RawBlock] = []
        var tableBlocks: [Int: Int] = [:]
        var observations: [RawObservation] = []
        for item in items {
            guard let value = item["text"] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            guard let bbox = item["bbox"] as? [Double], bbox.count == 4,
                  bbox.allSatisfy({ $0.isFinite && (0...1000).contains($0) }) else { continue }
            let box = FrameRect(
                x: min(bbox[0], bbox[2]) / 1000 * width, y: min(bbox[1], bbox[3]) / 1000 * height,
                width: abs(bbox[2] - bbox[0]) / 1000 * width, height: abs(bbox[3] - bbox[1]) / 1000 * height
            )
            var kind = SegmentKind.text
            var blockIndex: Int?
            switch item["kind"] as? String {
            case "heading": kind = .heading(level: item["level"] as? Int ?? 1)
            case "list_item": kind = .listItem(level: item["level"] as? Int ?? 1, marker: nil)
            case "code": kind = .code(language: nil)
            case "formula": kind = .formula(latex: item["latex"] as? String)
            case "handwriting": kind = .handwriting
            case "caption": kind = .caption
            case "table_cell":
                let rowSpan = item["rowspan"] as? Int ?? 1
                let columnSpan = item["colspan"] as? Int ?? 1
                let cell = TableCellRef(
                    table: BlockID(), row: item["row"] as? Int ?? 0, column: item["col"] as? Int ?? 0,
                    rowSpan: rowSpan, columnSpan: columnSpan, isHeader: item["header"] as? Bool ?? false
                )
                guard rowSpan > 0, columnSpan > 0, cell.hasValidBounds else { continue }
                let table = item["table"] as? Int ?? 0
                let index = tableBlocks[table] ?? blocks.count
                if index == blocks.count {
                    tableBlocks[table] = index
                    blocks.append(RawBlock(kind: .table(rows: 0, columns: 0), box: box))
                } else {
                    blocks[index].box = blocks[index].box.union(box)
                }
                blockIndex = index
                kind = .tableCell(cell)
            default: break
            }
            observations.append(RawObservation(text: value, box: box, kind: kind, blockIndex: blockIndex, style: SegmentStyleHint(fontSize: box.height * 0.8)))
        }
        // Table dimensions from the cells.
        for (_, index) in tableBlocks {
            let cells = observations.filter { $0.blockIndex == index }.compactMap(\.kind.tableCell)
            blocks[index].kind = .table(rows: (cells.map { $0.row + $0.rowSpan }.max() ?? 0), columns: (cells.map { $0.column + $0.columnSpan }.max() ?? 0))
        }
        return RawRecognition(observations: observations, blocks: blocks)
    }
}

// MARK: - PaddleOCR local (OCR-03, OCR-05, OCR-06, N-17) and cloud (OCR-04)

public struct PaddleInstallationService: PaddleInstallationChecking {
    public static let installCommand = ""
    private let modelStore: ONNXPaddleModelStore

    public init(modelStore: ONNXPaddleModelStore = ONNXPaddleModelStore()) {
        self.modelStore = modelStore
    }

    public func check(executablePath: String?) async -> PaddleInstallation {
        var settings = PaddleSettings()
        settings.executablePath = executablePath
        return await check(settings: settings)
    }

    public func check(settings: PaddleSettings) async -> PaddleInstallation {
        let missing = modelStore.missingModels(profile: .mobile, in: settings.modelDirectory)
        let downloadState = await modelStore.currentState(profile: .mobile)
        let missingServer = modelStore.missingModels(profile: .server, in: settings.modelDirectory)
        let serverDownloadState = await modelStore.currentState(profile: .server)
        return PaddleInstallation(
            isInstalled: true, version: "PP-OCRv5_mobile (ONNX)", executablePath: modelStore.directory.path,
            installCommand: Self.installCommand, mode: settings.mode, missingModels: missing,
            modelInstallCommand: nil, downloadState: downloadState,
            missingServerModels: missingServer, serverDownloadState: serverDownloadState
        )
    }

    public func downloadModels(settings: PaddleSettings, onProgress: @escaping @Sendable (PaddleDownloadState) -> Void) async throws(AppError) {
        _ = try await modelStore.ensureModels(profile: .mobile, customDirectory: settings.modelDirectory, onProgress: onProgress)
    }

    public func downloadServerModels(settings: PaddleSettings, onProgress: @escaping @Sendable (PaddleDownloadState) -> Void) async throws(AppError) {
        _ = try await modelStore.ensureModels(profile: .server, customDirectory: settings.modelDirectory, onProgress: onProgress)
    }
}

enum PaddleLocator {
    static let defaultSystemPaths = ["/opt/homebrew/bin/paddleocr", "/usr/local/bin/paddleocr"]

    static func executable(
        preferred: String?,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        pyenvRoot: String? = ProcessInfo.processInfo.environment["PYENV_ROOT"],
        systemPaths: [String] = defaultSystemPaths,
        fileManager: FileManager = .default
    ) -> String? {
        candidates(
            preferred: preferred, homeDirectory: homeDirectory, pyenvRoot: pyenvRoot,
            systemPaths: systemPaths, fileManager: fileManager
        ).first { fileManager.isExecutableFile(atPath: $0) }
    }

    static func candidates(
        preferred: String?,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        pyenvRoot: String? = ProcessInfo.processInfo.environment["PYENV_ROOT"],
        systemPaths: [String] = defaultSystemPaths,
        fileManager: FileManager = .default
    ) -> [String] {
        var list: [String] = []
        if let preferred, !preferred.isEmpty { list.append(preferred) }
        list += systemPaths + [
            "\(homeDirectory)/.local/bin/paddleocr",
            "\(homeDirectory)/miniconda3/bin/paddleocr", "\(homeDirectory)/anaconda3/bin/paddleocr",
        ]
        list += pyenvCandidates(homeDirectory: homeDirectory, pyenvRoot: pyenvRoot, fileManager: fileManager)
        list += libraryPythonCandidates(homeDirectory: homeDirectory, fileManager: fileManager)
        var seen: Set<String> = []
        return list.filter { seen.insert($0).inserted }
    }

    private static func pyenvCandidates(homeDirectory: String, pyenvRoot: String?, fileManager: FileManager) -> [String] {
        let root = (pyenvRoot?.isEmpty == false ? pyenvRoot : nil) ?? "\(homeDirectory)/.pyenv"
        var list: [String] = []
        if let raw = try? String(contentsOfFile: "\(root)/version", encoding: .utf8) {
            for line in raw.split(whereSeparator: \.isNewline) {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
                list.append("\(root)/versions/\(trimmed)/bin/paddleocr")
            }
        }
        if let entries = try? fileManager.contentsOfDirectory(atPath: "\(root)/versions") {
            for entry in entries.sorted(by: >) where !entry.hasPrefix(".") {
                list.append("\(root)/versions/\(entry)/bin/paddleocr")
            }
        }
        list.append("\(root)/shims/paddleocr")
        return list
    }

    private static func libraryPythonCandidates(homeDirectory: String, fileManager: FileManager) -> [String] {
        let base = "\(homeDirectory)/Library/Python"
        var list: [String] = []
        if let entries = try? fileManager.contentsOfDirectory(atPath: base) {
            for entry in entries.sorted(by: >) where !entry.hasPrefix(".") {
                list.append("\(base)/\(entry)/bin/paddleocr")
            }
        }
        for version in ["3.13", "3.12", "3.11", "3.10", "3.9"] {
            list.append("\(base)/\(version)/bin/paddleocr")
        }
        return list
    }
}

enum PaddleModelLocator {
    static func requiredModelNames(for mode: PaddleMode) -> [String] {
        switch mode {
        case .fast: ["PP-OCRv5_mobile_det", "PP-OCRv5_mobile_rec"]
        case .accurate: ["PP-OCRv5_server_det", "PP-OCRv5_server_rec"]
        }
    }

    static func missingModels(
        for settings: PaddleSettings,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        fileManager: FileManager = .default
    ) -> [String] {
        if settings.mode == .accurate, let models = settings.modelDirectory, !models.isEmpty {
            return ["det", "rec"].filter { !hasModelFiles(at: "\(models)/\($0)", fileManager: fileManager) }
        }
        let officialRoot = "\(homeDirectory)/.paddlex/official_models"
        return requiredModelNames(for: settings.mode).filter {
            !hasModelFiles(at: "\(officialRoot)/\($0)", fileManager: fileManager)
        }
    }

    static func installCommand(for settings: PaddleSettings, executablePath: String?) -> String? {
        if settings.mode == .accurate, let models = settings.modelDirectory, !models.isEmpty {
            return nil
        }
        let bin = (executablePath?.isEmpty == false ? executablePath : nil) ?? "paddleocr"
        let models = requiredModelNames(for: settings.mode)
        return "\(bin) ocr -i <image> --text_detection_model_name \(models[0]) --text_recognition_model_name \(models[1])"
    }

    private static func hasModelFiles(at path: String, fileManager: FileManager) -> Bool {
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { return false }
        let items = (try? fileManager.contentsOfDirectory(atPath: path)) ?? []
        return items.contains { !$0.hasPrefix(".") }
    }
}

struct PaddleLocalEngine: RecognitionEngine {
    let descriptor: EngineDescriptor
    let settings: PaddleSettings
    let homeDirectory: String
    let pyenvRoot: String?
    let systemPaths: [String]

    init(
        descriptor: EngineDescriptor,
        settings: PaddleSettings,
        homeDirectory: String = FileManager.default.homeDirectoryForCurrentUser.path,
        pyenvRoot: String? = ProcessInfo.processInfo.environment["PYENV_ROOT"],
        systemPaths: [String] = PaddleLocator.defaultSystemPaths
    ) {
        self.descriptor = descriptor
        self.settings = settings
        self.homeDirectory = homeDirectory
        self.pyenvRoot = pyenvRoot
        self.systemPaths = systemPaths
    }

    func recognize(_ image: PixelImage, hints: [LanguageCode], detail: AnalysisDetail) async throws(AppError) -> RawRecognition {
        guard let executable = PaddleLocator.executable(
            preferred: settings.executablePath, homeDirectory: homeDirectory, pyenvRoot: pyenvRoot, systemPaths: systemPaths
        ) else {
            throw .engine(.paddleNotInstalled)
        }
        guard PaddleModelLocator.missingModels(for: settings, homeDirectory: homeDirectory).isEmpty else {
            throw .engine(.paddleModelsMissing(settings.mode))
        }
        let directory = FileManager.default.temporaryDirectory.appending(path: "tf2-paddle-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = directory.appending(path: "input.png")
        guard let png = PNG.data(image.cgImage), (try? png.write(to: input)) != nil else { throw .recognition(.imageUnreadable) }
        var arguments = ["ocr", "-i", input.path, "--save_path", directory.path, "--use_doc_orientation_classify", "False", "--use_doc_unwarping", "False"]
        if settings.mode == .fast {
            arguments += ["--text_detection_model_name", "PP-OCRv5_mobile_det", "--text_recognition_model_name", "PP-OCRv5_mobile_rec"]
        } else if let models = settings.modelDirectory, !models.isEmpty {
            arguments += ["--text_detection_model_dir", "\(models)/det", "--text_recognition_model_dir", "\(models)/rec"]
        }
        let result: ProcessRunner.Output
        do {
            result = try await ProcessRunner.run(executable, arguments, timeout: descriptor.limits.timeout)
        } catch let error as AppError {
            throw error
        } catch is CancellationError {
            throw .cancelled
        } catch {
            throw .engine(.invalidResponse(descriptor.id, detail: "paddleocr failed"))
        }
        guard result.status == 0 else { throw .engine(.invalidResponse(descriptor.id, detail: "exit \(result.status)")) }
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        guard let json = files.first(where: { $0.pathExtension == "json" }), let data = try? Data(contentsOf: json),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw .engine(.invalidResponse(descriptor.id, detail: "no result file"))
        }
        return PaddleResultParser.parse(object["res"] as? [String: Any] ?? object)
    }
}

struct PaddleCloudEngine: RecognitionEngine {
    let descriptor: EngineDescriptor
    let endpoint: String
    let transport: any HTTPTransport
    let token: @Sendable () async throws(AppError) -> String?

    func recognize(_ image: PixelImage, hints: [LanguageCode], detail: AnalysisDetail) async throws(AppError) -> RawRecognition {
        guard let url = URL(string: endpoint), !endpoint.isEmpty, let token = try await token(), !token.isEmpty else {
            throw .engine(.notConfigured(descriptor.id))
        }
        guard let jpeg = UploadImage.jpeg(image.cgImage, maxEdge: 4000) else { throw .recognition(.imageUnreadable) }
        let body: [String: Any] = ["file": jpeg.base64EncodedString(), "fileType": 1, "useDocOrientationClassify": false, "useDocUnwarping": false]
        let request = HTTPRequest(
            url: url, method: .post, headers: ["Content-Type": "application/json", "Authorization": "token \(token)"],
            body: try? JSONSerialization.data(withJSONObject: body), timeout: descriptor.limits.timeout
        )
        let response = try await transport.send(request, engine: descriptor.id)
        try HTTPStatusMapping.check(response, engine: descriptor.id)
        let json = try HTTPStatusMapping.json(response, engine: descriptor.id)
        if let code = json["errorCode"] as? Int, code != 0 {
            throw .engine(.invalidResponse(descriptor.id, detail: "PaddleOCR error \(code)"))
        }
        guard let output = json["result"] as? [String: Any],
              let results = output["ocrResults"] as? [[String: Any]] else {
            throw .engine(.invalidResponse(descriptor.id, detail: "missing OCR results"))
        }
        var merged = RawRecognition(observations: [])
        for result in results {
            merged.observations += PaddleResultParser.parse(result["prunedResult"] as? [String: Any] ?? result).observations
        }
        merged.sent = .image
        return merged
    }
}

enum PaddleResultParser {
    static func parse(_ object: [String: Any]) -> RawRecognition {
        let texts = object["rec_texts"] as? [String] ?? []
        let scores = object["rec_scores"] as? [Double] ?? []
        let boxes = (object["rec_boxes"] as? [[Double]]) ?? (object["rec_boxes"] as? [[Int]])?.map { $0.map(Double.init) } ?? []
        let polys = (object["rec_polys"] as? [[[Double]]]) ?? (object["rec_polys"] as? [[[Int]]])?.map { $0.map { $0.map(Double.init) } } ?? []
        var observations: [RawObservation] = []
        for (index, text) in texts.enumerated() where !text.isEmpty {
            var box = FrameRect.zero
            if index < boxes.count, boxes[index].count == 4 {
                let b = boxes[index]
                box = FrameRect(x: b[0], y: b[1], width: b[2] - b[0], height: b[3] - b[1])
            } else if index < polys.count {
                let xs = polys[index].compactMap(\.first), ys = polys[index].compactMap { $0.count > 1 ? $0[1] : nil }
                box = FrameRect(x: xs.min() ?? 0, y: ys.min() ?? 0, width: (xs.max() ?? 0) - (xs.min() ?? 0), height: (ys.max() ?? 0) - (ys.min() ?? 0))
            }
            observations.append(
                RawObservation(
                    text: text, box: box, confidence: index < scores.count ? scores[index] : nil, style: SegmentStyleHint(fontSize: box.height * 0.8))
            )
        }
        return RawRecognition(observations: observations)
    }
}

/// Runs a subprocess; cancelling the task terminates it (N-17).
enum ProcessRunner {
    struct Output: Sendable {
        let status: Int32
        let stdout: String
    }

    static func run(_ executable: String, _ arguments: [String], timeout: Duration) async throws -> Output {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let pyenvRoot = environment["PYENV_ROOT"].flatMap { $0.isEmpty ? nil : $0 } ?? "\(home)/.pyenv"
        let prefixPath = "/opt/homebrew/bin:/usr/local/bin:\(pyenvRoot)/bin:\(pyenvRoot)/shims:/usr/bin:/bin"
        environment["PATH"] = prefixPath + ":" + (environment["PATH"] ?? "")
        environment["PADDLE_PDX_DISABLE_MODEL_SOURCE_CHECK"] = "True"
        process.environment = environment
        let directory = FileManager.default.temporaryDirectory.appending(path: "tf2-process-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let output = directory.appending(path: "stdout")
        try Data().write(to: output)
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        process.standardOutput = handle
        process.standardError = FileHandle.nullDevice
        let lifetime = ProcessLifetime(process)
        return try await withThrowingTaskGroup(of: Output.self) { group in
            group.addTask {
                let status = try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { continuation in lifetime.launch(continuation) }
                } onCancel: {
                    lifetime.cancel()
                }
                try Task.checkCancellation()
                let bytes = try Data(contentsOf: output)
                let stdout = String(bytes: bytes, encoding: .utf8) ?? ""
                return Output(status: status, stdout: stdout)
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw AppError.engine(.timedOut(.paddleLocal))
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw AppError.cancelled }
            try Task.checkCancellation()
            return result
        }
    }
}

/// Serializes launch with cancellation; only the termination callback completes a running process.
private final class ProcessLifetime: Sendable {
    private let process: Process
    private let cancelled = OSAllocatedUnfairLock(initialState: false)

    init(_ process: Process) { self.process = process }

    func launch(_ continuation: CheckedContinuation<Int32, any Error>) {
        cancelled.withLock { cancelled in
            guard !cancelled else {
                continuation.resume(throwing: CancellationError())
                return
            }
            process.terminationHandler = { process in continuation.resume(returning: process.terminationStatus) }
            do {
                try process.run()
            } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
    }

    func cancel() {
        let running = cancelled.withLock { cancelled in
            cancelled = true
            guard process.isRunning else { return false }
            process.terminate()
            return true
        }
        if running {
            Task { [process] in
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
        }
    }
}

enum PNG {
    static func data(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}

// MARK: - Factory

public struct RecognitionEngineFactory: RecognitionEngineProviding {
    private let transport: any HTTPTransport
    private let secrets: SecretReader
    private let os: OSVersion
    private let preparation: VisionTextPreparation
    private let paddleModelStore: ONNXPaddleModelStore
    private let onnxPaddleRuntime: ONNXPaddleRuntime

    public init(transport: any HTTPTransport, secrets: @escaping SecretReader, os: OSVersion = .current,
                preparation: VisionTextPreparation = VisionTextPreparation(),
                paddleModelStore: ONNXPaddleModelStore = ONNXPaddleModelStore(),
                onnxPaddleRuntime: ONNXPaddleRuntime = ONNXPaddleRuntime()) {
        self.transport = transport
        self.secrets = secrets
        self.os = os
        self.preparation = preparation
        self.paddleModelStore = paddleModelStore
        self.onnxPaddleRuntime = onnxPaddleRuntime
    }

    public func descriptors(for settings: SettingsSnapshot) -> [EngineDescriptor] {
        [EngineID.visionText, .visionDocument, .paddleLocal, .paddleCloud].map { descriptor($0, settings: settings) }
    }

    func descriptor(_ id: EngineID, settings: SettingsSnapshot, provider: AnalysisProvider? = nil) -> EngineDescriptor {
        switch id {
        case .visionText:
            return EngineDescriptor(id: id, roles: [.recognition], name: .localized("engine.name.vision.text"), locality: .onDevice,
                capabilities: [.boundingBoxes, .confidence], limits: EngineLimits(timeout: .seconds(30), maxConcurrent: 2), probe: .alwaysAvailable,
                configDigest: "vision.accurate")
        case .visionDocument:
            return EngineDescriptor(id: id, roles: [.recognition], name: .localized("engine.name.vision.document"), locality: .onDevice,
                                    capabilities: [.boundingBoxes, .structure], requirements: EngineRequirements(minimumOS: OSVersion(26)),
                                    limits: EngineLimits(timeout: .seconds(45), maxConcurrent: 1), probe: .alwaysAvailable, configDigest: "vision.document")
        case .paddleLocal:
            return EngineDescriptor(id: id, roles: [.recognition], name: .localized("engine.name.paddle.local"), locality: .onDevice,
                                    capabilities: [.boundingBoxes, .confidence], requirements: EngineRequirements(needsModelAssets: true),
                limits: EngineLimits(timeout: .seconds(120), maxConcurrent: 1), probe: .none,
                configDigest: "paddle.\(settings.recognition.paddle.mode.rawValue)")
        case .paddleCloud:
            let host = URL(string: settings.recognition.paddle.cloudEndpoint)?.host
            return EngineDescriptor(id: id, roles: [.recognition], name: .localized("engine.name.paddle.cloud"), locality: EngineLocality.classify(host: host),
                                    capabilities: [.boundingBoxes, .confidence], requirements: EngineRequirements(needsCredential: true, needsEndpoint: true),
                limits: EngineLimits(timeout: .seconds(60), maxImageEdge: 4000), billing: .metered, probe: .none,
                configDigest: "paddle.cloud|\(host ?? "")")
        default:
            let provider = provider ?? .openAI
            let config = settings.recognition.config(for: provider)
            let isLocal = provider == .local
            let normalizedLocal = isLocal ? config.flatMap { LocalLoopbackEndpoint.validatedURLString($0.endpoint) } : nil
            let locality: EngineLocality = isLocal ? .onDevice : (config?.locality ?? .cloud)
            let endpointDigest = isLocal ? (normalizedLocal ?? "invalid") : (config?.host ?? "")
            return EngineDescriptor(
                id: id, roles: [.recognition, .textGeneration], name: .localized("engine.name.\(id.raw)"), locality: locality,
                capabilities: [.boundingBoxes, .structure, .imageInput],
                requirements: EngineRequirements(needsCredential: locality != .onDevice, needsEndpoint: true),
                limits: EngineLimits(timeout: .seconds(120), maxImageEdge: 2000), billing: locality == .onDevice ? .free : .metered, probe: .freeEndpoint,
                configDigest: "vlm|\(provider.rawValue)|\(endpointDigest)|\(config?.model ?? "")|\(config?.apiMode.rawValue ?? "")"
            )
        }
    }

    public func engine(_ id: EngineID, settings: SettingsSnapshot) -> (any RecognitionEngine)? {
        let descriptor = descriptor(id, settings: settings)
        guard descriptor.requirements.isSupported(on: os) else { return nil }
        let secrets = secrets
        switch id {
        case .visionText: return VisionTextEngine(descriptor: descriptor, preparation: preparation)
        case .visionDocument: return VisionDocumentEngine(descriptor: descriptor)
        case .paddleLocal:
            return ONNXPaddleEngine(
                descriptor: descriptor,
                modelStore: paddleModelStore,
                runtime: onnxPaddleRuntime,
                customModelDirectory: settings.recognition.paddle.modelDirectory
            )
        case .paddleCloud:
            let credential = settings.recognition.paddle.cloudCredential
            return PaddleCloudEngine(descriptor: descriptor, endpoint: settings.recognition.paddle.cloudEndpoint, transport: transport) { () throws(AppError) in
                try await secrets(credential)
            }
        default: return nil
        }
    }

    public func analysisEngine(_ provider: AnalysisProvider, settings: SettingsSnapshot) -> (any RecognitionEngine)? {
        switch provider {
        case .vision: return engine(.visionText, settings: settings)
        case .visionDocument: return engine(.visionDocument, settings: settings)
        case .paddle: return engine(.paddleLocal, settings: settings)
        case .openAI, .claude, .gemini, .local:
            guard let config = settings.recognition.config(for: provider) else { return nil }
            let endpoint: String
            if provider == .local {
                guard let normalized = LocalLoopbackEndpoint.validatedURLString(config.endpoint) else { return nil }
                endpoint = normalized
            } else {
                endpoint = config.endpoint
            }
            let id = provider.engineID
            let wire: LLMWire =
                provider == .claude ? .anthropic : (provider == .gemini ? .gemini : (config.apiMode == .responses ? .openAIResponses : .openAIChat))
            let secrets = secrets
            let credential = config.credential
            let client = LLMClient(
                wire: wire, endpoint: endpoint, model: config.model, engine: id, transport: transport,
                authentication: .modelEndpoint(endpoint)
            ) { () throws(AppError) in
                try await secrets(credential)
            }
            return VLMRecognitionEngine(descriptor: descriptor(id, settings: settings, provider: provider), client: client)
        }
    }
}
