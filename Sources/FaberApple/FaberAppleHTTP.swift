import Foundation

/// Structured response envelope dispatched to a Faber callback route for `apple:http/request`.
public struct FaberAppleHTTPResponse: Codable, Sendable, Equatable {
    public let id: String
    public let ok: Bool
    public let status: Int
    public let headers: [String: String]
    public let body: String
    public let error: String

    public init(
        id: String,
        ok: Bool,
        status: Int,
        headers: [String: String] = [:],
        body: String = "",
        error: String = ""
    ) {
        self.id = id
        self.ok = ok
        self.status = status
        self.headers = headers
        self.body = body
        self.error = error
    }
}

private final class FaberAppleHTTPManager: @unchecked Sendable {
    private struct Entry {
        let token: UUID
        let task: URLSessionDataTask
    }

    private let lock = NSLock()
    private var inFlight: [String: Entry] = [:]
    private var supersededTokens: Set<UUID> = []
    private var customSession: URLSession?

    func currentSession() -> URLSession {
        lock.lock()
        defer { lock.unlock() }
        return customSession ?? .shared
    }

    func setSession(_ session: URLSession?) {
        lock.lock()
        customSession = session
        lock.unlock()
    }

    func start(
        id: String,
        request: URLRequest,
        callbackRoute: String,
        session overrideSession: URLSession? = nil
    ) -> Bool {
        let token = UUID()
        let session = overrideSession ?? currentSession()

        let task = session.dataTask(with: request) { [weak self] data, response, error in
            guard let self else { return }
            let wasSuperseded = self.finish(id: id, token: token)
            if wasSuperseded {
                return
            }

            let envelope: FaberAppleHTTPResponse
            if let error {
                let isCancelled = (error as? URLError)?.code == .cancelled
                envelope = FaberAppleHTTPResponse(
                    id: id,
                    ok: false,
                    status: 0,
                    headers: [:],
                    body: "",
                    error: isCancelled ? "cancelled" : error.localizedDescription
                )
            } else if let http = response as? HTTPURLResponse {
                var normalizedHeaders: [String: String] = [:]
                for (key, value) in http.allHeaderFields {
                    normalizedHeaders[String(describing: key).lowercased()] = String(describing: value)
                }
                let bodyText = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
                envelope = FaberAppleHTTPResponse(
                    id: id,
                    ok: (200 ..< 300).contains(http.statusCode),
                    status: http.statusCode,
                    headers: normalizedHeaders,
                    body: bodyText,
                    error: ""
                )
            } else {
                let bodyText = data.map { String(decoding: $0, as: UTF8.self) } ?? ""
                envelope = FaberAppleHTTPResponse(
                    id: id,
                    ok: false,
                    status: 0,
                    headers: [:],
                    body: bodyText,
                    error: "non-HTTP response"
                )
            }

            FaberAppleEvents.dispatch(
                route: callbackRoute,
                payload: FaberAppleHTTP.encodeResponse(envelope)
            )
        }

        lock.lock()
        let previous = inFlight.updateValue(Entry(token: token, task: task), forKey: id)
        if let previous {
            supersededTokens.insert(previous.token)
        }
        lock.unlock()

        previous?.task.cancel()
        task.resume()
        return true
    }

    private func finish(id: String, token: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if supersededTokens.remove(token) != nil {
            return true
        }
        if let existing = inFlight[id], existing.token == token {
            inFlight.removeValue(forKey: id)
        }
        return false
    }

    func cancel(id: String) -> Bool {
        lock.lock()
        let existing = inFlight.removeValue(forKey: id)
        lock.unlock()
        guard let existing else { return false }
        existing.task.cancel()
        return true
    }

    func cancelAll() {
        lock.lock()
        let entries = Array(inFlight.values)
        inFlight.removeAll()
        for entry in entries {
            supersededTokens.insert(entry.token)
        }
        lock.unlock()
        for entry in entries {
            entry.task.cancel()
        }
    }
}

/// Cross-Apple asynchronous HTTP client backed by `URLSession` for `apple:http/*` routes.
public enum FaberAppleHTTP {
    private static let manager = FaberAppleHTTPManager()

    /// Override the `URLSession` used by `FaberAppleHTTP` (for custom configuration or `URLProtocol` tests).
    public static func setSession(_ session: URLSession?) {
        manager.setSession(session)
    }

    /// Parse a JSON object string into HTTP request headers.
    /// Empty strings yield `[:]`; malformed or non-object JSON returns `nil`.
    public static func parseHeadersJSON(_ raw: String) -> [String: String]? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return [:]
        }
        guard let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any]
        else {
            return nil
        }
        var headers: [String: String] = [:]
        headers.reserveCapacity(dict.count)
        for (key, value) in dict {
            if value is NSNull {
                continue
            }
            if let str = value as? String {
                headers[key] = str
            } else if let num = value as? NSNumber {
                if CFGetTypeID(num) == CFBooleanGetTypeID() {
                    headers[key] = num.boolValue ? "true" : "false"
                } else {
                    headers[key] = num.stringValue
                }
            } else {
                headers[key] = String(describing: value)
            }
        }
        return headers
    }

    /// Encode a `FaberAppleHTTPResponse` as a deterministic JSON string.
    public static func encodeResponse(_ response: FaberAppleHTTPResponse) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(response),
              let json = String(data: data, encoding: .utf8)
        else {
            return "{}"
        }
        return json
    }

    /// Start an asynchronous HTTP request and deliver a JSON `FaberAppleHTTPResponse` to `callbackRoute`.
    ///
    /// If an in-flight request with the same `id` already exists, the prior task is cancelled cleanly
    /// without invoking its callback.
    @discardableResult
    public static func request(
        id: String,
        method: String = "GET",
        url rawURL: String,
        headersJSON: String = "",
        body: String = "",
        timeoutMs: Int = 30_000,
        callbackRoute: String,
        session: URLSession? = nil
    ) -> Bool {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty,
              let url = URL(string: rawURL),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let headers = parseHeadersJSON(headersJSON)
        else {
            return false
        }

        let normalizedMethod = method.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = normalizedMethod.isEmpty ? "GET" : normalizedMethod
        urlRequest.timeoutInterval = timeoutMs > 0 ? TimeInterval(timeoutMs) / 1000.0 : 30.0
        for (key, value) in headers {
            urlRequest.setValue(value, forHTTPHeaderField: key)
        }
        if !body.isEmpty {
            urlRequest.httpBody = body.data(using: .utf8)
        }

        return manager.start(
            id: trimmedID,
            request: urlRequest,
            callbackRoute: callbackRoute,
            session: session
        )
    }

    /// Cancel an in-flight HTTP request by `id`. Returns `true` if a task was found and cancelled.
    @discardableResult
    public static func cancel(id: String) -> Bool {
        manager.cancel(id: id)
    }

    /// Cancel all in-flight HTTP requests silently (useful in shutdown hooks and tests).
    public static func cancelAll() {
        manager.cancelAll()
    }
}
