import Foundation
import CoreKit

/// Số liệu tích lũy hiện ở panel Assistant ("N ngày cùng Vutidy"). Chỉ lưu trên máy, không gửi đi đâu.
/// Số bắt đầu được đếm từ phiên bản có tính năng này (không truy ngược được lịch sử cũ).
public struct UsageTotals: Codable, Equatable, Sendable {
    public var firstLaunch: Date
    public var bytesCleaned: Int64 = 0
    public var tasks: Int = 0
    public var filesScanned: Int64 = 0
    public var threatsRemoved: Int = 0

    public init(firstLaunch: Date = Date()) { self.firstLaunch = firstLaunch }

    /// Số ngày kể từ lần đầu (ngày đầu tiên tính là 1).
    public func days(now: Date = Date()) -> Int {
        let cal = Calendar.current
        let d = cal.dateComponents([.day], from: cal.startOfDay(for: firstLaunch), to: cal.startOfDay(for: now)).day ?? 0
        return max(1, d + 1)
    }

    /// Ghi một báo cáo dọn dẹp: chỉ tính các mục đã thực sự dọn (`.done`), không tính chạy thử.
    public mutating func record(_ report: CleanReport) {
        let done = report.outcomes.filter { $0.status == .done }
        guard !done.isEmpty else { return }
        bytesCleaned += done.reduce(0) { $0 + $1.bytes }
        tasks += 1
    }
}

public final class UsageStore: @unchecked Sendable {
    public static let shared = UsageStore()
    private let defaults: UserDefaults
    private let key = "vutidy.usageTotals"
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func load() -> UsageTotals {
        if let d = defaults.data(forKey: key), let t = try? JSONDecoder().decode(UsageTotals.self, from: d) { return t }
        let t = UsageTotals()
        save(t)
        return t
    }
    public func save(_ t: UsageTotals) { defaults.set(try? JSONEncoder().encode(t), forKey: key) }
}
