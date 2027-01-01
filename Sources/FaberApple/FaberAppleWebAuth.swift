import Foundation
#if os(iOS)
import AuthenticationServices
import UIKit
#endif

/// Synchronous acceptance or rejection result returned by `apple:ios/web_auth/start`.
public enum FaberAppleWebAuthResult: Equatable, Sendable {
    case accepted
    case rejected(String)

    public var wireValue: String {
        switch self {
        case .accepted:
            return "accepted"
        case .rejected(let reason):
            return "rejected\n\(reason)"
        }
    }

    /// Parse a canonical wire value produced by `apple:ios/web_auth/start`.
    /// Returns `nil` for empty, malformed, or ambiguous strings.
    public static func parse(_ raw: String) -> FaberAppleWebAuthResult? {
        if raw == "accepted" {
            return .accepted
        }
        let prefix = "rejected\n"
        if raw.hasPrefix(prefix) {
            let reason = String(raw.dropFirst(prefix.count))
            guard !reason.isEmpty else { return nil }
            return .rejected(reason)
        }
        return nil
    }
}

/// Synchronous result returned by `apple:ios/web_auth/cancel`.
public enum FaberAppleWebAuthCancelResult: Equatable, Sendable {
    case cancelled
    case notFound
    case invalidID
    case unsupported
    case hostUnavailable

    public var wireValue: String {
        switch self {
        case .cancelled:
            return "cancelled"
        case .notFound:
            return "not_found"
        case .invalidID:
            return "invalid_id"
        case .unsupported:
            return "unsupported"
        case .hostUnavailable:
            return "host_unavailable"
        }
    }

    /// Parse a canonical wire value produced by `apple:ios/web_auth/cancel`.
    public static func parse(_ raw: String) -> FaberAppleWebAuthCancelResult? {
        switch raw {
        case "cancelled":
            return .cancelled
        case "not_found":
            return .notFound
        case "invalid_id":
            return .invalidID
        case "unsupported":
            return .unsupported
        case "host_unavailable":
            return .hostUnavailable
        default:
            return nil
        }
    }
}

/// Terminal completion payload dispatched to `callbackRoute` for an accepted
/// `apple:ios/web_auth/start` request.
public struct FaberAppleWebAuthEvent: Codable, Sendable, Equatable {
    public let id: String
    public let sceneID: String
    /// One of `"completed"`, `"cancelled"`, `"unavailable"`, or `"error"`.
    public let outcome: String
    /// Validated callback URL on `"completed"`; always `""` on all other outcomes.
    public let callbackURL: String
    /// Machine-readable reason code (never contains sensitive URLs or query parameters).
    public let reason: String
    /// Sanitized error code (never contains URLs, query parameters, or fragments).
    public let error: String

    enum CodingKeys: String, CodingKey {
        case id
        case sceneID = "scene_id"
        case outcome
        case callbackURL = "callback_url"
        case reason
        case error
    }

    public init(
        id: String,
        sceneID: String,
        outcome: String,
        callbackURL: String = "",
        reason: String = "",
        error: String = ""
    ) {
        self.id = id
        self.sceneID = sceneID
        self.outcome = outcome
        self.callbackURL = callbackURL
        self.reason = reason
        self.error = error
    }
}

/// Parsed and validated callback destination accepted by an authentication session.
enum FaberAppleWebAuthDestination: Equatable, Sendable {
    /// Custom URL scheme with optional host and path constraints (e.g. `"myapp"` or `"myapp://auth/callback"`).
    case customScheme(scheme: String, expectedHost: String?, expectedPath: String?)
    /// HTTPS callback destination requiring matching host and path (e.g. `"https://auth.example.com/callback"`).
    case https(host: String, path: String)

    private static let forbiddenCustomSchemes: Set<String> = [
        "http", "https", "file", "javascript", "data", "about", "blob", "ws", "wss",
    ]

