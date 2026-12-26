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
    var design = false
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
        // Decide from this turn's activity. An open page can outlive a turn
        // and mustn't turn an unrelated follow-up into a browsing task.
        let browsing = design || activity.contains { entry in
            if entry.kind == .page { return true }
            guard entry.kind == .tool else { return false }
            switch (entry.step ?? Steps.fallback(entry)).kind {
            case .browse, .web, .fetch: return true
            default: return false
            }
        }
        let shown = browsing && !expanded ? [] : visible(activity)
        VStack(alignment: .leading, spacing: 8) {
            if browsing {
                if live {
                    workingTrailer(overview, browsing: true)
                } else {
                    let time = Self.span(from: started, to: ended ?? started ?? .now)
                    browserHeading("Worked for \(time)", overview)
                }
            } else if !activity.isEmpty || !live {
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
            if live && !browsing {
                workingTrailer(overview, browsing: false)
            }
        }
        .animation(Motion.snappy, value: expanded)
        .onChange(of: live) { _, active in
            if !active && browsing { expanded = false }
        }
    }

    /// The short live line opens into the same recorded steps a finished
    /// answer keeps. Even when collapsed, errors and sources stay within reach.
    private func browserHeading(_ title: String, _ overview: AgentActivitySummary) -> some View {
        HStack(spacing: 10) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: full ? 14 : 12))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                    Image(systemName: "chevron.right")
                        .font(.system(size: full ? 10 : 9, weight: .medium))
                        .rotationEffect(.degrees(expanded ? (live ? -90 : 90) : (live ? 90 : 0)))
                }
                .frame(minHeight: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(design ? (expanded ? "Hide design steps" : "Show design steps")
                         : (expanded ? "Hide browsing steps" : "Show browsing steps"))
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            if entries.contains(where: { $0.kind == .tool && $0.status == "failed" }) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 11))
                    .help("A step failed. Expand to see details.")
                    .accessibilityLabel("A step failed")
            }
            if !overview.sources.isEmpty { sourcesMenu(overview.sources, pages: true) }
        }
        .foregroundStyle(Palette.muted)
    }

    /// Live status trailer anchored to real tool/plan activity and quiet recovery.
    @ViewBuilder
    private func workingTrailer(_ overview: AgentActivitySummary, browsing: Bool) -> some View {
        if columnVisible {
            let running = entries.last { $0.kind == .tool && $0.status == "in_progress" }
            let lastTool = browsing ? entries.last { $0.kind == .tool } : nil
            let plan = entries.last { $0.kind == .plan }?.todo?.first { !$0.done }?.text
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let elapsed = max(0, Int(context.date.timeIntervalSince(started ?? context.date)))
                // The last stream update can predate this turn.
                let silent = lastUpdate.map { min(elapsed, max(0, Int(context.date.timeIntervalSince($0)))) } ?? 0
                let quiet = waiting == nil && silent >= 20
                VStack(alignment: .leading, spacing: 4) {
                    if browsing {
                        browserHeading("Working for \(Self.elapsedLabel(elapsed))", overview)
                        if (!design && !expanded) || waiting != nil {
                            let recent = lastTool.flatMap { tool in
                                tool.status == "completed" && context.date.timeIntervalSince(tool.until) < 3 ? tool.step : nil
                            }
                            BrowserStepLine(running: running, recent: recent, pending: overview.pending > 0, responding: responding,
                                            plan: plan, waiting: waiting, full: full)
                        }
                        if quiet {
                            Text("Waiting for the model · \(Self.elapsedLabel(silent))")
                                .font(.system(size: 11))
                                .foregroundStyle(Palette.muted)
                        }
                    } else {
                        toolStatus(overview, elapsed: elapsed, silent: silent, quiet: quiet, running: running, plan: plan)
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
                }
                .padding(.top, 2)
            }
        }
    }

    @ViewBuilder
    private func toolStatus(
        _ overview: AgentActivitySummary, elapsed: Int, silent: Int, quiet: Bool, running: Agent.Entry?, plan: String?
    ) -> some View {
        let statusHeadline: String = {
            if let waiting { return waiting }
            if responding { return "Writing…" }
            if let activeTool = running {
                let step = activeTool.step ?? Steps.fallback(activeTool)
                return "\(step.label)…"
            }
            if overview.pending > 0 { return "Waiting for tools…" }
            if plan != nil { return "Working…" }
            return "Thinking…"
        }()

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
        if waiting == nil, let activeTool = running {
            let step = activeTool.step ?? Steps.fallback(activeTool)
            trailerDetail("Now", "\(step.label) · \(step.shown)", muted: false)
        }
        if let plan {
            trailerDetail("Plan", plan, muted: true)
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
    private func sourcesMenu(_ sources: [AgentActivitySummary.Source], pages: Bool = false) -> some View {
        let noun = pages ? "page" : "source"
        let count = sources.count == 1 ? "1 \(noun)" : "\(sources.count) \(noun)s"
        let hint = pages ? "Open a page graff visited in a tab" : "Choose a source to open in a tab"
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
        .help(hint)
        .accessibilityLabel(count)
        .accessibilityHint(hint)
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

/// Only a live, visible turn watches WebKit. The transcript stores actions
/// and source links, never temporary reading sites or page previews.
private struct BrowserStepLine: View {
    let running: Agent.Entry?
    let recent: Step?
    let pending: Bool
    let responding: Bool
    let plan: String?
    let waiting: String?
    let full: Bool
    @ObservedObject private var tools = AgentTools.shared

    private func page(for step: Step) -> URL? {
        guard let id = step.browserPage else { return nil }
        return tools.openPages.first { $0.id == "p\(id)" }?.url
    }

    private var action: (symbol: String, text: String) {
        if let waiting { return ("pause.circle", waiting) }
        if let site = tools.readingSites.first { return ("globe", "Reading \(site)") }
        if let running {
            let step = running.step ?? Steps.fallback(running)
            switch step.kind {
            case .browse:
                // Real ACP titles can contain raw URLs, commands or paths.
                return (step.symbol, step.browserStatus(page: page(for: step)) ?? step.shown)
            case .web: return ("magnifyingglass", "Searching the web")
            case .fetch:
                if let site = Steps.browserSite(URL(string: step.shown)) {
                    return ("globe", "Reading \(site)")
                }
                return ("globe", "Reading a page")
            default: return (step.symbol, step.label)
            }
        }
        if responding { return ("pencil", "Writing the response…") }
        if let page = tools.openPages.first(where: { $0.id == tools.activePageID && $0.loading }),
           let site = Steps.browserSite(page.url) {
            return ("globe", "Loading \(site)")
        }
        if pending { return ("clock", "Waiting for tools…") }
        if let recent, let text = recent.browserStatus(page: page(for: recent), completed: true) {
            return ("checkmark", text)
        }
        if let plan { return ("checklist", plan) }
        return ("ellipsis", "Thinking…")
    }

    var body: some View {
        let step = action
        HStack(spacing: 8) {
            Image(systemName: step.symbol)
                .font(.system(size: full ? 13 : 11))
                .foregroundStyle(waiting == nil ? Palette.muted : Palette.accent)
                .frame(width: 16)
                .accessibilityHidden(true)
            Text(verbatim: step.text)
                .font(.system(size: full ? 14 : 12))
                .foregroundStyle(Palette.ink.opacity(0.82))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(minHeight: full ? 25 : 20)
    }
}
