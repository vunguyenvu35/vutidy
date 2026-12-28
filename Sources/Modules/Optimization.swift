import Foundation
import Darwin
import CoreKit

public struct LaunchItem: Identifiable, Sendable, Hashable {
    public var id: String { plist.path }
    public let label: String
    public let plist: URL
    public let scope: Scope
    public let program: String?
    public var loaded: Bool
    public var disabled: Bool
    public var vendor: String = ""
    public var vendorKey: String = ""
    public enum Scope: String, Sendable { case userAgent = "User Agent", systemAgent = "System Agent", daemon = "Daemon" }
    public var requiresAdmin: Bool { scope != .userAgent }
}

public enum Optimization {
    /// `ps` báo %CPU theo từng nhân (tối đa 100 × số nhân). Đổi về thang 0–100% của cả máy để khớp mức "Tải CPU".
    public static func machinePercent(_ perCore: Double) -> Double {
        min(100, perCore / Double(max(1, ProcessInfo.processInfo.activeProcessorCount)))
    }
    static let dirs: [(String, LaunchItem.Scope)] = [
        ("~/Library/LaunchAgents", .userAgent), ("/Library/LaunchAgents", .systemAgent), ("/Library/LaunchDaemons", .daemon),
    ]

    public static func launchItems() async -> [LaunchItem] {
        let list = await ProcessRunner.run(["launchctl", "list"])
        let loadedLabels = Set(list.stdout.split(separator: "\n").compactMap { $0.split(separator: "\t").last.map(String.init) })
        let uid = getuid()
        let disabledOut = await ProcessRunner.run(["launchctl", "print-disabled", "gui/\(uid)"]).stdout
        var out: [LaunchItem] = []
        for (d, scope) in dirs {
            let dir = URL(fileURLWithPath: expandTilde(d))
            for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] where f.pathExtension == "plist" {
                guard let data = try? Data(contentsOf: f),
                      let plist = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any] else { continue }
                let label = (plist["Label"] as? String) ?? f.deletingPathExtension().lastPathComponent
                let program = (plist["Program"] as? String) ?? (plist["ProgramArguments"] as? [String])?.first
                let isDisabled = disabledOut.contains("\"\(label)\" => disabled")
                var item = LaunchItem(label: label, plist: f, scope: scope, program: program,
                                      loaded: loadedLabels.contains(label), disabled: isDisabled)
                let v = vendor(label: label, program: program)
                item.vendor = v.name; item.vendorKey = v.key
                out.append(item)
            }
        }
        return out.sorted { $0.label < $1.label }
    }

    /// Nhà sản xuất của một mục khởi động: ưu tiên chữ ký của app chứa chương trình, không có thì suy ra từ label (reverse-DNS).
    static func vendor(label: String, program: String?) -> (name: String, key: String) {
        if label.hasPrefix("com.apple.") { return ("Apple", "apple") }
        if let program, let app = appBundle(containing: program), let bid = Bundle(url: app)?.bundleIdentifier {
            return Vendor.resolve(appURL: app, bundleID: bid)
        }
        let n = Vendor.fromBundleID(label)
        return n.isEmpty ? (tr("Khác"), "") : (n, Vendor.norm(n))
    }

    static func appBundle(containing path: String) -> URL? {
        var acc = ""
        for comp in path.split(separator: "/") {
            acc += "/" + comp
            if comp.hasSuffix(".app") { return URL(fileURLWithPath: acc) }
        }
        return nil
    }

    /// Tắt (không xóa): bootout + disable. Chỉ hỗ trợ agent của user ở chế độ không cần admin.
    public static func disable(_ item: LaunchItem) async -> ProcessResult {
        let uid = getuid()
        if item.requiresAdmin {
            let domain = item.scope == .daemon ? "system" : "gui/\(uid)"
            return await ProcessRunner.runPrivileged(shell: "launchctl bootout \(domain) '\(item.plist.path)'; launchctl disable \(domain)/\(item.label)")
        }
        _ = await ProcessRunner.run(["launchctl", "bootout", "gui/\(uid)", item.plist.path])
        return await ProcessRunner.run(["launchctl", "disable", "gui/\(uid)/\(item.label)"])
    }

    public static func enable(_ item: LaunchItem) async -> ProcessResult {
        let uid = getuid()
        _ = await ProcessRunner.run(["launchctl", "enable", "gui/\(uid)/\(item.label)"])
        return await ProcessRunner.run(["launchctl", "bootstrap", "gui/\(uid)", item.plist.path])
    }

    /// `rssBytes` là footprint thật (gồm cả phần bị nén/swap) khi đọc được, nếu không thì RSS.
    /// `owner` là tiến trình chịu trách nhiệm (cách Activity Monitor gán máy ảo/helper về đúng app).
    public struct Consumer: Identifiable, Sendable { public let id: Int32; public let name: String; public let cpu: Double; public let rssBytes: Int64; public var owner: Int32 = 0 }

    /// Top tiến trình theo CPU.
    public static func heavyConsumers(limit: Int = 10) async -> [Consumer] {
        let r = await ProcessRunner.run(["ps", "-Aceo", "pid=,ppid=,pcpu=,rss=,comm=", "-r"])
        return Array(parse(r.stdout).prefix(limit))
    }

    /// Đọc đầu ra `ps -Aceo pid=,ppid=,pcpu=,rss=,comm=`, bỏ các tiến trình con trực tiếp của chính Vutidy
    /// (chủ yếu là lệnh `ps`/công cụ phụ do Vutidy tự chạy để đo): chúng không phải thứ người dùng cần xử lý
    /// và làm Vutidy tự "ngốn CPU" mỗi lần làm mới.
    static func parse(_ out: String, footprints: Bool = false) -> [Consumer] {
        let me = getpid()
        return out.split(separator: "\n").compactMap { line in
            let p = line.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
            guard p.count == 5, let pid = Int32(p[0]), let ppid = Int32(p[1]), let cpu = Double(p[2]), let rss = Int64(p[3]) else { return nil }
            if ppid == me { return nil }
            return Consumer(id: pid, name: String(p[4]), cpu: cpu, rssBytes: footprints ? (footprint(of: pid) ?? rss * 1024) : rss * 1024,
                            owner: footprints ? (responsiblePID(of: pid) ?? pid) : 0)
        }
    }

    public static func footprint(of pid: Int32) -> Int64? {
        var ri = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &ri) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return ok == 0 ? Int64(ri.ri_phys_footprint) : nil
    }

    /// Tiến trình "chịu trách nhiệm" cho `pid` (ví dụ Docker VM → com.docker.backend). API riêng của macOS, có thể vắng.
    public static func responsiblePID(of pid: Int32) -> Int32? {
        typealias Fn = @convention(c) (pid_t) -> pid_t
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return nil }
        let r = unsafeBitCast(sym, to: Fn.self)(pid)
        return r > 0 ? r : nil
    }

    public static func parentPID(of pid: Int32) -> Int32? {
        var info = proc_bsdinfo()
        let n = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
        return n > 0 ? Int32(info.pbi_ppid) : nil
    }

    /// Tiến trình là thành phần của macOS (WindowServer, daemon…), không phải công cụ người dùng chạy.
    public static func isSystemProcess(_ pid: Int32) -> Bool {
        var buf = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(pid, &buf, UInt32(buf.count)) > 0 else { return false }
        let path = String(cString: buf)
        return ["/System/", "/usr/libexec/", "/usr/sbin/", "/sbin/"].contains { path.hasPrefix($0) }
    }

    static func processName(_ pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: 256)
        return proc_name(pid, &buf, 255) > 0 ? String(cString: buf) : nil
    }

    static func allProcesses() async -> [Consumer] {
        let r = await ProcessRunner.run(["ps", "-Aceo", "pid=,ppid=,pcpu=,rss=,comm="])
        return parse(r.stdout, footprints: true)
    }

    /// Top tiến trình theo RAM (footprint), giảm dần.
    public static func memoryConsumers(limit: Int = 40) async -> [Consumer] {
        Array(await allProcesses().sorted { $0.rssBytes > $1.rssBytes }.prefix(limit))
    }

    public struct AppMemory: Identifiable, Sendable {
        public let id: Int32            // pid của app/tiến trình chịu trách nhiệm
        public let name: String
        public let footprint: Int64
        public let cpu: Double
        public let processCount: Int
        /// Tên tiến trình trong nhóm đang dùng CPU nhiều nhất (ví dụ `rustc` do `claude` chạy), cộng dồn theo tên.
        public var topProcess: String? = nil
    }

    /// Gộp theo app chịu trách nhiệm: helper của Chrome, VM của Docker/Claude… được tính vào đúng app chủ.
    public static func memoryByApp(limit: Int = 30) async -> [AppMemory] {
        group(await allProcesses(), ownerName: processName).sorted { $0.footprint > $1.footprint }.prefix(limit).map { $0 }
    }

    static func group(_ all: [Consumer], ownerName: (Int32) -> String?) -> [AppMemory] {
        Dictionary(grouping: all, by: \.owner).map { owner, ps in
            let byName = Dictionary(grouping: ps, by: \.name).mapValues { $0.reduce(0) { $0 + $1.cpu } }
            let top = byName.max { ($0.value, $1.key) < ($1.value, $0.key) }
            return AppMemory(id: owner, name: ownerName(owner) ?? ps.first { $0.id == owner }?.name ?? ps[0].name,
                             footprint: ps.reduce(0) { $0 + $1.rssBytes }, cpu: ps.reduce(0) { $0 + $1.cpu }, processCount: ps.count,
                             topProcess: top.flatMap { $0.value > 0 ? $0.key : nil })
        }
    }

    /// Gộp theo app chịu trách nhiệm, xếp theo CPU giảm dần (helper của Brave/Chrome… tính vào app chủ).
    public static func cpuByApp(limit: Int = 30) async -> [AppMemory] {
        await memoryByApp(limit: .max).sorted { $0.cpu > $1.cpu }.prefix(limit).map { $0 }
    }

    /// Xóa cache file inactive của macOS (cần quyền admin). Hiệu quả ngắn hạn; macOS tự nạp lại cache khi cần.
    public static func purgeMemory() async -> ProcessResult {
        await ProcessRunner.runPrivileged(shell: "/usr/sbin/purge")
    }
}

