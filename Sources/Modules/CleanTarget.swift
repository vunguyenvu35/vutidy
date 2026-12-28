import Foundation

/// Nhóm rác đáng dọn nhất, để nút ở popover hiện đúng thứ cần làm và mở đúng trang.
public struct CleanTarget: Sendable, Equatable {
    public struct Size: Sendable {
        public var safe: Int64, review: Int64
        public init(safe: Int64 = 0, review: Int64 = 0) { self.safe = safe; self.review = review }
    }
    public let moduleID: String
    public let bytes: Int64
    /// true: phần này cần người dùng xem lại trước khi xóa (ví dụ file đính kèm Mail).
    public let needsReview: Bool

    /// So sánh mọi nhóm: nhóm có phần AN TOÀN lớn nhất và đạt ngưỡng được chọn. Không nhóm nào đạt thì mới xét tới phần cần xem lại.
    public static func best(_ sizes: [String: Size], minimum: Int64 = RecommendationThresholds().junkBytes) -> CleanTarget? {
        func largest(_ key: KeyPath<Size, Int64>, review: Bool) -> CleanTarget? {
            sizes.map { CleanTarget(moduleID: $0.key, bytes: $0.value[keyPath: key], needsReview: review) }
                .filter { $0.bytes >= minimum }.max { ($0.bytes, $1.moduleID) < ($1.bytes, $0.moduleID) }
        }
        return largest(\.safe, review: false) ?? largest(\.review, review: true)
    }
}
