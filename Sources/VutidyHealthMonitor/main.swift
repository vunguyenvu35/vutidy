import AppKit
import UserNotifications
import CoreKit
import Modules

/// Vutidy HealthMonitor: tiến trình nền không có giao diện (Login Item), tách khỏi app chính để vẫn theo dõi và báo khi bạn đã thoát Vutidy.
///
/// - Theo dõi Thùng rác (cần Full Disk Access riêng cho helper) và pin tụt nhanh, gửi thông báo hệ thống.
/// - App chính đang chạy thì helper im lặng (app chính tự báo, có cả popup dưới icon), nên không báo trùng.
/// - Bấm vào thông báo mở Vutidy đúng trang. Cài đặt (ngưỡng, bật/tắt, ngôn ngữ) đọc từ app chính.
/// - Ghi trạng thái ra `~/Library/Application Support/Vutidy/healthmonitor.json` để Cài đặt của Vutidy hiển thị.
///
/// Biến môi trường để kiểm thử: `VUTIDY_HM_FAKE_TRASH=<byte>` (bỏ qua đo thật), `VUTIDY_HM_IGNORE_MAIN=1` (báo cả khi app chính đang chạy),
/// `VUTIDY_HM_SELFTEST=1` (in trạng thái quyền thông báo ra stderr rồi gửi một thông báo thử).
@MainActor
final class HealthMonitor: NSObject, UNUserNotificationCenterDelegate {
    private let sys = SystemMonitor()
    private let env = ProcessInfo.processInfo.environment
    private var lastSignature = ""
    private var lastFull = Date.distantPast
    private var trashBusy = false, batteryBusy = false
    private var lastTrashBytes: Int64?
    private var hadFullDiskAccess: Bool?

    private var mainApp: NSRunningApplication? {
        if env["VUTIDY_HM_IGNORE_MAIN"] != nil { return nil }
        return NSRunningApplication.runningApplications(withBundleIdentifier: HealthMonitorPolicy.mainBundleID).first
    }

