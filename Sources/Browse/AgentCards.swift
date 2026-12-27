import SwiftUI

// A turn's steps drawn as Harness draws them (crates/ui/src/transcript.rs,
// DESIGN.md): one card per step on a small radius and a hairline, the
// label muted and what it acted on in ink — "Run  cargo test", "Edit
// src/resolve.rs" — with a disclosure that opens the card to what the step
// printed, or to its diff with line numbers. graff's plan is a card of its
// own: "Todo  1/2 done", opening to the list.

/// One step: a tool call, typed (see AgentSteps.swift).
struct StepCard: View {
    let entry: Agent.Entry
    /// Opens a page the step went to, in a tab.
    let visit: (URL) -> Void

    @State private var open = false
    @State private var hovering = false

    private var step: Step { entry.step ?? Steps.fallback(entry) }
    private var opens: Bool { !entry.output.isEmpty || entry.diff != nil || entry.artifact != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { if opens { open.toggle() } } label: {
                VStack(alignment: .leading, spacing: 0) {
                    if let progress = step.progress {
                        Text(verbatim: progress)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(Palette.ink)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 9)
                            .padding(.top, 8)
                    }
                    head
                }
            }
            .buttonStyle(.plain)
            .help(opens ? (open ? "Hide result" : "Show result") : "\(step.label) \(step.shown) · \(entry.status)")
            if open {
                Rectangle().fill(Palette.hairline).frame(height: 1)
                Group {
                    if let artifact = entry.artifact {
                        ChatArtifactButton(artifact: artifact)
                    } else if let diff = entry.diff {
                        DiffView(diff: diff).equatable()
                    } else {
                        ScrollView {
                            Text(entry.output)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(Palette.ink.opacity(0.85))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                        }
                        .frame(maxHeight: 220)
                    }
                }
                .transition(.opacity)
            }
        }
        .background(Palette.ink.opacity(hovering ? 0.05 : 0.03), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
        .animation(Motion.settle, value: open)
    }

    private var head: some View {
        HStack(spacing: 8) {
            Image(systemName: step.symbol)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(Palette.muted)
                .frame(width: 18, height: 18)
                .background(Palette.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            Text(step.label)
                .font(.system(size: 12))
                .foregroundStyle(Palette.muted)
            Text(verbatim: step.browserStatus(completed: entry.status == "completed") ?? step.shown)
                .font(.system(size: 12, design: step.kind == .exec ? .monospaced : .default))
                .foregroundStyle(Palette.ink)
                .lineLimit(step.isWebSearch ? nil : 1)
                .fixedSize(horizontal: false, vertical: true)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            if let url = URL(string: step.shown), url.scheme?.hasPrefix("http") == true {
                Button { visit(url) } label: {
                    Image(systemName: "arrow.up.right.square")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Palette.muted)
                }
                .buttonStyle(.plain)
                .help("Open page")
            }
            mark
            if opens {
                Text(open ? "Hide" : "Result")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Palette.muted)
                Image(systemName: open ? "chevron.down" : "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Palette.muted)
                    .frame(width: 18, height: 18)
                    .background(Palette.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, step.isWebSearch ? 6 : 0)
        .frame(minHeight: 30)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var mark: some View {
        switch entry.status {
        case "completed":
            Image(systemName: "checkmark")
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(Palette.muted)
                .help("Completed")
        case "": EmptyView()
        case "failed":
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 10))
                .foregroundStyle(Color.red.opacity(0.75))
                .help("Failed")
        default:
            Ring(size: 9)
        }
    }
}

struct TaskProgressButton: View {
    let progress: AgentPlanProgress
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var open = false
    @State private var hovered = false
    @State private var appeared = false

    var body: some View {
        let total = progress.items.count
        let fill = appeared || reduceMotion ? progress.fraction : 0
        Button { open.toggle() } label: {
            HStack(spacing: 6) {
                ZStack {
                    Circle().stroke(Palette.safe.opacity(0.15), lineWidth: 2)
                    Circle()
                        .trim(from: 0, to: fill)
                        .stroke(Palette.safe, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.52), value: fill)
                }
                .frame(width: 12, height: 12)
                .accessibilityHidden(true)
                Text("\(progress.completed)/\(total) \(total == 1 ? "task" : "tasks")")
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Palette.ink.opacity(0.72))
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(hovered || open ? Palette.hover : Palette.ground, in: Capsule())
            .overlay(Capsule().strokeBorder(Palette.ink.opacity(0.12), lineWidth: 0.75))
            .shadow(color: .black.opacity(0.06), radius: 3, y: 1)
            .contentShape(Capsule())
        }
        .buttonStyle(TactilePress())
        .onHover { hovered = $0 }
        .onAppear { appeared = true }
        .help("Show task progress")
        .accessibilityLabel("Task progress")
        .accessibilityValue("\(progress.completed) of \(total) complete")
        .accessibilityHint("Show the checklist")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Tasks").font(.headline).accessibilityAddTraits(.isHeader)
                ViewThatFits(in: .vertical) {
                    TodoRows(items: progress.items, live: true)
                        .fixedSize(horizontal: false, vertical: true)
                    ScrollView {
                        TodoRows(items: progress.items, live: true)
                            .padding(.trailing, 8)
                    }
                }
                .frame(maxHeight: 280)
            }
            .padding(16)
            .frame(width: 316, alignment: .leading)
        }
    }
}

