import AppKit
import Observation
import SwiftUI

/// Coordinate space shared by window chrome controls and `TooltipOverlay`.
enum TooltipSpace {
    static let name = "browse.tooltip.root"
}

/// Preferred placement of a chrome tooltip relative to its trigger control.
enum TooltipEdge: Equatable {
    case top
    case bottom
    case leading
    case trailing
}

/// Dwell timing before cold-revealing a tooltip (sibling handoffs stay at 0 ms).
enum TooltipPace {
    case standard
    case status

    var delay: TimeInterval {
        switch self {
        case .standard: return 0.50
        case .status: return 0.20
        }
    }
}

/// Structured label, optional keycap sequence, and secondary hint parsed from
/// existing tooltip strings (e.g. `"Open graff   ⌘;  ·  Press . while reading"`).
struct TooltipSpec: Equatable {
    let title: String
    let keys: [String]
    let detail: String?

    static func parse(_ raw: String) -> TooltipSpec? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let dotParts = trimmed
            .components(separatedBy: "  ·  ")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let primary = dotParts.first ?? trimmed
        var details = Array(dotParts.dropFirst())

        if let lastGap = findLastMultiSpace(in: primary) {
            let titlePart = primary[..<lastGap.lowerBound].trimmingCharacters(in: .whitespaces)
            let tailPart = primary[lastGap.upperBound...].trimmingCharacters(in: .whitespaces)
            let words = tailPart.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
            if !titlePart.isEmpty, let first = words.first, isShortcutToken(first) {
                let extra = words.dropFirst().joined(separator: " ")
                if !extra.isEmpty {
                    details.insert(extra, at: 0)
                }
                return TooltipSpec(
                    title: titlePart,
                    keys: splitKeycaps(first),
                    detail: details.isEmpty ? nil : details.joined(separator: " · ")
                )
            }
        }

        return TooltipSpec(
            title: primary,
            keys: [],
            detail: details.isEmpty ? nil : details.joined(separator: " · ")
        )
    }

    private static func findLastMultiSpace(in string: String) -> Range<String.Index>? {
        var best: Range<String.Index>?
        var index = string.startIndex
        while index < string.endIndex {
            if string[index].isWhitespace {
                var end = string.index(after: index)
                var count = 1
                while end < string.endIndex && string[end].isWhitespace {
                    count += 1
                    end = string.index(after: end)
                }
                if count >= 2 {
                    best = index..<end
                }
                index = end
            } else {
                index = string.index(after: index)
            }
        }
        return best
    }

    private static let modifierChars: Set<Character> = ["⌃", "⌥", "⇧", "⌘"]
    private static let namedKeys: Set<String> = [".", "Esc", "Tab", "↩", "Space", "←", "→", "⌫", "⎋", "⇥"]

    private static func isShortcutToken(_ token: String) -> Bool {
        if namedKeys.contains(token) { return true }
        return token.contains { modifierChars.contains($0) }
    }

    private static func splitKeycaps(_ token: String) -> [String] {
        var caps: [String] = []
        var rest = ""
        for ch in token {
            if modifierChars.contains(ch), rest.isEmpty {
                caps.append(String(ch))
            } else {
                rest.append(ch)
            }
        }
        if !rest.isEmpty {
            if rest.count == 1, let ch = rest.first, ch.isASCII, ch.isLetter {
                caps.append(rest.uppercased())
            } else {
                caps.append(rest)
            }
        }
        return caps
    }
}

/// Window-scoped tooltip coordinator delivering adaptive cold dwell, 0 ms
/// instant handoff across sibling controls, and zero-reflow overlay positioning.
@MainActor
@Observable
final class TooltipHub {
    struct Entry: Equatable {
        let id: UUID
        let spec: TooltipSpec
        var anchor: CGRect
        let edge: TooltipEdge
    }

    private(set) var visible: Entry?
    private(set) var instantTransition = false

    private var pendingID: UUID?
    private var dwellWork: DispatchWorkItem?
    private var hideWork: DispatchWorkItem?
    private var warmUntil: CFTimeInterval = 0
    @ObservationIgnored private var eventMonitor: Any?

    private static let warmWindow: CFTimeInterval = 0.38
    private static let leaveBridge: TimeInterval = 0.08

