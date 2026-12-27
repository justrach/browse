import Foundation

// Match just the recorded fields the summary and step labels read.
enum Agent {
    struct Entry {
        enum Kind { case you, tool, page, plan, reply, thought }
        var id = UUID()
        let kind: Kind
        var text = ""
        var key = ""
        var status = ""
        var act = ""
        var step: Step?
        var todo: [TodoItem]?
    }
}

let list = Steps.plan(["entries": [
    ["content": " Check sources ", "status": "completed"],
    ["content": "Verify dates", "status": "in_progress"],
    ["content": "Compare options", "status": "pending"],
    ["content": "  ", "status": "completed"],
    ["status": "completed"]
]])
precondition(list.count == 3 && list.first?.text == "Check sources")
precondition(list.map(\.done) == [true, false, false])
precondition(list.filter { $0.inProgress == true }.map(\.text) == ["Verify dates"])
let old = try JSONDecoder().decode(TodoItem.self, from: Data(#"{"text":"Check sources","done":true}"#.utf8))
precondition(old == list.first)
var turn = [Agent.Entry(kind: .you), Agent.Entry(kind: .plan, todo: list), Agent.Entry(kind: .tool)]
let progress = AgentPlanProgress(turn, live: true)
precondition(progress?.completed == 1 && progress?.fraction == CGFloat(1) / 3)
precondition(progress?.id == turn[0].id)
precondition(AgentPlanProgress(turn, live: false) == nil)
turn[1].todo = Steps.plan(["entries": [["content": "Done", "status": "completed"]]])
precondition(AgentPlanProgress(turn, live: true)?.fraction == 1)
turn.append(.init(kind: .you))
precondition(AgentPlanProgress(turn, live: true) == nil)
turn.append(.init(kind: .plan, todo: [TodoItem(text: "Next", done: false)]))
precondition(AgentPlanProgress(turn, live: true)?.fraction == 0)
turn.append(.init(kind: .plan, todo: []))
precondition(AgentPlanProgress(turn, live: true) == nil)
print("PASS task progress counts only completed steps in the latest live plan and reads saved lists")

let write: [String: Any] = [
    "_meta": ["graff/toolName": "todo_write"],
    "rawInput": ["todos": [
        ["content": "Check sources", "status": "completed"],
        ["content": "Verify dates", "status": "in_progress"],
        ["content": "Compare options", "status": "pending"],
        ["content": "Cancelled", "status": "cancelled"]
    ]]
]
let call = Agent.Entry(kind: .tool, status: "in_progress", step: Steps.typed(write), todo: Steps.todoWrite(write))
precondition(call.step?.kind == .todo && call.todo == list)
precondition(Steps.todoWrite(["rawInput": [:]]) == nil)
var toolTurn = [Agent.Entry(kind: .you), call]
precondition(AgentPlanProgress(toolTurn, live: true) == nil)
toolTurn[1].status = "completed"
let firstPlan = AgentPlanProgress(toolTurn, live: true)
precondition(firstPlan?.items == list)
toolTurn.append(.init(kind: .tool, status: "failed", todo: [TodoItem(text: "Next", done: true)]))
precondition(AgentPlanProgress(toolTurn, live: true)?.items == list)
toolTurn[2].status = "completed"
let revised = AgentPlanProgress(toolTurn, live: true)
precondition(revised?.id == firstPlan?.id && revised?.fraction == 1)
toolTurn.append(.init(kind: .tool, status: "completed", todo: []))
precondition(AgentPlanProgress(toolTurn, live: true) == nil)
print("PASS only accepted todo_write updates change the active checklist")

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

// graff normally puts the URL or MCP identifier in title, without prose.
func browserStep(_ tool: String, _ title: String, _ input: [String: String] = [:]) -> Step {
    Steps.typed(["_meta": ["graff/toolName": "mcp__browse__" + tool], "title": title, "rawInput": input])
}

let open = browserStep("open", first)
precondition(open.shown == "Opening docs.example.test")
precondition(open.browserStatus(completed: true) == "Opened docs.example.test")
let go = browserStep("go", "mcp__browse__go", ["url": "https://www.iana.org/help/example-domains?test=1"])
precondition(go.shown == "Going to iana.org")
precondition(go.browserStatus(completed: true) == "Went to iana.org")
let links = browserStep("links", "mcp__browse__links", ["page": "p3"])
precondition(links.browserPage == 3)
precondition(links.browserStatus(page: URL(string: first)) == "Checking links on docs.example.test")
let read = browserStep("read_markdown", "mcp__browse__read_markdown", ["page": "p3"])
precondition(read.browserStatus(page: URL(string: second), completed: true) == "Read docs.example.test")
precondition(browserStep("read", "mcp__browse__read", ["page": "active"]).browserPage == nil)
precondition(browserStep("open", "file:///private/test").shown == "Opening a page")
precondition(browserStep("open", "https://user:password@example.test/").shown == "Opening a page")
precondition(browserStep("search", "raw search query").shown == "Searching the web")
let query = browserStep("search", "hidden tool title", ["query": "National Gallery\n  opening hours"])
precondition(query.shown == "Searching “National Gallery opening hours”")
precondition(query.browserStatus(completed: true) == "Searched “National Gallery opening hours”")
precondition(browserStep("search", "private", ["query": "museum", "progress": "Checking  Friday\nhours"]).progress == "Checking Friday hours")
precondition(browserStep("read_pages", "private", ["progress": "Checking last entry"]).progress == "Checking last entry")
precondition(browserStep("read_pages", "private", ["progress": first]).progress == nil)
precondition(browserStep("read", "private", ["progress": "unrelated"]).progress == nil)
let parallel = AgentActivitySummary([
    .init(kind: .thought, text: "Checking the museum website."),
    .init(kind: .tool, status: "in_progress", step: query),
    .init(kind: .tool, status: "completed", step: browserStep("search", "", ["query": "tickets"])),
    .init(kind: .thought, text: "Checking last admission."),
    .init(kind: .tool, status: "in_progress", step: read)
])
precondition(parallel.latestThinking?.text == "Checking last admission.")
precondition(parallel.search?.step == query && parallel.search?.status == "in_progress")
precondition(browserStep("search", "private", ["query": first]).shown == "Searching the web")
precondition(Steps.typed(["kind": "fetch", "title": "private"]).shown == "Searching the web")
precondition(Steps.typed(["kind": "search", "rawInput": ["searchTerm": "museum tickets"]]).shown == "Searching “museum tickets”")
precondition(!Steps.typed(["kind": "search", "rawInput": ["pattern": "local files"]]).isWebSearch)
print("PASS web searches show structured queries without tool titles or raw URLs")
precondition(Step(kind: .browse, detail: "Opening a page").shown == "Opening a page")
print("PASS browser actions distinguish live and completed steps and show only the target host")
