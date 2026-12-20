import Foundation
import FaberApple
import FaberRuntime

struct Config: Encodable {
    let iterations: Int
    let warmup: Int
    let cacheBudgetBytes: Int
    let format: String
    let swiftPlatform: String
    let optimizationMode: String
}

struct VariantResult: Encodable {
    let variant: String
    let time: Distribution
    let parsesPerCycle: Int
    let queriesPerCycle: Int
    let totalParses: Int
    let cacheHits: Int?
    let cacheMisses: Int?
    let cacheEvictions: Int?
    let oversizeBypasses: Int?
    let accountedRetainedBytes: Int?
    let accountedPeakBytes: Int?
    let physFootprintDeltaBytes: Int64?
    let speedupVsBaseline: Double
    let checksum: String
}

struct WorkloadReport: Encodable {
    let id: String
    let description: String
    let uniqueDocuments: Int
    let avgDocumentBytes: Int
    let totalDocumentBytes: Int
    let queriesPerCycle: Int
    let queryOpCounts: [String: Int]
    let variants: [VariantResult]
}

struct PhaseResult: Encodable {
    let phase: String
    let documentBytes: Int
    let detail: String
    let time: Distribution
}

struct RouteResult: Encodable {
    let path: String
    let documentBytes: Int
    let queriesPerCycle: Int
    let time: Distribution
    let speedupVsBaselineSermo: Double
}

struct MemoryAmplificationRow: Encodable {
    let label: String
    let documentCount: Int
    let rawInputBytes: Int
    let physFootprintDeltaBytes: Int64
    let amplificationRatio: Double
}

struct BenchmarkReport: Encodable {
    let config: Config
    let parityPassed: Bool
    let parityChecks: Int
    let unicodeEquivStringEqual: Bool
    let unicodeEquivDataDistinct: Bool
    let unicodeEquivOutputBytesDistinct: Bool
    let stringCacheCollidedOnUnicode: Bool
    let phases: [PhaseResult]
    let routes: [RouteResult]
    let memoryAmplification: [MemoryAmplificationRow]
    let workloads: [WorkloadReport]
}

func parseArgs() -> Config {
    var iterations = 120
    var warmup = 15
    var cacheBudgetBytes = 256 * 1024
    var format = "text"

    let args = Array(CommandLine.arguments.dropFirst())
    var i = 0
    while i < args.count {
        let arg = args[i]
        switch arg {
        case "--iterations":
            guard i + 1 < args.count, let n = Int(args[i + 1]), n > 0 else {
                fputs("ERROR: --iterations requires a positive integer\n", stderr)
                exit(2)
            }
            iterations = n
            i += 2
        case "--warmup":
            guard i + 1 < args.count, let n = Int(args[i + 1]), n >= 0 else {
                fputs("ERROR: --warmup requires a non-negative integer\n", stderr)
                exit(2)
            }
            warmup = n
            i += 2
        case "--cache-budget-bytes":
            guard i + 1 < args.count, let n = Int(args[i + 1]), n > 0 else {
                fputs("ERROR: --cache-budget-bytes requires a positive integer\n", stderr)
                exit(2)
            }
            cacheBudgetBytes = n
            i += 2
        case "--format":
            guard i + 1 < args.count, args[i + 1] == "text" || args[i + 1] == "json" else {
                fputs("ERROR: --format requires 'text' or 'json'\n", stderr)
                exit(2)
            }
            format = args[i + 1]
            i += 2
        case "-h", "--help":
            print("""
            Usage: JSONBench [options]

            Options:
              --iterations <N>           Timed iterations per workload (default: 120)
              --warmup <N>               Warmup iterations per workload (default: 15)
              --cache-budget-bytes <N>   Byte-budgeted LRU cache capacity (default: 262144)
              --format <text|json>       Output format (default: text)
            """)
            exit(0)
        default:
            fputs("ERROR: unknown flag '\(arg)'\n", stderr)
            exit(2)
        }
    }

    #if arch(arm64)
    let arch = "arm64"
    #elseif arch(x86_64)
    let arch = "x86_64"
    #else
    let arch = "unknown"
    #endif

    #if DEBUG
    let opt = "debug"
    #else
    let opt = "release (-O)"
    #endif

    return Config(
        iterations: iterations,
        warmup: warmup,
        cacheBudgetBytes: cacheBudgetBytes,
        format: format,
        swiftPlatform: "macOS/\(arch)",
        optimizationMode: opt
    )
}

