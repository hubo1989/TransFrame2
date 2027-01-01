import Foundation
import TFDomain
import TFNetworkInfra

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
