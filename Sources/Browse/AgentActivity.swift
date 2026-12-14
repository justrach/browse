import SwiftUI

/// Progress comes from actions the agent reports: tools, sources, plans and
/// messages. Surfaces real active tools, sources, plan steps, tabular elapsed
/// time, and actionable recovery when the model pauses > 20 s.
struct AgentActivity: View {
    let entries: [Agent.Entry]
    let started: Date?
    let ended: Date?
    let lastUpdate: Date?
    let chatSeed: String
    let live: Bool
    let responding: Bool
    let full: Bool
    let visit: (URL) -> Void
    var waiting: String? = nil
    var onReconnect: (() -> Void)? = nil
    var onReportProblem: (() -> Void)? = nil

    @Environment(\.agentColumnVisible) private var columnVisible
    @State private var expanded = false

    private func visible(_ activity: [Agent.Entry]) -> [[Agent.Entry]] {
        guard live || expanded else { return [] }
        let groups = Agent.grouped(activity)
        guard !expanded, groups.count > 3 else { return groups }
        var shown = groups.dropLast(3).filter { group in
            group.contains { $0.kind == .tool && ($0.status == "pending" || $0.status == "in_progress") }
        }
        shown.append(contentsOf: groups.suffix(3))
        return shown
    }

    var body: some View {
        let activity = entries.filter { $0.kind != .thought }
        let overview = AgentActivitySummary(activity)
        let shown = visible(activity)
        VStack(alignment: .leading, spacing: 8) {
            if !activity.isEmpty || !live {
                HStack(spacing: 8) {
                    disclosure(overview, activity: activity)
                    if !overview.sources.isEmpty { sourcesMenu(overview.sources) }
                }
            }
            if !shown.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(shown, id: \.first?.id) { group in
                        if group.first?.kind == .page {
                            PagesCard(pages: group, open: visit)
                                .transition(.opacity.combined(with: .move(edge: .top)))
                        } else if let entry = group.first {
                            EntryRow(entry: entry, full: full, live: live, visit: visit)
                                .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                    }
                }
                .animation(Motion.snappy, value: shown.map { $0.first?.id })
            }
            if live {
                workingTrailer(overview)
            }
        }
        .animation(Motion.snappy, value: expanded)
    }

    /// Live status trailer anchored to real tool/plan activity and quiet recovery.
    @ViewBuilder
    private func workingTrailer(_ overview: AgentActivitySummary) -> some View {
        if columnVisible {
            // Only the clock and quiet state change on a timer. Resolve the
            // current tool and plan once when the conversation changes.
            let running = entries.last { $0.kind == .tool && $0.status == "in_progress" }
            let activePlanStep = entries.last { $0.kind == .plan }?.todo?.first { !$0.done }?.text
            TimelineView(.periodic(from: .now, by: 1)) { context in
            let elapsed = max(0, Int(context.date.timeIntervalSince(started ?? context.date)))
            let silent = lastUpdate.map { max(0, Int(context.date.timeIntervalSince($0))) } ?? 0
            let quiet = waiting == nil && silent >= 20
            let statusHeadline: String = {
                if let waiting { return waiting }
                if responding { return "Writing…" }
                if let activeTool = running {
                    let step = activeTool.step ?? Steps.fallback(activeTool)
                    return "\(step.label)…"
                }
                if overview.pending > 0 { return "Waiting for tools…" }
                if activePlanStep != nil { return "Working…" }
                return "Thinking…"
            }()

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    if waiting != nil {
                        Image(systemName: "pause.circle")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Palette.accent)
                            .frame(width: 12, height: 12)
                    } else {
                        Ring(size: 10)
                            .frame(width: 12, height: 12)
                    }

                    Text(statusHeadline)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Palette.muted)
                        .contentTransition(.numericText())

                    Text(Self.elapsedLabel(elapsed))
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.muted.opacity(0.65))
                        .monospacedDigit()
                        .contentTransition(.numericText())

                    if quiet {
                        Text("· Waiting for the model · \(Self.elapsedLabel(silent))")
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.muted.opacity(0.6))
                            .monospacedDigit()
                            .lineLimit(1)
                    } else if waiting == nil, overview.toolStatus == nil, overview.completed > 0 {
                        Text(overview.completed == 1 ? "· 1 tool completed" : "· \(overview.completed) tools completed")
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.muted.opacity(0.65))
                            .lineLimit(1)
                    }
                }

                if quiet, (onReconnect != nil || onReportProblem != nil) {
                    HStack(spacing: 10) {
                        if let onReconnect {
                            Button("Reconnect", action: onReconnect)
                                .buttonStyle(.plain)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Palette.accent)
                        }
                        if let onReportProblem {
                            Button("Report problem", action: onReportProblem)
                                .buttonStyle(.plain)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Palette.muted)
                        }
                    }
                    .padding(.leading, 19)
                }

                if waiting == nil, let activeTool = running {
                    let step = activeTool.step ?? Steps.fallback(activeTool)
                    trailerDetail("Now", "\(step.label) · \(step.shown)", muted: false)
                }

                if let planStep = activePlanStep {
                    trailerDetail("Plan", planStep, muted: true)
                }
            }
            .padding(.top, 2)
        }
        }
    }

    private func trailerDetail(_ label: String, _ text: String, muted: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Palette.muted.opacity(0.6))
                .frame(width: 28, alignment: .leading)
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(muted ? Palette.muted.opacity(0.75) : Palette.muted)
                .lineLimit(1)
                .truncationMode(.tail)
        }
    }

    private func summary(_ overview: AgentActivitySummary, activity: [Agent.Entry]) -> String {
        if live, let status = overview.toolStatus { return status }
        let words = Steps.summary(overview.sources.isEmpty ? activity : activity.filter { $0.kind != .page })
        return words.isEmpty ? "Activity" : words
    }

    private func disclosure(_ overview: AgentActivitySummary, activity: [Agent.Entry]) -> some View {
        let title = summary(overview, activity: activity)
        return Button { expanded.toggle() } label: {
            HStack(spacing: 6) {
                if live && waiting == nil { PulseDot(color: Palette.accent, size: 5, active: true) }
                if live && waiting != nil { Image(systemName: "pause.circle").font(.system(size: 10)) }
                Text(title)
                    .fontWeight(.medium)
                    .monospacedDigit()
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                if !live, let ended {
                    Text(Self.span(from: started, to: ended)).monospacedDigit()
                }
                if !activity.isEmpty {
                    if overview.sources.isEmpty {
                        Text(expanded ? "Less" : "Details")
                            .font(.system(size: 10.5))
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .animation(Motion.snappy, value: expanded)
                }
            }
            .font(.system(size: full ? 12.5 : 12))
            .foregroundStyle(Palette.muted)
            .frame(minHeight: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(activity.isEmpty)
        .help(expanded ? "Show recent activity" : "Show all actions and results")
        .accessibilityLabel(expanded ? "Show less activity" : "Show all activity")
        .accessibilityValue(title)
    }

    /// Keep every source within reach even when a turn has folded away.
    /// The action opens only the chosen page, using the same route as Details.
    private func sourcesMenu(_ sources: [AgentActivitySummary.Source]) -> some View {
        let count = sources.count == 1 ? "1 source" : "\(sources.count) sources"
        return Menu {
            ForEach(sources) { source in
                Button { visit(source.url) } label: {
                    Text(verbatim: source.menuLabel)
                }
                .accessibilityLabel(source.title.isEmpty ? source.host : "\(source.title), \(source.host)")
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "globe").font(.system(size: 10))
                Text(count).font(.system(size: 11, weight: .medium)).monospacedDigit()
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
            }
            .foregroundStyle(Palette.muted)
            .frame(minHeight: 24)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Choose a source to open in a tab")
        .accessibilityLabel(count)
        .accessibilityHint("Choose a source to open in a tab")
    }

    private static func elapsedLabel(_ seconds: Int) -> String {
        let s = max(0, seconds)
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m \(s % 60)s" }
        return "\(s / 3600)h \((s % 3600) / 60)m"
    }

    private static func span(from start: Date?, to end: Date) -> String {
        elapsedLabel(max(0, Int(end.timeIntervalSince(start ?? end).rounded())))
    }
}