    deinit {
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
        }
    }

    func enter(id: UUID, spec: TooltipSpec, anchor: CGRect, edge: TooltipEdge, pace: TooltipPace) {
        dwellWork?.cancel()
        dwellWork = nil
        hideWork?.cancel()
        hideWork = nil
        pendingID = id
        armMonitor()

        let warm = (visible != nil) || (CACurrentMediaTime() < warmUntil)
        let entry = Entry(id: id, spec: spec, anchor: anchor, edge: edge)

        if warm {
            instantTransition = true
            visible = entry
            return
        }

        instantTransition = false
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.pendingID == id else { return }
            self.dwellWork = nil
            self.visible = entry
        }
        dwellWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + pace.delay, execute: work)
    }

    func leave(id: UUID) {
        if pendingID == id {
            dwellWork?.cancel()
            dwellWork = nil
            pendingID = nil
        }

        guard visible?.id == id else {
            disarmMonitorIfIdle()
            return
        }
        warmUntil = CACurrentMediaTime() + Self.warmWindow
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.pendingID == nil, self.visible?.id == id else { return }
            self.hideWork = nil
            self.instantTransition = false
            self.visible = nil
            self.disarmMonitorIfIdle()
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.leaveBridge, execute: work)
    }

    func updateAnchor(id: UUID, anchor: CGRect) {
        guard visible?.id == id, visible?.anchor != anchor else { return }
        visible?.anchor = anchor
    }

    func dismissImmediately() {
        dwellWork?.cancel()
        dwellWork = nil
        hideWork?.cancel()
        hideWork = nil
        pendingID = nil
        warmUntil = 0
        instantTransition = false
        if visible != nil {
            visible = nil
        }
        disarmMonitorIfIdle()
    }

    private func armMonitor() {
        guard eventMonitor == nil else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .keyDown, .scrollWheel]
        ) { [weak self] event in
            MainActor.assumeIsolated {
                self?.dismissImmediately()
            }
            return event
        }
    }

    private func disarmMonitorIfIdle() {
        guard visible == nil, pendingID == nil, let monitor = eventMonitor else { return }
        NSEvent.removeMonitor(monitor)
        eventMonitor = nil
    }
}

private struct ChromeTooltipModifier: ViewModifier {
    let text: String
    let edge: TooltipEdge
    let pace: TooltipPace

    @Environment(TooltipHub.self) private var hub: TooltipHub?
    @State private var id = UUID()
    @State private var hovering = false

    func body(content: Content) -> some View {
        if let hub, !text.isEmpty {
            content
                .onHover { inside in
                    hovering = inside
                    if !inside {
                        hub.leave(id: id)
                    }
                }
                .overlay {
                    if hovering {
                        TooltipAnchorProbe(id: id, text: text, edge: edge, pace: pace, hub: hub)
                    }
                }
                .onDisappear {
                    if hovering {
                        hovering = false
                        hub.leave(id: id)
                    }
                }
        } else {
            content.help(text)
        }
    }
}

/// Mounted only on the single control currently under the pointer so idle
/// chrome buttons never pay geometry-proxy or string-parsing costs.
private struct TooltipAnchorProbe: View {
    let id: UUID
    let text: String
    let edge: TooltipEdge
    let pace: TooltipPace
    let hub: TooltipHub

    @State private var lastAnchor: CGRect = .zero

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named(TooltipSpace.name))
            } action: { rect in
                lastAnchor = rect
                guard rect.width > 0, rect.height > 0, let spec = TooltipSpec.parse(text) else { return }
                hub.enter(id: id, spec: spec, anchor: rect, edge: edge, pace: pace)
            }
            .onChange(of: text) { _, next in
                guard lastAnchor.width > 0, lastAnchor.height > 0 else { return }
                if let spec = TooltipSpec.parse(next) {
                    hub.enter(id: id, spec: spec, anchor: lastAnchor, edge: edge, pace: pace)
                } else {
                    hub.leave(id: id)
                }
            }
    }
}

extension View {
    /// Displays an instant-follow, keycap-formatted tooltip anchored within the
    /// window overlay rather than the ~1.2 s system AppKit `.help` delay.
    /// Falls back cleanly to `.help` outside a window hosting `TooltipOverlay`.
    func chromeTooltip(
        _ text: String,
        edge: TooltipEdge = .bottom,
        pace: TooltipPace = .standard
    ) -> some View {
        modifier(ChromeTooltipModifier(text: text, edge: edge, pace: pace))
    }
}

