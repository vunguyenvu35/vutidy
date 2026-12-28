import Testing
import Foundation
@testable import Modules

@Suite struct CPUByAppTests {
    func proc(_ id: Int32, _ name: String, _ cpu: Double, owner: Int32) -> Optimization.Consumer {
        .init(id: id, name: name, cpu: cpu, rssBytes: 100, owner: owner)
    }

    /// Trình biên dịch chạy nhiều tiến trình ngắn dưới một công cụ dòng lệnh: phải thấy cả nhóm lẫn tên thủ phạm.
    @Test func groupsChildrenAndNamesTheBusiest() {
        let g = Optimization.group([
            proc(10, "claude", 2, owner: 10), proc(11, "rustc", 80, owner: 10), proc(12, "rustc", 70, owner: 10),
            proc(13, "node", 90, owner: 10), proc(20, "trustd", 0, owner: 20),
        ], ownerName: { $0 == 10 ? "claude" : nil }).sorted { $0.cpu > $1.cpu }
        #expect(g.map(\.name) == ["claude", "trustd"])
        #expect(g[0].cpu == 242)
        #expect(g[0].processCount == 4)
        #expect(g[0].topProcess == "rustc")
        #expect(g[1].topProcess == nil)
    }

    @Test func fallsBackToOwnersOwnProcessName() {
        let g = Optimization.group([proc(31, "child", 5, owner: 30), proc(30, "daemon", 1, owner: 30)], ownerName: { _ in nil })
        #expect(g.first?.name == "daemon")
    }

    @Test func tellsSystemProcessesFromUserTools() {
        #expect(Optimization.isSystemProcess(1))            // launchd
        #expect(!Optimization.isSystemProcess(getpid()))
    }

    @Test func uptimeCountsSleep() {
        #expect(SystemMonitor.uptime() >= ProcessInfo.processInfo.systemUptime - 2)
    }
}
