import SwiftUI
import CoreKit
import Modules

/// Nút "Assistant" ở góc trên phải cửa sổ: viên thuốc kính tối, chữ xanh nhạt, một chấm sáng khi có đề xuất.
struct AssistantButton: View {
    @EnvironmentObject var state: AppState
    @ViewState private var hover = false
    /// Đầy đủ (chấm + chữ) hay thu gọn (chỉ chấm). Tự thu gọn sau một lúc không rê chuột vào; rê vào hoặc mở panel thì bung lại.
    @ViewState private var expanded = true
    @ViewState private var collapseWork: DispatchWorkItem?

    private static let idleDelay: TimeInterval = 4

    var body: some View {
        let lit = !state.recommendations.isEmpty
        let accent = Color(hex: 0x8FD3FF)
        let open = hover || state.assistantOpen
        Button { state.assistantOpen.toggle() } label: {
            HStack(spacing: expanded ? 8 : 0) {
                // "● ·": chấm chính có quầng sáng khi có đề xuất, chấm phụ nhỏ bên cạnh. Khi thu gọn vẫn còn để nhận ra có đề xuất.
                HStack(spacing: 4) {
                    Circle().fill(lit ? accent : Color.white.opacity(0.35)).frame(width: 9, height: 9)
                        .shadow(color: lit ? accent.opacity(0.9) : .clear, radius: 5)
                    Circle().fill((lit ? accent : Color.white.opacity(0.35)).opacity(0.6)).frame(width: 4, height: 4)
                }
                if expanded {
                    Text(tr("Trợ lý")).font(.vt(size: 13, weight: .semibold)).foregroundStyle(lit ? accent : Theme.Text.primary.opacity(0.85))
                        .fixedSize().transition(.opacity)
                }
            }
            .padding(.horizontal, expanded ? 14 : 11).frame(height: 26)
            .background(Capsule().fill(LinearGradient(colors: [Color.black.opacity(open ? 0.46 : 0.34), Color.black.opacity(open ? 0.36 : 0.26)],
                                                      startPoint: .top, endPoint: .bottom)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(hover ? 0.28 : 0.16)))
            .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
            .animation(.easeOut(duration: 0.12), value: hover)
            .animation(state.reduceMotion ? nil : .spring(response: 0.38, dampingFraction: 0.86), value: expanded)
        }
        .buttonStyle(PlainPointerStyle())
        .onHover { inside in
            hover = inside
            if inside { expand() } else { scheduleCollapse() }
        }
        .onAppear { scheduleCollapse() }
        .onReceive(state.$assistantOpen) { isOpen in if isOpen { expand() } else { scheduleCollapse() } }
        .help(tr("Mở trợ lý"))
        .accessibilityLabel(tr("Trợ lý"))
    }

    private func expand() {
        collapseWork?.cancel()
        if !expanded { expanded = true }
    }

    private func scheduleCollapse() {
        collapseWork?.cancel()
        let work = DispatchWorkItem { if !hover && !state.assistantOpen { expanded = false } }
        collapseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.idleDelay, execute: work)
    }
}

/// Panel đề xuất của Assistant, thả xuống từ góc trên phải: 6 thẻ + thống kê "N ngày cùng Vutidy".
/// Thẻ: các đề xuất đang cần làm (theo mức ưu tiên) rồi bổ sung bằng các gợi ý thường trực cho đủ 6.
struct AssistantPanel: View {
    @EnvironmentObject var state: AppState

