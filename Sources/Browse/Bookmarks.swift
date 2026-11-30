import AppKit
import SwiftUI

// Bookmarks: folders and sites, kept in a small file.
//
// Shown as the app's own kind of list rather than a system menu, on purpose:
// a menu can't be dragged into, and can't be asked a second thing by
// right-clicking it. A folder you actually keep things in wants both.

struct Bookmark: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var title: String
    /// Nil for a folder.
    var url: String?
    var children: [Bookmark]?

    var isFolder: Bool { url == nil }

    var host: String? {
        url.flatMap { URL(string: $0)?.host()?.lowercased() }
    }

    static func site(_ title: String, _ url: URL) -> Bookmark {
        Bookmark(title: title.isEmpty ? Address.pretty(url) : title, url: url.absoluteString, children: nil)
    }

    static func folder(_ title: String, _ children: [Bookmark]) -> Bookmark {
        Bookmark(title: title, url: nil, children: children)
    }
}

struct BookmarkMatch: Identifiable {
    let id: Bookmark.ID
    let bookmark: Bookmark
    let folderPath: String
}

@MainActor
final class Bookmarks: ObservableObject {
    @Published private(set) var roots: [Bookmark] = [] {
        didSet { invalidateIndex() }
    }

    private struct IndexedBookmark: Sendable {
        let url: URL
        let rawLow: String
        let pretty: String
        let prettyLow: String
        let hostLow: String
        let bareDomain: Bool
        let title: String
        let titleLow: String
    }

    private var indexedCache: [IndexedBookmark]?
    private var urlSetCache: Set<String>?
    private var indexGeneration: UInt64 = 0

    private func invalidateIndex() {
        indexedCache = nil
        urlSetCache = nil
        indexGeneration &+= 1
    }

    nonisolated private static func buildIndex(_ nodes: [Bookmark]) -> (items: [IndexedBookmark], urls: Set<String>) {
        var items: [IndexedBookmark] = []
        var urls = Set<String>()
        func walk(_ nodes: [Bookmark]) {
            for node in nodes {
                if node.isFolder {
                    walk(node.children ?? [])
                    continue
                }
                guard let raw = node.url, urls.insert(raw).inserted,
                      let url = URL(string: raw) else { continue }
                let pretty = Address.pretty(url)
                let prettyLow = pretty.lowercased()
                let hostEnd = prettyLow.firstIndex(of: "/") ?? prettyLow.endIndex
                let hostLow = String(prettyLow[..<hostEnd])
                items.append(IndexedBookmark(
                    url: url,
                    rawLow: raw.lowercased(),
                    pretty: pretty,
                    prettyLow: prettyLow,
                    hostLow: hostLow,
                    bareDomain: hostEnd == prettyLow.endIndex,
                    title: node.title,
                    titleLow: node.title.lowercased()
                ))
            }
        }
        walk(nodes)
        return (items, urls)
    }

    private func ensureIndex() -> (items: [IndexedBookmark], urls: Set<String>) {
        if let items = indexedCache, let urls = urlSetCache { return (items, urls) }
        let built = Bookmarks.buildIndex(roots)
        indexedCache = built.items
        urlSetCache = built.urls
        return built
    }

