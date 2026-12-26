import AppKit

struct PageSelection: Equatable {
    let tabID: Tab.ID
    /// Where the text came from, even if the tab has since navigated.
    let source: URL?
    let revision: UInt64
    let text: String
    /// Selection bounding box in web view points (top-left origin).
    let rect: CGRect
    /// True when the selection lives inside an editable field (`textarea`,
    /// `input`, or `contenteditable`), unlocking the one-click Rewrite action.
    let editable: Bool
}

extension Browser {
    private func sourceTab(for selection: PageSelection) -> Tab? {
        guard prefs.usesAgent, prefs.selectionToolbar, pageSelection == selection,
              let tab = active, tab.id == selection.tabID, tab.documentRevision == selection.revision,
              let source = selection.source, source == tab.committed, source == tab.address else { return nil }
        return tab
    }

    /// Looking at a selection should never start an agent. The library is
    /// local, and only consulted for selections on ordinary web pages.
    func selectionTasks(for selection: PageSelection) -> [AgentTask] {
        guard prefs.agentTasks, let tab = sourceTab(for: selection), !tab.shy, !tab.bench,
              let scheme = selection.source?.scheme?.lowercased(), ["http", "https"].contains(scheme)
        else { return [] }
        return AgentTasks.shared.all
    }

    enum SelectionActionKind { case ask, explain, rewrite, translate, copy }

    func runSelectionAction(_ kind: SelectionActionKind) {
        guard let selection = pageSelection else { return }
        switch kind {
        case .copy:
            pageSelection = nil
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(selection.text, forType: .string)
            announce("Copied")
        case .translate:
            pageSelection = nil
            translatingText = selection.text
        case .ask:
            prepareSelection(selection)
        case .explain:
            prepareSelection(selection, prompt: "Explain this passage clearly and concisely in context.", send: true)
        case .rewrite:
            guard selection.editable else { return }
            prepareSelection(selection, prompt: "Rewrite this more clearly, naturally, and concisely while keeping my intent. Return the ready-to-paste rewrite first.", send: true)
        }
    }

    func draftTask(_ task: AgentTask, for selection: PageSelection) {
        guard selectionTasks(for: selection).contains(task) else { return }
        prepareSelection(selection, prompt: task.prompt)
    }

    /// Ask can add an excerpt to a question already being written. Actions
    /// that supply their own prompt must never consume a different draft.
    private func prepareSelection(_ selection: PageSelection, prompt: String? = nil, send: Bool = false) {
        guard let tab = sourceTab(for: selection),
              let passage = AgentPassage(text: selection.text, from: tab) else { return }
        guard agent.asking == nil else {
            announce("Respond to graff before starting a new draft")
            return
        }
        guard agent.composer.editingQueueID == nil, !agent.writeMode, agent.passage == nil,
              agent.comparison == nil,
              prompt == nil || (agent.draft.isEmpty && agent.pendingImages.isEmpty &&
                  agent.mentionedTabs.isEmpty && agent.mentionedHistory.isEmpty) else {
            announce("Finish your current draft before using this selection")
            return
        }
        guard agent.pinned == nil || agent.pinned === tab else {
            announce("Unpin the other page before using this selection")
            return
        }
        pageSelection = nil
        if let prompt { agent.prepareDraft(prompt) }
        agent.passage = passage
        talkToColumn()
        if send && agent.canSend { agent.send(page: agent.withPage ? tab : nil) }
    }
}
