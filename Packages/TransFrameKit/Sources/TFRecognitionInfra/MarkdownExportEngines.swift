import CoreGraphics
import Foundation
import TFDomain
import TFNetworkInfra

/// Local high-accuracy `PP-OCRv5_server` ONNX + geometric Markdown reconstruction engine.
public struct LocalONNXMarkdownExportEngine: MarkdownExportEngine {
    public let kind: MarkdownExportEngineKind = .localServer
    private let modelStore: ONNXPaddleModelStore
    private let runtime: ONNXPaddleRuntime

    public init(modelStore: ONNXPaddleModelStore, runtime: ONNXPaddleRuntime) {
        self.modelStore = modelStore
        self.runtime = runtime
    }

    public func exportMarkdown(
        image: PixelImage,
        hints: [LanguageCode],
        settings: SettingsSnapshot,
        onProgress: @escaping @Sendable (Double, String?) -> Void
    ) async throws(AppError) -> MarkdownExportResult {
        let start = ContinuousClock.now
        let paths = try await modelStore.ensureModels(
            profile: .server,
            customDirectory: settings.recognition.paddle.modelDirectory
        ) { state in
            switch state {
            case .downloading(let progress, let file):
                onProgress(min(0.5, progress * 0.5), file)
            case .idle, .failed:
                break
            }
        }
        onProgress(0.55, nil)
        let raw = try await runtime.recognize(image.cgImage, paths: paths)
        onProgress(0.90, nil)
        let markdown = GeometricMarkdownBuilder.build(from: raw)
        onProgress(1.0, nil)
        return MarkdownExportResult(
            markdown: markdown,
            engineID: .paddleLocal,
            engineName: "PP-OCRv5_server (ONNX)",
            duration: ContinuousClock.now - start,
            usedCloud: false
        )
    }
}

/// Cloud multimodal VLM Markdown export engine, reusing existing `RecognitionSettings.analysisConfigs`.
public struct CloudVLMMarkdownExportEngine: MarkdownExportEngine {
    public let kind: MarkdownExportEngineKind = .cloudVLM
    private let transport: any HTTPTransport
    private let secrets: SecretReader

    public init(transport: any HTTPTransport, secrets: @escaping SecretReader) {
        self.transport = transport
        self.secrets = secrets
    }

    public func exportMarkdown(
        image: PixelImage,
        hints: [LanguageCode],
        settings: SettingsSnapshot,
        onProgress: @escaping @Sendable (Double, String?) -> Void
    ) async throws(AppError) -> MarkdownExportResult {
        let start = ContinuousClock.now
        let provider = Self.resolvedProvider(from: settings.recognition)
        guard let config = settings.recognition.config(for: provider),
              !config.endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !config.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let wire = Self.wire(for: provider, apiMode: config.apiMode) else {
            throw .engine(.notConfigured(provider.engineID))
        }
        let apiKey = try await secrets(config.credential) ?? ""
        if config.locality != .onDevice, apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw .engine(.notConfigured(provider.engineID))
        }
        guard let jpeg = UploadImage.jpeg(image.cgImage, maxEdge: 2400) else {
            throw .recognition(.imageUnreadable)
        }
        onProgress(0.25, config.model)
        let secrets = self.secrets
        let credential = config.credential
        let client = LLMClient(
            wire: wire,
            endpoint: config.endpoint,
            model: config.model,
            engine: provider.engineID,
            transport: transport,
            authentication: .modelEndpoint(config.endpoint)
        ) { () throws(AppError) in
            try await secrets(credential)
        }
        let hintText = hints.isEmpty ? "" : " Primary language(s): \(hints.map(\.bcp47).joined(separator: ", "))."
        let system = """
        You are a document-to-Markdown transcription engine. Convert the image into clean, accurate GitHub-Flavored Markdown.
        Preserve multi-column reading order (left column top-to-bottom, then right column), heading hierarchy (# / ## / ###), \
        bullet/numbered lists, fenced code blocks (with language tag when obvious), and tables as Markdown tables. \
        Output only the Markdown content without wrapping commentary.\(hintText)
        """
        let output = try await client.completeWithContinuation(
            system: system,
            messages: [LLMMessage(role: .user, text: "Convert this document image to Markdown.", image: jpeg)],
            maxTokens: 8192
        )
        onProgress(1.0, config.model)
        let cleaned = Self.stripOuterMarkdownFence(output)
        return MarkdownExportResult(
            markdown: cleaned,
            engineID: provider.engineID,
            engineName: "\(provider.rawValue.uppercased()) (\(config.model))",
            duration: ContinuousClock.now - start,
            usedCloud: config.locality != .onDevice
        )
    }

    public static func resolvedProvider(from recognition: RecognitionSettings) -> AnalysisProvider {
        if recognition.markdownVLMProvider.isLanguageModel {
            return recognition.markdownVLMProvider
        }
        if recognition.analysisProvider.isLanguageModel {
            return recognition.analysisProvider
        }
        return .openAI
    }

    private static func wire(for provider: AnalysisProvider, apiMode: OpenAIAPIMode) -> LLMWire? {
        switch provider {
        case .openAI, .local:
            apiMode == .responses ? .openAIResponses : .openAIChat
        case .claude:
            .anthropic
        case .gemini:
            .gemini
        case .vision, .visionDocument, .paddle:
            nil
        }
    }

    static func stripOuterMarkdownFence(_ text: String) -> String {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("```markdown") || trimmed.hasPrefix("```md") {
            if let newline = trimmed.firstIndex(of: "\n"), trimmed.hasSuffix("```") {
                trimmed = String(trimmed[trimmed.index(after: newline)...].dropLast(3))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return trimmed
    }
}

public struct MarkdownExportEngineFactory: MarkdownExportEngineProviding {
    private let modelStore: ONNXPaddleModelStore
    private let serverRuntime: ONNXPaddleRuntime
    private let transport: any HTTPTransport
    private let secrets: SecretReader

    public init(
        modelStore: ONNXPaddleModelStore,
        serverRuntime: ONNXPaddleRuntime = ONNXPaddleRuntime(),
        transport: any HTTPTransport,
        secrets: @escaping SecretReader
    ) {
        self.modelStore = modelStore
        self.serverRuntime = serverRuntime
        self.transport = transport
        self.secrets = secrets
    }

    public func engine(for kind: MarkdownExportEngineKind, settings: SettingsSnapshot) -> (any MarkdownExportEngine)? {
        switch kind {
        case .localServer:
            LocalONNXMarkdownExportEngine(modelStore: modelStore, runtime: serverRuntime)
        case .cloudVLM:
            CloudVLMMarkdownExportEngine(transport: transport, secrets: secrets)
        }
    }

    public func isLocalServerModelAvailable(customDirectory: String?) -> Bool {
        modelStore.missingModels(profile: .server, in: customDirectory).isEmpty && modelStore.isRuntimeInstalled()
    }
}
