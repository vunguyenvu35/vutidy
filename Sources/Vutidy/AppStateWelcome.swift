import SwiftUI

/// Lời chào lần mở đầu: nằm NGAY TRONG trang Smart Scan (hero đổi thành lời chào + thẻ "Thiết lập nhanh" bên dưới), không phải một màn riêng.
/// Hết khi người dùng bấm "Để sau", hoặc bắt đầu quét lần đầu. Chưa xong thì lần mở sau vẫn còn (vd. sau khi macOS bắt mở lại app vì vừa cấp Full Disk Access).
extension AppState {
    static let welcomeDoneKey = "welcomeDone"

    func setupWelcome() {
        let env = ProcessInfo.processInfo.environment
        // Chụp màn hình/kiểm thử: VUTIDY_OPEN=welcome ép hiện; mọi chế độ chụp khác (VUTIDY_PAGE, _OPEN, _SCAN) thì không hiện.
        if env["VUTIDY_OPEN"] == "welcome" { welcomeOpen = true; return }
        guard env["VUTIDY_PAGE"] == nil, env["VUTIDY_OPEN"] == nil, env["VUTIDY_SCAN"] == nil else { return }
        welcomeOpen = !UserDefaults.standard.bool(forKey: Self.welcomeDoneKey)
    }

    func finishWelcome() {
        UserDefaults.standard.set(true, forKey: Self.welcomeDoneKey)
        welcomeOpen = false
    }
}
