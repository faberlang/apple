import Foundation
#if os(iOS)
import UIKit
#endif

/// Synchronous acceptance or rejection result returned by `apple:ios/share`.
public enum FaberAppleShareResult: Equatable, Sendable {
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

    /// Parse a canonical wire value produced by `apple:ios/share`.
    /// Returns `nil` for empty, malformed, or ambiguous strings.
    public static func parse(_ raw: String) -> FaberAppleShareResult? {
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

/// Terminal completion payload dispatched to `callbackRoute` for an accepted `apple:ios/share` request.
public struct FaberAppleShareEvent: Codable, Sendable, Equatable {
    public let id: String
    public let sceneID: String
    /// One of `"completed"`, `"cancelled"`, or `"failed"`.
    public let outcome: String
    public let completed: Bool
    public let activityType: String
    public let error: String

    enum CodingKeys: String, CodingKey {
        case id
        case sceneID = "scene_id"
        case outcome
        case completed
        case activityType = "activity_type"
        case error
    }

    public init(
        id: String,
        sceneID: String,
        outcome: String,
        completed: Bool,
        activityType: String = "",
        error: String = ""
    ) {
        self.id = id
        self.sceneID = sceneID
        self.outcome = outcome
        self.completed = completed
        self.activityType = activityType
        self.error = error
    }
}

struct FaberAppleShareValidatedInput: Sendable {
    let id: String
    let sceneID: String
    let text: String?
    let url: URL?
    let callbackRoute: String

    var activityItems: [Any] {
        var items: [Any] = []
        if let text {
            items.append(text)
        }
        if let url {
            items.append(url)
        }
        return items
    }
}

enum FaberAppleShareValidationResult: Sendable {
    case valid(FaberAppleShareValidatedInput)
    case rejected(String)
}

/// Cross-Apple entry point backing `apple:ios/share`.
///
/// Only iOS supports presenting `UIActivityViewController`; macOS and all other
/// platforms validate inputs and return `"rejected\nunsupported"` with no callback.
public enum FaberAppleShare {
    /// Encode a `FaberAppleShareEvent` as a deterministic JSON string.
    public static func encodeEvent(_ event: FaberAppleShareEvent) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(event),
              let json = String(data: data, encoding: .utf8)
        else {
            return "{}"
        }
        return json
    }

    /// Present the system share sheet for text and/or `http`/`https` URL content from `sceneID`.
    ///
    /// Returns `"accepted"` when presentation has started (guaranteeing exactly one terminal
    /// `FaberAppleShareEvent` dispatched to `callbackRoute` on `@MainActor` via `FaberAppleEvents`),
    /// or `"rejected\n<reason>"` when rejected synchronously (emitting no callback).
    @discardableResult
    public static func present(
        id: String,
        sceneID: String,
        text: String = "",
        url rawURL: String = "",
        callbackRoute: String
    ) -> String {
        switch validate(
            id: id,
            sceneID: sceneID,
            text: text,
            rawURL: rawURL,
            callbackRoute: callbackRoute
        ) {
        case .rejected(let reason):
            return FaberAppleShareResult.rejected(reason).wireValue
        case .valid(let input):
            #if os(iOS)
            return FaberAppleMain.sync {
                FaberAppleShareCoordinator.shared.present(input: input).wireValue
            }
            #else
            _ = input
            return FaberAppleShareResult.rejected("unsupported").wireValue
            #endif
        }
    }

    /// Cancel and clear all tracked in-flight share requests silently (suppressing late callbacks).
    public static func cancelAll() {
        #if os(iOS)
        FaberAppleMain.sync {
            FaberAppleShareCoordinator.shared.cancelAll()
        }
        #endif
    }

    static func validate(
        id: String,
        sceneID: String,
        text: String,
        rawURL: String,
        callbackRoute: String
    ) -> FaberAppleShareValidationResult {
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

        let hasText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let trimmedURL = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasURL = !trimmedURL.isEmpty

        guard hasText || hasURL else {
            return .rejected("empty_content")
        }

        let parsedURL: URL?
        if hasURL {
            guard let url = URL(string: trimmedURL),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  let host = url.host,
                  !host.isEmpty
            else {
                return .rejected("invalid_url")
            }
            parsedURL = url
        } else {
            parsedURL = nil
        }

        return .valid(
            FaberAppleShareValidatedInput(
                id: trimmedID,
                sceneID: trimmedSceneID,
                text: hasText ? text : nil,
                url: parsedURL,
                callbackRoute: trimmedCallbackRoute
            )
        )
    }

    #if os(iOS)
    /// Configure a valid popover anchor for iPad presentations so UIKit never throws.
    @MainActor
    static func configurePopover(
        on controller: UIActivityViewController,
        anchor: FaberApplePresentationAnchor
    ) {
        guard let popover = controller.popoverPresentationController else {
            return
        }
        let sourceView = anchor.presenter.viewIfLoaded ?? anchor.window
        popover.sourceView = sourceView
        let bounds = sourceView.bounds
        let centerX = bounds.midX.isFinite ? bounds.midX : 0
        let centerY = bounds.midY.isFinite ? bounds.midY : 0
        popover.sourceRect = CGRect(x: centerX, y: centerY, width: 1, height: 1)
        popover.permittedArrowDirections = []
    }
    #endif
}

#if os(iOS)
// MARK: - iOS Coordinator & Presenter Seam

@MainActor
struct FaberAppleSharePresentationRequest {
    let id: String
    let sceneID: String
    let items: [Any]
    let anchor: FaberApplePresentationAnchor
}

enum FaberAppleSharePresentationStartResult: Equatable, Sendable {
    case accepted
    case failed(String)
}

struct FaberAppleShareCompletion: Sendable {
    let completed: Bool
    let activityType: String
    let error: String?