    func warmIndex() {
        guard indexedCache == nil, !roots.isEmpty else { return }
        let snapshot = roots
        let gen = indexGeneration
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let built = Bookmarks.buildIndex(snapshot)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.indexGeneration == gen, self.indexedCache == nil else { return }
                    self.indexedCache = built.items
                    self.urlSetCache = built.urls
                }
            }
        }
    }

    init() {
        load()
        warmIndex()
    }

    var isEmpty: Bool { roots.isEmpty }

    /// How many sites, folders included.
    var count: Int { Bookmarks.count(roots) }

    nonisolated static func count(_ nodes: [Bookmark]) -> Int {
        nodes.reduce(0) { $0 + ($1.isFolder ? count($1.children ?? []) : 1) }
    }

    /// Every site in the list, in order, folders opened.
    nonisolated static func urls(_ nodes: [Bookmark]) -> [URL] {
        nodes.flatMap { node -> [URL] in
            if node.isFolder { return urls(node.children ?? []) }
            return node.url.flatMap(URL.init(string:)).map { [$0] } ?? []
        }
    }

    /// Every folder in the tree, each with how deep it sits — for "move to
    /// folder" lists, where a folder three deep should look like it.
    static func folders(_ nodes: [Bookmark], depth: Int = 0) -> [(node: Bookmark, depth: Int)] {
        nodes.flatMap { node -> [(Bookmark, Int)] in
            guard node.isFolder else { return [] }
            return [(node, depth)] + folders(node.children ?? [], depth: depth + 1)
        }
    }

    // MARK: - changing

    /// The page, at the end of the list. Nothing is asked: the title is the
    /// page's, and filing it into a folder is a drag or a right-click away.
    func add(_ url: URL, title: String) {
        guard !contains(url) else { return }
        roots.append(.site(title, url))
        save()
    }

    func contains(_ url: URL) -> Bool {
        ensureIndex().urls.contains(url.absoluteString)
    }

    private static func utf8Contains(_ haystack: String, needle: [UInt8]) -> Bool {
        guard !needle.isEmpty else { return true }
        if let found = haystack.utf8.withContiguousStorageIfAvailable({ buf -> Bool? in
            let n = needle.count
            guard buf.count >= n else { return false }
            let first = needle[0]
            let limit = buf.count - n
            var i = 0
            while i <= limit {
                if buf[i] == first {
                    var j = 1
                    while j < n && buf[i + j] == needle[j] { j += 1 }
                    if j == n { return true }
                }
                i += 1
            }
            return false
        }), let found {
            return found
        }
        return haystack.contains(String(decoding: needle, as: UTF8.self))
    }

    private static func utf8HasPrefix(_ haystack: String, needle: [UInt8]) -> Bool {
        if let found = haystack.utf8.withContiguousStorageIfAvailable({ buf -> Bool? in
            guard buf.count >= needle.count else { return false }
            for i in 0..<needle.count where buf[i] != needle[i] { return false }
            return true
        }), let found {
            return found
        }
        return haystack.hasPrefix(String(decoding: needle, as: UTF8.self))
    }

    private static func utf8ExactHostLabel(_ host: String, needle: [UInt8]) -> Bool {
        if let found = host.utf8.withContiguousStorageIfAvailable({ buf -> Bool? in
            guard buf.count > needle.count, buf[needle.count] == 0x2E else { return false }
            for i in 0..<needle.count where buf[i] != needle[i] { return false }
            return true
        }), let found {
            return found
        }
        return false
    }

    /// Top saved bookmarks matching what's typed in the omnibox (`⌘L` / `⌘T`),
    /// scanned over a pre-parsed flat index with O(N) top-K selection and
    /// zero-Unicode-normalization ASCII UTF-8 byte matching.
    func suggestions(for typed: String, limit: Int = 2) -> [Suggestion] {
        let needle = typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty, limit > 0 else { return [] }
        let items = ensureIndex().items
        let needleBytes = Array(needle.utf8)
        let ascii = needleBytes.allSatisfy { $0 >= 0x20 && $0 < 0x7F }
        let multi = needle.count >= 2
        var best: [(item: IndexedBookmark, score: Int)] = []
        best.reserveCapacity(limit + 1)

        for item in items {
            let score: Int
            if ascii ? Bookmarks.utf8HasPrefix(item.hostLow, needle: needleBytes) : item.hostLow.hasPrefix(needle) {
                let exactLabel = ascii
                    ? Bookmarks.utf8ExactHostLabel(item.hostLow, needle: needleBytes)
                    : (item.hostLow.count > needle.count && item.hostLow[item.hostLow.index(item.hostLow.startIndex, offsetBy: needle.count)] == ".")
                score = (exactLabel ? 140 : 110) + (item.bareDomain ? 15 : 0)
            } else if multi, ascii ? Bookmarks.utf8HasPrefix(item.titleLow, needle: needleBytes) : item.titleLow.hasPrefix(needle) {
                score = 95
            } else if multi, ascii ? Bookmarks.utf8Contains(item.titleLow, needle: needleBytes) : item.titleLow.contains(needle) {
                score = 70
            } else if multi, ascii
                ? (Bookmarks.utf8Contains(item.prettyLow, needle: needleBytes) || Bookmarks.utf8Contains(item.rawLow, needle: needleBytes))
                : (item.prettyLow.contains(needle) || item.rawLow.contains(needle)) {
                score = 50
            } else {
                continue
            }
            if best.count == limit, let tail = best.last, score <= tail.score { continue }
            let idx = best.firstIndex { score > $0.score } ?? best.endIndex
            best.insert((item, score), at: idx)
            if best.count > limit { best.removeLast() }
        }
        return best.map { Suggestion(key: $0.item.pretty, title: $0.item.title, url: $0.item.url, kind: .bookmark) }
    }

    /// Flat search across all saved bookmarks with folder breadcrumb paths
    /// for BookmarksPanel and BookmarksDropdown filtering.
    func search(_ query: String) -> [BookmarkMatch] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return [] }
        var out: [BookmarkMatch] = []
        func walk(_ nodes: [Bookmark], path: [String]) {
            for node in nodes {
                if node.isFolder {
                    walk(node.children ?? [], path: path + [node.title])
                    continue
                }
                let raw = node.url ?? ""
                let pretty = URL(string: raw).map(Address.pretty) ?? raw
                if node.title.localizedCaseInsensitiveContains(needle)
                    || pretty.localizedCaseInsensitiveContains(needle)
                    || raw.localizedCaseInsensitiveContains(needle) {
                    out.append(BookmarkMatch(id: node.id, bookmark: node, folderPath: path.joined(separator: " / ")))
                }
            }
        }
        walk(roots, path: [])
        return out
    }

    func remove(_ id: Bookmark.ID) {
        roots = Bookmarks.prune(id, from: roots)
        save()
    }

    private static func prune(_ id: Bookmark.ID, from nodes: [Bookmark]) -> [Bookmark] {
        nodes.compactMap { node in
            if node.id == id { return nil }
            var copy = node
            if let kids = node.children { copy.children = prune(id, from: kids) }
            return copy
        }
    }

    /// Takes a bookmark or a whole folder out of wherever it currently sits
    /// and puts it at the end of another folder's children — or back at the
    /// top level when `folderID` is nil. Moving a folder into its own
    /// children is refused rather than allowed to erase it by looping it
    /// inside itself; moving it onto itself is simply nothing to do.
    func move(_ id: Bookmark.ID, into folderID: Bookmark.ID?) {
        guard id != folderID else { return }
        var working = roots
        guard let node = Bookmarks.detach(id, from: &working) else { return }
        if let folderID {
            guard !Bookmarks.holds(folderID, node) else { return }
            guard Bookmarks.insert(node, into: folderID, nodes: &working) else { return }
        } else {
            working.append(node)
        }
        roots = working
        save()
    }

    private static func detach(_ id: Bookmark.ID, from nodes: inout [Bookmark]) -> Bookmark? {
        for i in nodes.indices {
            if nodes[i].id == id { return nodes.remove(at: i) }
            guard nodes[i].children != nil else { continue }
            var kids = nodes[i].children!
            if let found = detach(id, from: &kids) {
                nodes[i].children = kids
                return found
            }
        }
        return nil
    }

    @discardableResult
    private static func insert(_ node: Bookmark, into id: Bookmark.ID, nodes: inout [Bookmark]) -> Bool {
        for i in nodes.indices {
            if nodes[i].id == id, nodes[i].isFolder {
                nodes[i].children = (nodes[i].children ?? []) + [node]
                return true
            }
            guard nodes[i].children != nil else { continue }
            var kids = nodes[i].children!
            if insert(node, into: id, nodes: &kids) {
                nodes[i].children = kids
                return true
            }
        }
        return false
    }

    /// `id` is `node` itself, or somewhere inside it — also used by the
    /// outline to keep a folder out of its own "move to" list.
    fileprivate static func holds(_ id: Bookmark.ID, _ node: Bookmark) -> Bool {
        node.id == id || (node.children ?? []).contains { holds(id, $0) }
    }

    /// Another browser's, kept apart in a folder of that browser's name
    /// unless there was nothing here yet. Bringing them in again adds only
    /// what is new — a page already in the same place is left as it is, a
    /// folder of the same name is gone into — and never takes away what
    /// you have added or moved since. Returns how many pages came in, and
    /// how many were already here.
    @discardableResult
    func take(_ nodes: [Bookmark], from name: String) -> (added: Int, already: Int) {
        guard !nodes.isEmpty else { return (0, 0) }
        var added = 0, already = 0
        if roots.isEmpty {
            roots = nodes
            added = Bookmarks.count(nodes)
            Store.settings.set(name, forKey: Bookmarks.topKey)
        } else if intoTop(nodes, from: name) {
            Bookmarks.merge(nodes, into: &roots, added: &added, already: &already)
        } else {
            var kids = roots.first { $0.isFolder && $0.title == name }?.children ?? []
            Bookmarks.merge(nodes, into: &kids, added: &added, already: &already)
            if let at = roots.firstIndex(where: { $0.isFolder && $0.title == name }) {
                roots[at].children = kids
            } else {
                roots.append(.folder(name, kids))
            }
        }
        save()
        return (added, already)
    }

    /// Which browser filled the empty top level, the first time.
    private static let topKey = "bookmarks.top"

    /// Whether this browser's bookmarks belong at the top level: it filled
    /// it the first time — or, from before that was noted, most of its
    /// pages are already there.
    private func intoTop(_ nodes: [Bookmark], from name: String) -> Bool {
        if let top = Store.settings.string(forKey: Bookmarks.topKey) { return top == name }
        let theirs = Bookmarks.urls(nodes).map(\.absoluteString)
        guard !theirs.isEmpty else { return false }
        let ours = Set(Bookmarks.urls(roots).map(\.absoluteString))
        let shared = theirs.filter { ours.contains($0) }.count
        guard shared * 2 >= theirs.count else { return false }
        Store.settings.set(name, forKey: Bookmarks.topKey)
        return true
    }

    /// `incoming` into `nodes`, level by level: a folder into the folder of
    /// the same name, a page only if the same address isn't already at
    /// that level.
    private static func merge(_ incoming: [Bookmark], into nodes: inout [Bookmark], added: inout Int, already: inout Int) {
        for node in incoming {
            if node.isFolder {
                if let at = nodes.firstIndex(where: { $0.isFolder && $0.title == node.title }) {
                    var kids = nodes[at].children ?? []
                    merge(node.children ?? [], into: &kids, added: &added, already: &already)
                    nodes[at].children = kids
                } else {
                    nodes.append(node)
                    added += count([node])
                }
            } else if nodes.contains(where: { !$0.isFolder && $0.url == node.url }) {
                already += 1
            } else {
                nodes.append(node)
                added += 1
            }
        }
    }

    // MARK: - the file

    private static var file: URL { Store.file("bookmarks.json") }

    // MARK: - for extensions

    /// A page or a folder filed under `parent`, or at the top level for nil
    /// or a folder that isn't there. What chrome.bookmarks.create does.
    @discardableResult
    func insert(_ node: Bookmark, into parent: Bookmark.ID?) -> Bookmark {
        if let parent {
            var nodes = roots
            if Bookmarks.insert(node, into: parent, nodes: &nodes) {
                roots = nodes
                save()
                return node
            }
        }
        roots.append(node)
        save()
        return node
    }

    /// A folder of your own, its name asked for as a rename's is: inside
    /// `parent`, or at the top level for nil. An empty name makes none.
    func askNewFolder(in parent: Bookmark.ID?, made: @escaping (Bookmark.ID) -> Void = { _ in }) {
        Ask.name("New Folder", placeholder: "Folder name", confirm: "Make") { name in
            made(self.insert(.folder(name, []), into: parent).id)
        }
    }

    /// A folder with bookmarks in it asks first: they all go with it, and
    /// there is no taking it back. Anything else goes at once.
    func askRemove(_ node: Bookmark) {
        guard node.isFolder, let kids = node.children, !kids.isEmpty else { return remove(node.id) }
        let count = Bookmarks.count(kids)
        let detail = switch count {
        case 0: "The empty folders in it go too."
        case 1: "The bookmark in it goes too."
        default: "The \(count) bookmarks in it go too."
        }
        Ask.sure("Remove \u{201C}\(node.title)\u{201D}?", detail: detail, confirm: "Remove") {
            self.remove(node.id)
        }
    }

    /// A new title or address for one that is kept. chrome.bookmarks.update,
    /// and Rename… in the list's right-click menu.
    func update(_ id: Bookmark.ID, title: String?, url: String?) {
        func walk(_ nodes: inout [Bookmark]) -> Bool {
            for i in nodes.indices {
                if nodes[i].id == id {
                    if let title { nodes[i].title = title }
                    if let url, !nodes[i].isFolder { nodes[i].url = url }
                    return true
                }
                guard var kids = nodes[i].children else { continue }
                if walk(&kids) {
                    nodes[i].children = kids
                    return true
                }
            }
            return false
        }
        var nodes = roots
        if walk(&nodes) {
            roots = nodes
            save()
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: Bookmarks.file) else { return }
        guard let list = try? JSONDecoder().decode([Bookmark].self, from: data) else {
            Store.quarantine(Bookmarks.file)
            return
        }
        roots = list
    }

    /// The tree as sync put it together from every Mac's (see Sync.swift).
    func adopt(_ nodes: [Bookmark]) {
        guard nodes != roots else { return }
        roots = nodes
        save()
    }

    private func save() {
        Sync.shared.nudge()
        ICloudSync.shared.bookmarksChanged()
        let snapshot = roots
        // One after another, the newest last (see Disk).
        Disk.write(Bookmarks.file) { try? JSONEncoder().encode(snapshot) }
    }
}

