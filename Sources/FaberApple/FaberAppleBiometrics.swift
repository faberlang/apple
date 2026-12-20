import Foundation
#if os(iOS)
import LocalAuthentication
#endif

/// Biometric hardware modality reported by `apple:ios/biometrics/availability`.
///
/// Mirrors `LABiometryType` without importing `LocalAuthentication` on non-iOS platforms.
public enum FaberAppleBiometryType: String, Codable, Sendable, Equatable {
    case none
    case touchID = "touch_id"
    case faceID = "face_id"
    case opticID = "optic_id"
    case unknown
}

/// Evaluation policy for biometric capability queries and authentication prompts.
///
/// Keeps biometric policy explicit so callers never silently substitute passcode fallback.
public enum FaberAppleBiometricsPolicy: String, Codable, Sendable, Equatable {
    case deviceOwnerAuthenticationWithBiometrics = "biometrics"
}

/// Machine-readable capability status returned by `apple:ios/biometrics/availability`.
public enum FaberAppleBiometricsStatus: String, Codable, Sendable, Equatable {
    case available
    case notAvailable = "not_available"
    case notEnrolled = "not_enrolled"
    case passcodeNotSet = "passcode_not_set"
    case lockout
    case unavailable
    case unsupported
}

/// Structured error suitable for deterministic fake biometric contexts across platforms.
public struct FaberAppleBiometricsContextError: Error, LocalizedError, Sendable, Equatable {
    public let status: FaberAppleBiometricsStatus
    public let code: Int?
    public let message: String

    public init(status: FaberAppleBiometricsStatus, code: Int? = nil, message: String) {
        self.status = status
        self.code = code
        self.message = message
    }

    public var errorDescription: String? {
        message
    }
}

/// Injectable abstraction over `LAContext`, reusable by capability checks and
/// cancellable biometric prompt flows.
///
/// Capability queries (`FaberAppleBiometrics.availability`) must only call
/// `canEvaluatePolicy(_:error:)` and read `biometryType` afterwards; they must
/// never call `evaluatePolicy(_:localizedReason:reply:)` or grant access.
public protocol FaberAppleBiometricsContext: AnyObject, Sendable {
    var biometryType: FaberAppleBiometryType { get }
    func canEvaluatePolicy(
        _ policy: FaberAppleBiometricsPolicy,
        error: inout NSError?
    ) -> Bool
    func evaluatePolicy(
        _ policy: FaberAppleBiometricsPolicy,
        localizedReason: String,
        reply: @escaping @Sendable (Bool, Error?) -> Void
    )
    func invalidate()
}

/// Factory returning a fresh biometric context, or `nil` when biometrics are unsupported
/// on the current platform.
public typealias FaberAppleBiometricsContextFactory = @Sendable () -> (any FaberAppleBiometricsContext)?

/// Canonical JSON payload returned by `apple:ios/biometrics/availability`.
///
/// Capability checks distinguish hardware readiness from actual authentication:
/// `authenticated` is always `false`.
public struct FaberAppleBiometricsAvailability: Codable, Sendable, Equatable {
    /// True only when biometric hardware is present, enrolled, and ready to evaluate.
    /// Never indicates that the user has authenticated.
    public let available: Bool
    /// Machine-readable status code (`"available"`, `"not_available"`, `"not_enrolled"`,
    /// `"passcode_not_set"`, `"lockout"`, `"unavailable"`, or `"unsupported"`).
    public let status: FaberAppleBiometricsStatus
    /// Reported biometric modality (`"none"`, `"touch_id"`, `"face_id"`, `"optic_id"`, or `"unknown"`).
    public let biometryType: FaberAppleBiometryType
    /// Always `false` for capability queries; authentication requires a separate prompt flow.
    public let authenticated: Bool
    /// Optional platform error code (for example `LAError.Code.rawValue`) when unavailable.
    public let errorCode: Int?
    /// Human-readable reason when unavailable or unsupported; empty string when available.
    public let reason: String

    public init(
        available: Bool,
        status: FaberAppleBiometricsStatus,
        biometryType: FaberAppleBiometryType,
        authenticated: Bool = false,
        errorCode: Int? = nil,
        reason: String = ""
    ) {
        self.available = available
        self.status = status
        self.biometryType = biometryType
        self.authenticated = authenticated
        self.errorCode = errorCode
        self.reason = reason
    }

