import Foundation
import FaberApple
import FaberRuntime

// Benchmark support comparing baseline `FaberAppleJSON` single reads, the benchmark-only
// `Data`-keyed LRU cache reference prototype (not shipped), and the shipped production
// `FaberAppleJSON.batch(json:queries:)` implementation.
enum SharedJSON {
    enum LookupResult {
        case missing
        case found(Any)
    }

    @inline(__always)
    static func parse(data: Data) -> Any? {
        try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    static func traverse(root: Any, path: String) -> LookupResult {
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

    @inline(__always)
    static func isJSONBool(_ number: NSNumber) -> Bool {
        CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    static func serializeValue(_ value: Any) -> String {
        if value is NSNull {
            return "null"
        }
        if let str = value as? String {
            return FaberAppleJSON.quote(str)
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

    static func evaluate(root: Any?, op: QueryOp, path: String) -> QueryResult {
        guard let root else {
            switch op {
            case .has: return .bool(false)
            case .get: return .text("")
            case .len: return .int(0)
            case .raw: return .text("")
            }
        }
        guard case .found(let value) = traverse(root: root, path: path) else {
            switch op {
            case .has: return .bool(false)
            case .get: return .text("")
            case .len: return .int(0)
            case .raw: return .text("")
            }
        }
        switch op {
        case .has:
            return .bool(!(value is NSNull))
        case .get:
            if value is NSNull { return .text("") }
            if let str = value as? String { return .text(str) }
            if let num = value as? NSNumber {
                if isJSONBool(num) { return .text(num.boolValue ? "true" : "false") }
                return .text(num.stringValue)
            }
            return .text(serializeValue(value))
        case .len:
            if let array = value as? [Any] { return .int(array.count) }
            if let dict = value as? [String: Any] { return .int(dict.count) }
            return .int(0)
        case .raw:
            return .text(serializeValue(value))
        }
    }
}

// MARK: - Variant 1: Baseline (unmodified production FaberAppleJSON)

struct BaselineStats: Encodable {
    var parses: Int = 0
}

final class BaselinePrototype {
    var stats = BaselineStats()

    func resetStats() {
        stats = BaselineStats()
    }

    func query(json: String, op: QueryOp, path: String) -> QueryResult {
        stats.parses += 1
        switch op {
        case .has:
            return .bool(FaberAppleJSON.has(json: json, path: path))
        case .get:
            return .text(FaberAppleJSON.get(json: json, path: path))
        case .len:
            return .int(FaberAppleJSON.len(json: json, path: path))
        case .raw:
            return .text(FaberAppleJSON.raw(json: json, path: path))
        }
    }
}

// MARK: - Variant 2: Byte-exact Data-keyed bounded-byte-budget LRU cache

struct CacheStats: Encodable {
    var parses: Int = 0
    var hits: Int = 0
    var misses: Int = 0
    var evictions: Int = 0
    var oversizeBypasses: Int = 0
    var currentEntries: Int = 0
    var currentBytes: Int = 0
    var peakEntries: Int = 0
    var peakBytes: Int = 0
    let budgetBytes: Int
}

final class DataCachePrototype: @unchecked Sendable {
    private final class Node {
        let key: Data
        let parsed: Any?
        let costBytes: Int
        var prev: Node?
        var next: Node?

        init(key: Data, parsed: Any?, costBytes: Int) {
            self.key = key
            self.parsed = parsed
            self.costBytes = costBytes
        }
    }

    private let lock = NSLock()
    let budgetBytes: Int
    private var entries: [Data: Node] = [:]
    private var head: Node? // most recently used
    private var tail: Node? // least recently used
    private var _stats: CacheStats

    init(budgetBytes: Int) {
        self.budgetBytes = budgetBytes
        self._stats = CacheStats(budgetBytes: budgetBytes)
    }

    func clear() {
        lock.lock()
        entries.removeAll(keepingCapacity: false)
        head = nil
        tail = nil
        _stats = CacheStats(budgetBytes: budgetBytes)
        lock.unlock()
    }

    func resetCountersKeepEntries() {
        lock.lock()
        let curEntries = entries.count
        let curBytes = _stats.currentBytes
        _stats = CacheStats(
            parses: 0,
            hits: 0,
            misses: 0,
            evictions: 0,
            oversizeBypasses: 0,
            currentEntries: curEntries,
            currentBytes: curBytes,
            peakEntries: curEntries,
            peakBytes: curBytes,
            budgetBytes: budgetBytes
        )
        lock.unlock()
    }

    func snapshotStats() -> CacheStats {
        lock.lock()
        let copy = _stats
        lock.unlock()
        return copy
    }

    func lookupOnly(key: Data) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if let node = entries[key] {
            moveToFront(node)
            return true
        }
        return false
    }

    func resolveRoot(json: String) -> Any? {
        let key = Data(json.utf8)
        lock.lock()
        if let node = entries[key] {
            _stats.hits += 1
            moveToFront(node)
            let parsed = node.parsed
            lock.unlock()
            return parsed
        }
        _stats.misses += 1
        _stats.parses += 1
        lock.unlock()

        // Parse outside lock to avoid holding the mutex across Foundation parsing.
        let parsed = SharedJSON.parse(data: key)
        let cost = key.count

        lock.lock()
        defer { lock.unlock() }
        if cost > budgetBytes {
            _stats.oversizeBypasses += 1
            return parsed
        }
        if let existing = entries[key] {
            moveToFront(existing)
            return existing.parsed
        }
        while _stats.currentBytes + cost > budgetBytes, let lru = tail {
            removeNode(lru)
            entries.removeValue(forKey: lru.key)
            _stats.currentBytes -= lru.costBytes
            _stats.currentEntries -= 1
            _stats.evictions += 1
        }
        let node = Node(key: key, parsed: parsed, costBytes: cost)
        entries[key] = node
        insertFront(node)
        _stats.currentBytes += cost
        _stats.currentEntries += 1
        if _stats.currentBytes > _stats.peakBytes {
            _stats.peakBytes = _stats.currentBytes
        }
        if _stats.currentEntries > _stats.peakEntries {
            _stats.peakEntries = _stats.currentEntries
        }
        return parsed
    }

    func query(json: String, op: QueryOp, path: String) -> QueryResult {
        let root = resolveRoot(json: json)
        return SharedJSON.evaluate(root: root, op: op, path: path)
    }

    private func insertFront(_ node: Node) {
        node.prev = nil
        node.next = head
        head?.prev = node
        head = node
        if tail == nil {
            tail = node
        }
    }

    private func removeNode(_ node: Node) {
        let prev = node.prev
        let next = node.next
        if let prev {
            prev.next = next
        } else {
            head = next
        }
        if let next {
            next.prev = prev
        } else {
            tail = prev
        }
        node.prev = nil
        node.next = nil
    }

    private func moveToFront(_ node: Node) {
        if head === node { return }
        removeNode(node)
        insertFront(node)
    }
}

// MARK: - Variant 3: Shipped production FaberAppleJSON.batch

struct BatchStats: Encodable {
    var parses: Int = 0
    var batches: Int = 0
    var queries: Int = 0
}

final class BatchProductionAdapter {
    var stats = BatchStats()

    func resetStats() {
        stats = BatchStats()
    }

    static func toProductionQueries(_ queries: [QuerySpec]) -> [FaberAppleJSON.Query] {
        queries.map { q in
            let op: FaberAppleJSON.QueryOp
            switch q.op {
            case .has: op = .has
            case .get: op = .get
            case .len: op = .len
            case .raw: op = .raw
            }
            return FaberAppleJSON.Query(op: op, path: q.path)
        }
    }

    func queryBatch(json: String, queries: [QuerySpec], prodQueries: [FaberAppleJSON.Query]) -> [String] {
        stats.batches += 1
        if !prodQueries.isEmpty {
            stats.parses += 1
        }
        stats.queries += prodQueries.count
        return FaberAppleJSON.batch(json: json, queries: prodQueries)
    }

    /// Packed `[String]` opener format matching production `apple:json/batch`:
    /// `[json, op0, path0, op1, path1, ...]`.
    static func encodeOpener(json: String, queries: [QuerySpec]) -> [String] {
        var args: [String] = []
        args.reserveCapacity(1 + queries.count * 2)
        args.append(json)
        for q in queries {
            args.append(q.op.rawValue)
            args.append(q.path)
        }
        return args
    }
}

// MARK: - Negative Control ONLY: demonstrates why String-keyed cache corrupts Unicode bytes

final class StringCacheNegativeControl {
    private var entries: [String: Any?] = [:]

    func query(json: String, op: QueryOp, path: String) -> QueryResult {
        let root: Any?
        if let hit = entries[json] {
            root = hit
        } else {
            let parsed = SharedJSON.parse(data: Data(json.utf8))
            entries[json] = parsed
            root = parsed
        }
        return SharedJSON.evaluate(root: root, op: op, path: path)
    }
}
