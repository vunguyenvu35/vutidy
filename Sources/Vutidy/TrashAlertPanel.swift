import SwiftUI
import AppKit
import CoreKit

/// Popup nhỏ ngay dưới icon Vutidy trên thanh menu khi Thùng rác vượt ngưỡng (kiểu CleanMyMac): tiêu đề, dung lượng, Bỏ qua / Xóa Thùng rác.
@MainActor
final class TrashAlertPanel {
    static let shared = TrashAlertPanel()
    private var panel: NSPanel?
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    private let model = Model()
    /// Trong ngần ấy giây đầu, bấm ra ngoài không đóng popup.
    private static let graceSeconds: TimeInterval = 12

    final class Model: ObservableObject { @Published var bytes: Int64 = 0; @Published var limit: Int64 = 0; @Published var arrowX: CGFloat = 180 }

    /// Hiện (hoặc cập nhật số liệu nếu đang hiện).
    func show(state: AppState) {
        model.bytes = state.trashBytes; model.limit = AppState.trashAlertBytes
        if panel?.isVisible == true { return }
        let view = TrashAlertView(model: model,
            ignore: { [weak self] in self?.close() },
            open: { [weak self] in self?.close(); state.perform(.openTrash) },
            empty: { [weak self] in
                self?.close()
                Task { @MainActor in await state.scan("trash"); await state.clean("trash", mode: .permanent) }
            })
        let host = NSHostingView(rootView: view)
        let size = host.fittingSize
        let (origin, arrowX) = placement(for: size)
        model.arrowX = arrowX
        let p = NSPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.contentView = host; p.isOpaque = false; p.backgroundColor = .clear; p.hasShadow = true
        p.level = .statusBar; p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isReleasedWhenClosed = false
        p.setFrameOrigin(origin)
        p.orderFrontRegardless()
        panel = p
        // Bấm ra ngoài thì đóng, nhưng chỉ sau một khoảng ân hạn: popup tự bật lên lúc người dùng đang thao tác ở app khác,
        // một cú click đang dở sẽ làm nó tắt ngay trước khi kịp đọc.
        let shownAt = Date()
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                // Bấm vào icon Vutidy trên thanh menu = đã thấy thông báo, vào màn hình dọn dẹp: đóng ngay, không chờ ân hạn.
                let onIcon = self.statusIconFrame()?.insetBy(dx: -4, dy: -4).contains(NSEvent.mouseLocation) == true
                if onIcon || Date().timeIntervalSince(shownAt) > Self.graceSeconds { self.close() }
            }
        } as Any)
        // Mở app bằng cách khác (Dock, Spotlight, bấm cửa sổ) cũng đóng popup.
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.close() }
        })
    }

    private func statusIconFrame() -> NSRect? {
        NSApp.windows.first(where: { String(describing: type(of: $0)).contains("StatusBar") && $0.isVisible })?.frame
    }

    func close() {
        monitors.forEach(NSEvent.removeMonitor)
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        monitors = []
        panel?.orderOut(nil); panel = nil
    }

    /// Đặt ngay dưới icon Vutidy (đầu mũi tên chạm sát icon) và trả về vị trí ngang của mũi tên trong popup.
    /// Không tìm thấy icon thì góc phải trên màn hình.
    private func placement(for size: NSSize) -> (NSPoint, CGFloat) {
        let screen = NSScreen.main ?? NSScreen.screens[0]
        var x = screen.frame.maxX - size.width - 16
        var top = screen.visibleFrame.maxY
        var iconX = x + size.width - 40
        if let w = NSApp.windows.first(where: { String(describing: type(of: $0)).contains("StatusBar") && $0.isVisible }) {
            iconX = w.frame.midX; top = w.frame.minY - 2
            x = iconX - size.width / 2
        }
        x = min(max(x, screen.frame.minX + 8), screen.frame.maxX - size.width - 8)
        let arrowX = min(max(iconX - x, 30), size.width - 30)
        return (NSPoint(x: x, y: top - size.height), arrowX)
    }
}