    /// Gợi ý thường trực. Dùng chung `id` với thẻ của engine (deep-scan, privacy-review, smart-scan) nên không bao giờ trùng.
    private static var evergreen: [Recommendation] {[
        .init(id: "deep-scan", priority: 30, icon: "ladybug", title: tr("Quét malware"), actionTitle: tr("Quét sâu"), action: .runDeepScan, severity: 1,
              detail: tr("Tìm các mối đe dọa có thể ẩn trong hệ thống.")),
        .init(id: "privacy-review", priority: 30, icon: "hand.raised", title: tr("Xem lại quyền riêng tư"), actionTitle: tr("Xem ngay"), action: .openMalware, severity: 1,
              detail: tr("Kiểm tra dữ liệu bạn cho phép app xem và theo dõi.")),
        .init(id: "extensions", priority: 30, icon: "puzzlepiece.extension", title: tr("Quản lý extension"), actionTitle: tr("Xem extension"), action: .openExtensions, severity: 1,
              detail: tr("Gồm plugin, widget và mục Tùy chọn hệ thống.")),
        .init(id: "large-files", priority: 30, icon: "folder", title: tr("Dọn file lớn và cũ"), actionTitle: tr("Xem file"), action: .openLargeFiles, severity: 1,
              detail: tr("Xem các file lớn bạn đã nhiều tháng không mở.")),
        .init(id: "duplicates", priority: 30, icon: "doc.on.doc", title: tr("Tìm file trùng lặp"), actionTitle: tr("Tìm file trùng"), action: .openDuplicates, severity: 1,
              detail: tr("Xóa các bản sao đang chiếm dung lượng vô ích.")),
        .init(id: "smart-scan", priority: 30, icon: "sparkles", title: tr("Dọn rác mới và tối ưu Mac của bạn."), actionTitle: tr("Chạy Smart Scan"), action: .openSmartScan, severity: 1,
              detail: tr("Một lượt quét rác, rác lập trình và tối ưu.")),
    ]}

    private var cards: [Recommendation] {
        var out = state.recommendations
        let have = Set(out.map(\.id))
        out += Self.evergreen.filter { !have.contains($0.id) && !state.dismissStore.isHidden($0) }
        return Array(out.prefix(6))
    }

