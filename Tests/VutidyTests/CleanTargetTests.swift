import Testing
@testable import Modules

@Suite struct CleanTargetTests {
    /// Dev Junk hàng chục GB phải thắng vài trăm MB rác hệ thống, dù nhóm khác có phần cần xem lại lớn hơn.
    @Test func picksTheLargestSafeGroup() {
        let t = CleanTarget.best(["system-junk": .init(safe: 237_700_000), "dev-junk": .init(safe: 18_780_000_000, review: 1_950_000_000),
                                  "privacy": .init(safe: 928_200_000), "mail": .init(review: 40_000_000_000)])
        #expect(t == CleanTarget(moduleID: "dev-junk", bytes: 18_780_000_000, needsReview: false))
        #expect(CleanTarget.best(["dev-junk": .init(safe: 2_000_000_000), "trash": .init(safe: 9_000_000_000)])?.moduleID == "trash")
    }
    /// Mail và Ảnh chỉ có mục cần xem lại: vẫn phải hiện được khi không còn gì an toàn đáng dọn.
    @Test func fallsBackToReviewItems() {
        let t = CleanTarget.best(["system-junk": .init(safe: 237_700_000), "mail": .init(review: 5_000_000_000), "photos": .init(review: 2_000_000_000)])
        #expect(t == CleanTarget(moduleID: "mail", bytes: 5_000_000_000, needsReview: true))
    }
    @Test func ignoresGroupsBelowTheMinimum() {
        #expect(CleanTarget.best(["system-junk": .init(safe: 237_700_000, review: 999_999_999)]) == nil)
        #expect(CleanTarget.best(["dev-junk": .init(safe: 1_000_000_000)])?.moduleID == "dev-junk")
        #expect(CleanTarget.best([:]) == nil)
    }
}
