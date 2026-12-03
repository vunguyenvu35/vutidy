import SwiftUI
import AppKit
import CoreKit
import Modules
import SafetyLayer

// MARK: - Optimization

struct OptimizationView: View {
    @EnvironmentObject var state: AppState
    @ViewState private var items: [LaunchItem] = []
    @ViewState private var consumers: [Optimization.Consumer] = []
    @ViewState private var loading = false
    @ViewState private var filter: Filter = .all
    @ViewState private var showAll = false
    @ViewState private var busy: Set<String> = []
    @ViewState private var memConsumers: [Optimization.Consumer] = []
    @ViewState private var sortMode: SortMode = .cpu
    @ViewState private var appMem: [Optimization.AppMemory] = []
    /// CPU gộp theo app (helper của Chrome/Code… tính vào app chủ) — cùng cách tính với popover thanh menu.
    @ViewState private var cpuApps: [Optimization.AppMemory] = []
    /// Các mục người dùng đã đảo trạng thái so với mặc định (mặc định: bật nếu app đang rảnh).
    @ViewState private var toggled: Set<Int32> = []
    @ViewState private var purging = false
    @ViewState private var tab: Tab = .overview
    @ViewState private var collapsedGroups: Set<String> = ["apple"]
    /// Mục khởi động được tick để gỡ (chỉ mục của user; mục hệ thống cần admin nên không tick được).
    @ViewState private var intelGroups: [IntelGroup] = []
    @ViewState private var hungApps: [HungApp] = []
    @ViewState private var hungToKill: HungApp? = nil
    @ViewState private var forceTarget: NSRunningApplication? = nil
    @ViewState private var picked: Set<String> = []
    @ViewState private var query = ""
    @ViewState private var launchSort: LaunchSort = .name
    @ViewState private var confirmRemove = false
    @ViewState private var removing = false

    /// Các mục của màn Tối ưu (cột trái): tổng quan, tiến trình chạy nặng, RAM, Launch Agents, mục đăng nhập.
    enum Tab: Hashable, CaseIterable { case overview, hung, heavy, memory, intel, launch, login }
    enum SortMode: Hashable { case cpu, ram }
    enum LaunchSort: Hashable { case name, status }

    struct Reclaim: Identifiable {
        let g: Optimization.AppMemory
        let app: NSRunningApplication
        var id: Int32 { app.processIdentifier }
        var busy: Bool { g.cpu >= 15 }
    }

    /// App giao diện chịu trách nhiệm cho `pid` (đi ngược cây tiến trình: VM/helper → app chủ).
    func owningApp(_ pid: Int32) -> NSRunningApplication? {
        var cur: Int32? = pid
        for _ in 0..<8 {
            guard let c = cur, c > 1 else { return nil }
            if let a = NSRunningApplication(processIdentifier: c), a.activationPolicy == .regular { return a }
            cur = Optimization.parentPID(of: c)
        }
        return nil
    }

    /// Ứng viên để thoát: app nặng RAM THẬT (footprint, gồm cả máy ảo/helper và phần bị nén/swap), không phải app đang dùng.
    /// App đang bận CPU vẫn được liệt kê nhưng mặc định không chọn.
    var reclaimable: [Reclaim] {
        var seen = Set<Int32>()
        return appMem.compactMap { g in
            guard g.footprint >= 500_000_000, let app = owningApp(g.id), canQuit(app), !app.isActive,
                  seen.insert(app.processIdentifier).inserted else { return nil }
            return Reclaim(g: g, app: app)
        }
    }
    func isOn(_ r: Reclaim) -> Bool { r.busy == toggled.contains(r.id) }
    var selectedReclaim: [Reclaim] { reclaimable.filter(isOn) }

    enum Filter: String, CaseIterable {
        case all = "Tất cả", running = "Đang chạy", disabled = "Đã tắt", system = "Hệ thống"
        var title: String { tr(rawValue) }
    }

