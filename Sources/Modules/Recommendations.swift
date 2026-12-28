import Foundation
import CoreKit

public enum RecommendationAction: Sendable, Hashable {
    case openCleanup, openSpaceLens, openDevJunk, openUpdater, openUninstaller, openOptimization, openBattery, runDeepScan, thinSnapshots
    case openSmartScan, openMalware, openTrash
    case openExtensions, openLargeFiles, openDuplicates
}

public struct Recommendation: Identifiable, Sendable, Hashable {
    public let id: String
    public let priority: Int
    public let icon: String
    public let title: String
    public let actionTitle: String
    public let action: RecommendationAction
    /// Mức độ nghiêm trọng khi đề xuất — dùng để hiện lại thẻ đã ẩn nếu xấu đi đáng kể.
    public let severity: Double
    /// Dòng mô tả ngắn dưới tiêu đề (panel Assistant). Rỗng = chỉ hiện tiêu đề.
    public var detail: String = ""
    public init(id: String, priority: Int, icon: String, title: String, actionTitle: String,
                action: RecommendationAction, severity: Double = 0, detail: String = "") {
        self.id = id; self.priority = priority; self.icon = icon; self.title = title
        self.actionTitle = actionTitle; self.action = action; self.severity = severity; self.detail = detail
    }
}

public struct SystemContext: Sendable {
    public var disk: DiskInfo
    public var battery: BatteryInfo?
    public var memory: MemoryInfo?
    public var devJunkSafeBytes: Int64 = 0
    /// Rác hệ thống an toàn để dọn (từ kết quả quét gần nhất; 0 = chưa quét).
    public var junkSafeBytes: Int64 = 0
    /// Số snapshot Time Machine cục bộ (thứ duy nhất trong phần purgeable mà Vutidy dọn được).
    public var localSnapshots: Int = 0
    public var outdatedApps: Int = 0
    /// Dung lượng Thùng rác (0 = chưa đo được, ví dụ thiếu Full Disk Access).
    public var trashBytes: Int64 = 0
    public var unusedApps: Int = 0
    /// Tên các app đang làm pin tụt nhanh (rỗng = không có).
    public var batteryDrainApps: [String] = []
    public var loginItems: Int = 0
    public var lastDeepScan: Date?
    /// Lần kiểm tra malware gần nhất (kèm danh sách quyền nhạy cảm); nil = chưa từng.
    public var lastMalwareCheck: Date?
    public init(disk: DiskInfo, battery: BatteryInfo? = nil) { self.disk = disk; self.battery = battery }
}

public struct RecommendationThresholds: Codable, Sendable {
    public var purgeableBytes: Int64 = 5_000_000_000
    public var diskFreeFraction: Double = 0.10
    public var deepScanDays: Int = 7
    public var devJunkBytes: Int64 = 5_000_000_000
    public var junkBytes: Int64 = 1_000_000_000
    public var trashBytes: Int64 = 2_000_000_000
    public var loginItems: Int = 15
    public var batteryHealth: Double = 0.80
    public var memoryAvailableFraction: Double = 0.10
    public var swapBytes: Int64 = 8_000_000_000
    public var maxCards: Int = 8
    public init() {}
}

public protocol RecommendationProvider: Sendable {
    func evaluate(_ c: SystemContext, _ t: RecommendationThresholds) -> [Recommendation]
}