    private enum CodingKeys: String, CodingKey {
        case available
        case status
        case biometryType = "biometry_type"
        case authenticated
        case errorCode = "error_code"
        case reason
    }

    /// Canonical sorted-keys JSON representation returned by `apple:ios/biometrics/availability`.
    public var json: String {
        FaberAppleBiometrics.encode(self)
    }

    /// Decode and validate a canonical capability payload.
    ///
    /// Returns `nil` for malformed JSON, contradictory `available`/`status` fields,
    /// `available == true` with `biometry_type == "none"`, or any payload asserting
    /// `authenticated == true`.
    public static func parse(_ json: String) -> FaberAppleBiometricsAvailability? {
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(FaberAppleBiometricsAvailability.self, from: data)
        else {
            return nil
        }
        guard !decoded.authenticated else {
            return nil
        }
        if decoded.available {
            guard decoded.status == .available, decoded.biometryType != .none else {
                return nil
            }
        } else {
            guard decoded.status != .available else {
                return nil
            }
        }
        return decoded
    }
}

#if os(iOS)
/// Live `LocalAuthentication` wrapper around `LAContext`.
public final class FaberAppleLAContext: FaberAppleBiometricsContext, @unchecked Sendable {
    private let context: LAContext

    public init(context: LAContext = LAContext()) {
        self.context = context
    }

    public var biometryType: FaberAppleBiometryType {
        FaberAppleBiometrics.mapBiometryType(context.biometryType)
    }

    public func canEvaluatePolicy(
        _ policy: FaberAppleBiometricsPolicy,
        error: inout NSError?
    ) -> Bool {
        context.canEvaluatePolicy(FaberAppleBiometrics.mapPolicy(policy), error: &error)
    }

    public func evaluatePolicy(
        _ policy: FaberAppleBiometricsPolicy,
        localizedReason: String,
        reply: @escaping @Sendable (Bool, Error?) -> Void
    ) {
        context.evaluatePolicy(
            FaberAppleBiometrics.mapPolicy(policy),
            localizedReason: localizedReason,
            reply: reply
        )
    }

    public func invalidate() {
        context.invalidate()
    }
}
#endif

/// Machine-readable terminal outcome delivered by `apple:ios/biometrics/authenticate`.
///
/// Keeps biometric outcomes explicit so cancellation, lockout, unavailability, and
/// fallback requests are never conflated with successful biometric verification.
public enum FaberAppleBiometricsAuthOutcome: String, Codable, Sendable, Equatable {
    case authenticated
    case mismatch
    case lockout
    case unavailable
    case userCancelled = "user_cancelled"
    case systemCancelled = "system_cancelled"
    case appCancelled = "app_cancelled"
    case fallbackRequested = "fallback_requested"
    case error
}

/// Structured evaluation error suitable for deterministic fake biometric contexts across platforms.
public struct FaberAppleBiometricsAuthError: Error, LocalizedError, Sendable, Equatable {
    public let outcome: FaberAppleBiometricsAuthOutcome
    public let availabilityStatus: FaberAppleBiometricsStatus?
    public let code: Int?
    public let message: String

    public init(
        outcome: FaberAppleBiometricsAuthOutcome,
        availabilityStatus: FaberAppleBiometricsStatus? = nil,
        code: Int? = nil,
        message: String
    ) {
        self.outcome = outcome
        self.availabilityStatus = availabilityStatus
        self.code = code
        self.message = message
    }

    public var errorDescription: String? {
        message
    }
}

/// Synchronous acceptance or rejection result returned by `apple:ios/biometrics/authenticate`.
public enum FaberAppleBiometricsAuthStartResult: Equatable, Sendable {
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