    var filtered: [LaunchItem] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let list = items.filter { i in
            if !q.isEmpty, !(i.label.lowercased().contains(q) || i.vendor.lowercased().contains(q) || (i.program ?? "").lowercased().contains(q)) { return false }
            switch filter {
            case .all: return true
            case .running: return i.loaded && !i.disabled
            case .disabled: return i.disabled
            case .system: return i.requiresAdmin
            }
        }
        switch launchSort {
        case .name: return list.sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
        case .status: return list.sorted { ($0.disabled ? 1 : 0, $0.label.lowercased()) < ($1.disabled ? 1 : 0, $1.label.lowercased()) }
        }
    }
    var pickedItems: [LaunchItem] { items.filter { picked.contains($0.id) && !$0.requiresAdmin } }
    var enabledCount: Int { items.filter { !$0.disabled }.count }
    var sortedConsumers: [Optimization.Consumer] { sortMode == .cpu ? consumers : memConsumers }
    var visibleConsumers: [Optimization.Consumer] { showAll ? Array(sortedConsumers.prefix(15)) : Array(sortedConsumers.prefix(6)) }

    /// Tên dễ hiểu: app thật dùng tên app; helper/VM hiện "App chủ · tiến trình" (ví dụ "Docker Desktop · com.apple.Virtualization…").
    func processName(_ c: Optimization.Consumer) -> String {
        if let n = NSRunningApplication(processIdentifier: c.id)?.localizedName { return n }
        if let owner = owningApp(c.owner)?.localizedName, owner != c.name { return "\(owner) · \(c.name)" }
        return c.name
    }

    struct Category { let tab: Tab; let symbol: String; let tint: Color; let title: String; let subtitle: String }

    var categories: [Category] {
        let heavyCPU = consumers.filter { $0.cpu >= 30 }.count
        let reclaim = reclaimable.count
        return [
            Category(tab: .overview, symbol: "gauge.with.dots.needle.50percent", tint: Theme.Info.base, title: tr("Tổng quan"), subtitle: tr("CPU, bộ nhớ, nhiệt độ")),
            Category(tab: .hung, symbol: "hourglass", tint: Theme.Review.base, title: tr("Ứng dụng bị treo"),
                     subtitle: hungApps.isEmpty ? tr("Không có app nào bị treo") : trf("%@ ứng dụng không phản hồi", "\(hungApps.count)")),
            Category(tab: .heavy, symbol: "flame.fill", tint: Theme.danger, title: tr("Chạy nặng"),
                     subtitle: heavyCPU > 0 ? trf("%@ tiến trình ngốn CPU", "\(heavyCPU)") : tr("Tiến trình ngốn CPU và RAM")),
            Category(tab: .memory, symbol: "memorychip", tint: Theme.orange, title: tr("Giải phóng RAM"),
                     subtitle: reclaim > 0 ? trf("%@ ứng dụng đáng thoát", "\(reclaim)") : tr("Không có gì cần thoát")),
            Category(tab: .intel, symbol: "cpu", tint: Theme.pink, title: tr("Đang chạy Intel"),
                     subtitle: !Optimization.isAppleSilicon ? tr("Máy dùng chip Intel")
                         : (intelGroups.isEmpty ? tr("Không có app nào qua Rosetta") : trf("%@ ứng dụng qua Rosetta", "\(intelGroups.count)"))),
            Category(tab: .launch, symbol: "paperplane.fill", tint: Theme.apps, title: "Launch Agents", subtitle: trf("%@ đang bật", "\(enabledCount)")),
            Category(tab: .login, symbol: "power", tint: Theme.teal, title: tr("Mục đăng nhập"), subtitle: tr("App mở khi đăng nhập")),
        ]
    }

    func categoryRow(_ c: Category) -> some View {
        let on = tab == c.tab
        return Button { tab = c.tab } label: {
            HStack(spacing: 12) {
                SolidIcon(symbol: c.symbol, tint: c.tint, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(c.title).font(.vt(size: 14, weight: .semibold)).foregroundStyle(Theme.Text.primary).lineLimit(1)
                    Text(c.subtitle).font(Theme.Font.caption).foregroundStyle(Theme.Text.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(on ? Color.white.opacity(0.14) : .clear))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(on ? Color.white.opacity(0.22) : .clear))
            .contentShape(Rectangle())
        }.buttonStyle(PlainPointerStyle())
    }

    var caption: String {
        switch tab {
        case .overview: return tr("Tài nguyên đang dùng và nhiệt độ")
        case .heavy: return tr("Tiến trình đang ngốn CPU và RAM")
        case .memory: return tr("Thoát các app nặng RAM để lấy lại bộ nhớ")
        case .hung: return tr("App không phản hồi — buộc thoát để hết treo")
        case .intel: return tr("App chưa chạy native trên Apple Silicon, tốn thêm RAM và CPU")
        case .launch: return tr("Những gì tự chạy khi mở máy hoặc đăng nhập")
        case .login: return tr("App tự mở khi bạn đăng nhập")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            PageHeader(caption: caption, title: tr("Tối ưu"),
                       trailing: AnyView(Button { Task { await load() } } label: {
                           HStack(spacing: 6) {
                               if loading { VSpinner(size: 14, lineWidth: 2) } else { Image(systemName: "arrow.clockwise") }
                               Text(tr("Làm mới"))
                           }
                       }.buttonStyle(SecondaryButtonStyle()).disabled(loading)))
            HStack(alignment: .top, spacing: 18) {
                VStack(spacing: 4) { ForEach(categories, id: \.tab) { categoryRow($0) } }
                    .padding(8).frame(width: 270).glassSurface(radius: 18, strong: false)
                VStack(alignment: .leading, spacing: 18) {
                    switch tab {
                    case .overview: gauges; TurboBoostCard()
                    case .heavy: processes
                    case .memory: memoryCleaner
                    case .hung: hungCard
                    case .intel: intelCard
                    case .launch: startupSummary; startup
                    case .login: LoginItemsCard()
                    }
                }.frame(maxWidth: .infinity, alignment: .topLeading)
            }
        }
        .smooth(items.count).smooth(consumers.count).smooth(filter).smooth(showAll).smooth(tab).smooth(collapsedGroups)
        .task { await load() }
        // App treo thay đổi nhanh: khi đang xem mục này thì kiểm tra lại vài giây một lần (nhẹ, chỉ hỏi WindowServer).
        .task(id: tab) {
            guard tab == .hung else { return }
            while !Task.isCancelled {
                hungApps = HungApps.list()
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
        .confirmDialog(isPresented: Binding(get: { forceTarget != nil }, set: { if !$0 { forceTarget = nil } }),
                       title: trf("Buộc thoát %@?", forceTarget?.localizedName ?? ""),
                       message: tr("Dữ liệu chưa lưu trong ứng dụng này sẽ mất."),
                       confirmTitle: tr("Buộc thoát"), destructive: true, symbol: "v.warn") {
            if let a = forceTarget { a.forceTerminate(); state.recordTask() }
            forceTarget = nil
            Task { try? await Task.sleep(nanoseconds: 1_000_000_000); await load(); state.pollSystem() }
        }
        .confirmDialog(isPresented: Binding(get: { hungToKill != nil }, set: { if !$0 { hungToKill = nil } }),
                       title: trf("Buộc thoát %@?", hungToKill?.name ?? ""),
                       message: tr("Dữ liệu chưa lưu trong ứng dụng này sẽ mất."),
                       confirmTitle: tr("Buộc thoát"), destructive: true, symbol: "v.warn") {
            if let a = hungToKill { HungApps.forceQuit(a); state.recordTask() }
            hungToKill = nil
            Task { try? await Task.sleep(nanoseconds: 800_000_000); hungApps = HungApps.list() }
        }
    }

    var hungCard: some View {
        SectionCard(title: tr("Ứng dụng bị treo"),
                    subtitle: tr("Ứng dụng không phản hồi (hiện \"Not Responding\" trong Activity Monitor). Buộc thoát để chúng hết treo; dữ liệu chưa lưu sẽ mất."),
                    symbol: "hourglass", tint: Theme.Review.base, trailing: { EmptyView() }) {
            if !HungApps.isAvailable {
                Text(tr("Phiên bản macOS này không cho phép phát hiện app bị treo."))
                    .font(Theme.Font.body).foregroundStyle(Theme.Text.secondary).frame(maxWidth: .infinity).padding(28)
            } else if hungApps.isEmpty {
                Text(tr("Không có ứng dụng nào đang bị treo."))
                    .font(Theme.Font.body).foregroundStyle(Theme.Text.secondary).frame(maxWidth: .infinity).padding(28)
            } else {
                ForEach(Array(hungApps.enumerated()), id: \.element.id) { idx, a in
                    ListRow(title: a.name, subtitle: a.bundleID, monoSubtitle: true, showDivider: idx < hungApps.count - 1, leading: {
                        AppIconView(image: AppLookup.icon(forAppAt: a.bundleURL), fallback: "app.fill", size: 34)
                    }, trailing: {
                        HStack(spacing: 10) {
                            Pill(text: tr("Không phản hồi"), color: Theme.Review.text)
                            Button { hungToKill = a } label: { Text(tr("Buộc thoát")) }.buttonStyle(DangerButtonStyle())
                        }
                    })
                }
            }
        }
    }

    /// Dải tóm tắt cho tab Khởi động: số mục đang bật / đang chạy / cần admin.
    var startupSummary: some View {
        HStack(spacing: 16) {
            StatTile(title: tr("Đang bật"), value: "\(enabledCount)", color: Theme.orange, symbol: "power")
            StatTile(title: tr("Đang chạy"), value: "\(items.filter { $0.loaded && !$0.disabled }.count)", color: Theme.Signal.base, symbol: "play.circle")
            StatTile(title: tr("Cần admin"), value: "\(items.filter(\.requiresAdmin).count)", color: Theme.Info.base, symbol: "lock")
        }
    }

    var gauges: some View {
        let s = state.snapshot
        let mem = s?.memory
        let used = mem.map { 1 - Double($0.available) / Double(max(1, $0.total)) } ?? 0
        let pressure = mem?.pressure ?? .normal
        let pColor: Color = pressure == .normal ? Theme.Signal.base : (pressure == .warning ? Theme.Review.base : Theme.danger)
        let pTitle = pressure == .normal ? tr("Bình thường") : (pressure == .warning ? tr("Cao") : tr("Nghiêm trọng"))
        let snap = s
        func level(_ v: Double) -> (text: String, color: Color) {
            v > 0.9 ? (tr("Nghiêm trọng"), Theme.danger) : (v > 0.7 ? (tr("Cao"), Theme.Review.base) : (tr("Bình thường"), Theme.Signal.base))
        }
        let thermal: (text: String, color: Color) = {
            switch snap?.thermal ?? .nominal {
            case .nominal: return (tr("Bình thường"), Theme.Signal.base)
            case .fair: return (tr("Hơi nóng"), Theme.Review.base)
            case .serious: return (tr("Nóng"), Theme.danger)
            case .critical: return (tr("Quá nóng"), Theme.danger)
            @unknown default: return ("", Theme.Signal.base)
            }
        }()
        let temp = snap?.cpuTemp
        let thermalLevel: Double = { switch snap?.thermal ?? .nominal { case .nominal: return 0.2; case .fair: return 0.5; case .serious: return 0.8; case .critical: return 1; @unknown default: return 0.2 } }()
        let gpuLoad = snap?.gpuLoad
        let gpuTop = gpuApps
        let gpuPeak = max(1, gpuTop.first?.percent ?? 1)
        let gpuRows: [MiniList.Row] = gpuTop.prefix(5).map { g in
            .init(id: "g\(g.id)", icon: owningApp(g.id)?.icon ?? NSRunningApplication(processIdentifier: g.id)?.icon, symbol: "display",
                  title: g.name, value: String(format: "%.1f%%", g.percent), fraction: g.percent / gpuPeak,
                  tint: g.percent > 50 ? Theme.Review.base : Theme.Info.base, app: quittableApp(g.id))
        }
        let cards: [AnyView] = [
            AnyView(MetricCard(title: tr("Tải CPU"), value: "\(Int((s?.cpuLoad ?? 0) * 100))%",
                               caption: trf("Đang dùng %@ / %@ nhân", String(format: "%.1f", (s?.cpuLoad ?? 0) * Double(ProcessInfo.processInfo.activeProcessorCount)), "\(ProcessInfo.processInfo.activeProcessorCount)"),
                               fraction: s?.cpuLoad ?? 0, color: Theme.Info.base, symbol: "cpu", status: level(s?.cpuLoad ?? 0), history: state.cpuHistory,
                               listTitle: tr("Ngốn CPU nhiều nhất"), rows: cpuRows, loading: loading, onQuit: quitApp, onForceQuit: { forceTarget = $0 })),
            AnyView(MetricCard(title: tr("Bộ nhớ"), value: mem.map { ByteFormat.string($0.available) + tr(" khả dụng") } ?? "—",
                               caption: mem.map { trf("Đã dùng %@ / tổng %@", ByteFormat.string($0.total - $0.available), ByteFormat.string($0.total)) } ?? " ", fraction: used, color: pColor, symbol: "memorychip",
                               status: (pTitle, pColor), history: state.memHistory,
                               listTitle: tr("Ngốn RAM nhiều nhất"), rows: memRows, loading: loading, onQuit: quitApp, onForceQuit: { forceTarget = $0 })),
            AnyView(MetricCard(title: tr("Tải GPU"), value: gpuLoad.map { "\(Int($0 * 100))%" } ?? "—",
                               caption: gpuLoad == nil ? tr("Không đọc được số liệu GPU")
                                   : (GPUStats.coreCount.map { trf("Đang dùng %@ / %@ nhân GPU", String(format: "%.1f", (gpuLoad ?? 0) * Double($0)), "\($0)") } ?? " "),
                               fraction: gpuLoad ?? 0, color: (gpuLoad ?? 0) > 0.8 ? Theme.Review.base : Theme.Info.base, symbol: "display",
                               status: gpuLoad.map { level($0) }, history: state.gpuHistory,
                               listTitle: tr("Ngốn GPU nhiều nhất"), rows: gpuRows, onQuit: quitApp, onForceQuit: { forceTarget = $0 })),
            AnyView(MetricCard(title: tr("Nhiệt độ"), value: temp.map { String(format: "%.0f°C", $0) } ?? thermal.text,
                               caption: temp != nil ? thermal.text : tr("Trạng thái nhiệt của macOS"),
                               fraction: temp.map { min(1, $0 / 100) } ?? thermalLevel, color: thermal.color, symbol: "thermometer.medium",
                               status: thermal, history: state.tempHistory,
                               listTitle: tr("Cảm biến và nguồn nhiệt"), rows: thermalRows, onQuit: quitApp, onForceQuit: { forceTarget = $0 })),
        ]
        // Mặc định 3 cột (màn hình rộng); hẹp hơn tự giảm còn 2 rồi 1 cột để thẻ không bị tràn khỏi cửa sổ.
        return ViewThatFits(in: .horizontal) {
            cardGrid(cards, columns: 3)
            cardGrid(cards, columns: 2)
            cardGrid(cards, columns: 1)
        }
    }

    /// Xếp thẻ thành lưới `columns` cột; mỗi thẻ rộng tối thiểu 300pt để ViewThatFits biết khi nào hết chỗ.
    func cardGrid(_ cards: [AnyView], columns: Int) -> some View {
        let rows = stride(from: 0, to: cards.count, by: columns).map { Array(cards[$0..<min($0 + columns, cards.count)]) }
        return VStack(spacing: 16) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: 16) {
                    ForEach(Array(row.enumerated()), id: \.offset) { _, c in c.frame(minWidth: 300, maxWidth: .infinity) }
                    ForEach(0..<(columns - row.count), id: \.self) { _ in Color.clear.frame(maxWidth: .infinity, maxHeight: 0) }
                }
            }
        }
    }

    /// Gộp tiến trình dùng GPU theo app chịu trách nhiệm (helper của trình duyệt… tính vào app chủ), giảm dần.
    var gpuApps: [(id: Int32, name: String, percent: Double)] {
        let groups = Dictionary(grouping: state.snapshot?.gpuProcesses ?? [], by: { Optimization.responsiblePID(of: $0.id) ?? $0.id })
        return groups.map { owner, ps in
            (owner, owningApp(owner)?.localizedName ?? ps.max { $0.percent < $1.percent }?.name ?? "pid \(owner)", min(100, ps.reduce(0) { $0 + $1.percent }))
        }.sorted { $0.percent > $1.percent }
    }

    /// App giao diện chịu trách nhiệm cho tiến trình, nếu được phép thoát (không phải Finder/Vutidy/tiến trình hệ thống).
    func quittableApp(_ pid: Int32) -> NSRunningApplication? {
        let a = owningApp(pid)
        return canQuit(a) ? a : nil
    }

    func quitApp(_ app: NSRunningApplication) {
        app.terminate()
        state.toast = trf("Đã yêu cầu thoát %@", app.localizedName ?? "")
        Task { try? await Task.sleep(nanoseconds: 1_500_000_000); await load(); state.pollSystem() }
    }

    func appName(_ g: Optimization.AppMemory) -> String { owningApp(g.id)?.localizedName ?? g.name }

    var cpuRows: [MiniList.Row] {
        let peak = max(1, Optimization.machinePercent(cpuApps.first?.cpu ?? 1))
        return cpuApps.prefix(5).map { g in
            .init(id: "c\(g.id)", icon: owningApp(g.id)?.icon ?? NSRunningApplication(processIdentifier: g.id)?.icon, symbol: "terminal.fill",
                  title: appName(g), value: String(format: "%.1f%%", Optimization.machinePercent(g.cpu)), fraction: Optimization.machinePercent(g.cpu) / peak,
                  tint: Optimization.machinePercent(g.cpu) > 50 ? Theme.Review.base : Theme.Info.base,
                  app: quittableApp(g.id))
        }
    }

    var memRows: [MiniList.Row] {
        let peak = Double(max(1, appMem.first?.footprint ?? 1))
        return appMem.prefix(5).map { g in
            .init(id: "m\(g.id)", icon: owningApp(g.id)?.icon ?? NSRunningApplication(processIdentifier: g.id)?.icon, symbol: "app.fill",
                  title: owningApp(g.id)?.localizedName ?? g.name, value: ByteFormat.string(g.footprint), fraction: Double(g.footprint) / peak, tint: Theme.orange,
                  app: quittableApp(g.id))
        }
    }

    var thermalRows: [MiniList.Row] {
        let snap = state.snapshot
        var rows: [MiniList.Row] = []
        if let t = snap?.cpuTemp {
            rows.append(.init(id: "t-cpu", icon: nil, symbol: "cpu", title: tr("Nhiệt độ CPU"), value: String(format: "%.0f°C", t), fraction: min(1, t / 100), tint: t > 80 ? Theme.danger : (t > 65 ? Theme.Review.base : Theme.Signal.base)))
        }
        if let t = snap?.battery?.tempC {
            rows.append(.init(id: "t-bat", icon: nil, symbol: "battery.75percent", title: tr("Nhiệt độ pin"), value: String(format: "%.0f°C", t), fraction: min(1, t / 60), tint: t > 40 ? Theme.Review.base : Theme.Signal.base))
        }
        let state: (String, Color) = {
            switch snap?.thermal ?? .nominal {
            case .nominal: return (tr("Bình thường"), Theme.Signal.base)
            case .fair: return (tr("Hơi nóng"), Theme.Review.base)
            case .serious: return (tr("Nóng"), Theme.danger)
            case .critical: return (tr("Quá nóng"), Theme.danger)
            @unknown default: return ("", Theme.Signal.base)
            }
        }()
        rows.append(.init(id: "t-state", icon: nil, symbol: "thermometer.medium", title: tr("Trạng thái nhiệt của macOS"), value: state.0, fraction: nil, tint: state.1))
        // Nguồn nhiệt: tiến trình dùng CPU nhiều nhất là thủ phạm chính làm máy nóng.
        for g in cpuApps.prefix(2) {
            rows.append(.init(id: "h\(g.id)", icon: owningApp(g.id)?.icon, symbol: "flame.fill",
                              title: appName(g), value: String(format: "%.1f%%", Optimization.machinePercent(g.cpu)), fraction: nil, tint: Theme.orange, app: quittableApp(g.id)))
        }
        return rows
    }

    var memoryCleaner: some View {
        let list = reclaimable
        let chosen = selectedReclaim
        let total = chosen.reduce(Int64(0)) { $0 + $1.g.footprint }
        return SectionCard(title: tr("Giải phóng bộ nhớ"),
                           subtitle: tr("App chiếm nhiều RAM thật (kể cả máy ảo và phần đã bị nén/swap). App đang bận không được chọn sẵn. Bạn xác nhận trước khi thoát."),
                           symbol: "memorychip", tint: Theme.orange,
                           trailing: {
            Button {
                Task {
                    purging = true
                    let r = await Optimization.purgeMemory()
                    if r.ok { state.recordTask(); state.notify(tr("Đã xóa cache bộ nhớ")) } else { state.notify(trf("Lỗi: %@", r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)), .error) }
                    purging = false; state.pollSystem()
                }
            } label: { Text(purging ? tr("Đang chạy…") : tr("Xóa cache (purge)")) }
                .buttonStyle(SecondaryButtonStyle()).disabled(purging)
                .help(tr("Hiệu quả ngắn hạn: macOS tự nạp lại cache khi cần. Cần quyền admin."))
        }) {
            if list.isEmpty {
                Text(tr("Không có app nào đáng thoát lúc này."))
                    .font(Theme.Font.body).foregroundStyle(Theme.Text.secondary).frame(maxWidth: .infinity).padding(24)
            } else {
                ForEach(Array(list.enumerated()), id: \.element.id) { idx, e in
                    let on = isOn(e)
                    ListRow(title: e.app.localizedName ?? e.g.name,
                            subtitle: ByteFormat.string(e.g.footprint) + (e.g.processCount > 1 ? " · " + trf("%@ tiến trình", "\(e.g.processCount)") : "")
                                + (e.busy ? " · " + trf("đang bận (CPU %@%%)", "\(Int(Optimization.machinePercent(e.g.cpu)))") : ""),
                            showDivider: idx < list.count - 1, leading: {
                        AppIconView(image: e.app.icon, fallback: "app.fill", size: 34)
                    }, trailing: {
                        Button { if toggled.contains(e.id) { toggled.remove(e.id) } else { toggled.insert(e.id) } } label: {
                            Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 20))
                                .foregroundStyle(on ? Theme.Signal.base : Theme.Text.tertiary)
                        }.buttonStyle(PlainPointerStyle())
                    })
                }
                HStack {
                    Text(trf("Có thể lấy lại khoảng %@", ByteFormat.string(total))).font(Theme.Font.caption).foregroundStyle(Theme.Text.secondary)
                    Spacer()
                    Button {
                        let apps = chosen.map(\.app)
                        apps.forEach { $0.terminate() }
                        state.toast = trf("Đã yêu cầu thoát %@ ứng dụng", "\(apps.count)")
                        toggled = []
                        Task { try? await Task.sleep(nanoseconds: 2_000_000_000); await load(); state.pollSystem() }
                    } label: { Text(trf("Thoát %@ ứng dụng", "\(chosen.count)")) }
                        .buttonStyle(PrimaryButtonStyle()).disabled(chosen.isEmpty)
                }.padding(.horizontal, 16).padding(.vertical, 12)
            }
        }
    }

    var processes: some View {
        SectionCard(title: sortMode == .cpu ? tr("Tiến trình ngốn CPU") : tr("Tiến trình ngốn RAM"),
                    subtitle: sortMode == .cpu ? tr("Sắp xếp theo mức dùng CPU") : tr("Sắp xếp theo mức dùng RAM"),
                    symbol: sortMode == .cpu ? "speedometer" : "memorychip", tint: Theme.Info.base,
                    trailing: {
            HStack(spacing: 12) {
                ChipPicker(options: [(SortMode.cpu, "CPU"), (SortMode.ram, "RAM")], selection: $sortMode)
                if sortedConsumers.count > 6 { Button(showAll ? tr("Thu gọn") : tr("Hiện tất cả")) { showAll.toggle() }.buttonStyle(TextActionStyle()) }
            }
        }) {
            if sortedConsumers.isEmpty {
                HStack(spacing: 10) { VSpinner(size: 18); Text(tr("Đang tính dung lượng…")).foregroundStyle(Theme.Text.secondary) }
                    .font(Theme.Font.caption).frame(maxWidth: .infinity).padding(28)
            }
            ForEach(Array(visibleConsumers.enumerated()), id: \.element.id) { idx, c in
                processRow(c, last: idx == visibleConsumers.count - 1)
            }
        }
    }

    func canQuit(_ app: NSRunningApplication?) -> Bool {
        guard let app else { return false }
        return app.activationPolicy == .regular && app.bundleIdentifier != "com.apple.finder" && app.processIdentifier != getpid()
    }

    func processRow(_ c: Optimization.Consumer, last: Bool) -> some View {
        let app = NSRunningApplication(processIdentifier: c.id)
        let peak = 100.0
        let ramPeak = Double(max(1, memConsumers.first?.rssBytes ?? 1))
        let ram = sortMode == .ram
        return ListRow(title: processName(c),
                       subtitle: ram ? String(format: "CPU %.1f%%", Optimization.machinePercent(c.cpu)) : ByteFormat.string(c.rssBytes), showDivider: !last, leading: {
            AppIconView(image: app?.icon, fallback: "terminal.fill", size: 34)
        }, trailing: {
            // Cột nút (nếu có) → thanh đo → phần trăm: phần trăm luôn nằm sát mép phải thẻ, mọi dòng thẳng hàng.
            HStack(spacing: 14) {
                if canQuit(app) {
                    Button {
                        app?.terminate()
                        Task { try? await Task.sleep(nanoseconds: 1_500_000_000); await load() }
                    } label: { Image(systemName: "xmark") }
                        .buttonStyle(IconButtonStyle(diameter: 26)).help(tr("Thoát ứng dụng"))
                } else { Color.clear.frame(width: 26, height: 26) }
                MeterBar(value: ram ? Double(c.rssBytes) / ramPeak : Optimization.machinePercent(c.cpu) / peak,
                         color: ram ? Theme.orange : (Optimization.machinePercent(c.cpu) > 50 ? Theme.Review.base : Theme.Info.base), height: 8).frame(width: 140)
                Text(ram ? ByteFormat.string(c.rssBytes) : String(format: "%.1f%%", Optimization.machinePercent(c.cpu))).font(.vt(size: 13, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(Theme.Text.primary).frame(width: 70, alignment: .trailing)
            }
        })
    }

    var intelCard: some View {
        SectionCard(title: tr("Đang chạy bằng Rosetta (Intel)"),
                    subtitle: tr("Rosetta dịch app Intel sang Apple Silicon nên chậm hơn và tốn thêm RAM, pin. Cập nhật lên bản Apple Silicon nếu có."),
                    symbol: "cpu", tint: Theme.pink, trailing: { EmptyView() }) {
            if !Optimization.isAppleSilicon {
                Text(tr("Máy này dùng chip Intel nên mọi app đều chạy Intel — không cần xử lý gì."))
                    .font(Theme.Font.body).foregroundStyle(Theme.Text.secondary).frame(maxWidth: .infinity).padding(28)
            } else if intelGroups.isEmpty {
                Text(tr("Không có ứng dụng nào đang chạy qua Rosetta."))
                    .font(Theme.Font.body).foregroundStyle(Theme.Text.secondary).frame(maxWidth: .infinity).padding(28)
            } else {
                ForEach(Array(intelGroups.enumerated()), id: \.element.id) { idx, g in intelRow(g, last: idx == intelGroups.count - 1) }
            }
        }
    }

    func intelRow(_ g: IntelGroup, last: Bool) -> some View {
        let running = g.pids.compactMap { NSRunningApplication(processIdentifier: $0) }.first { $0.activationPolicy == .regular }
        return ListRow(title: g.name,
                       subtitle: ByteFormat.string(g.rssBytes) + (g.processCount > 1 ? " · " + trf("%@ tiến trình", "\(g.processCount)") : ""),
                       showDivider: !last, leading: {
            AppIconView(image: AppLookup.icon(forAppAt: g.appURL), fallback: "terminal.fill", size: 34)
        }, trailing: {
            HStack(spacing: 10) {
                if g.hasNative == true { Pill(text: tr("Có bản native — mở lại không dùng Rosetta"), color: Theme.Signal.text) }
                else if g.hasNative == false { Pill(text: tr("Chỉ có bản Intel"), color: Theme.Review.text) }
                if let url = g.appURL {
                    Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: { Image(systemName: "folder") }
                        .buttonStyle(IconButtonStyle(diameter: 26)).help(tr("Hiện trong Finder"))
                }
                if let running {
                    Button {
                        running.terminate()
                        Task { try? await Task.sleep(nanoseconds: 1_500_000_000); await load() }
                    } label: { Image(systemName: "xmark") }
                        .buttonStyle(IconButtonStyle(diameter: 26)).help(tr("Thoát ứng dụng"))
                } else { Color.clear.frame(width: 26, height: 26) }
            }
        })
    }

    var startup: some View {
        SectionCard(title: tr("Mục khởi động"), subtitle: tr("Bật hoặc tắt mục khởi động mà không xóa file."), symbol: "power", tint: Theme.orange,
                    trailing: {
            HStack(spacing: 10) {
                VTextField(placeholder: tr("Tìm mục khởi động"), text: $query, width: 190)
                ChipPicker(options: [(LaunchSort.name, tr("Tên")), (LaunchSort.status, tr("Trạng thái"))], selection: $launchSort)
                ChipPicker(options: Filter.allCases.map { ($0, $0.title) }, selection: $filter)
            }
        }) {
            if filtered.isEmpty {
                Text(tr("Không có mục khởi động nào")).font(Theme.Font.body).foregroundStyle(Theme.Text.secondary)
                    .frame(maxWidth: .infinity).padding(32)
            }
            ForEach(startupGroups) { g in
                let open = !collapsedGroups.contains(g.id)
                let on = g.items.filter { !$0.disabled }.count
                GroupHeader(name: g.name, subtitle: trf("%@ mục", "\(g.items.count)"),
                            trailing: on > 0 ? trf("%@ đang bật", "\(on)") : nil,
                            tint: groupTint(g.id), muted: g.isOther || g.id == "apple", open: open) {
                    if open { collapsedGroups.insert(g.id) } else { collapsedGroups.remove(g.id) }
                }
                Collapsible(open: open) {
                    VStack(spacing: 0) { ForEach(Array(g.items.enumerated()), id: \.element.id) { idx, i in launchRow(i, last: idx == g.items.count - 1) } }
                }
            }
            if !picked.isEmpty { removeBar }
        }
        .confirmDialog(isPresented: $confirmRemove,
                       title: trf("Gỡ %@ mục khởi động?", "\(pickedItems.count)"),
                       message: tr("Mục sẽ được tắt rồi chuyển vào Quarantine; khôi phục được trong Quarantine."),
                       confirmTitle: tr("Gỡ"), symbol: "v.quarantine") { Task { await removePicked() } }
    }

    var removeBar: some View {
        HStack(spacing: 12) {
            Text(trf("Đã chọn %@ mục", "\(pickedItems.count)")).font(Theme.Font.caption).foregroundStyle(Theme.Text.secondary)
            Spacer()
            Button(tr("Bỏ chọn")) { picked = [] }.buttonStyle(TextActionStyle(color: Theme.Text.secondary))
            Button { confirmRemove = true } label: {
                if removing { HStack(spacing: 8) { VSpinner(size: 15, lineWidth: 2); Text(tr("Đang gỡ…")) } } else { Text(tr("Gỡ")) }
            }.buttonStyle(PrimaryButtonStyle()).disabled(pickedItems.isEmpty || removing)
        }.padding(.horizontal, 16).padding(.vertical, 12)
    }

    /// Tắt (bootout) rồi chuyển plist vào Quarantine — không xóa vĩnh viễn.
    func removePicked() async {
        let chosen = pickedItems
        guard !chosen.isEmpty else { return }
        removing = true
        let scan = chosen.map { i in
            ScanItem(url: i.plist, title: i.label, allocatedSize: Int64((try? i.plist.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0),
                     category: "Launch Agents", ruleID: "launch-agent", safety: .review, selected: true)
        }
        await Uninstaller.bootout(scan)
        await state.cleanLocal(scan, mode: .quarantine)
        picked = []
        await load()
        removing = false
    }

    struct StartupGroup: Identifiable {
        let id: String
        let name: String
        let items: [LaunchItem]
        var isOther: Bool { id == "__other__" }
    }

    /// Nhà sản xuất có từ 2 mục trở lên thành nhóm riêng (nhiều mục đang bật trước, Apple xuống cuối); phần lẻ gom vào "Khác".
    var startupGroups: [StartupGroup] {
        let byKey = Dictionary(grouping: filtered, by: \.vendorKey)
        var groups: [StartupGroup] = []
        var singles: [LaunchItem] = []
        for (key, list) in byKey {
            if key.isEmpty || (list.count < 2 && key != "apple") { singles += list }
            else { groups.append(StartupGroup(id: key, name: list.first!.vendor, items: list)) }
        }
        func enabled(_ g: StartupGroup) -> Int { g.items.filter { !$0.disabled }.count }
        groups.sort { a, b in
            if (a.id == "apple") != (b.id == "apple") { return b.id == "apple" }
            return (enabled(a), b.name) > (enabled(b), a.name)
        }
        if !singles.isEmpty { groups.insert(StartupGroup(id: "__other__", name: tr("Khác"), items: singles.sorted { $0.label < $1.label }), at: groups.firstIndex { $0.id == "apple" } ?? groups.endIndex) }
        return groups
    }

    func groupTint(_ key: String) -> Color {
        let palette: [Color] = [Theme.Info.base, Theme.apps, Theme.teal, Theme.pink, Theme.orange, Theme.Review.base, Theme.Signal.base]
        return palette[Int(key.unicodeScalars.reduce(0) { ($0 + Int($1.value)) % 1000 }) % palette.count]
    }

    func launchRow(_ i: LaunchItem, last: Bool) -> some View {
        let appURL = AppLookup.bundleURL(containing: i.program)
        let title = appURL.map(AppLookup.name(forAppAt:)) ?? i.label
        let binding = Binding<Bool>(get: { !(items.first { $0.id == i.id }?.disabled ?? i.disabled) },
                                    set: { _ in Task { await toggle(i) } })
        let pickBinding = Binding<Bool>(get: { picked.contains(i.id) },
                                        set: { on in if on { picked.insert(i.id) } else { picked.remove(i.id) } })
        return ListRow(title: title, subtitle: title == i.label ? (i.program ?? i.plist.path) : i.label, monoSubtitle: true, showDivider: !last, leading: {
            HStack(spacing: 12) {
                // Mục cần admin (/Library) không gỡ được từ đây: để trống chỗ ô tick cho thẳng hàng.
                if i.requiresAdmin { Color.clear.frame(width: 20, height: 20) } else { VCheckbox(isOn: pickBinding) }
                AppIconView(image: AppLookup.icon(forAppAt: appURL), fallback: "gearshape.fill", size: 34)
            }
        }, trailing: {
            HStack(spacing: 10) {
                if i.requiresAdmin { Image(systemName: "lock.fill").font(.system(size: 11)).foregroundStyle(Theme.Text.tertiary).help(tr("Cần admin")) }
                Pill(text: i.scope.rawValue)
                if i.loaded && !i.disabled { Pill(text: tr("Đang chạy"), color: Theme.Signal.text) }
                SwitchRow(isOn: binding, label: title).disabled(busy.contains(i.id))
            }
        })
    }

    func load() async {
        loading = true
        async let a = Optimization.launchItems()
        async let c = Optimization.heavyConsumers(limit: 12)
        async let m = Optimization.memoryConsumers(limit: 40)
        async let g = Optimization.memoryByApp(limit: 30)
        async let ca = Optimization.cpuByApp(limit: 12)
        intelGroups = await Optimization.rosettaGroups()
        hungApps = HungApps.list()
        items = await a; consumers = await c; memConsumers = await m; appMem = await g; cpuApps = await ca; loading = false
    }

    func toggle(_ i: LaunchItem) async {
        busy.insert(i.id)
        let r = i.disabled ? await Optimization.enable(i) : await Optimization.disable(i)
        state.toast = r.ok ? "\(i.disabled ? tr("Đã bật") : tr("Đã tắt")) \(i.label)"
                           : trf("Lỗi: %@", r.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        await load()
        busy.remove(i.id)
    }
}

// MARK: - Maintenance

struct MaintenanceView: View {
    @EnvironmentObject var state: AppState
    @ViewState private var running: String?
    @ViewState private var output: [String: String] = [:]
    @ViewState private var snapshots: [String] = []

    func style(_ id: String) -> (String, Color) {
        switch id {
        case "flush-dns": return ("network", Theme.Info.base)
        case "purge-ram": return ("memorychip", Theme.orange)
        case "reindex-spotlight": return ("magnifyingglass", Theme.apps)
        case "thin-tm": return ("clock.arrow.circlepath", Theme.teal)
        case "rebuild-ls": return ("square.stack.3d.up.fill", Theme.pink)
        default: return ("checkmark.shield.fill", Theme.Signal.base)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            PageHeader(caption: tr("Chỉ các tác vụ còn có ý nghĩa trên macOS hiện đại"), title: tr("Bảo trì"))
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "info.circle.fill").foregroundStyle(Theme.Info.base)
                Text(tr("Đã loại bỏ: periodic scripts (đã deprecated) và repair disk permissions (vô nghĩa từ khi có SIP). Tác vụ cần admin sẽ hiện hộp thoại mật khẩu của hệ thống."))
                    .font(Theme.Font.caption).foregroundStyle(Theme.Text.secondary)
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.Info.base.opacity(0.08)))

            SectionCard(title: tr("Tác vụ bảo trì"), symbol: "wrench.and.screwdriver.fill", tint: Theme.Info.base) {
                ForEach(Array(Maintenance.tasks.enumerated()), id: \.element.id) { idx, t in
                    let (sym, tint) = style(t.id)
                    VStack(spacing: 0) {
                        ListRow(title: t.title, subtitle: t.detail, showDivider: output[t.id] == nil && idx < Maintenance.tasks.count - 1, leading: {
                            IconTile(symbol: sym, tint: tint, size: 38)
                        }, trailing: {
                            HStack(spacing: 12) {
                                if t.needsAdmin { Label(tr("Cần admin"), systemImage: "lock.fill").font(Theme.Font.label).foregroundStyle(Theme.Text.tertiary) }
                                Button { Task { await run(t) } } label: {
                                    HStack(spacing: 6) { if running == t.id { VSpinner(size: 14, lineWidth: 2) }; Text(running == t.id ? tr("Đang chạy…") : tr("Chạy")) }
                                }.buttonStyle(SecondaryButtonStyle()).disabled(running != nil)
                            }
                        }).help("$ " + t.shell)
                        if let o = output[t.id], !o.isEmpty {
                            Text(o).font(Theme.Font.mono).foregroundStyle(Theme.Text.secondary).lineLimit(6)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                                .background(RoundedRectangle(cornerRadius: 8).fill(Theme.Bg.code)).padding(.horizontal, 18).padding(.bottom, 12)
                            if idx < Maintenance.tasks.count - 1 { Divider().overlay(Theme.Border.subtle).padding(.leading, 18) }
                        }
                    }
                }
            }
            if !snapshots.isEmpty {
                Label(trf("Time Machine local snapshot: %@", "\(snapshots.count)"), systemImage: "externaldrive.badge.timemachine")
                    .font(Theme.Font.caption).foregroundStyle(Theme.Text.secondary)
            }
        }.task { snapshots = await Maintenance.localSnapshots() }
    }

    func run(_ t: MaintenanceTask) async {
        running = t.id
        let r = await Maintenance.run(t)
        output[t.id] = r.ok ? (r.stdout.isEmpty ? tr("Hoàn tất.") : String(r.stdout.suffix(600))) : trf("Lỗi (%@): %@", "\(r.status)", "\(r.stderr.prefix(300))")
        running = nil
        if r.ok { state.recordTask(); state.notify(trf("%@: hoàn tất", t.title)) } else { state.notify(trf("%@: thất bại", t.title), .error) }
        snapshots = await Maintenance.localSnapshots()
        state.pollSystem()
    }
}