    static func parse(_ raw: String) -> FaberAppleWebAuthDestination? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return nil
        }
        guard !trimmed.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }) else {
            return nil
        }

        if trimmed.contains("://") || trimmed.contains(":") {
            guard let components = URLComponents(string: trimmed),
                  let rawScheme = components.scheme?.lowercased(),
                  isValidScheme(rawScheme)
            else {
                return nil
            }
            // Reject credentials, query strings, and fragments in the declared callback destination.
            guard components.user == nil,
                  components.password == nil,
                  components.query == nil,
                  components.fragment == nil
            else {
                return nil
            }

            if rawScheme == "https" {
                guard let host = components.host?.lowercased(), !host.isEmpty else {
                    return nil
                }
                let path = components.path.isEmpty ? "/" : components.path
                guard path.hasPrefix("/") else {
                    return nil
                }
                return .https(host: host, path: path)
            }

            guard !forbiddenCustomSchemes.contains(rawScheme) else {
                return nil
            }

            let host = components.host.flatMap { $0.isEmpty ? nil : $0.lowercased() }
            let path: String?
            if components.path.isEmpty {
                // When a custom URL specifies an explicit host without a path (e.g. "myapp://callback"),
                // pin path to "" (allowing "/" equivalently) so "myapp://callback/other" is rejected.
                path = host != nil ? "" : nil
            } else {
                path = components.path
            }
            return .customScheme(scheme: rawScheme, expectedHost: host, expectedPath: path)
        }

        let lowered = trimmed.lowercased()
        guard isValidScheme(lowered), !forbiddenCustomSchemes.contains(lowered) else {
            return nil
        }
        return .customScheme(scheme: lowered, expectedHost: nil, expectedPath: nil)
    }

    func matches(_ url: URL) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased()
        else {
            return false
        }

        switch self {
        case .customScheme(let expectedScheme, let expectedHost, let expectedPath):
            guard scheme == expectedScheme else {
                return false
            }
            if let expectedHost {
                guard components.host?.lowercased() == expectedHost else {
                    return false
                }
            }
            if let expectedPath {
                if expectedPath.isEmpty || expectedPath == "/" {
                    guard components.path.isEmpty || components.path == "/" else {
                        return false
                    }
                } else {
                    guard components.path == expectedPath else {
                        return false
                    }
                }
            }
            return true
        case .https(let expectedHost, let expectedPath):
            guard scheme == "https" else {
                return false
            }
            guard components.host?.lowercased() == expectedHost else {
                return false
            }
            let actualPath = components.path.isEmpty ? "/" : components.path
            return actualPath == expectedPath
        }
    }

    private static func isValidScheme(_ scheme: String) -> Bool {
        guard let first = scheme.unicodeScalars.first else { return false }
        let isASCIIAlpha = (first.value >= 65 && first.value <= 90) || (first.value >= 97 && first.value <= 122)
        guard isASCIIAlpha else { return false }
        return scheme.unicodeScalars.allSatisfy { scalar in
            let v = scalar.value
            return (v >= 65 && v <= 90)
                || (v >= 97 && v <= 122)
                || (v >= 48 && v <= 57)
                || v == 43 // +
                || v == 45 // -
                || v == 46 // .
        }
    }
}

struct FaberAppleWebAuthValidatedInput: Sendable {
    let id: String
    let sceneID: String
    let url: URL
    let callbackDestination: FaberAppleWebAuthDestination
    let prefersEphemeral: Bool
    let callbackRoute: String
}

enum FaberAppleWebAuthValidationResult: Sendable {
    case valid(FaberAppleWebAuthValidatedInput)
    case rejected(String)
}

/// Sanitized terminal error classification that never includes URLs, queries, or fragments.
enum FaberAppleWebAuthErrorKind: Equatable, Sendable {
    case userCancelled
    case presentationContextNotProvided
    case presentationContextInvalid
    case sessionError(domain: String, code: Int)