/// Topmost non-interactive window overlay rendering the active tooltip pill.
/// Emits a zero-cost empty view when hidden so idle chrome / tab switches never
/// trigger geometry probes.
struct TooltipOverlay: View {
    let hub: TooltipHub
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let entry = hub.visible, entry.anchor.width > 0, entry.anchor.height > 0 {
            ActiveTooltipOverlay(
                entry: entry,
                instantTransition: hub.instantTransition,
                dark: scheme == .dark
            )
        } else {
            Color.clear
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

private struct ActiveTooltipOverlay: View {
    let entry: TooltipHub.Entry
    let instantTransition: Bool
    let dark: Bool

    @State private var containerRect: CGRect = .zero
    @State private var pillSize: CGSize = .zero
    @State private var appeared = false

    private static let gap: CGFloat = 6
    private static let inset: CGFloat = 8

    var body: some View {
        let placement = resolvePlacement(for: entry)
        let entryOffset = (appeared || Motion.reduced) ? .zero : motionOffset(for: placement.edge)

        ZStack(alignment: .topLeading) {
            Color.clear
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .named(TooltipSpace.name))
                } action: { rect in
                    containerRect = rect
                }

            TooltipPill(spec: entry.spec, dark: dark)
                .fixedSize()
                .onGeometryChange(for: CGSize.self) { proxy in
                    proxy.size
                } action: { size in
                    pillSize = size
                }
                .opacity(appeared ? 1 : 0)
                .offset(
                    x: placement.origin.x + entryOffset.width,
                    y: placement.origin.y + entryOffset.height
                )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            withAnimation(Motion.reduced ? .easeOut(duration: 0.08) : .easeOut(duration: 0.12)) {
                appeared = true
            }
        }
        .animation(
            Motion.reduced
                ? .easeOut(duration: 0.08)
                : .easeOut(duration: instantTransition ? 0.09 : 0.12),
            value: entry
        )
    }

    private func resolvePlacement(for entry: TooltipHub.Entry) -> (origin: CGPoint, edge: TooltipEdge) {
        let bounds = containerRect.size
        let size = pillSize.width > 0 ? pillSize : CGSize(width: 140, height: 26)
        let localAnchor = entry.anchor.offsetBy(dx: -containerRect.minX, dy: -containerRect.minY)
        let gap = Self.gap
        let inset = Self.inset

        var edge = entry.edge
        if bounds.width > 0, bounds.height > 0 {
            switch edge {
            case .bottom:
                if localAnchor.maxY + gap + size.height > bounds.height - inset,
                   localAnchor.minY - gap - size.height >= inset {
                    edge = .top
                }
            case .top:
                if localAnchor.minY - gap - size.height < inset,
                   localAnchor.maxY + gap + size.height <= bounds.height - inset {
                    edge = .bottom
                }
            case .trailing:
                if localAnchor.maxX + gap + size.width > bounds.width - inset,
                   localAnchor.minX - gap - size.width >= inset {
                    edge = .leading
                }
            case .leading:
                if localAnchor.minX - gap - size.width < inset,
                   localAnchor.maxX + gap + size.width <= bounds.width - inset {
                    edge = .trailing
                }
            }
        }

        var x: CGFloat
        var y: CGFloat
        switch edge {
        case .bottom:
            x = localAnchor.midX - size.width / 2
            y = localAnchor.maxY + gap
        case .top:
            x = localAnchor.midX - size.width / 2
            y = localAnchor.minY - gap - size.height
        case .trailing:
            x = localAnchor.maxX + gap
            y = localAnchor.midY - size.height / 2
        case .leading:
            x = localAnchor.minX - gap - size.width
            y = localAnchor.midY - size.height / 2
        }

        if bounds.width > size.width + inset * 2 {
            x = min(max(inset, x), bounds.width - size.width - inset)
        }
        if bounds.height > size.height + inset * 2 {
            y = min(max(inset, y), bounds.height - size.height - inset)
        }

        return (CGPoint(x: x.rounded(), y: y.rounded()), edge)
    }

    private func motionOffset(for edge: TooltipEdge) -> CGSize {
        switch edge {
        case .bottom: return CGSize(width: 0, height: -4)
        case .top: return CGSize(width: 0, height: 4)
        case .trailing: return CGSize(width: -4, height: 0)
        case .leading: return CGSize(width: 4, height: 0)
        }
    }
}

private struct TooltipPill: View {
    let spec: TooltipSpec
    let dark: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text(spec.title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(Palette.ink)
                .lineLimit(1)

            if let detail = spec.detail, !detail.isEmpty {
                Text("·")
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(Palette.faint)
                Text(detail)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
            }

            if !spec.keys.isEmpty {
                HStack(spacing: 2.5) {
                    ForEach(Array(spec.keys.enumerated()), id: \.offset) { _, key in
                        TooltipKeycap(label: key)
                    }
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Palette.ground)
                .shadow(color: .black.opacity(dark ? 0.36 : 0.14), radius: 10, y: 3)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Palette.hairline, lineWidth: 0.75)
        )
    }
}

private struct TooltipKeycap: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .foregroundStyle(Palette.ink.opacity(0.84))
            .padding(.horizontal, 4.5)
            .frame(minWidth: 16, minHeight: 17, maxHeight: 17)
            .background(
                Palette.ink.opacity(0.08),
                in: RoundedRectangle(cornerRadius: 4.5, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                    .strokeBorder(Palette.ink.opacity(0.16), lineWidth: 0.75)
            )
            .fixedSize()
    }
}
