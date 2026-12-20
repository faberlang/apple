import Darwin
import Foundation

struct Distribution: Encodable {
    let samples: Int
    let minNs: UInt64
    let p50Ns: UInt64
    let p95Ns: UInt64
    let maxNs: UInt64
    let meanNs: Double

    static func compute(_ raw: [UInt64]) -> Distribution {
        guard !raw.isEmpty else {
            return Distribution(samples: 0, minNs: 0, p50Ns: 0, p95Ns: 0, maxNs: 0, meanNs: 0)
        }
        let sorted = raw.sorted()
        let count = sorted.count
        let sum = sorted.reduce(0.0) { $0 + Double($1) }
        let p50Index = percentileIndex(count: count, percentile: 0.50)
        let p95Index = percentileIndex(count: count, percentile: 0.95)
        return Distribution(
            samples: count,
            minNs: sorted[0],
            p50Ns: sorted[p50Index],
            p95Ns: sorted[p95Index],
            maxNs: sorted[count - 1],
            meanNs: sum / Double(count)
        )
    }

    private static func percentileIndex(count: Int, percentile: Double) -> Int {
        guard count > 1 else { return 0 }
        let rank = Int((Double(count - 1) * percentile).rounded(.up))
        return min(max(rank, 0), count - 1)
    }

    var minUs: Double { Double(minNs) / 1_000.0 }
    var p50Us: Double { Double(p50Ns) / 1_000.0 }
    var p95Us: Double { Double(p95Ns) / 1_000.0 }
    var maxUs: Double { Double(maxNs) / 1_000.0 }
    var meanUs: Double { meanNs / 1_000.0 }
}

@inline(__always)
func measureNs(_ body: () -> Void) -> UInt64 {
    let start = DispatchTime.now().uptimeNanoseconds
    body()
    let end = DispatchTime.now().uptimeNanoseconds
    return end >= start ? (end - start) : 0
}

@inline(__always)
func fnv1aUpdate(_ hash: inout UInt64, bytes: UnsafeRawBufferPointer) {
    let prime: UInt64 = 1_099_511_628_211
    for byte in bytes {
        hash ^= UInt64(byte)
        hash &*= prime
    }
}

@inline(__always)
func fnv1aUpdate(_ hash: inout UInt64, string: String) {
    var copy = string
    copy.withUTF8 { buffer in
        fnv1aUpdate(&hash, bytes: UnsafeRawBufferPointer(buffer))
    }
    hash ^= 0xFF
    hash &*= 1_099_511_628_211
}

@inline(__always)
func fnv1aUpdate(_ hash: inout UInt64, int: Int) {
    withUnsafeBytes(of: int.littleEndian) { raw in
        fnv1aUpdate(&hash, bytes: raw)
    }
    hash ^= 0xFE
    hash &*= 1_099_511_628_211
}

@inline(__always)
func fnv1aUpdate(_ hash: inout UInt64, bool: Bool) {
    hash ^= bool ? 1 : 2
    hash &*= 1_099_511_628_211
}

/// Returns the current process physical footprint (`phys_footprint`) in bytes,
/// matching the memory metric reported by Apple platform memory accounting.
func currentPhysFootprintBytes() -> UInt64 {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<integer_t>.stride)
    let result = withUnsafeMutablePointer(to: &info) { ptr in
        ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
        }
    }
    guard result == KERN_SUCCESS else {
        return 0
    }
    return UInt64(info.phys_footprint)
}

func formatUs(_ value: Double) -> String {
    if value >= 1_000.0 {
        return String(format: "%8.1f us", value)
    }
    return String(format: "%8.2f us", value)
}

func formatBytes(_ bytes: Int) -> String {
    if bytes >= 1_048_576 {
        return String(format: "%.2f MiB", Double(bytes) / 1_048_576.0)
    }
    if bytes >= 1_024 {
        return String(format: "%.2f KiB", Double(bytes) / 1_024.0)
    }
    return "\(bytes) B"
}

func formatSignedBytes(_ bytes: Int64) -> String {
    let sign = bytes >= 0 ? "+" : "-"
    let absBytes = bytes == Int64.min ? UInt64(Int64.max) + 1 : UInt64(abs(bytes))
    if absBytes >= 1_048_576 {
        return String(format: "%@%.2f MiB", sign, Double(absBytes) / 1_048_576.0)
    }
    if absBytes >= 1_024 {
        return String(format: "%@%.2f KiB", sign, Double(absBytes) / 1_024.0)
    }
    return "\(sign)\(absBytes) B"
}

func formatRatio(_ value: Double) -> String {
    String(format: "%.2fx", value)
}
