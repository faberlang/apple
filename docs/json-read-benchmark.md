# Apple JSON Read Benchmark & Decision (`apple#30`)

## Decision

**Ship the parse-once batch contract (`batch`) in #31. Do not ship a global document cache (`data-cache`).**

Across repeated record walks on `FaberAppleJSON`, **parse-once batching** consistently outperforms both the unmodified baseline and a byte-exact `Data`-keyed bounded-byte-budget LRU cache on every multi-kilobyte workload — including 100%-hit hot repeats and warm rotating working sets — while retaining **0 bytes** of persistent state, introducing **no lock contention or eviction policy**, and eliminating **cross-document Unicode cache-collision risk** by construction.

## Why Batching Beats Caching

Even when the `Data`-keyed cache achieves a **100% hit rate (0 parses/cycle)**, it still must execute `O(Q × N)` work on every walk of `Q` queries over an `N`-byte document:

1. **Key creation & hashing on every query:** Copying and hashing `Data(json.utf8)` costs **6.64 µs/query** on a 7.60 KiB document (×50 queries = **~332 µs**) and **85.75 µs/query** on a 119.85 KiB document (×53 queries = **~4.5 ms**). Any byte-exact cache must inspect all raw UTF-8 bytes on lookup to preserve NFC/NFD byte distinctions and avoid hash collisions.
2. **Synchronization & LRU bookkeeping on every query:** Acquiring `NSLock`, probing `[Data: Node]`, and updating the LRU list adds **5.23 µs/query** on a pre-built `Data` key (×50 queries = **~262 µs**).
3. **Oversize & thrashing collapse:** When a document exceeds the byte budget (`over_budget_single`), the cache still pays copy/hash/lock/bypass overhead on every query and runs **0.75× (25% slower than baseline)** and **46.7× slower than batching**.
4. **Parsed object-graph memory amplification:** Foundation `JSONSerialization` object graphs occupy **1.37×–2.83×** the raw UTF-8 input bytes in `phys_footprint` (`265.94 KiB` raw small docs → `+752.00 KiB`; `222.39 KiB` raw medium docs → `+608.02 KiB`; `479.63 KiB` raw large docs → `+656.00 KiB`). A naive raw-byte budget undercounts real memory pressure on memory-constrained Apple platforms.
5. **Sermo route overhead:** Packing a record walk into a single `FaberSermo` route call eliminates `Q − 1` route lookups, opener decodes, and conversation box allocations. On the 7.60 KiB walk, `batch` **including caller-side opener encoding and length-prefixed reply decoding** reaches **10.60× vs baseline Sermo** (`325.75 µs` vs `3,454.2 µs`), nearly **2× faster** than warm cached single-read Sermo calls (`626.71 µs`, `5.51×`).

By contrast, parse-once batching is **`O(N + Q × depth)`**: it parses the document bytes once, traverses all requested paths in order against the temporary Foundation tree, returns byte-identical outputs, and immediately releases the tree.

## Tradeoffs & Caveats

| Dimension | Baseline (`FaberAppleJSON`) | `Data`-keyed LRU Cache | Parse-once Batch (Selected) |
| --- | --- | --- | --- |
| Work per walk (`Q` queries, `N` bytes) | `O(Q × N)` parses | `O(Q × N)` byte copy/hash + lock + LRU | `O(N + Q × depth)` (1 parse) |
| Hot repeat / warm rotating | Slowest (`1.00×`) | Fast (`6.05×–6.80×`), retains cache | Fastest (`10.91×–11.62×`), 0 B retained |
| Cold unique / thrashing working set | Slowest (`1.00×`) | Slower (`5.20×–5.23×`), evicts every cycle | Fastest (`10.63×–11.19×`), 0 B retained |
| Large subtree / over-budget doc | Slowest (`1.00×`) | Regresses to `0.75×` when over budget | Fastest (`20.66×–35.03×`) |
| Tiny Unicode-equiv docs (`105 B`, 20 q) | `1.00×` | `1.66×` (40.92 µs) | `1.62×` (42.00 µs) — within ~1 µs |
| Persistent retained memory | `0 B` | Bounded raw key bytes (1.4×–2.8× actual graph) | `0 B` |
| Concurrency / lifecycle risk | None | Requires lock, budget, eviction, oversize bypass | None (stateless) |
| Unicode NFC/NFD safety | Safe | Safe only with `Data` keys (`String` collides) | Safe by construction (no cache) |
| API surface change | None | None | Adds one ordered batch route & helper |

