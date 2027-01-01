import Foundation

public enum ResultDisplayMode: String, Sendable, Codable, CaseIterable { case textDrawer, inPlace }

public struct PresentationSettings: Sendable, Codable, Equatable {
    public var schemaVersion = 1
    public var defaultDisplay: ResultDisplayMode = .inPlace
    public var overlayMode: OverlayMode = .belowOriginal
    /// Choose the on-image mode from the layout (dense lines → replace, spaced lines → below); `overlayMode` applies when off.
    public var automaticOverlay = true

    public init() {}
    private enum CodingKeys: String, CodingKey { case schemaVersion, defaultDisplay, overlayMode, automaticOverlay }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PresentationSettings()
        schemaVersion = c.value(.schemaVersion, default: d.schemaVersion)
        defaultDisplay = c.value(.defaultDisplay, default: d.defaultDisplay)
        overlayMode = c.value(.overlayMode, default: d.overlayMode)
        automaticOverlay = c.value(.automaticOverlay, default: d.automaticOverlay)
    }
}

public enum PrivacyDetectionProvider: String, Sendable, Codable, CaseIterable, Hashable {
    case followAnalysis, local, openAI, claude, gemini

    public var analysisProvider: AnalysisProvider? {
        switch self {
        case .followAnalysis: nil
        case .local: .local
        case .openAI: .openAI
        case .claude: .claude
        case .gemini: .gemini
        }
    }
}

public struct ResolvedPrivacyModel: Sendable, Equatable {
    public let provider: AnalysisProvider
    public let endpoint: String
    public let model: String
    public let apiMode: OpenAIAPIMode
    public let credential: CredentialRef
    public let locality: EngineLocality
    public let engineID: EngineID
    public let isEndpointValid: Bool

    public init(
        provider: AnalysisProvider, endpoint: String, model: String, apiMode: OpenAIAPIMode,
        credential: CredentialRef, locality: EngineLocality, engineID: EngineID, isEndpointValid: Bool
    ) {
        self.provider = provider
        self.endpoint = endpoint
        self.model = model
        self.apiMode = apiMode
        self.credential = credential
        self.locality = locality
        self.engineID = engineID
        self.isEndpointValid = isEndpointValid
    }
}

public enum PrivacyModelResolver {
    public static func targetProvider(for settings: SettingsSnapshot) -> AnalysisProvider? {
        if let explicit = settings.privacy.enhancedDetectionProvider.analysisProvider {
            return explicit
        }
        let analysis = settings.recognition.analysisProvider
        return analysis.isLanguageModel ? analysis : nil
    }

    public static func resolve(settings: SettingsSnapshot) -> ResolvedPrivacyModel? {
        guard let provider = targetProvider(for: settings),
              let config = settings.recognition.config(for: provider) else { return nil }
        let override = settings.privacy.enhancedDetectionModelOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = override.isEmpty ? config.model.trimmingCharacters(in: .whitespacesAndNewlines) : override
        let endpoint: String
        let locality: EngineLocality
        let isValid: Bool
        if provider == .local {
            locality = .onDevice
            if let normalized = LocalLoopbackEndpoint.validatedURLString(config.endpoint) {
                endpoint = normalized
                isValid = true
            } else {
                endpoint = config.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
                isValid = false
            }
        } else {
            let trimmed = config.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
            endpoint = trimmed
            locality = config.locality
            if let components = URLComponents(string: trimmed),
               let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
               let host = components.host, !host.isEmpty,
               components.user == nil, components.password == nil {
                isValid = true
            } else {
                isValid = false
            }
        }
        return ResolvedPrivacyModel(
            provider: provider, endpoint: endpoint, model: model, apiMode: config.apiMode,
            credential: config.credential, locality: locality, engineID: provider.engineID, isEndpointValid: isValid
        )
    }
}

