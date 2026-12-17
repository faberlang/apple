import Foundation

/// Incoming WebSocket frame payload dispatched to `messageRoute` for `apple:ws/*`.
public struct FaberAppleWSMessage: Codable, Sendable, Equatable {
    public let id: String
    public let text: String

    public init(id: String, text: String) {
        self.id = id
        self.text = text
    }
}

/// Lifecycle transition payload dispatched to `stateRoute` for `apple:ws/*`.
public struct FaberAppleWSStateEvent: Codable, Sendable, Equatable {
    public let id: String
    public let state: String
    public let code: Int
    public let detail: String

    public init(id: String, state: String, code: Int = 0, detail: String = "") {
        self.id = id
        self.state = state
        self.code = code
        self.detail = detail
    }
}

private final class FaberAppleWebSocketManager: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private struct Entry {
        let token: UUID
        var task: URLSessionWebSocketTask?
        var state: String
        let messageRoute: String
        let stateRoute: String
        var terminalDispatched: Bool
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private var taskLookup: [Int: (id: String, token: UUID)] = [:]
    private var sharedSession: URLSession?

    private func session() -> URLSession {
        lock.lock()
        defer { lock.unlock() }
        if let sharedSession {
            return sharedSession
        }
        let created = URLSession(configuration: .default, delegate: self, delegateQueue: nil)
        sharedSession = created
        return created
    }

    func connect(
        id: String,
        request: URLRequest,
        messageRoute: String,
        stateRoute: String
    ) -> Bool {
        let wsSession = session()
        let task = wsSession.webSocketTask(with: request)
        let token = UUID()

        var previousTask: URLSessionWebSocketTask?
        lock.lock()
        if let previous = entries[id], let oldTask = previous.task {
            taskLookup.removeValue(forKey: oldTask.taskIdentifier)
            previousTask = oldTask
        }
        entries[id] = Entry(
            token: token,
            task: task,
            state: "connecting",
            messageRoute: messageRoute,
            stateRoute: stateRoute,
            terminalDispatched: false
        )
        taskLookup[task.taskIdentifier] = (id: id, token: token)
        lock.unlock()

        previousTask?.cancel(with: .goingAway, reason: nil)
        task.resume()
        receiveNext(id: id, token: token, task: task)
        return true
    }

    func send(id: String, text: String) -> Bool {
        lock.lock()
        guard let entry = entries[id],
              let task = entry.task,
              entry.state == "open" || entry.state == "connecting"
        else {
            lock.unlock()
            return false
        }
        let token = entry.token
        let stateRoute = entry.stateRoute
        lock.unlock()

        task.send(.string(text)) { [weak self] error in
            guard let self, let error else { return }
            self.handleError(id: id, token: token, stateRoute: stateRoute, error: error)
        }
        return true
    }

    func ping(id: String) -> Bool {
        lock.lock()
        guard let entry = entries[id],
              let task = entry.task,
              entry.state == "open" || entry.state == "connecting"
        else {
            lock.unlock()
            return false
        }
        let token = entry.token
        let stateRoute = entry.stateRoute
        lock.unlock()

        task.sendPing { [weak self] error in
            guard let self, let error else { return }
            self.handleError(id: id, token: token, stateRoute: stateRoute, error: error)
        }
        return true
    }

    func close(id: String, code: Int, reason: String) -> Bool {
        var taskToClose: URLSessionWebSocketTask?
        var routeToNotify = ""

        lock.lock()
        guard var entry = entries[id] else {
            lock.unlock()
            return false
        }
        let wasActive = entry.task != nil
        if let activeTask = entry.task {
            taskLookup.removeValue(forKey: activeTask.taskIdentifier)
            taskToClose = activeTask
            entry.task = nil
        }
        entry.state = "closed"
        if !entry.terminalDispatched {
            entry.terminalDispatched = true
            routeToNotify = entry.stateRoute
        }
        entries[id] = entry
        lock.unlock()

        if let taskToClose {
            let closeCode = URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .normalClosure
            let reasonData = reason.isEmpty ? nil : reason.data(using: .utf8)
            taskToClose.cancel(with: closeCode, reason: reasonData)
        }

        if !routeToNotify.isEmpty {
            let event = FaberAppleWSStateEvent(id: id, state: "closed", code: code, detail: reason)
            FaberAppleEvents.dispatch(route: routeToNotify, payload: FaberAppleWebSocket.encodeStateEvent(event))
        }
        return wasActive
    }

    func state(id: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        return entries[id]?.state ?? "none"
    }

    func closeAll() {
        lock.lock()
        let activeTasks = entries.values.compactMap(\.task)
        entries.removeAll()
        taskLookup.removeAll()
        lock.unlock()

        for task in activeTasks {
            task.cancel(with: .goingAway, reason: nil)
        }
    }

