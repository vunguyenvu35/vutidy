import SwiftUI
import CoreKit
import ScanEngine
import AppKit
import UniformTypeIdentifiers

// MARK: - Bố cục bong bóng (circle packing bằng thư giãn lực đẩy)

struct Bubble: Identifiable {
    let node: DirNode
    var center: CGPoint
    var radius: CGFloat
    var id: String { node.id }
}

enum BubbleLayout {
    /// Diện tích bong bóng tỉ lệ với dung lượng. Các bong bóng giao nhau được đẩy tách ra; nếu không đủ chỗ thì thu nhỏ đều rồi thử lại.
    static func pack(_ nodes: [DirNode], in size: CGSize, maxBubbles: Int = 36) -> [Bubble] {
        guard size.width > 80, size.height > 80 else { return [] }
        var items = nodes.filter { $0.size > 0 }.sorted { $0.size > $1.size }
        if items.count > maxBubbles {
            let rest = items[maxBubbles...]
            let parent = rest.first?.url.deletingLastPathComponent() ?? URL(fileURLWithPath: "/")
            let agg = DirNode(url: parent.appendingPathComponent("…"), name: trf("…%@ mục khác", "\(rest.count)"),
                              size: rest.reduce(0) { $0 + $1.size }, isDir: false, isAggregate: true)
            items = Array(items[..<maxBubbles]) + [agg]
        }
        guard !items.isEmpty else { return [] }

        let total = Double(items.reduce(0) { $0 + $1.size })
        let area = Double(size.width * size.height) * 0.50
        var radii: [CGFloat] = items.map { max(12, CGFloat((area * Double($0.size) / total / Double.pi).squareRoot())) }
        let c = CGPoint(x: size.width / 2, y: size.height / 2)
        let gap: CGFloat = 5

        // Vị trí ban đầu: xoắn ốc hoa hướng dương, bong bóng lớn ở giữa.
        var pos: [CGPoint] = items.indices.map { i in
            let a = Double(i) * 2.399963
            let r = 38 * Double(i).squareRoot()
            return CGPoint(x: c.x + CGFloat(cos(a) * r), y: c.y + CGFloat(sin(a) * r) * 0.8)
        }

        func overlaps() -> Bool {
            for i in 0..<items.count { for j in (i + 1)..<items.count where hypot(pos[j].x - pos[i].x, pos[j].y - pos[i].y) < radii[i] + radii[j] + gap - 0.5 { return true } }
            return false
        }

        for _ in 0..<7 {
            for iter in 0..<420 {
                var moved = false
                for i in 0..<items.count {
                    for j in (i + 1)..<items.count {
                        let dx = pos[j].x - pos[i].x, dy = pos[j].y - pos[i].y
                        var d = hypot(dx, dy)
                        let minD = radii[i] + radii[j] + gap
                        if d < minD {
                            if d < 0.001 { d = 0.001 }
                            let push = (minD - d)
                            let ux = dx / d, uy = dy / d
                            let wi = radii[j] / (radii[i] + radii[j]), wj = radii[i] / (radii[i] + radii[j])   // bong bóng nhỏ bị đẩy nhiều hơn
                            pos[i].x -= ux * push * wi; pos[i].y -= uy * push * wi
                            pos[j].x += ux * push * wj; pos[j].y += uy * push * wj
                            moved = true
                        }
                    }
                }
                for i in 0..<items.count {   // trọng lực nhẹ về tâm + giữ trong khung
                    pos[i].x += (c.x - pos[i].x) * 0.012
                    pos[i].y += (c.y - pos[i].y) * 0.016
                    pos[i].x = min(max(pos[i].x, radii[i] + 3), size.width - radii[i] - 3)
                    pos[i].y = min(max(pos[i].y, radii[i] + 3), size.height - radii[i] - 3)
                }
                if !moved && iter > 40 { break }
            }
            if !overlaps() { break }
            radii = radii.map { max(9, $0 * 0.93) }
        }
        // Phóng đều cả cụm cho vừa khung (giữ nguyên tỉ lệ nên không bong bóng nào bị chồng lên nhau).
        var minX = CGFloat.greatestFiniteMagnitude, maxX = -CGFloat.greatestFiniteMagnitude
        var minY = CGFloat.greatestFiniteMagnitude, maxY = -CGFloat.greatestFiniteMagnitude
        for i in items.indices {
            minX = min(minX, pos[i].x - radii[i]); maxX = max(maxX, pos[i].x + radii[i])
            minY = min(minY, pos[i].y - radii[i]); maxY = max(maxY, pos[i].y + radii[i])
        }
        let margin: CGFloat = 14
        let scale = min(2.4, min((size.width - 2 * margin) / max(1, maxX - minX), (size.height - 2 * margin) / max(1, maxY - minY)))
        let mid = CGPoint(x: (minX + maxX) / 2, y: (minY + maxY) / 2)
        return items.indices.map { i in
            Bubble(node: items[i],
                   center: CGPoint(x: c.x + (pos[i].x - mid.x) * scale, y: c.y + (pos[i].y - mid.y) * scale),
                   radius: radii[i] * scale)
        }
    }
}

