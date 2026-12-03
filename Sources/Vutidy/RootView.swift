import SwiftUI
import CoreKit

struct RootView: View {
    @EnvironmentObject var state: AppState

    /// Các trang tự quản lý cuộn để ghim thanh hành động ở đáy cửa sổ.
    var ownsScroll: Bool { [.systemJunk, .devJunk, .ai, .trash, .privacy, .mail, .photoJunk, .spaceLens, .uninstaller, .extensions].contains(state.section) }

    var body: some View {
        ZStack(alignment: .top) {
        WindowBackground(current: state.section)
        HStack(spacing: 0) {
            Sidebar().frame(width: Theme.Layout.sidebarColumn)
            VStack(spacing: 0) {
                if ownsScroll {
                    pageContent
                } else {
                    GeometryReader { geo in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 16) {
                                FDABannerIfNeeded()
                                TrashBannerIfNeeded()
                                pageContent
                            }
                            // Nội dung luôn cao ít nhất bằng cửa sổ để hero có thể giãn, không để trống phía dưới.
                            .frame(maxWidth: .infinity, minHeight: max(0, geo.size.height - 52), alignment: .topLeading)
                            .padding(.horizontal, 28).padding(.bottom, 20).padding(.top, 32)
                            .vtScroller()
                        }
                        // Panel Assistant nổi lên trên và chừa một khe 12pt bên phải: ẩn thanh cuộn của trang phía sau để nó không lộ ra ở khe đó.
                        .scrollIndicators(state.assistantOpen ? .hidden : .automatic)
                    }
                }
            }
            // Đầu trang (tiêu đề + nút) thẳng hàng với mép trên tấm kính sidebar; mỗi trang đã có sẵn lề trên 32.
            .padding(.top, max(0, (state.isFullScreen ? 16 : state.titleBarCenter * 2) - 32))
        }
        // Dải trên cùng không để trống: nhóm › trang hiện tại, căn giữa cột nội dung, ngang hàng 3 nút đèn và nút Trợ lý.
        .overlay(alignment: .top) { breadcrumbStrip }
        }
        .background(Color.black)
        .environment(\.currentPage, state.section)
        .background(WindowConfigurator(onTitleBarCenter: { state.titleBarCenter = $0 }, onFullScreen: { state.isFullScreen = $0 }))
        .overlay(alignment: .topLeading) {
            // Dải tiêu đề phía trên vùng nội dung: kéo cửa sổ, double-click để phóng to/thu nhỏ.
            // NSView thật luôn thắng hit-test so với nút SwiftUI, nên tắt khi có lớp phủ (Settings phóng to đặt nút ✕ ngay dưới dải này).
            TitleBarArea().frame(height: 28).padding(.leading, Theme.Layout.sidebarColumn).padding(.trailing, 150)   // chừa chỗ nút Assistant (NSView thắng hit-test nút SwiftUI)
                .allowsHitTesting(!state.settingsOpen && !state.paletteOpen && state.confirmRequest == nil)
        }
        .overlay(alignment: .bottom) {
            if state.fdaGuideOpen {
                PermissionGuideView(close: { PermissionGuide.shared.close() }).padding(.bottom, 28)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: state.fdaGuideOpen)
        // Tâm nút ngang tâm 3 nút đèn giao thông, mép phải thẳng với mép phải nội dung trang (lề 28) để không lệch so với các nút của trang.
        .overlay(alignment: .topTrailing) { AssistantButton().padding(.top, state.isFullScreen ? 10 : max(4, state.titleBarCenter - 13)).padding(.trailing, 28) }
        .overlay(alignment: .bottomTrailing) { ToastStack() }
        .overlay { if state.assistantOpen { AssistantPanel() } }
        .animation(.spring(response: 0.32, dampingFraction: 0.86), value: state.assistantOpen)
        .overlay { if state.settingsOpen { SettingsOverlay() } }
        .overlay { if state.paletteOpen { CommandPalette() } }
        .overlay { if let req = state.confirmRequest { ConfirmDialogView(request: req) } }
        .animation(.easeOut(duration: 0.18), value: state.confirmRequest != nil)
        .animation(.easeOut(duration: 0.2), value: state.settingsOpen)
        .animation(.easeOut(duration: 0.16), value: state.paletteOpen)
        .animation(.spring(response: 0.45, dampingFraction: 0.82), value: state.toasts.map(\.id))
        .animation(.easeInOut(duration: 0.24), value: state.section)
        .transaction { t in if state.reduceMotion { t.animation = nil } }
        .id("\(state.language)|\(state.typographyKey)")
        .ignoresSafeArea(.container, edges: .top)
    }

    var breadcrumbStrip: some View {
        let group = Page.groups.first { $0.1.contains(state.section) }?.0 ?? ""
        return HStack(spacing: 8) {
            if !group.isEmpty {
                Text(group)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).opacity(0.7)
            }
            Text(state.section.title).foregroundStyle(Theme.Text.secondary)
        }
        .font(.vt(size: 12.5, weight: .medium)).foregroundStyle(Theme.Text.tertiary)
        .padding(.leading, Theme.Layout.sidebarColumn)
        .frame(height: state.isFullScreen ? 32 : state.titleBarCenter * 2)
        .frame(maxWidth: .infinity)
        .allowsHitTesting(false)
        .opacity(state.welcomeOpen && state.section == .smartScan ? 0 : 1)
    }

    /// Mỗi trang có `id` riêng để SwiftUI cross-fade giữa hai trang (và chạy lại `.task` khi đổi mục).
    var pageContent: some View { detail.id(state.section).transition(.opacity) }

    @ViewBuilder var detail: some View {
        switch state.section {
        case .smartScan: SmartScanView()
        case .systemJunk, .devJunk, .ai, .trash, .privacy, .mail, .photoJunk: CleanupView(section: state.section)
        case .protection: ProtectionView()
        case .malware: MalwareView()
        case .optimization: OptimizationView()
        case .maintenance: MaintenanceView()
        case .uninstaller: UninstallerView()
        case .extensions: ExtensionsView()
        case .updater: UpdaterView()
        case .spaceLens: SpaceLensView()
        case .largeFiles: LargeFilesView()
        case .duplicates: DuplicatesView()
        case .cloud: CloudView()
        case .quarantine: QuarantineView()
        }
    }
}