    private func receiveNext(id: String, token: UUID, task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                let text: String
                switch message {
                case .string(let str):
                    text = str
                case .data(let data):
                    text = String(decoding: data, as: UTF8.self)
                @unknown default:
                    text = ""
                }

                self.lock.lock()
                guard let entry = self.entries[id], entry.token == token, entry.task != nil else {
                    self.lock.unlock()
                    return
                }
                let messageRoute = entry.messageRoute
                self.lock.unlock()

                let payload = FaberAppleWebSocket.encodeMessage(FaberAppleWSMessage(id: id, text: text))
                FaberAppleEvents.dispatch(route: messageRoute, payload: payload)
                self.receiveNext(id: id, token: token, task: task)

            case .failure(let error):
                self.lock.lock()
                let stateRoute = self.entries[id]?.token == token ? (self.entries[id]?.stateRoute ?? "") : ""
                self.lock.unlock()
                self.handleError(id: id, token: token, stateRoute: stateRoute, error: error)
            }
        }
    }

    private func handleError(id: String, token: UUID, stateRoute: String, error: Error) {
        var shouldDispatch = false
        var route = stateRoute

        lock.lock()
        if var entry = entries[id], entry.token == token {
            if let task = entry.task {
                taskLookup.removeValue(forKey: task.taskIdentifier)
                entry.task = nil
            }
            entry.state = "closed"
            if !entry.terminalDispatched {
                entry.terminalDispatched = true
                shouldDispatch = true
                if route.isEmpty {
                    route = entry.stateRoute
                }
            }
            entries[id] = entry
        }
        lock.unlock()

        if shouldDispatch, !route.isEmpty {
            let code = (error as? URLError)?.errorCode ?? 0
            let event = FaberAppleWSStateEvent(
                id: id,
                state: "error",
                code: code,
                detail: error.localizedDescription
            )
            FaberAppleEvents.dispatch(route: route, payload: FaberAppleWebSocket.encodeStateEvent(event))
        }
    }

    // MARK: - URLSessionWebSocketDelegate

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        var route = ""
        var id = ""

        lock.lock()
        if let info = taskLookup[webSocketTask.taskIdentifier],
           var entry = entries[info.id],
           entry.token == info.token
        {
            entry.state = "open"
            entries[info.id] = entry
            route = entry.stateRoute
            id = info.id
        }
        lock.unlock()

        if !id.isEmpty, !route.isEmpty {
            let event = FaberAppleWSStateEvent(
                id: id,
                state: "open",
                code: 0,
                detail: `protocol` ?? ""
            )
            FaberAppleEvents.dispatch(route: route, payload: FaberAppleWebSocket.encodeStateEvent(event))
        }
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        var route = ""
        var id = ""

        lock.lock()
        if let info = taskLookup.removeValue(forKey: webSocketTask.taskIdentifier),
           var entry = entries[info.id],
           entry.token == info.token
        {
            entry.task = nil
            entry.state = "closed"
            if !entry.terminalDispatched {
                entry.terminalDispatched = true
                route = entry.stateRoute
                id = info.id
            }
            entries[info.id] = entry
        }
        lock.unlock()

        if !id.isEmpty, !route.isEmpty {
            let detail = reason.map { String(decoding: $0, as: UTF8.self) } ?? ""
            let event = FaberAppleWSStateEvent(
                id: id,
                state: "closed",
                code: closeCode.rawValue,
                detail: detail
            )
            FaberAppleEvents.dispatch(route: route, payload: FaberAppleWebSocket.encodeStateEvent(event))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        lock.lock()
        let info = taskLookup[task.taskIdentifier]
        let route = info.flatMap { entries[$0.id]?.stateRoute } ?? ""
        lock.unlock()
        guard let info else { return }
        handleError(id: info.id, token: info.token, stateRoute: route, error: error)
    }
}

/// Cross-Apple persistent WebSocket client (`URLSessionWebSocketTask`) backing `apple:ws/*` routes.
public enum FaberAppleWebSocket {
    private static let manager = FaberAppleWebSocketManager()

    /// Encode an incoming WebSocket message payload as deterministic JSON.
    public static func encodeMessage(_ message: FaberAppleWSMessage) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(message),
              let json = String(data: data, encoding: .utf8)
        else {
            return "{}"
        }
        return json
    }

    /// Encode a WebSocket lifecycle state event as deterministic JSON.
    public static func encodeStateEvent(_ event: FaberAppleWSStateEvent) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(event),
              let json = String(data: data, encoding: .utf8)
        else {
            return "{}"
        }
        return json
    }

    /// Open a persistent WebSocket connection identified by `id`.
    /// Replaces any existing connection for `id` cleanly without leaking receive loops.
    @discardableResult
    public static func connect(
        id: String,
        url rawURL: String,
        headersJSON: String = "",
        messageRoute: String,
        stateRoute: String
    ) -> Bool {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty,
              let url = URL(string: rawURL),
              let scheme = url.scheme?.lowercased(),
              scheme == "ws" || scheme == "wss",
              let headers = FaberAppleHTTP.parseHeadersJSON(headersJSON)
        else {
            return false
        }

        var request = URLRequest(url: url)
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        return manager.connect(
            id: trimmedID,
            request: request,
            messageRoute: messageRoute,
            stateRoute: stateRoute
        )
    }

    /// Send a UTF-8 text frame on the connection identified by `id`.
    @discardableResult
    public static func send(id: String, text: String) -> Bool {
        manager.send(id: id, text: text)
    }

    /// Send a WebSocket ping frame on the connection identified by `id`.
    @discardableResult
    public static func ping(id: String) -> Bool {
        manager.ping(id: id)
    }

    /// Close the connection identified by `id` with an optional RFC 6455 close code and reason.
    @discardableResult
    public static func close(id: String, code: Int = 1000, reason: String = "") -> Bool {
        manager.close(id: id, code: code, reason: reason)
    }

    /// Query connection state: `"connecting"`, `"open"`, `"closed"`, or `"none"`.
    public static func state(id: String) -> String {
        manager.state(id: id)
    }

    /// Close and clear all active WebSocket connections (useful in shutdown hooks and tests).
    public static func closeAll() {
        manager.closeAll()
    }
}