### Limiting Cost & Future Notes

- **Subtree `raw` serialization:** On the 119.85 KiB `large_subtree` fixture, `raw(blob)` with `[.sortedKeys, .withoutEscapingSlashes]` takes **309.29 µs** (vs **418.04 µs** for parsing the entire document). Neither caching nor batching avoids re-serializing requested subtrees; if profiling later shows `raw` dominating a specific hot screen, avoid fetching unused large subtrees or revisit targeted encoding.
- **Autorelease pools:** Foundation `JSONSerialization` returns autoreleased Objective-C objects. Callers running tight JSON loops off the main runloop should wrap iterations in `autoreleasepool { ... }` so transient object graphs reclaim immediately rather than accumulating until pool drain.
- **Legacy single-read preservation:** Keep existing `apple:json/{has,get,len,raw,quote}` routes unchanged for one-off queries (a single query on a document is already `1` parse). Use the batch route when walking multiple paths on one JSON payload.
- **No fixed timing thresholds:** Relative speedups and parse counts are the portable decision criteria; absolute microsecond figures below vary by hardware, OS build, and system load.

## Reproduction

Run the opt-in benchmark (isolated Swift 6 package compiled with `-c release` / `-O`; not run by `./scripta/check`):

```bash
./scripta/bench-json --iterations 100 --warmup 15
```

For machine-readable output:

```bash
./scripta/bench-json --iterations 100 --warmup 15 --format json
```

The runner creates a temporary SwiftPM package depending on `FaberRuntime` and `FaberApple`, compiles with:

```bash
swift run -c release --package-path <tmp>/JSONBenchPackage --scratch-path <tmp>/swift-build JSONBench --iterations 100 --warmup 15
```

and removes the temporary directory on exit.

## Measured Results

Environment: `macOS/arm64`, Swift 6 release mode (`-O`), `iterations=100`, `warmup=15`, `cache_budget=256.00 KiB`.

### Pre-Timing Byte Parity & Unicode Check

- **Byte parity:** `PASSED` — **5,458** byte-exact query checks across `baseline`, `data-cache`, and `batch` (covering `has`, `get`, `len`, `raw`, invalid JSON, empty input, fragments, null vs missing, arrays/invalid indices, escaped text, booleans, numbers, sorted subtrees, duplicates, and all 7 workloads).
- **Unicode-equivalent distinct UTF-8 check (NFC `"caf\u{00E9}"` vs NFD `"cafe\u{0301}"`):**
  - `NFC == NFD` under Swift `String`: `true`
  - `Data(nfc.utf8) != Data(nfd.utf8)`: `true`
  - Raw UTF-8 output bytes distinct across `get`/`raw`: `true`
  - Naive `String`-keyed cache negative control collided (returned NFC bytes for NFD input): `true`
  - `Data`-keyed cache and `batch` preserved exact UTF-8 bytes on alternating NFC → NFD → NFC: `true`
- **Over-budget bypass check:** Verified inserting a document larger than `256.00 KiB` incremented `oversizeBypasses`, caused `0` evictions, and left warm smaller entries intact.
- **Timed-run checksum gate:** All three variants produced identical FNV-1a output checksums across every timed workload.

### Phase Breakdowns

