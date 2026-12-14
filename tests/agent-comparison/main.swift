import Foundation

// Run the production document and mention eligibility checks with synthetic
// tabs. The harness creates no WebKit views, browser profile or agent.
struct TabGroup {
    let id = UUID()
    let name: String
}
@MainActor final class History {
    struct Trace { let url: URL }
    func recent() -> [Trace] { fatalError("Unexpected history lookup") }
    func everything(matching: String) -> [Trace] { fatalError("Unexpected history lookup") }
}

@MainActor final class Tab {
    struct Page {
        var url: URL?
        var isLoading = false
    }

    let id: UUID
    var address: URL?
    var committed: URL?
    var built: Page?
    var documentRevision: UInt64 = 1
    var label = "Research"
    var userGroupID: UUID?
    var shy = false
    var bench = false
    var asleep = false
    var loading = false
    var failure: String?
    var held: URL?
    var hasSignInPage = false

    init(_ location: String, id: UUID = UUID()) {
        self.id = id
        navigate(location)
    }

    func navigate(_ location: String) {
        guard let url = URL(string: location) else { fatalError("Invalid fixture address") }
        address = url
        committed = url
        built = Page(url: url)
    }

    static func isAuthorization(_ url: URL) -> Bool {
        url.lastPathComponent == "authorize"
    }
}

@MainActor final class Browser {
    var tabs: [Tab] = []
    var active: Tab?
    var spaceID = UUID()
    func tab(withID id: UUID) -> Tab? { tabs.first { $0.id == id } }
}

@main struct Checks {
    @MainActor static func main() {
        precondition(ComparisonPages.criteria(in: "/compare") == "")
        precondition(ComparisonPages.criteria(in: "/Compare \n plans first") == "plans first")
        precondition(ComparisonPages.criteria(in: "/compare-other") == nil)
        precondition(ComparisonPages.criteria(in: "/summarize notes") == nil)
        let original = "https://example.org/item?plan=a&t=2#price"
        let browser = Browser()
        let first = Tab(original)
        let second = Tab("http://example.net/notes")
        let other = Tab(original)
        browser.tabs = [first, second, other]
        browser.active = first
        guard let plan = ComparisonPages.Document(first), let notes = ComparisonPages.Document(second) else {
            fatalError("Loaded web pages must be eligible")
        }
        precondition(plan.url.absoluteString == original && plan.revision == first.documentRevision)
        let comparison = ComparisonPages(browser: browser, documents: [first.id: plan, second.id: notes])
        let chosen = [first, second]
        precondition(comparison.matches(chosen) && comparison.matches(first))
        precondition(!comparison.matches([]) && !comparison.matches([first]))
        precondition(!ComparisonPages(browser: browser, documents: [first.id: plan]).matches([first]))
        precondition(!comparison.matches([first, first]), "A repeated tab cannot replace a missing page")
        precondition(!comparison.matches([other, second]), "Same address on a different tab")
        precondition(!comparison.matches(chosen + [other]), "An extra tab was added to the draft")
        let three = ComparisonPages(browser: browser, documents: [first.id: plan, second.id: notes, other.id: plan])
        precondition(three.matches(chosen + [other]) && !three.matches(chosen),
                     "Explicitly selected tabs count separately even at the same address")

        browser.active = other
        browser.tabs.reverse()
        first.label = "Updated title"
        other.navigate("https://example.org/elsewhere")
        precondition(comparison.matches([second, first]), "Unrelated changes must not redirect or invalidate a comparison")

        // The web view, committed document and displayed address must agree,
        // both when preparing the draft and immediately before sharing it.
        func rejected(_ reason: String, _ change: (Tab) -> Void) {
            change(first)
            precondition(ComparisonPages.Document(first) == nil && !comparison.matches(chosen), reason)
            first.navigate(original)
            first.shy = false
            first.bench = false
            first.asleep = false
            first.loading = false
            first.failure = nil
            first.held = nil
            first.hasSignInPage = false
            precondition(comparison.matches(chosen), "Fixture failed to reset")
        }
        rejected("Private tab") { $0.shy = true }
        rejected("Bench tab") { $0.bench = true }
        rejected("Blank tab") { $0.address = nil }
        rejected("Asleep") { $0.asleep = true }
        rejected("Loading") { $0.loading = true }
        rejected("Web view loading") { $0.built?.isLoading = true }
        rejected("Failed load") { $0.failure = "Offline" }
        rejected("Held navigation") { $0.held = second.address }
        rejected("Sign-in") { $0.hasSignInPage = true }
        rejected("Missing web view") { $0.built = nil }
        rejected("Uncommitted") { $0.committed = nil }
        rejected("Different commit") { $0.committed = second.address }
        rejected("Different live document") { $0.built?.url = second.address }
        for address in ["file:///fixture", "about:blank", "browse://settings", "https:/no-host",
                        "https://name@example.org/", "https://name:secret@example.org/",
                        "https://example.org/authorize?client_id=test&response_type=code"] {
            rejected(address) { $0.navigate(address) }
        }

        for change in ["https://example.org/item?plan=b&t=2#price", "https://example.org/item?plan=a&t=2#terms",
                       "https://example.org/item?t=2&plan=a#price", "http://example.org/item?plan=a&t=2#price"] {
            first.navigate(change)
            precondition(!comparison.matches(chosen), "Exact address changed to \(change)")
        }
        first.navigate(original)
        first.documentRevision += 1
        precondition(!comparison.matches(chosen), "Reloading the same address changed the document")
        first.documentRevision = plan.revision
        precondition(comparison.matches(chosen))

        browser.tabs = [second, other]
        precondition(!comparison.matches(chosen), "Closed tab")
        browser.tabs = [Tab(original, id: first.id), second]
        precondition(!comparison.matches(chosen), "Stale tab object after replacement")
        browser.spaceID = UUID()
        browser.tabs = [Tab(original), Tab("http://example.net/notes")]
        precondition(!comparison.matches(chosen), "Pages parked in a different space")

        var window: Browser? = Browser()
        window?.tabs = chosen
        guard let detached = window.map({ ComparisonPages(browser: $0, documents: comparison.documents) }) else {
            fatalError("Missing test window")
        }
        precondition(detached.matches(chosen))
        window = nil
        precondition(!detached.matches(chosen), "A draft from a closed window must expire")
        print("PASS comparison document identity, eligibility, exact selection and browser changes")
    }
}
