import SwiftUI

/// Everywhere you have been, and everything you have kept. Two lists in the
/// same white-and-hairline panel as the rest, and in both cases the point is
/// as much being able to remove a line as to read one.

enum When {
    private static let ago: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    static func said(_ date: Date) -> String {
        ago.localizedString(for: date, relativeTo: Date())
    }

    private static let hour: DateFormatter = {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter
    }()

    private static let plain: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "d MMMM"
        return formatter
    }()

    /// The time of day. Once a list is grouped by day, that is all a row needs.
    static func clock(_ date: Date) -> String { hour.string(from: date) }

    static func day(_ date: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        return plain.string(from: date)
    }
}

struct HistoryPanel: View {
    @ObservedObject var browser: Browser

    @FocusState private var hunting: Bool
    @State private var traces: [History.Trace] = []
    /// The list as drawn: each day's name, then its pages. Worked out when
    /// the history or the search changes, not each time the panel is drawn.
    @State private var lines: [Listed] = []
    private var clearing: Bool { browser.recallMode == .clearing }
    @State private var bringing = false

    /// Another browser's history into this one, then the list again.
    private func bring(from source: ImportSource) {
        browser.unlock(source) {
            bringing = true
            browser.takePlaces(from: source) { count in
                bringing = false
                // Nothing at all is most often macOS keeping the other browser's
                // folder shut, not an empty history.
                browser.announce(count == 0
                    ? "Nothing came from \(source.name) — if macOS asked about other apps' data, allow it and try again"
                    : "\(count) places from \(source.name)")
                refresh()
            }
        }
    }