    /// Parse a canonical wire value produced by `apple:ios/biometrics/authenticate`.
    /// Returns `nil` for empty, malformed, or ambiguous strings.
    public static func parse(_ raw: String) -> FaberAppleBiometricsAuthStartResult? {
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

/// Terminal completion event dispatched to `callback_route` on `@MainActor` for an
/// accepted `apple:ios/biometrics/authenticate` request.
public struct FaberAppleBiometricsAuthEvent: Codable, Sendable, Equatable {
    public let id: String
    public let outcome: FaberAppleBiometricsAuthOutcome
    /// True **if and only if** `outcome == .authenticated`.
    public let authenticated: Bool
    public let biometryType: FaberAppleBiometryType
    /// Optional capability status when preflight or evaluation reports an availability state.
    public let availabilityStatus: FaberAppleBiometricsStatus?
    /// Optional platform error code (for example `LAError.Code.rawValue`) on failure.
    public let errorCode: Int?
    /// Non-sensitive diagnostic description; empty string when `outcome == .authenticated`.
    public let error: String

    private enum CodingKeys: String, CodingKey {
        case id
        case outcome
        case authenticated
        case biometryType = "biometry_type"
        case availabilityStatus = "availability_status"
        case errorCode = "error_code"
        case error
    }

    public init(
        id: String,
        outcome: FaberAppleBiometricsAuthOutcome,
        biometryType: FaberAppleBiometryType,
        availabilityStatus: FaberAppleBiometricsStatus? = nil,
        errorCode: Int? = nil,
        error: String = ""
    ) {
        self.id = id
        self.outcome = outcome
        self.authenticated = (outcome == .authenticated)
        self.biometryType = biometryType
        self.availabilityStatus = availabilityStatus
        self.errorCode = errorCode
        self.error = (outcome == .authenticated) ? "" : error
    }

    /// Canonical sorted-keys JSON representation delivered via `FaberAppleEvents`.
    public var json: String {
        FaberAppleBiometrics.encodeAuthEvent(self)
    }

    /// Decode and validate a canonical authentication event payload.
    ///
    /// Returns `nil` for malformed JSON, empty `id`, or contradictory `authenticated`/`outcome` values.
    public static func parse(_ json: String) -> FaberAppleBiometricsAuthEvent? {
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(FaberAppleBiometricsAuthEvent.self, from: data)
        else {
            return nil
        }
        guard !decoded.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        guard decoded.authenticated == (decoded.outcome == .authenticated) else {
            return nil
        }
        if decoded.authenticated && !decoded.error.isEmpty {
            return nil
        }
        return decoded
    }
}

/// Thread-safe coordinator managing request-scoped biometric contexts, explicit cancellation
/// by request identity, strict single terminal `@MainActor` delivery via `FaberAppleEvents`,
/// and teardown suppression of late callbacks.
public final class FaberAppleBiometricsCoordinator: @unchecked Sendable {
    public typealias DeliverySink = @Sendable (
        _ route: String,
        _ payload: String,
        _ shouldDeliver: @escaping @Sendable () -> Bool
    ) -> Void

    private final class RequestState: @unchecked Sendable {
        let id: String
        let token: UUID
        let callbackRoute: String
        var context: (any FaberAppleBiometricsContext)?
        var biometryType: FaberAppleBiometryType = .none
        var completed = false

        init(
            id: String,
            token: UUID,
            callbackRoute: String,
            context: any FaberAppleBiometricsContext
        ) {
            self.id = id
            self.token = token
            self.callbackRoute = callbackRoute
            self.context = context
        }
    }

    private let lock = NSLock()
    private let contextFactory: FaberAppleBiometricsContextFactory
    private let deliver: DeliverySink
    private var activeRequests: [String: RequestState] = [:]
    private var pendingDeliveries: Set<UUID> = []

    public init(
        contextFactory: @escaping FaberAppleBiometricsContextFactory = FaberAppleBiometrics.defaultContextFactory,
        deliver: @escaping DeliverySink = { route, payload, shouldDeliver in
            FaberAppleEvents.dispatch(
                route: route,
                payload: payload,
                logCategory: "biometrics",
                redactErrorDetails: true,
                shouldDeliver: shouldDeliver
            )
        }
    ) {
        self.contextFactory = contextFactory
        self.deliver = deliver
    }

    deinit {
        reset()
    }

    /// Number of currently active (non-terminated) biometric requests holding a context.
    public var activeRequestCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return activeRequests.count
    }

    /// Number of accepted requests whose `@MainActor` terminal delivery has not yet been claimed or cleared.
    public var pendingDeliveryCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return pendingDeliveries.count
    }

