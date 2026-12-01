import SwiftUI
import CoreKit
import Modules

extension AppState {
    /// Ngưỡng báo (mặc định 2 GB). Để test: `defaults write <bundle-id> trashAlertBytes -int 1000000` (1 MB).
    static var trashAlertBytes: Int64 { TrashWatch.limit(override: UserDefaults.standard.integer(forKey: TrashWatch.limitKey)) }

    /// Đo Thùng rác (kể cả ổ ngoài). Không đo được khi thiếu Full Disk Access: kết quả rỗng khi đó KHÔNG có nghĩa là trống.
    func refreshTrashSize() async {
        guard let total = await Task.detached(priority: .utility, operation: { await TrashWatch.measure() }).value else { trashBytes = 0; return }
        trashBytes = total
        notifyTrashIfNeeded()
        pollSystem()
    }

    /// Báo (toast + thông báo hệ thống) ngay khi vượt ngưỡng, và báo lại mỗi lần Thùng rác lớn thêm khi vẫn đang vượt ngưỡng.
    func notifyTrashIfNeeded() {
        let d = UserDefaults.standard
        // Mốc "đã báo" lấy lớn hơn giữa app chính và HealthMonitor: helper vừa báo xong thì mở app không báo lại ngay.
        let last = HealthMonitorPolicy.effectiveLastNotified(own: Int64(d.integer(forKey: TrashWatch.notifiedKey)),
                                                             other: Int64(HealthMonitorPolicy.helperInt(TrashWatch.notifiedKey)))
        let decision = TrashWatch.decide(bytes: trashBytes, limit: Self.trashAlertBytes, lastNotified: last, enabled: notifyTrash)
        switch decision.stored {
        case .clear: d.removeObject(forKey: TrashWatch.notifiedKey)
        case .set(let v): d.set(Int(v), forKey: TrashWatch.notifiedKey)
        case .keep: break
        }
        guard decision.notify else { return }
        let text = trf("Thùng rác đang chiếm %@, nên dọn.", ByteFormat.string(trashBytes))
        notify(text, .warning, action: .openTrash)
        SystemNotifier.shared.post(title: "Vutidy", body: text, page: Page.trash.rawValue)
        TrashAlertPanel.shared.show(state: self)
    }

    /// Đo ngay sau khi mở app; sau đó mỗi 5 giây kiểm tra chữ ký rẻ, đo lại ngay khi đổi (và tối đa mỗi 2 phút để bắt thay đổi ở thư mục con).
    func startTrashWatch() {
        trashWatchTask?.cancel()
        trashWatchTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            var lastSig = ""
            var lastFull = Date.distantPast
            while !Task.isCancelled {
                guard let self else { return }
                let sig = await Task.detached(priority: .utility) { TrashWatch.signature() }.value
                if sig != lastSig || Date().timeIntervalSince(lastFull) > 120 {
                    lastSig = sig; lastFull = Date()
                    await self.refreshTrashSize()
                }
                try? await Task.sleep(nanoseconds: 5 * 1_000_000_000)
            }
        }
    }
}