    func start() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        syncLanguage()
        if env["VUTIDY_HM_SELFTEST"] != nil { selfTest() }
        heartbeat()
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in Task { @MainActor in await self?.trashTick() } }
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.syncLanguage(); self?.heartbeat(); await self?.batteryTick() }
        }
        Task { @MainActor in try? await Task.sleep(nanoseconds: 3_000_000_000); await self.trashTick() }
    }

    /// Quyền thông báo hiện tại (notDetermined / denied / authorized…) và gửi một thông báo thử để thấy banner thật.
    private func selfTest() {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            let s = await UNUserNotificationCenter.current().notificationSettings()
            let names = [0: "notDetermined", 1: "denied", 2: "authorized", 3: "provisional", 4: "ephemeral"]
            FileHandle.standardError.write(Data("SELFTEST authorization=\(names[s.authorizationStatus.rawValue] ?? "?") alert=\(s.alertSetting.rawValue) banner-style=\(s.alertStyle.rawValue)\n".utf8))
            post(title: "Vutidy HealthMonitor", body: tr("Thùng rác đang chiếm %@, nên dọn.").replacingOccurrences(of: "%@", with: "2,4 GB") + " (test)", page: "trash", id: "selftest")
        }
    }

    private func syncLanguage() { L10n.adoptPreference(fromApp: HealthMonitorPolicy.mainBundleID) }

    // MARK: Trạng thái

    private func heartbeat() {
        let fda = FullDiskAccess.probe() ?? true
        HealthMonitorStatus(pid: ProcessInfo.processInfo.processIdentifier, hasFullDiskAccess: fda, trashBytes: lastTrashBytes).write()
        // Quyền Full Disk Access vừa được cấp: macOS chỉ áp dụng cho tiến trình mở lại, nên tự mở lại chính mình.
        if hadFullDiskAccess == false, fda { relaunchSelf() }
        hadFullDiskAccess = fda
    }

    private func relaunchSelf() {
        let cfg = NSWorkspace.OpenConfiguration(); cfg.createsNewApplicationInstance = true; cfg.activates = false
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: cfg) { _, _ in exit(0) }
    }

    // MARK: Thùng rác

    private func trashTick() async {
        guard !trashBusy, mainApp == nil else { return }
        trashBusy = true; defer { trashBusy = false }
        let sig = await Task.detached(priority: .utility) { TrashWatch.signature() }.value
        guard sig != lastSignature || Date().timeIntervalSince(lastFull) > 120 else { return }
        lastSignature = sig; lastFull = Date()
        let bytes: Int64?
        if let f = env["VUTIDY_HM_FAKE_TRASH"], let v = Int64(f) { bytes = v }
        else { bytes = await Task.detached(priority: .utility, operation: { await TrashWatch.measure() }).value }
        lastTrashBytes = bytes
        guard let bytes else { return }
        let d = UserDefaults.standard
        let limit = TrashWatch.limit(override: HealthMonitorPolicy.mainAppInt(TrashWatch.limitKey))
        let enabled = HealthMonitorPolicy.mainAppBool(TrashWatch.enabledKey, default: true)
        let last = HealthMonitorPolicy.effectiveLastNotified(own: Int64(d.integer(forKey: TrashWatch.notifiedKey)),
                                                             other: Int64(HealthMonitorPolicy.mainAppInt(TrashWatch.notifiedKey)))
        let decision = TrashWatch.decide(bytes: bytes, limit: limit, lastNotified: last, enabled: enabled)
        switch decision.stored {
        case .clear: d.removeObject(forKey: TrashWatch.notifiedKey)
        case .set(let v): d.set(Int(v), forKey: TrashWatch.notifiedKey)
        case .keep: break
        }
        if decision.notify {
            post(title: "Vutidy", body: trf("Thùng rác đang chiếm %@, nên dọn.", ByteFormat.string(bytes)), page: "trash", id: "trash")
        }
    }

    // MARK: Pin

    private func batteryTick() async {
        guard !batteryBusy, mainApp == nil else { return }
        batteryBusy = true; defer { batteryBusy = false }
        let d = UserDefaults.standard
        let s = sys.sample()
        guard BatteryDrain.isLow(s.battery) else { d.removeObject(forKey: BatteryDrain.notifiedKey); return }
        let top = await BatteryDrain.topConsumers()
        guard BatteryDrain.shouldAlert(s.battery, consumers: top) else { return }
        let apps = top.filter { $0.cpu >= BatteryDrain.minCPU / 2 }
        guard !apps.isEmpty, HealthMonitorPolicy.mainAppBool(BatteryDrain.enabledKey, default: true) else { return }
        let last = [d.object(forKey: BatteryDrain.notifiedKey) as? Date, HealthMonitorPolicy.mainAppValue(BatteryDrain.notifiedKey) as? Date].compactMap { $0 }.max()
        guard BatteryDrain.cooldownPassed(since: last) else { return }
        d.set(Date(), forKey: BatteryDrain.notifiedKey)
        let names = apps.prefix(2).map(\.name).joined(separator: ", ")
        post(title: tr("Pin đang tụt nhanh"),
             body: trf("Máy sẽ hết pin trong khoảng %@ phút vì %@. Cắm sạc hoặc đóng bớt app đó.", "\(s.battery?.minutesRemaining ?? 0)", names),
             page: "optimization", id: "battery")
    }

    // MARK: Thông báo

    private func post(title: String, body: String, page: String, id: String) {
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body; c.userInfo = ["page": page]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "vutidy.healthmonitor.\(id)", content: c, trigger: nil))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let page = response.notification.request.content.userInfo["page"] as? String
        Task { @MainActor in self.openMain(page: page) }
        completionHandler()
    }

    /// Hiện cả khi app đang ở phía trước (helper không có cửa sổ nên thực tế luôn ở nền).
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    // MARK: Mở Vutidy

    /// helper nằm ở Vutidy.app/Contents/Library/LoginItems/Vutidy HealthMonitor.app → đi lên 4 cấp là Vutidy.app.
    private var mainAppURL: URL? {
        var u = Bundle.main.bundleURL
        for _ in 0..<4 { u.deleteLastPathComponent() }
        if u.pathExtension == "app", FileManager.default.fileExists(atPath: u.appendingPathComponent("Contents/MacOS/Vutidy").path) { return u }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: HealthMonitorPolicy.mainBundleID)
    }

    private func openMain(page: String?) {
        if let running = NSRunningApplication.runningApplications(withBundleIdentifier: HealthMonitorPolicy.mainBundleID).first {
            if let page {
                DistributedNotificationCenter.default().postNotificationName(Notification.Name(HealthMonitorPolicy.openPageNotification),
                                                                             object: page, userInfo: nil, deliverImmediately: true)
            }
            running.activate(options: [])
        } else if let url = mainAppURL {
            let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = true
            if let page { cfg.arguments = ["--page", page] }
            NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, _ in }
        }
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let monitor = HealthMonitor()
    monitor.start()
    app.run()
}
