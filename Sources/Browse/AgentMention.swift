import Foundation

/// One row in the composer's @ picker. Picking a group adds just the
/// members shown in its count, even if its membership changes meanwhile.
enum AgentMention: Identifiable {
    case tab(Tab)
    case group(TabGroup, [Tab])
    case history(History.Trace)

    var id: String {
        switch self {
        case .tab(let tab): return "tab-\(tab.id.uuidString)"
        case .group(let group, _): return "group-\(group.id.uuidString)"
        case .history(let trace): return "hist-\(trace.url.absoluteString)"
        }
    }

    @MainActor
    static func eligible(_ tab: Tab) -> Bool {
        !tab.shy && !tab.bench && tab.address != nil
    }

    @MainActor
    static func choices(
        for query: String, tabs: [Tab], groups: [TabGroup], history: History,
        attached: Set<UUID>, attachedHistory: Set<String>
    ) -> [AgentMention] {
        let limit = 7
        let raw = query.lowercased()
        let historyOnly = raw == "history" || raw.hasPrefix("history:")
        let needle = historyOnly ? String(raw.dropFirst("history:".count)) : raw
        var rows: [AgentMention] = []
        var partial: [AgentMention] = []
        var excluded = attachedHistory
        var members: [UUID: [Tab]] = [:]
        var matchingGroups = Set<UUID>()

        for tab in tabs {
            guard eligible(tab), let url = tab.address else { continue }
            // In the mixed picker an open page has a richer tab row. An
            // explicit @history request can still find that visit.
            if !historyOnly || attached.contains(tab.id) { excluded.insert(url.absoluteString) }
            guard !historyOnly, !attached.contains(tab.id) else { continue }
            if let group = tab.userGroupID { members[group, default: []].append(tab) }
            let title = needle.isEmpty ? "" : tab.label.lowercased()
            let host = needle.isEmpty ? "" : url.host()?.lowercased() ?? ""
            if needle.isEmpty || title == needle || host == needle {
                if rows.count < 5 { rows.append(.tab(tab)) }
            } else if title.contains(needle) || host.contains(needle) || url.absoluteString.lowercased().contains(needle) {
                if partial.count < 5 { partial.append(.tab(tab)) }
            } else {
                continue
            }
            if let group = tab.userGroupID { matchingGroups.insert(group) }
        }

        // Return on a page title should attach that page, even when it
        // belongs to a group. Prefer named groups over incidental matches.
        rows += partial.prefix(5 - rows.count)
        var named: [AgentMention] = []
        var related: [AgentMention] = []
        for group in groups {
            guard let tabs = members[group.id] else { continue }
            if needle.isEmpty || group.name.localizedCaseInsensitiveContains(needle) {
                named.append(.group(group, tabs))
                if named.count == 3 { break }
            } else if tabs.count > 1, matchingGroups.contains(group.id), related.count < 3 {
                related.append(.group(group, tabs))
            }
        }
        rows += (named + related).prefix(min(3, limit - rows.count))
        guard rows.count < limit else { return rows }

        let traces = needle.isEmpty ? history.recent() : history.everything(matching: needle)
        for trace in traces where excluded.insert(trace.url.absoluteString).inserted {
            rows.append(.history(trace))
            if rows.count == limit { break }
        }
        return rows
    }
}
