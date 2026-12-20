import Foundation

/// Cross-Apple Foundation-backed JSON query and encoding helpers backing `apple:json/*` routes.
///
/// Supports dot-separated object keys and numeric array indices (e.g. `"items.0.id"`),
/// matching `faberlang/cloudflare`'s JSON path conventions.
public enum FaberAppleJSON {
    /// Supported single-read operations within a parse-once batch.
    public enum QueryOp: String, Sendable, Equatable {
        case has
        case get
        case len
        case raw
    }

    /// A single dot-path query executed during `batch(json:queries:)`.
    public struct Query: Sendable, Equatable {
        public let op: QueryOp
        public let path: String

        public init(op: QueryOp, path: String) {
            self.op = op
            self.path = path
        }
    }

    private enum LookupResult {
        case missing
        case found(Any)
    }

    private static func parse(_ json: String) -> Any? {
        guard let data = json.data(using: .utf8) else {
            return nil
        }
        return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    private static func traverse(root: Any, path: String) -> LookupResult {
        if path.isEmpty {
            return .found(root)
        }

        var current = root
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

    private static func resolve(json: String, path: String) -> LookupResult {
        guard let root = parse(json) else {
            return .missing
        }
        return traverse(root: root, path: path)
    }

    private static func isJSONBool(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    private static func getString(_ value: Any) -> String {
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

    private static func containerLength(_ value: Any) -> Int {
        if let array = value as? [Any] {
            return array.count
        }
        if let dict = value as? [String: Any] {
            return dict.count
        }
        return 0
    }

    private static func evaluateString(root: Any?, op: QueryOp, path: String) -> String {
        guard let root, case .found(let value) = traverse(root: root, path: path) else {
            switch op {
            case .has: return "false"
            case .get: return ""
            case .len: return "0"
            case .raw: return ""
            }
        }
        switch op {
        case .has:
            return !(value is NSNull) ? "true" : "false"
        case .get:
            return getString(value)
        case .len:
            return String(containerLength(value))
        case .raw:
            return serializeValue(value)
        }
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
        return getString(value)
    }

    /// Length of the array or object at `dotPath` (empty `path` inspects root), or `0` when absent/scalar.
    public static func len(json: String, path: String) -> Int {
        guard case .found(let value) = resolve(json: json, path: path) else {
            return 0
        }
        return containerLength(value)
    }

    /// Re-serialized JSON subtree at `dotPath` (empty `path` inspects root), or `""` when missing.
    public static func raw(json: String, path: String) -> String {
        guard case .found(let value) = resolve(json: json, path: path) else {
            return ""
        }
        return serializeValue(value)
    }

    /// Execute an ordered batch of dot-path reads against a single parse of `json`.
    ///
    /// Returns one string per query in exact input order, preserving duplicates and matching
    /// legacy single-read UTF-8 outputs byte-for-byte:
    /// - `has`: `"true"` or `"false"`
    /// - `get`: extracted scalar/subtree string, or `""` for missing/`null`
    /// - `len`: decimal element/key count, or `"0"` for missing/scalar
    /// - `raw`: re-serialized JSON subtree (`"null"` for JSON null), or `""` for missing
    ///
    /// An empty `queries` array returns `[]` without parsing `json`. Invalid JSON yields
    /// per-item miss defaults for every query. No document state is retained across calls.
    public static func batch(json: String, queries: [Query]) -> [String] {
        if queries.isEmpty {
            return []
        }
        let root = parse(json)
        var results: [String] = []
        results.reserveCapacity(queries.count)
        for query in queries {
            results.append(evaluateString(root: root, op: query.op, path: query.path))
        }
        return results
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