// MARK: - Protection

struct ProtectionView: View {
    @EnvironmentObject var state: AppState
    @ViewState private var items: [PersistenceItem] = []
    @ViewState private var scanning = false
    @ViewState private var scanned = false
    @ViewState private var showPayload = false

    var flagged: Int { items.filter { $0.suspicious && !state.isReviewed("launch:" + $0.plist.path) }.count }

    enum LaunchFilter: String, CaseIterable, Hashable {
        case all = "Tất cả", attention = "Cần chú ý", signed = "Đã ký"
        var title: String { tr(rawValue) }
    }
    @ViewState private var launchFilter: LaunchFilter = .all

    func matches(_ i: PersistenceItem, _ f: LaunchFilter) -> Bool {
        switch f { case .all: return true; case .attention: return i.trust.severity <= 1 && !state.isReviewed("launch:" + i.plist.path); case .signed: return i.trust.severity >= 2 || state.isReviewed("launch:" + i.plist.path) }
    }
    var shownItems: [PersistenceItem] { items.filter { matches($0, launchFilter) } }

    /// AI Advisor cho Protection: bật/hướng dẫn, chạy phân tích, tóm tắt kết quả và đánh dấu an toàn hàng loạt các mục AI cho là lành tính.
    @ViewBuilder var aiCard: some View {
        let benign = state.protectionBenignKeys
        let attention = items.filter { $0.trust.severity <= 1 && !state.isReviewed("launch:" + $0.plist.path) }.count + state.alerts.count
        if attention > 0 || !state.protectionVerdicts.isEmpty {
            SectionCard(title: tr("AI Advisor"), subtitle: state.protectionAISource.map { trf("Phân tích bởi %@", $0) }, symbol: "sparkles", tint: Theme.Info.base, trailing: {
                if state.aiAdvisorEnabled {
                    Button { Task { await state.analyzeProtectionWithAI(items: items) } } label: {
                        HStack(spacing: 6) {
                            if state.protectionAIBusy { VSpinner(size: 12, lineWidth: 2) }
                            Text(state.protectionAIBusy ? tr("Đang phân tích…") : tr("Phân tích bằng AI"))
                        }
                    }.buttonStyle(SecondaryButtonStyle()).controlSize(.small).disabled(state.protectionAIBusy || attention == 0)
                } else {
                    Button(tr("Mở Cài đặt")) { state.openSettings(.cleaning) }.buttonStyle(TextActionStyle())
                }
            }) {
                VStack(alignment: .leading, spacing: 8) {
                    if !state.aiAdvisorEnabled {
                        Text(tr("Bật AI Advisor để AI xem các mục cần chú ý và gợi ý mục nào an toàn.")).font(Theme.Font.caption).foregroundStyle(Theme.Text.secondary)
                    } else if let e = state.protectionAIError {
                        Text(e).font(Theme.Font.caption).foregroundStyle(Theme.danger)
                    } else if state.protectionVerdicts.isEmpty {
                        Text(trf("%@ mục cần chú ý. AI sẽ đọc mô tả đã ẩn danh của chúng và gợi ý mục nào có vẻ lành tính.", "\(attention)"))
                            .font(Theme.Font.caption).foregroundStyle(Theme.Text.secondary)
                    } else {
                        HStack(spacing: 10) {
                            Text(trf("%@ mục có vẻ lành tính", "\(benign.count)")).font(Theme.Font.body).foregroundStyle(Theme.Text.primary)
                            Spacer()
                            if !benign.isEmpty {
                                Button { for k in benign { state.setReviewed(k, true) } } label: { Text(trf("Đánh dấu %@ mục là an toàn", "\(benign.count)")) }
                                    .buttonStyle(SecondaryButtonStyle()).controlSize(.small)
                            }
                        }
                    }
                    if state.aiAdvisorEnabled {
                        HStack {
                            Text(tr("AI chỉ gợi ý: không có gì bị xoá, tắt hay đánh dấu nếu bạn không bấm.")).font(Theme.Font.caption).foregroundStyle(Theme.Text.secondary)
                            Spacer()
                            if state.protectionAIPayload != nil {
                                Button(showPayload ? tr("Ẩn dữ liệu đã gửi") : tr("Xem dữ liệu đã gửi")) { showPayload.toggle() }
                                    .buttonStyle(TextActionStyle(color: Theme.Text.secondary))
                            }
                        }
                        if showPayload, let p = state.protectionAIPayload {
                            ScrollView { Text(p).font(Theme.Font.mono).foregroundStyle(Theme.Text.secondary).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).vtScroller() }
                                .frame(maxHeight: 180).padding(10).background(RoundedRectangle(cornerRadius: 10).fill(Color.black.opacity(0.18)))
                        }
                    }
                }.padding(.horizontal, 18).padding(.vertical, 14)
            }
        }
    }

    var launchItemsCard: some View {
        SectionCard(title: tr("Launch items"), subtitle: tr("Mục đáng chú ý lên đầu"), symbol: "list.bullet.rectangle.fill", tint: Theme.Info.base,
                    trailing: {
            ChipPicker(options: LaunchFilter.allCases.map { f in (f, "\(f.title)  \(items.filter { matches($0, f) }.count)") }, selection: $launchFilter)
        }) {
            if shownItems.isEmpty {
                Text(items.isEmpty ? (scanning ? tr("Đang quét…") : tr("Chưa quét")) : tr("Không có mục nào trong bộ lọc này"))
                    .font(Theme.Font.body).foregroundStyle(Theme.Text.secondary).frame(maxWidth: .infinity).padding(32)
            }
            ForEach(Array(shownItems.enumerated()), id: \.element.id) { idx, i in
                PersistenceRow(item: i, showDivider: idx < shownItems.count - 1)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            PageHeader(caption: tr("Persistence scanner + giám sát file mới (FSEvents)"), title: tr("Bảo vệ"))
            hero
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "info.circle.fill").foregroundStyle(Theme.Review.base)
                VStack(alignment: .leading, spacing: 3) {
                    Text(tr("Đây không phải phần mềm diệt virus")).font(Theme.Font.heading).foregroundStyle(Theme.Review.text)
                    Text(tr("Vutidy chỉ liệt kê các điểm persistence phổ biến và kiểm tra chữ ký code. Real-time Monitor phát hiện file mới SAU KHI nó đã được ghi, không chặn được việc thực thi."))
                        .font(Theme.Font.caption).foregroundStyle(Theme.Text.secondary)
                }
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.Review.tint))

            SectionCard(title: tr("Real-time Monitor"), symbol: "dot.radiowaves.left.and.right", tint: Theme.Signal.base, trailing: {
                Button { state.pickFileToCheck() } label: { IconLabel(title: tr("Kiểm tra file…"), symbol: "magnifyingglass") }
                    .buttonStyle(SecondaryButtonStyle()).disabled(state.fileChecking)
                    .help(tr("Chọn một file hoặc app để xem chữ ký, nguồn tải về và mã SHA-256"))
            }) {
                ListRow(title: state.realtimeOn ? tr("Real-time bật") : tr("Real-time tắt"),
                        subtitle: state.lastScanned.map { trf("Lần quét gần nhất: %@", $0) } ?? tr("Theo dõi Downloads, Applications, LaunchAgents/Daemons…"),
                        monoSubtitle: state.lastScanned != nil, showDivider: false, leading: {
                    Circle().fill(state.realtimeOn ? Theme.Signal.base : Theme.Text.tertiary).frame(width: 10, height: 10).padding(.horizontal, 14)
                }, trailing: {
                    SwitchRow(isOn: Binding(get: { state.realtimeOn }, set: { state.setRealtime($0) }), label: tr("Real-time Monitor"))
                })
            }

            if state.fileChecking || state.fileReport != nil { FileReportCard() }

            if !state.alerts.isEmpty {
                SectionCard(title: tr("Cảnh báo real-time"), symbol: "exclamationmark.triangle.fill", tint: Theme.Review.base) {
                    ForEach(Array(state.alerts.prefix(20).enumerated()), id: \.element.id) { idx, a in
                        ListRow(title: a.reason + (state.protectionVerdicts["file:" + a.path].map { " · AI: " + $0.reason } ?? ""), subtitle: a.path, monoSubtitle: true, showDivider: idx < min(20, state.alerts.count) - 1, leading: {
                            IconTile(symbol: "exclamationmark", tint: Theme.Review.base, size: 34)
                        }, trailing: {
                            HStack(spacing: 12) {
                                if FileManager.default.fileExists(atPath: a.path) {
                                    Button(tr("Cách ly")) { Task { await state.quarantineAlert(a) } }.buttonStyle(TextActionStyle())
                                        .help(tr("Chuyển vào Quarantine, khôi phục được"))
                                    Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: a.path)]) } label: {
                                        Image(systemName: "folder").font(.system(size: 13))
                                    }.buttonStyle(PlainPointerStyle()).foregroundStyle(Theme.Text.secondary).help(tr("Hiện trong Finder"))
                                }
                                Button { state.setReviewed("file:" + a.path, true) } label: { Image(systemName: "checkmark.circle").font(.system(size: 13)) }
                                    .buttonStyle(PlainPointerStyle()).foregroundStyle(Theme.Text.secondary).help(tr("Đánh dấu an toàn, không cảnh báo file này nữa"))
                            }
                        })
                    }
                }
            }

            aiCard
            launchItemsCard
        }.smooth(items.count).smooth(scanned).smooth(scanning).task { if items.isEmpty { await scan() } }
    }

    var hero: some View {
        HStack(spacing: 20) {
            SolidIcon(symbol: flagged > 0 ? "exclamationmark.shield.fill" : "checkmark.shield.fill",
                      tint: flagged > 0 ? Theme.Review.base : Theme.Signal.base, size: 68)
            VStack(alignment: .leading, spacing: 5) {
                Text(!scanned ? tr("Chưa quét") : (flagged == 0 ? tr("Mọi mục khởi động đều hợp lệ") : trf("%@ mục cần chú ý", "\(flagged)")))
                    .font(.vt(size: 22, weight: .bold)).foregroundStyle(Theme.Text.primary)
                Text(trf("%@ mục đã kiểm tra chữ ký", "\(items.count)") + (state.lastDeepScan.map { " · " + $0.formatted(date: .omitted, time: .standard) } ?? ""))
                    .font(Theme.Font.body).foregroundStyle(Theme.Text.secondary)
            }
            Spacer()
            Button(scanning ? tr("Đang quét…") : tr("Quét persistence")) { Task { await scan() } }
                .buttonStyle(PrimaryButtonStyle()).disabled(scanning)
        }.card(hero: true)
    }

    func scan() async {
        scanning = true
        state.pruneAlerts()
        // Quét xong gần như tức thì và kết quả thường y hệt lần trước, nên giữ vòng quay một lúc và báo kết quả để người dùng thấy nút đã chạy.
        async let minimum: Void = { try? await Task.sleep(nanoseconds: 700_000_000) }()
        items = await Task.detached { PersistenceScanner.scan() }.value
        await minimum
        defer { state.toast = flagged == 0 ? tr("Mọi mục khởi động đều hợp lệ") : trf("%@ mục cần chú ý", "\(flagged)") }
        state.lastDeepScan = Date(); UserDefaults.standard.set(state.lastDeepScan, forKey: "lastDeepScan")
        scanning = false; scanned = true
    }
}

