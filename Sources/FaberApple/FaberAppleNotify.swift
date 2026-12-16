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

/// Cross-Apple user notification helpers backing `apple:notify/*` routes.
public enum FaberAppleNotify {
    #if canImport(UserNotifications)
    private static let delegate = FaberAppleNotifyDelegate()

    private static var hasBundleIdentifier: Bool {
        guard let id = Bundle.main.bundleIdentifier, !id.isEmpty else { return false }
        #if os(macOS)
        return Bundle.main.bundleURL.pathExtension == "app"
        #else
        return true
        #endif
    }

    private static func ensureDelegateInstalled() -> UNUserNotificationCenter? {
        guard hasBundleIdentifier else { return nil }
        let center = UNUserNotificationCenter.current()
        delegate.ensureInstalled(on: center)
        return center
    }
    #endif

    /// Request user notification authorization and deliver `"true"` or `"false"` to `callbackRoute`.
    public static func requestAuthorization(callbackRoute: String = "") {
        #if canImport(UserNotifications)
        guard let center = ensureDelegateInstalled() else {
            if !callbackRoute.isEmpty {
                FaberAppleEvents.dispatch(route: callbackRoute, payload: "false")
            }
            return
        }
        center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            guard !callbackRoute.isEmpty else { return }
            let result = granted ? "true" : "false"
            FaberAppleMain.async {
                FaberAppleEvents.dispatch(route: callbackRoute, payload: result)
            }
        }
        #else
        if !callbackRoute.isEmpty {
            FaberAppleEvents.dispatch(route: callbackRoute, payload: "false")
        }
        #endif
    }

    /// Synchronously check whether user notifications are currently authorized.
    public static func isAllowed() -> Bool {
        #if canImport(UserNotifications)
        guard let center = ensureDelegateInstalled() else { return false }
        let semaphore = DispatchSemaphore(value: 0)
        final class Box: @unchecked Sendable {
            var allowed = false
        }
        let box = Box()
        center.getNotificationSettings { settings in
            switch settings.authorizationStatus {
            case .authorized, .provisional:
                box.allowed = true
            #if os(iOS)
            case .ephemeral:
                box.allowed = true
            #endif
            default:
                box.allowed = false
            }
            semaphore.signal()
        }
        _ = semaphore.wait(timeout: .now() + .seconds(2))
        return box.allowed
        #else
        return false
        #endif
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
