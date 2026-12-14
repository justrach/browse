import AppKit
import SwiftUI

private enum CycleMetrics {
    static let thumbnail: CGFloat = 132
    static let cardPadding: CGFloat = 6
    static let spacing: CGFloat = 10
    static let inset: CGFloat = 16
    static let margin: CGFloat = 16
    static let stride = thumbnail + 2 * cardPadding + spacing

    static func visibleRange(width: CGFloat, count: Int, selected: Int) -> Range<Int> {
        let room = max(0, width - 2 * (margin + inset))
        // Browser primes seven previews around the selection. A smaller strip
        // always stays within that window, including at either end of the list.
        let capacity = max(1, min(7, Int((room + spacing) / stride)))
        let start = max(0, min(selected - capacity / 2, count - capacity))
        return start..<min(count, start + capacity)
    }
}

/// Visual `⌃Tab` / `⌃⇧Tab` most-recently-used tab switcher with live cached
/// page previews (holding Control cycles cards; releasing Control jumps).
struct TabCycleHUD: View {
    let tabs: [Tab]
    let selectedID: Tab.ID?
    let onSelect: (Tab) -> Void

    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        GeometryReader { proxy in
            panel(width: proxy.size.width)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .transition(.opacity)
    }

    private func panel(width: CGFloat) -> some View {
        let dark = scheme == .dark
        let selectedIndex = tabs.firstIndex { $0.id == selectedID } ?? 0
        let chosen = tabs.indices.contains(selectedIndex) ? tabs[selectedIndex] : nil
        let shown = CycleMetrics.visibleRange(width: width, count: tabs.count, selected: selectedIndex)
        let hiddenBefore = shown.lowerBound
        let hiddenAfter = tabs.count - shown.upperBound
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        return VStack(spacing: 10) {
            HStack(spacing: CycleMetrics.spacing) {
                ForEach(tabs[shown]) { tab in
                    card(for: tab, active: tab.id == chosen?.id, dark: dark)
                }
            }
            // Keep overflow counts out of the strip so the previews stay put
            // when a count appears or changes digit width.
            if let chosen {
                footer(for: chosen)
                    .padding(.horizontal, shown.count < tabs.count ? 56 : 0)
                    .frame(width: CGFloat(shown.count) * CycleMetrics.stride - CycleMetrics.spacing)
                    .overlay(alignment: .leading) {
                        if hiddenBefore > 0 { overflowBadge("‹ \(hiddenBefore)") }
                    }
                    .overlay(alignment: .trailing) {
                        if hiddenAfter > 0 { overflowBadge("\(hiddenAfter) ›") }
                    }
            }
        }
        .padding(.horizontal, CycleMetrics.inset)
        .padding(.vertical, 14)
        .background(Palette.ground, in: shape)
        .overlay(shape.strokeBorder(contrast == .increased ? Palette.muted : Palette.hairline, lineWidth: 1))
        .shadow(color: .black.opacity(dark ? 0.50 : 0.18), radius: 28, y: 12)
    }

    private func overflowBadge(_ label: String) -> some View {
        Text(label)
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(Palette.muted)
            .padding(.horizontal, 4)
    }

    private func card(for tab: Tab, active: Bool, dark: Bool) -> some View {
        let cardFill: Color = active ? Palette.accent.opacity(dark ? 0.16 : 0.10) : .clear

        return Button { onSelect(tab) } label: {
            VStack(alignment: .leading, spacing: 6) {
                TabCycleThumbnail(
                    tab: tab,
                    slot: TabPreviewCache.shared.slot(for: tab),
                    active: active
                )
                titleRow(for: tab, active: active)
            }
            .padding(CycleMetrics.cardPadding)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(cardFill)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: [tab.label, tab.address?.host(), tab.asleep ? "Asleep" : nil]
            .compactMap { $0 }.joined(separator: ", ")))
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func titleRow(for tab: Tab, active: Bool) -> some View {
        HStack(spacing: 5) {
            Mark(icon: tab.icon, letter: tab.monogram, size: 12, dim: tab.asleep)
            Text(tab.label)
                .font(.system(size: 11, weight: active ? .semibold : .medium))
                .foregroundStyle(active ? Palette.ink : Palette.muted)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(width: CycleMetrics.thumbnail, alignment: .leading)
    }

    private func footer(for chosen: Tab) -> some View {
        HStack(spacing: 6) {
            Mark(icon: chosen.icon, letter: chosen.monogram, size: 13, dim: chosen.asleep)
            Text(chosen.label)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
            if let host = chosen.address?.host()?.replacingOccurrences(of: "www.", with: "") {
                Text("· \(host)")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
            }
            if chosen.asleep {
                Text("· Asleep")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.muted)
                    .fixedSize()
            }
        }
        .padding(.top, 2)
    }
}

private struct TabCycleThumbnail: View {
    @ObservedObject var tab: Tab
    @ObservedObject var slot: TabPreviewCache.Slot
    let active: Bool

    var body: some View {
        let strokeColor = active ? Palette.accent : Palette.hairline
        let _ = slot.revision
        let preview = TabPreviewCache.shared.displayImage(for: tab, slot: slot)

        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Palette.wash)
            if let pic = preview {
                Image(nsImage: pic)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                placeholderContent(for: tab)
            }
        }
        .frame(width: CycleMetrics.thumbnail, height: 84)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(alignment: .topTrailing) {
            if tab.asleep {
                sleepBadge
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(strokeColor, lineWidth: active ? 2 : 0.75)
        )
    }

    private func placeholderContent(for tab: Tab) -> some View {
        VStack(spacing: 6) {
            Mark(icon: tab.icon, letter: tab.monogram, size: 22)
            if let host = tab.address?.host()?.replacingOccurrences(of: "www.", with: "") {
                Text(host)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
            }
        }
        .padding(8)
    }

    private var sleepBadge: some View {
        Image(systemName: "moon.zzz")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(Palette.ink)
            .padding(4)
            .background(Palette.ground.opacity(0.92), in: Circle())
            .padding(5)
    }
}
