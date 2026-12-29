import Foundation
import os
import TFDomain

/// URLSession transport (SPEC §01 §3.2). Maps network failures to `AppError`; cancellation propagates to the request.
public final class URLSessionTransport: StreamingHTTPTransport {
    private let session: URLSession
    private let updateFeedSession: URLSession
    private let logger = Logger(subsystem: "com.transframe.v2", category: "network")

    public init(configuration: URLSessionConfiguration = .ephemeral) {
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        session = URLSession(configuration: configuration, delegate: OriginBoundRedirects(), delegateQueue: nil)
        updateFeedSession = URLSession(
            configuration: configuration,
            delegate: OriginBoundRedirects(allowCrossOriginHTTPS: true),
            delegateQueue: nil
        )
    }

    public func send(_ request: HTTPRequest, engine: EngineID) async throws(AppError) -> HTTPResponse {
        if Task.isCancelled { throw .cancelled }
        guard Endpoint.origin(request.url) != nil else { throw .engine(.notConfigured(engine)) }
        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method.rawValue
        urlRequest.httpBody = request.body
        let seconds = Double(request.timeout.components.seconds) + Double(request.timeout.components.attoseconds) / 1e18
        urlRequest.timeoutInterval = max(seconds, 1)
        for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }
        let start = ContinuousClock.now
        let activeSession = engine == .updateFeed ? updateFeedSession : session
        do {
            let (data, response) = try await activeSession.data(for: urlRequest)
            let http = response as? HTTPURLResponse
            let headers = (http?.allHeaderFields ?? [:]).reduce(into: [String: String]()) { result, pair in
                if let key = pair.key as? String { result[key] = "\(pair.value)" }
            }
            let status = http?.statusCode ?? 0
            logger.info("\(engine.raw, privacy: .public) \(status) \(ContinuousClock.now - start, privacy: .public)")
            return HTTPResponse(status: status, headers: headers, body: data)
        } catch let error as URLError {
            switch error.code {
            case .cancelled: throw .cancelled
            case .timedOut: throw .engine(.timedOut(engine))
            default: throw .engine(.unreachable(engine))
            }
        } catch is CancellationError {
            throw .cancelled
        } catch {
            throw .engine(.unreachable(engine))
        }
    }
    public func events(_ request: HTTPRequest, engine: EngineID) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                guard Endpoint.origin(request.url) != nil else {
                    continuation.finish(throwing: AppError.engine(.notConfigured(engine)))
                    return
                }
                var urlRequest = URLRequest(url: request.url)
                urlRequest.httpMethod = request.method.rawValue
                urlRequest.httpBody = request.body
                let seconds = Double(request.timeout.components.seconds) + Double(request.timeout.components.attoseconds) / 1e18
                urlRequest.timeoutInterval = max(seconds, 1)
                for (name, value) in request.headers { urlRequest.setValue(value, forHTTPHeaderField: name) }
                do {
                    let (bytes, response) = try await session.bytes(for: urlRequest)
                    let http = response as? HTTPURLResponse
                    let status = http?.statusCode ?? 0
                    let headers = (http?.allHeaderFields ?? [:]).reduce(into: [String: String]()) { result, pair in
                        if let key = pair.key as? String { result[key] = "\(pair.value)" }
                    }
                    try HTTPStatusMapping.check(HTTPResponse(status: status, headers: headers, body: Data()), engine: engine)
                    if http?.value(forHTTPHeaderField: "Content-Type")?.lowercased().contains("text/event-stream") != true {
                        var responseText = ""
                        for try await line in bytes.lines {
                            try Task.checkCancellation()
                            responseText += line
                            guard responseText.utf8.count <= 512 * 1024 else {
                                throw AppError.engine(.invalidResponse(engine, detail: "response too large"))
                            }
                        }
                        continuation.yield(responseText)
                        continuation.finish()
                        return
                    }
                    var lines: [String] = []
                    var frameSize = 0
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        if line.isEmpty {
                            if !lines.isEmpty { continuation.yield(lines.joined(separator: "\n")) }
                            lines = []
                            frameSize = 0
                        } else if line.hasPrefix("data:") {
                            let value = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                            frameSize += value.utf8.count
                            guard frameSize <= 256 * 1024 else {
                                throw AppError.engine(.invalidResponse(engine, detail: "SSE frame too large"))
                            }
                            lines.append(value)
                        }
                    }
                    if !lines.isEmpty { continuation.yield(lines.joined(separator: "\n")) }
                    continuation.finish()
                } catch let error as URLError {
                    switch error.code {
                    case .cancelled: continuation.finish(throwing: AppError.cancelled)
                    case .timedOut: continuation.finish(throwing: AppError.engine(.timedOut(engine)))
                    default: continuation.finish(throwing: AppError.engine(.unreachable(engine)))
                    }
                } catch is CancellationError {
                    continuation.finish(throwing: AppError.cancelled)
                } catch {
                    continuation.finish(throwing: AppError.from(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

}

final class OriginBoundRedirects: NSObject, URLSessionTaskDelegate {
    private let allowCrossOriginHTTPS: Bool

    init(allowCrossOriginHTTPS: Bool = false) {
        self.allowCrossOriginHTTPS = allowCrossOriginHTTPS
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        let redirected = Self.redirectRequest(
            from: task.originalRequest?.url,
            to: request,
            allowCrossOriginHTTPS: allowCrossOriginHTTPS
        )
        completionHandler(redirected)
    }

    static func allowsRedirect(from original: URL?, to destination: URL?, allowCrossOriginHTTPS: Bool = false) -> Bool {
        guard let origin = original.flatMap(Endpoint.origin),
              let destination,
              let destOrigin = Endpoint.origin(destination)
        else { return false }
        if origin == destOrigin { return true }
        guard allowCrossOriginHTTPS else { return false }
        return original?.scheme?.lowercased() == "https" && destination.scheme?.lowercased() == "https"
    }

    static func redirectRequest(from original: URL?, to request: URLRequest, allowCrossOriginHTTPS: Bool = false) -> URLRequest? {
        guard allowsRedirect(from: original, to: request.url, allowCrossOriginHTTPS: allowCrossOriginHTTPS) else { return nil }
        guard let originalOrigin = original.flatMap(Endpoint.origin),
              let destOrigin = request.url.flatMap(Endpoint.origin),
              originalOrigin != destOrigin
        else { return request }
        var sanitized = request
        for header in sensitiveHeaders {
            sanitized.setValue(nil, forHTTPHeaderField: header)
        }
        return sanitized
    }

    private static let sensitiveHeaders = [
        "Authorization",
        "Cookie",
        "Proxy-Authorization",
        "x-api-key",
        "api-key",
        "x-goog-api-key",
    ]
}

/// Shared HTTP status mapping (401/403 → auth, 429 → rate limit, 5xx → unreachable, other → invalid response).
public enum HTTPStatusMapping {
    public static func check(_ response: HTTPResponse, engine: EngineID) throws(AppError) {
        guard !response.isSuccess else { return }
        switch response.status {
        case 401, 403: throw .engine(.authenticationFailed(engine))
        case 402: throw .engine(.quotaExceeded(engine))
        case 429:
            let retry = response.header("Retry-After").flatMap(Double.init).map { Duration.seconds($0) }
            if let body = String(data: response.body, encoding: .utf8),
                body.localizedCaseInsensitiveContains("quota") || body.localizedCaseInsensitiveContains("insufficient")
            {
                throw .engine(.quotaExceeded(engine))
            }
            throw .engine(.rateLimited(engine, retryAfter: retry))
        case 404: throw .engine(.invalidResponse(engine, detail: "HTTP 404"))
        case 500...599: throw .engine(.unreachable(engine))
        default: throw .engine(.invalidResponse(engine, detail: "HTTP \(response.status)"))
        }
    }

    public static func json(_ response: HTTPResponse, engine: EngineID) throws(AppError) -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: response.body) as? [String: Any] else {
            throw .engine(.invalidResponse(engine, detail: "not JSON"))
        }
        return object
    }
}

/// Endpoint helpers shared by engines.
public enum Endpoint {
    public static func url(_ base: String, appending path: String) -> URL? {
        let base = base.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: base), let url = components.url, origin(url) != nil else { return nil }
        var current = components.path
        while current.hasSuffix("/") { current.removeLast() }
        if !current.hasSuffix(path) { current += path }
        components.path = current
        return components.url
    }

    static func origin(_ url: URL) -> String? {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(), !host.isEmpty, url.user == nil, url.password == nil else { return nil }
        return "\(scheme)://\(host):\(url.port ?? (scheme == "https" ? 443 : 80))"
    }

    /// Loopback endpoints (local models) do not require keys (TRN-17).
    public static func isLoopback(_ base: String) -> Bool {
        EngineLocality.classify(host: URL(string: base)?.host) == .onDevice
    }
}
