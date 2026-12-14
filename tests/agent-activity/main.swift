import Foundation

// Match just the recorded fields the summary reads. No WebKit, chat or profile.
enum Agent {
    struct Entry {
        enum Kind { case tool, page, plan, reply, thought }
        let kind: Kind
        var text = ""
        var key = ""
        var status = ""
    }
}

let first = "https://docs.example.test/item?ref=first#heading"
let second = "https://docs.example.test/item?ref=second#heading"
let longHost = String(repeating: "subdomain.", count: 6) + "example.test"
let summary = AgentActivitySummary([
    .init(kind: .page, text: "  Release\n   notes ", key: first),
    .init(kind: .tool, status: "pending"),
    .init(kind: .page, text: "A later read", key: first),
    .init(kind: .page, text: second, key: second),
    .init(kind: .page, text: String(repeating: "A", count: 180), key: "https://\(longHost)/"),
    .init(kind: .page, key: "file:///private/test"),
    .init(kind: .page, key: "https://user:password@example.test/"),
    .init(kind: .page, key: "not a URL"),
    .init(kind: .reply, key: "https://reply.example.test", status: "completed"),
    .init(kind: .thought, status: "in_progress"),
    .init(kind: .plan),
    .init(kind: .tool, status: "completed"),
    .init(kind: .tool, status: "failed"),
    .init(kind: .tool, status: "in_progress")
])
precondition(summary.sources.map(\.id) == [first, second, "https://\(longHost)/"])
precondition(summary.sources[0].menuLabel == "docs.example.test · Release notes")
precondition(summary.sources[1].menuLabel == "docs.example.test")
precondition(summary.sources[2].menuLabel.contains("example.test"))
precondition(summary.sources[2].menuLabel.count < 100)
precondition(summary.completed == 1 && summary.pending == 1 && summary.running == 1)
precondition(summary.toolStatus == "1 running · 1 pending")
precondition(AgentActivitySummary([]).toolStatus == nil)
precondition(AgentActivitySummary([.init(kind: .tool, status: "failed")]).completed == 0)
print("PASS agent source order, exact destination, compact labels and truthful tool counts")
