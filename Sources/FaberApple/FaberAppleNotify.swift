import Foundation
#if canImport(UserNotifications)
import UserNotifications
#endif

#if canImport(UserNotifications)
private final class FaberAppleNotifyDelegate: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var installed = false
    private var actionRoutes: [String: (route: String, payload: String)] = [:]

    func ensureInstalled(on center: UNUserNotificationCenter) {
        lock.lock()
        let needsInstall = !installed
        if needsInstall {
            installed = true
        }
        lock.unlock()
        if needsInstall {
            center.delegate = self
        }
    }

    func registerAction(id: String, route: String, payload: String) {
        guard !route.isEmpty else { return }
        lock.lock()
        actionRoutes[id] = (route: route, payload: payload)
        lock.unlock()
    }

    func removeAction(id: String) {
        lock.lock()
        actionRoutes.removeValue(forKey: id)
        lock.unlock()
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        #if os(macOS) || os(iOS) || os(visionOS)
        completionHandler([.banner, .sound, .list])
        #else
        completionHandler([.sound])
        #endif
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let id = response.notification.request.identifier
        let userInfo = response.notification.request.content.userInfo
        let routeFromInfo = userInfo["faber_action_route"] as? String ?? ""
        let payloadFromInfo = userInfo["faber_payload"] as? String ?? id

        lock.lock()
        let entry = actionRoutes[id]
        lock.unlock()

        let route = entry?.route ?? routeFromInfo
        let payload = entry?.payload ?? payloadFromInfo
        if !route.isEmpty {
            FaberAppleMain.async {
                FaberAppleEvents.dispatch(route: route, payload: payload)
            }
        }
        completionHandler()
    }
}
#endif

/// Normalized cross-Apple user notification authorization status delivered by `apple:notify/get_status`.
public enum FaberAppleNotificationStatus: String, Sendable, Equatable, CaseIterable {
    case authorized
    case provisional
    case ephemeral
    case denied
    case notDetermined = "not_determined"
    case unavailable

    /// Whether notifications are currently permitted to be delivered (`authorized`, `provisional`, or `ephemeral`).
    public var isAllowed: Bool {
        switch self {
        case .authorized, .provisional, .ephemeral:
            return true
        case .denied, .notDetermined, .unavailable:
            return false
        }
    }
}

/// Thread-safe coordinator guaranteeing monotonic snapshot updates, nonblocking `isAllowed()` reads,
/// exact-once serialized main-actor replies, and teardown/late-event suppression for notification status lookups.
final class FaberAppleNotifyCoordinator: @unchecked Sendable {
    typealias SettingsFetcher = @Sendable (
        _ completion: @escaping @Sendable (FaberAppleNotificationStatus) -> Void
    ) -> Void
    typealias SettingsProvider = @Sendable () -> SettingsFetcher?
    typealias DeliverySink = @Sendable (
        _ route: String,
        _ payload: String,
        _ shouldDeliver: @escaping @Sendable () -> Bool
    ) -> Void

    private struct PendingRequest {
        let generation: UInt64
        var completed: Bool
    }

    private let lock = NSLock()
    private var nextGeneration: UInt64 = 0
    private var latestSnapshotGeneration: UInt64 = 0
    private var cachedStatus: FaberAppleNotificationStatus?
    private var activeRequests: [UUID: PendingRequest] = [:]
    private let settingsProvider: SettingsProvider
    private let deliver: DeliverySink

    init(
        settingsProvider: @escaping SettingsProvider,
        deliver: @escaping DeliverySink = { route, payload, shouldDeliver in
            FaberAppleEvents.dispatch(
                route: route,
                payload: payload,
                logCategory: "notify",
                shouldDeliver: shouldDeliver
            )
        }
    ) {
        self.settingsProvider = settingsProvider
        self.deliver = deliver
    }

    var lastKnownStatus: FaberAppleNotificationStatus? {
        lock.lock()
        defer { lock.unlock() }
        return cachedStatus
    }

