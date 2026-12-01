import SwiftUI
import AppKit
import CoreKit
import Modules

/// Luồng cấp lại Full Disk Access có hướng dẫn: hiện thẻ hướng dẫn ngay trong cửa sổ Vutidy (không còn bảng nổi che màn hình), có
/// biểu tượng Vutidy để kéo vào danh sách của System Settings, tự phát hiện khi quyền đã được cấp, và có nút đặt lại quyền khi nó bị kẹt.
@MainActor
final class PermissionGuide {
    static let shared = PermissionGuide()
    private weak var state: AppState?
    private var poll: Task<Void, Never>?

    /// Hướng dẫn cho app chính hay cho HealthMonitor (app riêng nên macOS cấp quyền riêng, có dòng riêng trong danh sách).
    enum Target { case app, helper }

    static let fdaURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

    func show(state: AppState, target: Target = .app) {
        guard AppDelegate.canRelaunch else { state.notify(AppDelegate.unbundledFDAMessage, .warning); return }
        self.state = state
        state.fdaGuideTarget = target
        state.fdaGuideOpen = true
        state.showMainWindow()
        poll?.cancel()
        poll = Task { @MainActor [weak self] in
            // macOS cập nhật quyền ngay khi bạn bật công tắc; hỏi lại mỗi giây cho đến khi thấy.
            while !Task.isCancelled {
                // Đã cấp: app chính được macOS hỏi thoát và mở lại; HealthMonitor tự mở lại chính nó khi thấy có quyền.
                if target == .helper {
                    state.refreshHealthMonitor()
                    if state.healthMonitorStatus?.hasFullDiskAccess == true { self?.close(); return }
                } else {
                    state.checkFDA()
                    if state.hasFDA { self?.close(); return }
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if state.fdaGuideOpen == false { return }
            }
        }
    }

    func close() {
        poll?.cancel(); poll = nil
        state?.fdaGuideOpen = false
    }

    /// Xóa quyền đã lưu của Vutidy (`tccutil reset`) — dùng khi quyền bị kẹt hoặc danh sách có nhiều dòng Vutidy lẫn lộn.
    static func resetFullDiskAccess(helper: Bool = false) async -> ProcessResult {
        let id = helper ? HealthMonitorPolicy.helperBundleID : (Bundle.main.bundleIdentifier ?? "com.vutidy.app")
        return await ProcessRunner.run(["tccutil", "reset", "SystemPolicyAllFiles", id], timeout: 15)
    }
}

struct PermissionGuideView: View {
    @EnvironmentObject var state: AppState
    let close: () -> Void
    @ViewState private var resetting = false
    private var forHelper: Bool { state.fdaGuideTarget == .helper }
    private var targetURL: URL { forHelper ? AppState.healthMonitorURL : Bundle.main.bundleURL }
    private var targetName: String { forHelper ? "Vutidy HealthMonitor" : "Vutidy" }

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 18)).foregroundStyle(Theme.Review.base)
                Text(forHelper ? tr("Cho phép Full Disk Access cho HealthMonitor") : tr("Cho phép Full Disk Access"))
                    .font(.vt(size: 16, weight: .bold)).foregroundStyle(.white)
                Spacer()
                Button { close() } label: { Image(systemName: "xmark").font(.system(size: 11, weight: .bold)) }
                    .buttonStyle(PlainPointerStyle()).foregroundStyle(Theme.Text.secondary)
            }

            Group {
                HStack(alignment: .top, spacing: 14) {
                    VStack(alignment: .leading, spacing: 6) {
                        step("1", forHelper ? tr("Trong danh sách của System Settings, bật công tắc Vutidy HealthMonitor.") : tr("Trong danh sách của System Settings, bật công tắc Vutidy."))
                        step("2", forHelper ? tr("Chưa thấy Vutidy HealthMonitor? Kéo biểu tượng bên cạnh vào danh sách.") : tr("Chưa thấy Vutidy? Kéo biểu tượng bên cạnh vào danh sách."))
                        step("3", tr("Nhập mật khẩu hoặc dùng Touch ID nếu macOS hỏi."))
                    }
                    Spacer(minLength: 0)
                    VStack(spacing: 5) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: targetURL.path))
                            .resizable().frame(width: 56, height: 56)
                            .onDrag { NSItemProvider(contentsOf: targetURL) ?? NSItemProvider() }
                            .help(tr("Kéo biểu tượng này vào danh sách"))
                        Text(targetName).font(Theme.Font.caption).foregroundStyle(Theme.Text.secondary)
                    }
                }
                HStack(spacing: 8) {
                    VSpinner(size: 13, lineWidth: 2)
                    Text(tr("Đang chờ bạn cấp quyền…")).font(Theme.Font.caption).foregroundStyle(Theme.Text.secondary).lineLimit(1)
                    Spacer(minLength: 0)
                }
                HStack(spacing: 8) {
                    Button(tr("Hiện trong Finder")) { NSWorkspace.shared.activateFileViewerSelecting([targetURL]) }
                        .buttonStyle(SecondaryButtonStyle()).controlSize(.small)
                        .help(tr("Mở Finder và chọn sẵn app để kéo vào danh sách, hoặc bấm + rồi chọn nó."))
                    Button(tr("Mở System Settings")) { NSWorkspace.shared.open(PermissionGuide.fdaURL) }.buttonStyle(SecondaryButtonStyle()).controlSize(.small)
                    Spacer(minLength: 0)
                    Button(tr("Đặt lại quyền")) { reset() }.buttonStyle(TextActionStyle(color: Theme.Text.secondary)).disabled(resetting)
                        .help(tr("Dùng khi Vutidy đã bật nhưng vẫn báo thiếu quyền, hoặc có nhiều dòng Vutidy trong danh sách."))
                }
            }
        }
        .padding(18).frame(width: 500).fixedSize(horizontal: false, vertical: true)
        .background(Color(white: 0.11).opacity(0.97))
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
    }

    func step(_ n: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(n).font(.vt(size: 11, weight: .bold)).foregroundStyle(.white)
                .frame(width: 18, height: 18).background(Circle().fill(Color.white.opacity(0.16)))
            Text(text).font(Theme.Font.body).foregroundStyle(Theme.Text.primary).fixedSize(horizontal: false, vertical: true)
        }
    }

    func reset() {
        resetting = true
        Task {
            let r = await PermissionGuide.resetFullDiskAccess(helper: forHelper)
            resetting = false
            if r.ok {
                state.checkFDA()
                state.notify(tr("Đã đặt lại quyền. Hãy bật lại Vutidy trong System Settings."))
                NSWorkspace.shared.open(PermissionGuide.fdaURL)
            } else {
                state.notify(trf("Không đặt lại được quyền: %@", r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)), .warning)
            }
        }
    }
}

extension AppState {
    func grantFullDiskAccess() { PermissionGuide.shared.show(state: self) }

    /// Đặt lại quyền Full Disk Access (sau khi hỏi xác nhận), rồi mở hướng dẫn cấp lại.
    func resetFullDiskAccess() async {
        let r = await PermissionGuide.resetFullDiskAccess()
        checkFDA()
        if r.ok {
            notify(tr("Đã đặt lại quyền. Hãy bật lại Vutidy trong System Settings."))
            grantFullDiskAccess()
        } else {
            notify(trf("Không đặt lại được quyền: %@", r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)), .warning)
        }
    }
}
