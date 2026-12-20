#if os(iOS)
import Foundation
import UIKit

/// Opaque token identifying a specific anchor registration for a scene.
///
/// Passing this token to ``FaberApplePresentation/unregister(token:)`` ensures
/// stale view teardowns cannot clear a newer anchor registered for the same scene ID.
public struct FaberApplePresentationToken: Hashable, Sendable {
    public let sceneID: String
    let id: UUID

    init(sceneID: String, id: UUID = UUID()) {
        self.sceneID = sceneID
        self.id = id
    }
}

/// Host-facing registration hook for iOS scene-scoped presentation anchors.
///
/// SwiftUI hosts register a weak reference to the originating scene's `UIWindow`
/// (and optional presenting `UIViewController`) under a deterministic `sceneID`.
/// Downstream iOS adapters resolve only the explicitly requested scene and never
/// fall back to an arbitrary connected scene when another window is active.
public enum FaberApplePresentation {
    /// Register or replace the presentation anchor for `sceneID`.
    ///
    /// Returns `nil` when `sceneID` is empty or whitespace-only. Stored references
    /// to `window`, its `windowScene`, and `presenter` are always weak.
    @MainActor
    @discardableResult
    public static func register(
        sceneID: String,
        window: UIWindow,
        presenter: UIViewController? = nil
    ) -> FaberApplePresentationToken? {
        FaberApplePresentationRegistry.shared.register(
            sceneID: sceneID,
            window: window,
            presenter: presenter
        )
    }

    /// Remove the anchor for `token.sceneID` only if `token` still matches the active registration.
    @MainActor
    @discardableResult
    public static func unregister(token: FaberApplePresentationToken) -> Bool {
        FaberApplePresentationRegistry.shared.unregister(token: token)
    }

    /// Remove any anchor currently registered for `sceneID`.
    @MainActor
    @discardableResult
    public static func unregister(sceneID: String) -> Bool {
        FaberApplePresentationRegistry.shared.unregister(sceneID: sceneID)
    }
}

// MARK: - Internal Resolution Helper

enum FaberApplePresentationUnavailableReason: String, Equatable, Sendable {
    case invalidSceneID
    case missingAnchor
    case staleAnchor
    case sceneDisconnected
    case sceneMismatch
    case sceneInactive
    case sceneInBackground
    case windowHidden
    case missingPresenter
    case presenterDetached
}

enum FaberApplePresentationBusyReason: String, Equatable, Sendable {
    case existingPresentation
    case transitionInProgress
}

struct FaberAppleSceneState: Equatable, Sendable {
    enum ActivationState: Equatable, Sendable {
        case unattached
        case foregroundActive
        case foregroundInactive
        case background
        case unknown
    }

    let activationState: ActivationState
    let isConnected: Bool
}

@MainActor
struct FaberApplePresentationAnchor {
    let sceneID: String
    let window: UIWindow
    let presenter: UIViewController

    var windowScene: UIWindowScene? {
        window.windowScene
    }
}

@MainActor
enum FaberApplePresentationResolution {
    case ready(FaberApplePresentationAnchor)
    case unavailable(FaberApplePresentationUnavailableReason)
    case busy(FaberApplePresentationBusyReason)
}

@MainActor
final class FaberApplePresentationRegistry {
    typealias SceneStateProvider = @MainActor (UIWindow, UIWindowScene?) -> FaberAppleSceneState

    private struct Entry {
        let token: FaberApplePresentationToken
        weak var window: UIWindow?
        weak var scene: UIWindowScene?
        weak var sceneIdentity: AnyObject?
        weak var presenter: UIViewController?
        let hasExplicitPresenter: Bool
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

    static let shared = FaberApplePresentationRegistry()

    private let sceneStateProvider: SceneStateProvider
    private var entries: [String: Entry] = [:]
    private var disconnectObserver: DisconnectObserverBox?