    func isAllowed() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return cachedStatus?.isAllowed ?? false
    }

    var pendingCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return activeRequests.count
    }

    func reset() {
        lock.lock()
        activeRequests.removeAll()
        cachedStatus = nil
        latestSnapshotGeneration = nextGeneration
        lock.unlock()
    }

    func recordStatus(_ status: FaberAppleNotificationStatus) {
        lock.lock()
        nextGeneration &+= 1
        latestSnapshotGeneration = nextGeneration
        cachedStatus = status
        lock.unlock()
    }

    func recordAuthorizationResult(granted: Bool, hadError: Bool) {
        if granted {
            recordStatus(.authorized)
        } else if !hadError {
            recordStatus(.denied)
        }
    }

    @discardableResult
    func getStatus(callbackRoute rawRoute: String) -> Bool {
        let route = rawRoute.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !route.isEmpty else {
            return false
        }

        let token = UUID()
        lock.lock()
        nextGeneration &+= 1
        let generation = nextGeneration
        activeRequests[token] = PendingRequest(generation: generation, completed: false)
        lock.unlock()

        guard let fetcher = settingsProvider() else {
            complete(token: token, status: .unavailable, route: route)
            return true
        }

        fetcher { [weak self] status in
            self?.complete(token: token, status: status, route: route)
        }
        return true
    }

    private func complete(token: UUID, status: FaberAppleNotificationStatus, route: String) {
        lock.lock()
        guard var request = activeRequests[token], !request.completed else {
            lock.unlock()
            return
        }
        request.completed = true
        activeRequests[token] = request
        if request.generation >= latestSnapshotGeneration {
            latestSnapshotGeneration = request.generation
            cachedStatus = status
        }
        lock.unlock()

        deliver(route, status.rawValue) { [weak self] in
            self?.claim(token) ?? false
        }
    }

    private func claim(_ token: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return activeRequests.removeValue(forKey: token) != nil
    }
}

/// Cross-Apple user notification helpers backing `apple:notify/*` routes.
public enum FaberAppleNotify {
    #if canImport(UserNotifications)
    private static let delegate = FaberAppleNotifyDelegate()

    private static var hasBundleIdentifier: Bool {
        guard let id = Bundle.main.bundleIdentifier, !id.isEmpty else { return false }
        let ext = Bundle.main.bundleURL.pathExtension
        return ext == "app" || ext == "appex"
    }

    private static func ensureDelegateInstalled() -> UNUserNotificationCenter? {
        guard hasBundleIdentifier else { return nil }
        let center = UNUserNotificationCenter.current()
        delegate.ensureInstalled(on: center)
        return center
    }

    static func mapAuthorizationStatus(_ status: UNAuthorizationStatus) -> FaberAppleNotificationStatus {
        switch status {
        case .authorized:
            return .authorized
        case .provisional:
            return .provisional
        case .denied:
            return .denied
        case .notDetermined:
            return .notDetermined
        #if os(iOS)
        case .ephemeral:
            return .ephemeral
        #endif
        @unknown default:
            return .unavailable
        }
    }
    #endif

    private static let coordinator = FaberAppleNotifyCoordinator(
        settingsProvider: {
            #if canImport(UserNotifications)
            guard ensureDelegateInstalled() != nil else { return nil }
            return { completion in
                guard let center = ensureDelegateInstalled() else {
                    completion(.unavailable)
                    return
                }
                center.getNotificationSettings { settings in
                    completion(mapAuthorizationStatus(settings.authorizationStatus))
                }
            }
            #else
            return nil
            #endif
        }
    )

    /// Last known cached notification authorization status without blocking or querying `UNUserNotificationCenter`.
    ///
    /// Returns `nil` on cold start (or after `resetPendingLookups()`) until refreshed by
    /// `getStatus(callbackRoute:)` or `requestAuthorization(callbackRoute:)`.
    public static var lastKnownStatus: FaberAppleNotificationStatus? {
        coordinator.lastKnownStatus
    }

    /// Drop any in-flight or queued `getStatus` callbacks and clear the cached snapshot so late
    /// replies cannot fire after teardown or between tests.
    public static func resetPendingLookups() {
        coordinator.reset()
    }

    static var pendingLookupCount: Int {
        coordinator.pendingCount
    }

