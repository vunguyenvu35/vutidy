import SwiftUI
import ServiceManagement
import CoreKit
import Modules

/// Điều khiển HealthMonitor: tiến trình nền (Login Item) nằm trong Vutidy.app/Contents/Library/LoginItems, vẫn theo dõi Thùng rác và pin
/// và gửi thông báo khi đã thoát Vutidy. Xem Sources/VutidyHealthMonitor.
extension AppState {
    static var healthMonitorURL: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Library/LoginItems/\(HealthMonitorPolicy.helperAppName)")
    }
    static var healthMonitorService: SMAppService { .loginItem(identifier: HealthMonitorPolicy.helperBundleID) }

    /// Chỉ có khi chạy từ Vutidy.app đã đóng gói kèm helper.
    var canUseHealthMonitor: Bool { FileManager.default.fileExists(atPath: Self.healthMonitorURL.path) }

    var healthMonitorRunning: [NSRunningApplication] { NSRunningApplication.runningApplications(withBundleIdentifier: HealthMonitorPolicy.helperBundleID) }

    func refreshHealthMonitor() {
        guard canUseHealthMonitor else { healthMonitorEnabled = false; healthMonitorNeedsApproval = false; healthMonitorStatus = nil; return }
        let st = Self.healthMonitorService.status
        healthMonitorEnabled = st == .enabled
        healthMonitorNeedsApproval = st == .requiresApproval
        healthMonitorStatus = HealthMonitorStatus.read().flatMap { $0.isAlive() ? $0 : nil }
    }

    /// Mở helper bằng launchd (`launchctl kickstart`) thay vì NSWorkspace: helper chạy bằng danh tính riêng của nó, giống lúc macOS tự mở khi đăng nhập,
    /// nên quyền Full Disk Access nó báo là quyền THẬT của helper chứ không phải quyền mượn từ Vutidy (app mở nó). Lỗi thì quay về NSWorkspace.
    func startHealthMonitor() {
        let label = "gui/\(getuid())/\(HealthMonitorPolicy.helperBundleID)"
        Task { @MainActor in
            _ = await ProcessRunner.run(["/bin/launchctl", "kickstart", label], timeout: 10)
            // `kickstart` trả về thành công cả khi launchd không dựng nổi tiến trình (vd. EX_CONFIG sau khi app bị ký lại): chờ rồi kiểm tra thật.
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if self.healthMonitorRunning.isEmpty {
                let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = false
                NSWorkspace.shared.openApplication(at: Self.healthMonitorURL, configuration: cfg) { _, _ in }
            }
        }
    }

    /// Helper đã được phép (công tắc bật) mà không chạy — ví dụ vừa bật lại trong Mục đăng nhập, macOS không tự mở ngay — thì mở lại. Tối đa mỗi 60 giây.
    func ensureHealthMonitorRunning(now: Date = Date()) {
        guard canUseHealthMonitor, Self.healthMonitorService.status == .enabled, healthMonitorRunning.isEmpty,
              now.timeIntervalSince(lastHealthMonitorKick) > 60 else { return }
        lastHealthMonitorKick = now
        startHealthMonitor()
    }

    /// Mặc định bật: đăng ký HealthMonitor đúng một lần (lần đầu mở bản có helper). Sau đó tôn trọng lựa chọn của người dùng — tắt rồi thì không tự bật lại.
    /// Không mở Cài đặt hệ thống ngay lúc khởi động; nếu macOS cần duyệt thì báo bằng toast, Cài đặt → Hành vi có nút để làm tiếp.
    func enableHealthMonitorByDefaultOnce() {
        let env = ProcessInfo.processInfo.environment
        guard canUseHealthMonitor, env["VUTIDY_PAGE"] == nil, env["VUTIDY_HEALTHMONITOR"] == nil else { return }
        let d = UserDefaults.standard
        guard !d.bool(forKey: "healthMonitorDefaultApplied") else { return }
        d.set(true, forKey: "healthMonitorDefaultApplied")
        guard Self.healthMonitorService.status == .notRegistered else { return }
        do { try Self.healthMonitorService.register() } catch { return }
        if Self.healthMonitorService.status == .enabled, healthMonitorRunning.isEmpty {
            startHealthMonitor()
        } else if Self.healthMonitorService.status == .requiresApproval {
            notify(tr("Hãy cho phép Vutidy HealthMonitor trong Cài đặt hệ thống → Mục đăng nhập."), .warning)
        }
        refreshHealthMonitor()
    }

    func setHealthMonitor(_ on: Bool) {
        let svc = Self.healthMonitorService
        do {
            if on { try svc.register() } else { try svc.unregister() }
        } catch {
            notify(tr("Không thể thay đổi HealthMonitor."), .warning)
        }
        if on {
            // Đăng ký chỉ chắc chắn chạy từ lần đăng nhập sau: mở luôn cho bạn thấy hiệu lực ngay.
            if svc.status == .enabled, healthMonitorRunning.isEmpty {
                startHealthMonitor()
            }
            if svc.status == .requiresApproval {
                notify(tr("Hãy cho phép Vutidy HealthMonitor trong Cài đặt hệ thống → Mục đăng nhập."), .warning)
                SMAppService.openSystemSettingsLoginItems()
            }
        } else {
            // Tắt: đóng luôn tiến trình đang chạy (unregister không tự đóng) và xoá trạng thái cũ.
            healthMonitorRunning.forEach { $0.terminate() }
            try? FileManager.default.removeItem(at: HealthMonitorStatus.url)
        }
        refreshHealthMonitor()
        // Helper cần vài giây để ghi trạng thái đầu tiên.
        Task { @MainActor [weak self] in
            for _ in 0..<6 { try? await Task.sleep(nanoseconds: 1_000_000_000); self?.refreshHealthMonitor() }
        }
    }

    /// Dòng mô tả trạng thái trong Cài đặt.
    var healthMonitorDescription: String {
        if !canUseHealthMonitor { return tr("Chỉ khả dụng khi chạy từ file .app.") }
        if !healthMonitorEnabled {
            return healthMonitorNeedsApproval ? tr("Hãy cho phép Vutidy HealthMonitor trong Cài đặt hệ thống → Mục đăng nhập.")
                : tr("Một tiến trình nền nhỏ vẫn theo dõi Thùng rác và pin, báo cho bạn kể cả khi đã thoát Vutidy.")
        }
        guard let st = healthMonitorStatus else { return tr("Đang khởi động…") }
        guard st.hasFullDiskAccess else { return tr("Đang chạy nền, nhưng cần Full Disk Access để đo Thùng rác.") }
        let time = st.updatedAt.formatted(date: .omitted, time: .shortened)
        guard let bytes = st.trashBytes else { return trf("Đang chạy nền · cập nhật lúc %@", time) }
        return trf("Đang chạy nền · cập nhật lúc %@ · Thùng rác %@", time, ByteFormat.string(bytes))
    }
    /// Hiện nút cấp quyền khi helper báo thiếu quyền, và cả khi chưa có trạng thái (chưa chạy / chưa báo) để người dùng luôn có đường đi.
    var healthMonitorNeedsFullDiskAccess: Bool { healthMonitorEnabled && healthMonitorStatus?.hasFullDiskAccess != true }
}