final class BubbleCache {
    private var key = ""
    private var value: [Bubble] = []
    func get(_ nodes: [DirNode], _ size: CGSize) -> [Bubble] {
        let k = "\(nodes.map(\.id).joined(separator: "|").hashValue)-\(Int(size.width))x\(Int(size.height))"
        if k != key { value = BubbleLayout.pack(nodes, in: size); key = k }
        return value
    }
}

// MARK: - Màu theo dung lượng · vòng viền theo trạng thái

enum BubbleColor {
    /// 0 (nhỏ) → 1 (lớn nhất): xanh ngọc → xanh dương → tím → hồng → cam.
    static func heat(_ t: Double) -> Color {
        let stops: [(Double, Color)] = [(0, Theme.teal), (0.30, Color(hex: 0x5AA9FF)), (0.55, Color(hex: 0x9B7BFF)), (0.78, Color(hex: 0xFF6FA5)), (1, Color(hex: 0xFF9F5A))]
        let x = min(max(t, 0), 1)
        for i in 1..<stops.count where x <= stops[i].0 {
            let (a, ca) = stops[i - 1], (b, cb) = stops[i]
            return ca.mixed(with: cb, (x - a) / (b - a))
        }
        return stops.last!.1
    }
}

enum BubbleStatus {
    case cleanable, review, normal
    var color: Color {
        switch self { case .cleanable: return Color(hex: 0x4DEBA4); case .review: return Theme.Review.base; case .normal: return .clear }
    }
    var label: String { self == .cleanable ? tr("Có thể dọn") : (self == .review ? tr("Cần xem lại") : "") }

    static func of(_ n: DirNode) -> BubbleStatus {
        let p = n.url.path.lowercased()
        let clean = ["/caches", "/.cache", "/node_modules", "/deriveddata", "/.npm", "/__pycache__", "/.gradle/caches", "/cocoapods", "/.trash", "/logs"]
        if clean.contains(where: { p.contains($0) }) { return .cleanable }
        let review = ["/downloads", "/docker", ".ollama", "/movies", "/virtualbox", "/coresimulator", "/backups", "/xcode/archives", "/.huggingface"]
        if review.contains(where: { p.contains($0) }) { return .review }
        return .normal
    }
}

// MARK: - Biểu đồ bong bóng

struct BubbleChart: View {
    let nodes: [DirNode]
    @Binding var selection: DirNode?
    var onOpen: (DirNode) -> Void
    /// Hover chia sẻ với danh sách bên cạnh (chế độ Chia đôi); nil = chỉ hover nội bộ.
    var linkedHover: Binding<String?>? = nil
    @ViewState private var localHover: String?
    @ViewState private var cache = BubbleCache()
    private var hovered: String? {
        get { linkedHover?.wrappedValue ?? localHover }
        nonmutating set { if let l = linkedHover { l.wrappedValue = newValue } else { localHover = newValue } }
    }

    var body: some View {
        GeometryReader { g in
            let bubbles = cache.get(nodes, g.size)
            let maxSize = Double(bubbles.map { $0.node.size }.max() ?? 1)
            ZStack {
                ForEach(bubbles) { b in bubbleView(b, maxSize: maxSize) }
            }
            .frame(width: g.size.width, height: g.size.height)
            .animation(.easeInOut(duration: 0.35), value: bubbles.map(\.id))
        }
    }

