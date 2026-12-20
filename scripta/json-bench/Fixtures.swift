import Foundation

enum QueryOp: String, CaseIterable, Encodable {
    case has
    case get
    case len
    case raw
}

struct QuerySpec: Encodable {
    let op: QueryOp
    let path: String
}

enum QueryResult: Equatable {
    case bool(Bool)
    case text(String)
    case int(Int)

    /// Exact byte-level representation used for strict parity validation (never Swift String `==`).
    var exactBytes: [UInt8] {
        switch self {
        case .bool(let flag):
            return Array((flag ? "b:1" : "b:0").utf8)
        case .text(let str):
            var bytes: [UInt8] = [0x74, 0x3A] // "t:"
            bytes.append(contentsOf: str.utf8)
            return bytes
        case .int(let num):
            return Array("i:\(num)".utf8)
        }
    }

    func updateChecksum(_ hash: inout UInt64) {
        switch self {
        case .bool(let flag):
            fnv1aUpdate(&hash, bool: flag)
        case .text(let str):
            fnv1aUpdate(&hash, string: str)
        case .int(let num):
            fnv1aUpdate(&hash, int: num)
        }
    }
}

struct WorkloadFixture {
    let id: String
    let description: String
    let documents: [String]
    let queriesPerDocument: [[QuerySpec]]

    var uniqueDocumentCount: Int { documents.count }
    var totalDocumentBytes: Int { documents.reduce(0) { $0 + $1.utf8.count } }
    var averageDocumentBytes: Int {
        documents.isEmpty ? 0 : totalDocumentBytes / documents.count
    }
    var totalQueriesPerCycle: Int { queriesPerDocument.reduce(0) { $0 + $1.count } }
    var queryOpCounts: [String: Int] {
        var counts: [String: Int] = ["has": 0, "get": 0, "len": 0, "raw": 0]
        for list in queriesPerDocument {
            for q in list {
                counts[q.op.rawValue, default: 0] += 1
            }
        }
        return counts
    }
}

enum BenchFixtures {
    /// Generates a deterministic JSON record-list document with nested objects, arrays,
    /// booleans, ints, floats, nulls, and escaped/Unicode text.
    static func makeRecordDocument(
        docIndex: Int,
        recordCount: Int,
        noteLength: Int = 48,
        includeLargeSubtree: Bool = false
    ) -> String {
        let padding = String(repeating: "a", count: max(0, noteLength))
        var out = String()
        out.reserveCapacity(recordCount * (220 + noteLength) + (includeLargeSubtree ? 20_000 : 256))
        out.append("{\"schema\":2,\"doc_id\":\"doc_\(docIndex)\",\"ok\":true,\"empty\":null,")
        out.append("\"meta\":{\"source\":\"sync\",\"attempt\":\(docIndex % 7),\"ratio\":3.25,\"flag\":\(docIndex % 2 == 0 ? "true" : "false")},")
        out.append("\"records\":[")
        for i in 0..<recordCount {
            if i > 0 { out.append(",") }
            let active = (i + docIndex) % 2 == 0
            let hasNote = i % 4 != 3
            out.append("{\"id\":\"rec_\(docIndex)_\(i)\",\"seq\":\(i),\"score\":\(String(format: "%.2f", Double(i) * 1.25 + 0.5)),")
            out.append("\"active\":\(active ? "true" : "false"),")
            if hasNote {
                out.append("\"note\":\"entry \\\"\(i)\\\" \(padding)\",")
            } else {
                out.append("\"note\":null,")
            }
            out.append("\"tags\":[\"t\(i % 5)\",\"g\((i + docIndex) % 3)\"],")
            out.append("\"nested\":{\"label\":\"L\(i)\",\"count\":\(i * 3),\"valid\":\(i % 3 == 0 ? "true" : "false")}}")
        }
        out.append("]")
        if includeLargeSubtree {
            out.append(",\"blob\":{")
            for k in 0..<24 {
                if k > 0 { out.append(",") }
                out.append("\"k\(String(format: "%02d", k))\":[")
                for j in 0..<12 {
                    if j > 0 { out.append(",") }
                    out.append("{\"n\":\(j + k),\"s\":\"val_\(k)_\(j)_\(padding)\"}")
                }
                out.append("]")
            }
            out.append("}")
        }
        out.append("}")
        return out
    }