    var body: some View {
        // Neo ở góc trên phải vùng nội dung (bên phải sidebar), như một tấm thả xuống từ nút Assistant.
        // Bấm ra ngoài, Esc, hoặc cửa sổ mất focus thì thu nhỏ về góc đó.
        ZStack(alignment: .topTrailing) {
            Color.clear.contentShape(Rectangle()).ignoresSafeArea().onTapGesture { state.assistantOpen = false }
            panel
                .padding(.leading, Theme.Layout.sidebarColumn)
                .padding(.top, 8).padding(.trailing, 12).padding(.bottom, 12)
        }
        .transition(.scale(scale: 0.2, anchor: .topTrailing).combined(with: .opacity))
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in state.assistantOpen = false }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(tr("Đề xuất")).font(.vt(size: 17, weight: .bold)).foregroundStyle(.white)
                Spacer()
                Button(tr("Đóng")) { state.assistantOpen = false }
                    .buttonStyle(AssistantCloseStyle()).keyboardShortcut(.cancelAction)
            }
            // Vừa nội dung thì không giãn thừa khoảng trống; cửa sổ thấp hơn nội dung mới cuộn.
            ViewThatFits(in: .vertical) { content(false); ScrollView(showsIndicators: false) { content(true) } }
        }
        .padding(18)
        .frame(maxWidth: 700, alignment: .top)
        // Nền sáng như mẫu: kính mờ của chính trang phía sau + một lớp sáng nhẹ ở trên, không phủ đen.
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous)
            .fill(LinearGradient(colors: [Color.white.opacity(0.16), Color.white.opacity(0.03)], startPoint: .top, endPoint: .bottom)))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
            .strokeBorder(LinearGradient(colors: [Color.white.opacity(0.38), Color.white.opacity(0.10)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
        .shadow(color: .black.opacity(0.30), radius: 28, y: 10)
    }

    private func content(_ scrolls: Bool) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            if cards.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "checkmark.seal").font(.system(size: 34, weight: .light)).foregroundStyle(Theme.Signal.base)
                    Text(tr("Mọi thứ đều ổn — chưa có gì cần làm.")).font(Theme.Font.body).foregroundStyle(.white.opacity(0.8))
                }.frame(maxWidth: .infinity).padding(.vertical, 40)
            } else {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                    ForEach(cards) { card($0) }
                }
            }
            stats
        }
    }

    private func glow(for a: RecommendationAction) -> Color {
        switch a {
        case .openDevJunk: return Page.devJunk.palette.glow
        case .openSpaceLens, .thinSnapshots, .openCleanup: return Page.systemJunk.palette.glow
        case .openUpdater: return Page.updater.palette.glow
        case .openUninstaller: return Page.uninstaller.palette.glow
        case .openOptimization, .openBattery: return Page.optimization.palette.glow
        case .runDeepScan, .openMalware: return Page.protection.palette.glow
        case .openSmartScan: return Page.smartScan.palette.glow
        case .openTrash: return Page.trash.palette.glow
        case .openExtensions: return Page.extensions.palette.glow
        case .openLargeFiles: return Page.largeFiles.palette.glow
        case .openDuplicates: return Page.duplicates.palette.glow
        }
    }

    private func card(_ r: Recommendation) -> some View {
        let hot = r.priority >= 60   // đề xuất đang cần làm: nút chính + ánh màu
        // Bố cục cố định: khối chữ chiếm phần trên (cắt nếu dài), nút luôn ghim sát đáy nên mọi thẻ đều thẳng hàng.
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top) {
                    Image(systemName: r.icon).font(.system(size: 18, weight: .regular)).foregroundStyle(.white).frame(width: 24, height: 24, alignment: .leading)
                    Spacer(minLength: 0)
                    Button { state.dismissStore.dismiss(r); state.pollSystem() } label: {
                        Image(systemName: "xmark.circle.fill").font(.system(size: 13)).foregroundStyle(.white.opacity(0.4))
                    }.buttonStyle(PlainPointerStyle()).help(tr("Ẩn thông báo"))
                }
                Text(r.title).font(.vt(size: 14, weight: .semibold)).foregroundStyle(.white)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                if !r.detail.isEmpty {
                    Text(r.detail).font(.vt(size: 12)).foregroundStyle(.white.opacity(0.72))
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
            Group {
                if hot { Button { state.perform(r.action) } label: { Text(r.actionTitle) }.buttonStyle(PrimaryButtonStyle(fullWidth: true)) }
                else { Button { state.perform(r.action) } label: { Text(r.actionTitle) }.buttonStyle(SecondaryButtonStyle(fullWidth: true)) }
            }.controlSize(.small)
        }
        .padding(14).frame(height: 188)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.10)))
        .background(hot ? RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(LinearGradient(colors: [glow(for: r.action).opacity(0.55), glow(for: r.action).opacity(0.05)], startPoint: .topLeading, endPoint: .bottomTrailing)) : nil)
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(hot ? 0.28 : 0.14)))
    }

    // MARK: Thống kê

    private var stats: some View {
        let u = state.usage
        let days = u.days()
        let title = days == 1 ? tr("Ngày đầu tiên của bạn cùng Vutidy") : trf("%@ ngày của bạn cùng Vutidy", "\(days)")
        let summary = [title,
                       trf("đã dọn %@", ByteFormat.string(u.bytesCleaned)),
                       trf("%@ tác vụ", u.tasks.formatted()),
                       trf("%@ file đã quét", u.filesScanned.formatted()),
                       trf("%@ mối đe dọa đã gỡ", u.threatsRemoved.formatted())].joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(title).font(.vt(size: 15, weight: .semibold)).foregroundStyle(.white)
                ShareLink(item: summary) { Image(systemName: "square.and.arrow.up").font(.system(size: 14, weight: .medium)) }
                    .buttonStyle(PlainPointerStyle()).foregroundStyle(.white.opacity(0.85)).help(tr("Chia sẻ"))
            }
            HStack(alignment: .top, spacing: 12) {
                stat("archivebox", ByteFormat.string(u.bytesCleaned), tr("đã dọn kể từ lần dùng Vutidy đầu tiên"))
                stat("wrench", trf("%@ tác vụ", u.tasks.formatted()), tr("đã thực hiện để Mac chạy tốt hơn"))
                stat("folder", trf("%@ file", u.filesScanned.formatted()), tr("đã quét và kiểm tra"))
                stat("ladybug", trf("%@ mối đe dọa", u.threatsRemoved.formatted()), tr("đã vô hiệu hóa và gỡ bỏ"))
            }
        }
        .padding(.horizontal, 4)
    }

    private func stat(_ symbol: String, _ value: String, _ caption: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 14, weight: .regular)).foregroundStyle(.white.opacity(0.9)).frame(width: 20, height: 20)
                Text(value).font(.vt(size: 14, weight: .semibold, design: .rounded)).foregroundStyle(.white).lineLimit(1).frame(height: 20).minimumScaleFactor(0.7)
            }
            Text(caption).font(.vt(size: 11.5)).foregroundStyle(.white.opacity(0.65)).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Nút "Đóng" của panel: viên thuốc tối, chữ xanh nhạt (theo mẫu).
struct AssistantCloseStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.vt(size: 12.5, weight: .semibold)).foregroundStyle(Color(hex: 0x8FD3FF))
            .padding(.horizontal, 14).frame(height: 26)
            .background(Capsule().fill(Color.black.opacity(configuration.isPressed ? 0.45 : 0.30)))
            .contentShape(Capsule())
    }
}