// MARK: - the tree, drawn

/// The list itself: folders that open in place rather than to the side, each
/// row draggable into another folder or back out to the top, each row good
/// for a right-click too. Used both in the small dropdown off the button and
/// in the full manager — the interaction is the same size either way.
struct BookmarkOutline: View {
    @ObservedObject var bookmarks: Bookmarks
    let open: (URL) -> Void
    let openInNewTab: (URL) -> Void

    @State private var expanded: Set<Bookmark.ID> = []
    @State private var dragging: Bookmark.ID?
    @State private var overRoot = false

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            rows(bookmarks.roots, depth: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(overRoot ? Palette.wash : .clear)
        .onDrop(of: [.text], isTargeted: $overRoot) { providers in drop(providers, into: nil) }
    }

    @ViewBuilder
    private func rows(_ nodes: [Bookmark], depth: Int) -> some View {
        ForEach(nodes) { node in
            Row(
                node: node,
                depth: depth,
                // An extension can write an address that does not parse,
                // and the menu below already unwraps this the same way.
                open: node.isFolder ? nil : { if let text = node.url, let url = URL(string: text) { open(url) } },
                isOpen: expanded.contains(node.id),
                dragging: dragging == node.id,
                toggle: node.isFolder ? { toggle(node.id) } : nil,
                moveTargets: Bookmarks.folders(bookmarks.roots).filter { !Bookmarks.holds($0.node.id, node) },
                moveTo: { bookmarks.move(node.id, into: $0) },
                rename: { rename(node) },
                newFolder: node.isFolder ? {
                    bookmarks.askNewFolder(in: node.id) { _ in expanded.insert(node.id) }
                } : nil,
                remove: { bookmarks.askRemove(node) }
            )
            .overlay {
                if let url = node.url.flatMap(URL.init(string:)) {
                    MiddleClick { openInNewTab(url) }
                }
            }
            .onDrag {
                dragging = node.id
                return NSItemProvider(object: node.id.uuidString as NSString)
            }
            .modifier(DropOnto(active: node.isFolder) { providers in drop(providers, into: node.id) })

            if node.isFolder, expanded.contains(node.id) {
                if let kids = node.children, !kids.isEmpty {
                    // Type-erased: a view that calls itself can't let Swift
                    // infer its own opaque return type from its own body.
                    AnyView(rows(kids, depth: depth + 1))
                } else {
                    Text("Empty")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.faint)
                        .padding(.leading, indent(depth + 1) + 26)
                        .padding(.vertical, 5)
                }
            }
        }
    }

    private func toggle(_ id: Bookmark.ID) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
    }

    /// A name of your own for a bookmark or a folder, asked for the way a
    /// space's is: the page's title is what a bookmark starts with, and a
    /// folder brought in from another browser is called after it. The name
    /// it has arrives in the field; an empty one changes nothing.
    private func rename(_ node: Bookmark) {
        Ask.name(node.isFolder ? "Rename Folder" : "Rename Bookmark", placeholder: node.title, initial: node.title, confirm: "Rename") {
            bookmarks.update(node.id, title: $0, url: nil)
        }
    }

    private func drop(_ providers: [NSItemProvider], into folderID: Bookmark.ID?) -> Bool {
        guard let provider = providers.first(where: { $0.canLoadObject(ofClass: String.self) }) else { return false }
        _ = provider.loadObject(ofClass: String.self) { text, _ in
            guard let text, let id = UUID(uuidString: text) else { return }
            DispatchQueue.main.async {
                self.bookmarks.move(id, into: folderID)
                self.dragging = nil
            }
        }
        return true
    }

    private func indent(_ depth: Int) -> CGFloat { CGFloat(depth) * 18 }

    /// Lets a row's own onDrop only run for folders — a bookmark isn't a
    /// place to file something else into — while every row still fires the
    /// same one onDrag above.
    private struct DropOnto: ViewModifier {
        let active: Bool
        let action: ([NSItemProvider]) -> Bool
        @State private var targeted = false

        func body(content: Content) -> some View {
            if active {
                content
                    .background(targeted ? Palette.hover : .clear)
                    .onDrop(of: [.text], isTargeted: $targeted, perform: action)
            } else {
                content
            }
        }
    }

    private struct Row: View {
        let node: Bookmark
        let depth: Int
        /// Nil for a folder — folders open in place, not out to a page.
        let open: (() -> Void)?
        let isOpen: Bool
        let dragging: Bool
        let toggle: (() -> Void)?
        let moveTargets: [(node: Bookmark, depth: Int)]
        let moveTo: (Bookmark.ID?) -> Void
        let rename: () -> Void
        /// A folder in this one: only on a folder.
        let newFolder: (() -> Void)?
        let remove: () -> Void

        @State private var hovering = false

        var body: some View {
            HStack(spacing: 8) {
                if node.isFolder {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Palette.faint)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .frame(width: 10)
                    Mark(icon: nil, letter: "", size: 15)
                        .overlay(
                            Image(systemName: "folder.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(Palette.muted)
                        )
                } else {
                    Spacer().frame(width: 10)
                    Mark(icon: Favicons.shared.cached(node.host ?? ""), letter: String((node.host ?? "•").prefix(1)).uppercased(), size: 15)
                }
                Text(node.title)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if node.isFolder, let kids = node.children, !kids.isEmpty {
                    Text("\(Bookmarks.count(kids))")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.faint)
                }
            }
            .padding(.leading, CGFloat(depth) * 18 + 10)
            .padding(.trailing, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovering ? Palette.wash : .clear))
            .contentShape(Rectangle())
            .opacity(dragging ? 0.35 : 1)
            .onTapGesture { open?() ?? toggle?() }
            .onHover { hovering = $0 }
            .contextMenu {
                if let open {
                    Button("Open", action: open)
                    Divider()
                }
                Button("Rename…", action: rename)
                if let newFolder {
                    Button("New Folder Inside…", action: newFolder)
                }
                Menu("Move to") {
                    Button("Top Level", action: { moveTo(nil) })
                    if !moveTargets.isEmpty {
                        Divider()
                        ForEach(moveTargets, id: \.node.id) { target in
                            Button(String(repeating: "   ", count: target.depth) + target.node.title) {
                                moveTo(target.node.id)
                            }
                        }
                    }
                }
                Divider()
                Button("Remove", role: .destructive, action: remove)
            }
            .animation(Motion.quick, value: hovering)
            .animation(Motion.quick, value: dragging)
        }
    }
}