    /// Start a cancellable biometric authentication request using a fresh request-scoped context.
    ///
    /// Always evaluates `.deviceOwnerAuthenticationWithBiometrics` and never silently substitutes
    /// passcode-only verification.
    @discardableResult
    public func authenticate(
        id rawID: String,
        reason rawReason: String,
        callbackRoute rawCallbackRoute: String
    ) -> FaberAppleBiometricsAuthStartResult {
        let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else {
            return .rejected("invalid_id")
        }

        let reason = rawReason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reason.isEmpty else {
            return .rejected("invalid_reason")
        }

        let callbackRoute = rawCallbackRoute.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !callbackRoute.isEmpty else {
            return .rejected("invalid_callback_route")
        }

        lock.lock()
        let alreadyActive = activeRequests[id] != nil
        lock.unlock()
        if alreadyActive {
            return .rejected("duplicate_request")
        }

        guard let context = contextFactory() else {
            return .rejected("unsupported")
        }

        let token = UUID()
        let entry = RequestState(
            id: id,
            token: token,
            callbackRoute: callbackRoute,
            context: context
        )

        lock.lock()
        if activeRequests[id] != nil {
            lock.unlock()
            context.invalidate()
            return .rejected("duplicate_request")
        }
        activeRequests[id] = entry
        pendingDeliveries.insert(token)
        lock.unlock()

        // Preflight capability check using the exact same policy and mapping as `availability`.
        var evalError: NSError?
        let canEvaluate = context.canEvaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics,
            error: &evalError
        )
        // `LAContext.biometryType` is only valid after `canEvaluatePolicy(_:error:)`.
        let modality = context.biometryType

        lock.lock()
        let cancelledDuringPreflight = entry.completed || !pendingDeliveries.contains(token)
        if !cancelledDuringPreflight {
            entry.biometryType = modality
        }
        lock.unlock()

        if cancelledDuringPreflight {
            return .accepted
        }

        if !canEvaluate {
            let classified = FaberAppleBiometrics.classifyAvailabilityError(evalError, biometryType: modality)
            let outcome: FaberAppleBiometricsAuthOutcome = (classified.status == .lockout) ? .lockout : .unavailable
            finish(
                entry: entry,
                outcome: outcome,
                biometryType: modality,
                availabilityStatus: classified.status,
                errorCode: classified.code,
                error: classified.message
            )
            return .accepted
        }

        if modality == .none {
            finish(
                entry: entry,
                outcome: .unavailable,
                biometryType: .none,
                availabilityStatus: .notAvailable,
                errorCode: nil,
                error: "no biometric hardware reported"
            )
            return .accepted
        }

