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

## Scope for #31

Based on these measurements, #31 should ship **only** the parse-once batch optimization (ordered multi-read contract in `src/json.fab`, typed host method on `FaberAppleHost`, and dynamic `FaberAppleHost.dispatch` case), keeping legacy single-read `apple:json/{has,get,len,raw,quote}` behavior unchanged and without introducing a document cache.
