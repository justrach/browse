import SwiftUI

struct AgentPagesView: View {
    @ObservedObject private var tools = AgentTools.shared
    @State private var expanded = false

    var body: some View {
        let pages = tools.openPages
        if let latest = pages.first(where: { $0.id == tools.activePageID }) ?? pages.last {
            let site = SiteCard.site(latest.url)
            let sites = Set(pages.map { SiteCard.site($0.url) })
            let loading = pages.filter(\.loading).count
            VStack(alignment: .leading, spacing: 3) {
                Button { expanded.toggle() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "globe").font(.system(size: 11))
                        Text("Agent pages").fontWeight(.medium).fixedSize()
                        Text("\(pages.count)").monospacedDigit().fixedSize()
                        Spacer(minLength: 4)
                        Text(verbatim: site)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if sites.count > 1 {
                            Text("+\(sites.count - 1)").monospacedDigit().fixedSize()
                        }
                        Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.system(size: 8, weight: .semibold))
                    }
                    .frame(minHeight: 26)
                    .contentShape(Rectangle())
                }
                .help(sites.sorted().joined(separator: "\n"))
                .accessibilityLabel(expanded ? "Hide agent pages" : "Show agent pages")
                .accessibilityValue("\(pages.count) open, \(loading) loading. \(sites.sorted().joined(separator: ", "))")
                if expanded {
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(pages) { page in row(page) }
                        }
                    }
                    .frame(height: min(150, CGFloat(pages.count) * 44))
                }
            }
            .font(.system(size: 11.5))
            .foregroundStyle(Palette.muted)
            .buttonStyle(.plain)
            .animation(Motion.quick, value: expanded)
            .padding(.vertical, 3)
        }
    }

    private func row(_ page: AgentTools.OpenPage) -> some View {
        let site = SiteCard.site(page.url)
        let title = page.title.contains("://") || page.title.isEmpty ? site : page.title
        return Button { tools.inspectPage(page.id) } label: {
            HStack(spacing: 8) {
                if page.loading { Ring(size: 9) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title).foregroundStyle(Palette.ink).lineLimit(1)
                    if title != site {
                        Text(verbatim: site).font(.system(size: 10.5)).lineLimit(1).truncationMode(.middle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "arrow.up.right").font(.system(size: 9))
            }
            .frame(height: 42)
            .contentShape(Rectangle())
        }
        .help("Open \(site) in a tab")
        .accessibilityLabel(title == site ? title : "\(title), \(site)")
        .accessibilityValue(page.loading ? "Loading" : "")
        .accessibilityHint("Opens the page in a tab")
    }
}