/// Banner thiếu Full Disk Access: chỉ hiện ở trang cần quyền này và có thể ẩn.
struct FDABannerIfNeeded: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        if !state.hasFDA && !state.fdaDismissed && [.smartScan, .systemJunk, .mail, .photoJunk, .privacy, .cloud, .spaceLens].contains(state.section) {
            FDABanner(message: AppDelegate.canRelaunch
                          ? tr("Thiếu Full Disk Access — một số mục (Mail, Photos, Safari) sẽ không quét được.")
                          : AppDelegate.unbundledFDAMessage,
                      onDismiss: { state.fdaDismissed = true })
        }
    }
}

/// Gợi ý dọn Thùng rác ở trang chủ (Smart Scan): dùng chung thẻ `trash-full` và cách ẩn 7 ngày với băng chuyền ở popover.
struct TrashBannerIfNeeded: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        if state.section == .smartScan, let r = state.recommendations.first(where: { $0.id == "trash-full" }) {
            HStack(spacing: 12) {
                Image(systemName: "trash").foregroundStyle(Theme.Review.base)
                Text(r.title).font(Theme.Font.caption).foregroundStyle(Theme.Text.primary)
                Spacer()
                Button { state.section = .trash } label: { Label(r.actionTitle, systemImage: "trash") }
                    .buttonStyle(PrimaryButtonStyle()).controlSize(.small)
                Button { state.dismissStore.dismiss(r); state.pollSystem() } label: { Image(systemName: "xmark") }
                    .buttonStyle(PlainPointerStyle()).foregroundStyle(Theme.Text.secondary).help(tr("Ẩn thông báo"))
            }
            .padding(12).background(RoundedRectangle(cornerRadius: 12).fill(Theme.Review.tint))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.Review.base.opacity(0.3)))
        }
    }
}

struct Sidebar: View {
    @EnvironmentObject var state: AppState

    @ViewState private var searchHover = false

    /// Dải trên cùng của sidebar: chỉ chừa chỗ cho 3 nút đèn giao thông và là vùng kéo cửa sổ (không còn logo/tên app).
    private var brandHeader: some View {
        Color.clear
            .frame(height: state.isFullScreen ? 16 : state.titleBarCenter * 2)   // tâm hàng = tâm 3 nút đèn giao thông (full screen: không có nút)
            .background(TitleBarArea())
    }