    init(completed: Bool, activityType: String = "", error: String? = nil) {
        self.completed = completed
        self.activityType = activityType
        self.error = error
    }
}

@MainActor
protocol FaberAppleSharePresenting: AnyObject {
    func present(
        request: FaberAppleSharePresentationRequest,
        onComplete: @escaping @Sendable (FaberAppleShareCompletion) -> Void
    ) -> FaberAppleSharePresentationStartResult
}

@MainActor
final class UIKitSharePresenter: FaberAppleSharePresenting {
    func present(
        request: FaberAppleSharePresentationRequest,
        onComplete: @escaping @Sendable (FaberAppleShareCompletion) -> Void
    ) -> FaberAppleSharePresentationStartResult {
        if let busyReason = Self.busyReason(for: request.anchor.presenter) {
            return .failed(busyReason)
        }

        let controller = UIActivityViewController(
            activityItems: request.items,
            applicationActivities: nil
        )
        FaberAppleShare.configurePopover(on: controller, anchor: request.anchor)

        controller.completionWithItemsHandler = { [weak controller] activityType, completed, _, error in
            controller?.completionWithItemsHandler = nil
            onComplete(
                FaberAppleShareCompletion(
                    completed: completed,
                    activityType: activityType?.rawValue ?? "",
                    error: error?.localizedDescription
                )
            )
        }

        request.anchor.presenter.present(controller, animated: true)
        return .accepted
    }

    private static func busyReason(for controller: UIViewController) -> String? {
        if controller.presentedViewController != nil {
            return "busy_existing_presentation"
        }
        if controller.isBeingPresented || controller.isBeingDismissed {
            return "busy_transition_in_progress"
        }
        var ancestor = controller.parent
        while let parent = ancestor {
            if parent.presentedViewController != nil {
                return "busy_existing_presentation"
            }
            if parent.isBeingPresented || parent.isBeingDismissed {
                return "busy_transition_in_progress"
            }
            ancestor = parent.parent
        }
        return nil
    }
}

@MainActor
final class FaberAppleShareCoordinator {
    typealias EventDispatcher = @MainActor @Sendable (String, String) -> Void

    private struct ActiveRequest {
        let id: String
        let token: UUID
        let sceneID: String
        weak var scene: UIWindowScene?
        weak var sceneIdentity: AnyObject?
        let callbackRoute: String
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