func validateParity(workloads: [WorkloadFixture], cacheBudgetBytes: Int) -> (
    checks: Int,
    unicodeStringEqual: Bool,
    unicodeDataDistinct: Bool,
    unicodeOutputDistinct: Bool,
    stringCacheCollided: Bool
) {
    let baseline = BaselinePrototype()
    let cache = DataCachePrototype(budgetBytes: cacheBudgetBytes)
    let batch = BatchProductionAdapter()
    var checks = 0

    func batchResultToQueryResult(op: QueryOp, value: String) -> QueryResult {
        switch op {
        case .has:
            return .bool(value == "true")
        case .get, .raw:
            return .text(value)
        case .len:
            return .int(Int(value) ?? 0)
        }
    }

    func assertByteEqual(label: String, doc: String, queries: [QuerySpec]) {
        let baseOut = queries.map { baseline.query(json: doc, op: $0.op, path: $0.path) }
        let cacheOut = queries.map { cache.query(json: doc, op: $0.op, path: $0.path) }
        let prodQueries = BatchProductionAdapter.toProductionQueries(queries)
        let batchRaw = batch.queryBatch(json: doc, queries: queries, prodQueries: prodQueries)
        let batchOut = zip(queries, batchRaw).map { batchResultToQueryResult(op: $0.op, value: $1) }

        guard baseOut.count == cacheOut.count && baseOut.count == batchOut.count else {
            fputs("PARITY FAIL [\(label)]: result count mismatch\n", stderr)
            exit(1)
        }
        for i in 0..<baseOut.count {
            let bBytes = baseOut[i].exactBytes
            let cBytes = cacheOut[i].exactBytes
            let pBytes = batchOut[i].exactBytes
            if bBytes != cBytes {
                fputs("PARITY FAIL [\(label)] q#\(i) (\(queries[i].op.rawValue) '\(queries[i].path)'): data-cache bytes \(cBytes) != baseline bytes \(bBytes)\n", stderr)
                exit(1)
            }
            if bBytes != pBytes {
                fputs("PARITY FAIL [\(label)] q#\(i) (\(queries[i].op.rawValue) '\(queries[i].path)'): batch bytes \(pBytes) != baseline bytes \(bBytes)\n", stderr)
                exit(1)
            }
            checks += 1
        }
    }

    // 1. Validate edge cases (invalid JSON, fragments, escapes, null vs missing, arrays, NFC/NFD).
    for item in BenchFixtures.makeParityEdgeCases() {
        assertByteEqual(label: "edge:\(item.name)", doc: item.json, queries: item.queries)
    }

    // 2. Validate every benchmark workload across all three variants (including alternating NFC/NFD).
    cache.clear()
    for workload in workloads {
        for (docIdx, doc) in workload.documents.enumerated() {
            assertByteEqual(
                label: "workload:\(workload.id)[\(docIdx)]",
                doc: doc,
                queries: workload.queriesPerDocument[docIdx]
            )
        }
    }

    // 3. Explicit NFC vs NFD byte-distinctness check and String-keyed cache negative control.
    let (nfc, nfd) = BenchFixtures.makeUnicodePair()
    let unicodeStringEqual = (nfc == nfd)
    let unicodeDataDistinct = (Data(nfc.utf8) != Data(nfd.utf8))
    let probeQuery = QuerySpec(op: .get, path: "label")
    let nfcBaseBytes = baseline.query(json: nfc, op: probeQuery.op, path: probeQuery.path).exactBytes
    let nfdBaseBytes = baseline.query(json: nfd, op: probeQuery.op, path: probeQuery.path).exactBytes
    let unicodeOutputDistinct = (nfcBaseBytes != nfdBaseBytes)

    // Confirm Data-keyed cache preserves exact bytes on alternating NFC -> NFD -> NFC.
    cache.clear()
    let nfcCached = cache.query(json: nfc, op: probeQuery.op, path: probeQuery.path).exactBytes
    let nfdCached = cache.query(json: nfd, op: probeQuery.op, path: probeQuery.path).exactBytes
    let nfcCachedAgain = cache.query(json: nfc, op: probeQuery.op, path: probeQuery.path).exactBytes
    guard nfcCached == nfcBaseBytes && nfdCached == nfdBaseBytes && nfcCachedAgain == nfcBaseBytes else {
        fputs("PARITY FAIL [unicode_alternating]: data-cache did not preserve NFC/NFD UTF-8 bytes\n", stderr)
        exit(1)
    }

    // Negative control: verify naive String-keyed cache collides on NFD after NFC is cached.
    let strCache = StringCacheNegativeControl()
    _ = strCache.query(json: nfc, op: probeQuery.op, path: probeQuery.path)
    let nfdViaStrCache = strCache.query(json: nfd, op: probeQuery.op, path: probeQuery.path).exactBytes
    let stringCacheCollided = (nfdViaStrCache != nfdBaseBytes) && (nfdViaStrCache == nfcBaseBytes)

    // 4. Verify over-budget single document bypasses cache without evicting warm smaller entries.
    cache.clear()
    let smallWarmDoc = "{\"keep\":true}"
    _ = cache.query(json: smallWarmDoc, op: .has, path: "keep")
    let statsBeforeOver = cache.snapshotStats()
    let overDoc = workloads.first(where: { $0.id == "over_budget_single" })!.documents[0]
    _ = cache.query(json: overDoc, op: .len, path: "records")
    let statsAfterOver = cache.snapshotStats()
    guard statsAfterOver.oversizeBypasses == 1,
          statsAfterOver.evictions == 0,
          statsAfterOver.currentEntries == statsBeforeOver.currentEntries,
          statsAfterOver.currentBytes == statsBeforeOver.currentBytes
    else {
        fputs("PARITY FAIL [over_budget_bypass]: oversize document did not bypass cleanly\n", stderr)
        exit(1)
    }

    return (checks, unicodeStringEqual, unicodeDataDistinct, unicodeOutputDistinct, stringCacheCollided)
}