// MARK: - Updater

struct UpdaterView: View {
    @EnvironmentObject var state: AppState
    private var outdated: [OutdatedApp] { state.outdatedApps }
    private var loading: Bool { state.outdatedLoading }
    private var checked: Bool { state.lastAppsCheck != nil }
    private var updating: Set<String> { state.upgradingApps }
    private var errors: [String: String] { state.upgradeErrors }
    @ViewState private var confirmAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            PageHeader(caption: state.lastAppsCheck.map { trf("Kiểm tra lần cuối: %@", $0.formatted(date: .abbreviated, time: .shortened)) } ?? tr("Cập nhật ứng dụng cài qua Homebrew chỉ với một cú bấm."), title: tr("Cập nhật ứng dụng"),
                       trailing: AnyView(HStack(spacing: 10) {
                           if !outdated.isEmpty {
                               Button { confirmAll = true } label: { IconLabel(title: tr("Cập nhật tất cả"), symbol: "v.updater") }
                                   .buttonStyle(PrimaryButtonStyle()).disabled(!updating.isEmpty)
                           }
                           Button(loading ? tr("Đang kiểm tra…") : tr("Kiểm tra")) { Task { await check() } }
                               .modifier(PrimaryOrSecondary(primary: outdated.isEmpty)).disabled(loading)
                       }))
            if !checked {
                ScanHero(page: .updater, title: tr("Cập nhật ứng dụng"), subtitle: tr("Hiện hỗ trợ cask Homebrew. Sparkle và App Store chưa được tích hợp trong giao diện."),
                         actionTitle: tr("Kiểm tra"), busy: loading) { Task { await check() } }
            } else if outdated.isEmpty {
                ScanHero(page: .updater, title: tr("Không có bản cập nhật nào được phát hiện"), subtitle: tr("Hiện hỗ trợ cask Homebrew. Sparkle và App Store chưa được tích hợp trong giao diện."),
                         actionTitle: tr("Kiểm tra lại")) { Task { await check() } }
            } else {
                SectionCard(title: tr("Cập nhật"), subtitle: trf("%@ mục", "\(outdated.count)"), symbol: "arrow.down.circle.fill", tint: Theme.Info.base) {
                    ForEach(Array(outdated.enumerated()), id: \.element.id) { idx, a in
                        VStack(spacing: 0) {
                            ListRow(title: a.name, subtitle: "\(a.installed) → \(a.latest)", monoSubtitle: true,
                                    showDivider: errors[a.id] == nil && idx < outdated.count - 1, leading: {
                                IconTile(symbol: "shippingbox.fill", tint: Theme.Info.base, size: 36)
                            }, trailing: {
                                HStack(spacing: 12) {
                                    Pill(text: a.source)
                                    if updating.contains(a.id) {
                                        HStack(spacing: 8) { VSpinner(size: 14, lineWidth: 2); Text(tr("Đang cập nhật…")).font(Theme.Font.caption).foregroundStyle(Theme.Text.secondary) }
                                            .frame(minWidth: 130)
                                    } else {
                                        Button { Task { await upgrade(a) } } label: { IconLabel(title: tr("Cập nhật ngay"), symbol: "v.updater") }
                                            .buttonStyle(PrimaryButtonStyle()).controlSize(.small).frame(minWidth: 130)
                                    }
                                }
                            })
                            if let e = errors[a.id] {
                                Label(e, systemImage: "exclamationmark.triangle.fill").font(Theme.Font.caption).foregroundStyle(Theme.Review.text)
                                    .lineLimit(3).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18).padding(.bottom, 10)
                                if idx < outdated.count - 1 { Divider().overlay(Theme.Border.subtle).padding(.leading, 18) }
                            }
                        }
                    }
                }
            }
        }
        .smooth(checked).smooth(outdated.count).smooth(loading)
        .task { if state.autoCheckApps, Date().timeIntervalSince(state.lastAppsCheck ?? .distantPast) > 3600 { await state.checkAppUpdates() } }
        .confirmDialog(isPresented: $confirmAll, title: trf("Cập nhật tất cả %@ ứng dụng?", "\(outdated.count)"),
                       message: tr("Vutidy sẽ chạy `brew upgrade --cask` cho từng ứng dụng. Ứng dụng đang mở có thể bị đóng và một số bản cần mật khẩu quản trị."),
                       confirmTitle: tr("Cập nhật tất cả"), symbol: "v.updater") {
            Task { for a in outdated { await upgrade(a) } }
        }
    }

    func check() async { state.upgradeErrors = [:]; await state.checkAppUpdates() }

    func upgrade(_ a: OutdatedApp) async { await state.upgradeApp(a) }
}