    /// Standard identical record-walk query sequence covering `has`, `get`, `len`, and `raw`.
    static func makeRecordWalk(sampledIndices: [Int], includeMissing: Bool = true, includeBlob: Bool = false) -> [QuerySpec] {
        var queries: [QuerySpec] = [
            QuerySpec(op: .has, path: "ok"),
            QuerySpec(op: .has, path: "empty"),
            QuerySpec(op: .get, path: "doc_id"),
            QuerySpec(op: .get, path: "meta.attempt"),
            QuerySpec(op: .get, path: "meta.ratio"),
            QuerySpec(op: .get, path: "meta.flag"),
            QuerySpec(op: .len, path: ""),
            QuerySpec(op: .len, path: "records"),
            QuerySpec(op: .raw, path: "meta"),
        ]
        for idx in sampledIndices {
            queries.append(QuerySpec(op: .has, path: "records.\(idx).id"))
            queries.append(QuerySpec(op: .has, path: "records.\(idx).note"))
            queries.append(QuerySpec(op: .get, path: "records.\(idx).id"))
            queries.append(QuerySpec(op: .get, path: "records.\(idx).score"))
            queries.append(QuerySpec(op: .get, path: "records.\(idx).active"))
            queries.append(QuerySpec(op: .get, path: "records.\(idx).note"))
            queries.append(QuerySpec(op: .len, path: "records.\(idx).tags"))
            queries.append(QuerySpec(op: .raw, path: "records.\(idx).tags"))
            queries.append(QuerySpec(op: .raw, path: "records.\(idx).nested"))
        }
        if includeMissing {
            queries.append(QuerySpec(op: .has, path: "records.99999.id"))
            queries.append(QuerySpec(op: .get, path: "records.nope.id"))
            queries.append(QuerySpec(op: .len, path: "missing.branch"))
            queries.append(QuerySpec(op: .raw, path: "empty"))
            queries.append(QuerySpec(op: .raw, path: "missing.branch"))
        }
        if includeBlob {
            queries.append(QuerySpec(op: .len, path: "blob"))
            queries.append(QuerySpec(op: .raw, path: "blob.k00"))
            queries.append(QuerySpec(op: .raw, path: "blob"))
        }
        return queries
    }

    /// Alternating NFC (U+00E9) and NFD (U+0065 U+0301) Unicode-equivalent JSON documents
    /// with distinct UTF-8 byte payloads.
    static func makeUnicodePair() -> (nfc: String, nfd: String) {
        let nfcWord = "caf\u{00E9}"           // UTF-8: 63 61 66 C3 A9
        let nfdWord = "cafe\u{0301}"          // UTF-8: 63 61 66 65 CC 81
        let nfc = "{\"label\":\"\(nfcWord)\",\"ok\":true,\"items\":[{\"name\":\"\(nfcWord)\",\"n\":1},{\"name\":\"na\u{00EF}ve\",\"n\":2}],\"note\":\"re\u{0301}sum\u{00E9}\"}"
        let nfd = "{\"label\":\"\(nfdWord)\",\"ok\":true,\"items\":[{\"name\":\"\(nfdWord)\",\"n\":1},{\"name\":\"nai\u{0308}ve\",\"n\":2}],\"note\":\"re\u{0301}sume\u{0301}\"}"
        return (nfc, nfd)
    }

