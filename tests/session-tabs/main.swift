import Combine
import Foundation

// The fixture lives in memory. A tab counts ID lookups so the check does
// not depend on machine speed, a warm file cache, or wall-clock deadlines.
typealias TabGroup = String
enum Session {
    // INSERT_SESSION
    static var saved = Shape(tabs: [], active: 0)
    static func read(space: UUID) -> Shape { saved }
    static func write(now: Bool, space: UUID, _ shape: Shape) { saved = shape }
}
struct ICloudSync {
    static let shared = ICloudSync()
    func tabsChanged() {}
}

final class Tab {
    typealias ID = UUID
    static var reads = 0
    private let identifier = UUID()
    var id: ID { Tab.reads += 1; return identifier }
    var pin: String?, agentGroup: String?, userGroupID: UUID?, hue: String?
    var title = "", awake = false, touches = 0
    var lastSelected: TimeInterval = 0
    var isChat = false, shy = false, bench = false
    var chatID: UUID?, name: String?, pending: URL?, address: URL?
    var isAgentTab: Bool { agentGroup != nil && pin == nil }
    func showChat(_ id: UUID?, title: String) { isChat = true; chatID = id; self.title = title }
    var isBlank: Bool { !isChat && address == nil }
    var web: Never { fatalError("Unexpected page construction") }
    init(space: UUID? = nil) {}
    func restore(url: URL, title: String, name: String?) { address = url; self.title = title }
    @discardableResult func wake() -> Bool { awake = true; return true }
    func revive() {}
    func touch() { touches += 1 }
}

// INSERT_SPLIT
enum NSApp { static let isHidden = false }
struct Extensions {
    static let shared = Extensions()
    let starting = false
    func whenStarted(within: Double, _ body: () -> Void) { body() }
}
struct Dialog { func present() {} }
struct Status { func dismiss() {} }
struct Agent { func moveDraft(to: Tab?) {} }

final class Browser {
    // INSERT_BROWSER
    let spaceID = UUID(), linkStatus = Status(), agent = Agent()
    var prefs = (sideTint: false, tintedTitleBar: false, usesAgent: true)
    struct Chats { var all = [(id: UUID, title: String)]() }
    var chats = Chats()
    func activateConversation(previousID: Tab.ID?) {}
    let agentLoaded = false, fieldShowing = false, summoning = false, talkOnStage = false
    let openingNewTab = false
    var heldDialogs: [UUID: [Dialog]] = [:]
    var activeHue: String?, pageSelection: String?, split: Split?
    var tabGroups = [TabGroup]()
    let tabSwitcherState = TabSwitcherState()
    var tabSwitcher: TabSwitcherMode?
    var closed: [Tab.ID] = []
    func switcherItems(matching: String, mode: TabSwitcherMode) -> [Tab] { tabs }
    func closeTabFromSwitcher(_ tab: Tab) { closed.append(tab.id) }
    func guess() {}
    func leaveStage() {}
    func cancelTabCycle() {}
    func refreshLauncherIndex(now: Bool = false) {}
    func pruneOrphanGroups() {}
    func applySyncScroll(previous: Split?) {}
    func prepare(_ tab: Tab) {}
    func select(_ tab: Tab) { activeID = tab.id }
}

let blank = Browser()
blank.restoreSession()
precondition(blank.tabs.count == 1 && blank.active?.isBlank == true, "Empty session needs a selected blank tab")

let count = 128
let group = UUID()
var entries = (0..<count).map { Session.Entry(url: "https://example.invalid/", title: String($0)) }
entries[0].pin = "x"
entries[0].agentGroup = "ignored"
entries[1].agentGroup = "agent"
entries[1].groupID = group
entries[2].groupID = group
Session.saved = Session.Shape(tabs: entries, active: 126, split: [125, 126], share: 0.25, sync: true)
let browser = Browser()
var publications: [Int] = []
let subscription = browser.$tabs.dropFirst().sink { publications.append($0.count) }
browser.restoreSession()
subscription.cancel()
precondition(publications == [count], "Extensions should receive only the complete restored row")
precondition(browser.tabs.map(\.title) == entries.map(\.title), "Restore changed tab order")
precondition(browser.tabs[0].pin == "x" && browser.tabs[0].agentGroup == nil)
precondition(browser.tabs[1].agentGroup == "agent" && browser.tabs[1].userGroupID == nil)
precondition(browser.tabs[2].userGroupID == group)
precondition(browser.active === browser.tabs[126] && browser.split?.fraction == 0.25 && browser.split?.syncsScroll == true)
precondition(browser.tabs.filter(\.awake).map(\.title) == ["125", "126"], "Only the visible pair should wake")