        context.evaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics,
            localizedReason: reason
        ) { [weak self] success, error in
            guard let self else { return }
            self.handleEvaluationReply(
                entry: entry,
                biometryType: modality,
                success: success,
                error: error
            )
        }

        return .accepted
    }

    /// Cancel an active biometric authentication request by identity, invalidating and releasing
    /// its context and dispatching exactly one `"app_cancelled"` terminal event.
    @discardableResult
    public func cancel(id rawID: String) -> Bool {
        let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty else {
            return false
        }

        let contextToInvalidate: (any FaberAppleBiometricsContext)?
        let callbackRoute: String
        let token: UUID
        let biometryType: FaberAppleBiometryType

        lock.lock()
        guard let entry = activeRequests[id], !entry.completed else {
            lock.unlock()
            return false
        }
        entry.completed = true
        activeRequests.removeValue(forKey: id)
        contextToInvalidate = entry.context
        entry.context = nil
        callbackRoute = entry.callbackRoute
        token = entry.token
        biometryType = entry.biometryType
        lock.unlock()

        contextToInvalidate?.invalidate()

        let event = FaberAppleBiometricsAuthEvent(
            id: id,
            outcome: .appCancelled,
            biometryType: biometryType,
            availabilityStatus: nil,
            errorCode: nil,
            error: FaberAppleBiometrics.defaultAuthErrorMessage(for: .appCancelled)
        )
        enqueueDelivery(route: callbackRoute, token: token, event: event)
        return true
    }

    /// Invalidate and release all active biometric contexts and drop any queued terminal callbacks.
    public func reset() {
        let contextsToInvalidate: [any FaberAppleBiometricsContext]

        lock.lock()
        contextsToInvalidate = activeRequests.values.compactMap { entry in
            entry.completed = true
            let ctx = entry.context
            entry.context = nil
            return ctx
        }
        activeRequests.removeAll()
        pendingDeliveries.removeAll()
        lock.unlock()

        for ctx in contextsToInvalidate {
            ctx.invalidate()
        }
    }

    private func handleEvaluationReply(
        entry: RequestState,
        biometryType: FaberAppleBiometryType,
        success: Bool,
        error: Error?
    ) {
        let classified: (
            outcome: FaberAppleBiometricsAuthOutcome,
            availabilityStatus: FaberAppleBiometricsStatus?,
            code: Int?,
            message: String
        )

        if let error {
            classified = FaberAppleBiometrics.classifyAuthError(error)
        } else if success {
            classified = (.authenticated, nil, nil, "")
        } else {
            classified = (.error, nil, nil, FaberAppleBiometrics.defaultAuthErrorMessage(for: .error))
        }

        finish(
            entry: entry,
            outcome: classified.outcome,
            biometryType: biometryType,
            availabilityStatus: classified.availabilityStatus,
            errorCode: classified.code,
            error: classified.message
        )
    }

    private func finish(
        entry: RequestState,
        outcome: FaberAppleBiometricsAuthOutcome,
        biometryType: FaberAppleBiometryType,
        availabilityStatus: FaberAppleBiometricsStatus?,
        errorCode: Int?,
        error: String
    ) {
        let contextToInvalidate: (any FaberAppleBiometricsContext)?

        lock.lock()
        guard !entry.completed else {
            lock.unlock()
            return
        }
        entry.completed = true
        if activeRequests[entry.id]?.token == entry.token {
            activeRequests.removeValue(forKey: entry.id)
        }
        contextToInvalidate = entry.context
        entry.context = nil
        lock.unlock()

        contextToInvalidate?.invalidate()

        let event = FaberAppleBiometricsAuthEvent(
            id: entry.id,
            outcome: outcome,
            biometryType: biometryType,
            availabilityStatus: availabilityStatus,
            errorCode: errorCode,
            error: error
        )
        enqueueDelivery(route: entry.callbackRoute, token: entry.token, event: event)
    }

    private func claimDelivery(token: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return pendingDeliveries.remove(token) != nil
    }

    private func enqueueDelivery(
        route: String,
        token: UUID,
        event: FaberAppleBiometricsAuthEvent
    ) {
        let payload = FaberAppleBiometrics.encodeAuthEvent(event)
        deliver(route, payload) { [weak self] in
            self?.claimDelivery(token: token) ?? false
        }
    }
}

/// iOS biometric capability and cancellable authentication helper backing `apple:ios/biometrics/*` routes.
///
/// Consuming iOS apps that prompt with Face ID must include
/// `NSFaceIDUsageDescription` in their `Info.plist`.
public enum FaberAppleBiometrics {
    /// Fallback JSON payload returned if encoding fails unexpectedly.
    private static let fallbackUnavailableJSON =
        #"{"authenticated":false,"available":false,"biometry_type":"none","reason":"biometry unavailable","status":"unavailable"}"#

    private static let fallbackAuthErrorJSON =
        #"{"authenticated":false,"biometry_type":"none","error":"biometric evaluation error","id":"unknown","outcome":"error"}"#

    private static let sharedCoordinator = FaberAppleBiometricsCoordinator()

    /// Default platform context factory: returns a fresh `LAContext` wrapper on iOS
    /// and `nil` on macOS and other non-iOS Apple platforms.
    public static let defaultContextFactory: FaberAppleBiometricsContextFactory = {
        #if os(iOS)
        return FaberAppleLAContext()
        #else
        return nil
        #endif
    }

    /// Start a cancellable biometric authentication request on the shared default coordinator.
    ///
    /// Returns `"accepted"` when started (guaranteeing exactly one `@MainActor` terminal
    /// `FaberAppleBiometricsAuthEvent` via `FaberAppleEvents`), or `"rejected\n<reason>"`
    /// when rejected synchronously (emitting no callback).
    @discardableResult
    public static func authenticate(
        id: String,
        reason: String,
        callbackRoute: String
    ) -> String {
        sharedCoordinator.authenticate(
            id: id,
            reason: reason,
            callbackRoute: callbackRoute
        ).wireValue
    }

    /// Cancel an active biometric authentication request on the shared default coordinator.
    @discardableResult
    public static func cancel(id: String) -> Bool {
        sharedCoordinator.cancel(id: id)
    }

    /// Invalidate and release all active biometric contexts and drop queued late callbacks
    /// on the shared default coordinator.
    public static func resetPendingAuthentications() {
        sharedCoordinator.reset()
    }

