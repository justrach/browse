import Foundation

/// A review belongs to one space. Match the complete address, including
/// fragments and query order. Two routes in a web app may differ by one byte.
enum TabCleanup {
    static let unusedDays = 7
    // Browser.remember keeps the last twelve closed tabs for ⇧⌘T.
    static let limit = 12

    /// The form relay only sees ordinary edits in the main document.
    /// Autofill can bypass input events and custom elements can hide an
    /// editor inside a closed shadow tree. Keep uncertain pages, and send
    /// only a Boolean back from WebKit.
    static let pageSafeToClose = """
    (() => {
        if (document.readyState !== 'complete' || document.designMode === 'on' ||
            window.frames.length || window.__officeForms?.unsaved?.() !== false) return false;
        const elements = document.getElementsByTagName('*');
        if (elements.length > 25000) return false;
        for (const el of elements) {
            const tag = el.localName;
            if (el.shadowRoot || tag.includes('-') || el.hasAttribute('is') ||
                el.isContentEditable || el.hasAttribute('contenteditable') ||
                tag === 'audio' || tag === 'video' || tag === 'iframe' ||
                tag === 'object' || tag === 'embed') return false;
            if (tag === 'option' && el.selected !== el.defaultSelected) return false;
            if (tag !== 'input' && tag !== 'textarea' && tag !== 'select') continue;
            if (el.type === 'hidden') continue;
            if (el === document.activeElement || el.matches(':-webkit-autofill') ||
                el.type === 'password' || el.type === 'file') return false;
            if (el.type === 'checkbox' || el.type === 'radio') {
                if (el.checked !== el.defaultChecked || el.indeterminate) return false;
            } else if (tag !== 'select' && (el.value || el.defaultValue)) {
                return false;
            }
        }
        return true;
    })()
    """

    struct Page: Equatable {
        let id: UUID
        let url: URL
        let title: String
        let touched: Date
        var keep = false
        var view: ObjectIdentifier?
    }

    struct Suggestion: Identifiable, Equatable {
        let page: Page
        let duplicateOf: UUID?
        var id: UUID { page.id }
    }

    static func suggestions(_ pages: [Page], now: Date = Date()) -> [Suggestion] {
        let cutoff = now.addingTimeInterval(-Double(unusedDays) * 86_400)
        let groups = Dictionary(grouping: pages.filter {
            let url = $0.url
            return ["http", "https"].contains(url.scheme?.lowercased() ?? "")
                && url.host?.isEmpty == false && url.user == nil && url.password == nil
        }, by: { $0.url.absoluteString })
        var duplicates: [Suggestion] = []
        var unused: [Suggestion] = []
        for key in groups.keys.sorted() {
            guard let group = groups[key] else { continue }
            if group.count > 1 {
                // Always reserve one copy, even if every copy is old.
                let ordered = group.sorted { $0.touched > $1.touched }
                guard let keeper = ordered.first(where: \.keep) ?? ordered.first else { continue }
                for page in ordered where !page.keep && page.id != keeper.id {
                    duplicates.append(Suggestion(page: page, duplicateOf: keeper.id))
                }
            } else if let page = group.first, !page.keep, page.touched <= cutoff {
                unused.append(Suggestion(page: page, duplicateOf: nil))
            }
        }
        return duplicates + unused.sorted { $0.page.touched < $1.page.touched }
    }

    /// A changed page or a different reason for closing it needs a new review.
    static func approved(_ reviewed: [Suggestion], selected: Set<UUID>, current: [Suggestion]) -> [Suggestion] {
        guard selected.count <= limit else { return [] }
        let fresh = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        return reviewed.filter { selected.contains($0.id) && fresh[$0.id] == $0 }
    }
}
