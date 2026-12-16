import Foundation
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// Cross-Apple clipboard helpers backing `apple:clipboard/*` routes.
public enum FaberAppleClipboard {
    /// Read plain text from the system pasteboard, or empty string if unavailable.
    public static func getText() -> String {
        #if os(macOS)
        return NSPasteboard.general.string(forType: .string) ?? ""
        #elseif os(iOS)
        return UIPasteboard.general.string ?? ""
        #else
        return ""
        #endif
    }

    /// Write plain text to the system pasteboard.
    public static func setText(_ text: String) {
        #if os(macOS)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        #elseif os(iOS)
        UIPasteboard.general.string = text
        #else
        _ = text
        #endif
    }
}