public struct DefaultRecommendations: RecommendationProvider {
    public init() {}
    public func evaluate(_ c: SystemContext, _ t: RecommendationThresholds) -> [Recommendation] {
        var r: [Recommendation] = []
        // Purgeable phần lớn là cache macOS tự thu hồi; không có snapshot thì bấm dọn cũng không giải phóng được gì.
        if c.localSnapshots > 0, c.disk.purgeable > t.purgeableBytes {
            r.append(.init(id: "purgeable", priority: 90, icon: "internaldrive", title: trf("%@ snapshot Time Machine cục bộ đang chiếm chỗ.", "\(c.localSnapshots)"),
                           actionTitle: tr("Dọn snapshot"), action: .thinSnapshots, severity: Double(c.disk.purgeable)))
        }
        if c.disk.total > 0, c.disk.freeFraction < t.diskFreeFraction {
            r.append(.init(id: "disk-low", priority: 100, icon: "exclamationmark.triangle", title: trf("Ổ đĩa còn dưới %@%% trống.", "\(Int(t.diskFreeFraction * 100))"),
                           actionTitle: tr("Mở Space Lens"), action: .openSpaceLens, severity: 1 - c.disk.freeFraction))
        }
        if let m = c.memory, m.total > 0 {
            let lowFree = Double(m.available) / Double(m.total) < t.memoryAvailableFraction
            if m.pressure != .normal || lowFree || m.swapUsed > t.swapBytes {
                r.append(.init(id: "memory-pressure", priority: m.pressure == .critical ? 95 : 85, icon: "memorychip",
                               title: trf("Bộ nhớ đang chịu áp lực (%@) · swap %@.", m.pressure.rawValue, ByteFormat.string(m.swapUsed)),
                               actionTitle: tr("Mở Tối ưu"), action: .openOptimization,
                               severity: Double(m.swapUsed) + (m.pressure == .critical ? 1e10 : m.pressure == .warning ? 1e9 : 0)))
            }
        }
        if c.lastDeepScan == nil || Date().timeIntervalSince(c.lastDeepScan!) > Double(t.deepScanDays) * 86_400 {
            r.append(.init(id: "deep-scan", priority: 60, icon: "shield", title: trf("Chưa quét persistence trong %@ ngày.", "\(t.deepScanDays)"),
                           actionTitle: tr("Quét ngay"), action: .runDeepScan, severity: 1))
        }
        // Gợi ý thường trực (ưu tiên thấp): chỉ hiện khi đã lâu chưa làm, để băng chuyền luôn có việc đáng làm tiếp theo.
        if c.lastDeepScan == nil || Date().timeIntervalSince(c.lastDeepScan!) > 86_400 {
            r.append(.init(id: "smart-scan", priority: 45, icon: "sparkles", title: tr("Dọn rác mới và tối ưu Mac của bạn."),
                           actionTitle: tr("Chạy Smart Scan"), action: .openSmartScan, severity: 1))
        }
        if c.lastMalwareCheck == nil || Date().timeIntervalSince(c.lastMalwareCheck!) > Double(t.deepScanDays * 2) * 86_400 {
            r.append(.init(id: "privacy-review", priority: 35, icon: "hand.raised", title: tr("Xem lại app nào được truy cập dữ liệu nhạy cảm (đĩa, màn hình, bàn phím)."),
                           actionTitle: tr("Xem ngay"), action: .openMalware, severity: 1))
        }
        if c.trashBytes > t.trashBytes {
            r.append(.init(id: "trash-full", priority: 88, icon: "trash", title: trf("Thùng rác đang chiếm %@, nên dọn.", "\(ByteFormat.string(c.trashBytes))"),
                           actionTitle: tr("Dọn thùng rác"), action: .openTrash, severity: Double(c.trashBytes)))
        }
        if c.junkSafeBytes > t.junkBytes {
            r.append(.init(id: "junk", priority: 82, icon: "sparkles", title: trf("Dọn tới %@ rác", "\(ByteFormat.string(c.junkSafeBytes))"),
                           actionTitle: tr("Dọn"), action: .openCleanup, severity: Double(c.junkSafeBytes)))
        }
        if c.devJunkSafeBytes > t.devJunkBytes {
            r.append(.init(id: "dev-junk", priority: 80, icon: "hammer", title: trf("Dev Junk có thể dọn: %@.", "\(ByteFormat.string(c.devJunkSafeBytes))"),
                           actionTitle: tr("Mở Dev Junk"), action: .openDevJunk, severity: Double(c.devJunkSafeBytes)))
        }
        if c.outdatedApps > 0 {
            r.append(.init(id: "updates", priority: 70, icon: "arrow.down.circle", title: trf("%@ ứng dụng có bản cập nhật.", "\(c.outdatedApps)"),
                           actionTitle: tr("Mở Cập nhật"), action: .openUpdater, severity: Double(c.outdatedApps)))
        }
        if c.unusedApps > 0 {
            r.append(.init(id: "unused-apps", priority: 40, icon: "trash", title: trf("%@ ứng dụng chưa mở trong 90 ngày.", "\(c.unusedApps)"),
                           actionTitle: tr("Mở Gỡ ứng dụng"), action: .openUninstaller, severity: Double(c.unusedApps)))
        }
        if c.loginItems > t.loginItems {
            r.append(.init(id: "login-items", priority: 50, icon: "bolt", title: trf("%@ mục khởi động cùng máy.", "\(c.loginItems)"),
                           actionTitle: tr("Mở Tối ưu"), action: .openOptimization, severity: Double(c.loginItems)))
        }
        if !c.batteryDrainApps.isEmpty {
            r.append(.init(id: "battery-drain", priority: 92, icon: "battery.25", title: trf("Pin đang tụt nhanh do %@.", c.batteryDrainApps.prefix(2).joined(separator: ", ")),
                           actionTitle: tr("Xem pin"), action: .openBattery, severity: Double(c.batteryDrainApps.count)))
        }
        if let h = c.battery?.health, h < t.batteryHealth {
            r.append(.init(id: "battery-health", priority: 55, icon: "battery.25", title: trf("Sức khỏe pin %@%%.", "\(Int(h * 100))"),
                           actionTitle: "Xem pin", action: .openBattery, severity: 1 - h))
        }
        let details: [String: String] = [
            "purgeable": tr("Dung lượng macOS có thể tự lấy lại, như snapshot Time Machine cục bộ."),
            "disk-low": tr("Ổ đĩa gần đầy làm máy chậm và cập nhật dễ lỗi. Xem thứ gì đang chiếm chỗ."),
            "memory-pressure": tr("Đóng bớt app nặng RAM để máy mượt hơn."),
            "deep-scan": tr("Kiểm tra các mục tự khởi động và file lạ có thể là mối đe dọa."),
            "smart-scan": tr("Một lượt quét rác, rác lập trình và tối ưu."),
            "privacy-review": tr("Kiểm tra app nào được cấp quyền nhạy cảm."),
            "trash-full": tr("Dọn Thùng rác để lấy lại dung lượng."),
            "junk": tr("Rác hệ thống và cache an toàn để dọn."),
            "dev-junk": tr("Cache và dữ liệu tạm của công cụ lập trình."),
            "updates": tr("Bản mới thường có sửa lỗi và vá bảo mật."),
            "unused-apps": tr("Gỡ app bạn lâu không dùng để lấy lại chỗ."),
            "login-items": tr("Bớt mục tự chạy giúp máy khởi động nhanh hơn."),
            "battery-drain": tr("Một app đang dùng nhiều CPU nên pin tụt nhanh."),
            "battery-health": tr("Pin đã chai; xem chi tiết và cách giữ pin."),
        ]
        return r.map { var x = $0; if x.detail.isEmpty, let d = details[x.id] { x.detail = d }; return x }
    }
}