    /// Query biometric capability without evaluating a prompt or granting access.
    public static func availability(
        contextFactory: FaberAppleBiometricsContextFactory = defaultContextFactory
    ) -> FaberAppleBiometricsAvailability {
        guard let context = contextFactory() else {
            return FaberAppleBiometricsAvailability(
                available: false,
                status: .unsupported,
                biometryType: .none,
                authenticated: false,
                errorCode: nil,
                reason: "biometrics availability is only supported on iOS"
            )
        }

        var evalError: NSError?
        let canEvaluate = context.canEvaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics,
            error: &evalError
        )
        // `LAContext.biometryType` is only valid after `canEvaluatePolicy(_:error:)`.
        let modality = context.biometryType

        if canEvaluate {
            guard modality != .none else {
                return FaberAppleBiometricsAvailability(
                    available: false,
                    status: .notAvailable,
                    biometryType: .none,
                    authenticated: false,
                    errorCode: nil,
                    reason: "no biometric hardware reported"
                )
            }
            return FaberAppleBiometricsAvailability(
                available: true,
                status: .available,
                biometryType: modality,
                authenticated: false,
                errorCode: nil,
                reason: ""
            )
        }

        let classified = classifyAvailabilityError(evalError, biometryType: modality)
        return FaberAppleBiometricsAvailability(
            available: false,
            status: classified.status,
            biometryType: modality,
            authenticated: false,
            errorCode: classified.code,
            reason: classified.message
        )
    }

    /// Query biometric capability and return its canonical sorted-keys JSON payload.
    public static func availabilityJSON(
        contextFactory: FaberAppleBiometricsContextFactory = defaultContextFactory
    ) -> String {
        encode(availability(contextFactory: contextFactory))
    }

    /// Encode a capability result into deterministic sorted-keys JSON.
    public static func encode(_ result: FaberAppleBiometricsAvailability) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(result),
              let json = String(data: data, encoding: .utf8)
        else {
            return fallbackUnavailableJSON
        }
        return json
    }

    /// Encode an authentication event into deterministic sorted-keys JSON.
    public static func encodeAuthEvent(_ event: FaberAppleBiometricsAuthEvent) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(event),
              let json = String(data: data, encoding: .utf8)
        else {
            return fallbackAuthErrorJSON
        }
        return json
    }

    #if os(iOS)
    /// Map `LAPolicy` from the platform-neutral policy enum.
    public static func mapPolicy(_ policy: FaberAppleBiometricsPolicy) -> LAPolicy {
        switch policy {
        case .deviceOwnerAuthenticationWithBiometrics:
            return .deviceOwnerAuthenticationWithBiometrics
        }
    }

    /// Map `LABiometryType` into `FaberAppleBiometryType`.
    public static func mapBiometryType(_ raw: LABiometryType) -> FaberAppleBiometryType {
        switch raw {
        case .none:
            return .none
        case .touchID:
            return .touchID
        case .faceID:
            return .faceID
        case .opticID:
            return .opticID
        @unknown default:
            return .unknown
        }
    }

    /// Map an `LAError.Code` value into `FaberAppleBiometricsStatus`.
    public static func mapLAErrorCode(_ code: LAError.Code) -> FaberAppleBiometricsStatus {
        switch code {
        case .biometryNotAvailable:
            return .notAvailable
        case .biometryNotEnrolled:
            return .notEnrolled
        case .passcodeNotSet:
            return .passcodeNotSet
        case .biometryLockout:
            return .lockout
        default:
            return .unavailable
        }
    }

    /// Map an `LAError.Code` value into a terminal authentication outcome.
    ///
    /// Never maps `.userFallback` or any cancellation/error code to `.authenticated`.
    public static func mapAuthLAErrorCode(_ code: LAError.Code) -> FaberAppleBiometricsAuthOutcome {
        switch code {
        case .authenticationFailed:
            return .mismatch
        case .userCancel:
            return .userCancelled
        case .systemCancel:
            return .systemCancelled
        case .appCancel:
            return .appCancelled
        case .userFallback:
            return .fallbackRequested
        case .biometryLockout:
            return .lockout
        case .biometryNotAvailable, .biometryNotEnrolled, .passcodeNotSet, .notInteractive:
            return .unavailable
        case .invalidContext:
            return .error
        default:
            return .error
        }
    }
    #endif

    static func classifyAvailabilityError(
        _ error: NSError?,
        biometryType: FaberAppleBiometryType
    ) -> (status: FaberAppleBiometricsStatus, code: Int?, message: String) {
        guard let error else {
            let status: FaberAppleBiometricsStatus = (biometryType == .none) ? .notAvailable : .unavailable
            return (status, nil, "biometry policy cannot be evaluated")
        }

        if let structured = error as Error as? FaberAppleBiometricsContextError {
            let safeStatus: FaberAppleBiometricsStatus = (structured.status == .available) ? .unavailable : structured.status
            let detail = normalizedReason(structured.message)
            return (safeStatus, structured.code, detail)
        }

        #if os(iOS)
        if error.domain == LAErrorDomain, let laCode = LAError.Code(rawValue: error.code) {
            let status = mapLAErrorCode(laCode)
            let detail = normalizedReason(error.localizedDescription, fallback: defaultReason(for: status))
            return (status, error.code, detail)
        }
        #endif

        let detail = normalizedReason(error.localizedDescription)
        return (.unavailable, error.code, detail)
    }

    static func classifyAuthError(
        _ error: Error
    ) -> (
        outcome: FaberAppleBiometricsAuthOutcome,
        availabilityStatus: FaberAppleBiometricsStatus?,
        code: Int?,
        message: String
    ) {
        if let authError = error as? FaberAppleBiometricsAuthError {
            let safeOutcome: FaberAppleBiometricsAuthOutcome = (authError.outcome == .authenticated) ? .error : authError.outcome
            let fallback = defaultAuthErrorMessage(for: safeOutcome)
            let detail = normalizedReason(authError.message, fallback: fallback)
            return (safeOutcome, authError.availabilityStatus, authError.code, detail)
        }

        if let contextError = error as? FaberAppleBiometricsContextError {
            let outcome: FaberAppleBiometricsAuthOutcome
            let availStatus: FaberAppleBiometricsStatus?
            switch contextError.status {
            case .lockout:
                outcome = .lockout
                availStatus = .lockout
            case .notAvailable, .notEnrolled, .passcodeNotSet, .unavailable, .unsupported:
                outcome = .unavailable
                availStatus = contextError.status
            case .available:
                outcome = .error
                availStatus = nil
            }
            let detail = normalizedReason(contextError.message, fallback: defaultAuthErrorMessage(for: outcome))
            return (outcome, availStatus, contextError.code, detail)
        }

        let nsError = error as NSError
        #if os(iOS)
        if nsError.domain == LAErrorDomain, let laCode = LAError.Code(rawValue: nsError.code) {
            let outcome = mapAuthLAErrorCode(laCode)
            let availStatus: FaberAppleBiometricsStatus?
            switch laCode {
            case .biometryNotAvailable, .biometryNotEnrolled, .passcodeNotSet, .biometryLockout:
                availStatus = mapLAErrorCode(laCode)
            case .notInteractive:
                availStatus = .unavailable
            default:
                availStatus = nil
            }
            // Use deterministic non-sensitive wording rather than logging or forwarding raw OS error text.
            return (outcome, availStatus, nsError.code, defaultAuthErrorMessage(for: outcome))
        }
        #endif

        return (.error, nil, nsError.code, defaultAuthErrorMessage(for: .error))
    }

    static func defaultAuthErrorMessage(for outcome: FaberAppleBiometricsAuthOutcome) -> String {
        switch outcome {
        case .authenticated:
            return ""
        case .mismatch:
            return "biometric verification failed"
        case .lockout:
            return "biometry locked out"
        case .unavailable:
            return "biometry unavailable"
        case .userCancelled:
            return "cancelled by user"
        case .systemCancelled:
            return "cancelled by system"
        case .appCancelled:
            return "cancelled by app"
        case .fallbackRequested:
            return "fallback requested; passcode is not substituted"
        case .error:
            return "biometric evaluation error"
        }
    }

    private static func normalizedReason(_ raw: String, fallback: String = "biometry unavailable") -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }

    private static func defaultReason(for status: FaberAppleBiometricsStatus) -> String {
        switch status {
        case .notAvailable:
            return "biometry not available"
        case .notEnrolled:
            return "biometry not enrolled"
        case .passcodeNotSet:
            return "passcode not set"
        case .lockout:
            return "biometry locked out"
        case .unsupported:
            return "biometrics availability is only supported on iOS"
        case .available, .unavailable:
            return "biometry unavailable"
        }
    }
}