    static func sanitizeDomain(_ domain: String) -> String {
        let cleaned = String(domain.unicodeScalars.compactMap { scalar -> Character? in
            let v = scalar.value
            let allowed = (v >= 65 && v <= 90)
                || (v >= 97 && v <= 122)
                || (v >= 48 && v <= 57)
                || v == 46 // .
                || v == 95 // _
                || v == 45 // -
            return allowed ? Character(scalar) : nil
        })
        guard !cleaned.isEmpty else { return "unknown" }
        return String(cleaned.prefix(64))
    }

    static func fromNSError(_ error: NSError) -> FaberAppleWebAuthErrorKind {
        #if os(iOS)
        if error.domain == ASWebAuthenticationSessionErrorDomain {
            switch ASWebAuthenticationSessionError.Code(rawValue: error.code) {
            case .canceledLogin:
                return .userCancelled
            case .presentationContextNotProvided:
                return .presentationContextNotProvided
            case .presentationContextInvalid:
                return .presentationContextInvalid
            default:
                return .sessionError(domain: "as_web_auth", code: error.code)
            }
        }
        #endif
        return .sessionError(domain: sanitizeDomain(error.domain), code: error.code)
    }

    func toEvent(id: String, sceneID: String) -> FaberAppleWebAuthEvent {
        switch self {
        case .userCancelled:
            return FaberAppleWebAuthEvent(
                id: id,
                sceneID: sceneID,
                outcome: "cancelled",
                callbackURL: "",
                reason: "user_cancelled",
                error: ""
            )
        case .presentationContextNotProvided:
            return FaberAppleWebAuthEvent(
                id: id,
                sceneID: sceneID,
                outcome: "unavailable",
                callbackURL: "",
                reason: "presentation_context_not_provided",
                error: "presentation_context_not_provided"
            )
        case .presentationContextInvalid:
            return FaberAppleWebAuthEvent(
                id: id,
                sceneID: sceneID,
                outcome: "unavailable",
                callbackURL: "",
                reason: "presentation_context_invalid",
                error: "presentation_context_invalid"
            )
        case .sessionError(let domain, let code):
            let sanitized = Self.sanitizeDomain(domain)
            return FaberAppleWebAuthEvent(
                id: id,
                sceneID: sceneID,
                outcome: "error",
                callbackURL: "",
                reason: "session_error",
                error: "session_error:\(sanitized):\(code)"
            )
        }
    }
}

