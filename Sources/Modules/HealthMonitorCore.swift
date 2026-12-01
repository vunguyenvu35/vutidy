import Foundation
import CoreKit

/// Quy tắc theo dõi Thùng rác dùng chung cho app chính (Vutidy) và tiến trình nền HealthMonitor: cùng một bộ quy tắc nên hai bên
/// luôn báo giống nhau và không báo trùng.
public enum TrashWatch {
    /// Ngưỡng báo mặc định: 2 GB.
    public static let defaultLimit: Int64 = 2_000_000_000
    /// Khóa UserDefaults: ngưỡng tuỳ chỉnh (để test: `defaults write com.vutidy.app trashAlertBytes -int 1000000`) và lần báo gần nhất.
    public static let limitKey = "trashAlertBytes", notifiedKey = "trashNotifiedBytes", enabledKey = "notifyTrash"

    public static func limit(override: Int) -> Int64 { override > 0 ? Int64(override) : defaultLimit }

    /// Việc cần làm với giá trị "đã báo ở dung lượng nào" sau mỗi lần đo.
    public enum Stored: Equatable { case keep, clear, set(Int64) }
    public struct Decision: Equatable { public var notify: Bool; public var stored: Stored }

    /// Báo ngay khi vượt ngưỡng, và báo lại mỗi lần Thùng rác lớn thêm khi vẫn đang vượt ngưỡng; xuống dưới ngưỡng thì xoá mốc.
    public static func decide(bytes: Int64, limit: Int64, lastNotified: Int64, enabled: Bool) -> Decision {
        guard bytes > limit else { return Decision(notify: false, stored: .clear) }
        guard enabled, bytes > lastNotified else { return Decision(notify: false, stored: .keep) }
        return Decision(notify: true, stored: .set(bytes))
    }

    /// Chữ ký rẻ của Thùng rác (mtime + số mục cấp 1, kể cả ổ ngoài) để phát hiện có file mới mà không phải duyệt cả thùng.
    public static func signature() -> String {
        var parts: [String] = []
        var dirs = [NSHomeDirectory() + "/.Trash"]
        let uid = getuid()
        for vol in (try? FileManager.default.contentsOfDirectory(atPath: "/Volumes")) ?? [] { dirs.append("/Volumes/\(vol)/.Trashes/\(uid)") }
        for dir in dirs {
            guard let kids = try? FileManager.default.contentsOfDirectory(atPath: dir) else { continue }
            let m = (try? FileManager.default.attributesOfItem(atPath: dir)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            parts.append("\(dir):\(kids.count):\(m)")
        }
        return parts.joined(separator: "|")
    }

    /// Đo Thùng rác (kể cả ổ ngoài). nil khi thiếu Full Disk Access: kết quả rỗng khi đó KHÔNG có nghĩa là trống.
    public static func measure() async -> Int64? {
        guard !TrashModule.isBlocked else { return nil }
        let items = (try? await TrashModule().scan { _ in }) ?? []
        return items.reduce(0) { $0 + $1.allocatedSize }
    }
}

public enum FullDiskAccess {
    /// Thử mở vài file chỉ có Full Disk Access mới đọc được. true = có quyền, false = bị chặn, nil = không có file nào để thử.
    public static func probe() -> Bool? {
        let home = NSHomeDirectory()
        let candidates = [
            home + "/Library/Application Support/com.apple.TCC/TCC.db",
            "/Library/Application Support/com.apple.TCC/TCC.db",
            home + "/Library/Safari/History.db",
            home + "/Library/Mail",
        ]
        for p in candidates {
            let fd = open(p, O_RDONLY)
            if fd >= 0 { close(fd); return true }
            if errno == EPERM || errno == EACCES { return false }
        }
        return nil
    }
}

/// HealthMonitor: tiến trình nền (Login Item) tách khỏi app chính, vẫn theo dõi và gửi thông báo khi đã thoát Vutidy.
public enum HealthMonitorPolicy {
    public static let mainBundleID = "com.vutidy.app"
    public static let helperBundleID = "com.vutidy.app.healthmonitor"
    public static let helperAppName = "Vutidy HealthMonitor.app"
    /// Tên thông báo (DistributedNotificationCenter) để helper nhờ app chính đang chạy mở đúng trang.
    public static let openPageNotification = "com.vutidy.openPage"

    /// App chính đang chạy thì nó tự báo (có cả popup dưới icon): helper im lặng để không báo trùng.
    public static func shouldPost(mainAppRunning: Bool) -> Bool { !mainAppRunning }

    /// Mốc "đã báo" hiệu lực: lấy lớn hơn giữa mốc của mình và của bên kia, để vừa thoát app chính thì helper không báo lại đúng cái app chính vừa báo.
    public static func effectiveLastNotified(own: Int64, other: Int64) -> Int64 { max(own, other) }

    /// Đọc một giá trị từ UserDefaults của app chính (không phải của helper) qua CFPreferences.
    public static func mainAppValue(_ key: String) -> Any? { CFPreferencesCopyAppValue(key as CFString, mainBundleID as CFString) }
    public static func mainAppInt(_ key: String) -> Int { (mainAppValue(key) as? NSNumber)?.intValue ?? 0 }
    /// Ngược lại: app chính đọc giá trị của helper (để không báo lại cái helper vừa báo khi app chính vừa mở).
    public static func helperValue(_ key: String) -> Any? { CFPreferencesCopyAppValue(key as CFString, helperBundleID as CFString) }
    public static func helperInt(_ key: String) -> Int { (helperValue(key) as? NSNumber)?.intValue ?? 0 }
    public static func mainAppBool(_ key: String, default d: Bool) -> Bool { (mainAppValue(key) as? NSNumber)?.boolValue ?? d }
}

/// Trạng thái helper ghi ra file để app chính hiển thị trong Cài đặt (hai bên là hai app riêng nên không chung bộ nhớ).
public struct HealthMonitorStatus: Codable, Equatable, Sendable {
    public var pid: Int32
    public var hasFullDiskAccess: Bool
    public var updatedAt: Date
    public var trashBytes: Int64?

    public init(pid: Int32, hasFullDiskAccess: Bool, updatedAt: Date = Date(), trashBytes: Int64? = nil) {
        self.pid = pid; self.hasFullDiskAccess = hasFullDiskAccess; self.updatedAt = updatedAt; self.trashBytes = trashBytes
    }

    public static var url: URL {
        URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/Vutidy/healthmonitor.json")
    }

    public func write(to url: URL = HealthMonitorStatus.url) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        if let d = try? enc.encode(self) { try? d.write(to: url, options: .atomic) }
    }

    public static func read(from url: URL = HealthMonitorStatus.url) -> HealthMonitorStatus? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(HealthMonitorStatus.self, from: d)
    }

    /// Còn sống: cập nhật trong vòng 2 phút (helper ghi mỗi 30 giây).
    public func isAlive(now: Date = Date()) -> Bool { now.timeIntervalSince(updatedAt) < 120 }
}
