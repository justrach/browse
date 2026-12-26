import Foundation

// A disposable library and a composer with no transport. Exercise the real
// Browser actions without opening WebKit, an agent process or a user profile.
enum Store {
    static let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    static func file(_ name: String) -> URL { root.appendingPathComponent(name) }
}

final class Tab: Identifiable {
    let id = UUID()
    var title = "Sample page"
    var address = URL(string: "https://example.test/read")
    var committed = URL(string: "https://example.test/read")
    var documentRevision: UInt64 = 1
    var shy = false
    var bench = false
}

@MainActor final class Browser {
    struct Preferences {
        var usesAgent = true, agentTasks = true, selectionToolbar = true
    }
    struct Agent {
        struct Composer { var editingQueueID: UUID? }
        var composer = Composer()
        var asking: String?
        var pinned: Tab?
        var writeMode = false
        var comparison: String?
        var withPage = true
        var canSend = true
        var sent: [Tab?] = []
        var draft = ""
        var passage: AgentPassage?
        var pendingImages: [String] = [], mentionedHistory: [String] = [], mentionedTabs: [Tab] = []
        mutating func prepareDraft(_ text: String) { draft = text }
        mutating func send(page: Tab?) { sent.append(page) }
    }
    var active: Tab?
    var pageSelection: PageSelection?
    var translatingText: String?
    var prefs = Preferences()
    var started = false
    lazy var agent: Agent = { started = true; return Agent() }()
    var opened = false
    func talkToColumn() { opened = true }
    func announce(_ text: String) {}
}

@main struct SelectionChecks {
    @MainActor static func main() {
        defer { try? FileManager.default.removeItem(at: Store.root) }
        let tasks = AgentTasks.shared
        let tab = Tab()
        let selection = PageSelection(tabID: tab.id, source: tab.committed, revision: tab.documentRevision,
                                      text: "A selected passage.", rect: .zero, editable: true)
        let browser = Browser()
        browser.active = tab
        browser.pageSelection = selection
        precondition(browser.selectionTasks(for: selection).isEmpty)
        precondition(tasks.save(title: "Summarize", prompt: "List the main points."))
        let task = tasks.all[0]
        precondition(browser.selectionTasks(for: selection) == [task] && !browser.started)

        func blocked(taskOnly: Bool = false, _ change: (Browser) -> Void) {
            let b = Browser()
            b.active = tab
            b.pageSelection = selection
            change(b)
            let draft = b.agent.draft
            let passage = b.agent.passage
            b.draftTask(task, for: selection)
            precondition(!b.opened && b.agent.draft == draft && b.agent.passage == passage)
            if !taskOnly {
                for action in [Browser.SelectionActionKind.explain, .rewrite] {
                    b.runSelectionAction(action)
                    precondition(!b.opened && b.agent.draft == draft && b.agent.passage == passage && b.agent.sent.isEmpty)
                }
            }
        }
        blocked(taskOnly: true) { $0.prefs.agentTasks = false }
        blocked { $0.prefs.usesAgent = false }
        blocked { $0.prefs.selectionToolbar = false }
        blocked { $0.pageSelection = nil }
        blocked { $0.active = Tab() }
        blocked { $0.agent.asking = "Approve?" }
        blocked { $0.agent.draft = "In progress" }
        blocked { $0.agent.composer.editingQueueID = UUID() }
        blocked { $0.agent.writeMode = true }
        blocked { $0.agent.comparison = "Review pages" }
        blocked { $0.agent.passage = AgentPassage(text: "Prior text", from: tab) }
        blocked { $0.agent.mentionedTabs = [tab] }
        blocked { $0.agent.mentionedHistory = ["A previous page"] }
        blocked { $0.agent.pendingImages = ["Picture"] }
        blocked { $0.agent.pinned = Tab() }
        tab.shy = true
        precondition(browser.selectionTasks(for: selection).isEmpty)
        blocked(taskOnly: true) { _ in }
        tab.shy = false
        tab.address = URL(string: "https://example.test/next")
        blocked { _ in }
        tab.address = tab.committed
        tab.documentRevision += 1
        blocked { _ in }
        tab.documentRevision = selection.revision

        browser.draftTask(task, for: selection)
        precondition(browser.opened && browser.pageSelection == nil)
        precondition(browser.agent.draft == task.prompt && browser.agent.passage?.text == selection.text)
        precondition(browser.agent.passage?.url == tab.committed)
        precondition(browser.agent.sent.isEmpty)
        precondition(tasks.remove(task.id))
        blocked(taskOnly: true) { _ in }
        print("PASS selected tasks prepare a reviewed draft and preserve existing work, private tabs and stale selections")

        for action in [Browser.SelectionActionKind.ask, .explain, .rewrite] {
            for includePage in [false, true] {
                let b = Browser()
                b.active = tab
                b.pageSelection = selection
                b.agent.withPage = includePage
                if action == .ask { b.agent.draft = "My question" }
                b.runSelectionAction(action)
                precondition(b.opened && b.pageSelection == nil && b.agent.passage?.text == selection.text)
                if action == .ask {
                    precondition(b.agent.sent.isEmpty && b.agent.draft == "My question")
                } else {
                    precondition(b.agent.sent.count == 1 && b.agent.sent[0] === (includePage ? tab : nil))
                    precondition(b.agent.draft.hasPrefix(action == .explain ? "Explain" : "Rewrite"))
                }
            }
        }
        print("PASS Ask keeps the question and Explain and Rewrite honor page exclusion without sending other drafts")
    }
}