    /// Sidebar nổi: dải tiêu đề (ba nút đèn) rồi một tấm kính bo góc cách mép cửa sổ,
    /// trải trên nền gradient của trang. Phóng to/full screen: tấm giữ nguyên bề rộng, chỉ mép trên dịch lên vì không còn ba nút.
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            brandHeader
            panel
                .padding(.leading, 12).padding(.trailing, 16).padding(.bottom, 12)
        }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { state.paletteOpen = true } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").font(.system(size: 12))
                    Text(tr("Tìm tính năng…")).font(.vt(size: 12.5)).lineLimit(1)
                    Spacer(minLength: 0)
                    // Phím tắt chỉ hiện khi rê chuột vào (dùng opacity để ô tìm kiếm không đổi bố cục).
                    KeyCaps(symbols: ["⌘", "K"]).opacity(searchHover ? 1 : 0).animation(.easeOut(duration: 0.15), value: searchHover)
                }
                .foregroundStyle(Theme.Text.secondary).padding(.horizontal, 10).frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.10)))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.white.opacity(0.10)))
            }.buttonStyle(PlainPointerStyle()).onHover { searchHover = $0 }.padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 10)
            .help(tr("Mở nhanh (tìm tính năng)"))

            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Page.groups, id: \.0) { name, items in
                        VStack(alignment: .leading, spacing: 1) {
                            if !name.isEmpty {
                                Text(name).font(.vt(size: 12.5, weight: .medium))
                                    .foregroundStyle(Theme.Text.secondary).padding(.horizontal, 12).padding(.bottom, 3)
                            }
                            ForEach(items) { s in NavRow(section: s) }
                        }
                    }
                }.padding(.horizontal, 12).padding(.bottom, 8)
            }

            UpdateBadgeCard()
            QuarantineCard().padding(.horizontal, 12).padding(.top, 6)
            footer.padding(.horizontal, 14).padding(.vertical, 10)
        }
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .glassSurface(radius: 20, strong: true)
        .frame(width: Theme.Layout.sidebarWidth)
    }

    /// Ngôn ngữ · Real-time · Cài đặt (trước đây nằm ở thanh trên cùng).
    var footer: some View {
        HStack(spacing: 12) {
            LanguageMenu()
            Spacer(minLength: 0)
            Button { state.setRealtime(!state.realtimeOn) } label: {
                HStack(spacing: 5) {
                    Circle().fill(state.realtimeOn ? Theme.Signal.base : Theme.Text.tertiary).frame(width: 7, height: 7)
                    Text("Real-time").font(Theme.Font.label)
                }.foregroundStyle(Theme.Text.secondary)
            }.buttonStyle(PlainPointerStyle())
            .help(state.realtimeOn ? tr("Real-time bật") : tr("Real-time tắt"))
            Button { state.openSettings(.general) } label: {
                Image(systemName: "gearshape").font(.system(size: 14))
                    .overlay(alignment: .topTrailing) { if state.hasUpdate { Circle().fill(Theme.Signal.base).frame(width: 7, height: 7).offset(x: 3, y: -3) } }
            }
                .buttonStyle(PlainPointerStyle()).foregroundStyle(Theme.Text.secondary).help(tr("Mở Cài đặt") + " (⌘,)")
        }
    }
}

struct NavRow: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var store: ShortcutStore
    let section: Page
    @ViewState private var hover = false

    var body: some View {
        let active = state.section == section
        Button { state.section = section } label: {
            HStack(spacing: 11) {
                SolidIcon(symbol: section.icon, tint: section.tint, size: 24, flat: true)
                Text(section.title).font(.vt(size: 13.5, weight: active ? .semibold : .regular)).lineLimit(1)
                Spacer(minLength: 0)
                if let cid = section.cleanupID, state.cleaning.contains(cid) || state.scanning.contains(cid) {
                    VSpinner(size: 13, lineWidth: 2)
                } else if hover, let c = store.combo(forPage: section) {
                    Text(c.display.replacingOccurrences(of: " ", with: "")).font(.vt(size: 11, weight: .medium, design: .rounded)).foregroundStyle(Theme.Text.tertiary)
                }
            }
            .foregroundStyle(active ? Theme.Text.primary : Theme.Text.primary.opacity(0.86))
            .padding(.horizontal, 10).frame(minHeight: 38)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(active ? Color.black.opacity(0.26) : (hover ? Color.white.opacity(0.08) : .clear)))
            .animation(.easeOut(duration: 0.14), value: active)
            .animation(.easeOut(duration: 0.12), value: hover)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainPointerStyle()).onHover { hover = $0 }
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

struct QuarantineCard: View {
    @EnvironmentObject var state: AppState
    var body: some View {
        Button { state.section = .quarantine } label: {
            HStack(spacing: 12) {
                SolidIcon(symbol: "archivebox.fill", tint: Theme.Signal.base, size: 34)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Quarantine").font(.vt(size: 13, weight: .semibold))
                    Text(ByteFormat.string(state.quarantineBytes) + " · " + trf("%@ mục", "\(state.quarantineEntries.count)"))
                        .font(Theme.Font.caption).foregroundStyle(Theme.Text.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Theme.Text.tertiary)
            }
            .foregroundStyle(Theme.Text.primary).padding(12)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.06)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.Border.subtle))
        }.buttonStyle(PlainPointerStyle())
    }
}

enum ToastKind {
    case success, warning, error
    var icon: String {
        switch self {
        case .success: return "checkmark"
        case .warning: return "exclamationmark"
        case .error: return "xmark"
        }
    }
    var color: Color {
        switch self {
        case .success: return Theme.Signal.base
        case .warning: return Theme.Review.base
        case .error: return Theme.danger
        }
    }
    /// Lỗi tồn tại lâu hơn để kịp đọc.
    var duration: Double { self == .error ? 10 : 5 }
}