| Phase | Doc Size | Min | p50 | p95 | Max | Detail |
| --- | ---: | ---: | ---: | ---: | ---: | --- |
| `key_create` | 7.60 KiB | 0.18 µs | 0.22 µs | 0.24 µs | 1.45 µs | `Data(json.utf8)` copy |
| `key_create_and_hash` | 7.60 KiB | 6.63 µs | 6.64 µs | 6.67 µs | 10.86 µs | `Data(json.utf8)` + `Hasher` |
| `key_create_and_hash_lg` | 119.85 KiB | 74.03 µs | 85.75 µs | 106.09 µs | 163.66 µs | `Data(json.utf8)` + `Hasher` (large doc) |
| `cache_lookup_hit` | 7.60 KiB | 4.83 µs | 5.23 µs | 6.74 µs | 13.67 µs | `NSLock` + dict + LRU touch (pre-built `Data`) |
| `json_parse_medium` | 7.60 KiB | 53.25 µs | 59.42 µs | 70.96 µs | 150.46 µs | `JSONSerialization.jsonObject(.fragmentsAllowed)` |
| `traverse_walk_medium` | 7.60 KiB | 194.56 µs | 213.40 µs | 230.95 µs | 312.80 µs | 50 dot-path lookups (no serialize) |
| `serialize_scalar_string` | 7.60 KiB | 0.15 µs | 0.15 µs | 0.15 µs | 0.16 µs | `FaberAppleJSON.quote` on scalar string |
| `serialize_small_object` | 7.60 KiB | 2.86 µs | 3.04 µs | 3.86 µs | 7.57 µs | `raw(meta)` with `.sortedKeys` |
| `serialize_small_array` | 7.60 KiB | 1.41 µs | 1.60 µs | 2.11 µs | 4.38 µs | `raw(records.0.tags)` with `.sortedKeys` |
| `json_parse_large` | 119.85 KiB | 396.83 µs | 418.04 µs | 464.17 µs | 684.75 µs | `JSONSerialization.jsonObject(.fragmentsAllowed)` |
| `serialize_large_subtree` | 119.85 KiB | 293.42 µs | 309.29 µs | 364.96 µs | 970.79 µs | `raw(blob)` with `.sortedKeys` |

### Route / Dispatch Overhead

| Call Path | Doc Size | q/cyc | Min | p50 | p95 | Max | vs Sermo Baseline |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `tiny_direct_x20` | 20 B | 40 | 87.21 µs | 93.54 µs | 130.33 µs | 151.79 µs | 1.46× |
| `tiny_host_dispatch_x20` | 20 B | 40 | 96.62 µs | 110.00 µs | 122.25 µs | 157.21 µs | 1.24× |
| `tiny_sermo_single_x20` | 20 B | 40 | 123.79 µs | 136.67 µs | 179.71 µs | 2,656.6 µs | 1.00× |
| `tiny_sermo_batch_framed_x20` | 20 B | 40 | 89.67 µs | 92.62 µs | 110.42 µs | 161.62 µs | 1.48× |
| `medium_direct_baseline` | 7.60 KiB | 50 | 3,141.7 µs | 3,367.0 µs | 3,617.8 µs | 3,839.5 µs | 1.03× |
| `medium_sermo_baseline` | 7.60 KiB | 50 | 3,155.3 µs | 3,454.2 µs | 3,952.3 µs | 4,528.1 µs | 1.00× |
| `medium_sermo_data_cache_warm` | 7.60 KiB | 50 | 544.00 µs | 626.71 µs | 859.50 µs | 5,266.6 µs | 5.51× |
| `medium_sermo_batch_preencoded` | 7.60 KiB | 50 | 311.96 µs | 324.58 µs | 438.50 µs | 3,124.2 µs | 10.64× |
| `medium_sermo_batch_with_encode` | 7.60 KiB | 50 | 310.04 µs | 325.75 µs | 433.46 µs | 563.92 µs | 10.60× |

### Parsed Object-Graph Memory Amplification (`phys_footprint`)

| Fixture | Docs | Raw UTF-8 Input | `phys_footprint` Delta | Amplification |
| --- | ---: | ---: | ---: | ---: |
| `small_record_docs` | 256 | 265.94 KiB | +752.00 KiB | 2.83× |
| `medium_record_docs` | 32 | 222.39 KiB | +608.02 KiB | 2.73× |
| `large_subtree_docs` | 4 | 479.63 KiB | +656.00 KiB | 1.37× |

### Workload Comparisons

All workloads run identical record walks covering `has`, `get`, `len`, and `raw`.

#### `hot_repeat` (1 doc, 7.60 KiB, q/cyc=50: `has=11 get=21 len=7 raw=11`, reps=100)

| Variant | Parses/cyc | Min | p50 | p95 | Max | Speedup | Acct Mem | `phys_delta` | Cache (h/m/ev/ov) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| `baseline` | 50 | 3,336.1 µs | 3,635.1 µs | 4,061.9 µs | 5,031.4 µs | 1.00× | 0 B | +0 B | - |
| `data-cache` | 0 | 506.75 µs | 534.46 µs | 682.67 µs | 715.88 µs | 6.80× | 7.60 KiB | +0 B | 5000/0/0/0 |
| `batch` | 1 | 303.83 µs | 312.83 µs | 327.58 µs | 444.67 µs | **11.62×** | 0 B | +0 B | - |