func runPhaseBreakdowns(config: Config) -> [PhaseResult] {
    let mediumDoc = BenchFixtures.makeRecordDocument(docIndex: 0, recordCount: 40, noteLength: 64)
    let mediumData = Data(mediumDoc.utf8)
    let mediumRoot = SharedJSON.parse(data: mediumData)!
    let mediumWalk = BenchFixtures.makeRecordWalk(sampledIndices: [0, 5, 19, 39])
    let metaValue = { () -> Any in
        if case .found(let v) = SharedJSON.traverse(root: mediumRoot, path: "meta") { return v }
        return [String: Any]()
    }()
    let tagsValue = { () -> Any in
        if case .found(let v) = SharedJSON.traverse(root: mediumRoot, path: "records.0.tags") { return v }
        return [Any]()
    }()
    let labelValue = { () -> Any in
        if case .found(let v) = SharedJSON.traverse(root: mediumRoot, path: "records.0.id") { return v }
        return ""
    }()

    let largeDoc = BenchFixtures.makeRecordDocument(docIndex: 700, recordCount: 60, noteLength: 320, includeLargeSubtree: true)
    let largeData = Data(largeDoc.utf8)
    let largeRoot = SharedJSON.parse(data: largeData)!
    let largeBlobValue = { () -> Any in
        if case .found(let v) = SharedJSON.traverse(root: largeRoot, path: "blob") { return v }
        return [String: Any]()
    }()

    let cache = DataCachePrototype(budgetBytes: config.cacheBudgetBytes)
    _ = cache.resolveRoot(json: mediumDoc)

    var checksum: UInt64 = 14_695_981_039_346_656_037
    let reps = max(config.iterations * 2, 200)
    let warmup = max(config.warmup, 20)

    func benchPhase(name: String, docBytes: Int, detail: String, innerReps: Int = 1, _ body: () -> Void) -> PhaseResult {
        for _ in 0..<warmup {
            for _ in 0..<innerReps { body() }
        }
        var samples: [UInt64] = []
        samples.reserveCapacity(reps)
        for _ in 0..<reps {
            let elapsed = measureNs {
                for _ in 0..<innerReps { body() }
            }
            samples.append(elapsed / UInt64(max(1, innerReps)))
        }
        return PhaseResult(phase: name, documentBytes: docBytes, detail: detail, time: Distribution.compute(samples))
    }

    var results: [PhaseResult] = []
    results.append(benchPhase(name: "key_create", docBytes: mediumData.count, detail: "Data(json.utf8) copy", innerReps: 16) {
        let d = Data(mediumDoc.utf8)
        checksum &+= UInt64(d.count)
    })
    results.append(benchPhase(name: "key_create_and_hash", docBytes: mediumData.count, detail: "Data(json.utf8) + Hasher", innerReps: 8) {
        let d = Data(mediumDoc.utf8)
        var hasher = Hasher()
        hasher.combine(d)
        checksum ^= UInt64(bitPattern: Int64(hasher.finalize()))
    })
    results.append(benchPhase(name: "key_create_and_hash_lg", docBytes: largeData.count, detail: "Data(json.utf8) + Hasher (large doc)", innerReps: 4) {
        let d = Data(largeDoc.utf8)
        var hasher = Hasher()
        hasher.combine(d)
        checksum ^= UInt64(bitPattern: Int64(hasher.finalize()))
    })
    results.append(benchPhase(name: "cache_lookup_hit", docBytes: mediumData.count, detail: "NSLock + dict + LRU touch (pre-built Data)", innerReps: 32) {
        let hit = cache.lookupOnly(key: mediumData)
        fnv1aUpdate(&checksum, bool: hit)
    })
    results.append(benchPhase(name: "json_parse_medium", docBytes: mediumData.count, detail: "JSONSerialization.jsonObject(.fragmentsAllowed)") {
        let root = SharedJSON.parse(data: mediumData)
        checksum &+= root == nil ? 0 : 1
    })
    results.append(benchPhase(name: "traverse_walk_medium", docBytes: mediumData.count, detail: "\(mediumWalk.count) dot-path lookups (no serialize)", innerReps: 8) {
        for q in mediumWalk {
            if case .found = SharedJSON.traverse(root: mediumRoot, path: q.path) {
                checksum &+= 1
            }
        }
    })
    results.append(benchPhase(name: "serialize_scalar_string", docBytes: mediumData.count, detail: "FaberAppleJSON.quote on scalar string", innerReps: 32) {
        if let s = labelValue as? String {
            let out = FaberAppleJSON.quote(s)
            checksum &+= UInt64(out.utf8.count)
        }
    })
    results.append(benchPhase(name: "serialize_small_object", docBytes: mediumData.count, detail: "raw(meta) with .sortedKeys", innerReps: 16) {
        let out = SharedJSON.serializeValue(metaValue)
        checksum &+= UInt64(out.utf8.count)
    })
    results.append(benchPhase(name: "serialize_small_array", docBytes: mediumData.count, detail: "raw(records.0.tags) with .sortedKeys", innerReps: 16) {
        let out = SharedJSON.serializeValue(tagsValue)
        checksum &+= UInt64(out.utf8.count)
    })
    results.append(benchPhase(name: "json_parse_large", docBytes: largeData.count, detail: "JSONSerialization.jsonObject(.fragmentsAllowed)") {
        let root = SharedJSON.parse(data: largeData)
        checksum &+= root == nil ? 0 : 1
    })
    results.append(benchPhase(name: "serialize_large_subtree", docBytes: largeData.count, detail: "raw(blob) with .sortedKeys") {
        let out = SharedJSON.serializeValue(largeBlobValue)
        checksum &+= UInt64(out.utf8.count)
    })

    // Prevent optimizer from eliding loop bodies.
    if checksum == 0xDEAD_BEEF_CAFE_BABE {
        fputs("checksum=\(checksum)\n", stderr)
    }
    return results
}

func runMemoryAmplificationProbe() -> [MemoryAmplificationRow] {
    func probe(label: String, docs: [String]) -> MemoryAmplificationRow {
        let rawBytes = docs.reduce(0) { $0 + $1.utf8.count }
        var holder: [Any] = []
        holder.reserveCapacity(docs.count)
        let before = currentPhysFootprintBytes()
        for doc in docs {
            if let parsed = SharedJSON.parse(data: Data(doc.utf8)) {
                holder.append(parsed)
            }
        }
        let after = currentPhysFootprintBytes()
        let delta = Int64(after) - Int64(before)
        let ratio = rawBytes > 0 ? Double(max(0, delta)) / Double(rawBytes) : 0.0
        // Ensure holder stays live through `after` measurement.
        if holder.count == -1 { fputs("", stderr) }
        holder.removeAll(keepingCapacity: false)
        return MemoryAmplificationRow(
            label: label,
            documentCount: docs.count,
            rawInputBytes: rawBytes,
            physFootprintDeltaBytes: delta,
            amplificationRatio: ratio
        )
    }

    let smallDocs = (0..<256).map { BenchFixtures.makeRecordDocument(docIndex: 900 + $0, recordCount: 6, noteLength: 16) }
    let medDocs = (0..<32).map { BenchFixtures.makeRecordDocument(docIndex: 1200 + $0, recordCount: 36, noteLength: 64) }
    let largeDocs = (0..<4).map { BenchFixtures.makeRecordDocument(docIndex: 1500 + $0, recordCount: 60, noteLength: 320, includeLargeSubtree: true) }
    return [
        probe(label: "small_record_docs", docs: smallDocs),
        probe(label: "medium_record_docs", docs: medDocs),
        probe(label: "large_subtree_docs", docs: largeDocs),
    ]
}