/// The button's dropdown: the tree, and the two things that aren't in it.
struct BookmarksDropdown: View {
    @ObservedObject var browser: Browser
    @ObservedObject var bookmarks: Bookmarks
    @State private var query = ""

    var body: some View {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = needle.isEmpty ? [] : bookmarks.search(needle)

        VStack(alignment: .leading, spacing: 0) {
            if bookmarks.count > 8 {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Palette.muted)
                    TextField("Search bookmarks", text: $query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.ink)
                    if !query.isEmpty {
                        Button { query = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 10.5))
                                .foregroundStyle(Palette.faint)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Palette.wash, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .padding(8)
                Divider().overlay(Palette.hairline)
            }

            if bookmarks.isEmpty {
                Text("No bookmarks yet")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Palette.muted)
                    .padding(14)
            } else if !needle.isEmpty {
                if matches.isEmpty {
                    Text("No matching bookmarks")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Palette.muted)
                        .padding(14)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 1) {
                            ForEach(matches) { match in
                                SearchRow(match: match, showPath: true) {
                                    if let text = match.bookmark.url, let url = URL(string: text) {
                                        browser.pickBookmark(url)
                                    }
                                } openInNewTab: {
                                    if let text = match.bookmark.url, let url = URL(string: text) {
                                        browser.pickBookmark(url, inNewTab: true)
                                    }
                                } rename: {
                                    Ask.name("Rename Bookmark", placeholder: match.bookmark.title, initial: match.bookmark.title, confirm: "Rename") {
                                        bookmarks.update(match.bookmark.id, title: $0, url: nil)
                                    }
                                } remove: {
                                    bookmarks.askRemove(match.bookmark)
                                }
                            }
                        }
                        .padding(6)
                    }
                    .frame(maxHeight: 340)
                }
            } else {
                ScrollView {
                    BookmarkOutline(bookmarks: bookmarks) { url in
                        browser.pickBookmark(url)
                    } openInNewTab: { url in
                        browser.pickBookmark(url, inNewTab: true)
                    }
                    .padding(6)
                }
                .frame(maxHeight: 360)
            }
            Divider().overlay(Palette.hairline)
            VStack(spacing: 1) {
                Foot("bookmark", "Add This Page") { browser.bookmarkCurrent() }
                Foot(nil, "Manage Bookmarks…") { browser.bookmarking = true }
            }
            .padding(6)
        }
        .frame(width: 280)
        .background(Palette.ground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1))
    }

    private struct Foot: View {
        let symbol: String?
        let title: String
        let act: () -> Void
        @State private var hovering = false

        init(_ symbol: String?, _ title: String, act: @escaping () -> Void) {
            self.symbol = symbol
            self.title = title
            self.act = act
        }

        var body: some View {
            HStack(spacing: 8) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(Palette.muted).frame(width: 14)
                } else {
                    Spacer().frame(width: 14)
                }
                Text(title).font(.system(size: 12.5)).foregroundStyle(Palette.ink)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovering ? Palette.wash : .clear))
            .contentShape(Rectangle())
            .onTapGesture(perform: act)
            .onHover { hovering = $0 }
        }
    }
}