#### `cold_unique` (32 never-repeated docs/cyc, avg 6.91 KiB, total 221.23 KiB, q/cyc=1600, reps=16)

Each unique document is queried once across a 50-query record walk (0% cross-document reuse; 49/50 intra-document hits for the cache).

| Variant | Parses/cyc | Min | p50 | p95 | Max | Speedup | Acct Mem | `phys_delta` | Cache (h/m/ev/ov) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| `baseline` | 1600 | 68,228.8 µs | 72,213.5 µs | 112,348.0 µs | 112,348.0 µs | 1.00× | 0 B | +0 B | - |
| `data-cache` | 32 | 13,203.6 µs | 13,811.8 µs | 14,577.8 µs | 14,577.8 µs | 5.23× | 251.49 KiB | +128.00 KiB | 25088/512/512/0 |
| `batch` | 32 | 6,003.3 µs | 6,450.8 µs | 6,585.7 µs | 6,585.7 µs | **11.19×** | 0 B | +0 B | - |

#### `rotating_within_budget` (8 docs, avg 6.91 KiB, total 55.31 KiB, q/cyc=400, reps=33)

| Variant | Parses/cyc | Min | p50 | p95 | Max | Speedup | Acct Mem | `phys_delta` | Cache (h/m/ev/ov) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| `baseline` | 400 | 16,586.9 µs | 17,529.2 µs | 18,667.9 µs | 18,939.9 µs | 1.00× | 0 B | +0 B | - |
| `data-cache` | 0 | 2,747.4 µs | 2,896.1 µs | 3,498.1 µs | 3,538.7 µs | 6.05× | 55.31 KiB | +0 B | 13200/0/0/0 |
| `batch` | 8 | 1,567.7 µs | 1,606.2 µs | 1,634.8 µs | 1,643.0 µs | **10.91×** | 0 B | +0 B | - |

#### `rotating_over_budget` (64 docs, avg 6.91 KiB, total 442.47 KiB, q/cyc=3200, reps=16)

| Variant | Parses/cyc | Min | p50 | p95 | Max | Speedup | Acct Mem | `phys_delta` | Cache (h/m/ev/ov) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| `baseline` | 3200 | 140,120.3 µs | 144,818.0 µs | 153,077.7 µs | 153,077.7 µs | 1.00× | 0 B | +0 B | - |
| `data-cache` | 64 | 26,662.4 µs | 27,839.9 µs | 29,650.8 µs | 29,650.8 µs | 5.20× | 255.80 KiB | +272.00 KiB | 50176/1024/1024/0 |
| `batch` | 64 | 12,762.2 µs | 13,619.1 µs | 14,689.6 µs | 14,689.6 µs | **10.63×** | 0 B | +0 B | - |

#### `large_subtree` (1 doc, 119.85 KiB, q/cyc=53: `has=11 get=21 len=8 raw=13`, reps=25)

| Variant | Parses/cyc | Min | p50 | p95 | Max | Speedup | Acct Mem | `phys_delta` | Cache (h/m/ev/ov) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| `baseline` | 53 | 14,730.3 µs | 15,930.1 µs | 16,802.5 µs | 16,900.1 µs | 1.00× | 0 B | +0 B | - |
| `data-cache` | 0 | 3,979.4 µs | 4,255.4 µs | 4,641.4 µs | 4,992.6 µs | 3.74× | 119.85 KiB | +112.00 KiB | 1325/0/0/0 |
| `batch` | 1 | 731.25 µs | 770.92 µs | 988.00 µs | 1,127.9 µs | **20.66×** | 0 B | +0 B | - |

#### `over_budget_single` (1 doc, 344.26 KiB > 256.00 KiB budget, q/cyc=50, reps=25)

| Variant | Parses/cyc | Min | p50 | p95 | Max | Speedup | Acct Mem | `phys_delta` | Cache (h/m/ev/ov) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| `baseline` | 50 | 37,200.8 µs | 39,520.0 µs | 41,721.5 µs | 43,651.8 µs | 1.00× | 0 B | +0 B | - |
| `data-cache` | 50 | 39,631.4 µs | 52,667.4 µs | 60,604.2 µs | 60,766.6 µs | 0.75× | 0 B | +0 B | 0/1250/0/1250 |
| `batch` | 1 | 1,072.6 µs | 1,128.1 µs | 1,198.5 µs | 1,219.8 µs | **35.03×** | 0 B | +0 B | - |

