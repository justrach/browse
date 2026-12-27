import Foundation
import Combine

/// Every conversation had with Codegraff, newest first, kept so the page
/// the Ask tab opens on can offer them again (see AgentHome.swift). Each
/// keeps what was said and the name graff gave its session, so opening one
/// picks the conversation up with graff where it was left, not only on
/// screen.
struct Chat: Codable, Identifiable, Equatable {
    let id: UUID
    /// graff's name for the session, for `session/load`.
    var session: String?
    var title: String
    let started: Date
    var updated: Date
    var entries: [Agent.Entry]
    /// Why the last turn didn't finish, when it didn't.
    var failed: String?
    var signInTarget: String?
    /// The title is one somebody gave it, not the first thing asked, and
    /// stays through whatever is said next.
    var named: Bool?
    /// Kept at the top of every list of chats, and never let go of to make
    /// room.
    var pinned: Bool?
    /// An app-managed chat must never silently resume on the default ACP model.
    var nanoModel: String?
    var project: String?
    var unread: Bool?
    var archived: Bool?

    var guide: BrowseGuide? {
        guard nanoModel == nil else { return nil }
        return entries.last(where: { $0.kind == .you })?.guide
    }

    var isPinned: Bool { pinned == true }
    var isUnread: Bool { unread == true }
    var isArchived: Bool { archived == true }

    /// Whether the words appear in its title, project or anything said.
    func mentions(_ words: String) -> Bool {
        let wanted = words.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else { return true }
        return title.localizedCaseInsensitiveContains(wanted)
            || project?.localizedCaseInsensitiveContains(wanted) == true
            || entries.contains { $0.text.localizedCaseInsensitiveContains(wanted) }
    }

    /// The words its card shows under the title: the last reply, or what
    /// was asked when nothing has come back.
    var gist: String {
        if let reply = entries.last(where: { $0.kind == .reply }) { return reply.text }
        return entries.first(where: { $0.kind == .you })?.text ?? ""
    }

    /// The first thing asked, on one line, short enough to be a title.
    static func title(for entries: [Agent.Entry]) -> String {
        let first = entries.first { $0.kind == .you }?.text ?? ""
        let line = first.split(whereSeparator: \.isNewline).first.map(String.init) ?? first
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        return trimmed.count > 80 ? String(trimmed.prefix(79)) + "…" : trimmed
    }
}

@MainActor
final class Chats: ObservableObject {
    @Published private(set) var all: [Chat] = []

    /// Pinned and archived conversations stay outside the recent history limit.
    private static let most = 200
    /// A tool's output kept with a chat. The whole of it was for the turn it
    /// was used in; a reminder is enough after.
    private static let kept = 2_000

    private var saving = false

    init() { load() }

    func keep(_ chat: Chat, preserving original: UUID? = nil) {
        var chat = chat
        // The agent rebuilds a chat from its transcript on each save.
        // Keep the choices made in history even when a reply arrives later.
        if let previous = all.first(where: { $0.id == chat.id }) {
            chat.project = previous.project
            chat.unread = previous.unread
            chat.archived = previous.archived
        }
        chat.entries = chat.entries.map { entry in
            var entry = entry
            if entry.output.count > Chats.kept { entry.output = String(entry.output.prefix(Chats.kept)) + "\n…" }
            return entry
        }
        all.removeAll { $0.id == chat.id }
        all.insert(chat, at: 0)
        // A branch must never displace its source, even at the history limit.
        var excess = all.lazy.filter { !$0.isArchived && !$0.isPinned }.count - Chats.most
        while excess > 0, let oldest = all.lastIndex(where: { !$0.isArchived && !$0.isPinned && $0.id != original && $0.id != chat.id }) {
            all.remove(at: oldest)
            excess -= 1
        }
        save()
    }

    func remove(_ id: UUID) {
        all.removeAll { $0.id == id }
        save()
    }

    var ordered: [Chat] { ordered(archived: false) }
    var archived: [Chat] { ordered(archived: true) }

    private func ordered(archived: Bool) -> [Chat] {
        let matches = all.filter { $0.isArchived == archived }
        return matches.filter(\.isPinned) + matches.filter { !$0.isPinned }
    }

    var projects: [String] {
        Set(all.compactMap(\.project)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func move(_ id: UUID, to project: String?) {
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        var name = project?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmed = name {
            guard !trimmed.isEmpty, trimmed.count <= 60, !trimmed.contains(where: \.isNewline) else { return }
            name = all.lazy.compactMap(\.project).first { $0.localizedCaseInsensitiveCompare(trimmed) == .orderedSame } ?? trimmed
        }
        guard all[index].project != name else { return }
        all[index].project = name
        save()
    }

    func markUnread(_ id: UUID, _ on: Bool) {
        guard let index = all.firstIndex(where: { $0.id == id }), all[index].isUnread != on else { return }
        all[index].unread = on ? true : nil
        save()
    }

    func archive(_ id: UUID, _ on: Bool) {
        guard let index = all.firstIndex(where: { $0.id == id }), all[index].isArchived != on else { return }
        if on {
            all[index].archived = true
        } else {
            // A restored chat is recent even if its last turn was years ago.
            var restored = all.remove(at: index)
            restored.archived = nil
            restored.updated = Date()
            all.insert(restored, at: 0)
        }
        save()
    }

    /// A title of its own; an empty one hands the title back to the first
    /// thing asked.
    func rename(_ id: UUID, to title: String) {
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        let words = title.trimmingCharacters(in: .whitespacesAndNewlines)
        all[index].title = words.isEmpty ? Chat.title(for: all[index].entries) : words
        all[index].named = words.isEmpty ? nil : true
        save()
    }

    func pin(_ id: UUID, _ on: Bool) {
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        all[index].pinned = on ? true : nil
        save()
    }

    // MARK: - the file

    private static var file: URL { Store.file("chats.json") }

    private func load() {
        guard let data = try? Data(contentsOf: Chats.file) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let list = try? decoder.decode([Chat].self, from: data) else {
            Store.quarantine(Chats.file)
            return
        }
        all = list.sorted { $0.updated > $1.updated }
    }

    /// Coalesced, and off the main thread, as history is.
    private func save() {
        guard !saving else { return }
        saving = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self else { return }
            self.saving = false
            self.write(self.all)
        }
    }

    /// The app is quitting: now, on this thread.
    func flush() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(all) else { return }
        try? FileManager.default.createDirectory(at: Store.folder, withIntermediateDirectories: true)
        try? data.write(to: Chats.file, options: .atomic)
    }

    private func write(_ list: [Chat]) {
        let file = Chats.file
        DispatchQueue.global(qos: .utility).async {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            guard let data = try? encoder.encode(list) else { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
    }
}

struct ChatFilter {
    enum Scope: String, CaseIterable { case chats = "Chats", unread = "Unread", archived = "Archived" }
    var scope: Scope = .chats
    var project: String?

    @MainActor func matches(_ chats: Chats, query: String) -> [Chat] {
        let list = scope == .archived ? chats.archived : chats.ordered
        return list.filter { (scope != .unread || $0.isUnread)
            && (project == nil || project == $0.project) && $0.mentions(query) }
    }

    var emptyMessage: String {
        switch scope {
        case .chats: return "No chats here."
        case .unread: return "No unread chats."
        case .archived: return "No archived chats."
        }
    }
}