/// Flat row used when searching bookmarks in `BookmarksPanel` / `BookmarksDropdown`.
private struct SearchRow: View {
    let match: BookmarkMatch
    let showPath: Bool
    let open: () -> Void
    let openInNewTab: () -> Void
    let rename: () -> Void
    let remove: () -> Void
    @State private var hovering = false

    var body: some View {
        let host = match.bookmark.host ?? ""
        let subtitle: String = {
            let cleanHost = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            if showPath && !match.folderPath.isEmpty {
                return cleanHost.isEmpty ? match.folderPath : "\(cleanHost) · \(match.folderPath)"
            }
            return cleanHost
        }()

        HStack(spacing: 8) {
            Mark(icon: Favicons.shared.cached(host), letter: String(host.replacingOccurrences(of: "www.", with: "").prefix(1)).uppercased(), size: 15)
            VStack(alignment: .leading, spacing: 1) {
                Text(match.bookmark.title)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovering ? Palette.wash : .clear))
        .contentShape(Rectangle())
        .overlay { MiddleClick(act: openInNewTab) }
        .onTapGesture(perform: open)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Open", action: open)
            Button("Open in New Tab", action: openInNewTab)
            Divider()
            Button("Rename…", action: rename)
            Button("Remove", role: .destructive, action: remove)
        }
        .animation(Motion.quick, value: hovering)
    }
}

