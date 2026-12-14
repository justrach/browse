import Foundation

// Synthetic inputs only. The picker needs no web views, profile or agent.
struct TabGroup {
    let id = UUID()
    let name: String
}
@MainActor struct Tab {
    let id = UUID()
    let label: String
    let address: URL?
    let userGroupID: UUID?
    var shy = false
    var bench = false
}
@MainActor final class History {
    struct Trace { let url: URL }
    var visits: [Trace] = []
    var reads = 0
    func recent() -> [Trace] { reads += 1; return Array(visits.prefix(8)) }
    func everything(matching query: String) -> [Trace] {
        reads += 1
        return visits.filter { $0.url.absoluteString.contains(query) }
    }
}

@main struct Checks {
    @MainActor static func main() {
        let team = TabGroup(name: "Research")
        let plan = Tab(label: "Pricing", address: URL(string: "https://example.org/pricing"), userGroupID: team.id)
        let notes = Tab(label: "Notes", address: URL(string: "https://example.org/notes"), userGroupID: team.id)
        let blank = Tab(label: "New tab", address: nil, userGroupID: team.id)
        let history = History()
        let old = URL(string: "https://example.org/archive")!
        history.visits = [plan.address!, notes.address!, old, old].map(History.Trace.init)
        let hidden = Tab(label: "Hidden", address: URL(string: "https://example.org/secret"), userGroupID: team.id, shy: true)
        let fixture = Tab(label: "Fixture", address: URL(string: "https://example.org/fixture"), userGroupID: team.id, bench: true)
        var tabs = [plan, notes, blank, hidden, fixture]
        var groups = [team]
        func rows(_ query: String, attached: Set<UUID> = [], historyURLs: Set<String> = []) -> [AgentMention] {
            AgentMention.choices(for: query, tabs: tabs, groups: groups, history: history,
                                 attached: attached, attachedHistory: historyURLs)
        }
        let match = rows("PRIcing")
        precondition(rows("hidden").isEmpty && rows("fixture").isEmpty)
        precondition(match.map(\.id) == [AgentMention.tab(plan).id, AgentMention.group(team, []).id])
        guard case .group(_, let members) = rows("research", attached: [plan.id]).first else {
            fatalError("A named group should be available even with one remaining page")
        }
        precondition(members.map(\.id) == [notes.id], "Attached and blank tabs must stay out of the count")
        precondition(rows("", attached: [plan.id]).compactMap { row -> URL? in
            if case .history(let trace) = row { return trace.url }
            return nil
        } == [old], "Mixed results must not duplicate open, attached or repeated visits")
        precondition(rows("history").count == 3, "Explicit history must still include open pages")
        precondition(rows("history:pricing").map(\.id) == [AgentMention.history(history.visits[0]).id])
        precondition(rows("history:pricing", attached: [plan.id]).isEmpty)
        precondition(rows("history:archive", historyURLs: [old.absoluteString]).isEmpty)

        groups += [TabGroup(name: "Design"), TabGroup(name: "Billing")]
        tabs.insert(contentsOf: (0..<8).map {
            Tab(label: "Pricing \($0)", address: URL(string: "https://example.org/\($0)"), userGroupID: groups[$0 % 3].id)
        }, at: 0)
        history.reads = 0
        let crowded = rows("pricing")
        precondition(crowded.count == 7 && crowded.first?.id == AgentMention.tab(plan).id,
                     "An exact title must survive the five-tab cut, with at most seven rows total")
        precondition(history.reads == 0, "A full picker should skip the history lookup")
        precondition(rows("history:pricing").count == 1)
        print("PASS @ picker ranking, group counts, deduplication, history and row limits")
    }
}
