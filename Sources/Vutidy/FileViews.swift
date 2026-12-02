import SwiftUI
import CoreKit
import ScanEngine
import Modules

/// Danh sách mục tự quản lý chọn/dọn, dùng cho File lớn & cũ, Trùng lặp, Cloud.
struct ItemsPanel: View {
    @EnvironmentObject var state: AppState
    @Binding var items: [ScanItem]
    var actionTitle = tr("Chuyển vào Quarantine")
    var customAction: (([ScanItem]) async -> Void)? = nil
    @ViewState private var confirm = false
    @ViewState private var busy = false

    var selected: [ScanItem] { items.filter(\.selected) }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(trf("%@ mục · đã chọn %@ (%@)", "\(items.count)", "\(selected.count)", "\(ByteFormat.string(selected.reduce(0) { $0 + $1.allocatedSize }))"))
                    .font(Theme.Font.caption).foregroundStyle(Theme.Text.secondary)
                Spacer()
                Button(tr("Bỏ chọn tất cả")) { for i in items.indices { items[i].selected = false } }.buttonStyle(SecondaryButtonStyle())
                Button { confirm = true } label: {
                    if busy { HStack(spacing: 8) { VSpinner(size: 15, lineWidth: 2); Text(tr("Đang dọn…")) } } else { Text(actionTitle) }
                }.buttonStyle(PrimaryButtonStyle()).disabled(selected.isEmpty || busy)
            }
            VStack(spacing: 0) {
                ForEach($items) { $i in
                    HStack(spacing: 12) {
                        VCheckbox(isOn: $i.selected)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(i.title).font(Theme.Font.body).foregroundStyle(Theme.Text.primary).lineLimit(1)
                            Text(i.url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).font(Theme.Font.mono)
                                .foregroundStyle(Theme.Text.secondary).lineLimit(1).truncationMode(.middle)
                            if let d = i.detail { Text(d).font(Theme.Font.caption).foregroundStyle(Theme.Text.tertiary).lineLimit(1) }
                        }
                        Spacer()
                        Text(ByteFormat.string(i.allocatedSize)).monospacedDigit().foregroundStyle(Theme.Text.primary)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .contextMenu { Button(tr("Hiện trong Finder")) { NSWorkspace.shared.activateFileViewerSelecting([i.url]) } }
                    Divider().overlay(Theme.Border.subtle)
                }
            }.cardFlat()
        }
        .confirmDialog(isPresented: $confirm, title: trf("%@: %@ mục?", "\(actionTitle)", "\(selected.count)"),
                       message: trf("Các mục không bị xóa vĩnh viễn; khôi phục được trong %@ ngày.", "\(state.retentionDays)"),
                       confirmTitle: actionTitle, symbol: "v.quarantine") {
            busy = true
            Task {
                if let customAction { await customAction(selected) } else { await state.cleanLocal(selected, mode: .quarantine) }
                let gone = Set(selected.map(\.id))
                items.removeAll { gone.contains($0.id) }
                busy = false
            }
        }
    }
}

extension AppState {
    /// Dọn một danh sách mục tùy ý (không thuộc module quét cố định).
    func cleanLocal(_ items: [ScanItem], mode: CleanMode) async {
        let report = await executor.execute(items, mode: mode, userSelected: true)
        lastReport = report
        notify(trf("Đã chuyển %@ vào Quarantine", "\(ByteFormat.string(report.reclaimedBytes))") + (report.failures.isEmpty ? "" : trf(" · %@ lỗi", "\(report.failures.count)")),
               report.failures.isEmpty ? .success : .warning, undo: true)
        await refreshQuarantine()
        pollSystem()
    }
}

struct LargeFilesView: View {
    @EnvironmentObject var state: AppState
    @KeptState("large.items") private var items: [ScanItem] = []
    @KeptState("large.minMB") private var minMB = 100.0
    @KeptState("large.days") private var days = 0
    @KeptState("large.kind") private var kind: FileKind = .all
    @KeptState("large.root") private var root = NSHomeDirectory()
    @KeptState("large.busy") private var busy = false
    @KeptState("large.scanned") private var scanned = false