    var body: some View {
        Plate("History", width: 600, close: { browser.recalling = false }) {
            VStack(alignment: .leading, spacing: 14) {
                Hunt(text: $browser.recallHunt, prompt: "Search everywhere you have been", focus: $hunting)

                if traces.isEmpty && (!browser.recallHunt.isEmpty || browser.ghosts.isEmpty) {
                    Card { Nothing(browser.recallHunt.isEmpty ? "Nothing yet." : "Nothing matches.") }
                } else {
                    // Lazy: only the lines in view are made. Two thousand of
                    // them, each with its icon, took the panel a third of a
                    // second to open, and scrolling redrew them all.
                    ScrollView(showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            if browser.recallHunt.isEmpty, !browser.ghosts.isEmpty {
                                let closed = Array(browser.ghosts.suffix(5).reversed())
                                Caption("Recently Closed")
                                    .padding(.bottom, 6)
                                Card {
                                    ForEach(Array(closed.enumerated()), id: \.element.id) { index, ghost in
                                        if index > 0 { Rule() }
                                        GhostRow(ghost: ghost) {
                                            browser.recalling = false
                                            browser.reopen(ghost)
                                        }
                                    }
                                }
                                if !lines.isEmpty {
                                    Spacer().frame(height: 14)
                                }
                            }
                            ForEach(lines) { line in
                                switch line.kind {
                                case .day(let day):
                                    Caption(day)
                                        .padding(.top, line.id == lines.first?.id ? 0 : 14)
                                        .padding(.bottom, 6)
                                case .trace(let trace, let first, let last):
                                    VStack(spacing: 0) {
                                        if !first { Rule() }
                                        Row(
                                            trace: trace,
                                            go: {
                                                let flags = NSApp.currentEvent?.modifierFlags ?? []
                                                if flags.contains(.command) {
                                                    let foreground = !flags.contains(.shift)
                                                    if foreground { browser.recalling = false }
                                                    browser.open(trace.url, foreground: foreground, from: browser.active)
                                                } else {
                                                    browser.recalling = false
                                                    browser.visit(trace.url)
                                                }
                                            },
                                            forget: {
                                                browser.history.forget(trace.key)
                                                refresh()
                                            }
                                        )
                                    }
                                    // A day's card, drawn a line at a time.
                                    .background(Palette.ground)
                                    .clipShape(Slice(first: first, last: last))
                                    // The card's outline, reaching a point past the lines it
                                    // shares with its neighbours and cut to its own: only
                                    // its sides, and its rounded top or bottom, remain.
                                    .overlay(
                                        Slice(first: first, last: last)
                                            .strokeBorder(Palette.hairline, lineWidth: 1)
                                            .padding(.top, first ? 0 : -1)
                                            .padding(.bottom, last ? 0 : -1)
                                            .clipped()
                                    )
                                }
                            }
                        }
                        .padding(.bottom, 2)
                    }
                    .frame(maxHeight: 420)
                }
            }
        } foot: {
            if clearing {
                sweeps
            } else {
                HStack(spacing: 8) {
                    Text(traces.count == 1 ? "1 page" : "\(traces.count) pages")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.muted)
                    Spacer()
                    // Another browser's history — every profile of it, merged
                    // into this one. A menu, not a pill each: a Mac can have
                    // half a dozen of them.
                    if bringing {
                        Text("Bringing it in…")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.muted)
                    } else {
                        Menu {
                            ForEach(ImportSource.present()) { source in
                                Button(source.name) { bring(from: source) }
                            }
                            Divider()
                            Button("Safari or a File…") { browser.importExport { _ in refresh() } }
                        } label: {
                            Text("Bring In History")
                                .font(.system(size: 11.5))
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                    Pill("Clear…") { withAnimation(Motion.settle) { browser.recallMode = .clearing } }
                }
            }
        }
        .animation(Motion.settle, value: clearing)
        .onAppear {
            hunting = true
            refresh()
        }
        .onChange(of: browser.recallHunt) { _, _ in refresh() }
    }

    /// Three separate things, worded so nobody has to guess which one signs
    /// them out of their bank.
    private var sweeps: some View {
        VStack(alignment: .leading, spacing: 10) {
            Card {
                Line("History", "Everywhere you have been") {
                    Pill("Clear") {
                        browser.clearHistory()
                        refresh()
                        withAnimation(Motion.settle) { browser.recallMode = .history }
                    }
                }
                Rule()
                Line("Cookies and sign-ins", "Signs you out of every site") {
                    Pill("Sign out of everything") { browser.clearSites() }
                }
                Rule()
                Line("Cache", "Only what was fetched to draw pages") {
                    Pill("Clear") { browser.clearCache() }
                }
            }
            HStack {
                Spacer()
                Pill("Back") { withAnimation(Motion.settle) { browser.recallMode = .history } }
            }
        }
        .transition(.opacity)
    }

    private func refresh() {
        traces = browser.history.everything(matching: browser.recallHunt)
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: traces) { calendar.startOfDay(for: $0.last) }
        var made: [Listed] = []
        for day in grouped.keys.sorted(by: >) {
            let rows = grouped[day]!.sorted { $0.last > $1.last }
            made.append(Listed(id: "day " + day.description, kind: .day(When.day(day))))
            for (index, trace) in rows.enumerated() {
                made.append(Listed(id: trace.id, kind: .trace(trace, first: index == 0, last: index == rows.count - 1)))
            }
        }
        lines = made
    }

    /// One line of the list: a day's name, or a page under it.
    struct Listed: Identifiable {
        enum Kind {
            case day(String)
            case trace(History.Trace, first: Bool, last: Bool)
        }
        let id: String
        let kind: Kind
    }

    /// A slice of a card: rounded at the top on its first line and at the
    /// bottom on its last, as the whole card would be.
    struct Slice: InsettableShape {
        let first: Bool
        let last: Bool
        var inset: CGFloat = 0

        func path(in rect: CGRect) -> Path {
            let radius: CGFloat = 11 - inset
            let top = first ? radius : 0, bottom = last ? radius : 0
            return UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom, bottomTrailingRadius: bottom, topTrailingRadius: top, style: .continuous)
                .path(in: rect.insetBy(dx: inset, dy: inset))
        }

        func inset(by amount: CGFloat) -> Slice {
            var copy = self
            copy.inset += amount
            return copy
        }
    }

    /// One line. A title, where it came from, and when — the three things you
    /// scan for, in the order you scan them.
    private struct Row: View {
        let trace: History.Trace
        let go: () -> Void
        let forget: () -> Void

        @State private var hovering = false

        var body: some View {
            HStack(spacing: 12) {
                Mark(icon: Favicons.shared.cached(trace.url.host()?.lowercased() ?? ""),
                     letter: trace.key.first.map { String($0).uppercased() } ?? "•", size: 16)
                VStack(alignment: .leading, spacing: 2) {
                    Text(trace.title.isEmpty ? trace.key : trace.title)
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                    Text(trace.key)
                        .font(.system(size: 11.5))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 8)
                // Fixed-slot ZStack keeps row height and title width invariant
                // across hover (zero list shake; verified by Browse.HoverStability).
                ZStack(alignment: .trailing) {
                    Quick("Remove", tint: .red.opacity(0.75), act: forget)
                        .opacity(hovering ? 1 : 0)
                        .allowsHitTesting(hovering)
                    Text(When.clock(trace.last))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Palette.muted)
                        .monospacedDigit()
                        .opacity(hovering ? 0 : 1)
                        .allowsHitTesting(false)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(hovering ? Palette.hover : .clear)
            .contentShape(Rectangle())
            .onTapGesture(perform: go)
            .onHover { hovering = $0 }
            .animation(Motion.quick, value: hovering)
        }
    }
}