    /// Additional parity edge-case corpus (invalid JSON, fragments, nulls, escapes, numbers, booleans, arrays).
    static func makeParityEdgeCases() -> [(name: String, json: String, queries: [QuerySpec])] {
        let (nfc, nfd) = makeUnicodePair()
        let complexDoc = """
        {
          "ok": true,
          "off": false,
          "zero": 0,
          "one": 1,
          "neg": -42,
          "ratio": 3.5,
          "empty": null,
          "escaped": "hi \\"faber\\" \\\\\\n\\t\\u0007https://a/b — 🚀",
          "nested": { "z": 1, "a": 2, "title": "Salve" },
          "items": [
            { "id": "r1", "tags": ["a", "b"] },
            { "id": "r2", "tags": [] }
          ]
        }
        """
        let complexQueries: [QuerySpec] = [
            QuerySpec(op: .has, path: ""),
            QuerySpec(op: .has, path: "ok"),
            QuerySpec(op: .has, path: "off"),
            QuerySpec(op: .has, path: "empty"),
            QuerySpec(op: .has, path: "missing"),
            QuerySpec(op: .has, path: "nested..a"),
            QuerySpec(op: .has, path: "items.0.id"),
            QuerySpec(op: .has, path: "items.9.id"),
            QuerySpec(op: .has, path: "items.-1.id"),
            QuerySpec(op: .has, path: "items.nope"),
            QuerySpec(op: .has, path: "items.0.id.deeper"),
            QuerySpec(op: .get, path: "ok"),
            QuerySpec(op: .get, path: "off"),
            QuerySpec(op: .get, path: "zero"),
            QuerySpec(op: .get, path: "one"),
            QuerySpec(op: .get, path: "neg"),
            QuerySpec(op: .get, path: "ratio"),
            QuerySpec(op: .get, path: "empty"),
            QuerySpec(op: .get, path: "escaped"),
            QuerySpec(op: .get, path: "nested"),
            QuerySpec(op: .get, path: "items.0.tags.1"),
            QuerySpec(op: .get, path: "items.0.tags.2"),
            QuerySpec(op: .get, path: "missing"),
            QuerySpec(op: .len, path: ""),
            QuerySpec(op: .len, path: "items"),
            QuerySpec(op: .len, path: "items.0.tags"),
            QuerySpec(op: .len, path: "items.1.tags"),
            QuerySpec(op: .len, path: "nested"),
            QuerySpec(op: .len, path: "nested.title"),
            QuerySpec(op: .len, path: "missing"),
            QuerySpec(op: .raw, path: ""),
            QuerySpec(op: .raw, path: "nested"),
            QuerySpec(op: .raw, path: "escaped"),
            QuerySpec(op: .raw, path: "empty"),
            QuerySpec(op: .raw, path: "missing"),
            QuerySpec(op: .raw, path: "items.0.tags"),
            // Duplicates in one batch verify order and repeatability.
            QuerySpec(op: .get, path: "items.0.id"),
            QuerySpec(op: .get, path: "items.0.id"),
        ]
        let unicodeQueries: [QuerySpec] = [
            QuerySpec(op: .has, path: "label"),
            QuerySpec(op: .get, path: "label"),
            QuerySpec(op: .get, path: "items.0.name"),
            QuerySpec(op: .get, path: "items.1.name"),
            QuerySpec(op: .get, path: "note"),
            QuerySpec(op: .len, path: "items"),
            QuerySpec(op: .raw, path: "items.0"),
            QuerySpec(op: .raw, path: ""),
        ]
        return [
            ("complex", complexDoc, complexQueries),
            ("unicode_nfc", nfc, unicodeQueries),
            ("unicode_nfd", nfd, unicodeQueries),
            ("invalid_json", "{not valid", [
                QuerySpec(op: .has, path: "ok"),
                QuerySpec(op: .get, path: "ok"),
                QuerySpec(op: .len, path: ""),
                QuerySpec(op: .raw, path: ""),
            ]),
            ("empty_string", "", [
                QuerySpec(op: .has, path: ""),
                QuerySpec(op: .get, path: ""),
                QuerySpec(op: .len, path: ""),
                QuerySpec(op: .raw, path: ""),
            ]),
            ("fragment_string", "\"salve\"", [
                QuerySpec(op: .has, path: ""),
                QuerySpec(op: .get, path: ""),
                QuerySpec(op: .len, path: ""),
                QuerySpec(op: .raw, path: ""),
            ]),
            ("fragment_bool", "true", [
                QuerySpec(op: .has, path: ""),
                QuerySpec(op: .get, path: ""),
                QuerySpec(op: .len, path: ""),
                QuerySpec(op: .raw, path: ""),
            ]),
            ("fragment_null", "null", [
                QuerySpec(op: .has, path: ""),
                QuerySpec(op: .get, path: ""),
                QuerySpec(op: .len, path: ""),
                QuerySpec(op: .raw, path: ""),
            ]),
            ("fragment_number", "42", [
                QuerySpec(op: .has, path: ""),
                QuerySpec(op: .get, path: ""),
                QuerySpec(op: .len, path: ""),
                QuerySpec(op: .raw, path: ""),
            ]),
            ("root_array", "[1, true, null, {\"a\":2}]", [
                QuerySpec(op: .has, path: "0"),
                QuerySpec(op: .has, path: "2"),
                QuerySpec(op: .get, path: "1"),
                QuerySpec(op: .get, path: "3.a"),
                QuerySpec(op: .len, path: ""),
                QuerySpec(op: .raw, path: ""),
                QuerySpec(op: .raw, path: "3"),
            ]),
        ]
    }