    /// Bộ lọc ở màn đầu: nhãn nằm trên ô chọn, ba cột đều nhau — không bị bóp thành chữ xuống dòng trong cột hẹp.
    func filterColumn<C: View>(_ label: String, @ViewBuilder _ control: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(Theme.Font.caption).foregroundStyle(Theme.Text.secondary).lineLimit(1).minimumScaleFactor(0.8)
            control()
        }.frame(width: 136, alignment: .leading)
    }

    var filters: some View {
        HStack(alignment: .top, spacing: 12) {
            filterColumn(tr("Loại")) { VSelect(selection: $kind, options: FileKind.allCases.map { ($0, $0.title) }, width: 136) }
            filterColumn(tr("Lớn hơn")) { VSelect(selection: $minMB, options: [(50.0, "50 MB"), (100.0, "100 MB"), (500.0, "500 MB"), (1000.0, "1 GB")], width: 136) }
            filterColumn(tr("Chưa mở")) { VSelect(selection: $days, options: [(0, tr("Bất kỳ")), (30, tr("30 ngày")), (90, tr("90 ngày")), (365, tr("1 năm"))], width: 136) }
        }
    }

    var body: some View {
        if !scanned && !busy {
            ScanIntro(page: .largeFiles, title: tr("File lớn & cũ"),
                      subtitle: tr("Tìm và xóa các file, thư mục lớn mà bạn đã nhiều tháng không mở."),
                      features: [("eyeglasses", tr("Tìm nghĩa địa file"), tr("Giúp bạn dễ dàng nhận ra những mục bị lãng quên để quyết định có bỏ đi không.")),
                                 ("slider.horizontal.3", tr("Lọc nhanh gọn"), tr("Có sẵn bộ lọc đơn giản để xem lại và xóa các file không cần thiết thật nhanh."))],
                      root: $root, onScan: { run() }) { filters }
        } else { results }
    }

    var results: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageHeader(caption: tr("Lọc theo dung lượng, độ cũ, loại file"), title: tr("File lớn & cũ"),
                       trailing: AnyView(Button(busy ? tr("Đang quét…") : tr("Quét")) { run() }.buttonStyle(PrimaryButtonStyle()).disabled(busy)))
            HStack(spacing: 16) {
                LabeledControl(label: tr("Loại")) {
                    VSelect(selection: $kind, options: FileKind.allCases.map { ($0, $0.title) }, width: 150)
                }
                LabeledControl(label: tr("Lớn hơn")) {
                    VSelect(selection: $minMB, options: [(50.0, "50 MB"), (100.0, "100 MB"), (500.0, "500 MB"), (1000.0, "1 GB")], width: 120)
                }
                LabeledControl(label: tr("Chưa mở")) {
                    VSelect(selection: $days, options: [(0, tr("Bất kỳ")), (30, tr("30 ngày")), (90, tr("90 ngày")), (365, tr("1 năm"))], width: 130)
                }
                Button(trf("Thư mục: %@", "\(URL(fileURLWithPath: root).lastPathComponent)")) {
                    let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false
                    if p.runModal() == .OK, let u = p.url { root = u.path }
                }.buttonStyle(SecondaryButtonStyle())
            }.card()
            if busy { LoadingCard(title: tr("Đang quét…"), subtitle: tr("Có thể mất vài phút với thư mục lớn.")) }
            else if scanned && items.isEmpty { EmptyStateView(icon: "checkmark.seal", title: tr("Không có file phù hợp"), subtitle: tr("Thử giảm ngưỡng dung lượng.")) }
            else if !items.isEmpty { ItemsPanel(items: $items) }
        }
    }

    func run() {
        busy = true
        let f = LargeOldFilesFinder(roots: [URL(fileURLWithPath: root)], minBytes: Int64(minMB * 1_000_000), olderThanDays: days, kind: kind)
        Task.detached {
            let r = f.find()
            await MainActor.run { withAnimation(.easeInOut(duration: 0.3)) { items = r; busy = false; scanned = true } }
        }
    }
}

struct DuplicatesView: View {
    @EnvironmentObject var state: AppState
    @KeptState("dup.groups") private var groups: [DuplicateGroup] = []
    @KeptState("dup.items") private var items: [ScanItem] = []
    @KeptState("dup.busy") private var busy = false
    @KeptState("dup.scanned") private var scanned = false
    @KeptState("dup.status") private var status = ""
    @KeptState("dup.root") private var root = NSHomeDirectory() + "/Downloads"