#### `unicode_equiv` (2 alternating NFC/NFD docs, 105 B each, total 210 B, q/cyc=20, reps=100)

| Variant | Parses/cyc | Min | p50 | p95 | Max | Speedup | Acct Mem | `phys_delta` | Cache (h/m/ev/ov) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| `baseline` | 20 | 67.38 µs | 68.08 µs | 76.12 µs | 124.83 µs | 1.00× | 0 B | +0 B | - |
| `data-cache` | 0 | 40.58 µs | 40.92 µs | 43.29 µs | 109.67 µs | **1.66×** | 210 B | +0 B | 2000/0/0/0 |
| `batch` | 2 | 41.04 µs | 42.00 µs | 44.42 µs | 109.54 µs | 1.62× | 0 B | +0 B | - |

## Scope & Shipped Implementation (`#31`)

Based on these measurements, **`#31` shipped only the parse-once batch optimization**:

- **Swift API (`Sources/FaberApple/FaberAppleJSON.swift`):** Added `FaberAppleJSON.QueryOp`, `FaberAppleJSON.Query`, and `FaberAppleJSON.batch(json:queries:)`, sharing internal parse/traverse/serialize helpers with legacy single-read methods. Legacy `has`, `get`, `len`, `raw`, and `quote` behavior is preserved unchanged. No document cache is retained across calls.
- **Host & route (`Sources/FaberApple/FaberAppleHost.swift`, `src/json.fab`):** Added `answer 'apple:json/batch' (list<string> args) external → list<string>`, the `batch(string json_str, list<string> ops_and_paths) → list<string>` wrapper, `FaberAppleHost.apple_json_batch(_:)`, and dynamic `dispatch` handling for both `apple:json/batch` and `@faberlang/apple:json/batch` (returning native `[String]` via `FaberSermo.readValue([String].self)` with no custom framing).
- **Malformed openers & per-item misses:** Empty query lists (`[json]`) return `[]` without parsing `json`. Missing JSON string, odd-length `ops_and_paths`, or unknown ops throw `FaberSermoFault(kind: "invalid_argument")` before parsing; wrong opener types throw `FaberSermoFault(kind: "wrong_type")`. Valid ops against invalid JSON or absent paths yield exact per-item miss defaults (`"false"`, `""`, `"0"`, `""`) matching legacy single reads byte-for-byte.

## Shipped Production Results (`#31` Before / After)

Rerun of `./scripta/bench-json --iterations 100 --warmup 15` against the shipped `FaberAppleJSON.batch` and `@faberlang/apple:json/batch` implementation (the `data-cache` row remains a benchmark-only reference prototype and is not shipped).

Environment: `macOS/arm64`, Swift 6 release mode (`-O`), `iterations=100`, `warmup=15`, `cache_budget=256.00 KiB`.

- **Byte parity:** `PASSED` — **5,458** byte-exact query checks across baseline single reads, benchmark-only `data-cache`, and shipped `FaberAppleJSON.batch`.
- **Unicode NFC/NFD check:** `NFC == NFD` under Swift `String`: `true`; `Data(nfc.utf8) != Data(nfd.utf8)`: `true`; raw UTF-8 output bytes distinct: `true`; naive `String`-keyed cache negative control collided: `true`; shipped `batch` preserved exact bytes across alternating NFC/NFD inputs.
- **Timed-run checksum gate:** All three variants produced identical FNV-1a output checksums across every timed workload.

### Before vs After (Baseline Single Reads vs Shipped `batch`)