/// The full list, for taking things out of it or bringing more in.
struct BookmarksPanel: View {
    @ObservedObject var browser: Browser
    @ObservedObject var bookmarks: Bookmarks
    @FocusState private var hunting: Bool

    var body: some View {
        let needle = browser.bookmarksHunt.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = needle.isEmpty ? [] : bookmarks.search(needle)

        Plate("Bookmarks", width: 600, close: { browser.bookmarking = false }) {
            VStack(alignment: .leading, spacing: 14) {
                if !bookmarks.isEmpty {
                    Hunt(text: $browser.bookmarksHunt, prompt: "Search bookmarks", focus: $hunting)
                }

                if bookmarks.isEmpty {
                    Card { Nothing("Nothing kept yet. Add this page with ⇧⌘B, or bring yours in below.") }
                } else if !needle.isEmpty {
                    if matches.isEmpty {
                        Card { Nothing("Nothing matches.") }
                    } else {
                        ScrollView(showsIndicators: false) {
                            Card {
                                VStack(alignment: .leading, spacing: 1) {
                                    ForEach(matches) { match in
                                        SearchRow(match: match, showPath: true) {
                                            if let text = match.bookmark.url, let url = URL(string: text) {
                                                browser.pickBookmark(url)
                                            }
                                        } openInNewTab: {
                                            if let text = match.bookmark.url, let url = URL(string: text) {
                                                browser.pickBookmark(url, inNewTab: true)
                                            }
                                        } rename: {
                                            Ask.name("Rename Bookmark", placeholder: match.bookmark.title, initial: match.bookmark.title, confirm: "Rename") {
                                                bookmarks.update(match.bookmark.id, title: $0, url: nil)
                                            }
                                        } remove: {
                                            bookmarks.askRemove(match.bookmark)
                                        }
                                    }
                                }
                                .padding(.horizontal, 6)
                                .padding(.vertical, 6)
                            }
                            .padding(.bottom, 2)
                        }
                        .frame(maxHeight: 400)
                    }
                } else {
                    ScrollView(showsIndicators: false) {
                        Card {
                            BookmarkOutline(bookmarks: bookmarks) { url in
                                browser.pickBookmark(url)
                            } openInNewTab: { url in
                                browser.pickBookmark(url, inNewTab: true)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 6)
                        }
                        .padding(.bottom, 2)
                    }
                    .frame(maxHeight: 400)
                }
            }
        } foot: {
            HStack(spacing: 8) {
                Pill("From another browser…") {
                    browser.bookmarking = false
                    browser.bringingIn = ""
                }
                Pill("Safari or a file…") { browser.importExport() }
                Spacer()
                Pill("New Folder…") { bookmarks.askNewFolder(in: nil) }
                Text(bookmarks.count == 1 ? "1 bookmark" : "\(bookmarks.count) bookmarks")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.muted)
            }
        }
        .onAppear {
            if !bookmarks.isEmpty { hunting = true }
        }
    }
}