    @ViewBuilder
    func bubbleView(_ b: Bubble, maxSize: Double) -> some View {
        let r = b.radius
        let pal = Page.spaceLens.palette
        let color = pal.glow
        let status = b.node.isAggregate ? BubbleStatus.normal : BubbleStatus.of(b.node)
        let isHover = hovered == b.id
        let dim = hovered != nil && !isHover
        let selected = selection?.id == b.id

        ZStack {
            // Thân bóng kính mờ một tông màu (theo bảng màu trang Space Lens), sáng dần về góc trên trái. Không còn thang màu theo dung lượng:
            // kích thước đã nói lên dung lượng, màu chỉ dành cho trạng thái (vòng chấm) và lựa chọn (vòng hồng).
            Circle().fill(LinearGradient(colors: [Color.white.opacity(0.24), pal.glow.opacity(0.26), pal.mid.opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing))
            Circle().fill(RadialGradient(colors: [Color.white.opacity(0.16), .clear], center: UnitPoint(x: 0.30, y: 0.20), startRadius: 0, endRadius: r * 0.95))
            Circle().strokeBorder(LinearGradient(colors: [Color.white.opacity(0.50), Color.white.opacity(0.10)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1.2)
            if selected {
                Circle().strokeBorder(Theme.selectionRing, lineWidth: 3).padding(-5).shadow(color: Theme.selectionRing.opacity(0.65), radius: 8)
            }
            bubbleContent(b, r: r)
        }
        .frame(width: r * 2, height: r * 2)
        // QUAN TRỌNG: hover/bấm phải gắn vào hình tròn TRƯỚC `.position` — `.position` làm view giãn bằng cả khung,
        // nếu gắn sau thì vùng hover của mọi bong bóng là toàn bộ biểu đồ.
        .contentShape(Circle())
        .onHover { inside in hovered = inside ? b.id : (hovered == b.id ? nil : hovered) }
        .onTapGesture(count: 2) { onOpen(b.node) }
        .onTapGesture { selection = b.node }
        .pointerCursor()
        .scaleEffect(isHover ? 1.12 : 1)
        .opacity(dim ? 0.30 : 1)
        .shadow(color: color.opacity(isHover ? 0.85 : 0.30), radius: isHover ? 26 : 8, y: isHover ? 8 : 3)
        .overlay(alignment: .top) {
            if isHover {
                VStack(spacing: 2) {
                    Text(b.node.name).font(.vt(size: 12.5, weight: .semibold)).lineLimit(1)
                    HStack(spacing: 6) {
                        Text(ByteFormat.string(b.node.size)).font(.vt(size: 12, weight: .medium)).monospacedDigit()
                        if status != .normal { Text("· " + status.label).font(.vt(size: 11)).foregroundStyle(status.color) }
                    }
                }
                .foregroundStyle(.white).padding(.horizontal, 12).padding(.vertical, 7)
                .background(.ultraThinMaterial, in: Capsule()).overlay(Capsule().strokeBorder(Color.white.opacity(0.25)))
                .fixedSize().offset(y: -(r * 0.12) - 44).allowsHitTesting(false)
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.75), value: hovered)
        .position(b.center)
        .zIndex(isHover ? 20 : (selected ? 10 : 0))
        .accessibilityLabel("\(b.node.name), \(ByteFormat.string(b.node.size))")
    }
}

extension BubbleChart {
    /// Nội dung trong bong bóng theo cỡ: đủ rộng → biểu tượng + tên (cắt giữa) + dung lượng; vừa → chỉ biểu tượng; rất nhỏ → để trống (rê chuột xem chi tiết).
    @ViewBuilder func bubbleContent(_ b: Bubble, r: CGFloat) -> some View {
        if r >= 30 {
            VStack(spacing: max(1, r * 0.03)) {
                BubbleIconView(node: b.node, size: min(64, max(16, r * 0.52)))
                Text(b.node.name).font(.system(size: min(13, max(8.5, r * 0.15)), weight: .semibold))
                    .lineLimit(1).truncationMode(.middle)
                Text(ByteFormat.string(b.node.size)).font(.system(size: min(12, max(8, r * 0.13)), weight: .medium)).monospacedDigit()
                    .opacity(0.85).lineLimit(1)
            }
            .frame(width: r * 1.62)
            .foregroundStyle(.white).shadow(color: .black.opacity(0.30), radius: 2, y: 1)
        } else if r >= 15 {
            BubbleIconView(node: b.node, size: r * 1.05)
        }
    }
}

/// Biểu tượng của một mục: thư mục → biểu tượng thư mục; file → biểu tượng theo đuôi file; .app → biểu tượng thật của app; mục gộp → quả cầu nhỏ.
struct BubbleIconView: View {
    let node: DirNode
    let size: CGFloat
    var body: some View {
        if node.isAggregate {
            Circle().fill(RadialGradient(colors: [Color.white.opacity(0.75), Page.spaceLens.palette.glow.opacity(0.85), Page.spaceLens.palette.mid], center: UnitPoint(x: 0.35, y: 0.3), startRadius: 0, endRadius: size * 0.55))
                .frame(width: size * 0.62, height: size * 0.62).frame(width: size, height: size)
        } else {
            Image(nsImage: BubbleIcons.icon(for: node)).resizable().interpolation(.high).scaledToFit().frame(width: size, height: size)
        }
    }
}

enum BubbleIcons {
    private static let cache = NSCache<NSString, NSImage>()
    static func icon(for n: DirNode) -> NSImage {
        let ext = n.url.pathExtension.lowercased()
        // .app lấy biểu tượng riêng của từng app; còn lại dùng biểu tượng theo loại (rẻ, dùng chung giữa các mục cùng loại).
        let key: String = ext == "app" ? n.url.path : (n.isDir ? "·folder" : "·" + ext)
        if let hit = cache.object(forKey: key as NSString) { return hit }
        let img: NSImage
        if ext == "app" { img = NSWorkspace.shared.icon(forFile: n.url.path) }
        else if n.isDir { img = NSWorkspace.shared.icon(for: .folder) }
        else { img = NSWorkspace.shared.icon(for: UTType(filenameExtension: ext) ?? .data) }
        cache.setObject(img, forKey: key as NSString)
        return img
    }
}

