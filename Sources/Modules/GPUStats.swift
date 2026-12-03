import Foundation
import IOKit
import Darwin

/// Một tiến trình đang dùng GPU, `percent` là phần trăm thời gian GPU tiến trình đó chiếm kể từ lần đo trước.
public struct GPUProcess: Identifiable, Sendable {
    public let id: Int32
    public let name: String
    public let percent: Double
}

/// Đọc mức dùng GPU qua IOKit (không cần quyền admin): tổng từ `PerformanceStatistics` của IOAccelerator,
/// theo tiến trình từ `AppUsage.accumulatedGPUTime` của các user client (lấy delta giữa hai lần đo).
public final class GPUStats: @unchecked Sendable {
    public static let shared = GPUStats()
    private let lock = NSLock()
    private var last: (t: Date, ns: [Int32: UInt64])?

    /// Số nhân GPU (Apple Silicon: `gpu-core-count`), nil nếu không đọc được (GPU rời/Intel).
    public static let coreCount: Int? = {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(it) }
        while case let svc = IOIteratorNext(it), svc != 0 {
            defer { IOObjectRelease(svc) }
            if let n = properties(svc)?["gpu-core-count"] as? NSNumber, n.intValue > 0 { return n.intValue }
        }
        return nil
    }()

    public struct Reading: Sendable { public var utilization: Double?; public var processes: [GPUProcess] }

    public func sample() -> Reading {
        lock.lock(); defer { lock.unlock() }
        var util: Double?
        var ns: [Int32: UInt64] = [:], names: [Int32: String] = [:]
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &it) == KERN_SUCCESS else {
            return Reading(utilization: nil, processes: [])
        }
        defer { IOObjectRelease(it) }
        while case let svc = IOIteratorNext(it), svc != 0 {
            defer { IOObjectRelease(svc) }
            if let p = Self.properties(svc), let stats = p["PerformanceStatistics"] as? [String: Any],
               let u = (stats["Device Utilization %"] as? NSNumber)?.doubleValue {
                util = max(util ?? 0, min(100, u) / 100)
            }
            var ci: io_iterator_t = 0
            guard IORegistryEntryCreateIterator(svc, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &ci) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(ci) }
            while case let child = IOIteratorNext(ci), child != 0 {
                defer { IOObjectRelease(child) }
                guard let p = Self.properties(child), let creator = p["IOUserClientCreator"] as? String,
                      let (pid, name) = Self.parseCreator(creator), let usage = p["AppUsage"] as? [[String: Any]] else { continue }
                let total = usage.reduce(UInt64(0)) { $0 &+ ((($1["accumulatedGPUTime"]) as? NSNumber)?.uint64Value ?? 0) }
                ns[pid, default: 0] &+= total; names[pid] = name
            }
        }
        let now = Date()
        defer { last = (now, ns) }
        guard let l = last else { return Reading(utilization: util, processes: []) }
        let dt = max(0.2, now.timeIntervalSince(l.t)) * 1_000_000_000
        let procs: [GPUProcess] = ns.compactMap { pid, cur in
            guard let prev = l.ns[pid], cur >= prev else { return nil }
            let pct = min(100, Double(cur - prev) / dt * 100)
            return pct >= 0.1 ? GPUProcess(id: pid, name: names[pid] ?? "pid \(pid)", percent: pct) : nil
        }.sorted { $0.percent > $1.percent }
        return Reading(utilization: util, processes: procs)
    }

    private static func properties(_ e: io_registry_entry_t) -> [String: Any]? {
        var props: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(e, &props, kCFAllocatorDefault, 0) == KERN_SUCCESS else { return nil }
        return props?.takeRetainedValue() as? [String: Any]
    }

    /// "pid 600, WindowServer" → (600, "WindowServer").
    static func parseCreator(_ s: String) -> (Int32, String)? {
        guard s.hasPrefix("pid "), let comma = s.firstIndex(of: ","),
              let pid = Int32(s[s.index(s.startIndex, offsetBy: 4)..<comma]) else { return nil }
        return (pid, s[s.index(after: comma)...].trimmingCharacters(in: .whitespaces))
    }
}
