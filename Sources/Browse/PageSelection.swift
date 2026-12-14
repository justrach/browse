import CoreGraphics
import Foundation

struct PageSelection: Equatable {
    let tabID: Tab.ID
    /// Where the text came from, even if the tab has since navigated.
    let source: URL?
    let text: String
    /// Selection bounding box in web view points (top-left origin).
    let rect: CGRect
    /// True when the selection lives inside an editable field (`textarea`,
    /// `input`, or `contenteditable`), unlocking the one-click Rewrite action.
    let editable: Bool
}

extension Browser {
    /// Looking at a selection should never start an agent. The library is
    /// local, and only consulted for selections on ordinary web pages.
    func selectionTasks(for selection: PageSelection) -> [AgentTask] {
        guard prefs.usesAgent, prefs.agentTasks, prefs.selectionToolbar,
              let tab = active, !tab.shy, !tab.bench, tab.id == selection.tabID,
              let source = selection.source, source == tab.committed, source == tab.address,
              ["http", "https"].contains(source.scheme?.lowercased() ?? ""),
              pageSelection == selection else { return [] }
        return AgentTasks.shared.all
    }

    /// The page, the saved instructions and the composer can all change
    /// while the menu is tracking. Recheck before touching either draft field.
    func draftTask(_ task: AgentTask, for selection: PageSelection) {
        guard selectionTasks(for: selection).contains(task), let tab = active,
              let passage = AgentPassage(text: selection.text, from: tab) else { return }
        guard agent.asking == nil else {
            announce("Respond to graff before starting a new draft")
            return
        }
        guard agent.composer.editingQueueID == nil, !agent.writeMode,
              agent.draft.isEmpty, agent.passage == nil, agent.pendingImages.isEmpty,
              agent.mentionedTabs.isEmpty, agent.mentionedHistory.isEmpty else {
            announce("Finish your current draft before adding a task")
            return
        }
        guard agent.pinned == nil || agent.pinned === tab else {
            announce("Unpin the other page before adding a task")
            return
        }
        pageSelection = nil
        agent.prepareDraft(task.prompt)
        agent.passage = passage
        talkToColumn()
    }
}
