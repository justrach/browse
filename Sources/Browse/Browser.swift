import SwiftUI
import WebKit
import Combine
import Observation

// Everything the window knows: which tabs exist, which one is showing, and
// whether the address field is up. Small enough to read in one sitting, which
// is the point of a browser with no features.

/// Isolated observable state for the omnibox (`⌘L` / `⌘K`) so every keystroke
/// and suggestion update re-renders only leaf omnibox views — never `ContentView`,
/// `SideBar`, `AsideBar`, `AgentColumn`, or the active web stage.
@MainActor
@Observable
final class OmniboxState {
    var typed = ""
    var offers: [Suggestion] = []
    var ending: String?
    var picked: Int?
    var refusals = 0
    var focusRequest = 0
    var faviconTick: UInt64 = 0
    var showingChats = false
    var choosingModel = false
}

/// Fine-grained observable state for transient page overlays (`splitDrag`,
/// `pageSelection`, `suggesting`) so hovering/selecting/dragging never
/// triggers `Browser.objectWillChange` across the whole window.
@MainActor
@Observable
final class BrowserOverlayState {
    var splitDrag: CGPoint?
    var pageSelection: PageSelection?
    var suggesting: Browser.Suggesting?
    var spaceSwipe: CGFloat = 0
    var announcement: String?
    var agentPinnedTabID: Tab.ID?
}

/// Visual mode of the open-tab finder overlay (TabOverview.swift).
enum TabSwitcherMode: Equatable {
    /// `⌘K`: Raycast/Dia-style searchable command palette with a live sneak-peek pane.
    case palette
    /// `⇧⌘\`: Safari/Arc-style visual card overview grid across all open tabs.
    case grid
}

/// A tab entry inside the `⌘K` Command Switcher or `⇧⌘\` Tab Overview Grid.
/// `space` is `nil` for tabs in the current Space, or the owning `Space` when
/// parked in another Space.
struct SwitcherItem: Identifiable {
    let tab: Tab
    let space: Space?
    var id: Tab.ID { tab.id }
}

/// Fallback search / website action inside `⌘K` when no open tabs match the
/// typed query, turning the tab switcher seamlessly into a quick launcher &
/// web search bar.
struct SwitcherAction: Identifiable, Equatable {
    enum Kind: Equatable {
        case url
        case bookmark
        case history
        case closed
        case search
        case ask
    }
    let id: String
    let kind: Kind
    let title: String
    let subtitle: String
    let url: URL
    var prompt: String? = nil
    var ghostID: UUID? = nil
}

/// Isolated observable state for the tab switcher / overview so search typing
/// and highlight changes never invalidate the main browser window.
@MainActor
final class TabSwitcherState: ObservableObject {
    @Published var query = ""
    @Published var selectedID: Tab.ID?
    @Published var selectedActionID: String?
    @Published var focusTick = 0
    /// Incremented ONLY by keyboard navigation (↑/↓/Tab/⌘K cycling) so
    /// ScrollViewReader never fights mouse hover with a scrollTo feedback loop.
    @Published var keyboardScrollTick = 0
}

/// Fine-grained observable state for Find-in-Page (`⌘F`) so typing, match
/// counting, and stepping invalidate only `FindBar` — never the whole window.
@MainActor
@Observable
final class FindState {
    var needle = ""
    var missed = false
    var matches = 0
    var index = 0
    var focus = 0
}

@MainActor
final class Browser: NSObject, ObservableObject {
    @Published var tabs: [Tab] = [] {
        didSet {
            // A background batch may append many tabs without switching once.
            // Build the positions only when a selection or split needs them.
            tabPositions = nil
            cachedActive = activeID.flatMap { id in tabs.first { $0.id == id } }
        }
    }
    @Published var activeID: Tab.ID? {
        didSet {
            guard oldValue != activeID else { return }
            cancelTabCycle()
            let previous = cachedActive
            cachedActive = activeID.flatMap { tab(withID: $0) }
            cachedActive?.lastSelected = ProcessInfo.processInfo.systemUptime
            pageSelection = nil
            let nextHue = (prefs.sideTint || prefs.tintedTitleBar) ? active?.hue : nil
            if activeHue != nextHue { activeHue = nextHue }
            activateConversation(previousID: oldValue)
            if fieldShowing || summoning { guess() }
            // A question the page asked while it was in the background.
            if let id = activeID, let held = heldDialogs.removeValue(forKey: id) {
                DispatchQueue.main.async { held.forEach { $0.present() } }
            }
            refreshLauncherIndex()
            guard oldValue != nil else { return }
            linkStatus.dismiss()
            // Count time away from the moment the tab was last on screen.
            previous?.touch()
        }
    }

    /// The colour of the page in front (Tab.hue), which the sidebar takes on.
    @Published private(set) var activeHue: NSColor?

    /// Two tabs kept side by side (Split.swift). Shown whenever either is
    /// the tab in front.
    @Published var split: Split? {
        didSet {
            if split != oldValue {
                rememberSession()
                applySyncScroll(previous: oldValue)
            }
        }
    }
    /// Transient overlay state observed directly by leaf views.
    let overlayState = BrowserOverlayState()
    /// A tab carried out of the sidebar over the page, where it is in the
    /// window (SplitDropZone lights the half it's over).
    var splitDrag: CGPoint? {
        get { overlayState.splitDrag }
        set { if overlayState.splitDrag != newValue { overlayState.splitDrag = newValue } }
    }
    /// Where the stage is in the window, for the drop to know its halves.
    var stageFrame: CGRect = .zero

    /// The tab whose page is currently out in the little window. Nothing
    /// floating means no window: the two are checked against each other rather
    /// than trusted to stay in step.
    @Published private(set) var floating: Tab.ID? {
        didSet {
            guard floating == nil, floater.showing else { return }
            floater.drop()
        }
    }

    /// Everything there is to set. Held here so the whole window redraws when
    /// one of them changes.
    let prefs = Preferences()
    let linkStatus = LinkStatus()
    /// Every mutually exclusive full-window overlay (`⌘K`, `⇧⌘\`, `⌘Y`, `⌘J`,
    /// `⌘,`, `⌘⌥B`, `⌘/`, Passwords, Import, Hidden-on-site, `⌃Tab`, Welcome,
    /// and `⌘L` address editing). Formally verified by `Browse.OverlayMutex`
    /// (`lean-proofs/Browse/OverlayMutex.lean`) so two overlays (such as `⌘K`
    /// and `⌘Y`) can never stack simultaneously.
    enum ModalOverlay: CaseIterable, Equatable {
        case switcher, history, downloads, settings, bookmarks, shortcuts,
             passwords, importing, reviewing, tabCycle, welcome, address
    }

    private var dismissingOverlays = false

    /// True whenever any full-window modal overlay other than the address bar
    /// is currently open.
    var hasModalOverlay: Bool {
        tabSwitcher != nil || recallMode != nil || hoarding || tuning ||
        bookmarking || showingShortcuts || managing || bringingIn != nil ||
        reviewing || !tabCycleOrder.isEmpty || welcoming
    }

    /// Closes every other full-window overlay so at most one overlay can ever
    /// be active (`activeCount <= 1`).
    func dismissOverlays(keeping keep: ModalOverlay? = nil) {
        guard !dismissingOverlays else { return }
        dismissingOverlays = true
        defer { dismissingOverlays = false }

        if keep != .switcher, tabSwitcher != nil { closeTabSwitcher() }
        if keep != .history, recallMode != nil { recallMode = nil }
        if keep != .downloads, hoarding { hoarding = false }
        if keep != .settings, tuning { tuning = false }
        if keep != .bookmarks, bookmarking { bookmarking = false }
        if keep != .shortcuts, showingShortcuts { showingShortcuts = false }
        if keep != .passwords, managing { managing = false }
        if keep != .importing, bringingIn != nil { bringingIn = nil }
        if keep != .reviewing, reviewing { reviewing = false }
        if keep != .tabCycle, !tabCycleOrder.isEmpty { cancelTabCycle() }
        if keep != .welcome, welcoming { welcoming = false }
        if keep != .address, editing {
            editing = false
            summoning = false
            openingNewTab = false
            cycling = false
            typed = ""
        }
        if pageSelection != nil { pageSelection = nil }
    }

    /// True when the dedicated Agent tab group is folded into its header pill.
    @Published var agentGroupCollapsed = false

    /// User-created collapsible tab groups for the active Space (`TabGroup.swift`).
    @Published var tabGroups: [TabGroup] = []
    @Published var editingGroupID: UUID? = nil

    /// Docked right-hand extension side panel state (`ExtensionSidePanel.swift`).
    @Published var sidePanel: SidePanelContent? = nil
    @Published var sidePanelShown = false

    /// Tabs opened by or assigned to the agentic browser (kept in their own
    /// collapsible group, separate from personal tabs).
    var agentTabs: [Tab] { tabs.filter { $0.isAgentTab } }

    /// Personal unpinned tabs outside any group (shown under Today).
    var personalLooseTabs: [Tab] { tabs.filter { $0.pin == nil && !$0.isAgentTab && $0.userGroupID == nil } }

    /// The settings panel.
    @Published var tuning = false { didSet { if tuning { dismissOverlays(keeping: .settings) } } }
    /// The first-launch walk-through, over everything. Also from the menu.
    @Published var welcoming = false { didSet { if welcoming { dismissOverlays(keeping: .welcome) } } }
    /// The guide in Help, and its one-time invitation after setup.
    @Published var showingShortcuts = false { didSet { if showingShortcuts { dismissOverlays(keeping: .shortcuts) } } }
    @Published var shortcutReminder = false

    func requestShortcutReminder() {
        guard !Store.settings.bool(forKey: "shortcuts.reminder.shown") else { return }
        Store.settings.set(true, forKey: "shortcuts.reminder.pending")
    }

    func showShortcuts() {
        shortcutReminder = false
        showingShortcuts = true
    }

    // MARK: - the agent

    /// The window shares history, but each independent conversation owns a
    /// composer, a queue and a process. Switching only changes which one is
    /// displayed. The default shared sidebar stays one conversation.
    lazy var chats = Chats()
    private let sidebarDrafts = Agent.DraftStore()
    private var tabAgents: [Tab.ID: Agent] = [:]
    private var sharedAgent: Agent?
    private var selectedAgent: Agent?
    private var pendingAgent: Agent?
    var agentLoaded: Bool { selectedAgent != nil }
    var agent: Agent { selectedAgent ?? selectAgent() }
    var loadedAgents: [Agent] {
        Array(tabAgents.values) + [sharedAgent, pendingAgent].compactMap { $0 }
    }

    func loadedAgent(for tab: Tab) -> Agent? {
        tabAgents[tab.id] ?? (tab.isChat ? nil : sharedAgent)
    }

    func loadedAgent(for chat: Chat) -> Agent? {
        loadedAgents.first { $0.chatID == chat.id }
    }

    func isSelectedAgent(_ candidate: Agent) -> Bool { selectedAgent === candidate }

    private func makeAgent() -> Agent {
        AgentTools.shared.browser = self
        return Agent(prefs: prefs, chats: chats, drafts: sidebarDrafts, copying: selectedAgent)
    }

    /// Choosing a model from New Tab must never restart the chat underneath.
    var newChatAgent: Agent {
        if let pendingAgent { return pendingAgent }
        let fresh = makeAgent()
        pendingAgent = fresh
        return fresh
    }

    @discardableResult
    private func selectAgent() -> Agent {
        let page = conversationOwner
        let next: Agent
        if let page, page.isChat || prefs.agentTabChats || tabAgents[page.id] != nil {
            if let existing = tabAgents[page.id] {
                next = existing
            } else {
                // Opening a sidebar conversation from history moves its live
                // session into the chat tab. Never run one session twice.
                if let id = page.chatID, let existing = loadedAgents.first(where: { $0.chatID == id }) {
                    if sharedAgent === existing { sharedAgent = nil }
                    if let owner = existing.chatTab { tabAgents[owner] = nil }
                    next = existing
                } else if page.isChat && page.chatID == nil, let pendingAgent {
                    next = pendingAgent
                    self.pendingAgent = nil
                } else {
                    next = makeAgent()
                }
                tabAgents[page.id] = next
                next.configureTabs(drafts: prefs.agentDrafts, chats: true, page: page)
            }
        } else if let sharedAgent {
            next = sharedAgent
        } else {
            next = makeAgent()
            sharedAgent = next
            next.configureTabs(drafts: prefs.agentDrafts, chats: false, page: page)
        }
        if selectedAgent !== next {
            let switching = selectedAgent != nil
            if switching { objectWillChange.send() }
            selectedAgent = next
            overlayState.agentPinnedTabID = next.pinned?.id
            if switching { AgentTools.shared.refreshPages() }
        }
        next.show(on: page)
        return next
    }

    func releasedPin(in owner: Agent) {
        if selectedAgent === owner { selectAgent() }
    }

    private func configureSidebar(drafts: Bool, chats separate: Bool) {
        let page = conversationOwner
        let owner = page?.isChat == false ? (selectedAgent?.pinned ?? page) : nil
        if separate {
            if let current = sharedAgent, let tab = owner ?? current.ownerPage, tabAgents[tab.id] == nil {
                sharedAgent = nil
                tabAgents[tab.id] = current
                current.configureTabs(drafts: drafts, chats: true, page: tab)
            }
        } else {
            if let owner, let current = tabAgents.removeValue(forKey: owner.id) {
                sharedAgent = current
            }
            // Keep other running tasks reachable on their original tabs.
            for (id, other) in tabAgents where !other.ownsChatTab && other.canLeaveChatTab {
                other.parkDraft()
                retire(other)
                tabAgents[id] = nil
            }
            sharedAgent?.configureTabs(drafts: drafts, chats: false, page: owner ?? sharedAgent?.ownerPage)
        }
        objectWillChange.send()
    }

    private func retire(_ agent: Agent) {
        agent.keep()
        agent.shutDown()
        AgentTools.shared.dropPages(for: agent)
    }

    func forgetConversation(for tab: Tab) {
        if let closing = tabAgents.removeValue(forKey: tab.id) {
            retire(closing)
            if selectedAgent === closing { selectAgent() }
        }
        for living in loadedAgents { living.forgetDraft(tab.id) }
    }

    /// Its column, down the right — only when asked for by the door in the
    /// talk's head. Codegraff fills the stage otherwise.
    @Published var consulting = false {
        didSet { if consulting { leftFullChat = false } }
    }
    private var leftFullChat = false
    private var dockedChatID: Tab.ID?
    var conversationOwner: Tab? {
        dockedChatID.flatMap { tab(withID: $0) } ?? active
    }

    private func activateConversation(previousID: Tab.ID?) {
        if active?.isChat == true {
            guard prefs.usesAgent else { return }
            dockedChatID = nil
            selectAgent()
            chatHistoryShown = false
            if !talkOnStage { takeStage() } else { focusAgent() }
            return
        }
        if talkOnStage {
            leaveStage()
            if previousID == agent.chatTab { leftFullChat = false }
        }
        if agentLoaded, selectedAgent?.pinned == nil || selectedAgent?.ownsChatTab == true { selectAgent() }
    }

    func newChatTab() {
        openConversationTab(nil)
    }

    func openConversationTab(_ chat: Chat?, at index: Int? = nil) {
        guard prefs.usesAgent else { announce("Enable graff in Settings to open a chat"); return }
        if let chat, let existing = tabs.first(where: { $0.chatID == chat.id }) {
            select(existing)
            focusAgent()
            return
        }
        cancelTabCycle()
        dismissOverlays()
        if peekTab != nil { closePeek() }
        typed = ""
        let tab = Tab()
        tab.showChat(chat?.id, title: chat?.title ?? "")
        prepare(tab)
        tabs.insert(tab, at: min(tabs.count, max(pinnedCount, index ?? placeForNew())))
        select(tab)
    }
    var offersChatReturn: Bool {
        // An independent draft or conversation belongs to its own page.
        leftFullChat && !consulting && !prefs.agentDrafts && !prefs.agentTabChats
    }
    @Published var chatHistoryShown = false
    /// The same talk filling the stage instead, as a page of its own (see
    /// AgentColumn.swift): where it opens unless the column is already up.
    @Published var agentFull = false {
        didSet {
            if oldValue != agentFull, peekTab != nil { closePeek() }
            if !agentFull, agentLoaded, agent.frontend != nil { agent.frontend = nil }
        }
    }

    /// The preview shares the Ask stage. Opening it keeps the current draft
    /// and conversation intact and never sends a prompt.
    func showFrontend(inline: Bool = false) {
        guard prefs.usesAgent, prefs.agentFrontends, agent.comparison == nil,
              agent.asking == nil, agent.composer.editingQueueID == nil else { return }
        agent.recoverFrontend()
        let last = agent.entries.last { $0.kind == .reply && $0.frontend == true }
        let html = last?.previewHTML
        agent.frontend = FrontendSession(html: html, revision: last?.id, inline: inline)
        agent.writeMode = false
        if talkOnStage { focusAgent() } else { takeStage() }
    }
    /// Only a deliberate visit to the agent asks for its keyboard. Replies,
    /// questions and a rebuilt composer must leave the page's focus alone.
    @Published private(set) var agentFocusRequest = 0
    private var agentFocusedRequest = 0

    func focusAgent() { agentFocusRequest += 1 }

    func takeAgentFocus() -> Bool {
        guard consulting, agentFocusedRequest != agentFocusRequest else { return false }
        agentFocusedRequest = agentFocusRequest
        return true
    }

    @Published var agentFeedback: AgentFeedbackDraft?

    func reportAgentProblem(_ details: String = "", kind: AgentFeedbackDraft.Kind = .stalled) {
        agentFeedback = AgentFeedbackDraft(kind: kind, details: details)
    }

    /// A full-page conversation occupies the stage in place of the website.
    var talkOnStage: Bool { consulting && agentFull && prefs.usesAgent }

    /// ⌘;. Toggle Codegraff's agent sidebar beside the current page — or close
    /// it if it is already open (beside the page or on the full stage).
    func toggleAgent() {
        if !prefs.usesAgent { prefs.usesAgent = true }
        if active?.isChat == true {
            if openingNewTab { dismiss() } else { talkToColumn() }
            return
        }
        prepareActivePagesForLiveResize()
        if consulting {
            if dockedChatID != nil {
                dockedChatID = nil
                selectAgent()
            }
            withAnimation(Motion.panelSlide) {
                agentFull = false
                consulting = false
            }
        } else {
            talkToColumn()
        }
    }

    /// Put visible WKWebView instances into async live-resize synchronously
    /// BEFORE `withAnimation(Motion.panelSlide)` starts so Frame 0 never stalls on
    /// WebKit's synchronous geometry wait on heavy pages like X/Twitter.
    func prepareActivePagesForLiveResize() {
        guard !Motion.reduced else { return }
        if let pair = shownSplit {
            pair.left.built?.prepareSlideLiveResize()
            pair.right.built?.prepareSlideLiveResize()
        } else {
            active?.built?.prepareSlideLiveResize()
        }
    }

    /// ⇧⌘;. Expand or collapse Codegraff between full stage and side column.
    func toggleAgentFull() {
        if !prefs.usesAgent { prefs.usesAgent = true }
        if talkOnStage {
            talkToColumn()
        } else {
            takeStage()
        }
    }

    /// ⌥⌘P. Pin or unpin the active tab.
    func togglePin() {
        guard let tab = active, !tab.isBlank else { return }
        if tab.pin == nil { pin(tab) } else { unpin(tab) }
    }

    /// ⌃⌘F. Enter or exit macOS full screen on the browser window.
    func toggleFullScreen() {
        (Links.window ?? NSApp.keyWindow ?? NSApp.windows.first { $0.contentView != nil && !($0 is NSPanel) })?
            .toggleFullScreen(nil)
    }

    /// System-wide global hotkey: bring browse forward and open the address bar.
    func summonFromElsewhere() {
        NSApp.activate(ignoringOtherApps: true)
        (Links.window ?? NSApp.windows.first { $0.contentView != nil && !($0 is NSPanel) })?
            .makeKeyAndOrderFront(nil)
        edit()
    }

    /// The Ask tab: Codegraff's page on the stage — the chats so far and a
    /// field for a new one (see AgentHome.swift) — or, pressed again, the
    /// page that was there.
    func toggleStage() {
        if talkOnStage { leaveStage() } else { takeStage() }
    }

    func takeStage() {
        if let dockedChatID, let chat = tab(withID: dockedChatID) {
            select(chat)
            return
        }
        guard !talkOnStage else { return }
        if !prefs.usesAgent { prefs.usesAgent = true }
        if newTabHomeShowing { typed = "" }
        editing = false
        withAnimation(Motion.glide) {
            consulting = true
            agentFull = true
        }
        focusAgent()
    }

    /// Back to the page, and only the page: a tab picked, ⌘T, or somewhere
    /// typed is a page wanted, not the talk squeezed down the side of it.
    func leaveStage() {
        guard agentFull else { return }
        leftFullChat = active?.isChat != true && agentLoaded && (agent.hasDraft || !agent.entries.isEmpty)
        prepareActivePagesForLiveResize()
        withAnimation(Motion.panelSlide) {
            agentFull = false
            consulting = false
        }
    }

    /// From the stage's head or a period on the page: the talk beside it.
    func talkToColumn() {
        if !prefs.usesAgent { prefs.usesAgent = true }
        editing = false
        if let chat = active, chat.isChat {
            let page = tabs.filter { !$0.isChat && !$0.shy }.max { $0.lastSelected < $1.lastSelected }
            dockedChatID = chat.id
            if let page { select(page) }
            else { newTab(immediate: true) }
        }
        prepareActivePagesForLiveResize()
        withAnimation(Motion.panelSlide) {
            consulting = true
            agentFull = false
        }
        focusAgent()
    }