/// Chọn kiểu nút theo điều kiện (hai kiểu nút khác kiểu nên không thể dùng toán tử ba ngôi).
struct PrimaryOrSecondary: ViewModifier {
    let primary: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if primary { content.buttonStyle(PrimaryButtonStyle()) } else { content.buttonStyle(SecondaryButtonStyle()) }
    }
}

// MARK: - Quarantine

struct QuarantineView: View {
    @EnvironmentObject var state: AppState
    @ViewState private var confirmDeleteAll = false
    @ViewState private var busyAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            PageHeader(caption: tr("Lưới an toàn: mọi thứ Vutidy dọn đều nằm ở đây trước"), title: "Quarantine")
            HStack(spacing: 20) {
                SolidIcon(symbol: "archivebox.fill", tint: Theme.Signal.base, size: 68)
                VStack(alignment: .leading, spacing: 5) {
                    Text(trf("Đang giữ %@", ByteFormat.string(state.quarantineBytes))).font(.vt(size: 22, weight: .bold)).foregroundStyle(Theme.Text.primary)
                    Text(trf("%@ mục · khôi phục trong %@ ngày", "\(state.quarantineEntries.count)", "\(state.retentionDays)"))
                        .font(Theme.Font.body).foregroundStyle(Theme.Text.secondary)
                }
                Spacer()
            }.card(hero: true)