func runWorkloads(workloads: [WorkloadFixture], config: Config) -> [WorkloadReport] {
    var reports: [WorkloadReport] = []
    let cache = DataCachePrototype(budgetBytes: config.cacheBudgetBytes)

    // 2. Cold unique: pre-generate distinct documents per iteration so cache hit rate is genuinely 0%.
    // Wrap warmup and measurement in autoreleasepool so Foundation autoreleased objects don't skew phys_footprint.
    func makeFreshColdBatch(startDocIndex: Int, count: Int) -> ([String], [[QuerySpec]]) {
        let walk = BenchFixtures.makeRecordWalk(sampledIndices: [0, 5, 17, 35])
        let docs = (0..<count).map { BenchFixtures.makeRecordDocument(docIndex: startDocIndex + $0, recordCount: 36, noteLength: 64) }
        return (docs, Array(repeating: walk, count: count))
    }

    for workload in workloads {
        // Scale iterations gently for very heavy workloads so the benchmark stays practical,
        // while still reporting exact repetition counts per workload.
        let reps: Int
        let warmup: Int
        switch workload.id {
        case "cold_unique", "rotating_over_budget":
            reps = max(12, config.iterations / 6)
            warmup = max(2, config.warmup / 5)
        case "large_subtree", "over_budget_single":
            reps = max(20, config.iterations / 4)
            warmup = max(3, config.warmup / 4)
        case "rotating_within_budget":
            reps = max(24, config.iterations / 3)
            warmup = max(4, config.warmup / 3)
        default:
            reps = config.iterations
            warmup = config.warmup
        }

        // For `cold_unique`, give each iteration its own never-before-seen documents.
        let coldWarmupStreams: [([String], [[QuerySpec]])]
        let coldTimedStreams: [([String], [[QuerySpec]])]
        if workload.id == "cold_unique" {
            let docsPerCycle = workload.uniqueDocumentCount
            coldWarmupStreams = (0..<warmup).map { makeFreshColdBatch(startDocIndex: 10_000 + $0 * docsPerCycle, count: docsPerCycle) }
            coldTimedStreams = (0..<reps).map { makeFreshColdBatch(startDocIndex: 50_000 + $0 * docsPerCycle, count: docsPerCycle) }
        } else {
            coldWarmupStreams = []
            coldTimedStreams = []
        }

        // 1. Baseline
        let baseline = BaselinePrototype()
        for r in 0..<warmup {
            let docs = workload.id == "cold_unique" ? coldWarmupStreams[r].0 : workload.documents
            let qs = workload.id == "cold_unique" ? coldWarmupStreams[r].1 : workload.queriesPerDocument
            autoreleasepool {
                for (d, doc) in docs.enumerated() {
                    for q in qs[d] {
                        _ = baseline.query(json: doc, op: q.op, path: q.path)
                    }
                }
            }
        }
        baseline.resetStats()
        var baseSamples: [UInt64] = []
        baseSamples.reserveCapacity(reps)
        var baseChecksum: UInt64 = 14_695_981_039_346_656_037
        for r in 0..<reps {
            let docs = workload.id == "cold_unique" ? coldTimedStreams[r].0 : workload.documents
            let qs = workload.id == "cold_unique" ? coldTimedStreams[r].1 : workload.queriesPerDocument
            var iterChecksum: UInt64 = 14_695_981_039_346_656_037
            let elapsed = measureNs {
                autoreleasepool {
                    for (d, doc) in docs.enumerated() {
                        for q in qs[d] {
                            baseline.query(json: doc, op: q.op, path: q.path).updateChecksum(&iterChecksum)
                        }
                    }
                }
            }
            baseSamples.append(elapsed)
            baseChecksum = iterChecksum
        }
        let baseDist = Distribution.compute(baseSamples)
        let baseP50 = max(1.0, Double(baseDist.p50Ns))

        // 2. Data-keyed bounded-byte-budget LRU cache
        cache.clear()
        let memBeforeCache = currentPhysFootprintBytes()
        for r in 0..<warmup {
            let docs = workload.id == "cold_unique" ? coldWarmupStreams[r].0 : workload.documents
            let qs = workload.id == "cold_unique" ? coldWarmupStreams[r].1 : workload.queriesPerDocument
            autoreleasepool {
                for (d, doc) in docs.enumerated() {
                    for q in qs[d] {
                        _ = cache.query(json: doc, op: q.op, path: q.path)
                    }
                }
            }
        }
        cache.resetCountersKeepEntries()
        var cacheSamples: [UInt64] = []
        cacheSamples.reserveCapacity(reps)
        var cacheChecksum: UInt64 = 14_695_981_039_346_656_037
        for r in 0..<reps {
            let docs = workload.id == "cold_unique" ? coldTimedStreams[r].0 : workload.documents
            let qs = workload.id == "cold_unique" ? coldTimedStreams[r].1 : workload.queriesPerDocument
            var iterChecksum: UInt64 = 14_695_981_039_346_656_037
            let elapsed = measureNs {
                autoreleasepool {
                    for (d, doc) in docs.enumerated() {
                        for q in qs[d] {
                            cache.query(json: doc, op: q.op, path: q.path).updateChecksum(&iterChecksum)
                        }
                    }
                }
            }
            cacheSamples.append(elapsed)
            cacheChecksum = iterChecksum
        }
        let memAfterCache = currentPhysFootprintBytes()
        let cacheStats = cache.snapshotStats()
        let cacheDist = Distribution.compute(cacheSamples)
        cache.clear()

        // 3. Shipped production parse-once batch (`FaberAppleJSON.batch`)
        let batch = BatchProductionAdapter()
        let prodQueriesFor = { (qs: [[QuerySpec]]) -> [[FaberAppleJSON.Query]] in
            qs.map { BatchProductionAdapter.toProductionQueries($0) }
        }
        let staticProdQs = prodQueriesFor(workload.queriesPerDocument)
        let coldWarmupProdQs = coldWarmupStreams.map { prodQueriesFor($0.1) }
        let coldTimedProdQs = coldTimedStreams.map { prodQueriesFor($0.1) }
        for r in 0..<warmup {
            let docs = workload.id == "cold_unique" ? coldWarmupStreams[r].0 : workload.documents
            let qs = workload.id == "cold_unique" ? coldWarmupStreams[r].1 : workload.queriesPerDocument
            let pqs = workload.id == "cold_unique" ? coldWarmupProdQs[r] : staticProdQs
            autoreleasepool {
                for (d, doc) in docs.enumerated() {
                    _ = batch.queryBatch(json: doc, queries: qs[d], prodQueries: pqs[d])
                }
            }
        }
        batch.resetStats()
        var batchSamples: [UInt64] = []
        batchSamples.reserveCapacity(reps)
        var batchChecksum: UInt64 = 14_695_981_039_346_656_037
        let memBeforeBatch = currentPhysFootprintBytes()
        for r in 0..<reps {
            let docs = workload.id == "cold_unique" ? coldTimedStreams[r].0 : workload.documents
            let qs = workload.id == "cold_unique" ? coldTimedStreams[r].1 : workload.queriesPerDocument
            let pqs = workload.id == "cold_unique" ? coldTimedProdQs[r] : staticProdQs
            var iterChecksum: UInt64 = 14_695_981_039_346_656_037
            let elapsed = measureNs {
                autoreleasepool {
                    for (d, doc) in docs.enumerated() {
                        let results = batch.queryBatch(json: doc, queries: qs[d], prodQueries: pqs[d])
                        for (idx, value) in results.enumerated() {
                            switch qs[d][idx].op {
                            case .has: fnv1aUpdate(&iterChecksum, bool: value == "true")
                            case .get, .raw: fnv1aUpdate(&iterChecksum, string: value)
                            case .len: fnv1aUpdate(&iterChecksum, int: Int(value) ?? 0)
                            }
                        }
                    }
                }
            }
            batchSamples.append(elapsed)
            batchChecksum = iterChecksum
        }
        let memAfterBatch = currentPhysFootprintBytes()
        let batchDist = Distribution.compute(batchSamples)

        // Final checksum parity gate across timed runs!
        guard baseChecksum == cacheChecksum && baseChecksum == batchChecksum else {
            fputs("CHECKSUM FAIL [\(workload.id)]: timed output checksums diverged\n", stderr)
            exit(1)
        }

        let variantResults = [
            VariantResult(
                variant: "baseline",
                time: baseDist,
                parsesPerCycle: baseline.stats.parses / reps,
                queriesPerCycle: workload.totalQueriesPerCycle,
                totalParses: baseline.stats.parses,
                cacheHits: nil,
                cacheMisses: nil,
                cacheEvictions: nil,
                oversizeBypasses: nil,
                accountedRetainedBytes: 0,
                accountedPeakBytes: 0,
                physFootprintDeltaBytes: 0,
                speedupVsBaseline: 1.0,
                checksum: String(format: "%016llx", baseChecksum)
            ),
            VariantResult(
                variant: "data-cache",
                time: cacheDist,
                parsesPerCycle: cacheStats.parses / reps,
                queriesPerCycle: workload.totalQueriesPerCycle,
                totalParses: cacheStats.parses,
                cacheHits: cacheStats.hits,
                cacheMisses: cacheStats.misses,
                cacheEvictions: cacheStats.evictions,
                oversizeBypasses: cacheStats.oversizeBypasses,
                accountedRetainedBytes: cacheStats.currentBytes,
                accountedPeakBytes: cacheStats.peakBytes,
                physFootprintDeltaBytes: Int64(memAfterCache) - Int64(memBeforeCache),
                speedupVsBaseline: baseP50 / max(1.0, Double(cacheDist.p50Ns)),
                checksum: String(format: "%016llx", cacheChecksum)
            ),
            VariantResult(
                variant: "batch",
                time: batchDist,
                parsesPerCycle: batch.stats.parses / reps,
                queriesPerCycle: workload.totalQueriesPerCycle,
                totalParses: batch.stats.parses,
                cacheHits: nil,
                cacheMisses: nil,
                cacheEvictions: nil,
                oversizeBypasses: nil,
                accountedRetainedBytes: 0,
                accountedPeakBytes: 0,
                physFootprintDeltaBytes: Int64(memAfterBatch) - Int64(memBeforeBatch),
                speedupVsBaseline: baseP50 / max(1.0, Double(batchDist.p50Ns)),
                checksum: String(format: "%016llx", batchChecksum)
            ),
        ]

        reports.append(
            WorkloadReport(
                id: workload.id,
                description: workload.description,
                uniqueDocuments: workload.uniqueDocumentCount,
                avgDocumentBytes: workload.averageDocumentBytes,
                totalDocumentBytes: workload.totalDocumentBytes,
                queriesPerCycle: workload.totalQueriesPerCycle,
                queryOpCounts: workload.queryOpCounts,
                variants: variantResults
            )
        )
    }

    return reports
}

