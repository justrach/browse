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
        var draft = ""
        var passage: AgentPassage?
        var pendingImages: [String] = [], mentionedHistory: [String] = [], mentionedTabs: [Tab] = []
        mutating func prepareDraft(_ text: String) { draft = text }
    }
    var active: Tab?
    var pageSelection: PageSelection?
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
        let selection = PageSelection(tabID: tab.id, source: tab.committed, text: "A selected passage.", rect: .zero, editable: false)
        let browser = Browser()
        browser.active = tab
        browser.pageSelection = selection
        precondition(browser.selectionTasks(for: selection).isEmpty)
        precondition(tasks.save(title: "Summarize", prompt: "List the main points."))
        let task = tasks.all[0]
        precondition(browser.selectionTasks(for: selection) == [task] && !browser.started)

        func blocked(_ change: (Browser) -> Void) {
            let b = Browser()
            b.active = tab
            b.pageSelection = selection
            change(b)
            let draft = b.agent.draft
            let passage = b.agent.passage
            b.draftTask(task, for: selection)
            precondition(!b.opened && b.agent.draft == draft && b.agent.passage == passage)
        }
        blocked { $0.prefs.agentTasks = false }
        blocked { $0.prefs.usesAgent = false }
        blocked { $0.prefs.selectionToolbar = false }
        blocked { $0.pageSelection = nil }
        blocked { $0.active = Tab() }
        blocked { $0.agent.asking = "Approve?" }
        blocked { $0.agent.draft = "In progress" }
        blocked { $0.agent.composer.editingQueueID = UUID() }
        blocked { $0.agent.writeMode = true }
        blocked { $0.agent.passage = AgentPassage(text: "Prior text", from: tab) }
        blocked { $0.agent.mentionedTabs = [tab] }
        blocked { $0.agent.mentionedHistory = ["A previous page"] }
        blocked { $0.agent.pendingImages = ["Picture"] }
        blocked { $0.agent.pinned = Tab() }
        tab.shy = true
        precondition(browser.selectionTasks(for: selection).isEmpty)
        blocked { _ in }
        tab.shy = false
        tab.address = URL(string: "https://example.test/next")
        blocked { _ in }
        tab.address = tab.committed

        browser.draftTask(task, for: selection)
        precondition(browser.opened && browser.pageSelection == nil)
        precondition(browser.agent.draft == task.prompt && browser.agent.passage?.text == selection.text)
        precondition(browser.agent.passage?.url == tab.committed)
        precondition(tasks.remove(task.id))
        blocked { _ in }
        print("PASS selected tasks prepare a reviewed draft and preserve existing work, private tabs and stale selections")
    }
}
