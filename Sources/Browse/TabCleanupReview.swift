import SwiftUI
import WebKit

private extension Browser {
    func cleanupSuggestions() -> [TabCleanup.Suggestion]? {
        guard active != nil else { return nil }
        var protected = Set<Tab.ID>()
        for session in loadedAgents {
            guard let inUse = session.tabsProtectedFromCleanup else { return nil }
            protected.formUnion(inUse)
        }
        let openers = Set(tabs.compactMap(\.opener))
        let pages = tabs.compactMap { tab -> TabCleanup.Page? in
            guard !tab.shy, !tab.bench, !tab.popup, tab.opener == nil, tab.held == nil,
                  let url = tab.address, !tab.loading, tab.failure == nil,
                  !tab.hasSignInPage, !Tab.isAuthorization(url) else { return nil }
            let keep = tab.id == activeID || tab.pin != nil
            if !keep {
                guard !protected.contains(tab.id), !openers.contains(tab.id),
                      !tab.isAgentTab, tab.name == nil, tab.userGroupID == nil,
                      split?.has(tab.id) != true, tab.id != floating, !tab.floating,
                      !tab.typing, !tab.immersed, !tab.reader, !tab.noisy, !tab.muted,
                      !tab.canGoBack, !tab.canGoForward, !sleepingTabs.contains(tab.id),
                      heldDialogs[tab.id]?.isEmpty != false,
                      SidePanelPages.shared.bound(to: tab.id, in: self) == nil else { return nil }
                if let web = tab.built {
                    guard awake(because: tab) == nil, !web.isLoading,
                          web.url == url, tab.committed == url,
                          web.backForwardList.currentItem?.url == url,
                          !web.canGoBack, !web.canGoForward else { return nil }
                } else if !tab.asleep {
                    return nil
                }
            }
            return .init(id: tab.id, url: url, title: tab.label, touched: tab.touched,
                         keep: keep, view: tab.built.map { ObjectIdentifier($0) })
        }
        return TabCleanup.suggestions(pages)
    }

    /// Check only proposed pages, in the browser's isolated world. A missing
    /// relay, an uninspectable frame or a stalled process means keep the tab.
    /// Sleeping tabs have no live document. Never build one for this review.
    func checkedForCleanup(_ proposals: [TabCleanup.Suggestion]) async -> [TabCleanup.Suggestion] {
        let wanted = Set(proposals.map(\.id))
        let live = tabs.filter { wanted.contains($0.id) && $0.built != nil }
        guard !live.isEmpty else { return proposals }
        return await withCheckedContinuation { continuation in
            var waiting = Set(live.map(\.id))
            var safe = wanted.subtracting(waiting)
            func finish() {
                continuation.resume(returning: proposals.filter { safe.contains($0.id) })
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                guard !waiting.isEmpty else { return }
                waiting.removeAll()
                finish()
            }
            for tab in live {
                let id = tab.id
                tab.built?.evaluateInSearch(TabCleanup.pageSafeToClose) { answer in
                    guard waiting.remove(id) != nil else { return }
                    if answer as? Bool == true { safe.insert(id) }
                    if waiting.isEmpty { finish() }
                }
            }
        }
    }
}