// Measure real shipped `FaberAppleHost` dynamic dispatch & `FaberSermo` route overhead,
// including native `[String]` batch returns via `readValue([String].self)`.
func runRouteBenchmarks(config: Config) -> [RouteResult] {
    FaberSermo.reset()
    let host = FaberAppleHost()
    host.install()
    defer { FaberSermo.reset() }

    let mediumDoc = BenchFixtures.makeRecordDocument(docIndex: 0, recordCount: 40, noteLength: 64)
    let walk = BenchFixtures.makeRecordWalk(sampledIndices: [0, 5, 19, 39])
    let tinyDoc = "{\"ok\":true,\"id\":\"a\"}"
    let tinyWalk: [QuerySpec] = [
        QuerySpec(op: .has, path: "ok"),
        QuerySpec(op: .get, path: "id"),
    ]
    let packedMediumOpener = BatchProductionAdapter.encodeOpener(json: mediumDoc, queries: walk)
    let packedTinyOpener = BatchProductionAdapter.encodeOpener(json: tinyDoc, queries: tinyWalk)

    var checksum: UInt64 = 14_695_981_039_346_656_037
    let reps = config.iterations
    let warmup = config.warmup

    func sample(_ body: () throws -> Void) -> Distribution {
        for _ in 0..<warmup { try? body() }
        var times: [UInt64] = []
        times.reserveCapacity(reps)
        for _ in 0..<reps {
            times.append(measureNs { try? body() })
        }
        return Distribution.compute(times)
    }

    let tinyDirect = sample {
        for _ in 0..<20 {
            for q in tinyWalk {
                switch q.op {
                case .has: fnv1aUpdate(&checksum, bool: FaberAppleJSON.has(json: tinyDoc, path: q.path))
                case .get: fnv1aUpdate(&checksum, string: FaberAppleJSON.get(json: tinyDoc, path: q.path))
                case .len: fnv1aUpdate(&checksum, int: FaberAppleJSON.len(json: tinyDoc, path: q.path))
                case .raw: fnv1aUpdate(&checksum, string: FaberAppleJSON.raw(json: tinyDoc, path: q.path))
                }
            }
        }
    }
    let tinyDispatch = sample {
        for _ in 0..<20 {
            for q in tinyWalk {
                let route = "apple:json/\(q.op.rawValue)"
                _ = try host.dispatch(route: route, opener: [tinyDoc, q.path])
            }
        }
    }
    let tinySermo = sample {
        for _ in 0..<20 {
            for q in tinyWalk {
                let route = "@faberlang/apple:json/\(q.op.rawValue)"
                let conv = FaberSermo.open(route, opener: [tinyDoc, q.path])
                switch q.op {
                case .has: fnv1aUpdate(&checksum, bool: try conv.readBool())
                case .get, .raw: fnv1aUpdate(&checksum, string: try conv.readText())
                case .len: fnv1aUpdate(&checksum, int: try conv.readInt())
                }
            }
        }
    }
    let tinySermoBatch = sample {
        for _ in 0..<20 {
            let values = try FaberSermo.open("@faberlang/apple:json/batch", opener: packedTinyOpener).readValue([String].self)
            for s in values { fnv1aUpdate(&checksum, string: s) }
        }
    }

    let medDirectBase = sample {
        for q in walk {
            switch q.op {
            case .has: fnv1aUpdate(&checksum, bool: FaberAppleJSON.has(json: mediumDoc, path: q.path))
            case .get: fnv1aUpdate(&checksum, string: FaberAppleJSON.get(json: mediumDoc, path: q.path))
            case .len: fnv1aUpdate(&checksum, int: FaberAppleJSON.len(json: mediumDoc, path: q.path))
            case .raw: fnv1aUpdate(&checksum, string: FaberAppleJSON.raw(json: mediumDoc, path: q.path))
            }
        }
    }
    let medSermoBase = sample {
        for q in walk {
            let route = "@faberlang/apple:json/\(q.op.rawValue)"
            let conv = FaberSermo.open(route, opener: [mediumDoc, q.path])
            switch q.op {
            case .has: fnv1aUpdate(&checksum, bool: try conv.readBool())
            case .get, .raw: fnv1aUpdate(&checksum, string: try conv.readText())
            case .len: fnv1aUpdate(&checksum, int: try conv.readInt())
            }
        }
    }
    let medSermoBatch = sample {
        let values = try FaberSermo.open("@faberlang/apple:json/batch", opener: packedMediumOpener).readValue([String].self)
        for s in values { fnv1aUpdate(&checksum, string: s) }
    }
    let medSermoBatchWithEncode = sample {
        let opener = BatchProductionAdapter.encodeOpener(json: mediumDoc, queries: walk)
        let values = try FaberSermo.open("@faberlang/apple:json/batch", opener: opener).readValue([String].self)
        for s in values { fnv1aUpdate(&checksum, string: s) }
    }

    // Install warm cache-backed single-read handlers (benchmark-only reference; not shipped).
    let cache = DataCachePrototype(budgetBytes: config.cacheBudgetBytes)
    _ = cache.resolveRoot(json: mediumDoc)
    FaberSermo.registerRoute("@faberlang/apple:json/has") { opener in
        let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: "@faberlang/apple:json/has")
        if case .bool(let b) = cache.query(json: args[0], op: .has, path: args[1]) { return b }
        return false
    }
    FaberSermo.registerRoute("@faberlang/apple:json/get") { opener in
        let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: "@faberlang/apple:json/get")
        if case .text(let s) = cache.query(json: args[0], op: .get, path: args[1]) { return s }
        return ""
    }
    FaberSermo.registerRoute("@faberlang/apple:json/len") { opener in
        let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: "@faberlang/apple:json/len")
        if case .int(let n) = cache.query(json: args[0], op: .len, path: args[1]) { return n }
        return 0
    }
    FaberSermo.registerRoute("@faberlang/apple:json/raw") { opener in
        let args: [String] = try FaberSermo.decodeOpener(opener, as: [String].self, route: "@faberlang/apple:json/raw")
        if case .text(let s) = cache.query(json: args[0], op: .raw, path: args[1]) { return s }
        return ""
    }
    let medSermoCacheWarm = sample {
        for q in walk {
            let route = "@faberlang/apple:json/\(q.op.rawValue)"
            let conv = FaberSermo.open(route, opener: [mediumDoc, q.path])
            switch q.op {
            case .has: fnv1aUpdate(&checksum, bool: try conv.readBool())
            case .get, .raw: fnv1aUpdate(&checksum, string: try conv.readText())
            case .len: fnv1aUpdate(&checksum, int: try conv.readInt())
            }
        }
    }

    // Reinstall real host and sanity-check shipped route byte-for-byte against single-read baseline.
    host.install()
    let routeCheck = try! FaberSermo.open("@faberlang/apple:json/batch", opener: packedMediumOpener).readValue([String].self)
    guard routeCheck.count == walk.count else {
        fputs("PARITY FAIL [route_batch_native]: count mismatch\n", stderr)
        exit(1)
    }
    for (idx, q) in walk.enumerated() {
        let expected: String
        switch q.op {
        case .has: expected = FaberAppleJSON.has(json: mediumDoc, path: q.path) ? "true" : "false"
        case .get: expected = FaberAppleJSON.get(json: mediumDoc, path: q.path)
        case .len: expected = String(FaberAppleJSON.len(json: mediumDoc, path: q.path))
        case .raw: expected = FaberAppleJSON.raw(json: mediumDoc, path: q.path)
        }
        if Array(routeCheck[idx].utf8) != Array(expected.utf8) {
            fputs("PARITY FAIL [route_batch_native]: byte mismatch at query #\(idx)\n", stderr)
            exit(1)
        }
    }

    if checksum == 0xDEAD_BEEF_CAFE_BABE {
        fputs("checksum=\(checksum)\n", stderr)
    }

    let tinyBaseP50 = max(1.0, Double(tinySermo.p50Ns))
    let medBaseP50 = max(1.0, Double(medSermoBase.p50Ns))

    return [
        RouteResult(
            path: "tiny_direct_x20",
            documentBytes: tinyDoc.utf8.count,
            queriesPerCycle: tinyWalk.count * 20,
            time: tinyDirect,
            speedupVsBaselineSermo: tinyBaseP50 / max(1.0, Double(tinyDirect.p50Ns))
        ),
        RouteResult(
            path: "tiny_host_dispatch_x20",
            documentBytes: tinyDoc.utf8.count,
            queriesPerCycle: tinyWalk.count * 20,
            time: tinyDispatch,
            speedupVsBaselineSermo: tinyBaseP50 / max(1.0, Double(tinyDispatch.p50Ns))
        ),
        RouteResult(
            path: "tiny_sermo_single_x20",
            documentBytes: tinyDoc.utf8.count,
            queriesPerCycle: tinyWalk.count * 20,
            time: tinySermo,
            speedupVsBaselineSermo: 1.0
        ),
        RouteResult(
            path: "tiny_sermo_batch_native_x20",
            documentBytes: tinyDoc.utf8.count,
            queriesPerCycle: tinyWalk.count * 20,
            time: tinySermoBatch,
            speedupVsBaselineSermo: tinyBaseP50 / max(1.0, Double(tinySermoBatch.p50Ns))
        ),
        RouteResult(
            path: "medium_direct_baseline",
            documentBytes: mediumDoc.utf8.count,
            queriesPerCycle: walk.count,
            time: medDirectBase,
            speedupVsBaselineSermo: medBaseP50 / max(1.0, Double(medDirectBase.p50Ns))
        ),
        RouteResult(
            path: "medium_sermo_baseline",
            documentBytes: mediumDoc.utf8.count,
            queriesPerCycle: walk.count,
            time: medSermoBase,
            speedupVsBaselineSermo: 1.0
        ),
        RouteResult(
            path: "medium_sermo_data_cache_warm",
            documentBytes: mediumDoc.utf8.count,
            queriesPerCycle: walk.count,
            time: medSermoCacheWarm,
            speedupVsBaselineSermo: medBaseP50 / max(1.0, Double(medSermoCacheWarm.p50Ns))
        ),
        RouteResult(
            path: "medium_sermo_batch_preencoded",
            documentBytes: mediumDoc.utf8.count,
            queriesPerCycle: walk.count,
            time: medSermoBatch,
            speedupVsBaselineSermo: medBaseP50 / max(1.0, Double(medSermoBatch.p50Ns))
        ),
        RouteResult(
            path: "medium_sermo_batch_with_encode",
            documentBytes: mediumDoc.utf8.count,
            queriesPerCycle: walk.count,
            time: medSermoBatchWithEncode,
            speedupVsBaselineSermo: medBaseP50 / max(1.0, Double(medSermoBatchWithEncode.p50Ns))
        ),
    ]
}

