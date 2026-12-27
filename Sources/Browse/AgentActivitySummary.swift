import Foundation

/// An ACP plan belongs to one question. Stop at the latest question so a
/// follow-up never inherits a previous turn's checklist, even briefly.
struct AgentPlanProgress: Identifiable {
    let id: UUID
    let items: [TodoItem]
    let completed: Int
    var fraction: CGFloat { CGFloat(completed) / CGFloat(items.count) }

    /// A tool call includes its proposed list before graff accepts the write.
    static func latest(in entries: ArraySlice<Agent.Entry>) -> [TodoItem]? {
        entries.last {
            $0.kind == .plan || ($0.kind == .tool && $0.todo != nil && $0.status == "completed")
        }?.todo
    }

    init?(_ entries: [Agent.Entry], live: Bool) {
        guard live, let question = entries.lastIndex(where: { $0.kind == .you }),
              let items = Self.latest(in: entries[question...]), !items.isEmpty else { return nil }
        id = entries[question].id
        self.items = items
        completed = items.lazy.filter(\.done).count
    }
}

/// A turn's recorded pages outlive the agent's open windows. Keep their
/// first-seen order and exact destinations, even on the same site.
struct AgentActivitySummary {
    struct Source: Identifiable {
        let url: URL
        let host: String
        let title: String
        var id: String { url.absoluteString }

        var menuLabel: String {
            let site = host.count > 40 ? String(host.prefix(16)) + "…" + String(host.suffix(23)) : host
            guard !title.isEmpty, title != host else { return site }
            return site + " · " + (title.count > 56 ? String(title.prefix(55)) + "…" : title)
        }
    }

    private(set) var sources: [Source] = []
    private(set) var running = 0
    private(set) var pending = 0
    private(set) var completed = 0
    private(set) var latestThinking: Agent.Entry?
    private(set) var search: Agent.Entry?

    init(_ entries: [Agent.Entry]) {
        var seen = Set<String>()
        for entry in entries {
            if entry.kind == .thought {
                latestThinking = entry
            } else if entry.kind == .tool {
                // A parallel read should not displace an active search.
                if entry.step?.isWebSearch == true,
                   entry.status == "in_progress" || (entry.status == "completed" && search?.status != "in_progress") {
                    search = entry
                }
                switch entry.status {
                case "in_progress": running += 1
                case "pending": pending += 1
                case "completed": completed += 1
                default: break
                }
            } else if entry.kind == .page,
                      let url = URL(string: entry.key),
                      let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                      let host = url.host(), !host.isEmpty, url.user == nil, url.password == nil,
                      seen.insert(url.absoluteString).inserted {
                let text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let title = text.contains("://") ? "" : text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                sources.append(Source(url: url, host: host, title: title))
            }
        }
    }

    var toolStatus: String? {
        if running > 0, pending > 0 { return "\(running) running · \(pending) pending" }
        if running > 0 { return running == 1 ? "1 tool running" : "\(running) tools running" }
        if pending > 0 { return pending == 1 ? "1 tool pending" : "\(pending) tools pending" }
        return nil
    }
}