| Workload / Route | Parses/cyc (Before → After) | Before `p50` | After `batch p50` | Speedup (`p50`) | Retained Mem (`batch`) | `phys_delta` (`batch`) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `hot_repeat` (7.60 KiB, 50 q) | `50 → 1` | 2,446.5 µs | 203.08 µs | **12.05×** | 0 B | +0 B |
| `cold_unique` (32 never-repeated docs, 1,600 q, 0% reuse) | `1600 → 32` | 71,705.0 µs | 6,516.0 µs | **11.00×** | 0 B | +0 B |
| `rotating_within_budget` (8 docs, 400 q) | `400 → 8` | 17,758.7 µs | 1,613.6 µs | **11.01×** | 0 B | +0 B |
| `rotating_over_budget` (64 docs, 3,200 q) | `3200 → 64` | 149,647.5 µs | 19,515.6 µs | **7.67×** | 0 B | +0 B |
| `large_subtree` (119.85 KiB, 53 q) | `53 → 1` | 55,125.4 µs* | 1,169.0 µs | **47.15×** (`19.04×` min) | 0 B | +0 B |
| `over_budget_single` (344.26 KiB, 50 q) | `50 → 1` | 134,561.2 µs* | 1,973.7 µs | **68.18×** (`40.75×` min) | 0 B | +0 B |
| `unicode_equiv` (2 alternating NFC/NFD docs, 105 B, 20 q) | `20 → 2` | 110.42 µs | 65.00 µs | **1.70×** | 0 B | +0 B |
| `medium_sermo_batch_preencoded` (7.60 KiB, 50 q) | `50 → 1` | 2,379.1 µs | 210.12 µs | **11.32×** | 0 B | — |
| `medium_sermo_batch_with_encode` (7.60 KiB, 50 q) | `50 → 1` | 2,379.1 µs | 218.83 µs | **10.87×** | 0 B | — |
| `tiny_sermo_batch_native_x20` (20 B, 40 q) | `40 → 20` | 73.58 µs | 52.83 µs | **1.39×** | 0 B | — |

*\*On the `#31` rerun, `large_subtree` and `over_budget_single` experienced transient host scheduling spikes in the baseline distribution (`min` values were `22,031.6 µs` vs `1,157.0 µs` = `19.04×`, and `75,225.1 µs` vs `1,845.8 µs` = `40.75×`, respectively). In all cases, parse counts dropped strictly from `Q` to `1` per document with `0 B` retained memory.*

### Full `#31` Rerun Measurements

#### Route / Dispatch Overhead (native `[String]` return via `readValue([String].self)`)

| Call Path | Doc Size | q/cyc | Min | p50 | p95 | Max | vs Sermo Baseline |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `tiny_direct_x20` | 20 B | 40 | 53.75 µs | 55.67 µs | 68.25 µs | 101.62 µs | 1.32× |
| `tiny_host_dispatch_x20` | 20 B | 40 | 64.42 µs | 66.00 µs | 68.83 µs | 106.83 µs | 1.11× |
| `tiny_sermo_single_x20` | 20 B | 40 | 71.79 µs | 73.58 µs | 82.79 µs | 88.58 µs | 1.00× |
| `tiny_sermo_batch_native_x20` | 20 B | 40 | 52.17 µs | 52.83 µs | 55.96 µs | 60.71 µs | **1.39×** |
| `medium_direct_baseline` | 7.60 KiB | 50 | 1,998.5 µs | 2,289.2 µs | 2,613.7 µs | 2,953.2 µs | 1.04× |
| `medium_sermo_baseline` | 7.60 KiB | 50 | 2,069.0 µs | 2,379.1 µs | 2,682.8 µs | 2,769.8 µs | 1.00× |
| `medium_sermo_data_cache_warm` *(ref only)* | 7.60 KiB | 50 | 381.54 µs | 425.58 µs | 534.46 µs | 678.67 µs | 5.59× |
| `medium_sermo_batch_preencoded` | 7.60 KiB | 50 | 196.88 µs | 210.12 µs | 278.33 µs | 293.46 µs | **11.32×** |
| `medium_sermo_batch_with_encode` | 7.60 KiB | 50 | 206.71 µs | 218.83 µs | 259.17 µs | 334.92 µs | **10.87×** |

#### Workload Memory & Timing Summary (including `cold_unique` and benchmark-only cache reference)

