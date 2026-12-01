import SwiftUI
import CoreKit
import Modules

extension AppState {
    /// Ngưỡng báo (mặc định 2 GB). Để test: `defaults write <bundle-id> trashAlertBytes -int 1000000` (1 MB).
    static var trashAlertBytes: Int64 {
        let v = UserDefaults.standard.integer(forKey: "trashAlertBytes")
        return v > 0 ? Int64(v) : 2_000_000_000
    }

    /// Đo Thùng rác (kể cả ổ ngoài). Không đo được khi thiếu Full Disk Access: kết quả rỗng khi đó KHÔNG có nghĩa là trống.
    func refreshTrashSize() async {
        guard !TrashModule.isBlocked else { trashBytes = 0; return }
        let total = await Task.detached(priority: .utility) { () -> Int64 in
            ((try? await TrashModule().scan { _ in }) ?? []).reduce(0) { $0 + $1.allocatedSize }
        }.value
        trashBytes = total
        notifyTrashIfNeeded()
        pollSystem()
    }

    /// Báo (toast + thông báo hệ thống) ngay khi vượt ngưỡng, và báo lại mỗi lần Thùng rác lớn thêm khi vẫn đang vượt ngưỡng.
    func notifyTrashIfNeeded() {
        let d = UserDefaults.standard
        guard trashBytes > Self.trashAlertBytes else { d.removeObject(forKey: "trashNotifiedBytes"); return }
        guard notifyTrash else { return }
        let prev = Int64(d.integer(forKey: "trashNotifiedBytes"))
        guard trashBytes > prev else { return }
        d.set(Int(trashBytes), forKey: "trashNotifiedBytes")
        let text = trf("Thùng rác đang chiếm %@, nên dọn.", ByteFormat.string(trashBytes))
        notify(text, .warning, action: .openTrash)
        SystemNotifier.shared.post(title: "Vutidy", body: text, page: Page.trash.rawValue)
        TrashAlertPanel.shared.show(state: self)
    }

    /// Chữ ký rẻ của Thùng rác (mtime + số mục cấp 1) để phát hiện có file mới mà không phải duyệt cả thùng.
    nonisolated private static func trashSignature() -> String {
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

    /// Đo ngay sau khi mở app; sau đó mỗi 5 giây kiểm tra chữ ký rẻ, đo lại ngay khi đổi (và tối đa mỗi 2 phút để bắt thay đổi ở thư mục con).
    func startTrashWatch() {
        trashWatchTask?.cancel()
        trashWatchTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            var lastSig = ""
            var lastFull = Date.distantPast
            while !Task.isCancelled {
                guard let self else { return }
                let sig = await Task.detached(priority: .utility) { Self.trashSignature() }.value
                if sig != lastSig || Date().timeIntervalSince(lastFull) > 120 {
                    lastSig = sig; lastFull = Date()
                    await self.refreshTrashSize()
                }
                try? await Task.sleep(nanoseconds: 5 * 1_000_000_000)
            }
        }
    }
}
