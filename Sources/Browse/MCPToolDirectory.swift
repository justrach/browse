import Foundation

/// The server decides which tools are available. This directory supplies
/// the labels and order for browsing them in the sidebar.
struct MCPToolDirectory {
    struct Group: Identifiable {
        let title: String
        let symbol: String
        let summary: String
        let tools: [Tool]
        var id: String { title }
    }

    struct Tool: Identifiable {
        let id: String
        let title: String
        let detail: String

        init(_ id: String, _ title: String, _ detail: String) {
            self.id = id
            self.title = title
            self.detail = detail
        }
    }

    private static let directory = [
        Group(title: "Search and reading", symbol: "magnifyingglass", summary: "Find sources, read pages and collect links", tools: [
            Tool("search", "Search the web", "Find results and links with your search engine"),
            Tool("read", "Read a page", "Get the page’s text, title and address"),
            Tool("read_pages", "Read several pages", "Read up to 12 web addresses in parallel"),
            Tool("read_markdown", "Read as Markdown", "Keep headings, lists, links and code blocks"),
            Tool("links", "List links", "See where each link on the page leads"),
        ]),
        Group(title: "Tabs and navigation", symbol: "rectangle.on.rectangle", summary: "Open, switch and navigate pages", tools: [
            Tool("tabs", "List tabs", "See open tabs, the active tab and the agent’s pages"),
            Tool("open_tab", "Open a tab", "Open an address or search in a visible browser tab"),
            Tool("open", "Open a background page", "Load a page for the agent without opening a tab"),
            Tool("show", "Show a page", "Bring a tab forward or show a background page in a tab"),
            Tool("go", "Go to an address", "Load a new address in the current page"),
            Tool("back", "Go back", "Return to the previous page in the tab’s history"),
            Tool("forward", "Go forward", "Visit the next page after going back"),
            Tool("reload", "Reload a page", "Load the current address again"),
            Tool("close", "Close a page", "Close a browser tab or a background page"),
        ]),
        Group(title: "Page interaction", symbol: "cursorarrow.click", summary: "Click, scroll, press keys and take screenshots", tools: [
            Tool("snapshot", "Find page controls", "List visible buttons, links and fields with CSS selectors"),
            Tool("click", "Click an element", "Choose a page element by its CSS selector"),
            Tool("click_at", "Click at a point", "Click exact coordinates on a map, video or canvas"),
            Tool("hover", "Hover over an element", "Reveal menus or tooltips under the pointer"),
            Tool("scroll", "Scroll a page", "Move through a page or bring an element into view"),
            Tool("press_key", "Press a key", "Send a key or keyboard shortcut to the page"),
            Tool("wait_for", "Wait for content", "Wait for text or an element to appear or disappear"),
            Tool("screenshot", "Take a screenshot", "Capture a page, part of a page or the browser window"),
        ]),
        Group(title: "Forms", symbol: "list.clipboard", summary: "Inspect fields, enter values and submit forms", tools: [
            Tool("form_fields", "Inspect form fields", "Find labels, values, required fields and submit buttons"),
            Tool("type", "Type in a field", "Replace the text in one input field"),
            Tool("fill", "Fill in a form", "Set text, checkboxes and menu choices together"),
            Tool("drive", "Work through a form", "Use Jev to complete several steps with values you provide"),
            Tool("submit", "Submit a form", "Send the form that contains a chosen field"),
        ]),
        Group(title: "Developer tools", symbol: "chevron.left.forwardslash.chevron.right", summary: "Inspect requests, read logs and run scripts", tools: [
            Tool("page_info", "Inspect a page", "Check the URL, loading state, viewport and focus"),
            Tool("console_logs", "Read console logs", "Review recent messages, warnings and runtime errors"),
            Tool("network_requests", "Inspect network requests", "Check request URLs, response codes and timing"),
            Tool("run_js", "Run JavaScript", "Evaluate a script on the page and return its result"),
            Tool("theme", "Create a browser theme", "Save and apply custom colors for light and dark modes"),
        ]),
    ]

    static func groups(names: [String], matching query: String) -> [Group] {
        let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
        var available = Set(names)
        var result: [Group] = []
        func include(_ group: Group) {
            let tools = group.tools.filter { tool in
                guard available.remove(tool.id) != nil else { return false }
                if terms.isEmpty { return true }
                let text = "\(group.title) \(tool.id) \(tool.title) \(tool.detail)"
                return terms.allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
            }
            if !tools.isEmpty {
                result.append(Group(title: group.title, symbol: group.symbol, summary: group.summary, tools: tools))
            }
        }
        directory.forEach(include)
        if !available.isEmpty {
            let other = available.sorted().map { name in
                let words = name.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
                return Tool(name, words.prefix(1).uppercased() + words.dropFirst(), "Provided by Browse")
            }
            include(Group(title: "Other", symbol: "ellipsis.circle", summary: "Additional tools available in Browse", tools: other))
        }
        return result
    }
}