            if state.quarantineEntries.isEmpty {
                ScanHero(page: .quarantine, title: tr("Quarantine trống"), subtitle: trf("Các mục đã dọn sẽ nằm ở đây %@ ngày trước khi bị xóa hẳn.", "\(state.retentionDays)"),
                         actionTitle: "") { }.opacity(0.9)
            } else {
                SectionCard(title: tr("Quarantine"), subtitle: trf("%@ mục", "\(state.quarantineEntries.count)"), symbol: "archivebox.fill", tint: Theme.Signal.base, trailing: {
                    HStack(spacing: 10) {
                        Button { Task { await restoreAll() } } label: { IconLabel(title: tr("Khôi phục tất cả"), symbol: "v.updater") }
                            .buttonStyle(SecondaryButtonStyle()).disabled(busyAll)
                        Button { confirmDeleteAll = true } label: { IconLabel(title: tr("Xóa tất cả"), symbol: "v.trash") }
                            .buttonStyle(DangerButtonStyle()).controlSize(.small).disabled(busyAll)
                    }
                }) {
                    ForEach(Array(state.quarantineEntries.enumerated()), id: \.element.id) { idx, e in
                        let days = e.daysLeft(retentionDays: state.retentionDays)
                        ListRow(title: URL(fileURLWithPath: e.originalPath).lastPathComponent,
                                subtitle: e.originalPath.replacingOccurrences(of: NSHomeDirectory(), with: "~"), monoSubtitle: true,
                                showDivider: idx < state.quarantineEntries.count - 1, leading: {
                            AppIconView(image: NSWorkspace.shared.icon(forFile: e.storedPath), fallback: "doc", size: 34)
                        }, trailing: {
                            HStack(spacing: 14) {
                                ZStack {
                                    Ring(segments: [.init(value: max(0.02, Double(days) / Double(max(1, state.retentionDays))), color: days <= 1 ? Theme.Review.base : Theme.Signal.base),
                                                    .init(value: 1, color: .clear)], lineWidth: 3)
                                    Text("\(days)").font(.vt(size: 10, weight: .bold, design: .rounded)).foregroundStyle(Theme.Text.secondary)
                                }.frame(width: 28, height: 28).help(trf("còn %@ ngày", "\(days)"))
                                Text(ByteFormat.string(e.bytes)).font(Theme.Font.body).monospacedDigit().foregroundStyle(Theme.Text.secondary).frame(width: 74, alignment: .trailing)
                                Button(tr("Khôi phục")) { Task { await state.restore(e.id) } }.buttonStyle(SecondaryButtonStyle())
                                Button { Task { await state.purge(e.id) } } label: { Image(systemName: "trash") }
                                    .buttonStyle(PlainPointerStyle()).foregroundStyle(Theme.Text.tertiary).help(tr("Xóa vĩnh viễn"))
                            }
                        })
                    }
                }
            }
        }
        .smooth(state.quarantineEntries.count)
        .confirmDialog(isPresented: $confirmDeleteAll, title: trf("Xóa vĩnh viễn tất cả %@ mục?", "\(state.quarantineEntries.count)"),
                       message: tr("Mọi mục trong Quarantine sẽ bị xóa vĩnh viễn và không thể khôi phục."),
                       confirmTitle: tr("Xóa tất cả"), destructive: true, symbol: "v.trash") {
            Task { await deleteAll() }
        }
        .task { await state.refreshQuarantine(purgeExpired: true) }
    }
}