extension Optimization {
    /// Tắt một launch item chỉ từ đường dẫn plist và label (dùng cho kết quả quét malware).
    public static func disableLaunchItem(plistPath: String, label: String) async -> ProcessResult {
        let scope: LaunchItem.Scope = plistPath.hasPrefix("/Library/LaunchDaemons") ? .daemon
            : (plistPath.hasPrefix("/Library/LaunchAgents") ? .systemAgent : .userAgent)
        let item = LaunchItem(label: label, plist: URL(fileURLWithPath: plistPath), scope: scope, program: nil, loaded: true, disabled: false)
        return await disable(item)
    }
}

// MARK: - Tiến trình chạy qua Rosetta (Intel)

public struct IntelGroup: Identifiable, Sendable {
    public var id: String { key }
    public let key: String            // đường dẫn .app, hoặc đường dẫn file thực thi nếu không thuộc app nào
    public let name: String
    public let appURL: URL?
    public var pids: [Int32]
    public var rssBytes: Int64
    /// Kiến trúc có trong app (nil nếu không đọc được / không phải app): có arm64 nghĩa là app đã có bản native,
    /// chỉ đang bị mở bằng Rosetta; không có nghĩa là cần bản cập nhật từ nhà phát hành.
    public var hasNative: Bool?
    public var processCount: Int { pids.count }
}