struct DownloadsPanel: View {
    @ObservedObject var browser: Browser
    @ObservedObject var loot: Loot
    @FocusState private var hunting: Bool

    private var filteredActive: [ActiveDownload] {
        let q = browser.downloadsHunt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return loot.active }
        return loot.active.filter {
            $0.name.localizedCaseInsensitiveContains(q) || $0.from.localizedCaseInsensitiveContains(q)
        }
    }

    private var filteredKept: [Keep] {
        let q = browser.downloadsHunt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return loot.kept }
        return loot.kept.filter {
            $0.name.localizedCaseInsensitiveContains(q) || $0.from.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        Plate("Downloads", width: 560, close: { browser.hoarding = false }) {
            VStack(alignment: .leading, spacing: 14) {
                if !loot.active.isEmpty || !loot.kept.isEmpty {
                    Hunt(text: $browser.downloadsHunt, prompt: "Search downloads", focus: $hunting)
                }

                if filteredActive.isEmpty && filteredKept.isEmpty {
                    Card {
                        Nothing((loot.active.isEmpty && loot.kept.isEmpty) ? "Nothing downloaded yet." : "Nothing matches.")
                    }
                } else {
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 12) {
                            if !filteredActive.isEmpty {
                                VStack(alignment: .leading, spacing: 6) {
                                    Caption("In Progress")
                                    Card {
                                        ForEach(Array(filteredActive.enumerated()), id: \.element.id) { index, entry in
                                            if index > 0 { Rule() }
                                            ActiveRow(
                                                entry: entry,
                                                cancel: { browser.cancelDownload(entry) },
                                                resumeOrRetry: {
                                                    if case .failed(_, let canResume) = entry.state, canResume {
                                                        browser.resumeDownload(entry)
                                                    } else {
                                                        browser.retryDownload(entry)
                                                    }
                                                },
                                                dismiss: { loot.dismiss(entry) }
                                            )
                                        }
                                    }
                                }
                            }

                            if !filteredKept.isEmpty {
                                VStack(alignment: .leading, spacing: 6) {
                                    if !filteredActive.isEmpty {
                                        Caption("Completed")
                                    }
                                    Card {
                                        ForEach(Array(filteredKept.enumerated()), id: \.element.id) { index, keep in
                                            if index > 0 { Rule() }
                                            Row(
                                                keep: keep,
                                                open: { loot.open(keep) },
                                                reveal: { loot.reveal(keep) },
                                                forget: { loot.forget(keep) }
                                            )
                                        }
                                    }
                                }
                            }
                        }
                        .padding(.bottom, 2)
                    }
                    .frame(maxHeight: 420)
                }
            }
        } foot: {
            HStack(spacing: 8) {
                if loot.kept.isEmpty {
                    HStack(spacing: 4) {
                        Text("Files land in")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.muted)
                        FolderLink(folder: browser.downloadsFolder)
                    }
                } else {
                    Text("Clearing the list leaves the files where they are")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.muted)
                }
                Spacer()
                if !loot.kept.isEmpty {
                    FolderLink(folder: browser.downloadsFolder, pill: true)
                    Pill("Clear list") { loot.forgetAll() }
                }
            }
        }
        .onAppear {
            if !loot.active.isEmpty || !loot.kept.isEmpty { hunting = true }
        }
    }

    private struct ActiveRow: View {
        @ObservedObject var entry: ActiveDownload
        let cancel: () -> Void
        let resumeOrRetry: () -> Void
        let dismiss: () -> Void

        var body: some View {
            HStack(spacing: 12) {
                Image(systemName: isFailed ? "exclamationmark.arrow.trianglehead.2.clockwise.rotate.90" : "arrow.down.circle")
                    .font(.system(size: 14, weight: .regular))
                    .foregroundStyle(isFailed ? Palette.unsafe : Palette.accent)
                    .frame(width: 18)

                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.name)
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    let subtitle = entry.from.isEmpty ? entry.progressText : "\(entry.from) · \(entry.progressText)"
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(isFailed ? Palette.unsafe : Palette.muted)
                        .lineLimit(1)

                    if case .running = entry.state {
                        ProgressView(value: entry.totalBytes > 0 ? entry.fraction : nil)
                            .progressViewStyle(.linear)
                            .controlSize(.small)
                            .tint(Palette.accent)
                            .padding(.top, 1)
                    }
                }

                Spacer(minLength: 8)

                switch entry.state {
                case .running:
                    Quick("Cancel", tint: Palette.muted, act: cancel)
                case .failed(_, let canResume):
                    HStack(spacing: 6) {
                        Quick(canResume ? "Resume" : "Retry", act: resumeOrRetry)
                        Quick("Dismiss", tint: Palette.muted, act: dismiss)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }

        private var isFailed: Bool {
            if case .failed = entry.state { return true }
            return false
        }
    }

    private struct FolderLink: View {
        let folder: URL
        var pill: Bool = false
        @State private var hovering = false

        var body: some View {
            Button {
                NSWorkspace.shared.open(folder)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "folder")
                        .font(.system(size: 11))
                    Text(folder.lastPathComponent)
                        .underline(!pill && hovering)
                }
                .font(.system(size: 12, weight: pill ? .medium : .regular))
                .foregroundStyle(hovering ? Palette.ink : Palette.muted)
                .padding(.horizontal, pill ? 9 : 0)
                .padding(.vertical, pill ? 4 : 0)
                .background {
                    if pill {
                        Capsule().fill(hovering ? Palette.hover : Palette.wash)
                    }
                }
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help("Open downloads folder: \(folder.path)")
        }
    }

    private struct Row: View {
        let keep: Keep
        let open: () -> Void
        let reveal: () -> Void
        let forget: () -> Void

        @State private var hovering = false

        var body: some View {
            HStack(spacing: 12) {
                Image(systemName: keep.stillThere ? "doc" : "doc.badge.ellipsis")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(keep.stillThere ? Palette.muted : Palette.faint)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(keep.name)
                            .font(.system(size: 13))
                            .foregroundStyle(keep.stillThere ? Palette.ink : Palette.faint)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if !keep.stillThere {
                            Text("Missing from disk")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(Palette.unsafe)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Palette.unsafe.opacity(0.12), in: Capsule())
                        }
                    }
                    let parts = [keep.from, keep.formattedSize ?? "", When.said(keep.date)].filter { !$0.isEmpty }
                    Text(parts.joined(separator: " · "))
                        .font(.system(size: 11.5))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                // Fixed-slot opacity keeps row height invariant on hover.
                HStack(spacing: 6) {
                    if keep.stillThere { Quick("Show in Finder", act: reveal) }
                    Quick("Remove", tint: .red.opacity(0.75), act: forget)
                }
                .opacity(hovering ? 1 : 0)
                .allowsHitTesting(hovering)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(hovering ? Palette.hover : .clear)
            .contentShape(Rectangle())
            .onTapGesture { if keep.stillThere { open() } }
            .onHover { hovering = $0 }
            .animation(Motion.quick, value: hovering)
        }
    }
}

private struct GhostRow: View {
    let ghost: Browser.Ghost
    let reopen: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 10) {
            if let url = ghost.url {
                let host = url.host()?.lowercased() ?? ""
                Mark(icon: Favicons.shared.cached(host), letter: String(host.replacingOccurrences(of: "www.", with: "").prefix(1)).uppercased(), size: 16)
            } else { Image(systemName: "bubble.left") }
            Text(ghost.label)
                .font(.system(size: 13))
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
                .truncationMode(.tail)
            Text(ghost.url.map { Address.pretty($0) } ?? "Chat")
                .font(.system(size: 11.5))
                .foregroundStyle(Palette.muted)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Quick("Reopen", act: reopen)
                .opacity(hovering ? 1 : 0)
                .allowsHitTesting(hovering)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(hovering ? Palette.hover : .clear)
        .contentShape(Rectangle())
        .onTapGesture(perform: reopen)
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
    }
}