/// Lưu trạng thái ẩn thẻ theo id. Thẻ hiện lại nếu hết hạn hoặc mức độ xấu đi ≥ 50%.
public final class DismissStore: @unchecked Sendable {
    struct Entry: Codable { var until: Date; var severity: Double }
    private let defaults: UserDefaults
    private let key = "vutidy.dismissed"
    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private func load() -> [String: Entry] {
        guard let d = defaults.data(forKey: key) else { return [:] }
        return (try? JSONDecoder().decode([String: Entry].self, from: d)) ?? [:]
    }
    public func dismiss(_ r: Recommendation, days: Int = 7, now: Date = Date()) {
        var m = load()
        m[r.id] = Entry(until: now.addingTimeInterval(Double(days) * 86_400), severity: r.severity)
        defaults.set(try? JSONEncoder().encode(m), forKey: key)
    }
    public func isHidden(_ r: Recommendation, now: Date = Date()) -> Bool {
        guard let e = load()[r.id], e.until > now else { return false }
        return r.severity < e.severity * 1.5
    }
}

public struct RecommendationEngine: Sendable {
    public var providers: [RecommendationProvider]
    public var thresholds: RecommendationThresholds
    public init(providers: [RecommendationProvider] = [DefaultRecommendations()], thresholds: RecommendationThresholds = .init()) {
        self.providers = providers; self.thresholds = thresholds
    }
    public func cards(for c: SystemContext, dismissed: DismissStore? = nil) -> [Recommendation] {
        let all = providers.flatMap { $0.evaluate(c, thresholds) }
        return Array(all.filter { !(dismissed?.isHidden($0) ?? false) }.sorted { $0.priority > $1.priority }.prefix(thresholds.maxCards))
    }
}