/// Cross-Apple entry point backing `apple:ios/web_auth/*`.
///
/// Only iOS supports presenting `ASWebAuthenticationSession`; macOS and all other
/// platforms validate inputs and return `"rejected\nunsupported"` (for `start`)
/// or `"unsupported"` (for `cancel`) with no callback.
///
/// Token exchange and credential storage remain the responsibility of the app.
public enum FaberAppleWebAuth {
    /// Encode a `FaberAppleWebAuthEvent` as a deterministic JSON string.
    public static func encodeEvent(_ event: FaberAppleWebAuthEvent) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(event),
              let json = String(data: data, encoding: .utf8)
        else {
            return "{}"
        }
        return json
    }

    /// Start a scene-bound `ASWebAuthenticationSession` request.
    ///
    /// Returns `"accepted"` when started (guaranteeing exactly one terminal
    /// `FaberAppleWebAuthEvent` dispatched to `callbackRoute` on `@MainActor` via `FaberAppleEvents`),
    /// or `"rejected\n<reason>"` when rejected synchronously (emitting no callback).
    @discardableResult
    public static func start(
        id: String,
        sceneID: String,
        url rawURL: String,
        callbackDestination rawCallbackDestination: String,
        prefersEphemeral rawPrefersEphemeral: String = "false",
        callbackRoute: String
    ) -> String {
        switch validate(
            id: id,
            sceneID: sceneID,
            rawURL: rawURL,
            rawCallbackDestination: rawCallbackDestination,
            rawPrefersEphemeral: rawPrefersEphemeral,
            callbackRoute: callbackRoute
        ) {
        case .rejected(let reason):
            return FaberAppleWebAuthResult.rejected(reason).wireValue
        case .valid(let input):
            #if os(iOS)
            return FaberAppleMain.sync {
                FaberAppleWebAuthCoordinator.shared.start(input: input).wireValue
            }
            #else
            _ = input
            return FaberAppleWebAuthResult.rejected("unsupported").wireValue
            #endif
        }
    }

    /// Explicitly cancel an active authentication session identified by `id`.
    ///
    /// On iOS, returns `"cancelled"` (and emits a single terminal `"cancelled"` event with
    /// `reason: "app_cancelled"`), `"not_found"` if no active request matches `id`, or
    /// `"invalid_id"` when `id` is blank. On non-iOS platforms, returns `"invalid_id"` for
    /// blank IDs or `"unsupported"` otherwise.
    @discardableResult
    public static func cancel(id: String) -> String {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else {
            return FaberAppleWebAuthCancelResult.invalidID.wireValue
        }
        #if os(iOS)
        return FaberAppleMain.sync {
            FaberAppleWebAuthCoordinator.shared.cancel(id: trimmedID).wireValue
        }
        #else
        return FaberAppleWebAuthCancelResult.unsupported.wireValue
        #endif
    }

    /// Cancel and clear all tracked in-flight authentication sessions silently (suppressing late callbacks).
    public static func cancelAll() {
        #if os(iOS)
        FaberAppleMain.sync {
            FaberAppleWebAuthCoordinator.shared.cancelAll()
        }
        #endif
    }

    static func validate(
        id: String,
        sceneID: String,
        rawURL: String,
        rawCallbackDestination: String,
        rawPrefersEphemeral: String,
        callbackRoute: String
    ) -> FaberAppleWebAuthValidationResult {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty else {
            return .rejected("invalid_id")
        }

        let trimmedSceneID = sceneID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSceneID.isEmpty else {
            return .rejected("invalid_scene_id")
        }

        let trimmedCallbackRoute = callbackRoute.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCallbackRoute.isEmpty else {
            return .rejected("invalid_callback_route")
        }

        let trimmedURL = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty,
              let url = URL(string: trimmedURL),
              let scheme = url.scheme?.lowercased(),
              scheme == "https",
              let host = url.host,
              !host.isEmpty
        else {
            return .rejected("invalid_url")
        }

        guard let destination = FaberAppleWebAuthDestination.parse(rawCallbackDestination) else {
            return .rejected("invalid_callback_destination")
        }

        let trimmedEphemeral = rawPrefersEphemeral.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let prefersEphemeral: Bool
        switch trimmedEphemeral {
        case "", "false", "0", "no":
            prefersEphemeral = false
        case "true", "1", "yes":
            prefersEphemeral = true
        default:
            return .rejected("invalid_ephemeral_flag")
        }

        return .valid(
            FaberAppleWebAuthValidatedInput(
                id: trimmedID,
                sceneID: trimmedSceneID,
                url: url,
                callbackDestination: destination,
                prefersEphemeral: prefersEphemeral,
                callbackRoute: trimmedCallbackRoute
            )
        )
    }
}

#if os(iOS)
// MARK: - iOS Coordinator & Session Seam

enum FaberAppleWebAuthSessionCompletion: Sendable {
    case callback(URL?)
    case failure(FaberAppleWebAuthErrorKind)
}

@MainActor
protocol FaberAppleWebAuthSession: AnyObject {
    var prefersEphemeralWebBrowserSession: Bool { get set }
    func setPresentationContextProvider(_ provider: any ASWebAuthenticationPresentationContextProviding)
    func clearPresentationContextProvider()
    func start() -> Bool
    func cancel()
}

@MainActor
protocol FaberAppleWebAuthSessionCreating: AnyObject {
    func makeSession(
        url: URL,
        destination: FaberAppleWebAuthDestination,
        completion: @escaping @Sendable (FaberAppleWebAuthSessionCompletion) -> Void
    ) -> any FaberAppleWebAuthSession
}

@MainActor
final class AnchorPresentationContextProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
    private weak var window: UIWindow?

    init(window: UIWindow) {
        self.window = window
        super.init()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        _ = session
        return window ?? UIWindow()
    }
}