    /// What was typed into the Ask page's field with Search chosen: the
    /// place, or a search for it, in the empty tab if there is one and a new
    /// tab otherwise — and the stage goes back to the page.
    @discardableResult
    func visit(_ typed: String) -> Bool {
        let words = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = destination(for: words) else { return false }
        let isSiteShortcut = siteSearchMatch(for: words) != nil
        let searched = (Address.url(from: words) == nil && !isSiteShortcut) ? words : nil
        if let tab = active, tab.isBlank {
            if let searched { rememberSearch(searched, url: url, in: tab) }
            tab.go(to: url)
            leaveStage()
        } else {
            // Opening it brings it to the front, and that leaves the stage.
            let tab = open(url, foreground: true)
            if let searched { rememberSearch(searched, url: url, in: tab) }
        }
        return true
    }

    /// Words from the address field, for Codegraff rather than for a page:
    /// the Ask Codegraff row, or ⌘↩. The talk takes the stage — or stays down
    /// the side, if that is where it already is — and the words go with the
    /// page you're on, unless it was left out there.
    func ask(_ words: String) {
        let text = words.trimmingCharacters(in: .whitespacesAndNewlines)
        summoning = false
        picked = nil
        typed = ""
        editing = false
        if !prefs.usesAgent { prefs.usesAgent = true }
        // The page goes along only if it was the one in view when asked: from
        // Codegraff's own page there is none.
        let page = talkOnStage ? nil : active
        if !consulting { takeStage() }
        else { focusAgent() }
        guard !text.isEmpty else { return }
        agent.draft = text
        // Still busy with the last one: the words wait in its field.
        guard agent.canSend else { return }
        agent.send(page: agent.withPage ? page : nil)
    }

    /// Codegraff on one tab alone: a fresh conversation down the side of
    /// it, pinned to it (Agent.pinned), and — given a task — started on it
    /// at once. The form pill, the tab's menu and View › Fill In This Form
    /// all come here.
    func talk(about tab: Tab, task: String? = nil) {
        guard !tab.isChat else { return }
        if !prefs.usesAgent { prefs.usesAgent = true }
        if activeID != tab.id { select(tab) }
        if dockedChatID != nil || (prefs.agentTabChats && agent.chatTab != tab.id) {
            dockedChatID = nil
            selectAgent()
        }
        // A new task must not cancel work in the shared sidebar or answer
        // a pending question with a form instruction.
        if (agent.pinned !== tab || task != nil) && (!agent.canLeaveChatTab || agent.hasDraft) {
            newChatTab()
            guard let chat = active, chat.isChat else { return }
            dockedChatID = chat.id
            select(tab)
        }
        prepareActivePagesForLiveResize()
        withAnimation(Motion.panelSlide) {
            consulting = true
            agentFull = false
        }
        // Already this tab's conversation: carry on in it. Otherwise a fresh
        // one — graff started afresh only if there's one to leave.
        if agent.pinned !== tab {
            if !agent.entries.isEmpty { agent.startOver() }
            agent.pin(tab)
        }
        focusAgent()
        guard let task else { return }
        agent.draft = task
        agent.send(page: tab)
    }

    /// What a form gets asked: fill it with what's known, ask for the rest
    /// at once, and never send it.
    static let fillTask = "Fill in the form on this page. Use what you know about me; ask me for anything you don't know, all in one question. Don't submit it — I'll check it first."

    /// How many fields on a tab's page a person could fill in: text, email,
    /// numbers, dates, selects, boxes to tick — shown and enabled; never a
    /// password, a file or a search box. Three or more is a form worth
    /// offering help with.
    func fillable(in tab: Tab) async -> Int {
        guard let web = tab.built, !tab.isBlank else { return 0 }
        let script = """
        (function () {
          var n = 0, checks = 0, skip = ['hidden', 'password', 'submit', 'button', 'image', 'reset', 'file', 'search'];
          var els = document.querySelectorAll('input, select, textarea');
          for (var i = 0; i < els.length; i++) {
            var e = els[i];
            if (skip.indexOf((e.type || '').toLowerCase()) >= 0 || e.disabled || e.readOnly) continue;
            if (++checks > 120) break;
            var r = e.getBoundingClientRect();
            if (r.width < 16 || r.height < 10) continue;
            if (e.checkVisibility && !e.checkVisibility({ checkOpacity: true, checkVisibilityCSS: true })) continue;
            if (++n >= 3) return n;
          }
          return n;
        })()
        """
        return await withCheckedContinuation { done in
            web.evaluateJavaScript(script, in: nil, in: Web.world) { result in
                done.resume(returning: (try? result.get()) as? Int ?? 0)
            }
        }
    }

    // MARK: - bookmarks

    let bookmarks = Bookmarks()
    private var bookmarksRevision: UInt64 = 0
    /// The full list, for taking things out.
    @Published var bookmarking = false {
        didSet {
            if bookmarking {
                dismissOverlays(keeping: .bookmarks)
            } else if !bookmarksHunt.isEmpty {
                bookmarksHunt = ""
            }
        }
    }
    @Published var bookmarksHunt = ""
    /// The dropdown off the button.
    @Published var bookmarksOpen = false

    /// ⇧⌘B. The page you are on, at the end of the list.
    func bookmarkCurrent() {
        guard let tab = active, let url = tab.address else { return }
        guard !bookmarks.contains(url) else {
            announce("Already a bookmark")
            return
        }
        bookmarks.add(url, title: tab.title)
        announce("Bookmarked")
    }

    /// Another browser's bookmarks, folders and all — one profile's, or
    /// every profile's when nil — and, behind them, the icons it had for
    /// those sites, so the menu wears them from the start instead of a
    /// letter each. Returns how many pages came over, and how many were
    /// here already.
    @discardableResult
    func takeBookmarks(from source: ImportSource, profile: String? = nil) -> (added: Int, already: Int) {
        let found = source.bookmarks(profile: profile)
        let (count, already) = bookmarks.take(found, from: source.name)
        announce(
            Bookmarks.count(found) == 0 ? "No bookmarks in \(source.name)"
                : count == 0 ? "The bookmarks from \(source.name) were all here already"
                : already == 0 ? "\(count) bookmarks from \(source.name)"
                : "\(count) new bookmarks from \(source.name), \(already) already here"
        )
        let urls = Bookmarks.urls(found)
        DispatchQueue.global(qos: .utility).async {
            let icons = source.icons(profile: profile, for: urls)
            Task { @MainActor in
                for (host, data) in icons { await Favicons.shared.adopt(data, for: host) }
                self.objectWillChange.send()
            }
        }
        return (count, already)
    }

    /// The "Bring things over" sheet (ImportPanel), open while set: the
    /// browser it starts on by name, or "" for the first one found.
    @Published var bringingIn: String? { didSet { if bringingIn != nil { dismissOverlays(keeping: .importing) } } }
    /// The sheet opened from Settings › Extensions: only the extensions
    /// ticked, on a browser that has some. Read once as it opens.
    var bringingExtensions = false

    /// ⇧⌘S. The same tabs, down the left or across the top.
    func toggleSidebar() {
        withAnimation(Motion.glide) { prefs.sidebar.toggle() }
    }

    /// Attach every non-blank tab in `groupID` to the Codegraff composer and open
    /// the Codegraff column so the user can ask about or compare the whole group.
    func askAgentAboutGroup(_ groupID: UUID) {
        if !prefs.usesAgent { prefs.usesAgent = true }
        let members = tabs.filter { $0.userGroupID == groupID && AgentMention.eligible($0) }
        guard !members.isEmpty else {
            announce("Group has no open pages to attach")
            return
        }
        for tab in members {
            agent.mentionTab(tab)
        }
        if !consulting {
            talkToColumn()
        } else {
            if agentFull { agentFull = false }
            focusAgent()
        }
    }

    func siteSearchMatch(for text: String) -> SiteSearch.Match? {
        SiteSearch.resolve(text, custom: prefs.customSiteShortcuts, enabled: prefs.siteSearchShortcuts)
    }

    func searchURL(for text: String) -> URL? {
        Engine.url(for: text, template: prefs.engine.template(custom: prefs.customEngine))
    }

    func destination(for typed: String) -> URL? {
        Address.url(from: typed) ?? siteSearchMatch(for: typed)?.url ?? searchURL(for: typed)
    }

    /// ⌘S: the column folded away, and slid out over the page for a look
    /// while it is (see Fold.swift).
    @Published var folded = false
    @Published var peeking = false {
        didSet {
            if oldValue, !peeking {
                columnGoneAt = ProcessInfo.processInfo.systemUptime + Motion.panelSlideDuration
            }
        }
    }
    var columnGoneAt: TimeInterval = 0

    func covers(_ page: NSView, at point: NSPoint, press: Bool = false) -> Bool {
        guard let window = Links.window ?? NSApp.windows.first(where: { $0.contentView != nil && !($0 is NSPanel) }),
              page.window === window,
              let size = window.contentView?.bounds.size
        else { return false }
        if peekTab != nil, peekTab?.built !== page { return true }
        if editing || hasModalOverlay { return true }
        guard folded, active?.immersed != true else { return false }
        func lies() -> Bool {
            if !prefs.sidebar { return point.y >= size.height - Metrics.strip }
            return point.x <= prefs.sideWidth
        }
        if peeking { return lies() }
        guard !press else { return false }
        if ProcessInfo.processInfo.systemUptime < columnGoneAt { return lies() }
        if !prefs.sidebar { return point.y >= size.height - Fold.edge }
        if window.styleMask.contains(.fullScreen), size.height - point.y < Fold.fullScreenCorner { return false }
        let zone = prefs.sideHides ? Fold.hiddenEdge : Fold.edge
        return point.x < zone
    }
    /// True while this browser window is in macOS Full Screen mode.
    @Published var fullScreen = false
    /// True while the auto-hidden fullscreen top bar (`AsideBar` / `TabBar`)
    /// is peeking down over the page from the top edge (see Fold.swift).
    @Published var topPeeking = false

    /// The address field, raised over a page by ⌘L. A blank tab shows it
    /// without being asked — there is nothing else for that tab to show.
    @Published var editing = false {
        didSet {
            if editing {
                dismissOverlays(keeping: .address)
                if oldValue != editing { guess() }
                return
            }
            openingNewTab = false
            cancelGoogleSuggestions()
            googleSaid = [:]
            googleOrder = []
        }
    }
    /// True while `⌘T` / `+ New Tab` has raised the floating Arc-style Command
    /// Bar over the current page: submitting creates a new tab, while `Esc`
    /// dismisses cleanly without leaving an orphan blank tab behind.
    @Published var openingNewTab = false {
        didSet { if !openingNewTab { newTabFromChat = false } }
    }
    private var newTabFromChat = false
    /// Isolated omnibox typing state so keystrokes never trigger full-window
    /// SwiftUI invalidations across `ContentView` / `SideBar` / `AgentColumn`.
    let omnibox = OmniboxState()

    /// What is in the field. Every change re-reads the history, because the
    /// list under the field and the grey ending inside it are both just
    /// answers to this string.
    var typed: String {
        get { omnibox.typed }
        set {
            omnibox.typed = newValue
            if fieldShowing || summoning { guess() }
        }
    }