    init(
        notificationCenter: NotificationCenter = .default,
        sceneStateProvider: @escaping SceneStateProvider = FaberApplePresentationRegistry.defaultSceneStateProvider
    ) {
        self.sceneStateProvider = sceneStateProvider
        let observer = notificationCenter.addObserver(
            forName: UIScene.didDisconnectNotification,
            object: nil,
            queue: nil
        ) { [weak self] notification in
            let sceneObjectID = (notification.object as AnyObject?).map(ObjectIdentifier.init)
            guard let self else { return }
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self.handleSceneDisconnect(sceneObjectID: sceneObjectID)
                }
            } else {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self.handleSceneDisconnect(sceneObjectID: sceneObjectID)
                    }
                }
            }
        }
        self.disconnectObserver = DisconnectObserverBox(center: notificationCenter, observer: observer)
    }

    @discardableResult
    func register(
        sceneID: String,
        window: UIWindow,
        presenter: UIViewController? = nil,
        sceneIdentityOverride: AnyObject? = nil
    ) -> FaberApplePresentationToken? {
        guard Self.isValidSceneID(sceneID) else {
            return nil
        }
        pruneStaleEntries()
        let token = FaberApplePresentationToken(sceneID: sceneID)
        let currentScene = window.windowScene
        entries[sceneID] = Entry(
            token: token,
            window: window,
            scene: currentScene,
            sceneIdentity: sceneIdentityOverride ?? currentScene,
            presenter: presenter,
            hasExplicitPresenter: presenter != nil
        )
        return token
    }

    @discardableResult
    func unregister(token: FaberApplePresentationToken) -> Bool {
        guard let existing = entries[token.sceneID], existing.token == token else {
            return false
        }
        entries.removeValue(forKey: token.sceneID)
        return true
    }

    @discardableResult
    func unregister(sceneID: String) -> Bool {
        entries.removeValue(forKey: sceneID) != nil
    }

    func unregisterAll() {
        entries.removeAll()
    }

    var registeredSceneIDs: [String] {
        entries.keys.sorted()
    }

    func resolve(sceneID: String) -> FaberApplePresentationResolution {
        guard Self.isValidSceneID(sceneID) else {
            return .unavailable(.invalidSceneID)
        }
        guard let entry = entries[sceneID] else {
            return .unavailable(.missingAnchor)
        }
        guard let window = entry.window else {
            entries.removeValue(forKey: sceneID)
            return .unavailable(.staleAnchor)
        }

        let currentScene = window.windowScene
        if let registeredScene = entry.scene {
            guard let currentScene else {
                entries.removeValue(forKey: sceneID)
                return .unavailable(.sceneDisconnected)
            }
            if currentScene !== registeredScene {
                return .unavailable(.sceneMismatch)
            }
        }

        let effectiveScene = currentScene ?? entry.scene
        let sceneState = sceneStateProvider(window, effectiveScene)
        guard sceneState.isConnected else {
            return .unavailable(.sceneDisconnected)
        }
        switch sceneState.activationState {
        case .foregroundActive:
            break
        case .foregroundInactive, .unknown:
            return .unavailable(.sceneInactive)
        case .background:
            return .unavailable(.sceneInBackground)
        case .unattached:
            return .unavailable(.sceneDisconnected)
        }

        guard !window.isHidden else {
            return .unavailable(.windowHidden)
        }

        let candidate: UIViewController
        if entry.hasExplicitPresenter {
            guard let explicitPresenter = entry.presenter else {
                entries.removeValue(forKey: sceneID)
                return .unavailable(.staleAnchor)
            }
            candidate = explicitPresenter
        } else {
            guard let root = window.rootViewController else {
                return .unavailable(.missingPresenter)
            }
            candidate = root
        }

        if let loadedView = candidate.viewIfLoaded, loadedView.window !== window {
            return .unavailable(.presenterDetached)
        }

        if let busyReason = Self.busyReason(for: candidate) {
            return .busy(busyReason)
        }

        return .ready(
            FaberApplePresentationAnchor(
                sceneID: sceneID,
                window: window,
                presenter: candidate
            )
        )
    }

    func handleSceneDisconnect(sceneObjectID: ObjectIdentifier?) {
        entries = entries.filter { _, entry in
            guard let window = entry.window else {
                return false
            }
            guard let sceneObjectID else {
                return true
            }
            if let sceneIdentity = entry.sceneIdentity, ObjectIdentifier(sceneIdentity) == sceneObjectID {
                return false
            }
            if let registeredScene = entry.scene, ObjectIdentifier(registeredScene) == sceneObjectID {
                return false
            }
            if let currentScene = window.windowScene, ObjectIdentifier(currentScene) == sceneObjectID {
                return false
            }
            return true
        }
    }

    private func pruneStaleEntries() {
        entries = entries.filter { _, entry in
            entry.window != nil && (!entry.hasExplicitPresenter || entry.presenter != nil)
        }
    }

    private static func isValidSceneID(_ sceneID: String) -> Bool {
        !sceneID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func busyReason(for controller: UIViewController) -> FaberApplePresentationBusyReason? {
        if controller.presentedViewController != nil {
            return .existingPresentation
        }
        if controller.isBeingPresented || controller.isBeingDismissed {
            return .transitionInProgress
        }
        var ancestor = controller.parent
        while let parent = ancestor {
            if parent.presentedViewController != nil {
                return .existingPresentation
            }
            if parent.isBeingPresented || parent.isBeingDismissed {
                return .transitionInProgress
            }
            ancestor = parent.parent
        }
        return nil
    }

    static func defaultSceneStateProvider(
        window: UIWindow,
        scene: UIWindowScene?
    ) -> FaberAppleSceneState {
        guard let scene else {
            return FaberAppleSceneState(activationState: .unattached, isConnected: false)
        }
        let activation: FaberAppleSceneState.ActivationState
        switch scene.activationState {
        case .foregroundActive:
            activation = .foregroundActive
        case .foregroundInactive:
            activation = .foregroundInactive
        case .background:
            activation = .background
        case .unattached:
            activation = .unattached
        @unknown default:
            activation = .unknown
        }
        return FaberAppleSceneState(
            activationState: activation,
            isConnected: activation != .unattached
        )
    }
}
#endif
