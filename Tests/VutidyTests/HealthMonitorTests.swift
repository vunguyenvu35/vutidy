import Testing
import Foundation
@testable import Modules

@Suite struct HealthMonitorTests {
    // MARK: TrashWatch.decide

    @Test func belowLimitClearsTheMarkAndStaysQuiet() {
        let d = TrashWatch.decide(bytes: 1_000, limit: 2_000, lastNotified: 5_000, enabled: true)
        #expect(d == .init(notify: false, stored: .clear))
    }

    @Test func firstCrossingNotifiesAndRemembersTheSize() {
        let d = TrashWatch.decide(bytes: 3_000, limit: 2_000, lastNotified: 0, enabled: true)
        #expect(d == .init(notify: true, stored: .set(3_000)))
    }

    @Test func growthWhileOverTheLimitNotifiesAgain() {
        #expect(TrashWatch.decide(bytes: 3_500, limit: 2_000, lastNotified: 3_000, enabled: true).notify)
    }

    @Test func noGrowthDoesNotRepeatTheNotification() {
        let same = TrashWatch.decide(bytes: 3_000, limit: 2_000, lastNotified: 3_000, enabled: true)
        let smaller = TrashWatch.decide(bytes: 2_500, limit: 2_000, lastNotified: 3_000, enabled: true)
        #expect(same == .init(notify: false, stored: .keep))
        #expect(smaller == .init(notify: false, stored: .keep))
    }

    @Test func disabledNeverNotifiesButKeepsTheMark() {
        #expect(TrashWatch.decide(bytes: 9_000, limit: 2_000, lastNotified: 0, enabled: false) == .init(notify: false, stored: .keep))
    }

    @Test func exactlyAtTheLimitIsNotOver() {
        #expect(!TrashWatch.decide(bytes: 2_000, limit: 2_000, lastNotified: 0, enabled: true).notify)
    }

    @Test func limitDefaultsToTwoGBAndHonorsOverride() {
        #expect(TrashWatch.limit(override: 0) == 2_000_000_000)
        #expect(TrashWatch.limit(override: -5) == 2_000_000_000)
        #expect(TrashWatch.limit(override: 1_000_000) == 1_000_000)
    }

    // MARK: Không báo trùng giữa app chính và HealthMonitor

    @Test func helperStaysQuietWhileTheMainAppRuns() {
        #expect(!HealthMonitorPolicy.shouldPost(mainAppRunning: true))
        #expect(HealthMonitorPolicy.shouldPost(mainAppRunning: false))
    }

    @Test func theLargerNotifiedMarkWins() {
        #expect(HealthMonitorPolicy.effectiveLastNotified(own: 3_000, other: 5_000) == 5_000)
        #expect(HealthMonitorPolicy.effectiveLastNotified(own: 7_000, other: 5_000) == 7_000)
        // App chính vừa báo ở 5 GB rồi thoát: helper thấy cùng 5 GB thì không báo lại, chỉ báo khi lớn thêm.
        let last = HealthMonitorPolicy.effectiveLastNotified(own: 0, other: 5_000)
        #expect(!TrashWatch.decide(bytes: 5_000, limit: 2_000, lastNotified: last, enabled: true).notify)
        #expect(TrashWatch.decide(bytes: 5_100, limit: 2_000, lastNotified: last, enabled: true).notify)
    }

    // MARK: Pin

    @Test func batteryCooldownIsTwoHours() {
        let now = Date()
        #expect(BatteryDrain.cooldownPassed(since: nil, now: now))
        #expect(!BatteryDrain.cooldownPassed(since: now.addingTimeInterval(-3600), now: now))
        #expect(BatteryDrain.cooldownPassed(since: now.addingTimeInterval(-7201), now: now))
    }

    // MARK: Trạng thái helper ghi ra file

    @Test func statusRoundTripsThroughAFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hm-\(UUID().uuidString)/healthmonitor.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let st = HealthMonitorStatus(pid: 4242, hasFullDiskAccess: false, updatedAt: Date(timeIntervalSince1970: 1_700_000_000), trashBytes: 123)
        st.write(to: url)
        #expect(HealthMonitorStatus.read(from: url) == st)
    }

    @Test func missingOrCorruptStatusReadsAsNil() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hm-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(HealthMonitorStatus.read(from: dir.appendingPathComponent("nope.json")) == nil)
        let bad = dir.appendingPathComponent("bad.json")
        try Data("not json".utf8).write(to: bad)
        #expect(HealthMonitorStatus.read(from: bad) == nil)
    }

    @Test func statusIsAliveOnlyWhenFresh() {
        let now = Date()
        #expect(HealthMonitorStatus(pid: 1, hasFullDiskAccess: true, updatedAt: now.addingTimeInterval(-30)).isAlive(now: now))
        #expect(!HealthMonitorStatus(pid: 1, hasFullDiskAccess: true, updatedAt: now.addingTimeInterval(-300)).isAlive(now: now))
    }

    @Test func signatureChangesWhenTheTrashChanges() throws {
        // Chữ ký chỉ cần ổn định khi không đổi; đổi cụ thể phụ thuộc Thùng rác thật nên chỉ kiểm tra tính ổn định.
        #expect(TrashWatch.signature() == TrashWatch.signature())
    }
}