    let history = History()
    /// Count a submitted search now; its resulting page finish adds a title.
    struct SubmittedSearch {
        let url: URL
        let words: String
        let template: String
        var navigation: WKNavigation?
    }
    var submittedSearches: [Tab.ID: SubmittedSearch] = [:]
    /// What the field is offering, best first.
    var offers: [Suggestion] {
        get { omnibox.offers }
        set { omnibox.offers = newValue }
    }
    /// The rest of the best match, drawn grey after the caret. Tab takes it.
    var ending: String? {
        get { omnibox.ending }
        set { omnibox.ending = newValue }
    }
    /// Which row the arrow keys have walked to, if any.
    var picked: Int? {
        get { omnibox.picked }
        set { omnibox.picked = newValue }
    }
    private var googleTask: Task<Void, Never>?
    private var googleGeneration = 0
    /// Google's answers for what was typed lately, kept for the field while
    /// it's open: a backspace is answered at once, and the answer to "why do"
    /// stands in for "why do p" until Google says more. Cleared when the
    /// field closes; never written anywhere.
    private var googleSaid: [String: [String]] = [:]
    private var googleOrder: [String] = []
    private lazy var googleSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 4
        return URLSession(configuration: config)
    }()
    /// Bumped when what was typed isn't an address and can't be searched for.
    @Published private(set) var refusals = 0 {
        didSet { omnibox.refusals = refusals }
    }
    /// Bumped whenever the cursor should go back into the field.
    var focusRequest: Int {
        get { omnibox.focusRequest }
        set { omnibox.focusRequest = newValue }
    }

    /// True while the field is a switcher rather than an address bar. ⌘K asks
    /// one question — which of the pages I already have open — and answering it
    /// with somewhere you went last week would be answering a different one.
    private var _summoning = false
    private(set) var summoning: Bool {
        get { _summoning }
        set {
            guard _summoning != newValue else { return }
            objectWillChange.send()
            _summoning = newValue
        }
    }
    /// True between the first ⌘K and letting go of ⌘.
    var cycling = false
    /// Open-tab finder / visual overview overlay (TabOverview.swift).
    @Published var tabSwitcher: TabSwitcherMode? { didSet { if tabSwitcher != nil { dismissOverlays(keeping: .switcher) } } }
    let tabSwitcherState = TabSwitcherState()
    /// Search query & focus signal for Settings › Search (`⌘F` inside Settings).
    @Published var settingsSearchQuery = ""
    @Published var settingsSearchFocusTick = 0

    func focusSettingsSearch() {
        settingsSearchFocusTick += 1
    }

    private weak var cachedActive: Tab?
    private var tabPositions: [Tab.ID: Int]?

    func position(of id: Tab.ID) -> Int? {
        if tabPositions == nil {
            var positions: [Tab.ID: Int] = [:]
            positions.reserveCapacity(tabs.count)
            for (index, tab) in tabs.enumerated() { positions[tab.id] = index }
            tabPositions = positions
        }
        return tabPositions?[id]
    }

    func tab(withID id: Tab.ID) -> Tab? {
        position(of: id).map { tabs[$0] }
    }

    var active: Tab? { cachedActive }
    var fieldShowing: Bool { editing || active?.isBlank ?? true }

    /// Keep private tabs, ⌘L and the narrow field beside a chat free of history cards.
    var newTabHomeShowing: Bool {
        prefs.newTabHome && prefs.usesAgent && !consulting && !summoning && !hasModalOverlay
            && active?.shy == false && (openingNewTab || (active?.isBlank == true && shownSplit == nil))
    }

    // A chat can already be sitting on an empty page. Its temporary New Tab
    // stands in for that page until dismissed or given an address.
    var blankBehindNewTab: Tab.ID? {
        openingNewTab && newTabHomeShowing && active?.isBlank == true ? activeID : nil
    }

    /// Typed plus whatever the field is quietly finishing for you.
    var completed: String {
        if let picked, offers.indices.contains(picked) { return offers[picked].key }
        return typed + (ending ?? "")
    }

    // MARK: - looking for something on the page

    @Published var finding = false
    private var pendingEvidence: AnyCancellable?
    private var evidenceScope: AnyCancellable?

    func openPassage(_ passage: AgentPassage) {
        // Two tabs can have the same URL but different contents. Prefer
        // the original tab if it's still showing the selected page.
        let original = tabs.first {
            $0.id.uuidString.prefix(8).lowercased() == passage.tab && $0.address == passage.url &&
                $0.failure == nil && $0.held == nil
        }
        guard let link = EvidenceLink(page: passage.url, selection: passage.text) else {
            if let original { select(original) }
            else { open(passage.url, foreground: true) }
            return
        }
        openEvidence(link, original: original)
    }

    /// Keep the quote on the Mac. A click reuses a matching page in this
    /// space and only searches once that exact document has finished loading.
    func openEvidence(_ link: EvidenceLink, original: Tab? = nil) {
        pendingEvidence = nil
        let matches = { (tab: Tab) in
            !tab.shy && !tab.bench && tab.failure == nil && tab.held == nil && tab.address == link.page
        }
        let target: Tab
        if let existing = original ?? active.flatMap({ matches($0) ? $0 : nil }) ?? tabs.first(where: matches) {
            target = existing
            select(existing)
        } else {
            target = open(link.page, foreground: true, agentGroup: "Agent")
        }
        let id = target.id
        // A sleeping tab keeps its last commit. Wait for the replacement
        // view to have a document, after the published values have settled.
        pendingEvidence = target.$committed.combineLatest(target.$loading, target.$failure)
            .receive(on: DispatchQueue.main)
            .prefix(untilOutputFrom: $activeID.filter { $0 != id })
            .first { [weak target] _ in
                guard let target, target.failure == nil else { return true }
                guard let web = target.built, !target.loading, !web.isLoading,
                      let url = web.url, url.absoluteString != "about:blank" else { return false }
                return target.committed == url
            }
            .sink { [weak self, weak target] _ in
                guard let self, let target, self.active === target, target.failure == nil else { return }
                guard target.committed == link.page, target.address == link.page, target.held == nil else {
                    self.announce("Source redirected. Opened the page without highlighting.")
                    return
                }
                self.openFind()
                if self.needle == link.passage { self.look(forward: true) }
                else { self.needle = link.passage }
                // Ordinary Find follows tab switches. A citation belongs to
                // one document until the user edits the query.
                self.evidenceScope = self.$activeID.combineLatest(target.$address, target.$loading)
                    .first { $0.0 != id || $0.1 != link.page || $0.2 }
                    .sink { [weak self] _ in self?.closeFind() }
            }
    }

    let findState = FindState()
    private var findCountWork: DispatchWorkItem?
    var needle: String {
        get { findState.needle }
        set {
            guard findState.needle != newValue else { return }
            pendingEvidence = nil
            evidenceScope = nil
            findState.needle = newValue
            findIndex = 0
            scheduleFindCount()
            look(forward: true, resetIndex: true)
        }
    }
    /// Set when the page doesn't hold what was asked for.
    private(set) var missed: Bool {
        get { findState.missed }
        set { if findState.missed != newValue { findState.missed = newValue } }
    }
    private(set) var findMatches: Int {
        get { findState.matches }
        set { if findState.matches != newValue { findState.matches = newValue } }
    }
    private(set) var findIndex: Int {
        get { findState.index }
        set { if findState.index != newValue { findState.index = newValue } }
    }
    private(set) var findFocus: Int {
        get { findState.focus }
        set { if findState.focus != newValue { findState.focus = newValue } }
    }

    func openFind() {
        guard active?.isBlank == false else { return }
        pendingEvidence = nil
        finding = true
        findFocus += 1
        if !needle.isEmpty { countFindMatches() }
    }

    func closeFind() {
        guard finding else { return }
        pendingEvidence = nil
        findCountWork?.cancel()
        findCountWork = nil
        finding = false
        needle = ""
        missed = false
        findMatches = 0
        findIndex = 0
        // There is no public way to call off a find, but letting go of the
        // selection is what taking the highlight away amounts to.
        active?.built?.evaluateInSearch("window.getSelection().removeAllRanges()")
    }

    private func scheduleFindCount() {
        findCountWork?.cancel()
        findCountWork = nil
        guard !needle.isEmpty else {
            findMatches = 0
            findIndex = 0
            return
        }
        let work = DispatchWorkItem { [weak self, weak target = active] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.findCountWork = nil
                guard let target, self.active === target else { return }
                self.countFindMatches()
            }
        }
        findCountWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
    }

    func findCountScript(for query: String) -> String? {
        guard !query.isEmpty,
              let encoded = try? JSONSerialization.data(withJSONObject: [query]),
              let json = String(data: encoded, encoding: .utf8)
        else { return nil }
        return """
        (() => {
          const q = (\(json))[0].toLowerCase();
          if (!q || !document.body) return 0;
          const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
          const vis = new WeakMap();
          let count = 0, node;
          while ((node = walker.nextNode())) {
            const raw = node.nodeValue;
            if (!raw || raw.length < q.length) continue;
            const text = raw.toLowerCase();
            let pos = text.indexOf(q);
            if (pos === -1) continue;
            const p = node.parentElement;
            if (!p) continue;
            let ok = vis.get(p);
            if (ok === undefined) {
              const tag = p.tagName;
              ok = tag !== 'SCRIPT' && tag !== 'STYLE' && tag !== 'NOSCRIPT'
                && (p.offsetParent !== null || getComputedStyle(p).position === 'fixed');
              vis.set(p, ok);
            }
            if (!ok) continue;
            while (pos !== -1) {
              count++;
              if (count >= 1000) return 1000;
              pos = text.indexOf(q, pos + q.length);
            }
          }
          return count;
        })()
        """
    }

    private func countFindMatches() {
        findCountWork?.cancel()
        findCountWork = nil
        let query = needle
        guard let web = active?.web, let js = findCountScript(for: query) else {
            findMatches = 0
            findIndex = 0
            return
        }
        web.evaluateInSearch(js) { [weak self, weak web] result in
            MainActor.assumeIsolated {
                guard let self, let web, self.active?.built === web, self.needle == query else { return }
                let total = (result as? NSNumber)?.intValue ?? 0
                self.findMatches = total
                if total == 0 {
                    self.findIndex = 0
                } else if self.findIndex == 0 || self.findIndex > total {
                    self.findIndex = 1
                }
            }
        }
    }

    func look(forward: Bool, resetIndex: Bool = false) {
        let query = needle
        guard !query.isEmpty, let web = active?.web else {
            missed = false
            findMatches = 0
            findIndex = 0
            return
        }
        let configuration = WKFindConfiguration()
        configuration.backwards = !forward
        configuration.caseSensitive = false
        configuration.wraps = true
        web.find(query, configuration: configuration) { [weak self, weak web] result in
            MainActor.assumeIsolated {
                guard let self, let web, self.active?.built === web, self.needle == query else { return }
                self.missed = !result.matchFound
                guard result.matchFound else {
                    self.findIndex = 0
                    return
                }
                let total = max(1, self.findMatches)
                if resetIndex || self.findIndex == 0 {
                    self.findIndex = 1
                } else if forward {
                    self.findIndex = (self.findIndex % total) + 1
                } else {
                    self.findIndex = self.findIndex <= 1 ? total : self.findIndex - 1
                }
            }
        }
    }

    struct MediaEntry: Identifiable {
        let tab: Tab
        let space: Space?
        var id: Tab.ID { tab.id }
    }

    /// All currently playing or muted tabs across the active Space and any parked Spaces.
    func mediaEntries() -> [MediaEntry] {
        var entries: [MediaEntry] = tabs
            .filter { !$0.isBlank && ($0.noisy || $0.muted) }
            .map { MediaEntry(tab: $0, space: nil) }
        guard prefs.usesSpaces else { return entries }
        for space in spaces where space.id != spaceID {
            guard let row = parked[space.id] else { continue }
            for tab in row.tabs where !tab.isBlank && (tab.noisy || tab.muted) {
                entries.append(MediaEntry(tab: tab, space: space))
            }
        }
        return entries
    }

    /// Switches Spaces if necessary and brings an audio/media tab to the front.
    func jumpToMedia(_ entry: MediaEntry) {
        if let space = entry.space, space.id != spaceID {
            switchSpace(to: space.id)
        }
        select(entry.tab)
    }

    /// ⌘⇧M. Whatever is making noise in this tab stops making noise.
    func pauseMedia() {
        guard let tab = active else { return }
        tab.web.pauseAllMediaPlayback()
        announce("Paused")
    }

    // MARK: - taking things off pages

    let curtain = Curtain()
    let loot = Loot()
    let floater = Float()
    /// True while the pointer is picking things to hide.
    @Published private(set) var veiling = false
    /// True while the list of what is hidden here is up.
    @Published var reviewing = false {
        didSet {
            if reviewing {
                dismissOverlays(keeping: .reviewing)
            } else {
                stopPeeking()
            }
        }
    }

    var hereHost: String? { curtain.host(of: active?.address) }
    var hereVeils: [Veil] { curtain.veils(on: hereHost) }
    var hereDarkMode: Bool { curtain.isDarkMode(on: hereHost) }
    var hereCustomCSS: String { curtain.boost(on: hereHost).css }
    var hereHasBoost: Bool { !curtain.boost(on: hereHost).isEmpty }

    func toggleSiteDarkMode() {
        guard let host = hereHost else { return }
        objectWillChange.send()
        curtain.toggleDarkMode(on: host)
        reapplyCurtain(for: host)
        announce(curtain.isDarkMode(on: host) ? "Force dark mode on" : "Force dark mode off")
    }

    func setSiteCustomCSS(_ css: String) {
        guard let host = hereHost else { return }
        objectWillChange.send()
        curtain.setCustomCSS(css, on: host)
        reapplyCurtain(for: host)
        announce("Updated site CSS")
    }

    func clearSiteBoost() {
        guard let host = hereHost else { return }
        objectWillChange.send()
        curtain.clearBoost(on: host)
        reapplyCurtain(for: host)
        announce("Cleared site boost")
    }

    func restyleSiteWithAgent() {
        guard let host = hereHost, prefs.usesAgent else { return }
        reviewing = false
        if !consulting {
            talkToColumn()
        } else {
            if agentFull { agentFull = false }
            focusAgent()
        }
        agent.draft = "Write clean, minimal custom CSS overrides for \(host) to improve typography, spacing, and clutter removal. Return only the CSS block so I can paste it into Site Boost."
    }

    private func reapplyCurtain(for host: String) {
        let css = curtain.css(on: host)
        for tab in tabs + parkedTabs where curtain.host(of: tab.address) == host {
            tab.arm(hiding: css)
            tab.applyVeils(css)
        }
    }

    /// ⌘⇧H. Point at anything on the page and it goes, for good, on this site.
    func toggleHiding() {
        guard let tab = active, !tab.isBlank else { return }
        if veiling {
            veiling = false
            tab.stopPicking()
        } else {
            reviewing = false
            veiling = true
            tab.startPicking()
        }
    }

    /// ⌘Z, while pointing: the last thing you took off comes back.
    func undoHiding() {
        guard let host = hereHost, let back = curtain.undo(on: host) else { return }
        redress()
        announce("\(back.label) is back")
    }

    /// The pointer resting on a row in the list brings that one thing back,
    /// outlined, and scrolls the page to it.
    func peek(_ veil: Veil) {
        guard let tab = active else { return }
        tab.peek(veil.selector, keeping: curtain.css(on: hereHost, without: veil.selector))
    }

    func stopPeeking() {
        active?.unpeek(curtain.css(on: hereHost))
    }

    func restore(_ veil: Veil) {
        guard let host = hereHost else { return }
        curtain.restore(veil, on: host)
        redress()
    }

    func restoreAll() {
        guard let host = hereHost else { return }
        curtain.restoreAll(on: host)
        redress()
        reviewing = false
        announce("Everything is back")
    }

    /// True while Jev is looking at the page.
    @Published private(set) var tidying = false

    /// What the ad blocker let through — the cookie bar, the sign-up
    /// overlay, the sponsored card — hidden on this site by Jev, as if you
    /// had pointed at each (see Tidy.swift). Then the list of what's hidden
    /// here, so what went is in plain sight and one Restore away.
    /// `tab` and `done` are the bench's: a tab of its own, and every line
    /// with Jev's odds.
    func tidy(_ given: Tab? = nil, then done: ((Tidy.Outcome) -> Void)? = nil) {
        // Hidden things are kept by site, so a page with none can't be tidied.
        guard let tab = given ?? active, !tab.isBlank, !tidying, let host = curtain.host(of: tab.address) else {
            done?(.unreadable)
            return
        }
        if veiling, given == nil { toggleHiding() }
        tidying = true
        announce("Tidying…")
        Task {
            let outcome = await Tidy.run(on: tab.web)
            tidying = false
            done?(outcome)
            switch outcome {
            case .signedOut:
                announce("Tidying needs a CodeGraff sign-in. Settings › Sync")
            case .unreadable:
                announce("This page couldn't be read")
            case .unavailable(let why):
                announce("Jev is unavailable (\(why))")
            case .judged(let judged):
                let found = judged.filter(\.hides).map(\.candidate)
                guard !found.isEmpty else {
                    announce("Nothing to tidy here")
                    return
                }
                for candidate in found {
                    curtain.hide(candidate.selector, label: candidate.label, note: candidate.note + " · tidied", on: host)
                }
                let css = curtain.css(on: host)
                tab.arm(hiding: css)
                tab.applyVeils(css)
                announce(found.count == 1 ? "Tidied one thing away" : "Tidied \(found.count) things away")
                if given == nil, tab.id == activeID { reviewing = true }
            }
        }
    }

    /// Both the page in front of you and the one that loads next time.
    private func redress() {
        guard let tab = active else { return }
        let css = curtain.css(on: hereHost)
        tab.arm(hiding: css)
        tab.applyVeils(css)
    }

    // MARK: - passwords

    /// A name and password a page has just sent, waiting to be offered a place
    /// in the keychain. Held only until you answer.
    @Published private(set) var offering: Offer?

    struct Offer: Equatable {
        let login: Login
        /// The same account is already kept, with a different password.
        let changed: Bool
    }

    /// The accounts kept for the site whose sign-in box has the caret, and
    /// where that box is — a list hangs from it, and a click fills the form.
    /// Nothing is put into a page until you have pointed at it.
    private(set) var suggesting: Suggesting? {
        get { overlayState.suggesting }
        set { if overlayState.suggesting != newValue { overlayState.suggesting = newValue } }
    }
    /// Active Dia-style floating text selection bar on the front tab.
    var pageSelection: PageSelection? {
        get { overlayState.pageSelection }
        set { if overlayState.pageSelection != newValue { overlayState.pageSelection = newValue } }
    }
    /// Visual `⌃Tab` MRU tab switcher order & currently highlighted tab.
    @Published private(set) var tabCycleOrder: [Tab] = [] { didSet { if !tabCycleOrder.isEmpty { dismissOverlays(keeping: .tabCycle) } } }
    @Published private(set) var tabCycleSelectedID: Tab.ID?
    @Published private(set) var tabCycleVisible = false
    private var cycleDelay: Task<Void, Never>?

    var isTabCycling: Bool { !tabCycleOrder.isEmpty }

    struct Suggesting: Equatable {
        let tab: Tab.ID
        var spot: CGRect
        let logins: [Login]
        /// The Mac's passkeys for a page waiting for one under its field.
        var passkeys: [Passkeys.Offered] = []
        /// The page the list was made for: its site, and whether it came in
        /// the clear. A click fills only a page that still is that one.
        let host: String
        let clear: Bool
        /// When it came up. A page can put the caret in a sign-in box
        /// itself, an invisible one under the pointer included: a click that
        /// was already on its way is not a choice, so the list takes none for
        /// its first half second, as Chrome's does.
        var shown = Date()
    }
    /// Set once you have picked, so the list doesn't come straight back for
    /// the box you are still in. Cleared when the caret leaves the boxes.
    private var pickedInto: Tab.ID?
    /// The list is taken down a beat after the caret leaves, not the same
    /// instant: clicking a row can take the caret out of the page first, and
    /// a list that vanished on the way down would never be clicked.
    private var lowering: DispatchWorkItem?
    /// The page whose accounts were last looked up for the box the caret is
    /// in. The box reports where it is on every frame of a scroll so the
    /// list can follow it; the keychain is asked once per box, not per frame.
    private var looked: (tab: Tab.ID, host: String, clear: Bool)?
    /// The sign-in box the caret is in, for a list that changes while it is
    /// there: the page's passkeys arrive when they arrive.
    var field: (tab: Tab.ID, spot: CGRect, passwords: Bool)?

    func keepOffer() {
        guard let offer = offering else { return }
        offering = nil
        let login = offer.login
        guard Vault.save(host: login.host, user: login.user, password: login.password, used: Date(), clear: login.clear) else {
            announce("The keychain refused it")
            return
        }
        relist()
        announce(offer.changed ? "Password updated for \(login.host)" : "Password saved for \(login.host)")
    }

    func dropOffer() { offering = nil }

    /// Never for this site. Some sites you sign into on purpose with nothing
    /// you want remembered.
    func neverOffer() {
        guard let offer = offering else { return }
        Vault.never(offer.login.host)
        offering = nil
        announce("Never for \(offer.login.host)")
    }

    /// The caret in a sign-in box: the accounts kept for this site, and the
    /// Mac's passkeys for a page waiting for one, hang from the box, and go
    /// when the caret does. Nothing is filled on its own — the way Safari
    /// does it, and what a person expects.
    private func hang(from tab: Tab, _ spot: CGRect?, passwords: Bool) {
        guard let spot else {
            if field?.tab == tab.id { field = nil }
            if looked?.tab == tab.id { looked = nil }
            if pickedInto == tab.id { pickedInto = nil }
            guard suggesting?.tab == tab.id else { return }
            lowering?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, suggesting?.tab == tab.id else { return }
                suggesting = nil
            }
            lowering = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
            return
        }
        lowering?.cancel()
        field = (tab.id, spot, passwords)
        guard tab.id == activeID, pickedInto != tab.id,
              let host = curtain.host(of: tab.pageAddress)
        else { return }
        // A page that came over plain http can have been written by
        // anyone on the way here — a café's network, a hotel's. It is
        // offered only what was kept from plain http too, never an
        // account kept from the https site of the same name.
        let inTheClear = tab.pageAddress?.scheme?.lowercased() == "http"
        // The same box, moved by a scroll: the list up follows it, keeping
        // its accounts and the moment it came up (a click is refused for
        // its first half second, which every frame used to start again);
        // a box with no accounts stays without, and the keychain isn't
        // asked again until the caret leaves.
        if let looked, looked.tab == tab.id, looked.host == host, looked.clear == inTheClear {
            if var up = suggesting, up.tab == tab.id, up.spot != spot {
                up.spot = spot
                suggesting = up
            }
            return
        }
        looked = (tab.id, host, inTheClear)
        // Passwords only for a box that goes with one: a box for passkeys
        // alone has no password to put anywhere.
        let known = prefs.fillsPasswords && passwords
            ? Array(Vault.logins(matching: host).filter { !inTheClear || $0.clear }.prefix(5)) : []
        let passkeys = Passkeys.shared.offered(in: tab.built)
        guard !known.isEmpty || !passkeys.isEmpty else {
            suggesting = nil
            return
        }
        // What is under the pointer changed: the half second starts again.
        if let up = suggesting, up.tab == tab.id, up.logins == known, up.passkeys == passkeys {
            suggesting?.spot = spot
            return
        }
        suggesting = Suggesting(tab: tab.id, spot: spot, logins: known, passkeys: passkeys, host: host, clear: inTheClear)
    }

    /// One of the accounts in the list, picked by name.
    func choose(_ login: Login) {
        lowering?.cancel()
        guard let list = suggesting, let tab = tabs.first(where: { $0.id == list.tab }) else { return }
        guard Date().timeIntervalSince(list.shown) > 0.5 else { return }
        suggesting = nil
        // The tab may have gone somewhere else while the list was up: a
        // redirect, a script. What was offered for one site is never put
        // into another's page.
        guard curtain.host(of: tab.pageAddress) == list.host,
              (tab.pageAddress?.scheme?.lowercased() == "http") == list.clear
        else { return }
        pickedInto = tab.id
        tab.fill(user: login.user, password: login.password) { [weak self] worked in
            if !worked { self?.announce("Couldn't find the sign-in fields anymore") }
        }
        Vault.touch(login)
    }

    /// One of the passkeys in the list: the Mac's sheet for it, and the
    /// page's request answered with it.
    func choose(_ passkey: Passkeys.Offered) {
        lowering?.cancel()
        guard let list = suggesting, let tab = tabs.first(where: { $0.id == list.tab }), let web = tab.built else { return }
        guard Date().timeIntervalSince(list.shown) > 0.5 else { return }
        suggesting = nil
        guard curtain.host(of: tab.pageAddress) == list.host,
              (tab.pageAddress?.scheme?.lowercased() == "http") == list.clear
        else { return }
        pickedInto = tab.id
        Passkeys.shared.sign(in: web, with: passkey.id)
    }

    func dropChoice() { suggesting = nil }

    // The list of what is kept.

    @Published var managing = false { didSet { if managing { dismissOverlays(keeping: .passwords); relist() } } }
    /// The list, without secrets: see `Kept` and `Vault.all()`.
    @Published var saved: [Kept] = []
    @Published var hunting = ""

    struct SiteRow {
        let host: String
        let logins: [Kept]
    }

    /// Grouped by site, filtered by what has been typed.
    var shownSites: [SiteRow] {
        let needle = hunting.trimmingCharacters(in: .whitespaces).lowercased()
        let rows = needle.isEmpty ? saved : saved.filter {
            $0.host.contains(needle) || $0.user.lowercased().contains(needle)
        }
        let groups = Dictionary(grouping: rows, by: \.host)
        return groups.keys.sorted().map { host in
            SiteRow(host: host, logins: groups[host]!.sorted { $0.user < $1.user })
        }
    }

    func relist() { saved = Vault.all() }

    func keep(host: String, user: String, password: String) {
        guard Vault.save(host: host, user: user, password: password) else {
            announce("The keychain refused it")
            return
        }
        relist()
        announce("Kept for \(host)")
    }

    func forget(_ login: Kept) {
        Vault.forget(host: login.host, user: login.user)
        relist()
    }

    /// A password copied is asked for the way one shown is. It goes on this
    /// Mac's clipboard only, not to your other devices', marked concealed
    /// and transient, which is what clipboard managers go by to keep it out
    /// of their history, and it is taken off again after a minute and a
    /// half unless something else has been copied since.
    func copy(_ login: Kept) {
        Vault.prove("copy the password for \(login.host)") { [weak self] ok in
            guard ok, let self else { return }
            // Read here, once the Mac has said who this is: what the panel
            // drew its list from holds no secrets.
            guard let password = Vault.secret(of: login) else {
                self.announce("The keychain refused it")
                return
            }
            let board = NSPasteboard.general
            board.prepareForNewContents(with: .currentHostOnly)
            board.setString(password, forType: .string)
            board.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
            board.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
            let copied = board.changeCount
            DispatchQueue.main.asyncAfter(deadline: .now() + 45) {
                if board.changeCount == copied { board.clearContents() }
            }
            announce("Password copied (clears in 45 s)")
        }
    }

    /// Whether another browser's folder can be read, and if macOS keeps it
    /// shut (Chromium.locked), why, and the way in. From macOS 27 a list
    /// built into the system — Chrome, Brave, Edge and Firefox among it —
    /// keeps each one's folder to that browser's own developer: the prompt
    /// about other apps' data doesn't open it, nor does choosing it in an
    /// Open panel. Full Disk Access does — the way Brave and Edge ask for it
    /// too — and it counts from the moment it's switched on, so the import
    /// waits for it: `go` runs now if the folder can be read, or else by
    /// itself once it can, while they're in System Settings. True when it
    /// ran now.
    /// Registers `browse` (with access still off) in macOS System Settings ›
    /// Privacy & Security › Full Disk Access so the user can flip its switch
    /// directly without having to hunt for `/Applications/browse.app` via `+`.
    /// Reading Chrome's macOS 27 `com.apple.macl` folder alone fails with EPERM
    /// without adding an entry to `SystemPolicyAllFiles`; attempting a benign
    /// read of Safari's bookmarks directory triggers `tccd` to list `browse`.
    nonisolated static func registerForFullDiskAccessList() {
        guard !Store.testing else { return }
        let safariDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Safari", isDirectory: true)
        let safariBookmarks = safariDir.appendingPathComponent("Bookmarks.plist")
        _ = try? FileManager.default.contentsOfDirectory(atPath: safariDir.path)
        _ = try? FileHandle(forReadingFrom: safariBookmarks)
    }

    @discardableResult
    func unlock(_ source: ImportSource, then go: @escaping () -> Void) -> Bool {
        guard source.locked else { go(); return true }
        Self.registerForFullDiskAccessList()
        let alert = NSAlert()
        alert.messageText = "macOS keeps \(source.name)'s folder for \(source.name) alone"
        alert.informativeText = """
        Since macOS 27, only \(source.name) itself, and apps you give Full Disk Access, can read it. \
        Turn on browse under Full Disk Access in System Settings (or click + at the bottom-left and choose browse from Applications if it hasn't appeared yet). \
        The import carries on by itself once enabled (or quit and reopen browse if needed).

        Without it: \(source.name)'s own exports come in too. Its bookmarks file under Bookmarks › Safari \
        or a file…, and its passwords CSV under Passwords.
        """
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Not Now")
        guard alert.runModal() == .alertFirstButtonReturn,
              let settings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
        else { return false }
        Self.registerForFullDiskAccessList()
        // Give tccd a moment to record the denied SystemPolicyAllFiles entry so
        // System Settings renders browse in the list right away.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            NSWorkspace.shared.open(settings)
        }
        // Looked at once a second for five minutes: long enough to find the
        // switch, and one waiting import at a time.
        unlockWatch?.cancel()
        unlockWatch = Task { [weak self] in
            for _ in 0..<300 {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                if !source.locked {
                    self.unlockWatch = nil
                    self.announce("Full Disk Access is on — bringing \(source.name)'s things over")
                    go()
                    return
                }
            }
        }
        return false
    }

    /// The same, for a Chromium browser.
    @discardableResult
    func unlock(_ source: Chromium.Source, then go: @escaping () -> Void) -> Bool {
        unlock(.chromium(source), then: go)
    }

    private var unlockWatch: Task<Void, Never>?

    /// What came back from another browser's store, put in the keychain,
    /// with the sites it was told never to ask about. Saving one already
    /// kept updates it, so bringing the same in again adds nothing twice.
    /// Returns how many were kept.
    func keep(_ found: Chromium.Found) -> Int {
        var kept = 0
        for login in found.logins
        where Vault.save(host: login.host, user: login.user, password: login.password, used: login.used, clear: login.clear) {
            kept += 1
        }
        var never = Vault.never
        found.never.forEach { never.insert($0) }
        Vault.never = never
        relist()
        return kept
    }

    /// The same, said as it lands.
    func took(_ outcome: Result<Chromium.Found, Error>, from name: String) {
        switch outcome {
        case .success(let found):
            let kept = keep(found)
            let locked = found.undecrypted > 0 ? " (\(found.undecrypted) couldn't be decrypted)" : ""
            announce((kept == 0 ? "Nothing new in \(name)" : "\(kept) passwords from \(name)") + locked)
        case .failure(Chromium.Trouble.noPassphrase):
            announce("\(name) didn't give up its keychain key")
        case .failure(Mozilla.Trouble.primaryPassword):
            announce("\(name) has a primary password — export your passwords from it and bring in the CSV file")
        case .failure:
            announce("Nothing readable in \(name)")
        }
    }

    /// The other browser's history, into this one's. Off the main thread for
    /// the reading; the merge itself is a moment.
    func takePlaces(from source: ImportSource, profile: String? = nil, then done: @escaping (Int) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let places = source.places(profile: profile, limit: 10_000)
            DispatchQueue.main.async {
                for place in places {
                    self.history.take(place.url, title: place.title, count: place.count, last: place.last)
                }
                self.history.settle()
                done(places.count)
            }
        }
    }

    /// Each of the other browser's profiles as a space of its own, signed in
    /// where that profile was: its cookies put in the space's own store. The
    /// first profile goes into the first space only while that has no
    /// sign-ins of its own — a first run — so nothing here is written over;
    /// a profile brought in before goes back into its space.
    func takeSignIns(from source: Chromium.Source, profile: String? = nil) async -> String {
        let profiles = Chromium.profiles(in: source).filter { profile == nil || $0.folder.lastPathComponent == profile }
        let read = await Task.detached(priority: .userInitiated) { () -> Result<[(Chromium.Profile, [HTTPCookie])], Error> in
            Result {
                let key = try Chromium.key(for: source)
                return try profiles.map { ($0, try Chromium.cookies(in: $0, key: key)) }
            }
        }.value
        guard case .success(let found) = read else {
            return "sign-ins: macOS didn't hand over \(source.name)'s key — allow it and try again"
        }
        var firstFree = await Store.websites.httpCookieStore.allCookies().isEmpty
        var spacesUsed = 0
        var count = 0
        for (profile, jar) in found where !jar.isEmpty {
            let id: UUID
            if firstFree {
                id = Space.firstID
                firstFree = false
            } else if let kept = spaces.first(where: { $0.name == profile.name && !$0.isFirst && $0.sharesSignIns != true }) {
                id = kept.id
            } else {
                let made = Space(id: UUID(), name: profile.name, colour: 0, icon: freeIcon, sharesSignIns: false)
                spaces.append(made)
                Spaces.write(spaces)
                id = made.id
            }
            let store = Spaces.store(for: id).httpCookieStore
            for cookie in jar { await store.setCookie(cookie) }
            spacesUsed += 1
            count += jar.count
        }
        if spacesUsed > 1 { prefs.usesSpaces = true }
        return spacesUsed > 1 ? "signed in as \(spacesUsed) profiles, each a space" : "\(count) sign-ins"
    }

    /// Takes in a CSV as Google Password Manager exports one. The file is read
    /// once and never copied.
    func importPasswords() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        panel.allowsMultipleSelection = false
        panel.prompt = "Import"
        panel.message = "A passwords export, as Chrome, Dia or Google Password Manager write it."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let text = try? String(contentsOf: url, encoding: .utf8) else {
            announce("Couldn't read that file as text")
            return
        }
        let result = Vault.take(csv: text)
        relist()
        announce(
            result.skipped == 0
                ? "\(result.kept) passwords in the keychain"
                : "\(result.kept) in the keychain, \(result.skipped) skipped"
        )
    }

    /// Safari's things, from the zip its File › Export Browsing Data to
    /// File… writes (see SafariImport.swift) — or a bookmarks file from any
    /// browser. `done` hears what came over, as the announcement says it.
    func importExport(then done: ((String) -> Void)? = nil) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.zip, .html, .json, .commaSeparatedText]
        panel.allowsMultipleSelection = false
        panel.prompt = "Import"
        panel.message = "A file another browser exported: Safari's File › Export Browsing Data to File… (.zip), bookmarks (.html), or passwords (.csv)."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let outcome = Result { try SafariExport.read(url) }
            DispatchQueue.main.async {
                guard case .success(let found) = outcome else {
                    self.announce("Nothing to bring in from that file")
                    done?("nothing readable in that file")
                    return
                }
                var lines: [String] = []
                if !found.bookmarks.isEmpty {
                    self.bookmarks.take(found.bookmarks, from: found.from)
                    lines.append("\(Bookmarks.count(found.bookmarks)) bookmarks")
                }
                if !found.places.isEmpty {
                    for place in found.places {
                        self.history.take(place.url, title: place.title, count: place.count, last: place.last)
                    }
                    self.history.settle()
                    lines.append("\(found.places.count) places")
                }
                if let csv = found.passwords {
                    let result = Vault.take(csv: csv)
                    lines.append("\(result.kept) passwords")
                }
                self.relist()
                var said = lines.joined(separator: " · ")
                if found.passwords != nil { said += " — the export has your passwords unencrypted, so delete it" }
                self.announce(said.isEmpty ? "Nothing to bring in from that file" : said)
                done?(said)
            }
        }
    }

    // MARK: - what is kept, and getting rid of it

    enum RecallMode {
        case history, clearing
    }

    // One state keeps closing History from leaving its clearing controls open.
    @Published var recallMode: RecallMode? { didSet { if recallMode != nil { dismissOverlays(keeping: .history) } } }
    var recalling: Bool {
        get { recallMode != nil }
        set { recallMode = newValue ? .history : nil }
    }
    @Published var hoarding = false {
        didSet {
            if hoarding {
                dismissOverlays(keeping: .downloads)
            } else if !downloadsHunt.isEmpty {
                downloadsHunt = ""
            }
        }
    }
    @Published var recallHunt = ""
    @Published var downloadsHunt = ""

    /// Cookies, caches, local storage — everything a site left on this Mac,
    /// in every space. Clearing it signs you out of everything, which is
    /// the point.
    func clearSites() {
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        for space in spaces {
            Spaces.store(for: space.id).removeData(ofTypes: types, modifiedSince: .distantPast) {}
        }
        announce("Signed out of everything")
    }

    /// Only what was fetched to draw pages, not what identifies you.
    func clearCache() {
        let types: Set<String> = [
            WKWebsiteDataTypeDiskCache,
            WKWebsiteDataTypeMemoryCache,
            WKWebsiteDataTypeOfflineWebApplicationCache,
            WKWebsiteDataTypeFetchCache,
        ]
        for space in spaces {
            Spaces.store(for: space.id).removeData(ofTypes: types, modifiedSince: .distantPast) {}
        }
        announce("Cache cleared")
    }

    @Published var translatingText: String?

    /// Visual `⌃Tab` / `⌃⇧Tab` MRU preview switcher: holding Control cycles
    /// recent tabs with live thumbnails; releasing Control commits the switch.
    func stepMRU(_ direction: Int) {
        if openingNewTab { dismiss(); return }
        guard tabs.count > 1 else {
            if talkOnStage && active?.isChat != true { leaveStage() }
            return
        }
        if tabCycleOrder.isEmpty {
            guard let active else { return }
            let others = tabs.filter { $0.id != active.id }.sorted { $0.lastSelected > $1.lastSelected }
            tabCycleOrder = [active] + others
            // A tap can switch on release without flashing thumbnails or
            // capturing pages the user won't see.
            cycleDelay = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .milliseconds(135)) } catch { return }
                guard let self, let index = tabCycleOrder.firstIndex(where: { $0.id == self.tabCycleSelectedID }) else { return }
                primeMRUPreviews(around: index, in: tabCycleOrder)
                tabCycleVisible = true
            }
        }
        let current = tabCycleOrder.firstIndex { $0.id == tabCycleSelectedID } ?? 0
        let next = (current + direction + tabCycleOrder.count) % tabCycleOrder.count
        tabCycleSelectedID = tabCycleOrder[next].id
        if tabCycleVisible { primeMRUPreviews(around: next, in: tabCycleOrder) }
    }

    private func primeMRUPreviews(around index: Int, in order: [Tab]) {
        guard !order.isEmpty else { return }
        let maxVisible = 7
        let start = max(0, min(index - maxVisible / 2, order.count - maxVisible))
        let end = min(order.count, start + maxVisible)
        for tab in order[start..<end] where !tab.isBlank {
            TabPreviewCache.shared.request(tab, width: 320)
        }
    }

    func commitTabCycle() {
        guard let id = tabCycleSelectedID else { return }
        cancelTabCycle()
        if let tab = tab(withID: id) { select(tab) }
    }

    func pickFromTabCycle(_ tab: Tab) {
        cancelTabCycle()
        if tabs.contains(where: { $0.id == tab.id }) { select(tab) }
    }

    func cancelTabCycle() {
        guard !tabCycleOrder.isEmpty else { return }
        cycleDelay?.cancel()
        cycleDelay = nil
        tabCycleVisible = false
        tabCycleOrder = []
        tabCycleSelectedID = nil
    }

    /// Arc-style auto-archive: closes untouched unpinned tabs older than
    /// `prefs.autoArchiveHours` (recording them in closed-tab history so
    /// `⌘⇧T` or History brings any tab back immediately).
    func archiveStaleTabs() {
        let hours = prefs.autoArchiveHours
        guard hours > 0 else { return }
        let cutoff = Date().addingTimeInterval(-Double(hours) * 3600)
        let stale = tabs.filter { tab in
            tab.id != activeID && tab.pin == nil && !tab.isBlank && !tab.isChat && !tab.noisy && tab.touched < cutoff
        }
        guard !stale.isEmpty else { return }
        for tab in stale { close(tab) }
    }

    func askAboutSelection(_ text: String, from tab: Tab) {
        guard agent.asking == nil else {
            announce("Answer graff's question before attaching selected text")
            return
        }
        guard prefs.usesAgent, prefs.agentSelection, tabs.contains(where: { $0 === tab }),
              let passage = AgentPassage(text: text, from: tab) else { return }
        select(tab)
        agent.passage = passage
        if agent.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            agent.draft = "Explain this passage."
        }
        talkToColumn()
    }

    /// Never interrupt a running model turn to refresh the browser login.
    func signedIn() {
        if !ModelBilling.shared.hasSelection {
            for session in loadedAgents where session.phase == .signedOut(.codeGraff) {
                session.reconnect()
            }
        }
        Sync.shared.nudge(after: 1)
        announce("Signed in to CodeGraff")
    }

    func clearHistory() {
        history.forget()
        // The sites' icons are a list of where you have been, too.
        Favicons.shared.forgetAll()
        announce("History cleared")
    }

    /// The last few places, for the History menu.
    var recentlyVisited: [History.Trace] {
        history.recent()
    }

    // MARK: - the camera and the microphone

    /// A page asking to see or hear you, waiting for an answer. WebKit hands
    /// over a decision handler and holds the page until it is called — so this
    /// keeps the handler and the question together, and never drops either.
    struct CaptureAsk: Equatable, Identifiable {
        let host: String
        let wants: String
        var id: String { host + wants }
    }

    struct SavedPermission: Identifiable, Equatable {
        let key: String
        let origin: String
        let kind: String
        let allowed: Bool
        var id: String { key }
    }

    @Published private(set) var permissionsRevision = 0
    @Published var asking: CaptureAsk?
    var decide: ((WKPermissionDecision) -> Void)?
    var askedAbout = ""

    func allowCapture() { answerCapture(.grant) }
    func denyCapture() { answerCapture(.deny) }

    private func answerCapture(_ decision: WKPermissionDecision) {
        guard let decide else { return }
        // Remembered per site, so a call you take every week asks once.
        if !askedAbout.isEmpty {
            Store.settings.set(decision == .grant, forKey: "capture." + askedAbout)
            permissionsRevision += 1
        }
        decide(decision)
        self.decide = nil
        askedAbout = ""
        asking = nil
    }

    /// Everything a site has been allowed or refused, for the day you want to
    /// change your mind.
    func forgetCaptureChoices() {
        for key in Store.settings.dictionaryRepresentation().keys
        where key.hasPrefix("capture.") {
            Store.settings.removeObject(forKey: key)
        }
        permissionsRevision += 1
        announce("Camera and microphone choices forgotten")
    }

    func savedCaptureChoices() -> [SavedPermission] {
        var out: [SavedPermission] = []
        for (key, value) in Store.settings.dictionaryRepresentation() where key.hasPrefix("capture.") {
            guard let allowed = value as? Bool else { continue }
            let rest = String(key.dropFirst("capture.".count))
            guard let split = rest.lastIndex(of: "|") else { continue }
            let origin = String(rest[..<split])
            guard !origin.isEmpty else { continue }
            let suffix = String(rest[rest.index(after: split)...])
            let kind: String = switch suffix {
            case "0": "Camera"
            case "1": "Microphone"
            case "2": "Camera & Microphone"
            case "location": "Location"
            case "notifications": "Notifications"
            default: "Permission"
            }
            out.append(SavedPermission(key: key, origin: origin, kind: kind, allowed: allowed))
        }
        return out.sorted { ($0.origin, $0.kind) < ($1.origin, $1.kind) }
    }

    func resetCaptureChoice(key: String) {
        Store.settings.removeObject(forKey: key)
        permissionsRevision += 1
        announce("Permission reset — site will ask next time")
    }

    func requestNotificationPermission(host: String, origin: String, done: @escaping (Bool) -> Void) {
        guard decide == nil else {
            done(false)
            return
        }
        decide = { done($0 == .grant) }
        askedAbout = "\(origin)|notifications"
        asking = CaptureAsk(host: host, wants: "notifications")
    }

    // MARK: - pinning

    /// The pinned tab whose letter is being typed over, in place. There is no
    /// dialog: pinning happens at once, with a letter guessed from the address,
    /// and that letter arrives selected so the next keystroke replaces it.
    @Published var editingPin: Tab.ID?

    var pinnedCount: Int { tabs.filter { $0.pin != nil }.count }

    func pin(_ tab: Tab) {
        guard !tab.isChat else { return }
        if tab.pin == nil {
            tab.agentGroup = nil
            tab.userGroupID = nil
            tab.pin = tab.monogram
            // Pinned tabs live at the head of the row, in the order they were
            // pinned, so their letters never move under your hand.
            if let here = tabs.firstIndex(where: { $0.id == tab.id }) {
                let home = max(0, pinnedCount - 1)
                if here != home {
                    tabs.move(
                        fromOffsets: IndexSet(integer: here),
                        toOffset: home > here ? home + 1 : home
                    )
                }
            }
        }
        // No dialog and no waiting cursor: the letter is taken from the
        // address and applied. Changing it is a separate act, for the day it
        // matters — which is why it is not folded into this one.
        writeSession()
    }

    /// Change Letter, or a double-click on the square itself.
    func editLetter(_ tab: Tab) {
        guard tab.pin != nil else { return }
        editingPin = tab.id
    }

    /// Typed into the square. Empty leaves the letter as it was — a pinned tab
    /// with nothing on it would be a blank square you could never identify.
    func letter(_ typed: String, for tab: Tab) {
        guard let first = typed.trimmingCharacters(in: .whitespacesAndNewlines).first else {
            return
        }
        tab.pin = String(first).uppercased()
    }

    func endPinEdit() {
        guard editingPin != nil else { return }
        editingPin = nil
        writeSession()
    }

    func unpin(_ tab: Tab) {
        if editingPin == tab.id { editingPin = nil }
        tab.pin = nil
        defer { writeSession() }
        // Back out of the pinned block, to the head of the loose tabs.
        if let here = tabs.firstIndex(where: { $0.id == tab.id }) {
            let home = pinnedCount
            if here != home {
                tabs.move(fromOffsets: IndexSet(integer: here), toOffset: home > here ? home + 1 : home)
            }
        }
        rememberSession()
    }

    // MARK: - the address, in the tab itself

    /// Clicking the tab you are already on turns it into the address, short
    /// form, ready to be changed.
    @Published private(set) var editingTab: Tab.ID?
    @Published var tabDraft = ""
    /// Set while that field is being used to name the tab rather than to go
    /// somewhere: the same field, the same keys, a different thing at the end.
    @Published private(set) var renamingTab = false
    private var tabOriginal = ""

    func beginTabEdit(_ tab: Tab) {
        guard let url = tab.address else {
            edit()
            return
        }
        renamingTab = false
        tabDraft = Address.editable(url)
        editingTab = tab.id
    }

    /// Rename. The name the tab is wearing arrives selected, so typing
    /// replaces it; emptying the field gives the page its own title back.
    func beginTabRename(_ tab: Tab) {
        renamingTab = true
        tabDraft = tab.label
        tabOriginal = tab.label
        editingTab = tab.id
    }

    func commitTabEdit() {
        guard let id = editingTab, let tab = tabs.first(where: { $0.id == id }) else { return }
        if renamingTab {
            let typed = tabDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            if tab.name == nil, typed == tabOriginal.trimmingCharacters(in: .whitespacesAndNewlines) {
                cancelTabEdit()
                return
            }
            tab.name = typed.isEmpty ? nil : typed
            cancelTabEdit()
            writeSession()
            return
        }
        guard let url = destination(for: tabDraft) else {
            // Stay put and say so, rather than quietly throwing the edit away.
            refusals += 1
            return
        }
        editingTab = nil
        tab.go(to: url)
    }

    func cancelTabEdit() {
        if editingTab != nil { editingTab = nil }
        if renamingTab { renamingTab = false }
        if !tabDraft.isEmpty { tabDraft = "" }
    }

    /// A click somewhere else — the page, the column below, the rest of the
    /// strip — while a tab's address or name is being edited in the tab: what
    /// was typed is kept, as Return keeps it. An address left as it was loads
    /// nothing again, and a field left empty is let go.
    func finishTabEdit() {
        guard let id = editingTab, let tab = tabs.first(where: { $0.id == id }) else { return }
        if renamingTab {
            commitTabEdit()
            return
        }
        let draft = tabDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        if draft.isEmpty || tab.address.map({ Address.editable($0) == draft }) == true
            || destination(for: draft) == nil {
            cancelTabEdit()
            return
        }
        commitTabEdit()
    }

    // MARK: - saying so

    /// A line that rises from the bottom, says one thing, and leaves.
    private(set) var announcement: String? {
        get { overlayState.announcement }
        set { if overlayState.announcement != newValue { overlayState.announcement = newValue } }
    }

    /// ⌘⇧C. The address, in the clipboard, and a line that says as much.
    func copyAddress(of tab: Tab? = nil) {
        guard let target = tab ?? active, let url = target.address else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
        announce("Address copied")
    }

    /// For pasting into notes and messages that read Markdown: a title that
    /// links, not a bare address to explain in your own words.
    func copyMarkdownLink(of tab: Tab? = nil) {
        guard let target = tab ?? active, let url = target.address else { return }
        // A backslash first, so the ones added next aren't doubled; then both
        // brackets, either of which would end or break the link's text.
        let title = target.label
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("[\(title)](\(url.absoluteString))", forType: .string)
        announce("Link copied")
    }

    func announce(_ text: String) {
        announcement = text
        hush?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.announcement = nil }
        hush = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.7, execute: work)
    }

    /// The names extensions asked their downloads to be saved under.
    var namedDownloads: [URL: String] = [:]

    /// Tabs you closed, newest last, so ⌘⇧T can put them back where they were
    /// and the History menu can offer them by name.
    @Published private(set) var ghosts: [Ghost] = []

    struct Ghost: Identifiable, Equatable {
        let id = UUID()
        let url: URL?
        let title: String
        let index: Int
        var chatID: UUID? = nil

        var label: String { title.isEmpty ? (url.map { Address.pretty($0) } ?? "Chat") : title }
    }

    private var bag = Set<AnyCancellable>()
    /// The minute-by-minute look for tabs to put to sleep, and the ear for
    /// macOS saying memory is short. See Sleep.swift.
    var dozing: Timer?
    var pressure: DispatchSourceMemoryPressure?
    var sleepingTabs: Set<Tab.ID> = []
    var lastMemoryWarning: Date?
    var lastMemoryCritical: Date?
    /// Downloads still under way. See `keep(_:)`.
    var downloading: [WKDownload] = [] {
        didSet { activeDownloadCount = downloading.count }
    }
    @Published private(set) var activeDownloadCount = 0
    /// alert(), confirm() and prompt() from tabs that weren't in front,
    /// waiting for them to be (see Dialogs.swift).
    var heldDialogs: [Tab.ID: [HeldQuestion]] = [:]
    /// What handOff decided, in a test run, for the bench.
    static var handedOff: [String] = []
    /// Downloads from private tabs, which the Downloads list never shows.
    var unlisted: Set<ObjectIdentifier> = []
    /// The Chrome Web Store's pages, told when installs come and go. See StoreRelay.swift.
    var storeWatch: AnyCancellable?
    private var hush: DispatchWorkItem?
    private var zoomShown = 100
    private var remembering = false
    /// Spaces (see Spaces.swift): every one, the one on screen, and the
    /// rows of tabs of the others.
    @Published var spaces = Spaces.read() {
        didSet { Spaces.sharing = Set(spaces.filter { $0.sharesSignIns == true }.map(\.id)) }
    }
    @Published var spaceID = Space.firstID
    var parked: [UUID: Parked] = [:]
    /// How far the column's rows have followed two fingers sideways, and
    /// whether the card for a new space stands in for them (see SpaceSwipe).
    var spaceSwipe: CGFloat {
        get { overlayState.spaceSwipe }
        set { if overlayState.spaceSwipe != newValue { overlayState.spaceSwipe = newValue } }
    }
    @Published var makingSpace = false
    /// A link's page, peeked at over this one (see Peek.swift).
    @Published var peekTab: Tab? {
        didSet { if peekTab == nil { chatEvidence = nil } }
    }
    var chatEvidence: EvidenceLink?
    var chatSource: Tab? { talkOnStage ? peekTab : nil }
    /// Which way the last change of space went: 1 to the next, -1 back.
    @Published var spaceStep = 1

    // MARK: - beginning and ending

    override init() {
        super.init()
        Shield.shared.enabled = prefs.shielded
        if prefs.shielded { Shield.shared.compile() }
        Shield.shared.setCookieBlocking(prefs.blocksCookieBanners)
        Connect.shared.start(for: self)
        if #available(macOS 15.4, *) { Extensions.shared.start(for: self) }
        Web.schedulePrewarm(for: Spaces.current, delay: 1.2)
        if prefs.bench {
            Bench.shared.start(for: self)
        } else if prefs.benchRefused {
            announce("“Let a script drive browse” was turned on outside Settings, and stays off")
        }
        welcoming = !prefs.welcomed
        // Asked to stay out of the way: it starts that way (see Fold.swift).
        folded = prefs.sidebar && prefs.sideHides
        // Once a day, quietly: is there a newer one?
        Updater.shared.checkIfDue { [weak self] line in self?.announce(line) }
        FormRelay.passkeysOffered = prefs.passkeys

        // The History menu lists what the history holds, and the menu is drawn
        // from this object's changes — only forward when the top-8 actually
        // changed so background page/title churn doesn't re-diff the whole window.
        var lastRecentKeys: [String] = history.recent().map { "\($0.key)|\($0.title)" }
        history.objectWillChange
            .sink { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    let nowKeys = self.history.recent().map { "\($0.key)|\($0.title)" }
                    if nowKeys != lastRecentKeys {
                        lastRecentKeys = nowKeys
                        self.objectWillChange.send()
                    }
                    if self.fieldShowing { self.guess() }
                }
            }
            .store(in: &bag)
        for changed in [prefs.$engine.map { _ in () }.eraseToAnyPublisher(),
                        prefs.$customEngine.map { _ in () }.eraseToAnyPublisher(),
                        prefs.$siteSearchShortcuts.map { _ in () }.eraseToAnyPublisher(),
                        prefs.$customSiteShortcuts.map { _ in () }.eraseToAnyPublisher(),
                        prefs.$recentSearches.map { _ in () }.eraseToAnyPublisher(),
                        prefs.$googleSuggestions.map { _ in () }.eraseToAnyPublisher()] {
            changed.dropFirst().sink { [weak self] in
                self?.cancelGoogleSuggestions()
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.fieldShowing || self.summoning else { return }
                    self.guess()
                }
            }.store(in: &bag)
        }
        bookmarks.objectWillChange
            .sink { [weak self] in
                guard let self else { return }
                self.bookmarksRevision &+= 1
                self.objectWillChange.send()
                DispatchQueue.main.async { [weak self] in self?.refreshLauncherIndex() }
            }
            .store(in: &bag)
        for changed in [prefs.$siteSearchShortcuts.map { _ in () }.eraseToAnyPublisher(),
                        prefs.$customSiteShortcuts.map { _ in () }.eraseToAnyPublisher()] {
            changed.dropFirst().sink { [weak self] in
                DispatchQueue.main.async { [weak self] in self?.refreshLauncherIndex() }
            }.store(in: &bag)
        }

        // An icon that arrives is put on every tab showing that site, not only
        // the one that happened to ask for it.
        Favicons.shared.arrived = { [weak self] host, image in
            guard let self else { return }
            let lower = host.lowercased()
            for tab in tabs + parkedTabs {
                guard let tabHost = tab.address?.host()?.lowercased() else { continue }
                if tabHost == lower || tabHost == "www." + lower || lower == "www." + tabHost {
                    tab.icon = image
                }
            }
            // The search engine's, for the rows under the field.
            if fieldShowing, offers.contains(where: { $0.url.host()?.lowercased() == lower }) {
                omnibox.faviconTick &+= 1
            }
        }
        // The little window's own three buttons.
        floater.onReturn = { [weak self] in
            guard let self else { return }
            // The window closes first, and unconditionally. Hanging that on
            // finding the tab again is how a little window survives the button
            // meant to dismiss it.
            let came = self.floating
            self.land()
            if let came {
                if !self.tabs.contains(where: { $0.id == came }),
                   let space = self.parked.first(where: { $0.value.tabs.contains { $0.id == came } })?.key {
                    self.switchSpace(to: space)
                }
                if let tab = self.tabs.first(where: { $0.id == came }) {
                    self.select(tab)
                }
            }
            NSApp.activate(ignoringOtherApps: true)
            NSApp.windows.first { $0.contentView != nil }?.makeKeyAndOrderFront(nil)
        }
        floater.onSkip = { [weak self] seconds in
            guard let self, let id = self.floating,
                  let tab = self.tabs.first(where: { $0.id == id })
            else { return }
            tab.web.evaluateInSearch(Isolate.skip(seconds))
        }
        floater.onSeek = { [weak self] fraction in
            guard let self, let id = self.floating,
                  let tab = self.tabs.first(where: { $0.id == id })
            else { return }
            tab.web.evaluateInSearch(Isolate.seek(fraction))
        }
        floater.onToggleMute = { [weak self] answer in
            guard let self, let id = self.floating,
                  let tab = self.tabs.first(where: { $0.id == id })
            else { return }
            tab.web.evaluateInSearch(Isolate.toggleMute) { muted in
                MainActor.assumeIsolated { answer((muted as? Bool) ?? false) }
            }
        }
        floater.onCycleRate = { [weak self] answer in
            guard let self, let id = self.floating,
                  let tab = self.tabs.first(where: { $0.id == id })
            else { return }
            tab.web.evaluateInSearch(Isolate.cycleRate) { rate in
                MainActor.assumeIsolated { answer((rate as? Double) ?? 1) }
            }
        }
        floater.onProgress = { [weak self] answer in
            guard let self, let id = self.floating,
                  let tab = self.tabs.first(where: { $0.id == id })
            else { return }
            tab.web.evaluateInSearch(Isolate.where_) { found in
                MainActor.assumeIsolated {
                    guard let parts = found as? [Any], parts.count >= 2,
                          let through = parts[0] as? Double,
                          let playing = parts[1] as? Bool
                    else { return }
                    let muted = parts.count >= 3 ? (parts[2] as? Bool ?? false) : false
                    let rate = parts.count >= 4 ? (parts[3] as? Double ?? 1) : 1
                    answer(through, playing, muted, rate)
                }
            }
        }
        floater.onPlayPause = { [weak self] answer in
            guard let self, let id = self.floating,
                  let tab = self.tabs.first(where: { $0.id == id })
            else { return }
            tab.web.evaluateInSearch(Isolate.toggle) { playing in
                MainActor.assumeIsolated { answer((playing as? Bool) ?? true) }
            }
        }
        floater.onClose = { [weak self] in self?.land() }

        // Yesterday's tabs, or one empty one. Either way a web view is built
        // now, which starts a content process while the window is still being
        // drawn — so the first address you type navigates instead of waiting
        // for WebKit to get up.
        defer {
            follow()
            watchForSleep()
        }

        // What a deleted space left behind, if WebKit wouldn't let it go then.
        Spaces.sweep()
        Spaces.sharing = Set(spaces.filter { $0.sharesSignIns == true }.map(\.id))
        // The space you were in, when there are spaces (see Spaces.swift).
        if prefs.usesSpaces, let last = Store.settings.string(forKey: "space.current").flatMap(UUID.init),
           spaces.contains(where: { $0.id == last }) {
            spaceID = last
            Spaces.current = last
        }
        restoreSession()
        if prefs.usesSpaces {
            Links.onceShown { [weak self] in self?.preloadSpaces() }
        }
    }

    /// The row of tabs the space on screen had last time, or one empty tab.
    func restoreSession() {
        let saved = Session.read(space: spaceID)
        guard !saved.tabs.isEmpty else {
            tabGroups = []
            // A blank tab costs nothing until it is asked for its page. Its
            // web view — and with it WebKit's helper processes — is built a
            // moment after the window is up, so that the first address typed
            // finds everything already running, and the first frame never
            // had to share the CPU with it.
            let tab = Tab()
            adopt(tab)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak tab] in
                guard let tab, tab.isBlank else { return }
                _ = tab.web
            }
            return
        }
        tabGroups = saved.groups ?? []
        // Publish one complete row. Each intermediate row would also be held
        // and diffed by the extension controller on the main queue.
        let row = restoredRow(saved)
        tabs = row.tabs
        pruneOrphanGroups()
        if let pair = row.split { split = pair }
        guard !tabs.isEmpty else {
            adopt(Tab())
            return
        }
        let first = row.active ?? tabs[min(max(0, saved.active), tabs.count - 1)]
        activeID = first.id
        // Only the one you were looking at actually loads — and its other
        // half, when it's one of a pair on screen. Started hidden, it waits
        // for the extensions, which load at once then, so that their scripts
        // meant to run before the page's do (#199); a visible launch keeps
        // loading it alongside the first frame.
        if #available(macOS 15.4, *), NSApp.isHidden, Extensions.shared.starting {
            Extensions.shared.whenStarted(within: 1.5) { [weak self, weak first] in
                _ = first?.wake()
                self?.wakePair()
            }
        } else {
            first.wake()
            wakePair()
        }
    }

    /// The few settings that something else has to be told about. The rest are
    /// read where they are used.
    private func follow() {
        followStore()
        NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            .sink { [weak self] _ in
                guard let self, !loadedAgents.isEmpty else { return }
                for session in loadedAgents {
                    session.keep()
                    session.shutDown()
                }
                chats.flush()
                AgentEngine.shared.shutdownAll()
                AgentTools.withdraw()
            }
            .store(in: &bag)
        // Every way of switching Codegraff off has the same result, even
        // when its view is gone or a startup is still finding graff.
        prefs.$usesAgent
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] on in
                guard let self else { return }
                guard !on else { return }
                consulting = false
                agentFull = false
                dockedChatID = nil
                for session in loadedAgents { retire(session) }
                AgentEngine.shared.shutdownAll()
                if active?.isChat == true {
                    if let page = tabs.filter({ !$0.isChat }).max(by: { $0.lastSelected < $1.lastSelected }) {
                        select(page)
                    } else {
                        newTab(immediate: true)
                    }
                }
            }
            .store(in: &bag)
        prefs.$agentFrontends.dropFirst().sink { [weak self] on in
            guard let self, !on else { return }
            for session in loadedAgents { session.frontend = nil }
        }.store(in: &bag)
        prefs.$agentNanoAttention.removeDuplicates().dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self else { return }
            for session in loadedAgents { session.nanoPreferenceChanged() }
        }.store(in: &bag)
        prefs.$agentDrafts.combineLatest(prefs.$agentTabChats)
            .dropFirst()
            .sink { [weak self] drafts, chats in
                guard let self else { return }
                if agentLoaded { configureSidebar(drafts: drafts, chats: chats) }
            }
            .store(in: &bag)
        // Spaces turned off: back to the first, whose tabs are the ones there
        // were before (see Spaces.swift).
        prefs.$usesSpaces
            .dropFirst()
            .sink { [weak self] on in if on { self?.preloadSpaces() } else { self?.leaveSpaces() } }
            .store(in: &bag)
        prefs.$shielded
            .dropFirst()
            .sink { [weak self] on in
                guard let self else { return }
                Shield.shared.enabled = on
                if on, Shield.shared.lists.isEmpty { Shield.shared.compile() }
                Shield.shared.apply(to: tabs.compactMap { $0.built?.configuration.userContentController })
                announce(on ? "Ads and trackers blocked" : "Blocking off — reload to see the difference")
            }
            .store(in: &bag)
        prefs.$blocksCookieBanners
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] on in
                Shield.shared.setCookieBlocking(on)
                self?.announce(on ? "Hiding cookie banners — reload active pages" : "Cookie banner blocking off")
            }
            .store(in: &bag)

        // The look changes — from Settings, or from the Mac while set to
        // System — and the icons a site keeps for each scheme change with it.
        // A beat after, so the appearance has actually turned over.
        prefs.$look
            .dropFirst()
            .sink { [weak self] _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.relook() }
            }
            .store(in: &bag)
        DistributedNotificationCenter.default().publisher(for: Notification.Name("AppleInterfaceThemeChangedNotification"))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard self?.prefs.look == .system else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.relook() }
            }
            .store(in: &bag)

        prefs.$bench
            .dropFirst()
            .sink { [weak self] on in
                guard let self else { return }
                if on { Bench.shared.start(for: self) } else { Bench.shared.stop() }
                announce(on ? "Scripts can drive Search — see ./bench" : "The bench is closed")
            }
            .store(in: &bag)

        prefs.$fullScreenInWindow
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] on in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    let all = self.tabs + self.parkedTabs
                    for tab in all {
                        tab.arm(hiding: self.curtain.css(on: self.curtain.host(of: tab.address)))
                    }
                    WindowFullScreen.shared.setting(on, for: all)
                }
            }
            .store(in: &bag)

        // Every tab's next page, and the page each is showing now (see AutoScroll.swift).
        prefs.$autoScroll
            .dropFirst()
            .sink { [weak self] on in
                guard let self else { return }
                for tab in tabs + parkedTabs {
                    tab.arm(hiding: curtain.css(on: curtain.host(of: tab.address)))
                    tab.built?.evaluateInSearch(on ? AutoScroll.script : AutoScroll.off)
                }
            }
            .store(in: &bag)

        prefs.$videoKeys
            .dropFirst()
            .sink { [weak self] on in
                guard let self else { return }
                for tab in tabs + parkedTabs {
                    tab.arm(hiding: curtain.css(on: curtain.host(of: tab.address)))
                    tab.built?.evaluateInSearch(on ? VideoKeys.script : VideoKeys.off)
                }
            }
            .store(in: &bag)

        // Every tab's next page, and the page each is showing now.
        prefs.$showsLinks
            .dropFirst()
            .sink { [weak self] on in
                guard let self else { return }
                if !on { linkStatus.dismiss() }
                for tab in tabs + parkedTabs {
                    tab.arm(hiding: curtain.css(on: curtain.host(of: tab.address)))
                    tab.built?.evaluateJavaScript(on ? HoveredLink.script : HoveredLink.off, in: nil, in: .defaultClient)
                }
            }
            .store(in: &bag)

        // Every open page that hasn't a size of its own takes the new one.
        // Asleep, a tab has no page to resize; it takes it on waking.
        prefs.$pageZoom
            .dropFirst()
            .sink { [weak self] _ in
                // Published before it is stored; the tabs read the stored one.
                DispatchQueue.main.async {
                    guard let self else { return }
                    for tab in self.tabs + self.parkedTabs where tab.built != nil { tab.applyRememberedZoom() }
                }
            }
            .store(in: &bag)

        prefs.$passkeys
            .dropFirst()
            .sink { [weak self] on in
                guard let self else { return }
                FormRelay.passkeysOffered = on
                // Each tab keeps whatever is hidden on the site it is showing:
                // re-arming with nothing would quietly restore every element
                // this person had taken off, everywhere.
                for tab in tabs {
                    tab.arm(hiding: curtain.css(on: curtain.host(of: tab.address)))
                }
                announce(on ? "Passkeys offered again — reload the page" : "Sites will ask for a password instead")
            }
            .store(in: &bag)

        // The window and the menus are drawn from this object; a setting that
        // changes what they show has to be heard here.
        prefs.objectWillChange
            .sink { [weak self] in self?.objectWillChange.send() }
            .store(in: &bag)

        for changed in [prefs.$sideTint.map { _ in () }.eraseToAnyPublisher(),
                        prefs.$tintedTitleBar.map { _ in () }.eraseToAnyPublisher()] {
            changed.dropFirst().sink { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    let wanted = (self.prefs.sideTint || self.prefs.tintedTitleBar) ? self.active?.hue : nil
                    if self.activeHue != wanted { self.activeHue = wanted }
                }
            }.store(in: &bag)
        }

        // A page's passkeys for under its field, arriving while the caret
        // is already there, or going with the page's request.
        NotificationCenter.default.publisher(for: Passkeys.offeredChanged)
            .sink { [weak self] note in
                guard let self, let web = note.object as? WKWebView, let field, let tab = tab(for: web),
                      tab.id == field.tab
                else { return }
                looked = nil
                hang(from: tab, field.spot, passwords: field.passwords)
            }
            .store(in: &bag)

        // WebKit read the defaults once at the start and keeps its own copy.
        // The only way to change its mind while running is the same action
        // the Edit menu would send it, which also writes the default back.
        prefs.$autocorrect
            .dropFirst()
            .sink { [weak self] on in
                guard let self, let web = active?.web else { return }
                let selector = NSSelectorFromString("toggleAutomaticSpellingCorrection:")
                guard web.responds(to: selector) else { return }
                // Toggling is all there is, so it is only sent when the two
                // actually disagree.
                if UserDefaults.standard.bool(forKey: "WebAutomaticSpellingCorrectionEnabled") != on {
                    web.perform(selector, with: nil)
                }
                Preferences.tellWebKit(autocorrect: on)
                announce(on ? "Autocorrect on" : "Autocorrect off")
            }
            .store(in: &bag)
    }

    private func relook() {
        Favicons.shared.relook(tabs.filter { !$0.asleep })
    }

    func writeSession(now: Bool = false) {
        var entries: [Session.Entry] = []
        // Where each tab written landed in the list, for the pair.
        var written: [Tab.ID: Int] = [:]
        var active = 0
        for tab in tabs {
            guard kept(tab) else { continue }
            if tab.id == activeID { active = entries.count }
            if let chatID = tab.chatID {
                entries.append(Session.Entry(url: "", title: "", groupID: tab.userGroupID, chatID: chatID))
                continue
            }
            guard let url = tab.pending ?? tab.address else { continue }
            written[tab.id] = entries.count
            entries.append(Session.Entry(
                url: url.absoluteString, title: tab.title, pin: tab.pin, name: tab.name,
                agentGroup: tab.isAgentTab ? tab.agentGroup : nil,
                groupID: (tab.pin == nil && !tab.isAgentTab) ? tab.userGroupID : nil
            ))
        }
        // The tab you were on isn't kept — a private or blank one: the one
        // kept just before it comes back in front, not the first of the row.
        if let at = tabs.firstIndex(where: { $0.id == activeID }), !kept(tabs[at]) {
            active = max(0, tabs[..<at].filter(kept).count - 1)
        }
        // Two tabs side by side (Split.swift), by their places in the list.
        var pair: [Int]?
        if let split, let left = written[split.left], let right = written[split.right] {
            pair = [left, right]
        }
        Session.write(
            now: now,
            space: spaceID,
            .init(
                tabs: entries,
                active: active,
                split: pair,
                share: pair == nil ? nil : Double(split?.fraction ?? 0.5),
                sync: (pair != nil && split?.syncsScroll == true) ? true : nil,
                groups: tabGroups.isEmpty ? nil : tabGroups
            )
        )
        ICloudSync.shared.tabsChanged()
        refreshLauncherIndex(now: now)
    }

    func refreshLauncherIndex(now: Bool = false) {
        LauncherIndex.scheduleBuild(immediate: now) { [weak self] in
            guard let self else { return nil }
            return LauncherIndex.snapshot(
                tabs: self.tabs,
                parked: self.parked,
                spaces: self.spaces,
                activeSpaceID: self.spaceID,
                activeTabID: self.activeID,
                groups: self.tabGroups,
                bookmarks: self.bookmarks.roots,
                customShortcuts: self.prefs.customSiteShortcuts,
                siteShortcutsEnabled: self.prefs.siteSearchShortcuts,
                bookmarksRevision: self.bookmarksRevision
            )
        }
    }

    /// Whether a tab goes into the session: not a private one or the
    /// bench's, and only with a web address. A sleeping tab holds its
    /// address in `pending`; asking for it there too means a pin can never
    /// be written out of existence by whatever its web view is showing.
    func kept(_ tab: Tab) -> Bool {
        !tab.shy && !tab.bench && (tab.chatID != nil || (tab.pending ?? tab.address)?.scheme?.hasPrefix("http") == true)
    }

    private func rememberSession() {
        guard !remembering else { return }
        remembering = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self else { return }
            remembering = false
            writeSession()
        }
    }

    /// The app is quitting. Whatever the debounce above was waiting out, it
    /// stops waiting: this writes straight to disk, on the thread asking to
    /// quit, before there is a process left to finish the wait on its behalf.
    func flushSession() {
        writeSession(now: true)
    }

    // MARK: - tabs

    func newTab() { newTab(immediate: false) }

    /// `⌘T` / `+ New Tab`. When a real page is already on screen, raises the
    /// floating Arc-style Command Bar over it and only creates the new tab once
    /// you submit — pressing Escape leaves no orphan blank tab behind. Pass
    /// `immediate: true` when a blank tab must exist right away, for example
    /// when closing the last tab or running bench commands.
    func newTab(immediate: Bool) {
        cancelTabCycle()
        if openingNewTab, !immediate {
            askFocus()
            return
        }
        // On a private tab, a new one is private too: ⌘T from a page that
        // keeps nothing and landing on one that keeps everything is how a
        // private search ends up in the history.
        if active?.shy == true {
            leaveStage()
            newShyTab()
            return
        }
        // ⌘T over the talk: a page is wanted, even the empty tab already in front.
        let fromChat = talkOnStage
        leaveStage()
        // An extension's new tab page, if one asked and you said yes.
        if #available(macOS 15.4, *), let page = Extensions.shared.newTabPage {
            open(page, foreground: true)
            summoning = false
            rememberSession()
            return
        }
        // Arc-style deferred new tab: float the Command Bar over the current
        // page first and only create the tab when a destination is submitted.
        if !immediate, active?.isBlank == false || (fromChat && active != nil) {
            summoning = false
            openingNewTab = true
            newTabFromChat = fromChat
            typed = ""
            editing = true
            focusRequest += 1
            return
        }
        // Never two empty tabs. One already open anywhere in the row comes to
        // its end and is the one opened, with whatever was typed into it and
        // never gone to cleared away — a row of identical empty tabs is what
        // pressing ⌘T twice, or holding it, used to leave.
        if let blank = tabs.last(where: { $0.isBlank && !$0.bench && !$0.shy }) {
            if let end = tabs.indices.last, tabs.firstIndex(where: { $0.id == blank.id }) != end {
                move(blank, to: end)
            }
            if activeID != blank.id { leaving() }
            activeID = blank.id
            summoning = false
            openingNewTab = false
            typed = ""
            editing = false
            focusRequest += 1
            rememberSession()
            return
        }
        let tab = Tab()
        adopt(tab)
        leaving()
        activeID = tab.id
        summoning = false
        openingNewTab = false
        typed = ""
        editing = false
        focusRequest += 1
        rememberSession()
        if #available(macOS 15.4, *) { Extensions.shared.offerNewTabPage(into: tab) }
    }

    /// A blank tab given an extension's new tab page: the page needs a view
    /// built from that extension's configuration, so it is a new tab in the
    /// blank one's place.
    func replaceBlank(_ tab: Tab, with url: URL) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        let url = Browser.page(url)
        let page = Tab(configuration: Browser.extensionConfiguration(for: url))
        prepare(page)
        tabs[index] = page
        page.go(to: url)
        if activeID == tab.id { activeID = page.id; editing = false }
    }

    func select(_ tab: Tab) {
        if tab.isChat && !prefs.usesAgent {
            if active == nil {
                if let page = tabs.first(where: { !$0.isChat }) { select(page) }
                else { newTab(immediate: true) }
                return
            }
            announce("Enable graff in Settings to open a chat")
            return
        }
        cancelTabCycle()
        if openingNewTab {
            editing = false
            typed = ""
        }
        if tab.isAgentTab, agentGroupCollapsed {
            agentGroupCollapsed = false
        }
        if tab.pin == nil, !tab.isAgentTab, let gid = tab.userGroupID,
           let gIdx = tabGroups.firstIndex(where: { $0.id == gid }), tabGroups[gIdx].collapsed {
            tabGroups[gIdx].collapsed = false
        }
        // A peek is over the tab it was opened from; another tab puts it away.
        if peekTab != nil, tab.id != activeID { closePeek() }
        cancelTabEdit()
        summoning = false
        suggesting = nil
        // The tab already in front, picked while the talk has the stage: its
        // page comes back.
        if tab.id == activeID {
            if tab.isChat { takeStage(); focusAgent() }
            else if talkOnStage { leaveStage() }
        }
        // Back on a tab with the caret still in a box, the list may come again.
        looked = nil
        if field?.tab != tab.id { field = nil }
        guard tab.id != activeID else { return }
        // Coming back to the tab whose video is out brings it home first, so
        // it is never lifted and landed in the same breath.
        if floating == tab.id { land() }
        // From one half of a pair to the other, the page left is still on
        // screen: nothing of it floats off.
        if !showing(inSplit: tab) { leaving() }
        if finding { active?.built?.evaluateJavaScript("window.getSelection().removeAllRanges()") }
        if editing { editing = false }
        if !omnibox.typed.isEmpty { omnibox.typed = "" }
        let wasAsleep = tab.asleep
        let idleFor = Date().timeIntervalSince(tab.touched)
        activeID = tab.id
        sidePanelFollows(tab)
        tab.touch()
        // A tab brought back from last time, or waking from ⌘W while pinned,
        // opens the moment you look at it — and only if there was nothing to
        // wake is this the other case, one whose page quietly died while you
        // were elsewhere, which revive() checks for on its own.
        if !tab.wake() { tab.revive(idleFor: idleFor) }
        if finding {
            findMatches = 0
            findIndex = 0
            missed = false
            if !tab.isBlank, !wasAsleep, !needle.isEmpty {
                countFindMatches()
                look(forward: true, resetIndex: true)
            }
        }
        // Its other half, when it has one, is on screen too — and the keys go
        // to the half now in front, not the one left.
        wakePair()
        if showing(inSplit: tab), let web = tab.built, let window = web.window,
           !((window.firstResponder as? NSView)?.isDescendant(of: web) ?? false) {
            window.makeFirstResponder(web)
        }
        rememberSession()
    }

    /// ⌘W, or the cross on the tab. Closing the last one leaves a blank tab
    /// behind; closing that blank tab closes the window.
    func close(_ tab: Tab) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        cancelTabCycle()
        if tab.pin == nil, let owner = tabAgents[tab.id] {
            guard owner.canLeaveChatTab else {
                select(tab)
                announce("Finish or stop this task before closing its chat")
                return
            }
            owner.keep()
        }
        if dockedChatID == tab.id { toggleAgent() }
        heldDialogs.removeValue(forKey: tab.id)?.forEach { $0.dismiss() }

        // Half a pair gone is no pair: the other half is a tab of its own,
        // and the one you land on if this one was in front.
        var partner: Tab?
        if let pair = split, pair.has(tab.id) {
            let other = pair.left == tab.id ? pair.right : pair.left
            partner = tabs.first { $0.id == other }
            split = nil
        }

        // A tab whose page is out in the little window takes the window with
        // it. Left alone, the window would go on holding a page belonging to a
        // tab that no longer exists.
        if floating == tab.id { land() }

        // A pinned tab is not closed by ⌘W — it is put down. The letter keeps
        // its place, the page is let go, and you land on whatever you were
        // looking at before. Only Unpin takes it out of the row.
        if tab.pin != nil {
            tab.rest()
            guard activeID == tab.id else { writeSession(); return }
            // Prefer the most recently viewed awake tab (including another pin)
            // rather than bouncing back onto an unrelated loose tab; since `tab`
            // just went to sleep above, `others` never bounces back to it.
            let others = tabs.filter { $0.id != tab.id && !$0.asleep }
            if let back = others.max(by: { $0.touched < $1.touched }) {
                select(back)
            } else {
                newTab(immediate: true)
            }
            writeSession()
            return
        }

        if tabs.count == 1 {
            if tab.isBlank {
                NSApp.keyWindow?.performClose(nil)
            } else {
                let fresh = Tab()
                remember(tab, at: 0)
                submittedSearches[tab.id] = nil
                tab.close()
                adopt(fresh)
                tabs = [fresh]
                activeID = fresh.id
                forgetConversation(for: tab)
                typed = ""
            }
            return
        }

        remember(tab, at: index)
        SidePanelPages.shared.unbind(tab.id, in: self)
        let closedGroupID = tab.userGroupID
        submittedSearches[tab.id] = nil
        tab.close()
        tabs.remove(at: index)
        if let closedGroupID, tabs(inGroup: closedGroupID).isEmpty {
            tabGroups.removeAll { $0.id == closedGroupID }
            if editingGroupID == closedGroupID { editingGroupID = nil }
        }
        if activeID == tab.id {
            // The neighbour on the right, or the last one if there is no
            // right — through select(), same as everywhere else you land on
            // a tab, so one that was never built yet actually wakes up
            // instead of sitting there blank until a manual reload.
            select(partner ?? tabs[min(index, tabs.count - 1)])
        }
        forgetConversation(for: tab)
        rememberSession()
    }

    /// Everything but this one. Pinned tabs are put down rather than removed —
    /// they are not open pages so much as places kept.
    func closeOthers(but keep: Tab) {
        select(keep)
        // The list is read once: closing walks the row and can add to it.
        for tab in tabs.filter({ $0.id != keep.id }) {
            close(tab)
        }
        select(keep)
    }

    /// The trash on the sidebar's line: every personal tab that isn't pinned
    /// goes, and a new one takes their place — made first, so closing the others
    /// doesn't land on a pinned tile and wake its page on the way. Tabs in the
    /// Agent group have their own Clear button. ⌘⇧T brings them back.
    func clearLoose() {
        guard tabs.contains(where: { $0.pin == nil && !$0.isAgentTab && $0.userGroupID == nil && !$0.bench }) else { return }
        // newTab(immediate: true) may bring an empty tab already open to the front rather
        // than make one; whichever it lands on stays.
        newTab(immediate: true)
        let going = tabs.filter { $0.pin == nil && !$0.isAgentTab && $0.userGroupID == nil && !$0.bench && $0.id != activeID }
        for tab in going { close(tab) }
        guard !going.isEmpty else { return }
        announce(going.count == 1 ? "Closed one tab — ⌘⇧T brings it back" : "Closed \(going.count) tabs — ⌘⇧T brings them back")
    }

    /// Close every tab in the dedicated Agent tab group without touching
    /// personal or pinned tabs. ⌘⇧T still brings any closed tab back.
    func clearAgentTabs() {
        let going = tabs.filter { $0.isAgentTab && !$0.bench }
        guard !going.isEmpty else { return }
        if tabs.count == going.count {
            newTab(immediate: true)
        }
        for tab in going { close(tab) }
        announce(going.count == 1 ? "Closed 1 Agent tab — ⌘⇧T brings it back" : "Closed \(going.count) Agent tabs — ⌘⇧T brings them back")
    }

    /// Move a personal tab into the dedicated Agent tab group.
    func moveToAgentGroup(_ tab: Tab) {
        guard !tab.isAgentTab else { return }
        if tab.pin != nil { tab.pin = nil }
        tab.userGroupID = nil
        tab.agentGroup = "Agent"
        agentGroupCollapsed = false
        let target = pinnedCount + agentTabs.count - 1
        move(tab, to: max(pinnedCount, target))
        rememberSession()
    }

    /// Promote an Agent-grouped tab out into your personal tabs.
    func moveOutOfAgentGroup(_ tab: Tab) {
        guard tab.isAgentTab else { return }
        tab.agentGroup = nil
        let target = pinnedCount + agentTabs.count
        move(tab, to: min(target, max(0, tabs.count - 1)))
        rememberSession()
    }

    /// A link let go of over the tabs becomes a tab among them.
    func take(_ providers: [NSItemProvider]) -> Bool {
        var took = false
        for provider in providers {
            if provider.canLoadObject(ofClass: URL.self) {
                took = true
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    DispatchQueue.main.async { self.open(url, foreground: true) }
                }
            } else if provider.canLoadObject(ofClass: String.self) {
                took = true
                _ = provider.loadObject(ofClass: String.self) { text, _ in
                    guard let text, let url = Address.url(from: text) else { return }
                    DispatchQueue.main.async { self.open(url, foreground: true) }
                }
            }
        }
        return took
    }

    /// ⌘⇧T. Back into the row at the place it left.
    func reopen() {
        guard let ghost = ghosts.last else { return }
        reopen(ghost)
    }

    /// One of them by name, from the History menu.
    func reopen(_ ghost: Ghost) {
        ghosts.removeAll { $0.id == ghost.id }
        if let id = ghost.chatID {
            if let chat = chats.all.first(where: { $0.id == id }) { openConversationTab(chat, at: ghost.index) }
            return
        }
        guard let url = ghost.url else { return }
        let tab = Tab()
        prepare(tab)
        leaving()
        tabs.insert(tab, at: min(ghost.index, tabs.count))
        activeID = tab.id
        editing = false
        typed = ""
        tab.go(to: url)
    }

    private func remember(_ tab: Tab, at index: Int) {
        guard !tab.shy, tab.address != nil || tab.chatID != nil else { return }
        ghosts.append(Ghost(url: tab.address, title: tab.title, index: index, chatID: tab.chatID))
        if ghosts.count > 12 { ghosts.removeFirst() }
    }

    /// Dragged from one place in the row to another.
    func move(_ tab: Tab, to index: Int) {
        guard let here = tabs.firstIndex(where: { $0.id == tab.id }),
              index != here, tabs.indices.contains(index)
        else { return }
        // The pinned block and the loose one don't mix: a letter that wandered
        // into the middle of the titles would stop meaning anything.
        let pinned = pinnedCount
        if tab.pin != nil, index >= pinned { return }
        if tab.pin == nil, index < pinned { return }
        tabs.move(fromOffsets: IndexSet(integer: here), toOffset: index > here ? index + 1 : index)
        rememberSession()
    }

    func step(_ direction: Int) {
        if openingNewTab || (talkOnStage && active?.isChat != true) {
            // Ask precedes the pages and the temporary New Tab follows them.
            if let page = direction < 0 ? tabs.last : tabs.first { select(page) }
            return
        }
        guard tabs.count > 1, let activeID, let here = position(of: activeID) else { return }
        let next = (here + direction + tabs.count) % tabs.count
        select(tabs[next])
    }

    func select(index: Int) {
        guard tabs.indices.contains(index) else { return }
        select(tabs[index])
    }

    /// A link opened from a page lands next to the page it came from, not at
    /// the far end of the row — unless it is one of a batch, which keeps the
    /// order it came in.
    ///
    /// `from`: the tab it was opened out of. A private one's opens private,
    /// in the same store, as a link that asks for a new window already does.
    @discardableResult
    func open(_ url: URL, foreground: Bool, atEnd: Bool = false, from source: Tab? = nil, agentGroup: String? = nil) -> Tab {
        // An extension's own page is served only to a view built from that
        // extension's configuration.
        let url = Browser.page(url)
        let page = Browser.extensionConfiguration(for: url)
        let tab = if let source, source.shy, page == nil {
            Tab(shy: true, configuration: Web.configuration(shy: true, store: source.store))
        } else {
            Tab(configuration: page)
        }
        let group = agentGroup ?? source?.agentGroup
        tab.agentGroup = group
        let inheritedGroup = (group == nil && source?.pin == nil) ? source?.userGroupID : nil
        tab.userGroupID = inheritedGroup
        prepare(tab)
        let index: Int
        if group != nil {
            if foreground { agentGroupCollapsed = false }
            let lastAgent = tabs.lastIndex(where: { $0.isAgentTab })
            index = lastAgent.map { $0 + 1 } ?? pinnedCount
        } else if let inheritedGroup {
            if foreground, let gi = tabGroups.firstIndex(where: { $0.id == inheritedGroup }) {
                tabGroups[gi].collapsed = false
            }
            let lastMember = tabs.lastIndex(where: { $0.userGroupID == inheritedGroup })
            index = lastMember.map { $0 + 1 } ?? placeForNew()
        } else {
            index = atEnd ? tabs.count : placeForNew()
        }
        tabs.insert(tab, at: min(max(0, index), tabs.count))
        tab.go(to: url)
        if foreground {
            leaving()
            activeID = tab.id
            editing = false
            typed = ""
        }
        return tab
    }

    /// An extension's page sending its own tab to a website — 1Password's
    /// "Sign in" does, when its Mac app isn't connected. The page's view was
    /// built from the extension's configuration, which WebKit keeps to that
    /// extension's own pages, so the load went nowhere and the button did
    /// nothing. The tab is swapped where it stands for an ordinary one on
    /// the site: to the eye, the page went there. The other way round too:
    /// an extension sending a website's tab to one of its own pages.
    func replace(_ tab: Tab, going url: URL) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        // A private tab stays private, and keeps its own sign-ins when it
        // had them; an extension's page it showed was in that extension's
        // store, so going back to the web takes a new private one.
        let page = Browser.extensionConfiguration(for: url)
        let fresh = if tab.shy {
            Tab(shy: true, bench: tab.bench, configuration: page
                ?? Web.configuration(shy: true, store: tab.store.isPersistent ? nil : tab.store))
        } else {
            Tab(bench: tab.bench, configuration: page)
        }
        // Preserve the sign-in popup's link to the page that opened it —
        // and, since a website can now start the swap, what you made of the
        // tab: a pinned one stays pinned, a named one keeps its name.
        fresh.opener = tab.opener
        fresh.popup = tab.popup
        fresh.pin = tab.pin
        fresh.name = tab.name
        fresh.agentGroup = tab.agentGroup
        fresh.userGroupID = (tab.pin == nil && tab.agentGroup == nil) ? tab.userGroupID : nil
        prepare(fresh)
        let wasActive = activeID == tab.id
        tabs[index] = fresh
        fresh.go(to: url)
        if wasActive { activeID = fresh.id }
        tab.close()
        forgetConversation(for: tab)
        rememberSession()
    }

    /// An address from before extensions moved to chrome-extension://, as
    /// it is now; any other, as it is.
    static func page(_ url: URL) -> URL {
        if #available(macOS 15.4, *) { return Extensions.current(url) }
        return url
    }

    /// The extension an address belongs to, or nil for the web.
    static func extensionHost(of url: URL) -> String? {
        guard #available(macOS 15.4, *) else { return nil }
        let url = Extensions.current(url)
        return url.scheme == Extensions.scheme ? url.host : nil
    }

    /// The configuration for an extension's page, or nil for anything else.
    static func extensionConfiguration(for url: URL) -> WKWebViewConfiguration? {
        guard #available(macOS 15.4, *) else { return nil }
        let url = Extensions.current(url)
        guard url.scheme == Extensions.scheme else { return nil }
        return Extensions.shared.controller.extensionContext(for: url)?.webViewConfiguration
    }

    /// A page for the bench: at the end of the row, behind whatever you are
    /// looking at, and marked as not yours.
    @discardableResult
    func benchOpen(_ url: URL) -> Tab {
        let url = Browser.page(url)
        let tab = Tab(bench: true, configuration: Browser.extensionConfiguration(for: url))
        prepare(tab)
        tabs.append(tab)
        tab.go(to: url)
        return tab
    }

    /// A link from another app. A blank tab with nothing typed in it takes
    /// the page rather than staying behind as an empty one; otherwise the
    /// page gets a tab of its own, in front.
    func arrive(_ url: URL) {
        if let active, active.isBlank, typed.isEmpty, !active.floating {
            // Reusing this tab leaves activeID unchanged, so it can't put Ask away.
            if talkOnStage { leaveStage() }
            active.go(to: url)
            editing = false
        } else {
            open(url, foreground: true)
        }
    }

    /// Executes a validated `browse://` command delivered via URL scheme from
    /// Nanolight or other local launchers (`ask` prefills only; never auto-sends).
    func perform(_ command: BrowseCommand) {
        switch command {
        case .tab(let id):
            if let tab = tabs.first(where: { $0.id == id && !$0.shy }) {
                if talkOnStage { leaveStage() }
                select(tab)
                return
            }
            for (space, row) in parked {
                if let tab = row.tabs.first(where: { $0.id == id && !$0.shy }) {
                    switchSpace(to: space)
                    if let restored = tabs.first(where: { $0.id == tab.id }) {
                        select(restored)
                    }
                    return
                }
            }

        case .space(let id, let name):
            if let id, spaces.contains(where: { $0.id == id }) {
                switchSpace(to: id)
            } else if let name,
                      let found = spaces.first(where: { $0.name.compare(name, options: .caseInsensitive) == .orderedSame }) {
                switchSpace(to: found.id)
            }

        case .open(let url, let newTab):
            guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return }
            if talkOnStage { leaveStage() }
            if newTab {
                open(url, foreground: true)
            } else {
                arrive(url)
            }

        case .search(let query):
            guard let url = destination(for: query),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https"
            else { return }
            if talkOnStage { leaveStage() }
            arrive(url)

        case .ask(let prompt):
            if !prefs.usesAgent { prefs.usesAgent = true }
            if active?.isBlank == true {
                takeStage()
            } else {
                talkToColumn()
            }
            agent.draft = prompt
            focusAgent()

        case .newTab:
            newTab()

        case .newPrivateTab:
            newShyTab()

        case .switcher:
            summon()
        }
    }

    /// A bookmark, or a page from a list of them: into the tab you are on,
    /// the way every bookmarks bar has ever worked — into a new one with ⌘
    /// held, or when the one you are on is busy playing in the float.
    func visit(_ url: URL) {
        let apart = NSApp.currentEvent?.modifierFlags.contains(.command) ?? false
        if let active, !active.isChat, !apart, !active.floating {
            active.go(to: url)
            editing = false
            typed = ""
        } else {
            open(url, foreground: true, from: active)
        }
    }

    /// A bookmark picked from the button's list or the full one. Either
    /// goes as the page starts: the list off the button used to stay open
    /// over the page it had just sent you to. A middle-click or ⌘-click opens
    /// it in a new tab behind this one (for middle-click) or in front (for
    /// ⌘-click); ⇧ reverses foreground/background so ⌘⇧-click opens behind.
    func pickBookmark(_ url: URL, inNewTab: Bool = false) {
        let flags = NSApp.currentEvent?.modifierFlags ?? []
        let cmdClick = flags.contains(.command)
        let openNew = inNewTab || cmdClick
        let foreground: Bool
        if cmdClick {
            foreground = !flags.contains(.shift)
        } else if inNewTab {
            foreground = flags.contains(.shift)
        } else {
            foreground = true
        }
        if foreground {
            bookmarking = false
            bookmarksOpen = false
        }
        if openNew {
            open(url, foreground: foreground, from: active)
        } else {
            visit(url)
        }
    }

    func openAll(_ folder: Bookmark) {
        let urls = Bookmarks.urls(folder.children ?? [])
        guard !urls.isEmpty else { return }
        let launchAll: () -> Void = { [weak self] in
            guard let self else { return }
            for url in urls {
                self.open(url, foreground: false, atEnd: true, from: self.active)
            }
            self.announce("Opened \(urls.count) tabs")
        }
        if urls.count > 15 {
            Ask.sure(
                "Open \(urls.count) bookmarks?",
                detail: "Every site in “\(folder.title)” will open as a background tab.",
                confirm: "Open \(urls.count) Tabs",
                then: launchAll
            )
        } else {
            launchAll()
        }
    }

    /// ⌘⇧N. A tab that keeps nothing — its own cookies, its own sign-ins, no
    /// history, and no place in tomorrow's session.
    func newShyTab() {
        // Never two empty private tabs, as ⌘T never makes two empty ones:
        // one already open comes to the end of the row and is the one opened.
        if let blank = tabs.last(where: { $0.isBlank && $0.shy && !$0.bench }) {
            if let end = tabs.indices.last, tabs.firstIndex(where: { $0.id == blank.id }) != end {
                move(blank, to: end)
            }
            if activeID != blank.id { leaving() }
            activeID = blank.id
            summoning = false
            typed = ""
            editing = false
            focusRequest += 1
            return
        }
        let tab = Tab(shy: true)
        adopt(tab)
        leaving()
        activeID = tab.id
        summoning = false
        typed = ""
        editing = false
        focusRequest += 1
        announce("A tab that keeps nothing")
    }

    /// ⇧⌘D. The same page, beside itself.
    func duplicate() {
        guard let url = active?.address else { return }
        open(url, foreground: true, from: active)
    }

    /// ⌘⇧V, when nothing is being typed. What is in the clipboard, if it is a
    /// place — or a search — in the tab you're on.
    func pasteAndGo() {
        guard let text = NSPasteboard.general.string(forType: .string),
              let url = destination(for: text.trimmingCharacters(in: .whitespacesAndNewlines))
        else {
            refusals += 1
            return
        }
        if active?.isChat == true { open(url, foreground: true) }
        else { (active ?? tabs.first)?.go(to: url) }
        editing = false
        typed = ""
    }

    /// ⌘P. The system's own sheet, which is also where "save as PDF" lives.
    func printPage() {
        guard let tab = active, !tab.isBlank, let window = NSApp.keyWindow else { return }
        let info = NSPrintInfo.shared
        info.horizontalPagination = .fit
        info.isHorizontallyCentered = false
        let job = tab.web.printOperation(with: info)
        job.view?.frame = tab.web.bounds
        job.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    private func restoredTab(_ entry: Session.Entry, space: UUID? = nil) -> Tab? {
        if let id = entry.chatID {
            guard prefs.usesAgent, let chat = chats.all.first(where: { $0.id == id }) else { return nil }
            let tab = Tab(space: space)
            tab.showChat(id, title: chat.title)
            tab.userGroupID = entry.groupID
            prepare(tab)
            return tab
        }
        guard let url = URL(string: entry.url) else { return nil }
        let tab = Tab(space: space)
        tab.restore(url: url, title: entry.title, name: entry.name)
        prepare(tab)
        if let pin = entry.pin { tab.pin = pin }
        else if let group = entry.agentGroup { tab.agentGroup = group }
        else if let id = entry.groupID { tab.userGroupID = id }
        return tab
    }

    /// Selection and split positions refer to the saved row, before skipping
    /// malformed addresses. Keep the same selection in parked spaces too.
    private func restoredRow(_ saved: Session.Shape, space: UUID? = nil) -> (tabs: [Tab], active: Tab?, split: Split?) {
        var row: [Tab] = []
        row.reserveCapacity(saved.tabs.count)
        var selected: Tab?
        var left, right: Tab.ID?
        for (at, entry) in saved.tabs.enumerated() {
            guard let tab = restoredTab(entry, space: space) else { continue }
            row.append(tab)
            if at == saved.active { selected = tab }
            if let pair = saved.split, pair.count == 2 {
                if at == pair[0] { left = tab.id }
                if at == pair[1] { right = tab.id }
            }
        }
        var pair: Split?
        if let left, let right, left != right {
            pair = Split(left: left, right: right, fraction: CGFloat(saved.share ?? 0.5), syncsScroll: saved.sync ?? false)
        }
        return (row, selected, pair)
    }

    /// A space's row as its session left it, made without touching the one
    /// on screen: tabs with an address and no page yet, which cost next to
    /// nothing until one is looked at (see Spaces.swift).
    func loadRow(_ space: UUID) -> Parked {
        let saved = Session.read(space: space)
        let row = restoredRow(saved, space: space)
        return Parked(tabs: row.tabs, active: row.active?.id ?? row.tabs.first?.id, groups: saved.groups ?? [])
    }

    /// Another space's row put on screen in place of this one (see
    /// Spaces.swift) — empty, for one that restores its own.
    func showRow(_ row: [Tab], active: Tab.ID?) {
        tabs = row
        activeID = active ?? row.first?.id
    }

    /// Where a new tab goes: beside the tab you are on — but never among the
    /// pins, which a new tab isn't one of: from a pin, it comes first after
    /// them. A link from another app, with a pin in front, landed between two
    /// (#219).
    func placeForNew() -> Int {
        let floor = pinnedCount + agentTabs.count
        guard let here = tabs.firstIndex(where: { $0.id == activeID }) else { return tabs.count }
        return max(here + 1, floor)
    }

    /// A tab made outside the row — a peek being kept — put in it at `index`.
    func insert(_ tab: Tab, at index: Int) {
        tabs.insert(tab, at: min(max(0, index), tabs.count))
        rememberSession()
    }

    func adopt(_ tab: Tab) {
        prepare(tab)
        tabs.append(tab)
        if activeID == nil { activeID = tab.id }
    }

    /// Stepping away from a tab. A video you were watching does not stop
    /// existing because you went to look something up.
    private func leaving() {
        guard prefs.floatsOnLeave else { return }
        lift(active, quietly: true)
    }

    /// Another app in front: the video comes along, as in Arc (Settings ›
    /// General). Only one lifted this way goes home on its own when Search
    /// comes back.
    private var liftedAway = false

    /// The window last in front. Asked once the app has gone to the back,
    /// macOS no longer says which window was main.
    static weak var front: Browser?

    func appLeft() {
        guard prefs.floatsAway, Browser.front == nil || Browser.front === self else { return }
        liftedAway = !floater.showing
        lift(active, quietly: true)
    }

    /// Back, and still on the tab it came from: into the tab again.
    func appBack() {
        defer { liftedAway = false }
        if liftedAway, let id = floating, id == activeID { land() }
    }

    /// ⌘⇧P, for lifting one out by hand.
    func toggleFloat() {
        if floater.showing {
            land()
            return
        }
        lift(active, quietly: false)
    }

    /// Everything but the video goes out of the way, and the page it lives in
    /// moves house — into a small window that stays above everything.
    private func lift(_ tab: Tab?, quietly: Bool) {
        // A tab just put down with ⌘W has no page to lift a video out of, and
        // asking it would only build an empty view to ask.
        guard let tab, !tab.isBlank, !tab.asleep, !floater.showing else { return }
        // On its own, only from a site whose video is the point of the site.
        // A hero background on a studio's home page is a video too, and it
        // followed people around the desktop. ⌘⇧P still lifts from anywhere.
        if quietly, !Players.knows(tab.address) { return }
        tab.web.evaluateInSearch(Isolate.on) { [weak self] answer in
            MainActor.assumeIsolated {
                guard let self else { return }
                guard (answer as? String) == "floating" else {
                    if !quietly { self.announce("Nothing is playing here") }
                    return
                }
                self.floating = tab.id
                tab.floating = true
                self.floater.lift(tab.web)
            }
        }
    }

    /// Back into its tab. The stage takes the page again on its next layout,
    /// which is what the self-healing there is for.
    func land() {
        // The window closes whatever else is true. Tying that to the bookkeeping
        // is how a little window outlives the thing that opened it.
        if floater.showing { floater.drop() }
        guard let id = floating, let tab = tabs.first(where: { $0.id == id }) else { return }
        floating = nil
        tab.floating = false
        tab.web.evaluateInSearch(Isolate.off)
    }

    func prepare(_ tab: Tab) {
        tab.delegate = self
        tab.onLink = { [weak self] tab, address in
            guard let self, prefs.showsLinks, tab.id == activeID else { return }
            linkStatus.show(address, over: tab.built)
        }
        tab.onPick = { [weak self] tab, selector, label, note in
            guard let self, let host = curtain.host(of: tab.address) else { return }
            curtain.hide(selector, label: label, note: note, on: host)
            let css = curtain.css(on: host)
            tab.arm(hiding: css)
            tab.applyVeils(css)
            announce("Hidden — ⌘Z puts it back")
        }
        tab.onPickEnd = { [weak self] _ in self?.veiling = false }
        tab.onImageMenu = { [weak self] tab, url in self?.showImageMenu(for: tab, at: url) }
        tab.searchName = { [weak self] in self.map { $0.prefs.engine.name(custom: $0.prefs.customEngine) } }
        tab.onSearch = { [weak self] tab, text in
            guard let self, let url = self.searchURL(for: text) else { return }
            // From a private tab, the search is private too (see open(_:foreground:atEnd:from:)).
            self.open(url, foreground: true, from: tab)
        }
        tab.canAskSelection = { [weak self] in
            self?.prefs.usesAgent == true && self?.prefs.agentSelection == true
                && !(self?.agentLoaded == true && self?.agent.asking != nil)
        }
        tab.onAskSelection = { [weak self] tab, text in self?.askAboutSelection(text, from: tab) }
        tab.onSelection = { [weak self] tab, selection in
            guard let self, tab.id == self.activeID else { return }
            if let selection, self.prefs.usesAgent, self.prefs.selectionToolbar,
               !(self.agentLoaded && self.agent.asking != nil) {
                self.pageSelection = selection
            } else if self.pageSelection?.tabID == tab.id {
                self.pageSelection = nil
            }
        }
        tab.onStoreAdd = { [weak self] tab in self?.addFromStore(tab) }
        // The middle button on a link opens it beside the tab you are on, as
        // it does in every other browser (see MiddleRelay).
        // From a private tab, the new one is private too, as for ⌘-click.
        tab.onMiddleClick = { [weak self] tab, url in self?.open(url, foreground: false, from: tab) }
        tab.onCross = { [weak self] tab, url in self?.replace(tab, going: url) }
        tab.onNotificationPermission = { [weak self] host, origin, done in
            self?.requestNotificationPermission(host: host, origin: origin, done: done)
        }

        // The caret in a sign-in box: the accounts kept for this site hang
        // from the box, and go when the caret does. Nothing is filled on
        // its own — the way Safari does it, and what a person expects.
        tab.onField = { [weak self] tab, spot, passwords in
            self?.hang(from: tab, spot, passwords: passwords)
        }

        tab.onCredentials = { [weak self] tab, host, user, password, clear in
            guard let self, prefs.savesPasswords, !password.isEmpty, !tab.shy,
                  !Vault.isNever(host)
            else { return }
            // A password manager extension that asked Chrome's way to do the
            // saving itself.
            if #available(macOS 15.4, *), Extensions.shared.passwordSavingTakenBy != nil { return }
            let known = Vault.logins(for: host)
            // Nothing to ask about one that is already known.
            if var same = known.first(where: { $0.user == user && $0.password == password }) {
                // Where it was last used is where it is offered from now on.
                same.clear = clear
                Vault.touch(same)
                return
            }
            let offer = Offer(
                login: Login(host: host, user: user, password: password, used: nil, clear: clear),
                changed: known.contains { $0.user == user }
            )
            guard offering != offer else { return }
            offering = offer
        }
        tab.onPickTrouble = { [weak self] _, reason in
            self?.announce("Couldn't hide that — \(reason)")
        }

        // The line at the bottom doubles as the zoom read-out: it keeps being
        // rewritten while you pinch and fades a moment after you stop.
        // In a split, the page the keys go to is the page in front: ⌘L, Find
        // and Codegraff act on the page you're typing in, however it got
        // the keys — a click, Tab, or a search box that took them itself.
        tab.onFocus = { [weak self] tab in
            guard let self, tab.id != activeID, showing(inSplit: tab) else { return }
            select(tab)
        }

        tab.onScrollBy = { [weak self] tab, dy in self?.syncScroll(from: tab, by: dy) }
        tab.isUnderCover = { [weak self] view, point, press in
            self?.covers(view, at: point, press: press) ?? false
        }
        tab.onZoom = { [weak self] _, value in
            guard let self else { return }
            let percent = Int((value * 100).rounded())
            guard percent != zoomShown else { return }
            zoomShown = percent
            announce("\(percent)%")
        }

        // A page's title lands a beat after the page itself, and a history
        // entry that only ever holds an address is half a memory.
        // Anywhere a tab lands is worth remembering for next launch.
        tab.onAddress = { [weak self] _, _ in
            self?.rememberSession()
        }
        tab.onTitle = { [weak self] tab, title in
            guard !tab.shy, let url = tab.address else { return }
            self?.history.retitle(url, title)
        }
        // The page in front's colour, for the sidebar to take on.
        tab.onHue = { [weak self] tab, hue in
            guard let self, tab.id == self.activeID else { return }
            let wanted = (self.prefs.sideTint || self.prefs.tintedTitleBar) ? hue : nil
            if self.activeHue != wanted { self.activeHue = wanted }
        }
    }

    /// Put the cursor back in the field, from wherever asked.
    func askFocus() { focusRequest += 1 }

    // MARK: - guessing

    /// ⌘K again, with ⌘ still down: one step further down the list.
    func stepSummon() {
        cycling = true
        if tabSwitcher != nil {
            stepTabSwitcher(1)
        } else {
            walk(1)
        }
    }

    /// ⌘ let go of: take whatever the walk landed on.
    func landSummon() {
        guard cycling else { return }
        cycling = false
        if tabSwitcher != nil {
            confirmTabSwitcher()
            return
        }
        guard picked != nil else { return }
        submit()
    }

    /// ⌘K. Search open tabs with a live sneak-peek preview.
    func summon() {
        openTabSwitcher(.palette)
    }

    /// ⇧⌘\. Visual card overview grid of all open tabs.
    func toggleTabOverview() {
        if tabSwitcher == .grid {
            closeTabSwitcher()
        } else {
            openTabSwitcher(.grid)
        }
    }

    func openTabSwitcher(_ mode: TabSwitcherMode) {
        if openingNewTab && active?.isChat == true { dismiss() }
        reviewing = false
        editing = false
        summoning = false
        cycling = false
        cancelTabEdit()
        if tabSwitcher == nil {
            tabSwitcherState.query = ""
        }
        // Ensure parked tabs from other Spaces are loaded when Spaces are on.
        if prefs.usesSpaces && spaces.count > 1 {
            preloadSpaces()
        }
        // Refresh the active tab's preview immediately so its card is current.
        if let active, !active.isBlank {
            TabPreviewCache.shared.refresh(active)
        }
        tabSwitcher = mode
        let ordered = switcherItems(matching: tabSwitcherState.query, mode: mode)
        if let current = tabSwitcherState.selectedID, ordered.contains(where: { $0.id == current }) {
            // Keep existing highlight when toggling between palette and grid.
        } else {
            tabSwitcherState.selectedID = ordered.first?.id
        }
        tabSwitcherState.focusTick += 1
    }

    func closeTabSwitcher() {
        guard tabSwitcher != nil else { return }
        tabSwitcher = nil
        cycling = false
        tabSwitcherState.query = ""
        tabSwitcherState.selectedID = nil
        tabSwitcherState.selectedActionID = nil
    }

    /// Website, bookmark, history, and web-search actions for the `⌘K` palette
    /// whenever the user has typed a query — shown both alongside matching open
    /// tabs (deduplicated against their URLs) and as the full launcher when no
    /// open tabs match.
    func switcherFallbackActions(
        for query: String,
        excluding openItems: [SwitcherItem] = [],
        limit: Int = 7
    ) -> [SwitcherAction] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        var seenURLs = Set<String>(
            openItems.compactMap { $0.tab.address?.absoluteString.lowercased() }
        )
        if q.isEmpty {
            var recent: [SwitcherAction] = []
            for ghost in ghosts.reversed() {
                guard recent.count < min(limit, 5) else { break }
                guard let url = ghost.url else { continue }
                let key = url.absoluteString.lowercased()
                guard seenURLs.insert(key).inserted else { continue }
                recent.append(SwitcherAction(
                    id: "closed:\(ghost.id.uuidString)",
                    kind: .closed,
                    title: ghost.label,
                    subtitle: Address.pretty(url),
                    url: url,
                    ghostID: ghost.id
                ))
            }
            return recent
        }

        var actions: [SwitcherAction] = []
        func add(_ action: SwitcherAction) {
            guard actions.count < limit else { return }
            let key = action.url.absoluteString.lowercased()
            guard seenURLs.insert(key).inserted else { return }
            actions.append(action)
        }

        for ghost in ghosts.reversed() {
            guard let url = ghost.url else { continue }
            if ghost.label.localizedCaseInsensitiveContains(q)
                || Address.pretty(url).localizedCaseInsensitiveContains(q) {
                add(SwitcherAction(
                    id: "closed:\(ghost.id.uuidString)",
                    kind: .closed,
                    title: ghost.label,
                    subtitle: Address.pretty(url),
                    url: url,
                    ghostID: ghost.id
                ))
                if actions.count >= 3 { break }
            }
        }

        let directURL = Address.url(from: q)
        if let directURL {
            add(SwitcherAction(
                id: "url:\(directURL.absoluteString)",
                kind: .url,
                title: Address.pretty(directURL),
                subtitle: "Open website",
                url: directURL
            ))
        }

        // Gather bookmark & visited history matches (using our fast indexed caches).
        let bookMatches = bookmarks.suggestions(for: q, limit: 4)
        let histMatches = history.suggestions(for: q, limit: 5)
        let mergedSites = bookMatches + histMatches

        // If the user typed a single token (like "apple" or "x") that matches a
        // visited/bookmarked host label exactly (e.g. apple.com, x.com), surface
        // that site ahead of web search.
        let lower = q.lowercased()
        let singleToken = !lower.contains(where: \.isWhitespace)
        var exactHostSites: [Suggestion] = []
        var otherSites: [Suggestion] = []
        for s in mergedSites {
            let host = (s.url.host()?.lowercased() ?? "")
            let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            let firstLabel = bare.split(separator: ".").first.map(String.init) ?? ""
            if singleToken && directURL == nil && firstLabel == lower && exactHostSites.count < 2 {
                exactHostSites.append(s)
            } else {
                otherSites.append(s)
            }
        }

        func siteAction(_ s: Suggestion) -> SwitcherAction {
            let kind: SwitcherAction.Kind = s.kind == .bookmark ? .bookmark : .history
            let label = s.title.isEmpty ? Address.pretty(s.url) : s.title
            return SwitcherAction(
                id: "\(kind):\(s.url.absoluteString)",
                kind: kind,
                title: label,
                subtitle: Address.pretty(s.url),
                url: s.url
            )
        }

        for s in exactHostSites { add(siteAction(s)) }

        // Dia-style inline `/skill` or direct "Ask graff" inside ⌘K when Agent is on.
        if prefs.usesAgent, directURL == nil, q.hasPrefix("/") {
            let custom = prefs.agentTasks ? AgentTasks.shared.all : []
            if let matchedSkill = DiaSkill.expand(q, customTasks: custom) {
                actions.insert(SwitcherAction(
                    id: "ask-skill:\(q)",
                    kind: .ask,
                    title: "/\(matchedSkill.skill.slug) — \(matchedSkill.skill.title)",
                    subtitle: matchedSkill.skill.description,
                    url: URL(fileURLWithPath: "/"),
                    prompt: q
                ), at: 0)
            } else {
                let needle = String(q.dropFirst()).lowercased()
                let skills = DiaSkill.all(customTasks: custom).filter {
                    needle.isEmpty || $0.slug.hasPrefix(needle) || $0.slug.contains(needle)
                }
                for skill in skills.prefix(3) where actions.count < limit {
                    actions.append(SwitcherAction(
                        id: "ask-skill:/\(skill.slug)",
                        kind: .ask,
                        title: "/\(skill.slug) — \(skill.title)",
                        subtitle: skill.description,
                        url: URL(fileURLWithPath: "/"),
                        prompt: "/\(skill.slug)"
                    ))
                }
            }
        }

        if let hit = siteSearchMatch(for: q) {
            add(SwitcherAction(
                id: "site-search:\(q)",
                kind: .search,
                title: "Search \(hit.shortcut.name) for “\(hit.query)”",
                subtitle: hit.url.host() ?? hit.shortcut.name,
                url: hit.url
            ))
        } else if let search = searchURL(for: q) {
            let engineName = prefs.engine.name(custom: prefs.customEngine)
            add(SwitcherAction(
                id: "search:\(q)",
                kind: .search,
                title: "Search \(engineName) for “\(q)”",
                subtitle: search.host() ?? engineName,
                url: search
            ))
        }

        // Offer "Ask graff" right beneath web search for natural-language prompts.
        if prefs.usesAgent, directURL == nil, !q.hasPrefix("/"),
           (q.contains(" ") || q.hasSuffix("?")), actions.count < limit {
            actions.append(SwitcherAction(
                id: "ask:\(q)",
                kind: .ask,
                title: "Ask \(agent.backend.shortName): “\(q)”",
                subtitle: active?.isBlank == false ? "With \(active?.label ?? "this page")" : "Start a conversation",
                url: URL(fileURLWithPath: "/"),
                prompt: q
            ))
        }

        for s in otherSites where actions.count < limit {
            add(siteAction(s))
        }

        return actions
    }

    func openActionFromSwitcher(_ action: SwitcherAction, split: Bool = false) {
        guard !split || active?.isChat != true else { return }
        closeTabSwitcher()
        if action.kind == .ask {
            ask(action.prompt ?? action.title)
            return
        }
        if action.kind == .closed {
            if split, let current = active, !current.isBlank {
                if let ghostID = action.ghostID {
                    ghosts.removeAll { $0.id == ghostID }
                }
                let created = open(action.url, foreground: false)
                open(created, on: .right)
                return
            }
            if let ghostID = action.ghostID, let ghost = ghosts.first(where: { $0.id == ghostID }) {
                reopen(ghost)
            } else {
                _ = open(action.url, foreground: true)
            }
            return
        }
        if split, let current = active, !current.isBlank {
            let created = open(action.url, foreground: false)
            open(created, on: .right)
        } else if let current = active, current.isBlank {
            current.go(to: action.url)
            select(current)
        } else {
            _ = open(action.url, foreground: true)
        }
    }

    /// Filtered and ranked open tabs across the current Space (and other Spaces
    /// when Spaces are enabled) for the `⌘K` palette or `⇧⌘\` overview grid.
    func switcherItems(matching query: String, mode: TabSwitcherMode) -> [SwitcherItem] {
        var all: [SwitcherItem] = tabs.map { SwitcherItem(tab: $0, space: nil) }
        if prefs.usesSpaces && spaces.count > 1 {
            for space in spaces where space.id != spaceID {
                if let row = parked[space.id] {
                    all.append(contentsOf: row.tabs.filter { !$0.isBlank }.map { SwitcherItem(tab: $0, space: space) })
                }
            }
        }
        let nonBlank = all.filter { !$0.tab.isBlank }
        let pool = nonBlank.isEmpty ? all : nonBlank
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        if trimmed.isEmpty {
            switch mode {
            case .palette:
                // Recency-ordered with other tabs first so ⌘K → ↩ jumps back
                // to your previous tab in one keystroke, while the active tab
                // stays visible at the end for quick inspection/overview.
                let others = pool.filter { $0.tab.id != activeID }.sorted { $0.tab.lastSelected > $1.tab.lastSelected }
                let current = pool.filter { $0.tab.id == activeID }
                return others + current
            case .grid:
                // Natural spatial order: current Space (pinned then loose), then other Spaces.
                let here = pool.filter { $0.space == nil }
                let elsewhere = pool.filter { $0.space != nil }
                let pinned = here.filter { $0.tab.pin != nil }
                let loose = here.filter { $0.tab.pin == nil }
                return pinned + loose + elsewhere
            }
        }

        let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        return pool.compactMap { item -> (item: SwitcherItem, score: Int)? in
            let tab = item.tab
            let title = tab.label.lowercased()
            let pretty = tab.address.map { Address.pretty($0).lowercased() } ?? ""
            let fullURL = tab.address?.absoluteString.lowercased() ?? ""
            let spaceName = item.space?.name.lowercased() ?? ""
            var score = 0
            for token in tokens {
                if title.hasPrefix(token) {
                    score += 120
                } else if title.contains(token) {
                    score += 80
                } else if pretty.hasPrefix(token) {
                    score += 70
                } else if pretty.contains(token) || fullURL.contains(token) {
                    score += 45
                } else if !spaceName.isEmpty && spaceName.contains(token) {
                    score += 40
                } else if Self.fuzzyMatch(token, in: title) {
                    score += 25
                } else if Self.fuzzyMatch(token, in: pretty) {
                    score += 15
                } else {
                    return nil
                }
            }
            if item.space == nil { score += 15 }
            if tab.id != activeID { score += 10 }
            return (item, score)
        }
        .sorted {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.item.tab.touched > $1.item.tab.touched
        }
        .map(\.item)
    }

    private static func fuzzyMatch(_ needle: String, in haystack: String) -> Bool {
        var idx = haystack.startIndex
        for ch in needle {
            guard let found = haystack[idx...].firstIndex(of: ch) else { return false }
            idx = haystack.index(after: found)
        }
        return true
    }

    func stepTabSwitcher(_ delta: Int) {
        guard let mode = tabSwitcher else { return }
        let list = switcherItems(matching: tabSwitcherState.query, mode: mode)
        let actions = mode == .palette
            ? switcherFallbackActions(
                for: tabSwitcherState.query,
                excluding: list,
                limit: list.isEmpty ? 7 : 4
            )
            : []
        let total = list.count + actions.count
        guard total > 0 else {
            tabSwitcherState.selectedID = nil
            tabSwitcherState.selectedActionID = nil
            return
        }

        let currentIndex: Int?
        if let actionID = tabSwitcherState.selectedActionID,
           let ai = actions.firstIndex(where: { $0.id == actionID }) {
            currentIndex = list.count + ai
        } else if let tabID = tabSwitcherState.selectedID,
                  let ti = list.firstIndex(where: { $0.id == tabID }) {
            currentIndex = ti
        } else {
            currentIndex = nil
        }

        let nextIndex: Int
        if let currentIndex {
            nextIndex = (currentIndex + delta % total + total) % total
        } else {
            nextIndex = delta >= 0 ? 0 : total - 1
        }

        if nextIndex < list.count {
            tabSwitcherState.selectedID = list[nextIndex].id
            tabSwitcherState.selectedActionID = nil
        } else {
            tabSwitcherState.selectedID = nil
            tabSwitcherState.selectedActionID = actions[nextIndex - list.count].id
        }
        tabSwitcherState.keyboardScrollTick += 1
    }

    func selectFromSwitcher(_ item: SwitcherItem) {
        closeTabSwitcher()
        if let space = item.space {
            switchSpace(to: space.id)
        }
        select(item.tab)
    }

    func confirmTabSwitcher() {
        guard let mode = tabSwitcher else { return }
        let list = switcherItems(matching: tabSwitcherState.query, mode: mode)
        let actions = mode == .palette
            ? switcherFallbackActions(
                for: tabSwitcherState.query,
                excluding: list,
                limit: list.isEmpty ? 7 : 4
            )
            : []

        if let actionID = tabSwitcherState.selectedActionID,
           let action = actions.first(where: { $0.id == actionID }) {
            openActionFromSwitcher(action)
            return
        }
        if let target = list.first(where: { $0.id == tabSwitcherState.selectedID }) ?? list.first {
            selectFromSwitcher(target)
            return
        }
        if let action = actions.first {
            openActionFromSwitcher(action)
            return
        }
        closeTabSwitcher()
    }

    func splitSelectedTabFromSwitcher() {
        guard let mode = tabSwitcher, active?.isChat != true else { return }
        let list = switcherItems(matching: tabSwitcherState.query, mode: mode)
        let actions = mode == .palette
            ? switcherFallbackActions(
                for: tabSwitcherState.query,
                excluding: list,
                limit: list.isEmpty ? 7 : 4
            )
            : []

        if let actionID = tabSwitcherState.selectedActionID,
           let action = actions.first(where: { $0.id == actionID }) {
            openActionFromSwitcher(action, split: true)
            return
        }
        if let target = list.first(where: { $0.id == tabSwitcherState.selectedID }) ?? list.first {
            guard !target.tab.isChat else { return }
            if target.space != nil {
                selectFromSwitcher(target)
                return
            }
            closeTabSwitcher()
            if target.tab.id == activeID {
                select(target.tab)
            } else {
                open(target.tab, on: .right)
            }
            return
        }
        if let action = actions.first {
            openActionFromSwitcher(action, split: true)
        }
    }

    func closeTabFromSwitcher(_ item: SwitcherItem) {
        guard let mode = tabSwitcher else { return }
        if item.tab.pin == nil, tabAgents[item.tab.id]?.canLeaveChatTab == false {
            announce("Finish or stop this task before closing its chat")
            return
        }
        let before = switcherItems(matching: tabSwitcherState.query, mode: mode)
        let oldIndex = before.firstIndex { $0.id == item.id }
        if let space = item.space {
            if var row = parked[space.id] {
                row.tabs.removeAll { $0.id == item.tab.id }
                item.tab.close()
                forgetConversation(for: item.tab)
                parked[space.id] = row
            }
        } else {
            close(item.tab)
        }
        let after = switcherItems(matching: tabSwitcherState.query, mode: mode)
        if after.isEmpty || (after.count == 1 && after[0].tab.isBlank) {
            closeTabSwitcher()
            return
        }
        if let oldIndex {
            let next = min(oldIndex, after.count - 1)
            tabSwitcherState.selectedID = after[next].id
        } else {
            tabSwitcherState.selectedID = after.first?.id
        }
    }

    func closeSelectedTabFromSwitcher() {
        // The palette can highlight an action beside matching tabs. Never
        // fall back to closing the first result if the highlight is gone.
        guard let mode = tabSwitcher, mode == .grid || tabSwitcherState.selectedActionID == nil,
              let id = tabSwitcherState.selectedID else { return }
        let list = switcherItems(matching: tabSwitcherState.query, mode: mode)
        guard let target = list.first(where: { $0.id == id }) else { return }
        closeTabFromSwitcher(target)
    }

    private var cachedCustomEngine: String?
    private var cachedEngineTemplates: [String] = []

    private func engineTemplates() -> [String] {
        let custom = prefs.customEngine
        if cachedCustomEngine != custom || cachedEngineTemplates.isEmpty {
            cachedCustomEngine = custom
            cachedEngineTemplates = Engine.allCases.map { $0.template(custom: custom) }
        }
        return cachedEngineTemplates
    }

    private func guess() {
        cancelGoogleSuggestions()
        guard !summoning else {
            offers = openPages(matching: typed)
            ending = nil
            // The most recent page is already chosen, so ⌘K then Return is the
            // whole gesture.
            picked = offers.isEmpty ? nil : 0
            return
        }

        let engines = engineTemplates()
        let privateTab = active?.shy == true
        let trimmed = typed.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            offers = prefs.recentSearches && !privateTab
                ? history.searches(for: "", engines: engines, limit: 5).compactMap { words in
                    searchURL(for: words).map { Suggestion(key: words, title: "", url: $0, kind: .searched) }
                }
                : []
            ending = nil
            picked = nil
            return
        }

        // Visited host-prefix matches (e.g. "x" → x.com) always lead so inline
        // autocomplete and Return go straight to sites you actually visit;
        // matching bookmarks follow, then remaining history/known sites.
        let places = privateTab ? [] : history.suggestions(for: typed, limit: 4, engines: engines)
        let marks = privateTab ? [] : bookmarks.suggestions(for: typed, limit: 3)
        let lowerTyped = trimmed.lowercased()
        let hostPrefixVisited = places.filter { $0.kind == .visited && $0.key.lowercased().hasPrefix(lowerTyped) }
        var seenURLs = Set<String>()
        var list: [Suggestion] = []
        func appendUnique(_ items: [Suggestion]) {
            for item in items where list.count < 4 {
                if seenURLs.insert(item.url.absoluteString).inserted {
                    list.append(item)
                }
            }
        }
        appendUnique(hostPrefixVisited)
        appendUnique(marks)
        appendUnique(places)
        if !list.isEmpty, tabs.count > 1 {
            if tabs.count <= 16 {
                for idx in list.indices {
                    let target = list[idx].url.absoluteString
                    if let existing = tabs.first(where: { $0.id != activeID && $0.address?.absoluteString == target }) {
                        list[idx].tab = existing.id
                    }
                }
            } else {
                let openByURL = Dictionary(
                    tabs.compactMap { tab -> (String, Tab.ID)? in
                        guard tab.id != activeID, let url = tab.address else { return nil }
                        return (url.absoluteString, tab.id)
                    },
                    uniquingKeysWith: { first, _ in first }
                )
                for idx in list.indices {
                    if let existing = openByURL[list[idx].url.absoluteString] {
                        list[idx].tab = existing
                    }
                }
            }
        }
        // Searched for before: a few ranked matches, so the words needn't be typed
        // out again. Above the places once there's a space in what was
        // typed — by then it's words, not the start of an address.
        let again = (privateTab ? [] : history.searches(for: typed, engines: engines, limit: 4))
            .compactMap { words in searchURL(for: words).map { Suggestion(key: words, title: "", url: $0, kind: .searched) } }
        list = typed.contains(" ") ? again + list : list + again
        let isAddress = Address.url(from: typed) != nil
        // Last in the list, and only when what was typed cannot be a place.
        if !isAddress {
            if let hit = siteSearchMatch(for: typed) {
                list.insert(
                    Suggestion(key: hit.query, title: hit.shortcut.name, url: hit.url, kind: .search),
                    at: 0
                )
                if !privateTab, let host = hit.url.host() { Favicons.shared.fetch(host: host) }
            } else if let asked = searchURL(for: typed) {
                list.append(
                    Suggestion(key: typed, title: prefs.engine.name(custom: prefs.customEngine), url: asked, kind: .search)
                )
                // The engine's icon for its rows, fetched once if no page of it
                // has been open yet — a new Mac's field wore a magnifying glass.
                if !privateTab, let host = asked.host() { Favicons.shared.fetch(host: host) }
            }
        }
        // Words that aren't a place can be a question instead: the last row
        // hands them to Codegraff, with the page you're on.
        if !isAddress, typed.contains(where: { !$0.isWhitespace }) {
            list.append(.ask(trimmed))
            // Words that read like a question: graff starts now, while they
            // are still being typed, rather than after ⌘↩ — a second saved,
            // and the first word of the answer is that much sooner. One word
            // might be a site's name, not worth a process.
            if prefs.usesAgent, trimmed.contains(" ") { (newTabHomeShowing ? newChatAgent : agent).wake() }
        }
        // Google's rows from a moment ago that still fit, in place until its
        // answer to this arrives, so the list doesn't shrink and grow again
        // with every key.
        if let tab = active, canSuggestGoogle(typed, in: tab.id, isAddress: isAddress) {
            list = merge(google: googleStandIn(for: typed), into: list)
        }
        let remote = ICloudSync.shared.offers(for: typed)
        if !remote.isEmpty {
            let existing = Set(list.map(\.url))
            list.append(contentsOf: remote.filter { !existing.contains($0.url) })
        }
        offers = list
        ending = history.completion(for: typed, among: offers.filter { $0.kind != .open && $0.kind != .ask && $0.kind != .google && $0.kind != .elsewhere })
        // A row that was picked stops being the right row the moment the
        // question changes.
        picked = nil
        suggestGoogle(for: typed, isAddress: isAddress)
    }

    /// The best Google has said so far for these words: its answer to them,
    /// or to fewer letters of them, kept to what still begins with them.
    private func googleStandIn(for text: String) -> [String] {
        let words = Searched.plain(text)
        if let exact = googleSaid[words] { return exact }
        var shorter = words
        while !shorter.isEmpty {
            shorter.removeLast()
            if let said = googleSaid[shorter] {
                return said.filter { Searched.plain($0).hasPrefix(words) && Searched.plain($0) != words }
            }
        }
        return []
    }

    private func remember(google words: [String], for text: String) {
        let key = Searched.plain(text)
        googleSaid[key] = words
        googleOrder.removeAll { $0 == key }
        googleOrder.append(key)
        if googleOrder.count > 64 { googleSaid[googleOrder.removeFirst()] = nil }
    }

    /// Google's rows among the others: after the places and searches from
    /// before, ahead of the search for exactly what was typed and Codegraff.
    private func merge(google words: [String], into offers: [Suggestion]) -> [Suggestion] {
        var list = offers.filter { $0.kind != .google }
        let existing = Set(list.map { Searched.plain($0.key) })
        let rows = words
            .filter { !existing.contains(Searched.plain($0)) }
            .prefix(GoogleSuggestions.maximumRows)
            .compactMap { words in searchURL(for: words).map { Suggestion(key: words, title: "", url: $0, kind: .google) } }
        let before = list.firstIndex { $0.kind == .search || $0.kind == .ask } ?? list.endIndex
        list.insert(contentsOf: rows, at: before)
        return list
    }

    private func cancelGoogleSuggestions() {
        googleGeneration &+= 1
        googleTask?.cancel()
        googleTask = nil
    }

    private func suggestGoogle(for text: String, isAddress: Bool? = nil) {
        guard let tab = active, canSuggestGoogle(text, in: tab.id, isAddress: isAddress),
              googleSaid[Searched.plain(text)] == nil
        else { return }
        let generation = googleGeneration
        let tabID = tab.id
        googleTask = Task { [weak self] in
            // Long enough to let a burst of typing pass, short enough that
            // the answer lands while the words are still being read.
            try? await Task.sleep(nanoseconds: 90_000_000)
            guard let self, !Task.isCancelled, generation == self.googleGeneration,
                  self.canSuggestGoogle(text, in: tabID, isAddress: isAddress)
            else { return }
            let words = await GoogleSuggestions.fetch(text, using: self.googleSession)
            guard !Task.isCancelled, generation == self.googleGeneration,
                  self.canSuggestGoogle(text, in: tabID, isAddress: isAddress)
            else { return }
            self.remember(google: words, for: text)
            let selected = self.picked.flatMap { self.offers.indices.contains($0) ? self.offers[$0].id : nil }
            let list = self.merge(google: words, into: self.offers)
            guard list != self.offers else { return }
            // Rows that stay where they were stay put; new ones fade in.
            withAnimation(Motion.quick) { self.offers = list }
            self.picked = selected.flatMap { id in list.firstIndex { $0.id == id } }
        }
    }

    private func canSuggestGoogle(_ text: String, in tabID: Tab.ID, isAddress: Bool? = nil) -> Bool {
        prefs.googleSuggestions && prefs.engine == .google &&
        activeID == tabID && active?.shy == false && active?.bench == false &&
        typed == text && fieldShowing && !summoning && NSApp.isActive &&
        !(isAddress ?? (Address.url(from: text) != nil)) && GoogleSuggestions.eligible(text)
    }

    private func rememberSearch(_ words: String, url: URL, in tab: Tab) {
        guard !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !tab.shy, !tab.bench else { return }
        submittedSearches[tab.id] = SubmittedSearch(
            url: url, words: words, template: prefs.engine.template(custom: prefs.customEngine),
            navigation: nil
        )
        history.record(url, title: words)
    }

    /// What is open, most recently looked at first, filtered by what has been
    /// typed. On an empty field this is the whole point of the summon: it is
    /// the tab strip, except you read it only when you ask for it.
    private func openPages(matching typed: String) -> [Suggestion] {
        let needle = typed.trimmingCharacters(in: .whitespaces).lowercased()
        return tabs
            .filter { $0.id != activeID && !$0.isBlank }
            .filter { tab in
                guard !needle.isEmpty else { return true }
                let address = tab.address.map { Address.pretty($0) } ?? ""
                return tab.label.lowercased().contains(needle) || address.contains(needle)
            }
            .sorted { $0.touched > $1.touched }
            .prefix(needle.isEmpty ? 6 : 3)
            .compactMap { tab in
                guard let url = tab.address else { return nil }
                return Suggestion(
                    key: tab.label,
                    title: Address.pretty(url),
                    url: url,
                    kind: .open,
                    tab: tab.id
                )
            }
    }

    /// Navigate either a newly created tab (when raised via Arc-style `⌘T` /
    /// `+ New Tab` or `⌥↩` from `⌘L`) or the current active tab (`⌘L`).
    private func navigateSubmitted(_ url: URL, searched: String?, forceNewTab: Bool = false) {
        if (openingNewTab && active?.isBlank != true) || active?.isChat == true || forceNewTab {
            openingNewTab = false
            let tab = Tab(shy: active?.shy == true)
            adopt(tab)
            leaving()
            activeID = tab.id
            if let searched { rememberSearch(searched, url: url, in: tab) }
            tab.go(to: url)
            rememberSession()
        } else if let tab = active ?? tabs.first {
            if let searched { rememberSearch(searched, url: url, in: tab) }
            tab.go(to: url)
        }
    }

    /// A row clicked in the list, taken directly rather than through the
    /// keyboard's selection. The pointer and the arrow keys are answering the
    /// same question but must not share an answer: a list that appears under a
    /// resting cursor would otherwise rewrite the field before you had moved.
    func take(_ offer: Suggestion) {
        if offer.kind == .ask {
            askFromAddress(offer.key)
            return
        }
        summoning = false
        if let id = offer.tab, let tab = tabs.first(where: { $0.id == id }) {
            openingNewTab = false
            select(tab)
        } else {
            let url = offer.kind == .google ? searchURL(for: offer.key) : offer.url
            if let url {
                let searched = (offer.kind == .search || offer.kind == .searched || offer.kind == .google) ? offer.key : nil
                navigateSubmitted(url, searched: searched)
            }
        }
        editing = false
        typed = ""
        picked = nil
    }

    /// A backspace means the ending was not wanted. Recomputing it on the very
    /// next keystroke is right; putting it back on this one is what makes a
    /// field impossible to shorten.
    func stopCompleting() { ending = nil }

    /// Tab, or the right arrow at the end of the line: take what is offered.
    func acceptEnding() {
        guard let ending, !ending.isEmpty else { return }
        typed += ending
    }

    /// The arrow keys walk the list, and walking off the top lets go of it.
    func walk(_ step: Int) {
        guard !offers.isEmpty else { return }
        switch picked {
        case nil:
            picked = step > 0 ? 0 : offers.count - 1
        case let here?:
            let next = here + step
            picked = (next < 0 || next >= offers.count) ? nil : next
        }
    }

    // MARK: - the address field

    /// ⌘L. The current address comes up focused and fully selected, so typing
    /// immediately replaces it and Escape puts it back.
    func edit() {
        if openingNewTab && active?.isChat == true { dismiss() }
        if tabSwitcher != nil { closeTabSwitcher() }
        if finding { closeFind() }
        if tuning { tuning = false }
        if peekTab != nil { closePeek() }
        bookmarks.warmIndex()
        summoning = false
        openingNewTab = false
        typed = active?.address?.absoluteString ?? ""
        editing = true
        ending = nil
        picked = nil
        focusRequest += 1
    }

    func dismiss() {
        let restoreChat = newTabFromChat
        summoning = false
        openingNewTab = false
        cycling = false
        if restoreChat {
            editing = false
            typed = ""
            if prefs.usesAgent { takeStage() }
            return
        }
        // A blank tab has nothing behind the field to go back to.
        guard active?.isBlank == false else { return }
        editing = false
        typed = ""
    }

    /// Return. A row picked from the list wins; otherwise what the field was
    /// finishing for you wins; otherwise what you actually typed. If none of
    /// those is a place, nothing happens and the field says so.
    func submit(inNewTab: Bool = false) {
        if let picked, offers.indices.contains(picked), offers[picked].kind == .ask {
            askFromAddress(offers[picked].key)
            return
        }

        // A page already open is switched to, not opened again.
        if let picked, offers.indices.contains(picked),
           let id = offers[picked].tab,
           let tab = tabs.first(where: { $0.id == id }) {
            summoning = false
            openingNewTab = false
            select(tab)
            editing = false
            typed = ""
            return
        }

        // The switcher proposes nothing but pages you have open. It still has
        // to accept an address typed into it, though — the two fields look
        // alike, and a Return that quietly does nothing is the worst answer
        // either of them could give.
        if summoning {
            summoning = false
            guard !typed.trimmingCharacters(in: .whitespaces).isEmpty else {
                editing = false
                return
            }
        }

        let target: URL?
        let searched: String?
        if let picked, offers.indices.contains(picked) {
            let offer = offers[picked]
            target = offer.kind == .google ? searchURL(for: offer.key) : offer.url
            let isShortcut = siteSearchMatch(for: typed) != nil && offer.kind == .search
            searched = (!isShortcut && (offer.kind == .search || offer.kind == .searched || offer.kind == .google)) ? offer.key : nil
        } else if ending != nil {
            // The grey ending can finish a search as well as an address.
            target = Address.url(from: completed) ?? searchURL(for: completed)
            searched = Address.url(from: completed) == nil ? completed : nil
        } else {
            let shortcut = siteSearchMatch(for: typed)
            target = destination(for: typed)
            searched = (shortcut == nil && Address.url(from: typed) == nil) ? typed : nil
        }

        guard let url = target else {
            refusals += 1
            return
        }
        navigateSubmitted(url, searched: searched, forceNewTab: inNewTab)
        // Somewhere typed with ⌘L over the talk: the page is what was asked for.
        leaveStage()
        editing = false
        typed = ""
    }

    // MARK: - the page

    func zoom(by factor: CGFloat) { if active?.isChat == false { active?.magnify(by: factor) } }
    func resetZoom() { if active?.isChat == false { active?.resetZoom() } }

    /// ⌘⇧R. The article, and nothing that was arranged around it.
    func toggleReader() {
        guard let tab = active, !tab.isChat else { return }
        tab.toggleReader(theme: prefs.readerTheme, font: prefs.readerFont, size: prefs.readerSize) { [weak self] worked in
            guard !worked else { return }
            self?.announce("Nothing to read on this page")
        }
    }

    func applyReaderStyle() {
        for tab in tabs where tab.reader {
            tab.updateReaderStyle(theme: prefs.readerTheme, font: prefs.readerFont, size: prefs.readerSize)
        }
    }

    func reload(fromOrigin: Bool = false) {
        if let little = LittleWindow.owning(NSApp.keyWindow) {
            little.reload(fromOrigin: fromOrigin)
        } else if let page = chatSource ?? active, !page.isChat {
            page.reload(fromOrigin: fromOrigin)
        }
    }
    func back() {
        if let source = chatSource, !source.canGoBack { returnToChat() }
        else if let page = chatSource ?? active, !page.isChat { page.back() }
    }
    func forward() { if let page = chatSource ?? active, !page.isChat { page.forward() } }
}