@MainActor
final class SystemWebAuthSessionAdapter: FaberAppleWebAuthSession {
    private let session: ASWebAuthenticationSession

    init(session: ASWebAuthenticationSession) {
        self.session = session
    }

    var prefersEphemeralWebBrowserSession: Bool {
        get { session.prefersEphemeralWebBrowserSession }
        set { session.prefersEphemeralWebBrowserSession = newValue }
    }

    func setPresentationContextProvider(_ provider: any ASWebAuthenticationPresentationContextProviding) {
        session.presentationContextProvider = provider
    }

    func clearPresentationContextProvider() {
        session.presentationContextProvider = nil
    }

    func start() -> Bool {
        session.start()
    }

    func cancel() {
        session.cancel()
    }
}

@MainActor
final class SystemWebAuthSessionFactory: FaberAppleWebAuthSessionCreating {
    func makeSession(
        url: URL,
        destination: FaberAppleWebAuthDestination,
        completion: @escaping @Sendable (FaberAppleWebAuthSessionCompletion) -> Void
    ) -> any FaberAppleWebAuthSession {
        let callback: ASWebAuthenticationSession.Callback
        switch destination {
        case .customScheme(let scheme, _, _):
            callback = .customScheme(scheme)
        case .https(let host, let path):
            callback = .https(host: host, path: path)
        }
        let session = ASWebAuthenticationSession(url: url, callback: callback) { callbackURL, error in
            if let error {
                completion(.failure(FaberAppleWebAuthErrorKind.fromNSError(error as NSError)))
            } else {
                completion(.callback(callbackURL))
            }
        }
        return SystemWebAuthSessionAdapter(session: session)
    }
}

@MainActor
final class FaberAppleWebAuthCoordinator {
    typealias EventDispatcher = @MainActor @Sendable (String, String) -> Void
    typealias ContextProviderFactory = @MainActor (UIWindow) -> any ASWebAuthenticationPresentationContextProviding

    @MainActor
    private final class ActiveSession {
        let id: String
        let token: UUID
        let sceneID: String
        weak var scene: UIWindowScene?
        weak var sceneIdentity: AnyObject?
        let callbackDestination: FaberAppleWebAuthDestination
        let callbackRoute: String
        let session: any FaberAppleWebAuthSession
        let contextProvider: any ASWebAuthenticationPresentationContextProviding
        var isStarting = true
        var deferredCompletion: FaberAppleWebAuthSessionCompletion?

        init(
            id: String,
            token: UUID,
            sceneID: String,
            scene: UIWindowScene?,
            sceneIdentity: AnyObject?,
            callbackDestination: FaberAppleWebAuthDestination,
            callbackRoute: String,
            session: any FaberAppleWebAuthSession,
            contextProvider: any ASWebAuthenticationPresentationContextProviding
        ) {
            self.id = id
            self.token = token
            self.sceneID = sceneID
            self.scene = scene
            self.sceneIdentity = sceneIdentity
            self.callbackDestination = callbackDestination
            self.callbackRoute = callbackRoute
            self.session = session
            self.contextProvider = contextProvider
        }

        func releaseSessionResources() {
            session.clearPresentationContextProvider()
        }
    }

    private final class DisconnectObserverBox: @unchecked Sendable {
        let center: NotificationCenter
        let observer: NSObjectProtocol

        init(center: NotificationCenter, observer: NSObjectProtocol) {
            self.center = center
            self.observer = observer
        }

        deinit {
            center.removeObserver(observer)
        }
    }

    static let shared = FaberAppleWebAuthCoordinator()

    private let registry: FaberApplePresentationRegistry
    private let sessionFactory: any FaberAppleWebAuthSessionCreating
    private let contextProviderFactory: ContextProviderFactory
    private let eventDispatcher: EventDispatcher
    private var activeSessions: [String: ActiveSession] = [:]
    private var disconnectObserver: DisconnectObserverBox?