/// Chồng thông báo ở góc phải-dưới: thông báo mới bay lên từ phía dưới, các thông báo cũ được đẩy dần lên trên.
/// Mỗi thông báo tự đếm ngược riêng (dừng khi rê chuột vào) và trượt sang phải khi biến mất.
struct ToastStack: View {
    @EnvironmentObject var state: AppState

    /// Trang dọn dẹp có thanh hành động ghim ở đáy (nút Dọn nằm bên phải) → đẩy chồng thông báo lên trên thanh đó.
    private var bottomInset: CGFloat {
        if state.pinnedBarVisible { return 88 }
        guard let id = state.section.cleanupID else { return 16 }
        let hasBar = !(state.results[id] ?? []).isEmpty && !state.scanning.contains(id)
        return hasBar ? 88 : 16
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 10) {
            ForEach(state.toasts) { t in
                ToastCard(toast: t)
                    .transition(.asymmetric(
                        insertion: .modifier(active: ToastRise(y: 80, opacity: 0), identity: ToastRise(y: 0, opacity: 1)),
                        removal: .move(edge: .trailing).combined(with: .opacity)))
            }
        }
        .padding(.trailing, 20).padding(.bottom, bottomInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .allowsHitTesting(!state.toasts.isEmpty)
    }
}

private struct ToastRise: ViewModifier {
    let y: CGFloat
    let opacity: Double
    func body(content: Content) -> some View { content.offset(y: y).opacity(opacity) }
}

/// Một thông báo: huy hiệu theo loại, tiêu đề + chi tiết (tách ở " · "), nút Hoàn tác khi áp dụng, thanh đếm ngược.
private struct ToastCard: View {
    @EnvironmentObject var state: AppState
    let toast: AppToast
    @ViewState private var hovering = false
    @ViewState private var progress: CGFloat = 1

    var body: some View {
        let kind = toast.kind
        let parts = toast.text.components(separatedBy: " · ")
        let title = parts.first ?? toast.text
        let detail = parts.dropFirst().joined(separator: " · ")
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                Circle().fill(kind.color.opacity(0.18))
                Image(systemName: kind.icon).font(.system(size: 11, weight: .bold)).foregroundStyle(kind.color)
            }.frame(width: 26, height: 26)

            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.vt(size: 13.5, weight: .semibold)).foregroundStyle(Theme.Text.primary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                if !detail.isEmpty {
                    Text(detail).font(Theme.Font.caption).foregroundStyle(Theme.Text.secondary)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)

            if toast.action == .openUpdate {
                Button(tr("Cập nhật ngay")) { state.openSettings(.general); state.dismissToast(toast.id) }
                    .buttonStyle(TextActionStyle(color: kind.color))
            }
            if toast.action == .openTrash {
                Button(tr("Dọn thùng rác")) { state.section = .trash; state.dismissToast(toast.id) }
                    .buttonStyle(TextActionStyle(color: kind.color))
            }
            if toast.action == .openApps {
                Button(tr("Mở Cập nhật")) { state.section = .updater; state.dismissToast(toast.id) }
                    .buttonStyle(TextActionStyle(color: kind.color))
            }
            if toast.undo {
                Button(tr("Hoàn tác")) { state.section = .quarantine; state.dismissToast(toast.id) }
                    .buttonStyle(TextActionStyle(color: kind.color))
            }
            Button { state.dismissToast(toast.id) } label: {
                Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(PlainPointerStyle()).foregroundStyle(Theme.Text.tertiary)
            .help(tr("Đóng"))
        }
        .padding(.leading, 14).padding(.trailing, 10).padding(.vertical, 12)
        .frame(width: 360)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.black.opacity(0.25)))
        .overlay(alignment: .bottom) {
            GeometryReader { geo in
                Capsule().fill(kind.color.opacity(0.55)).frame(width: geo.size.width * progress, height: 2)
            }.frame(height: 2).padding(.horizontal, 14).padding(.bottom, 1)
        }
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.Border.default))
        .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
        .onHover { hovering = $0 }
        .task(id: toast.id) { await countdown(duration: kind.duration) }
        .accessibilityElement(children: .combine)
    }

    /// Đếm ngược 100ms/bước; tạm dừng khi chuột đang ở trên thông báo này.
    private func countdown(duration: Double) async {
        progress = 1
        var left = duration
        while left > 0 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            if Task.isCancelled { return }
            if !hovering { left -= 0.1; progress = max(0, CGFloat(left / duration)) }
        }
        state.dismissToast(toast.id)
    }
}
