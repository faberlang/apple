import Foundation

/// Thread-safe, `Sendable` `UserDefaults` wrapper backing `apple:defaults/*` routes.
///
/// Stores only the optional suite name so instances can be shared freely across
/// Swift 6 concurrency domains while delegating thread-safe reads/writes to
/// Foundation's `UserDefaults`.
public struct FaberAppleDefaults: Sendable {
    public let suiteName: String?

    public init(suiteName: String? = nil) {
        self.suiteName = suiteName
    }

    private func store() -> UserDefaults {
        if let suiteName, let suite = UserDefaults(suiteName: suiteName) {
            return suite
        }
        return .standard
    }

    public func getString(_ key: String) -> String {
        store().string(forKey: key) ?? ""
    }

    public func setString(_ key: String, _ value: String) {
        store().set(value, forKey: key)
    }

    public func getBool(_ key: String) -> Bool {
        store().bool(forKey: key)
    }

    public func setBool(_ key: String, _ value: Bool) {
        store().set(value, forKey: key)
    }

    public func getInt(_ key: String) -> Int {
        store().integer(forKey: key)
    }

    public func setInt(_ key: String, _ value: Int) {
        store().set(value, forKey: key)
    }

    public func remove(_ key: String) {
        store().removeObject(forKey: key)
    }
}
