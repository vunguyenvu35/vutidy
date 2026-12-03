import AppKit
import Darwin

public struct HungApp: Identifiable, Sendable {
    public var id: Int32 { pid }
    public let pid: Int32
    public let name: String
    public let bundleID: String?
    public let bundleURL: URL?
}

public enum HungApps {
    private typealias MainConn = @convention(c) () -> Int32
    private typealias IsUnresponsive = @convention(c) (Int32, UnsafePointer<ProcessSerialNumber>) -> Bool
    private typealias GetPSN = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> Int32

    /// Các hàm này có trong CoreGraphics/SkyLight nhưng không có header công khai (Activity Monitor và Force Quit dùng cùng nguồn).
    /// Nếu một bản macOS nào đó bỏ chúng thì `isAvailable` là false và danh sách luôn rỗng — không bao giờ crash.
    private static let fns: (conn: MainConn, isHung: IsUnresponsive, psn: GetPSN)? = {
        let h = dlopen(nil, RTLD_NOW)
        guard let a = dlsym(h, "CGSMainConnectionID"), let b = dlsym(h, "CGSEventIsAppUnresponsive"), let c = dlsym(h, "GetProcessForPID") else { return nil }
        return (unsafeBitCast(a, to: MainConn.self), unsafeBitCast(b, to: IsUnresponsive.self), unsafeBitCast(c, to: GetPSN.self))
    }()

    public static var isAvailable: Bool { fns != nil }

    /// Ứng dụng giao diện đang không phản hồi (hiện "Not Responding" trong Activity Monitor).
    public static func list() -> [HungApp] {
        guard let f = fns else { return [] }
        let conn = f.conn()
        return NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy == .regular, !app.isTerminated, app.processIdentifier != getpid() else { return nil }
            var psn = ProcessSerialNumber()
            guard f.psn(app.processIdentifier, &psn) == 0, f.isHung(conn, &psn) else { return nil }
            return HungApp(pid: app.processIdentifier, name: app.localizedName ?? "pid \(app.processIdentifier)",
                           bundleID: app.bundleIdentifier, bundleURL: app.bundleURL)
        }
    }

    /// Buộc thoát (SIGKILL) — như Force Quit; app bị treo không thể thoát nhẹ nhàng.
    @discardableResult
    public static func forceQuit(_ app: HungApp) -> Bool {
        guard let r = NSRunningApplication(processIdentifier: app.pid) else { return true }
        return r.forceTerminate()
    }
}