    static func buildWorkloads(cacheBudgetBytes: Int) -> [WorkloadFixture] {
        // 1. Hot repeat: one medium ~12-16 KiB document walked repeatedly (50 queries per walk).
        let hotDoc = makeRecordDocument(docIndex: 0, recordCount: 40, noteLength: 64)
        let hotWalk = makeRecordWalk(sampledIndices: [0, 5, 19, 39])

        // 2. Cold unique: 32 distinct documents (~12 KiB each), each walked once per cycle.
        let coldDocs = (0..<32).map { makeRecordDocument(docIndex: 100 + $0, recordCount: 36, noteLength: 64) }
        let coldWalk = makeRecordWalk(sampledIndices: [0, 5, 17, 35])

        // 3. Rotating within budget: choose doc count so total raw UTF-8 bytes comfortably fit under budget.
        let sampleRotDoc = makeRecordDocument(docIndex: 200, recordCount: 36, noteLength: 64)
        let rotDocBytes = max(1, sampleRotDoc.utf8.count)
        let withinCount = max(2, min(8, (cacheBudgetBytes * 6 / 10) / rotDocBytes))
        let withinDocs = (0..<withinCount).map { makeRecordDocument(docIndex: 200 + $0, recordCount: 36, noteLength: 64) }
        let withinWalk = makeRecordWalk(sampledIndices: [0, 5, 17, 35])

        // 4. Rotating over budget: total raw UTF-8 bytes intentionally exceed cache budget (~2x).
        let overCount = max(withinCount + 4, ((cacheBudgetBytes * 2) / rotDocBytes) + 2)
        let cappedOverCount = min(overCount, 64)
        let overDocs = (0..<cappedOverCount).map { makeRecordDocument(docIndex: 400 + $0, recordCount: 36, noteLength: 64) }
        let overWalk = makeRecordWalk(sampledIndices: [0, 5, 17, 35])

        // 5. Large subtree (within budget when budget >= ~180 KiB): tests serialization dominance (`raw` on `blob`).
        let largeDoc = makeRecordDocument(docIndex: 700, recordCount: 60, noteLength: 320, includeLargeSubtree: true)
        let largeWalk = makeRecordWalk(sampledIndices: [0, 15, 30, 59], includeBlob: true)

        // 6. Over-budget single document: guaranteed strictly larger than `cacheBudgetBytes`.
        let targetOverSingleBytes = cacheBudgetBytes + max(65_536, cacheBudgetBytes / 2)
        var overSingleRecordCount = 120
        var overSingleNoteLength = max(256, targetOverSingleBytes / (overSingleRecordCount * 2))
        var overSingleDoc = makeRecordDocument(docIndex: 800, recordCount: overSingleRecordCount, noteLength: overSingleNoteLength)
        while overSingleDoc.utf8.count <= cacheBudgetBytes {
            overSingleRecordCount += 40
            overSingleNoteLength += 256
            overSingleDoc = makeRecordDocument(docIndex: 800, recordCount: overSingleRecordCount, noteLength: overSingleNoteLength)
        }
        let overSingleWalk = makeRecordWalk(
            sampledIndices: [0, overSingleRecordCount / 3, (overSingleRecordCount * 2) / 3, overSingleRecordCount - 1]
        )

        // 7. Unicode-equivalent documents with distinct UTF-8 payloads (NFC vs NFD alternating).
        let (nfcDoc, nfdDoc) = makeUnicodePair()
        let unicodeWalk: [QuerySpec] = [
            QuerySpec(op: .has, path: "label"),
            QuerySpec(op: .has, path: "items.0.name"),
            QuerySpec(op: .get, path: "label"),
            QuerySpec(op: .get, path: "items.0.name"),
            QuerySpec(op: .get, path: "items.1.name"),
            QuerySpec(op: .get, path: "note"),
            QuerySpec(op: .len, path: ""),
            QuerySpec(op: .len, path: "items"),
            QuerySpec(op: .raw, path: "items.0"),
            QuerySpec(op: .raw, path: ""),
        ]

        return [
            WorkloadFixture(
                id: "hot_repeat",
                description: "Single medium record-list document walked repeatedly",
                documents: [hotDoc],
                queriesPerDocument: [hotWalk]
            ),
            WorkloadFixture(
                id: "cold_unique",
                description: "Unique record-list documents, each walked once (0% cache reuse)",
                documents: coldDocs,
                queriesPerDocument: Array(repeating: coldWalk, count: coldDocs.count)
            ),
            WorkloadFixture(
                id: "rotating_within_budget",
                description: "Rotating working set fitting within cache budget (100% warm hit rate)",
                documents: withinDocs,
                queriesPerDocument: Array(repeating: withinWalk, count: withinDocs.count)
            ),
            WorkloadFixture(
                id: "rotating_over_budget",
                description: "Rotating working set exceeding cache budget (LRU thrash / 0% hit rate)",
                documents: overDocs,
                queriesPerDocument: Array(repeating: overWalk, count: overDocs.count)
            ),
            WorkloadFixture(
                id: "large_subtree",
                description: "Large document with nested subtree `raw` re-serialization",
                documents: [largeDoc],
                queriesPerDocument: [largeWalk]
            ),
            WorkloadFixture(
                id: "over_budget_single",
                description: "Single document exceeding cache budget (bypasses insertion)",
                documents: [overSingleDoc],
                queriesPerDocument: [overSingleWalk]
            ),
            WorkloadFixture(
                id: "unicode_equiv",
                description: "Alternating NFC and NFD Unicode-equivalent documents (distinct UTF-8 bytes)",
                documents: [nfcDoc, nfdDoc],
                queriesPerDocument: [unicodeWalk, unicodeWalk]
            ),
        ]
    }
}
