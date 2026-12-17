import Foundation

/// Cross-Apple Foundation-backed JSON query and encoding helpers backing `apple:json/*` routes.
///
/// Supports dot-separated object keys and numeric array indices (e.g. `"items.0.id"`),
/// matching `faberlang/cloudflare`'s JSON path conventions.
public enum FaberAppleJSON {
    private enum LookupResult {
        case missing
        case found(Any)
    }

    private static func resolve(json: String, path: String) -> LookupResult {
        guard let data = json.data(using: .utf8),
              var current = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        else {
            return .missing
        }

        if path.isEmpty {
            return .found(current)
        }

        for rawSegment in path.split(separator: ".", omittingEmptySubsequences: false) {
            let segment = String(rawSegment)
            if segment.isEmpty {
                return .missing
            }
            if current is NSNull {
                return .missing
            }
            if let array = current as? [Any] {
                guard segment.allSatisfy({ $0.isASCII && $0.isNumber }),
                      let index = Int(segment),
                      index >= 0,
                      index < array.count
                else {
                    return .missing
                }
                current = array[index]
            } else if let dict = current as? [String: Any] {
                guard let next = dict[segment] else {
                    return .missing
                }
                current = next
            } else {
                return .missing
            }
        }

        return .found(current)
    }

    private static func isJSONBool(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    private static func serializeValue(_ value: Any) -> String {
        if value is NSNull {
            return "null"
        }
        if let str = value as? String {
            return quote(str)
        }
        if let num = value as? NSNumber {
            if isJSONBool(num) {
                return num.boolValue ? "true" : "false"
            }
            return num.stringValue
        }
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(
                  withJSONObject: value,
                  options: [.sortedKeys, .withoutEscapingSlashes]
              ),
              let text = String(data: data, encoding: .utf8)
        else {
            return ""
        }
        return text
    }

    /// Whether `dotPath` exists in `json` and resolves to a non-null value.
    public static func has(json: String, path: String) -> Bool {
        guard case .found(let value) = resolve(json: json, path: path) else {
            return false
        }
        return !(value is NSNull)
    }

    /// Extract the value at `dotPath` as a string (scalars as string, objects/arrays as JSON,
    /// missing or `null` as `""`).
    public static func get(json: String, path: String) -> String {
        guard case .found(let value) = resolve(json: json, path: path) else {
            return ""
        }
        if value is NSNull {
            return ""
        }
        if let str = value as? String {
            return str
        }
        if let num = value as? NSNumber {
            if isJSONBool(num) {
                return num.boolValue ? "true" : "false"
            }
            return num.stringValue
        }
        return serializeValue(value)
    }

    /// Length of the array or object at `dotPath` (empty `path` inspects root), or `0` when absent/scalar.
    public static func len(json: String, path: String) -> Int {
        guard case .found(let value) = resolve(json: json, path: path) else {
            return 0
        }
        if let array = value as? [Any] {
            return array.count
        }
        if let dict = value as? [String: Any] {
            return dict.count
        }
        return 0
    }

    /// Re-serialized JSON subtree at `dotPath` (empty `path` inspects root), or `""` when missing.
    public static func raw(json: String, path: String) -> String {
        guard case .found(let value) = resolve(json: json, path: path) else {
            return ""
        }
        return serializeValue(value)
    }

    /// Encode `text` as a properly escaped RFC 8259 JSON string literal including surrounding quotes.
    public static func quote(_ text: String) -> String {
        var out = "\""
        out.reserveCapacity(text.utf8.count + 2)
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x22: out.append("\\\"")
            case 0x5C: out.append("\\\\")
            case 0x08: out.append("\\b")
            case 0x0C: out.append("\\f")
            case 0x0A: out.append("\\n")
            case 0x0D: out.append("\\r")
            case 0x09: out.append("\\t")
            case 0x00 ..< 0x20:
                let hex = String(scalar.value, radix: 16, uppercase: false)
                out.append("\\u")
                if hex.count < 4 {
                    out.append(String(repeating: "0", count: 4 - hex.count))
                }
                out.append(hex)
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        out.append("\"")
        return out
    }
}