    var body: some View {
        if !scanned && !busy {
            ScanIntro(page: .duplicates, title: tr("File trùng lặp"),
                      subtitle: tr("Tìm và xóa các file trùng lặp đang chiếm dung lượng vô ích."),
                      features: [("doc.on.doc", tr("So khớp thông minh"), tr("So sánh theo dung lượng rồi nội dung (SHA-256), không chỉ dựa vào tên file.")),
                                 ("checkmark.shield", tr("Luôn giữ lại một bản"), tr("Mỗi nhóm giữ bản đầu tiên; các bản còn lại được liệt kê để bạn xem lại trước khi xóa."))],
                      root: $root, onScan: { run() })
        } else { results }
    }

    var results: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageHeader(caption: tr("size → hash 8KB đầu/cuối → hash toàn bộ (SHA-256)"),
                       title: groups.isEmpty ? tr("File trùng lặp") : trf("Lãng phí %@", "\(ByteFormat.string(groups.reduce(0) { $0 + $1.wasted }))"),
                       trailing: AnyView(HStack {
                           Button(trf("Thư mục: %@", "\(URL(fileURLWithPath: root).lastPathComponent)")) {
                               let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false
                               if p.runModal() == .OK, let u = p.url { root = u.path }
                           }.buttonStyle(SecondaryButtonStyle())
                           Button(busy ? tr("Đang quét…") : tr("Quét")) { run() }.buttonStyle(PrimaryButtonStyle()).disabled(busy)
                       }))
            Text(tr("Mỗi nhóm giữ lại bản đầu tiên theo đường dẫn; các bản còn lại được liệt kê và không tự chọn. Lưu ý: bản sao APFS (clone) chưa được nhận diện riêng nên dung lượng 'lãng phí' có thể bị ước tính cao."))
                .font(Theme.Font.caption).foregroundStyle(Theme.Text.secondary)
            if busy { LoadingCard(title: tr("Đang quét…"), subtitle: status) }
            else if scanned && items.isEmpty { EmptyStateView(icon: "checkmark.seal", title: tr("Không có file trùng"), subtitle: "") }
            else if !items.isEmpty { ItemsPanel(items: $items) }
        }
    }

    func run() {
        busy = true
        let finder = DuplicateFinder(roots: [URL(fileURLWithPath: root)])
        Task {
            let g = await finder.find(progress: { s in Task { @MainActor in status = s } })
            withAnimation(.easeInOut(duration: 0.3)) { groups = g; items = DuplicateFinder.items(from: g); busy = false; scanned = true }
        }
    }
}

struct CloudView: View {
    @KeptState("cloud.items") private var items: [ScanItem] = []
    @KeptState("cloud.busy") private var busy = false
    @KeptState("cloud.scanned") private var scanned = false
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageHeader(caption: tr("Gỡ bản local, giữ nguyên trên cloud"), title: "Cloud Cleanup",
                       trailing: AnyView(Button(busy ? tr("Đang quét…") : tr("Quét iCloud Drive")) { run() }.buttonStyle(PrimaryButtonStyle()).disabled(busy)))
            if busy { LoadingCard(title: tr("Đang quét…"), subtitle: "iCloud Drive") }
            else if scanned && items.isEmpty { EmptyStateView(icon: "icloud", title: tr("Không có file iCloud lớn nào đã tải về"), subtitle: tr("Cần Full Disk Access để quét iCloud Drive.")) }
            else if !items.isEmpty {
                ItemsPanel(items: $items, actionTitle: tr("Gỡ bản local")) { sel in
                    let out = CloudCleanup.evict(sel)
                    state.toast = trf("Đã gỡ bản local của %@ file (vẫn còn trên iCloud)", "\(out.filter { $0.status == .done }.count)")
                }
            }
        }
    }
    func run() {
        busy = true
        Task.detached { let r = CloudCleanup.downloadedFiles(); await MainActor.run { withAnimation(.easeInOut(duration: 0.3)) { items = r; busy = false; scanned = true } } }
    }
}