    /// Inspect current user notification authorization settings without prompting and deliver exactly
    /// one normalized status string (`"authorized"`, `"provisional"`, `"ephemeral"`, `"denied"`,
    /// `"not_determined"`, or `"unavailable"`) to `callbackRoute` serially on `@MainActor` via `FaberAppleEvents`.
    ///
    /// Returns `false` synchronously without querying or dispatching if `callbackRoute` is empty or whitespace.
    /// When unbundled, missing a notification center, or on platforms without `UserNotifications`,
    /// returns `true` and delivers `"unavailable"` once on `@MainActor`.
    @discardableResult
    public static func getStatus(callbackRoute: String) -> Bool {
        coordinator.getStatus(callbackRoute: callbackRoute)
    }

    /// Request user notification authorization and deliver `"true"` or `"false"` to `callbackRoute`.
    public static func requestAuthorization(callbackRoute: String = "") {
        #if canImport(UserNotifications)
        guard let center = ensureDelegateInstalled() else {
            coordinator.recordStatus(.unavailable)
            if !callbackRoute.isEmpty {
                FaberAppleEvents.dispatch(route: callbackRoute, payload: "false", logCategory: "notify")
            }
            return
        }
        center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
            coordinator.recordAuthorizationResult(granted: granted, hadError: error != nil)
            guard !callbackRoute.isEmpty else { return }
            let result = granted ? "true" : "false"
            FaberAppleEvents.dispatch(route: callbackRoute, payload: result, logCategory: "notify")
        }
        #else
        coordinator.recordStatus(.unavailable)
        if !callbackRoute.isEmpty {
            FaberAppleEvents.dispatch(route: callbackRoute, payload: "false", logCategory: "notify")
        }
        #endif
    }

    /// Return the last known cached notification authorization state without blocking.
    ///
    /// Cold start: returns `false` until refreshed by `getStatus(callbackRoute:)` or
    /// `requestAuthorization(callbackRoute:)`.
    ///
    /// Refresh & authorization changes: never calls `getNotificationSettings`, never blocks, and
    /// never prompts. Changes made in System Settings / Settings are not pushed automatically; call
    /// `getStatus(callbackRoute:)` on launch and lifecycle resume (`"active"`) to refresh.
    @available(*, deprecated, message: "Returns a nonblocking cached snapshot (false on cold start); use getStatus(callbackRoute:) to refresh asynchronously.")
    public static func isAllowed() -> Bool {
        isAllowedSnapshot()
    }

    static func isAllowedSnapshot() -> Bool {
        coordinator.isAllowed()
    }

    /// Post an immediate local notification. If `actionRoute` is non-empty, clicking the notification
    /// dispatches `payload` (defaulting to `id`) to `actionRoute` via `FaberSermo.answer`.
    @discardableResult
    public static func post(
        id: String,
        title: String,
        body: String,
        payload: String = "",
        actionRoute: String = ""
    ) -> Bool {
        #if canImport(UserNotifications)
        guard let center = ensureDelegateInstalled() else { return false }
        let identifier = id.isEmpty ? UUID().uuidString : id
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        #if os(macOS) || os(iOS) || os(watchOS) || os(visionOS)
        content.sound = .default
        #endif
        let effectivePayload = payload.isEmpty ? identifier : payload
        if !actionRoute.isEmpty {
            content.userInfo = [
                "faber_action_route": actionRoute,
                "faber_payload": effectivePayload,
            ]
            delegate.registerAction(id: identifier, route: actionRoute, payload: effectivePayload)
        }
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        center.add(request) { error in
            if let error {
                FaberAppleOS.log("UNUserNotificationCenter.add(\(identifier)) failed: \(error)")
            }
        }
        return true
        #else
        _ = (id, title, body, payload, actionRoute)
        return false
        #endif
    }

    /// Remove a pending and delivered notification by identifier.
    public static func remove(id: String) {
        #if canImport(UserNotifications)
        guard let center = ensureDelegateInstalled() else { return }
        delegate.removeAction(id: id)
        center.removePendingNotificationRequests(withIdentifiers: [id])
        center.removeDeliveredNotifications(withIdentifiers: [id])
        #else
        _ = id
        #endif
    }
}