Tab.reads = 0
for _ in 0..<8 {
    browser.step(1)
    browser.step(-1)
    precondition(browser.shownSplit?.left === browser.tabs[125])
}
precondition(Tab.reads < count, "Repeated selection and split lookups scanned the row")
precondition(browser.tabs[126].touches == 8 && browser.tabs[127].touches == 8)
browser.tabs.swapAt(0, 126)
browser.step(-1)
precondition(browser.active === browser.tabs.last, "Selection used a stale position after a move")
let removed = browser.tabs.removeLast()
let otherSpace = browser.tabs[0].id
precondition(browser.active == nil && browser.tab(withID: removed.id) == nil, "Closed tab is still indexed")
browser.showRow([removed], active: removed.id)
precondition(browser.active === removed && browser.tab(withID: otherSpace) == nil,
             "A tab in another space is still indexed")
browser.showRow([], active: nil)
precondition(browser.active == nil && browser.tab(withID: removed.id) == nil)

entries[0].url = "https://["
Session.saved = Session.Shape(tabs: Array(entries.prefix(3)), active: 1, split: [1, 2])
let skipped = Browser()
skipped.restoreSession()
precondition(skipped.active?.title == "1", "Skipping a malformed URL changed the selected tab")
precondition(skipped.shownSplit?.left.title == "1" && skipped.shownSplit?.right.title == "2",
             "Split positions must refer to the saved entries even after a malformed URL")
let parked = skipped.loadRow(UUID())
precondition(parked.tabs.first(where: { $0.id == parked.active })?.title == "1",
             "Skipping a malformed URL changed the parked selection")
precondition(parked.tabs.allSatisfy { !$0.awake && $0.touches == 0 }, "Parked tabs must remain asleep")

// Persist sent conversations by ID only. A deleted chat before the selected
// one must not shift the selection to the next page on relaunch.
let savedChat = UUID(), missingChat = UUID()
let draft = Tab(), deleted = Tab(), sent = Tab()
draft.showChat(nil, title: "Unsent")
deleted.showChat(missingChat, title: "Deleted")
sent.showChat(savedChat, title: "Old title")
sent.userGroupID = group
let mixed = Browser()
mixed.showRow([skipped.tabs[0], draft, deleted, sent, skipped.tabs[1]], active: sent.id)
mixed.writeSession()
precondition(Session.saved.tabs.count == 4 && Session.saved.active == 2, "Unsent chat entered the session")
let stored = Session.saved.tabs[2]
precondition(stored.chatID == savedChat && stored.url.isEmpty && stored.title.isEmpty)
let restored = Browser()
restored.chats.all = [(savedChat, "Renamed")]
restored.restoreSession()
precondition(restored.tabs.map(\.title) == ["1", "Renamed", "2"], "Missing chat or stale title restored")
precondition(restored.active?.chatID == savedChat && restored.active?.userGroupID == group)
let otherRow = restored.loadRow(UUID())
precondition(otherRow.tabs.first(where: { $0.id == otherRow.active })?.chatID == savedChat)
let disabled = Browser()
disabled.chats = restored.chats
disabled.prefs.usesAgent = false
disabled.restoreSession()
precondition(disabled.tabs.map(\.title) == ["1", "2"], "Restored chat when the agent was off")
Session.saved.tabs = [stored]
let gone = Browser()
gone.restoreSession()
precondition(gone.tabs.count == 1 && gone.active?.isBlank == true, "Deleted chat needs a blank fallback")

// ⌘K can show a search action and matching open tabs at the same time.
let switcher = Browser()
let first = Tab(), second = Tab()
switcher.tabs = [first, second]
switcher.tabSwitcher = .palette
switcher.tabSwitcherState.selectedActionID = "search"
switcher.closeSelectedTabFromSwitcher()
precondition(switcher.closed.isEmpty, "⌘Delete on an action closed a matching tab")
switcher.tabSwitcherState.selectedID = second.id
switcher.closeSelectedTabFromSwitcher()
precondition(switcher.closed.isEmpty, "The highlighted action takes precedence in the palette")
switcher.tabSwitcher = .grid
switcher.closeSelectedTabFromSwitcher()
precondition(switcher.closed == [second.id], "The overview grid only has tabs")
switcher.tabSwitcher = .palette
switcher.tabSwitcherState.selectedActionID = nil
switcher.tabSwitcherState.selectedID = UUID()
switcher.closeSelectedTabFromSwitcher()
precondition(switcher.closed == [second.id], "A stale selection closed another tab")
switcher.tabSwitcherState.selectedID = first.id
switcher.closeSelectedTabFromSwitcher()
precondition(switcher.closed == [second.id, first.id], "⌘Delete should close the highlighted tab")
print("Session restore, tab selection, split lookup and switcher close checks passed")