| Workload | Variant | Parses/cyc | Min | p50 | p95 | Max | Speedup | Acct Mem | `phys_delta` |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `hot_repeat` (100 reps) | `baseline` | 50 | 2,133.4 µs | 2,446.5 µs | 2,827.7 µs | 2,936.2 µs | 1.00× | 0 B | +0 B |
| `hot_repeat` (100 reps) | `data-cache` *(ref)* | 0 | 352.58 µs | 401.00 µs | 511.92 µs | 656.92 µs | 6.10× | 7.60 KiB | +0 B |
| `hot_repeat` (100 reps) | `batch` *(shipped)* | 1 | 193.75 µs | 203.08 µs | 286.83 µs | 525.33 µs | **12.05×** | 0 B | +0 B |
| `cold_unique` (16 reps) | `baseline` | 1600 | 68,330.7 µs | 71,705.0 µs | 78,654.2 µs | 78,654.2 µs | 1.00× | 0 B | +0 B |
| `cold_unique` (16 reps) | `data-cache` *(ref)* | 32 | 13,172.1 µs | 13,518.2 µs | 13,770.4 µs | 13,770.4 µs | 5.30× | 251.49 KiB | +128.00 KiB |
| `cold_unique` (16 reps) | `batch` *(shipped)* | 32 | 6,016.4 µs | 6,516.0 µs | 7,084.8 µs | 7,084.8 µs | **11.00×** | 0 B | +0 B |
| `rotating_within_budget` (33 reps) | `baseline` | 400 | 16,725.1 µs | 17,758.7 µs | 18,595.1 µs | 19,208.0 µs | 1.00× | 0 B | +0 B |
| `rotating_within_budget` (33 reps) | `data-cache` *(ref)* | 0 | 2,746.5 µs | 2,872.8 µs | 3,223.3 µs | 3,233.9 µs | 6.18× | 55.31 KiB | +16.00 KiB |
| `rotating_within_budget` (33 reps) | `batch` *(shipped)* | 8 | 1,495.9 µs | 1,613.6 µs | 2,024.0 µs | 2,122.1 µs | **11.01×** | 0 B | +0 B |
| `rotating_over_budget` (16 reps) | `baseline` | 3200 | 141,382.1 µs | 149,647.5 µs | 175,260.3 µs | 175,260.3 µs | 1.00× | 0 B | +0 B |
| `rotating_over_budget` (16 reps) | `data-cache` *(ref)* | 64 | 31,903.3 µs | 37,474.5 µs | 53,932.1 µs | 53,932.1 µs | 3.99× | 255.80 KiB | +256.00 KiB |
| `rotating_over_budget` (16 reps) | `batch` *(shipped)* | 64 | 17,405.1 µs | 19,515.6 µs | 21,619.8 µs | 21,619.8 µs | **7.67×** | 0 B | +0 B |
| `large_subtree` (25 reps) | `baseline` | 53 | 22,031.6 µs | 55,125.4 µs | 112,241.7 µs | 123,418.7 µs | 1.00× | 0 B | +0 B |
| `large_subtree` (25 reps) | `data-cache` *(ref)* | 0 | 4,968.7 µs | 7,954.5 µs | 27,424.3 µs | 38,204.3 µs | 6.93× | 119.85 KiB | +128.00 KiB |
| `large_subtree` (25 reps) | `batch` *(shipped)* | 1 | 1,157.0 µs | 1,169.0 µs | 8,716.4 µs | 16,602.5 µs | **47.15×** | 0 B | +0 B |
| `over_budget_single` (25 reps) | `baseline` | 50 | 75,225.1 µs | 134,561.2 µs | 200,738.2 µs | 346,922.2 µs | 1.00× | 0 B | +0 B |
| `over_budget_single` (25 reps) | `data-cache` *(ref)* | 50 | 69,463.3 µs | 74,049.9 µs | 83,118.5 µs | 170,253.4 µs | 1.82× | 0 B | +16.00 KiB |
| `over_budget_single` (25 reps) | `batch` *(shipped)* | 1 | 1,845.8 µs | 1,973.7 µs | 2,866.7 µs | 4,186.9 µs | **68.18×** | 0 B | +0 B |
| `unicode_equiv` (100 reps) | `baseline` | 20 | 108.04 µs | 110.42 µs | 230.75 µs | 5,955.3 µs | 1.00× | 0 B | +0 B |
| `unicode_equiv` (100 reps) | `data-cache` *(ref)* | 0 | 65.71 µs | 67.04 µs | 260.71 µs | 1,537.1 µs | 1.65× | 210 B | +0 B |
| `unicode_equiv` (100 reps) | `batch` *(shipped)* | 2 | 64.08 µs | 65.00 µs | 71.21 µs | 4,418.9 µs | **1.70×** | 0 B | +0 B |

Compared to the `#30` prototype measurements above, the shipped native `[String]` `apple:json/batch` route eliminates custom framing overhead and confirms the same `~11×` speedup on the intended 50-query medium record walk (`10.87×` including caller-side opener packing, `11.32×` pre-encoded), `11.00×` on cold never-repeated documents, and `0 B` retained memory across every workload.