extension QuarantineView {
    func deleteAll() async {
        busyAll = true
        for e in state.quarantineEntries { await state.executor.quarantine.purge(e.id) }
        await state.refreshQuarantine()
        state.toast = tr("Đã dọn sạch Quarantine.")
        busyAll = false
    }

    func restoreAll() async {
        busyAll = true
        var ok = 0
        for e in state.quarantineEntries { if (try? await state.executor.quarantine.restore(e.id)) != nil { ok += 1 } }
        await state.refreshQuarantine()
        state.toast = trf("Đã khôi phục %@ mục", "\(ok)")
        busyAll = false
    }
}

// MARK: - Launch item row (Protection)

private struct TrustBadge: View {
    let trust: PersistenceItem.Trust
    var spec: (symbol: String, color: Color) {
        switch trust {
        case .unsigned, .missing: return ("exclamationmark.triangle.fill", Theme.Review.text)
        case .unreadable: return ("lock.fill", Theme.Text.secondary)
        case .empty, .unknown: return ("questionmark.circle.fill", Theme.Text.secondary)
        case .signed, .apple: return ("checkmark.seal.fill", Theme.Signal.text)
        }
    }
    var body: some View {
        let s = spec
        HStack(spacing: 5) {
            Image(systemName: s.symbol).font(.system(size: 10.5, weight: .semibold))
            Text(trust.title).font(Theme.Font.label)
        }
        .foregroundStyle(s.color).padding(.horizontal, 9).padding(.vertical, 4)
        .background(Capsule().fill(s.color.opacity(trust.severity == 0 ? 0.16 : 0.10)))
        .fixedSize()
    }
}

