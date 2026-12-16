import Foundation
#if os(macOS)
import AppKit
#elseif os(iOS) || os(tvOS) || os(visionOS)
import UIKit
#endif

/// Cross-Apple URL opening helper backing `apple:url/open`.
public enum FaberAppleURL {
    /// Open a URL with the system handler.
    ///
    /// On iOS, tvOS, and visionOS the system open call is dispatched asynchronously
    /// onto `@MainActor`; the return value indicates whether `rawURL` parsed as a
    /// valid URL with a non-empty scheme.
    @discardableResult
    public static func open(_ rawURL: String) -> Bool {
        guard let url = URL(string: rawURL), let scheme = url.scheme, !scheme.isEmpty else {
            return false
        }
        #if os(macOS)
        return NSWorkspace.shared.open(url)
        #elseif os(iOS) || os(tvOS) || os(visionOS)
        Task { @MainActor in
            _ = await UIApplication.shared.open(url)
        }
        return true
        #else
        return false
        #endif
    }
}