public struct PrivacySettings: Sendable, Codable, Equatable {
    public var schemaVersion = 1
    public var guardEnabled = true
    public var redactedCategories: Set<SensitiveCategory> = SensitiveCategory.defaultRedacted
    public var confidenceThreshold = 0.8
    public var guardLocalNetwork = false
    /// Whether app name and window title are sent to language-model engines (AI-04).
    public var sendContext = true
    /// Smart mosaic may use a vision model when explicitly enabled (INP-08).
    public var cloudEnhancedDetection = false
    /// Categories detected by smart mosaic (all privacy categories by default).
    public var smartMosaicCategories: Set<SensitiveCategory> = SensitiveCategory.defaultSmartMosaic
    /// Which analysis engine configuration to reuse for enhanced privacy detection.
    public var enhancedDetectionProvider: PrivacyDetectionProvider = .followAnalysis
    /// Optional model name override; empty uses the selected provider's configured model.
    public var enhancedDetectionModelOverride = ""

    public init() {}
    private enum CodingKeys: String, CodingKey {
        case schemaVersion, guardEnabled, redactedCategories, confidenceThreshold, guardLocalNetwork, sendContext, cloudEnhancedDetection
        case smartMosaicCategories, enhancedDetectionProvider, enhancedDetectionModelOverride
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PrivacySettings()
        schemaVersion = c.value(.schemaVersion, default: d.schemaVersion)
        guardEnabled = c.value(.guardEnabled, default: d.guardEnabled)
        redactedCategories = c.value(.redactedCategories, default: d.redactedCategories)
        confidenceThreshold = c.value(.confidenceThreshold, default: d.confidenceThreshold)
        guardLocalNetwork = c.value(.guardLocalNetwork, default: d.guardLocalNetwork)
        sendContext = c.value(.sendContext, default: d.sendContext)
        cloudEnhancedDetection = c.value(.cloudEnhancedDetection, default: d.cloudEnhancedDetection)
        smartMosaicCategories = c.value(.smartMosaicCategories, default: d.smartMosaicCategories)
        enhancedDetectionProvider = c.value(.enhancedDetectionProvider, default: d.enhancedDetectionProvider)
        enhancedDetectionModelOverride = c.value(.enhancedDetectionModelOverride, default: d.enhancedDetectionModelOverride)
    }
}

public enum AIEngineChoice: Sendable, Codable, Equatable, Hashable {
    case automatic
    case engine(EngineID)
}

public struct AISettings: Sendable, Codable, Equatable {
    public var schemaVersion = 1
    public var generationEngine: AIEngineChoice = .automatic
    public var defaultTone: ToneStyle?
    /// Off by default so saved names stay `Screenshot <date> at <time>` (EXP-01) unless the user opts in (AI-07).
    public var autoNaming = false
    public var autoNamingAllowsCloud = false
    public var semanticSearch = true
    public var structuredRecognition = true

    public init() {}
    private enum CodingKeys: String, CodingKey {
        case schemaVersion, generationEngine, defaultTone, autoNaming, autoNamingAllowsCloud, semanticSearch, structuredRecognition
    }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AISettings()
        schemaVersion = c.value(.schemaVersion, default: d.schemaVersion)
        generationEngine = c.value(.generationEngine, default: d.generationEngine)
        defaultTone = c.value(.defaultTone, default: d.defaultTone)
        autoNaming = c.value(.autoNaming, default: d.autoNaming)
        autoNamingAllowsCloud = c.value(.autoNamingAllowsCloud, default: d.autoNamingAllowsCloud)
        semanticSearch = c.value(.semanticSearch, default: d.semanticSearch)
        structuredRecognition = c.value(.structuredRecognition, default: d.structuredRecognition)
    }
}

public struct HistorySettings: Sendable, Codable, Equatable {
    public var schemaVersion = 1
    public var limit = 500

    public init() {}
    public static let limitRange = 50...5000
    private enum CodingKeys: String, CodingKey { case schemaVersion, limit }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = c.value(.schemaVersion, default: 1)
        limit = c.value(.limit, default: 500)
    }
}