    init(
        registry: FaberApplePresentationRegistry? = nil,
        sessionFactory: (any FaberAppleWebAuthSessionCreating)? = nil,
        contextProviderFactory: ContextProviderFactory? = nil,
        notificationCenter: NotificationCenter = .default,
        eventDispatcher: @escaping EventDispatcher = { route, payload in
            FaberAppleEvents.dispatch(
                route: route,
                payload: payload,
                logCategory: "web_auth",
                redactErrorDetails: true
            )
        }
    ) {
        self.registry = registry ?? .shared
        self.sessionFactory = sessionFactory ?? SystemWebAuthSessionFactory()
        self.contextProviderFactory = contextProviderFactory ?? { window in
            AnchorPresentationContextProvider(window: window)
        }
        self.eventDispatcher = eventDispatcher

        let observer = notificationCenter.addObserver(
            forName: UIScene.didDisconnectNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            let sceneObjectID = (notification.object as AnyObject?).map(ObjectIdentifier.init)
            guard let self else { return }
            FaberAppleMain.async {
                self.handleSceneDisconnect(sceneObjectID: sceneObjectID)
            }
        }
        self.disconnectObserver = DisconnectObserverBox(center: notificationCenter, observer: observer)
    }

    var activeSessionCount: Int {
        activeSessions.count
    }

    func start(
        input: FaberAppleWebAuthValidatedInput,
        sceneIdentityOverride: AnyObject? = nil
    ) -> FaberAppleWebAuthResult {
        guard activeSessions[input.id] == nil else {
            return .rejected("duplicate_request")
        }

        let anchor: FaberApplePresentationAnchor
        switch registry.resolve(sceneID: input.sceneID) {
        case .ready(let resolved):
            anchor = resolved
        case .unavailable(let reason):
            return .rejected(Self.mapUnavailableReason(reason))
        case .busy(let reason):
            return .rejected(Self.mapBusyReason(reason))
        }

        let token = UUID()
        let session = sessionFactory.makeSession(
            url: input.url,
            destination: input.callbackDestination
        ) { [weak self] completion in
            guard let self else { return }
            FaberAppleMain.async {
                self.handleCompletion(id: input.id, token: token, completion: completion)
            }
        }

        let contextProvider = contextProviderFactory(anchor.window)
        session.prefersEphemeralWebBrowserSession = input.prefersEphemeral
        session.setPresentationContextProvider(contextProvider)

        let entry = ActiveSession(
            id: input.id,
            token: token,
            sceneID: input.sceneID,
            scene: anchor.windowScene,
            sceneIdentity: sceneIdentityOverride ?? anchor.windowScene,
            callbackDestination: input.callbackDestination,
            callbackRoute: input.callbackRoute,
            session: session,
            contextProvider: contextProvider
        )
        activeSessions[input.id] = entry

        let started = session.start()
        guard started else {
            if let existing = activeSessions[input.id], existing.token == token {
                activeSessions.removeValue(forKey: input.id)
                existing.deferredCompletion = nil
                existing.releaseSessionResources()
            } else {
                session.clearPresentationContextProvider()
            }
            return .rejected("start_refused")
        }

        entry.isStarting = false
        if let deferred = entry.deferredCompletion {
            entry.deferredCompletion = nil
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                MainActor.assumeIsolated {
                    self.complete(id: input.id, token: token, completion: deferred)
                }
            }
        }

