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

/// iOS biometric capability helper backing `apple:ios/biometrics/*` routes.
///
/// Consuming iOS apps that prompt with Face ID must include
/// `NSFaceIDUsageDescription` in their `Info.plist`.
public enum FaberAppleBiometrics {
    /// Fallback JSON payload returned if encoding fails unexpectedly.
    private static let fallbackUnavailableJSON =
        #"{"authenticated":false,"available":false,"biometry_type":"none","reason":"biometry unavailable","status":"unavailable"}"#

    /// Default platform context factory: returns a fresh `LAContext` wrapper on iOS
    /// and `nil` on macOS and other non-iOS Apple platforms.
    public static let defaultContextFactory: FaberAppleBiometricsContextFactory = {
        #if os(iOS)
        return FaberAppleLAContext()
        #else
        return nil
        #endif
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

        let classified = classifyError(evalError, biometryType: modality)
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
    #endif

    private static func classifyError(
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
