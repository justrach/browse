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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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

        return VStack(spacing: 12) {
            if let chosen {
                CycleDestination(tab: chosen, position: selectedIndex + 1, count: tabs.count)
            }
            HStack(spacing: CycleMetrics.spacing) {
                ForEach(tabs[shown]) { tab in
                    card(for: tab, active: tab.id == chosen?.id, dark: dark)
                }
            }
            // The window moves through the list without displacing a card
            // when more previews become available on either side.
            .overlay(alignment: .leading) {
                if hiddenBefore > 0 { continuation("chevron.left").offset(x: -CycleMetrics.inset) }
            }
            .overlay(alignment: .trailing) {
                if hiddenAfter > 0 { continuation("chevron.right").offset(x: CycleMetrics.inset) }
            }
            hints
        }
        .frame(width: CGFloat(max(1, shown.count)) * CycleMetrics.stride - CycleMetrics.spacing)
        .padding(.horizontal, CycleMetrics.inset)
        .padding(.vertical, 14)
        .background(Palette.ground, in: shape)
        .overlay(shape.strokeBorder(contrast == .increased ? Palette.muted : Palette.hairline, lineWidth: 1))
        .shadow(color: .black.opacity(dark ? 0.50 : 0.18), radius: 28, y: 12)
    }

    private func continuation(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(Palette.muted)
            .frame(width: CycleMetrics.inset)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }

    private var hints: some View {
        HStack(spacing: 10) {
            Text("Release Control to switch")
                .foregroundStyle(Palette.ink.opacity(0.8))
                .fixedSize()
            Spacer(minLength: 0)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    hint("Tab", "Next")
                    hint("⇧Tab", "Previous")
                    hint("Esc", "Cancel")
                }
                HStack(spacing: 10) {
                    hint("Tab", "Next")
                    hint("Esc", "Cancel")
                }
                hint("Esc", "Cancel")
            }
        }
        .font(.system(size: 11.5))
    }

    private func hint(_ keys: String, _ action: String) -> some View {
        HStack(spacing: 4) {
            ShortcutBadge(keys: keys)
            Text(action).foregroundStyle(Palette.muted)
        }
        .fixedSize()
    }

    private func card(for tab: Tab, active: Bool, dark: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)

        return Button { onSelect(tab) } label: {
            VStack(alignment: .leading, spacing: 6) {
                TabCycleThumbnail(tab: tab, slot: TabPreviewCache.shared.slot(for: tab))
                titleRow(for: tab, active: active)
            }
            .padding(CycleMetrics.cardPadding)
            .contentShape(shape)
            .background {
                // Keep the images and their hit targets fixed while cycling.
                shape.fill(Palette.accent.opacity(dark ? 0.14 : 0.07))
                    .overlay(shape.strokeBorder(Palette.accent, lineWidth: contrast == .increased ? 2.5 : 1.5))
                    .opacity(active ? 1 : 0)
                    .animation(reduceMotion ? nil : Motion.curve(duration: 0.11), value: active)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: [tab.label, tab.isChat ? "Chat" : tab.address?.host(), tab.asleep ? "Asleep" : nil]
            .compactMap { $0 }.joined(separator: ", ")))
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func titleRow(for tab: Tab, active: Bool) -> some View {
        HStack(spacing: 5) {
            SwitcherTabIcon(tab: tab, size: 12)
            Text(tab.label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(active ? Palette.ink : Palette.ink.opacity(0.74))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(width: CycleMetrics.thumbnail, height: 17, alignment: .leading)
    }
}

private struct CycleDestination: View {
    @ObservedObject var tab: Tab
    let position: Int
    let count: Int

    private var site: String? {
        if tab.isChat { return "Chat" }
        if tab.address?.isFileURL == true { return "Local file" }
        guard let host = tab.address?.host(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    var body: some View {
        HStack(spacing: 10) {
            SwitcherTabIcon(tab: tab, size: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: tab.label)
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                if let site {
                    Text(verbatim: site)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.ink.opacity(0.7))
                        .truncationMode(.middle)
                }
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            Text("\(position) of \(count)")
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(Palette.muted)
                .fixedSize()
        }
        .frame(height: 36)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Release Control to switch to this tab")
    }
}

private struct TabCycleThumbnail: View {
    @ObservedObject var tab: Tab
    @ObservedObject var slot: TabPreviewCache.Slot

    var body: some View {
        let _ = slot.revision
        let preview = TabPreviewCache.shared.displayImage(for: tab, slot: slot)

        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Palette.wash)
            if tab.isChat {
                ChatTabPreview(tab: tab, compact: true)
            } else if let pic = preview {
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
                .strokeBorder(Palette.hairline, lineWidth: 0.75)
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
