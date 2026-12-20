import Foundation
#if os(iOS)
import UIKit
#endif

/// Synchronous acceptance or rejection result returned by `apple:ios/haptics/*`.
///
/// `.accepted` means the platform feedback generator was invoked on `@MainActor`.
/// It does **not** guarantee perceptible hardware vibration (for example on Simulator,
/// hardware without a Taptic Engine, muted or disabled system haptics, or Low Power Mode).
public enum FaberAppleHapticsResult: Equatable, Sendable {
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

    /// Parse a canonical wire value produced by `apple:ios/haptics/*`.
    /// Returns `nil` for empty, malformed, or ambiguous strings.
    public static func parse(_ raw: String) -> FaberAppleHapticsResult? {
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

/// Supported impact feedback styles for `apple:ios/haptics/impact`.
public enum FaberAppleHapticsImpactStyle: String, Equatable, Sendable, CaseIterable {
    case light
    case medium
    case heavy
    case soft
    case rigid

    /// Parse an exact lowercase style token. Empty, mixed-case, whitespace-padded,
    /// or unknown tokens return `nil`.
    public static func parse(_ raw: String) -> FaberAppleHapticsImpactStyle? {
        Self(rawValue: raw)
    }
}

/// Supported notification feedback kinds for `apple:ios/haptics/notification`.
public enum FaberAppleHapticsNotificationType: String, Equatable, Sendable, CaseIterable {
    case success
    case warning
    case error

    /// Parse an exact lowercase notification kind token. Empty, mixed-case,
    /// whitespace-padded, or unknown tokens return `nil`.
    public static func parse(_ raw: String) -> FaberAppleHapticsNotificationType? {
        Self(rawValue: raw)
    }
}

/// Cross-Apple entry point backing `apple:ios/haptics/*`.
///
/// Only iOS invokes UIKit feedback generators (`UISelectionFeedbackGenerator`,
/// `UIImpactFeedbackGenerator`, `UINotificationFeedbackGenerator`) on `@MainActor`.
/// macOS and all other platforms validate inputs first and return
/// `"rejected\nunsupported"` for valid requests without triggering any feedback
/// (no `NSHapticFeedbackManager` or alternative macOS feedback API is used).
public enum FaberAppleHaptics {
    /// Trigger selection feedback (`apple:ios/haptics/selection`).
    @discardableResult
    public static func selection() -> String {
        #if os(iOS)
        return FaberAppleMain.sync {
            FaberAppleHapticsCoordinator.shared.selection().wireValue
        }
        #else
        return FaberAppleHapticsResult.rejected("unsupported").wireValue
        #endif
    }

    /// Trigger impact feedback with the given style (`apple:ios/haptics/impact`).
    /// Valid styles: `"light"`, `"medium"`, `"heavy"`, `"soft"`, `"rigid"`.
    @discardableResult
    public static func impact(_ rawStyle: String) -> String {
        guard let style = FaberAppleHapticsImpactStyle.parse(rawStyle) else {
            return FaberAppleHapticsResult.rejected("invalid_style").wireValue
        }
        #if os(iOS)
        return FaberAppleMain.sync {
            FaberAppleHapticsCoordinator.shared.impact(style).wireValue
        }
        #else
        _ = style
        return FaberAppleHapticsResult.rejected("unsupported").wireValue
        #endif
    }

    /// Trigger notification feedback with the given kind (`apple:ios/haptics/notification`).
    /// Valid kinds: `"success"`, `"warning"`, `"error"`.
    @discardableResult
    public static func notification(_ rawKind: String) -> String {
        guard let kind = FaberAppleHapticsNotificationType.parse(rawKind) else {
            return FaberAppleHapticsResult.rejected("invalid_style").wireValue
        }
        #if os(iOS)
        return FaberAppleMain.sync {
            FaberAppleHapticsCoordinator.shared.notification(kind).wireValue
        }
        #else
        _ = kind
        return FaberAppleHapticsResult.rejected("unsupported").wireValue
        #endif
    }
}

#if os(iOS)
// MARK: - iOS Coordinator & UIKit Feedback Generator Seam

@MainActor
protocol FaberAppleHapticsEngine: AnyObject {
    func selection()
    func impact(_ style: FaberAppleHapticsImpactStyle)
    func notification(_ kind: FaberAppleHapticsNotificationType)
}

@MainActor
final class UIKitHapticsEngine: FaberAppleHapticsEngine {
    private let selectionGenerator = UISelectionFeedbackGenerator()
    private let notificationGenerator = UINotificationFeedbackGenerator()
    private var impactGenerators: [FaberAppleHapticsImpactStyle: UIImpactFeedbackGenerator] = [:]

    func selection() {
        selectionGenerator.prepare()
        selectionGenerator.selectionChanged()
    }

    func impact(_ style: FaberAppleHapticsImpactStyle) {
        let generator: UIImpactFeedbackGenerator
        if let existing = impactGenerators[style] {
            generator = existing
        } else {
            let created = UIImpactFeedbackGenerator(style: style.uiKitStyle)
            impactGenerators[style] = created
            generator = created
        }
        generator.prepare()
        generator.impactOccurred()
    }

    func notification(_ kind: FaberAppleHapticsNotificationType) {
        notificationGenerator.prepare()
        notificationGenerator.notificationOccurred(kind.uiKitType)
    }
}

@MainActor
final class FaberAppleHapticsCoordinator {
    static let shared = FaberAppleHapticsCoordinator()

    private var engine: any FaberAppleHapticsEngine

    init(engine: (any FaberAppleHapticsEngine)? = nil) {
        self.engine = engine ?? UIKitHapticsEngine()
    }

    func setEngine(_ engine: any FaberAppleHapticsEngine) {
        self.engine = engine
    }

    func resetEngine() {
        self.engine = UIKitHapticsEngine()
    }

    func selection() -> FaberAppleHapticsResult {
        engine.selection()
        return .accepted
    }

    func impact(_ style: FaberAppleHapticsImpactStyle) -> FaberAppleHapticsResult {
        engine.impact(style)
        return .accepted
    }

    func notification(_ kind: FaberAppleHapticsNotificationType) -> FaberAppleHapticsResult {
        engine.notification(kind)
        return .accepted
    }
}

extension FaberAppleHapticsImpactStyle {
    var uiKitStyle: UIImpactFeedbackGenerator.FeedbackStyle {
        switch self {
        case .light:
            return .light
        case .medium:
            return .medium
        case .heavy:
            return .heavy
        case .soft:
            return .soft
        case .rigid:
            return .rigid
        }
    }
}

extension FaberAppleHapticsNotificationType {
    var uiKitType: UINotificationFeedbackGenerator.FeedbackType {
        switch self {
        case .success:
            return .success
        case .warning:
            return .warning
        case .error:
            return .error
        }
    }
}
#endif