        return .accepted
    }

    func cancel(id: String) -> FaberAppleWebAuthCancelResult {
        guard let active = activeSessions.removeValue(forKey: id) else {
            return .notFound
        }
        active.deferredCompletion = nil
        active.session.cancel()
        active.releaseSessionResources()

        let event = FaberAppleWebAuthEvent(
            id: active.id,
            sceneID: active.sceneID,
            outcome: "cancelled",
            callbackURL: "",
            reason: "app_cancelled",
            error: ""
        )
        eventDispatcher(active.callbackRoute, FaberAppleWebAuth.encodeEvent(event))
        return .cancelled
    }

    func handleCompletion(id: String, token: UUID, completion: FaberAppleWebAuthSessionCompletion) {
        guard let active = activeSessions[id], active.token == token else {
            return
        }
        if active.isStarting {
            if active.deferredCompletion == nil {
                active.deferredCompletion = completion
            }
            return
        }
        complete(id: id, token: token, completion: completion)
    }

    private func complete(id: String, token: UUID, completion: FaberAppleWebAuthSessionCompletion) {
        guard let active = activeSessions[id], active.token == token else {
            return
        }
        activeSessions.removeValue(forKey: id)
        active.deferredCompletion = nil
        active.releaseSessionResources()

        let event: FaberAppleWebAuthEvent
        switch completion {
        case .callback(let callbackURL):
            guard let callbackURL else {
                event = FaberAppleWebAuthEvent(
                    id: active.id,
                    sceneID: active.sceneID,
                    outcome: "error",
                    callbackURL: "",
                    reason: "missing_callback_url",
                    error: "missing_callback_url"
                )
                break
            }
            guard active.callbackDestination.matches(callbackURL) else {
                event = FaberAppleWebAuthEvent(
                    id: active.id,
                    sceneID: active.sceneID,
                    outcome: "error",
                    callbackURL: "",
                    reason: "unexpected_callback_url",
                    error: "unexpected_callback_url"
                )
                break
            }
            event = FaberAppleWebAuthEvent(
                id: active.id,
                sceneID: active.sceneID,
                outcome: "completed",
                callbackURL: callbackURL.absoluteString,
                reason: "",
                error: ""
            )
        case .failure(let errorKind):
            event = errorKind.toEvent(id: active.id, sceneID: active.sceneID)
        }

        eventDispatcher(active.callbackRoute, FaberAppleWebAuth.encodeEvent(event))
    }

    func handleSceneDisconnect(sceneObjectID: ObjectIdentifier?) {
        guard let sceneObjectID else { return }
        let matching = activeSessions.values.filter { entry in
            if let sceneIdentity = entry.sceneIdentity, ObjectIdentifier(sceneIdentity) == sceneObjectID {
                return true
            }
            if let scene = entry.scene, ObjectIdentifier(scene) == sceneObjectID {
                return true
            }
            return false
        }
        for entry in matching {
            activeSessions.removeValue(forKey: entry.id)
            entry.deferredCompletion = nil
            entry.session.cancel()
            entry.releaseSessionResources()
            let event = FaberAppleWebAuthEvent(
                id: entry.id,
                sceneID: entry.sceneID,
                outcome: "unavailable",
                callbackURL: "",
                reason: "scene_disconnected",
                error: "scene_disconnected"
            )
            eventDispatcher(entry.callbackRoute, FaberAppleWebAuth.encodeEvent(event))
        }
    }

    func cancelAll() {
        let entries = Array(activeSessions.values)
        activeSessions.removeAll()
        for entry in entries {
            entry.deferredCompletion = nil
            entry.session.cancel()
            entry.releaseSessionResources()
        }
    }

    private static func mapUnavailableReason(_ reason: FaberApplePresentationUnavailableReason) -> String {
        switch reason {
        case .invalidSceneID:
            return "invalid_scene_id"
        case .missingAnchor:
            return "missing_anchor"
        case .staleAnchor:
            return "stale_anchor"
        case .sceneDisconnected:
            return "scene_disconnected"
        case .sceneMismatch:
            return "scene_mismatch"
        case .sceneInactive:
            return "scene_inactive"
        case .sceneInBackground:
            return "scene_in_background"
        case .windowHidden:
            return "window_hidden"
        case .missingPresenter:
            return "missing_presenter"
        case .presenterDetached:
            return "presenter_detached"
        }
    }

    private static func mapBusyReason(_ reason: FaberApplePresentationBusyReason) -> String {
        switch reason {
        case .existingPresentation:
            return "busy_existing_presentation"
        case .transitionInProgress:
            return "busy_transition_in_progress"
        }
    }
}
#endif