struct TabCleanupReview: View {
    private(set) static weak var host: NSWindow?
    let browser: Browser
    @Environment(\.dismiss) private var dismiss
    @State private var suggestions: [TabCleanup.Suggestion] = []
    @State private var selected: Set<UUID> = []
    @State private var busy = true
    @State private var applying = false
    @State private var cancelled = false
    @State private var message = "No duplicate or unused tabs to close."

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Clean Up Tabs")
                .font(.system(size: 19, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text("Choose tabs to close in this space. One copy of each duplicate stays open.")
                .foregroundStyle(Palette.muted)
            Divider()
            if busy {
                ProgressView("Checking tabs…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if suggestions.isEmpty {
                Text(message)
                    .foregroundStyle(Palette.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        section("Duplicate tabs", rows: suggestions.filter { $0.duplicateOf != nil })
                        section("Unused for at least \(TabCleanup.unusedDays) days this session",
                                rows: suggestions.filter { $0.duplicateOf == nil })
                    }
                }
            }
            Divider()
            HStack {
                if !suggestions.isEmpty {
                    Text("Select up to \(TabCleanup.limit) tabs.\n\(reopenHint)")
                        .font(.callout)
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button(suggestions.isEmpty && !busy ? "Done" : "Cancel") {
                    cancelled = true
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                if !suggestions.isEmpty {
                    Button(closeLabel, role: .destructive) {
                        busy = true
                        applying = true
                    }
                    .disabled(selected.isEmpty || busy)
                }
            }
        }
        .padding(22)
        .frame(width: 550, height: 384)
        .background(Palette.ground)
        .background(WindowSetup { Self.host = $0 })
        .interactiveDismissDisabled(applying && busy)
        .onDisappear { Self.host = nil }
        .task(id: applying) { await checkTabs() }
    }

    private var closeLabel: String {
        if selected.isEmpty { return "Close Selected" }
        return selected.count == 1 ? "Close 1 Tab" : "Close \(selected.count) Tabs"
    }

    private var reopenHint: String {
        if let key = ShortcutStore.shared.key(for: .reopenTab)?.display {
            return "Press \(key) once per tab to reopen its address."
        }
        return "Use File › Reopen Closed Tab once per address."
    }

    @ViewBuilder private func section(_ title: String, rows: [TabCleanup.Suggestion]) -> some View {
        if !rows.isEmpty {
            HStack {
                Text(title).fontWeight(.semibold).accessibilityAddTraits(.isHeader)
                Spacer()
                let all = rows.allSatisfy { selected.contains($0.id) }
                if all || selected.union(rows.map(\.id)).count <= TabCleanup.limit {
                    Button(all ? "Deselect All" : "Select All") {
                        if all { selected.subtract(rows.map(\.id)) }
                        else { selected.formUnion(rows.map(\.id)) }
                    }
                    .buttonStyle(.link)
                }
            }
            ForEach(rows) { row in
                Toggle(isOn: Binding(get: { selected.contains(row.id) }, set: { on in
                    if on { selected.insert(row.id) } else { selected.remove(row.id) }
                })) {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.page.title).foregroundStyle(Palette.ink)
                            Text(row.page.url.absoluteString)
                                .truncationMode(.middle)
                                .foregroundStyle(Palette.muted)
                                .font(.caption)
                        }
                        Spacer()
                        Text(row.page.touched.formatted(.relative(presentation: .named)))
                            .foregroundStyle(Palette.muted)
                            .font(.callout)
                            .fixedSize()
                    }
                    .lineLimit(1)
                }
                .toggleStyle(.checkbox)
                .help(row.page.url.absoluteString)
                .disabled(!selected.contains(row.id) && selected.count >= TabCleanup.limit)
            }
        }
    }

    private func checkTabs() async {
        let proposals = browser.cleanupSuggestions()
        let pending = applying
            ? TabCleanup.approved(suggestions, selected: selected, current: proposals ?? [])
            : proposals ?? []
        let checked = await browser.checkedForCleanup(pending)
        guard !cancelled, !Task.isCancelled, browser.tabSwitcher == .grid else { return }
        let fresh = browser.cleanupSuggestions()
        let byID = Dictionary(uniqueKeysWithValues: (fresh ?? []).map { ($0.id, $0) })
        let valid = checked.filter { byID[$0.id] == $0 }
        if applying {
            let ids = Set(valid.map(\.id))
            let closing = browser.tabs.filter { ids.contains($0.id) }
            for tab in closing.reversed() { browser.close(tab) }
            if !closing.isEmpty {
                browser.tabSwitcherState.selectedID = browser.activeID
                let count = closing.count == 1 ? "Closed one tab." : "Closed \(closing.count) tabs."
                browser.announce("\(count) \(reopenHint)")
                dismiss()
                return
            }
            message = "These tabs changed during review. No tabs were closed."
        } else if proposals == nil || fresh == nil {
            message = "Try again when graff finishes working."
        }
        suggestions = valid
        busy = false
    }
}
