import Combine
import Foundation

// The fixture lives in memory. A tab counts ID lookups so the check does
// not depend on machine speed, a warm file cache, or wall-clock deadlines.
typealias TabGroup = String
enum Session {
    // INSERT_SESSION
    static var saved = Shape(tabs: [], active: 0)
    static func read(space: UUID) -> Shape { saved }
}

final class Tab {
    typealias ID = UUID
    static var reads = 0
    private let identifier = UUID()
    var id: ID { Tab.reads += 1; return identifier }
    var pin: String?, agentGroup: String?, userGroupID: UUID?, hue: String?
    var title = "", awake = false, touches = 0
    var isBlank: Bool { title.isEmpty }
    var web: Never { fatalError("Unexpected page construction") }
    init(space: UUID? = nil) {}
    func restore(url: URL, title: String, name: String?) { self.title = title }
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
    let prefs = (sideTint: false, tintedTitleBar: false)
    let agentLoaded = false, fieldShowing = false, summoning = false, talkOnStage = false
    var heldDialogs: [UUID: [Dialog]] = [:]
    var activeHue: String?, pageSelection: String?, split: Split?
    var tabGroups = [TabGroup]()
    func guess() {}
    func leaveStage() {}
    func refreshLauncherIndex() {}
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
print("Session restore, tab selection, and split lookup checks passed")