public struct ImageHostSettings: Sendable, Codable, Equatable {
    public var schemaVersion = 1
    /// nil disables uploading (the toolbar button stays hidden).
    public var provider: EngineID?
    public var picgoEndpoint = "http://127.0.0.1:36677/upload"
    /// Per-provider non-secret fields: bucket, region, endpoint, accessKeyID, domain, pathPrefix.
    public var fields: [String: [String: String]] = [:]

    public init() {}

    public func field(_ name: String, for provider: EngineID) -> String { fields[provider.raw]?[name] ?? "" }

    /// Where uploads go: PicGo by its endpoint host (loopback by default), the object stores are cloud services.
    public var locality: EngineLocality {
        provider == .hostPicGo ? EngineLocality.classify(host: URL(string: picgoEndpoint)?.host) : .cloud
    }
    public mutating func setField(_ name: String, _ value: String, for provider: EngineID) {
        fields[provider.raw, default: [:]][name] = value
    }

    public static let providers: [EngineID] = [.hostPicGo, .hostOSS, .hostCOS, .hostKodo]

    private enum CodingKeys: String, CodingKey { case schemaVersion, provider, picgoEndpoint, fields }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ImageHostSettings()
        schemaVersion = c.value(.schemaVersion, default: d.schemaVersion)
        provider = c.value(.provider, default: d.provider)
        picgoEndpoint = c.value(.picgoEndpoint, default: d.picgoEndpoint)
        fields = c.value(.fields, default: d.fields)
    }
}

public struct OnboardingSettings: Sendable, Codable, Equatable {
    public var schemaVersion = 1
    public var completed = false
    public var completedVersion: String?

    public init() {}
    private enum CodingKeys: String, CodingKey { case schemaVersion, completed, completedVersion }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = c.value(.schemaVersion, default: 1)
        completed = c.value(.completed, default: false)
        completedVersion = c.value(.completedVersion, default: nil)
    }
}

/// Immutable copy of every segment, for code that runs off the main actor.
public struct SettingsSnapshot: Sendable, Equatable {
    public var general = GeneralSettings()
    public var export = ExportSettings()
    public var shortcuts = ShortcutSettings()
    public var annotationDefaults = AnnotationDefaults()
    public var languages = LanguageSettings()
    public var recognition = RecognitionSettings()
    public var engines = EngineSettings()
    public var prompts = PromptSettings()
    public var presentation = PresentationSettings()
    public var privacy = PrivacySettings()
    public var ai = AISettings()
    public var history = HistorySettings()
    public var imageHost = ImageHostSettings()
    public var onboarding = OnboardingSettings()

    public init() {}
}

/// The single settings owner (SPEC §01 §5). Each segment is an independently observable property.
@MainActor
public protocol SettingsProviding: AnyObject, Sendable {
    var general: GeneralSettings { get set }
    var export: ExportSettings { get set }
    var shortcuts: ShortcutSettings { get set }
    var annotationDefaults: AnnotationDefaults { get set }
    var languages: LanguageSettings { get set }
    var recognition: RecognitionSettings { get set }
    var engines: EngineSettings { get set }
    var prompts: PromptSettings { get set }
    var presentation: PresentationSettings { get set }
    var privacy: PrivacySettings { get set }
    var ai: AISettings { get set }
    var history: HistorySettings { get set }
    var imageHost: ImageHostSettings { get set }
    var onboarding: OnboardingSettings { get set }

    func resetAll()
}

extension SettingsProviding {
    public var snapshot: SettingsSnapshot {
        var s = SettingsSnapshot()
        s.general = general
        s.export = export
        s.shortcuts = shortcuts
        s.annotationDefaults = annotationDefaults
        s.languages = languages
        s.recognition = recognition
        s.engines = engines
        s.prompts = prompts
        s.presentation = presentation
        s.privacy = privacy
        s.ai = ai
        s.history = history
        s.imageHost = imageHost
        s.onboarding = onboarding
        return s
    }
}
