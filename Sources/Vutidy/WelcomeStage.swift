import SwiftUI
import CoreKit

/// Màn chào lần mở đầu, ngay trong Smart Scan (theo tinh thần "Welcome to CleanMyMac"): một khối kính lớn ở giữa, lời chào, một dòng mô tả,
/// nút Quét lớn ở đáy. Không thẻ, không bảng thiết lập — chỉ MỘT việc để làm. Quyền Full Disk Access chỉ hiện khi đang thiếu (một dòng nhỏ có nút).
struct WelcomeStage: View {
    @EnvironmentObject var state: AppState
    @ViewState private var shown = false
    @ViewState private var float = false

    private var motion: Bool { !state.reduceMotion }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 20)
            ZStack {
                HeroArt(page: .smartScan, size: 190, symbolOverride: "")
                // Logo V của Vutidy thay cho biểu tượng chung, đặt giữa khối kính.
                LogoMark(size: 150, tile: false).shadow(color: Color.black.opacity(0.28), radius: 8, y: 4)
            }
            .frame(width: 280, height: 280)
                .offset(y: float ? -6 : 6)
                .reveal(0, shown: shown, motion: motion)
            Text(tr("Chào mừng đến với Vutidy"))
                .font(.vt(size: 34, weight: .semibold)).foregroundStyle(Theme.Text.primary).multilineTextAlignment(.center)
                .padding(.top, 6).reveal(1, shown: shown, motion: motion)
            Text(tr("Giữ cho Mac của bạn sạch, nhanh và an toàn. Vutidy không xóa gì khi bạn chưa đồng ý."))
                .font(.vt(size: 15)).foregroundStyle(Theme.Text.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 460).padding(.top, 10)
                .reveal(2, shown: shown, motion: motion)
            if !state.hasFDA { permissionNote.padding(.top, 22).reveal(3, shown: shown, motion: motion) }
            Spacer(minLength: 24)
            ScanButton(title: tr("Quét"), symbol: "sparkles") {
                state.finishWelcome()
                Task { await state.runSmartScan() }
            }
            .keyboardShortcut(.defaultAction).reveal(4, shown: shown, motion: motion)
            Button { state.finishWelcome() } label: {
                Text(tr("Để sau")).font(.vt(size: 12.5, weight: .medium)).foregroundStyle(Theme.Text.tertiary)
            }
            .buttonStyle(PlainPointerStyle()).padding(.top, 14).padding(.bottom, 8).reveal(5, shown: shown, motion: motion)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            shown = true
            if motion { withAnimation(.easeInOut(duration: 3.4).repeatForever(autoreverses: true)) { float = true } }
        }
    }

    /// Một dòng, chỉ khi thiếu Full Disk Access: nói rõ hậu quả và có nút cấp quyền.
    private var permissionNote: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.shield").font(.system(size: 14)).foregroundStyle(Theme.Review.base)
            Text(tr("Thiếu Full Disk Access — một số mục (Mail, Photos, Safari) sẽ không quét được."))
                .font(Theme.Font.caption).foregroundStyle(Theme.Text.primary).lineLimit(1)
            Button { state.grantFullDiskAccess() } label: { Text(tr("Cấp quyền…")) }
                .buttonStyle(SecondaryButtonStyle()).controlSize(.small)
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 7)
        .background(Capsule().fill(Theme.Review.tint))
        .overlay(Capsule().strokeBorder(Theme.Review.base.opacity(0.3)))
    }
}

private extension View {
    /// Hiện dần từ dưới lên, lệch nhịp theo thứ tự. Tắt khi người dùng bật "Giảm chuyển động".
    func reveal(_ order: Int, shown: Bool, motion: Bool) -> some View {
        opacity(shown ? 1 : 0).offset(y: shown || !motion ? 0 : 14)
            .animation(motion ? .easeOut(duration: 0.55).delay(0.07 * Double(order)) : nil, value: shown)
    }
}
