import CoreGraphics
import Foundation
import TFDomain
import TFNetworkInfra

/// Optional VLM-backed privacy detector used only by smart mosaic (ADR-0010 §9).
/// Reuses analysis credentials and strictly enforces loopback-only endpoints for `.local`.
public struct VLMSensitiveContentDetector: EnhancedSensitiveContentDetecting {
    private let transport: any HTTPTransport
    private let secrets: SecretReader

    public init(transport: any HTTPTransport, secrets: @escaping SecretReader) {
        self.transport = transport
        self.secrets = secrets
    }

    public func detect(
        in image: PixelImage, categories: Set<SensitiveCategory>, settings: SettingsSnapshot
    ) async throws(AppError) -> [SensitiveFinding] {
        guard !categories.isEmpty else { return [] }
        guard let resolved = PrivacyModelResolver.resolve(settings: settings),
              resolved.isEndpointValid, !resolved.model.isEmpty else {
            let id = PrivacyModelResolver.targetProvider(for: settings)?.engineID ?? .openAICompatible
            throw .engine(.notConfigured(id))
        }
        guard let jpeg = UploadImage.jpeg(image.cgImage, maxEdge: 1600, quality: 0.85) else {
            throw .recognition(.imageUnreadable)
        }
        let wire: LLMWire = switch resolved.provider {
        case .claude: .anthropic
        case .gemini: .gemini
        default: resolved.apiMode == .responses ? .openAIResponses : .openAIChat
        }
        let secrets = secrets
        let credential = resolved.credential
        let client = LLMClient(
            wire: wire, endpoint: resolved.endpoint, model: resolved.model, engine: resolved.engineID, transport: transport,
            timeout: .seconds(45), authentication: .modelEndpoint(resolved.endpoint)
        ) { () throws(AppError) in
            try await secrets(credential)
        }
        let completion = try await client.complete(
            system: PrivacyVLMPrompt.system(categories: categories),
            messages: [LLMMessage(role: .user, text: PrivacyVLMPrompt.user, image: jpeg)],
            maxTokens: 2048, temperature: 0.1
        )
        return try PrivacyVLMResponseParser.parse(
            completion.text, width: Double(image.cgImage.width), height: Double(image.cgImage.height),
            allowed: categories, engine: resolved.engineID
        )
    }
}

enum PrivacyVLMPrompt {
    static let user = "Find sensitive or private regions in this screenshot and return only the JSON object."

    private static let descriptions: [SensitiveCategory: String] = [
        .apiKey: "apiKey (API keys, access tokens, JWTs, bearer tokens)",
        .paymentCard: "paymentCard (credit or debit card numbers)",
        .nationalID: "nationalID (government ID cards, SSNs, passports)",
        .privateKey: "privateKey (PEM/SSH private key blocks)",
        .password: "password (passwords, passphrases, connection strings with passwords)",
        .email: "email (email addresses)",
        .phone: "phone (phone numbers)",
        .face: "face (human faces or profile avatars)",
        .personalInfo: "personalInfo (names, street addresses, account IDs, chat nicknames, order numbers)",
    ]

    static func system(categories: Set<SensitiveCategory>) -> String {
        let allowed = SensitiveCategory.allCases.filter { categories.contains($0) }.compactMap { descriptions[$0] }.joined(separator: "; ")
        return """
        You are a privacy region detector. Detect only these categories: \(allowed). \
        Return ONLY valid JSON with no extra text: \
        {"findings":[{"category":"apiKey","bbox":[x0,y0,x1,y1],"confidence":0.95}]}. \
        bbox uses a 0-1000 scale relative to the image width and height, origin at the top-left. \
        confidence is a number between 0 and 1. Return {"findings":[]} if nothing sensitive is present.
        """
    }
}

enum PrivacyVLMResponseParser {
    private static let aliases: [String: SensitiveCategory] = [
        "apikey": .apiKey,
        "api_key": .apiKey,
        "token": .apiKey,
        "secret": .apiKey,
        "paymentcard": .paymentCard,
        "payment_card": .paymentCard,
        "creditcard": .paymentCard,
        "credit_card": .paymentCard,
        "bankcard": .paymentCard,
        "bank_card": .paymentCard,
        "nationalid": .nationalID,
        "national_id": .nationalID,
        "idcard": .nationalID,
        "id_card": .nationalID,
        "ssn": .nationalID,
        "privatekey": .privateKey,
        "private_key": .privateKey,
        "password": .password,
        "email": .email,
        "phone": .phone,
        "face": .face,
        "avatar": .face,
        "portrait": .face,
        "personalinfo": .personalInfo,
        "personal_info": .personalInfo,
        "pii": .personalInfo,
        "name": .personalInfo,
        "address": .personalInfo,
        "username": .personalInfo,
    ]

    static func parse(
        _ output: String, width: Double, height: Double, allowed: Set<SensitiveCategory>, engine: EngineID
    ) throws(AppError) -> [SensitiveFinding] {
        guard let object = extractJSONObject(from: output),
              let items = object["findings"] as? [[String: Any]] else {
            throw .engine(.invalidResponse(engine, detail: "invalid privacy output"))
        }
        let imageBounds = CGRect(x: 0, y: 0, width: width, height: height)
        var findings: [SensitiveFinding] = []
        for item in items {
            guard let rawCategory = item["category"] as? String,
                  let category = mapCategory(rawCategory),
                  allowed.contains(category),
                  let bbox = parseBBox(item["bbox"]) else { continue }
            let x0 = min(max(bbox[0], 0), 1000), y0 = min(max(bbox[1], 0), 1000)
            let x1 = min(max(bbox[2], 0), 1000), y1 = min(max(bbox[3], 0), 1000)
            let left = min(x0, x1) / 1000 * width
            let top = min(y0, y1) / 1000 * height
            let boxWidth = abs(x1 - x0) / 1000 * width
            let boxHeight = abs(y1 - y0) / 1000 * height
            guard boxWidth > 0, boxHeight > 0 else { continue }
            let padded = CGRect(x: left, y: top, width: boxWidth, height: boxHeight).insetBy(dx: -2, dy: -2).integral.intersection(imageBounds)
            guard !padded.isNull, padded.width >= 1, padded.height >= 1 else { continue }
            let rawConfidence = (item["confidence"] as? NSNumber)?.doubleValue ?? 0.85
            guard rawConfidence.isFinite else { continue }
            let confidence = min(max(rawConfidence, 0), 1)
            findings.append(SensitiveFinding(category: category, box: FrameRect(padded), confidence: confidence))
        }
        return findings
    }

    private static func mapCategory(_ raw: String) -> SensitiveCategory? {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let exact = SensitiveCategory.allCases.first(where: { $0.rawValue.lowercased() == key }) { return exact }
        return aliases[key]
    }

    private static func parseBBox(_ value: Any?) -> [Double]? {
        guard let numbers = value as? [NSNumber], numbers.count == 4 else { return nil }
        let values = numbers.map(\.doubleValue)
        guard values.allSatisfy(\.isFinite) else { return nil }
        return values
    }

    private static func extractJSONObject(from output: String) -> [String: Any]? {
        var text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```"), let newline = text.firstIndex(of: "\n") {
            let afterFence = text[text.index(after: newline)...]
            if let closing = afterFence.range(of: "```", options: .backwards) {
                text = String(afterFence[..<closing.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        if let data = text.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return json
        }
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { return nil }
        let slice = String(text[start...end])
        guard let data = slice.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}
