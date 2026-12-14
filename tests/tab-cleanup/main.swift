import Foundation
import JavaScriptCore

@main struct Checks {
    static func checkPageSafety() {
        // Run the isolated-world script without opening a page or a browser profile.
        func check(_ setup: String, safe: Bool = false) {
            guard let js = JSContext() else { fatalError("Could not start JavaScriptCore") }
            js.exceptionHandler = { _, error in
                fatalError("Failed to run cleanup check for \(setup) \(error?.toString() ?? "")")
            }
            js.evaluateScript("""
                const window = {frames: [], __officeForms: {unsaved: () => false}};
                function element(localName) {
                    return {localName, tagName: localName.toUpperCase(), isContentEditable: false,
                            shadowRoot: null, hasAttribute: () => false, matches: () => false};
                }
                const body = element('body');
                const input = Object.assign(element('input'), {type: 'text', value: '', defaultValue: ''});
                const nodes = [element('html'), body, input];
                const document = {
                    designMode: 'off', readyState: 'complete', body, activeElement: body,
                    documentElement: nodes[0], getElementsByTagName: name => name === '*' ? nodes : []
                };
                \(setup)
                """)
            let result = js.evaluateScript(TabCleanup.pageSafeToClose)
            precondition(result?.isBoolean == true && result?.toBool() == safe, "Unexpected safety result for \(setup)")
        }
        check("", safe: true)
        check("input.value = 'draft'")
        check("input.defaultValue = 'deleted'")
        check("input.value = input.defaultValue = 'prefilled'")
        check("input.type = 'password'")
        check("input.type = 'file'")
        check("input.type = 'hidden'; input.value = 'token'", safe: true)
        check("input.type = 'checkbox'; input.checked = true; input.defaultChecked = false")
        check("input.type = 'radio'; input.checked = input.defaultChecked = true", safe: true)
        check("nodes.push(Object.assign(element('option'), {selected: true, defaultSelected: false}))")
        check("input.matches = selector => selector === ':-webkit-autofill'")
        check("input.hasAttribute = name => name === 'is'")
        check("nodes.push(element('custom-editor'))")
        check("body.shadowRoot = {}")
        check("body.isContentEditable = true")
        check("nodes.push(element('video'))")
        check("document.designMode = 'on'")
        check("document.activeElement = input")
        check("document.readyState = 'loading'")
        check("nodes.length = 25001")
        check("window.frames.push({})")
        check("delete window.__officeForms")
        check("window.__officeForms.unsaved = () => true")
    }

    static func main() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let week: TimeInterval = 7 * 86_400
        func page(_ address: String, age: TimeInterval = 0, keep: Bool = false, id: UUID = UUID()) -> TabCleanup.Page {
            guard let url = URL(string: address) else { fatalError("Invalid fixture URL") }
            return TabCleanup.Page(id: id, url: url, title: "Notes", touched: now.addingTimeInterval(-age), keep: keep)
        }
        func review(_ pages: [TabCleanup.Page]) -> [TabCleanup.Suggestion] {
            TabCleanup.suggestions(pages, now: now)
        }

        let address = "https://example.org/doc?a=1&b=2#top"
        let fresh = page(address)
        precondition(review([fresh, page("https://example.org/doc?b=2&a=1#top"),
                             page("https://example.org/doc?a=1&b=2#end"), page(address + "2")]).isEmpty)
        for url in ["file:///test", "about:blank", "browse://settings", "https://user:pass@example.org/", "https:/path"] {
            precondition(review([page(url), page(url, age: week)]).isEmpty, "Excluded URL entered review")
        }

        let oldest = page(address, age: week * 2)
        let newer = page(address, age: week)
        let protected = page(address, age: week * 3, keep: true)
        let copies = review([oldest, newer])
        precondition(copies.map(\.id) == [oldest.id] && copies.first?.duplicateOf == newer.id,
                     "Even when all copies are old, keep the most recent")
        let withProtected = review([oldest, protected, fresh])
        precondition(Set(withProtected.map(\.id)) == [oldest.id, fresh.id])
        precondition(withProtected.allSatisfy { $0.duplicateOf == protected.id })
        precondition(review([protected, page("https://example.org/new", age: week - 1)]).isEmpty)

        let idle = page("http://example.org/idle", age: week)
        let reviewed = review([idle, oldest, newer])
        precondition(reviewed.map(\.id) == [oldest.id, idle.id] && reviewed.last?.duplicateOf == nil)
        func approved(_ pages: [TabCleanup.Page]) -> [UUID] {
            TabCleanup.approved(reviewed, selected: [oldest.id, idle.id], current: review(pages)).map(\.id)
        }
        precondition(TabCleanup.approved(reviewed, selected: [], current: reviewed).isEmpty)
        precondition(TabCleanup.approved(reviewed, selected: [idle.id], current: reviewed).map(\.id) == [idle.id])
        precondition(approved([oldest, idle]) == [idle.id], "A duplicate becoming merely old needs a new review")
        precondition(approved([oldest, fresh]).isEmpty, "The retained copy changed")
        precondition(approved([newer, page(address, age: week * 2)]).isEmpty, "A new tab reused the address")
        precondition(approved([page("http://example.org/other", age: week, id: idle.id)]).isEmpty)
        precondition(approved([page(address, age: week * 3, id: oldest.id), newer]).isEmpty)
        var rebuilt = oldest
        let web = NSObject()
        rebuilt.view = ObjectIdentifier(web)
        precondition(approved([rebuilt, newer]).isEmpty, "The page was rebuilt during review")

        let many = review((0..<13).map { page("https://example.org/\($0)", age: week) })
        let ids = many.map(\.id)
        precondition(TabCleanup.approved(many, selected: Set(ids.prefix(12)), current: many).count == 12)
        precondition(TabCleanup.approved(many, selected: Set(ids), current: many).isEmpty,
                     "One batch must fit in Recently Closed")
        checkPageSafety()
        print("PASS tab cleanup matching, protected copies, age, revalidation, undo limit and page safety")
    }
}
