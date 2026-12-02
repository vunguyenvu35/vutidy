import SwiftUI
import CoreKit

/// Màn đầu dùng chung cho Space Lens, File lớn & cũ, File trùng lặp (theo bố cục CleanMyMac):
/// tiêu đề + mô tả + hai điểm nổi bật + dropdown chọn nơi quét ở bên trái, hình minh họa bên phải, nút Quét ở giữa đáy.
struct ScanIntro<Extra: View>: View {
    let page: Page
    let title: String
    let subtitle: String
    let features: [(symbol: String, title: String, text: String)]
    /// Đường dẫn thư mục sẽ quét.
    @Binding var root: String
    var onCancel: (() -> Void)? = nil
    var onScan: () -> Void
    @ViewBuilder var extra: () -> Extra
    @ViewState private var open = false

    private var scope: SpaceScope {
        let all = SpaceScopes.all()
        if let s = all.first(where: { $0.url.path == root }) { return s }
        let short = root.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        return SpaceScope(id: "custom", title: URL(fileURLWithPath: root).lastPathComponent, subtitle: short, symbol: "v.folder", url: URL(fileURLWithPath: root))
    }

    var body: some View {
        let sc = scope
        VStack(spacing: 22) {
            if let onCancel { HStack { Spacer(); Button(tr("Hủy"), action: onCancel).buttonStyle(SecondaryButtonStyle()) } }
            HStack(alignment: .center, spacing: 40) {
                VStack(alignment: .leading, spacing: 22) {
                    Text(title).font(.vt(size: 34, weight: .bold)).foregroundStyle(Theme.Text.primary)
                    Text(subtitle).font(.vt(size: 15)).foregroundStyle(Theme.Text.secondary).fixedSize(horizontal: false, vertical: true)
                    ForEach(Array(features.enumerated()), id: \.offset) { _, f in feature(f.symbol, f.title, f.text) }
                    extra()
                    Button { open.toggle() } label: {
                        HStack(spacing: 14) {
                            SolidIcon(symbol: sc.symbol, tint: page.palette.glow, size: 40)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(sc.title).font(.vt(size: 14.5, weight: .semibold)).foregroundStyle(Theme.Text.primary).lineLimit(1)
                                Text(sc.subtitle).font(Theme.Font.caption).foregroundStyle(Theme.Text.secondary).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.up.chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.Text.tertiary)
                        }
                        .padding(14).frame(maxWidth: 420, alignment: .leading).glassSurface(radius: 14, strong: false).contentShape(Rectangle())
                    }
                    .buttonStyle(PlainPointerStyle()).frame(maxWidth: 420).padding(.top, 6)
                    .popover(isPresented: $open, arrowEdge: .bottom) { list(selected: sc.url.path) }
                }
                .frame(maxWidth: 460, alignment: .leading)
                HeroArt(page: page, size: 200).frame(width: 260, height: 260)
            }
            .frame(maxWidth: .infinity)
            ScanButton(title: tr("Quét"), action: onScan)
        }
        .padding(.top, 10)
    }

    private func feature(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.system(size: 22, weight: .light)).foregroundStyle(Color.white.opacity(0.6)).frame(width: 36)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.vt(size: 15, weight: .semibold)).foregroundStyle(Theme.Text.primary)
                Text(text).font(Theme.Font.caption).foregroundStyle(Theme.Text.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func list(selected: String) -> some View {
        VStack(spacing: 2) {
            ForEach(SpaceScopes.all()) { s in
                Button { root = s.url.path; open = false } label: {
                    HStack(spacing: 12) {
                        SolidIcon(symbol: s.symbol, tint: page.palette.glow, size: 30)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(s.title).font(.vt(size: 13.5, weight: .semibold)).foregroundStyle(Theme.Text.primary).lineLimit(1)
                            Text(s.subtitle).font(Theme.Font.caption).foregroundStyle(Theme.Text.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        if s.url.path == selected { Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.Signal.base) }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
                    .background(s.url.path == selected ? Color.white.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 10))
                    .contentShape(Rectangle())
                }.buttonStyle(PlainPointerStyle())
            }
            Divider().overlay(Theme.Border.subtle).padding(.vertical, 4)
            Button {
                open = false
                DispatchQueue.main.async {
                    let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false
                    p.directoryURL = URL(fileURLWithPath: NSHomeDirectory())
                    if p.runModal() == .OK, let u = p.url { root = u.path }
                }
            } label: {
                HStack(spacing: 12) {
                    SolidIcon(symbol: "v.search", tint: Theme.Review.base, size: 30)
                    Text(tr("Chọn thư mục…")).font(.vt(size: 13.5, weight: .semibold)).foregroundStyle(Theme.Text.primary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(PlainPointerStyle())
        }
        .padding(8).frame(width: 380)
    }
}

extension ScanIntro where Extra == EmptyView {
    init(page: Page, title: String, subtitle: String, features: [(symbol: String, title: String, text: String)],
         root: Binding<String>, onCancel: (() -> Void)? = nil, onScan: @escaping () -> Void) {
        self.init(page: page, title: title, subtitle: subtitle, features: features, root: root, onCancel: onCancel, onScan: onScan) { EmptyView() }
    }
}