private struct TodoRows: View {
    let items: [TodoItem]
    let live: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                let active = live && item.inProgress == true && !item.done
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: item.done ? "checkmark.circle.fill" : active ? "circle.inset.filled" : "circle")
                        .font(.system(size: 12))
                        .foregroundStyle(item.done ? Palette.safe : active ? Palette.ink : Palette.muted)
                    Text(verbatim: item.text)
                        .font(.system(size: 12.5, weight: active ? .medium : .regular))
                        .foregroundStyle(item.done ? Palette.muted : Palette.ink)
                        .strikethrough(item.done, color: Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: item.text))
                .accessibilityValue(item.done ? "Complete" : active ? "In progress" : "Pending")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// graff's plan: "Todo  1/2 done", opening to its lines.
struct TodoCard: View {
    let items: [TodoItem]
    let live: Bool

    @State private var open = false

    init(items: [TodoItem], expanded: Bool = false) {
        self.items = items
        live = expanded
        self._open = State(initialValue: expanded)
    }

    var body: some View {
        let done = items.filter(\.done).count
        VStack(alignment: .leading, spacing: 0) {
            Button { open.toggle() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "checklist")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Palette.muted)
                        .frame(width: 18, height: 18)
                        .background(Palette.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    Text("Todo")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.muted)
                    Text("\(done)/\(items.count) done")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.ink)
                    Spacer(minLength: 4)
                    Image(systemName: open ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(Palette.muted)
                        .frame(width: 18, height: 18)
                        .background(Palette.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
                .padding(.horizontal, 7)
                .frame(height: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                Rectangle().fill(Palette.hairline).frame(height: 1)
                TodoRows(items: items, live: live)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .transition(.opacity)
            }
        }
        .background(Palette.ink.opacity(0.03), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1))
        .animation(Motion.settle, value: open)
    }
}

/// An edit's diff, Harness's way: a hunk header, then each line with its
/// old and new numbers — removed in red, added in green, the rest plain —
/// with three lines of context round each change.
struct DiffView: View, Equatable {
    let diff: StepDiff

    static func == (lhs: DiffView, rhs: DiffView) -> Bool {
        lhs.diff == rhs.diff
    }

    private struct CacheKey: Hashable {
        let path: String
        let old: String?
        let new: String
    }

    private struct Line: Identifiable {
        let id: Int
        let old: Int?
        let new: Int?
        let text: String
        /// "-", "+" or " ".
        let sign: Character
    }

    @MainActor private static let cacheLimit = 32
    @MainActor private static var lineCache: [CacheKey: [Line]] = [:]
    @MainActor private static var cacheRing: [CacheKey?] = Array(repeating: nil, count: 32)
    @MainActor private static var cacheCursor = 0

    @MainActor
    private var lines: [Line] {
        let key = CacheKey(path: diff.path, old: diff.old, new: diff.new)
        if let hit = Self.lineCache[key] { return hit }
        let computed = Self.computeLines(diff)
        if let evicted = Self.cacheRing[Self.cacheCursor] {
            Self.lineCache.removeValue(forKey: evicted)
        }
        Self.cacheRing[Self.cacheCursor] = key
        Self.cacheCursor = (Self.cacheCursor + 1) % Self.cacheLimit
        Self.lineCache[key] = computed
        return computed
    }