func printTextReport(_ report: BenchmarkReport) {
    print("== Apple JSON Read Benchmark ==")
    print("Platform: \(report.config.swiftPlatform) | Mode: \(report.config.optimizationMode)")
    print("Config: iterations=\(report.config.iterations) warmup=\(report.config.warmup) cache_budget=\(formatBytes(report.config.cacheBudgetBytes))")
    print("Parity: PASSED (\(report.parityChecks) byte-exact query checks across baseline, data-cache, and batch)")
    print("Unicode check: NFC==NFD(String)=\(report.unicodeEquivStringEqual) | DataDistinct=\(report.unicodeEquivDataDistinct) | OutputBytesDistinct=\(report.unicodeEquivOutputBytesDistinct) | StringCacheCollided=\(report.stringCacheCollidedOnUnicode)")
    print("")

    print("-- Phase Breakdowns --")
    print("phase                      doc_size        min         p50         p95         max  detail")
    for p in report.phases {
        let name = p.phase.padding(toLength: 24, withPad: " ", startingAt: 0)
        let size = formatBytes(p.documentBytes).padding(toLength: 10, withPad: " ", startingAt: 0)
        print("\(name) \(size) \(formatUs(p.time.minUs)) \(formatUs(p.time.p50Us)) \(formatUs(p.time.p95Us)) \(formatUs(p.time.maxUs))  \(p.detail)")
    }
    print("")

    print("-- Route / Dispatch Overhead --")
    print("path                             doc_size  q/cyc        min         p50         p95         max  vs_sermo_base")
    for r in report.routes {
        let name = r.path.padding(toLength: 32, withPad: " ", startingAt: 0)
        let size = formatBytes(r.documentBytes).padding(toLength: 9, withPad: " ", startingAt: 0)
        let q = String(format: "%5d", r.queriesPerCycle)
        print("\(name) \(size) \(q) \(formatUs(r.time.minUs)) \(formatUs(r.time.p50Us)) \(formatUs(r.time.p95Us)) \(formatUs(r.time.maxUs))  \(formatRatio(r.speedupVsBaselineSermo))")
    }
    print("")

    print("-- Parsed Object-Graph Memory Amplification (phys_footprint) --")
    print("label                 docs   raw_input   phys_delta  ratio")
    for row in report.memoryAmplification {
        let name = row.label.padding(toLength: 21, withPad: " ", startingAt: 0)
        let docs = String(format: "%4d", row.documentCount)
        let raw = formatBytes(row.rawInputBytes).padding(toLength: 11, withPad: " ", startingAt: 0)
        let delta = formatSignedBytes(row.physFootprintDeltaBytes).padding(toLength: 11, withPad: " ", startingAt: 0)
        print("\(name) \(docs)  \(raw) \(delta) \(formatRatio(row.amplificationRatio))")
    }
    print("")

    print("-- Workload Comparisons (baseline vs benchmark-only cache vs shipped batch, byte-parity validated) --")
    for w in report.workloads {
        let ops = "has=\(w.queryOpCounts["has"] ?? 0) get=\(w.queryOpCounts["get"] ?? 0) len=\(w.queryOpCounts["len"] ?? 0) raw=\(w.queryOpCounts["raw"] ?? 0)"
        print("\n[\(w.id)] \(w.description)")
        print("  docs=\(w.uniqueDocuments) avg_doc=\(formatBytes(w.avgDocumentBytes)) total_docs=\(formatBytes(w.totalDocumentBytes)) q/cycle=\(w.queriesPerCycle) (\(ops)) reps=\(w.variants.first?.time.samples ?? 0)")
        print("  variant      parses/cyc         min         p50         p95         max  speedup  acct_mem      phys_delta  cache(h/m/ev/ov)")
        for v in w.variants {
            let name = v.variant.padding(toLength: 11, withPad: " ", startingAt: 0)
            let parses = String(format: "%10d", v.parsesPerCycle)
            let acct = formatBytes(v.accountedRetainedBytes ?? 0).padding(toLength: 12, withPad: " ", startingAt: 0)
            let phys = formatSignedBytes(v.physFootprintDeltaBytes ?? 0).padding(toLength: 11, withPad: " ", startingAt: 0)
            let cacheInfo: String
            if let h = v.cacheHits, let m = v.cacheMisses, let ev = v.cacheEvictions, let ov = v.oversizeBypasses {
                cacheInfo = "\(h)/\(m)/\(ev)/\(ov)"
            } else {
                cacheInfo = "-"
            }
            print("  \(name) \(parses) \(formatUs(v.time.minUs)) \(formatUs(v.time.p50Us)) \(formatUs(v.time.p95Us)) \(formatUs(v.time.maxUs))  \(formatRatio(v.speedupVsBaseline).padding(toLength: 7, withPad: " ", startingAt: 0))  \(acct) \(phys) \(cacheInfo)")
        }
    }
}

let config = parseArgs()
let workloads = BenchFixtures.buildWorkloads(cacheBudgetBytes: config.cacheBudgetBytes)

// 1. Validate byte parity across all variants BEFORE running any timing loops.
let parity = validateParity(workloads: workloads, cacheBudgetBytes: config.cacheBudgetBytes)

// 2. Run isolated phase, route, memory amplification, and workload benchmarks.
let phases = runPhaseBreakdowns(config: config)
let routes = runRouteBenchmarks(config: config)
let memoryAmp = runMemoryAmplificationProbe()
let workloadReports = runWorkloads(workloads: workloads, config: config)

let report = BenchmarkReport(
    config: config,
    parityPassed: true,
    parityChecks: parity.checks,
    unicodeEquivStringEqual: parity.unicodeStringEqual,
    unicodeEquivDataDistinct: parity.unicodeDataDistinct,
    unicodeEquivOutputBytesDistinct: parity.unicodeOutputDistinct,
    stringCacheCollidedOnUnicode: parity.stringCacheCollided,
    phases: phases,
    routes: routes,
    memoryAmplification: memoryAmp,
    workloads: workloadReports
)

if config.format == "json" {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(report)
    print(String(data: data, encoding: .utf8)!)
} else {
    printTextReport(report)
}