/// The bookmarks in the menu bar's Bookmarks menu, made by AppKit rather
/// than SwiftUI. SwiftUI makes a menu bar's items all at once, folders
/// and all, before the app has finished launching: 1,500 bookmarks, as a
/// Chrome import brings, held the window back by 230 ms at every launch.
/// Here the top of the list is made as the menu opens, and a folder's
/// items as that folder opens.
///
/// SwiftUI keeps its own two items, and its own delegate, which lays the
/// menu out afresh each time it opens — anything added beside them was
/// gone by then. So its delegate is wrapped: SwiftUI does its update,
/// then the bookmarks go in after it. SwiftUI puts its delegate back on
/// every update, so the wrapping is put back too (see `start`).
@MainActor
final class BookmarkMenu: NSObject, NSMenuDelegate {
    static let shared = BookmarkMenu()

    private weak var browser: Browser?
    private var watch: [Any] = []
    private let relay = Relay()
    /// What each folder's submenu holds, until it opens.
    private var folders: [ObjectIdentifier: [Bookmark]] = [:]
    /// The items put in here, among SwiftUI's own.
    fileprivate static let mark = 0x5EAC

    func start(for browser: Browser) {
        guard self.browser == nil else { return }
        self.browser = browser
        relay.after = { [weak self] menu in self?.fill(menu) }
        // SwiftUI puts its own delegate back whenever it updates the menu
        // bar, which is whenever anything in the window changes. So: after
        // each event, and as the menu bar starts to be used, before any of
        // its menus opens.
        let centre = NotificationCenter.default
        watch = [
            centre.addObserver(forName: NSApplication.didUpdateNotification, object: nil, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.wrap() }
            },
            centre.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { [weak self] note in
                MainActor.assumeIsolated {
                    guard (note.object as? NSMenu) === NSApp.mainMenu else { return }
                    self?.wrap()
                }
            },
        ]
        wrap()
    }

    private func wrap() {
        guard let menu = NSApp.mainMenu?.items.first(where: { $0.title == "Bookmarks" })?.submenu,
              menu.delegate !== relay
        else { return }
        relay.inner = menu.delegate
        menu.delegate = relay
    }

    /// How many items this has put in the menu, for the bench.
    var count: Int {
        NSApp.mainMenu?.items.first(where: { $0.title == "Bookmarks" })?.submenu?.items.filter { $0.tag == Self.mark }.count ?? 0
    }

    /// The top of the list, after SwiftUI's items, in place of any left
    /// from the last time.
    private func fill(_ menu: NSMenu) {
        for item in menu.items where item.tag == Self.mark { menu.removeItem(item) }
        folders = [:]
        guard let roots = browser?.bookmarks.roots, !roots.isEmpty else { return }
        let line = NSMenuItem.separator()
        line.tag = Self.mark
        menu.addItem(line)
        for item in items(for: roots) { menu.addItem(item) }
    }

    /// A folder of the bookmarks bar, opened as a menu at the pointer: the
    /// same items as the menu bar's, folders opening as they are reached.
    func popUp(_ folder: Bookmark) {
        popUp(folder.children ?? [], title: folder.title)
    }

    func popUp(_ nodes: [Bookmark], title: String) {
        let menu = NSMenu(title: title)
        let made = items(for: nodes)
        if made.isEmpty {
            let empty = NSMenuItem(title: "Empty", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            for item in made { menu.addItem(item) }
            appendOpenAllIfAppropriate(for: nodes, title: title, to: menu)
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    private func items(for nodes: [Bookmark]) -> [NSMenuItem] {
        nodes.compactMap { node in
            let item: NSMenuItem
            if node.isFolder {
                item = NSMenuItem(title: node.title, action: nil, keyEquivalent: "")
                let sub = NSMenu(title: node.title)
                sub.delegate = self
                folders[ObjectIdentifier(sub)] = node.children ?? []
                item.submenu = sub
            } else if let text = node.url, let url = URL(string: text) {
                item = NSMenuItem(title: node.title, action: #selector(open(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = url
                if let host = url.host()?.lowercased(),
                   let cached = Favicons.shared.cached(host),
                   let icon = cached.copy() as? NSImage {
                    icon.size = NSSize(width: 16, height: 16)
                    item.image = icon
                }
            } else {
                return nil
            }
            item.tag = Self.mark
            return item
        }
    }

    /// A folder, opening.
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard let kids = folders[ObjectIdentifier(menu)] else { return }
        menu.removeAllItems()
        let made = items(for: kids)
        if made.isEmpty {
            let empty = NSMenuItem(title: "Empty", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
        } else {
            for item in made { menu.addItem(item) }
            appendOpenAllIfAppropriate(for: kids, title: menu.title, to: menu)
        }
    }

    private func appendOpenAllIfAppropriate(for nodes: [Bookmark], title: String, to menu: NSMenu) {
        let urls = Bookmarks.urls(nodes)
        guard urls.count >= 2 else { return }
        let sep = NSMenuItem.separator()
        sep.tag = Self.mark
        menu.addItem(sep)
        let openAllItem = NSMenuItem(title: "Open All in New Tabs", action: #selector(openAll(_:)), keyEquivalent: "")
        openAllItem.target = self
        openAllItem.representedObject = Bookmark(title: title, url: nil, children: nodes)
        openAllItem.tag = Self.mark
        menu.addItem(openAllItem)
    }

    @objc private func open(_ item: NSMenuItem) {
        guard let url = item.representedObject as? URL else { return }
        browser?.pickBookmark(url)
    }

    @objc private func openAll(_ item: NSMenuItem) {
        guard let folder = item.representedObject as? Bookmark else { return }
        browser?.openAll(folder)
    }

    /// SwiftUI's delegate, with the bookmarks put in after its update.
    /// Everything else it answers goes straight to it.
    private final class Relay: NSObject, NSMenuDelegate {
        weak var inner: NSMenuDelegate?
        var after: ((NSMenu) -> Void)?

        func menuNeedsUpdate(_ menu: NSMenu) {
            inner?.menuNeedsUpdate?(menu)
            MainActor.assumeIsolated { after?(menu) }
        }

        func menuDidClose(_ menu: NSMenu) { inner?.menuDidClose?(menu) }

        /// Only for its own items: the bookmarks aren't SwiftUI's to know.
        func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
            guard item?.tag != BookmarkMenu.mark else { return }
            inner?.menu?(menu, willHighlight: item)
        }

        override func responds(to selector: Selector!) -> Bool {
            super.responds(to: selector) || (inner?.responds(to: selector) ?? false)
        }

        override func forwardingTarget(for selector: Selector!) -> Any? { inner }
    }
}