    private static func computeLines(_ diff: StepDiff) -> [Line] {
        let before = diff.old.map { $0.components(separatedBy: "\n") } ?? []
        let after = diff.new.components(separatedBy: "\n")
        let change = after.difference(from: before)
        var removed = Set<Int>(), added = Set<Int>()
        for step in change {
            switch step {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): added.insert(offset)
            }
        }
        // Walk both texts together: what stayed moves both numbers on.
        var all: [Line] = []
        var o = 0, n = 0
        while o < before.count || n < after.count {
            if o < before.count, removed.contains(o) {
                all.append(Line(id: all.count, old: o + 1, new: nil, text: before[o], sign: "-"))
                o += 1
            } else if n < after.count, added.contains(n) {
                all.append(Line(id: all.count, old: nil, new: n + 1, text: after[n], sign: "+"))
                n += 1
            } else {
                all.append(Line(id: all.count, old: o < before.count ? o + 1 : nil, new: n < after.count ? n + 1 : nil,
                                text: n < after.count ? after[n] : before[o], sign: " "))
                o += 1
                n += 1
            }
        }
        // Only what changed and three lines round it.
        let changed = all.indices.filter { all[$0].sign != " " }
        guard !changed.isEmpty else { return Array(all.prefix(40)) }
        let keep = Set(changed.flatMap { max(0, $0 - 3)...min(all.count - 1, $0 + 3) })
        return all.indices.filter(keep.contains).map { all[$0] }
    }

    var body: some View {
        let shown = lines
        VStack(alignment: .leading, spacing: 0) {
            Text(diff.old == nil ? "New file  \(diff.path)" : diff.path)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Palette.muted)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(shown) { line in
                        HStack(spacing: 0) {
                            Text(line.old.map(String.init) ?? "")
                                .frame(width: 34, alignment: .trailing)
                            Text(line.new.map(String.init) ?? "")
                                .frame(width: 34, alignment: .trailing)
                            Text(String(line.sign))
                                .frame(width: 22)
                            Text(line.text)
                                .foregroundStyle(Palette.ink.opacity(0.9))
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(tint(line.sign).opacity(line.sign == " " ? 1 : 0.9))
                        .padding(.vertical, 1.5)
                        .background(fill(line.sign))
                        .overlay(alignment: .leading) {
                            if line.sign != " " {
                                Rectangle().fill(tint(line.sign)).frame(width: 2)
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: 260)
        }
    }

    private func tint(_ sign: Character) -> Color {
        switch sign {
        case "-": return Color(red: 0.86, green: 0.30, blue: 0.30)
        case "+": return Color(red: 0.25, green: 0.66, blue: 0.40)
        default: return Palette.muted
        }
    }

    private func fill(_ sign: Character) -> Color {
        sign == " " ? .clear : tint(sign).opacity(0.1)
    }
}

/// Harness's queue, docked above the composer: what was typed while
/// Codegraff worked, a row each in the order it will go. A row can go now —
/// the turn under way stops for it — go back into the composer to be
/// changed, or go.
struct QueuePanel: View {
    @ObservedObject var agent: Agent
    @ObservedObject private var composer: ComposerBuffer
    var full = false

    init(agent: Agent, full: Bool = false) {
        self.agent = agent
        self._composer = ObservedObject(wrappedValue: agent.composer)
        self.full = full
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(agent.queue.count == 1 ? "Queued" : "Queued · \(agent.queue.count)")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.muted)
                    .monospacedDigit()
                if agent.queueHeld {
                    Text("Held")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Palette.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Palette.accent.opacity(0.12), in: Capsule())
                }
                Spacer(minLength: 4)
                if agent.queueHeld && !agent.queue.isEmpty && agent.phase == .ready {
                    Button("Send next") { agent.resumeHeldQueue() }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Palette.accent)
                        .help("Send the next held message now")
                }
                if !agent.queue.isEmpty {
                    Button("Clear") { agent.clearQueued() }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.muted)
                        .help("Discard all queued messages")
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, agent.queueHeld ? 2 : 4)
            if agent.queueHeld {
                Text("Choose Send next when you’re ready to resume.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(Palette.muted.opacity(0.8))
                    .padding(.horizontal, 12)
                    .padding(.bottom, 4)
            }
            ForEach(Array(agent.queue.enumerated()), id: \.element.id) { index, item in
                Row(item: item, first: index == 0, editing: composer.editingQueueID == item.id, agent: agent)
            }
        }
        .padding(.bottom, 4)
        .background(Palette.ground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 0.75))
        .shadow(color: .black.opacity(0.05), radius: 8, y: 2)
    }

    private struct Row: View {
        let item: Agent.Queued
        let first: Bool
        let editing: Bool
        let agent: Agent

        @State private var hovering = false

        var body: some View {
            HStack(spacing: 8) {
                Image(systemName: editing ? "pencil" : (first ? "arrow.turn.down.right" : "line.3.horizontal"))
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(editing ? Palette.accent : Palette.muted)
                    .frame(width: 14)
                    .help(editing ? "Editing in composer" : (first ? "Goes next" : "Waits its turn"))
                Text(editing ? "Editing in composer" : item.text)
                    .font(.system(size: 12.5, weight: editing ? .medium : .regular))
                    .foregroundStyle(editing ? Palette.accent : Palette.ink)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if !editing, let passage = item.passage {
                    Image(systemName: "text.quote")
                        .font(.system(size: 10))
                        .foregroundStyle(Palette.muted)
                        .help("Selected text from \(passage.title)\n\(passage.text)")
                        .accessibilityLabel("Selected text from \(passage.title)")
                }
                Spacer(minLength: 6)
                if editing {
                    HStack(spacing: 4) {
                        action("checkmark", "Save to queue   ↩") { agent.commitQueueEdit() }
                        action("xmark", "Cancel edit   Esc") { agent.cancelQueueEdit() }
                    }
                } else {
                    HStack(spacing: 2) {
                        action("arrow.up", "Send now (interrupt)   ⌘↩") { agent.sendNow(item.id) }
                        action("pencil", "Edit in composer") { agent.edit(item.id) }
                        action("xmark", "Remove") { agent.unqueue(item.id) }
                    }
                    .opacity(hovering ? 1 : 0.6)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(editing ? Palette.ink.opacity(0.06) : Palette.ink.opacity(hovering ? 0.045 : 0)))
            .padding(.horizontal, 4)
            .onHover { hovering = $0 }
            .animation(Motion.quick, value: hovering)
        }

        private func action(_ icon: String, _ help: String, _ act: @escaping () -> Void) -> some View {
            Button(action: act) {
                Image(systemName: icon)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Palette.muted)
                    .frame(width: 22, height: 22)
                    .background(Palette.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(help)
        }
    }
}

/// On a page with a form, low in its corner: Codegraff offered to fill it
/// in, on this tab alone. It asks the page once it has loaded and settled,
/// and keeps out of the way — gone while Codegraff is already on this tab,
/// for good on this site once dismissed, and never where Codegraff is off.
struct FormPill: View {
    let browser: Browser
    @ObservedObject var tab: Tab
    @ObservedObject private var prefs: Preferences

    /// Sites told no, for as long as the app runs.
    @MainActor private static var dismissed: Set<String> = []

    @State private var fields = 0
    @State private var hovering = false
    @State private var gone = false
    /// The first time the pill shows on a page: a line over it saying what
    /// it does, once, for good.
    @AppStorage("hint.formPill", store: Store.settings) private var hinted = false

    init(browser: Browser, tab: Tab) {
        self.browser = browser
        self.tab = tab
        self.prefs = browser.prefs
    }

    private var host: String { tab.address?.host() ?? "" }

    private var shown: Bool {
        fields >= 3 && !gone && prefs.usesAgent && !tab.loading
            && browser.overlayState.agentPinnedTabID != tab.id
            && !FormPill.dismissed.contains(host)
    }

    var body: some View {
        Group {
            if shown {
                HStack(spacing: 0) {
                    Button {
                        hinted = true
                        browser.talk(about: tab, task: Browser.fillTask)
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "sparkle")
                                .font(.system(size: 11, weight: .semibold))
                            Text("Fill in with graff")
                                .font(.system(size: 12.5, weight: .medium))
                        }
                        .padding(.leading, 13)
                        .padding(.trailing, 8)
                        .frame(height: 32)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("graff fills in this form on this tab alone, asks for what it doesn't know, and doesn't submit it  ⌥⌘F")
                    Button {
                        FormPill.dismissed.insert(host)
                        gone = true
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 8.5, weight: .semibold))
                            .frame(width: 26, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .opacity(hovering ? 1 : 0.5)
                    .help("Not on this site")
                }
                .foregroundStyle(Palette.onAccent)
                .background(Capsule().fill(Palette.accent))
                .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
                .onHover { hovering = $0 }
                .overlay(alignment: .topTrailing) {
                    if !hinted {
                        Text("New: graff fills this form in on this tab, asks for what it doesn't know, and leaves submitting to you.")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.ink)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(width: 250, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(Palette.ground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1))
                            .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
                            .offset(y: -78)
                            .transition(.opacity)
                            .onTapGesture { hinted = true }
                            // Read once, then it's known.
                            .task {
                                try? await Task.sleep(nanoseconds: 9_000_000_000)
                                hinted = true
                            }
                    }
                }
                .padding(18)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Motion.settle, value: shown)
        // Asked once the page has loaded, and again a moment later for a
        // form that draws itself after.
        .task(id: "\(tab.id)|\(tab.address?.absoluteString ?? "")|\(tab.loading)") {
            fields = 0
            gone = false
            guard !tab.loading else { return }
            try? await Task.sleep(nanoseconds: 600_000_000)
            fields = await browser.fillable(in: tab)
            if fields < 3 {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                fields = await browser.fillable(in: tab)
            }
        }
    }
}