extension Optimization {
    /// Máy dùng chip Apple Silicon (Rosetta chỉ có ý nghĩa ở đây).
    public static var isAppleSilicon: Bool {
        var v: Int32 = 0; var size = MemoryLayout<Int32>.size
        return sysctlbyname("hw.optional.arm64", &v, &size, nil, 0) == 0 && v == 1
    }

    /// Các app/tiến trình đang chạy qua Rosetta, nhóm theo app, nặng RAM trước.
    /// Dựa vào cờ P_TRANSLATED (0x20000) của tiến trình — đúng thứ Activity Monitor hiển thị ở cột "Kind".
    /// Bỏ qua thành phần hệ thống (/System, /usr, /bin…) vì người dùng không xử lý được.
    public static func rosettaGroups() async -> [IntelGroup] {
        let out = await ProcessRunner.run(["ps", "-axo", "pid=,flags=,rss=,comm="]).stdout
        let me = getpid()
        let systemPrefixes = ["/System/", "/usr/", "/bin/", "/sbin/", "/Library/Apple/", "/private/var/db/"]
        var groups: [String: IntelGroup] = [:]
        for line in out.split(separator: "\n") {
            let p = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard p.count == 4, let pid = Int32(p[0]), let flags = UInt32(p[1], radix: 16), flags & 0x20000 != 0,
                  let rssKB = Int64(p[2]), pid != me else { continue }
            let comm = String(p[3])
            if systemPrefixes.contains(where: { comm.hasPrefix($0) }) { continue }
            if (comm as NSString).lastPathComponent == "ps" { continue }
            let app = appBundle(containing: comm)
            let key = app?.path ?? comm
            if var g = groups[key] {
                g.pids.append(pid); g.rssBytes += rssKB * 1024; groups[key] = g
            } else {
                let name = app.map { FileManager.default.displayName(atPath: $0.path) } ?? (comm as NSString).lastPathComponent
                var native: Bool? = nil
                if let app, let archs = Bundle(url: app)?.executableArchitectures?.map(\.intValue) {
                    native = archs.contains(0x0100000c)   // NSBundleExecutableArchitectureARM64
                }
                groups[key] = IntelGroup(key: key, name: name, appURL: app, pids: [pid], rssBytes: rssKB * 1024, hasNative: native)
            }
        }
        return groups.values.sorted { $0.rssBytes > $1.rssBytes }
    }
}