private struct PersistenceRow: View {
    @EnvironmentObject var state: AppState
    let item: PersistenceItem
    let showDivider: Bool
    @ViewState private var hover = false

    var body: some View {
        let appURL = AppLookup.bundleURL(containing: item.program).flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
        let title = appURL.map(AppLookup.name(forAppAt:)) ?? item.label
        let key = "launch:" + item.plist.path
        let reviewed = state.isReviewed(key)
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 14) {
                AppIconView(image: AppLookup.icon(forAppAt: appURL), fallback: fallbackSymbol, size: 34)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(title).font(.vt(size: 13.5, weight: .medium)).foregroundStyle(Theme.Text.primary).lineLimit(1)
                        Text(item.scope.title).font(Theme.Font.caption).foregroundStyle(Theme.Text.tertiary).lineLimit(1)
                    }
                    Text(item.program ?? item.plist.path).font(Theme.Font.mono.leading(.tight)).foregroundStyle(Theme.Text.secondary)
                        .lineLimit(1).truncationMode(.middle)
                    if !reviewed, let v = state.protectionVerdicts[key] {
                        HStack(spacing: 6) {
                            Pill(text: "AI: " + (v.kind == .malicious ? tr("độc hại") : v.kind == .suspicious ? tr("đáng ngờ") : tr("có vẻ lành tính")),
                                 color: v.kind == .malicious ? Theme.danger : v.kind == .suspicious ? Theme.Review.text : Theme.Signal.text)
                            Text(v.reason).font(Theme.Font.caption).foregroundStyle(Theme.Text.secondary).lineLimit(2)
                        }
                    }
                    if let note = item.note, item.trust.severity <= 1, !reviewed {
                        Text(note).font(Theme.Font.caption).foregroundStyle(item.suspicious ? Theme.Review.text : Theme.Text.tertiary)
                            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 12)
                if reviewed {
                    Button { state.setReviewed(key, false) } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "checkmark.seal.fill").font(.system(size: 10.5, weight: .semibold))
                            Text(tr("Đã xác nhận an toàn")).font(Theme.Font.label)
                        }
                        .foregroundStyle(Theme.Signal.text).padding(.horizontal, 9).padding(.vertical, 4)
                        .background(Capsule().fill(Theme.Signal.text.opacity(0.10))).fixedSize()
                    }.buttonStyle(PlainPointerStyle()).help(tr("Bấm để bỏ đánh dấu"))
                } else {
                    TrustBadge(trust: item.trust)
                    if item.trust.severity <= 1 {
                        Button(tr("Đánh dấu an toàn")) { state.setReviewed(key, true) }.buttonStyle(TextActionStyle())
                            .help(tr("Bạn đã xem mục này và thấy ổn: Vutidy sẽ không cảnh báo nữa"))
                    }
                }
                Button { NSWorkspace.shared.activateFileViewerSelecting([item.plist]) } label: {
                    Image(systemName: "folder").font(.system(size: 13))
                }.buttonStyle(PlainPointerStyle()).foregroundStyle(Theme.Text.secondary).help(tr("Hiện trong Finder"))
            }
            .padding(.horizontal, 18).padding(.vertical, 11)
            .background(hover ? Color.white.opacity(0.035) : .clear)
            .onHover { hover = $0 }
            if showDivider { Divider().overlay(Theme.Border.subtle).padding(.leading, 18) }
        }
    }

    var fallbackSymbol: String {
        switch item.trust {
        case .unsigned, .missing: return "exclamationmark.triangle.fill"
        case .unreadable: return "lock.fill"
        case .empty, .unknown: return "questionmark.folder.fill"
        case .signed, .apple: return "gearshape.fill"
        }
    }
}


/// Danh sách gọn dưới mỗi ô chỉ số của Tổng quan: icon · tên · thanh đo · giá trị.
struct MiniList: View {
    struct Row: Identifiable {
        let id: String
        var icon: NSImage?
        var symbol: String
        var title: String
        var value: String
        var fraction: Double?
        var tint: Color
        /// App có thể thoát (nếu có): hiện nút ✕ với "Thoát" / "Buộc thoát".
        var app: NSRunningApplication? = nil
    }
    let title: String
    let rows: [Row]
    var loading = false
    var onQuit: ((NSRunningApplication) -> Void)? = nil
    var onForceQuit: ((NSRunningApplication) -> Void)? = nil
    /// Nhúng trong thẻ khác (MetricCard): bỏ tiêu đề và nền thẻ riêng.
    var embedded = false

    var body: some View {
        if embedded { content } else { content.frame(maxWidth: .infinity, alignment: .leading).cardFlat() }
    }

    var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !embedded { Text(title).font(Theme.Font.label).foregroundStyle(Theme.Text.secondary).textCase(.uppercase)
                .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 8) }
            if rows.isEmpty {
                HStack(spacing: 8) {
                    if loading { VSpinner(size: 14, lineWidth: 2) }
                    Text(loading ? tr("Đang đọc…") : tr("Chưa có dữ liệu")).font(Theme.Font.caption).foregroundStyle(Theme.Text.tertiary)
                }.padding(.horizontal, 16).padding(.bottom, 16)
            }
            ForEach(Array(rows.enumerated()), id: \.element.id) { idx, r in
                HStack(spacing: 10) {
                    AppIconView(image: r.icon, fallback: r.symbol, size: 24)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(r.title).font(.vt(size: 12.5, weight: .medium)).foregroundStyle(Theme.Text.primary).lineLimit(1).truncationMode(.middle)
                        if let f = r.fraction { MeterBar(value: f, color: r.tint, height: 3) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Text(r.value).font(.vt(size: 12.5, weight: .semibold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(Theme.Text.primary).lineLimit(1).frame(minWidth: 64, alignment: .trailing).fixedSize(horizontal: true, vertical: false)
                    if let app = r.app, let onQuit, let onForceQuit {
                        Menu {
                            Button(tr("Thoát ứng dụng")) { onQuit(app) }
                            Button(tr("Buộc thoát"), role: .destructive) { onForceQuit(app) }
                        } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 15)).foregroundStyle(Theme.Text.tertiary) }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(tr("Thoát hoặc buộc thoát ứng dụng"))
                    } else if onQuit != nil {
                        Color.clear.frame(width: 20, height: 1)   // chừa chỗ nút ✕ để cột giá trị luôn thẳng hàng
                    }
                }
                .padding(.horizontal, 16).padding(.vertical, 8)
                if idx < rows.count - 1 { Divider().overlay(Theme.Border.subtle).padding(.leading, 16) }
            }
            Color.clear.frame(height: 6)
        }
    }
}

/// Thẻ một chỉ số: đầu thẻ (vòng đo · giá trị lớn · trạng thái · biểu đồ lịch sử) rồi danh sách mục liên quan ngay bên dưới.
struct MetricCard: View {
    let title: String
    let value: String
    let caption: String
    let fraction: Double
    var color: Color = Theme.Signal.base
    var symbol: String
    var status: (text: String, color: Color)? = nil
    var history: [Double] = []
    var listTitle: String = ""
    var rows: [MiniList.Row] = []
    var loading = false
    var onQuit: ((NSRunningApplication) -> Void)? = nil
    var onForceQuit: ((NSRunningApplication) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                ZStack {
                    Ring(segments: [.init(value: max(0.001, fraction), color: color), .init(value: max(0.0, 1 - fraction), color: .clear)], lineWidth: 6)
                    Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(color)
                }.frame(width: 50, height: 50)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Theme.Font.label).foregroundStyle(Theme.Text.secondary).textCase(.uppercase)
                    Text(value).font(.vt(size: 22, weight: .bold, design: .rounded)).monospacedDigit()
                        .foregroundStyle(Theme.Text.primary).lineLimit(1).minimumScaleFactor(0.7)
                    Text(caption).font(Theme.Font.caption).foregroundStyle(Theme.Text.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 8) {
                    if let status {
                        HStack(spacing: 5) {
                            Circle().fill(status.color).frame(width: 6, height: 6)
                            Text(status.text).font(Theme.Font.label).foregroundStyle(Theme.Text.primary).lineLimit(1)
                        }.padding(.horizontal, 9).padding(.vertical, 4).background(Capsule().fill(Color.white.opacity(0.10)))
                    }
                    if history.count > 1 { Sparkline(values: history, color: color).frame(width: 84, height: 22) }
                }
            }.padding(16)
            Divider().overlay(Theme.Border.subtle)
            if !listTitle.isEmpty {
                Text(listTitle).font(Theme.Font.label).foregroundStyle(Theme.Text.tertiary).textCase(.uppercase)
                    .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 2)
            }
            MiniList(title: listTitle, rows: rows, loading: loading, onQuit: onQuit, onForceQuit: onForceQuit, embedded: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).cardFlat()
        .accessibilityElement(children: .contain)
    }
}