/// Bong bóng bo góc có mũi tên nhô lên ở đỉnh, trỏ vào icon trên thanh menu.
private struct BubbleShape: Shape {
    var arrowX: CGFloat
    var radius: CGFloat = 20
    var arrowH: CGFloat = 12
    var arrowW: CGFloat = 34
    var animatableData: CGFloat { get { arrowX } set { arrowX = newValue } }
    func path(in r: CGRect) -> Path {
        let top = r.minY + arrowH, ax = min(max(arrowX, radius + arrowW / 2), r.maxX - radius - arrowW / 2)
        var p = Path()
        p.move(to: CGPoint(x: r.minX + radius, y: top))
        p.addLine(to: CGPoint(x: ax - arrowW / 2, y: top))
        // Gờ mềm như popover của macOS: hai đường cong trơn gặp nhau ở đỉnh bo tròn.
        p.addCurve(to: CGPoint(x: ax, y: r.minY), control1: CGPoint(x: ax - arrowW * 0.22, y: top), control2: CGPoint(x: ax - arrowW * 0.20, y: r.minY))
        p.addCurve(to: CGPoint(x: ax + arrowW / 2, y: top), control1: CGPoint(x: ax + arrowW * 0.20, y: r.minY), control2: CGPoint(x: ax + arrowW * 0.22, y: top))
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: top), tangent2End: CGPoint(x: r.maxX, y: top + radius), radius: radius)
        p.addArc(tangent1End: CGPoint(x: r.maxX, y: r.maxY), tangent2End: CGPoint(x: r.maxX - radius, y: r.maxY), radius: radius)
        p.addArc(tangent1End: CGPoint(x: r.minX, y: r.maxY), tangent2End: CGPoint(x: r.minX, y: r.maxY - radius), radius: radius)
        p.addArc(tangent1End: CGPoint(x: r.minX, y: top), tangent2End: CGPoint(x: r.minX + radius, y: top), radius: radius)
        p.closeSubpath()
        return p
    }
}

private struct TrashAlertView: View {
    @ObservedObject var model: TrashAlertPanel.Model
    var ignore: () -> Void, open: () -> Void, empty: () -> Void
    private var shape: BubbleShape { BubbleShape(arrowX: model.arrowX) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(tr("Đã đến lúc dọn Thùng rác!")).font(.vt(size: 17, weight: .bold, design: .rounded)).foregroundStyle(.white)
                Text(trf("Dung lượng file trong Thùng rác đã vượt giới hạn %@.", ByteFormat.string(model.limit).replacingOccurrences(of: " ", with: "\u{00A0}")))
                    .font(Theme.Font.body).foregroundStyle(Theme.Text.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                IconTile(symbol: "trash", tint: Theme.Review.base, size: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(tr("Thùng rác")).font(Theme.Font.heading).foregroundStyle(.white)
                    Button(action: open) {
                        Text(tr("Mở Vutidy")).font(Theme.Font.caption).foregroundStyle(Theme.Text.secondary)
                    }.buttonStyle(.plain).pointerCursor()
                }
                Spacer(minLength: 8)
                Text(ByteFormat.string(model.bytes)).font(.vt(size: 20, weight: .bold, design: .rounded).monospacedDigit()).foregroundStyle(.white)
            }
            .padding(12)
            .glassSurface(radius: Theme.Radius.card, strong: false)
            HStack(spacing: 10) {
                Button(tr("Bỏ qua"), action: ignore).buttonStyle(SecondaryButtonStyle(fullWidth: true))
                Button(tr("Xóa Thùng rác"), action: empty).buttonStyle(DangerButtonStyle(fullWidth: true))
            }
        }
        .padding(16)
        .padding(.top, 12)   // chỗ cho mũi tên
        .frame(width: 360)
        .background(ZStack { PageBackground(page: .trash); Color.black.opacity(0.18) })
        .clipShape(shape)
        .overlay(shape.stroke(Color.white.opacity(0.18), lineWidth: 1))
        .environment(\.currentPage, .trash)
        .environment(\.colorScheme, .dark)
    }
}
