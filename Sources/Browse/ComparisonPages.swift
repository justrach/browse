import Foundation
import WebKit

/// A prepared draft names specific documents in this window. Switching the
/// current tab must never change the pages that will go to the agent.
@MainActor
struct ComparisonPages {
    static func criteria(in text: String) -> String? {
        let words = text.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard words.first?.lowercased() == "/compare" else { return nil }
        return words.count == 1 ? "" : words[1].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    struct Document: Equatable {
        let url: URL
        let revision: UInt64

        @MainActor init?(_ tab: Tab) {
            guard AgentMention.eligible(tab), !tab.asleep, !tab.loading, tab.failure == nil, tab.held == nil,
                  let url = tab.address, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  url.host?.isEmpty == false, url.user == nil, url.password == nil,
                  !Tab.isAuthorization(url), !tab.hasSignInPage, tab.committed == url,
                  let web = tab.built, !web.isLoading, web.url == url else { return nil }
            self.url = url
            revision = tab.documentRevision
        }
    }

    weak var browser: Browser?
    var documents: [UUID: Document]

    func matches(_ tab: Tab) -> Bool {
        guard browser?.tab(withID: tab.id) === tab, let expected = documents[tab.id] else { return false }
        return Document(tab) == expected
    }

    func matches(_ tabs: [Tab]) -> Bool {
        guard documents.count >= 2, tabs.count == documents.count,
              Set(tabs.map(\.id)).count == documents.count else { return false }
        return tabs.allSatisfy { matches($0) }
    }
}