    static let shared = FaberAppleShareCoordinator()

    private let registry: FaberApplePresentationRegistry
    private let presenter: any FaberAppleSharePresenting
    private let eventDispatcher: EventDispatcher
    private var activeRequests: [String: ActiveRequest] = [:]
    private var disconnectObserver: DisconnectObserverBox?

    init(
        registry: FaberApplePresentationRegistry? = nil,
        presenter: (any FaberAppleSharePresenting)? = nil,
        notificationCenter: NotificationCenter = .default,
        eventDispatcher: @escaping EventDispatcher = { route, payload in
            FaberAppleEvents.dispatch(route: route, payload: payload)
        }
    ) {
        self.registry = registry ?? .shared
        self.presenter = presenter ?? UIKitSharePresenter()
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

    var activeRequestCount: Int {
        activeRequests.count
    }

    func present(
        input: FaberAppleShareValidatedInput,
        sceneIdentityOverride: AnyObject? = nil
    ) -> FaberAppleShareResult {
        guard activeRequests[input.id] == nil else {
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
        let entry = ActiveRequest(
            id: input.id,
            token: token,
            sceneID: input.sceneID,
            scene: anchor.windowScene,
            sceneIdentity: sceneIdentityOverride ?? anchor.windowScene,
            callbackRoute: input.callbackRoute
        )
        activeRequests[input.id] = entry

        let request = FaberAppleSharePresentationRequest(
            id: input.id,
            sceneID: input.sceneID,
            items: input.activityItems,
            anchor: anchor
        )

        let startResult = presenter.present(request: request) { [weak self] completion in
            guard let self else { return }
            FaberAppleMain.async {
                self.complete(id: input.id, token: token, completion: completion)
            }
        }

        switch startResult {
        case .accepted:
            return .accepted
        case .failed(let reason):
            // Ensure a synchronously failed presentation leaves no active request or pending callback.
            if let existing = activeRequests[input.id], existing.token == token {
                activeRequests.removeValue(forKey: input.id)
            }
            return .rejected(reason.isEmpty ? "presentation_error" : reason)
        }
    }

    func complete(id: String, token: UUID, completion: FaberAppleShareCompletion) {
        guard let active = activeRequests[id], active.token == token else {
            return
        }
        activeRequests.removeValue(forKey: id)

        let event: FaberAppleShareEvent
        if let errorMessage = completion.error {
            event = FaberAppleShareEvent(
                id: active.id,
                sceneID: active.sceneID,
                outcome: "failed",
                completed: false,
                activityType: completion.activityType,
                error: errorMessage.isEmpty ? "presentation_error" : errorMessage
            )
        } else if completion.completed {
            event = FaberAppleShareEvent(
                id: active.id,
                sceneID: active.sceneID,
                outcome: "completed",
                completed: true,
                activityType: completion.activityType,
                error: ""
            )
        } else {
            event = FaberAppleShareEvent(
                id: active.id,
                sceneID: active.sceneID,
                outcome: "cancelled",
                completed: false,
                activityType: completion.activityType,
                error: ""
            )
        }

        eventDispatcher(active.callbackRoute, FaberAppleShare.encodeEvent(event))
    }

    func handleSceneDisconnect(sceneObjectID: ObjectIdentifier?) {
        guard let sceneObjectID else { return }
        let matching = activeRequests.values.filter { entry in
            if let sceneIdentity = entry.sceneIdentity, ObjectIdentifier(sceneIdentity) == sceneObjectID {
                return true
            }
            if let scene = entry.scene, ObjectIdentifier(scene) == sceneObjectID {
                return true
            }
            return false
        }
        for entry in matching {
            activeRequests.removeValue(forKey: entry.id)
            let event = FaberAppleShareEvent(
                id: entry.id,
                sceneID: entry.sceneID,
                outcome: "failed",
                completed: false,
                activityType: "",
                error: "scene_disconnected"
            )
            eventDispatcher(entry.callbackRoute, FaberAppleShare.encodeEvent(event))
        }
    }

    func cancelAll() {
        activeRequests.removeAll()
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
