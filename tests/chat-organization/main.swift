import Foundation

enum Store {
    static let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    static func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
    static func quarantine(_ file: URL) { fatalError("Could not reopen history") }
}

enum Agent {
    struct Entry: Codable, Equatable {
        enum Kind: String, Codable { case you, reply }
        let kind: Kind
        let text: String
        var output = ""
        var guideID: String?
        var guide: BrowseGuide? { guideID.flatMap(BrowseGuide.init(rawValue:)) }
    }
}

@main struct Checks {
    @MainActor static func main() throws {
        let legacy = """
        [{"id":"3D92E23A-7534-4362-97DA-112CAB0D1C0D","title":"Old chat","entries":[],
          "started":"2026-01-01T00:00:00Z","updated":"2026-01-01T00:00:00Z","pinned":true}]
        """
        try Data(legacy.utf8).write(to: Store.file("chats.json"))
        let chats = Chats()
        var chat = chats.ordered[0]
        precondition(chat.guide == nil)
        precondition(!chat.isArchived && !chat.isUnread && chat.project == nil)
        let now = chat.updated.addingTimeInterval(10)
        let other = Chat(id: UUID(), title: "Notes", started: now, updated: now, entries: [])
        chats.keep(other)
        chats.move(chat.id, to: "  Renewal  ")
        chats.markUnread(chat.id, true)
        chats.archive(chat.id, true)
        let longest = String(repeating: "x", count: 60)
        chats.move(other.id, to: longest)
        precondition(chats.ordered[0].project == longest)
        chats.move(other.id, to: "RENEWAL")
        precondition(chats.projects == ["Renewal"] && chats.ordered[0].project == "Renewal")
        precondition(chats.ordered.map(\.id) == [other.id] && chats.archived.map(\.id) == [chat.id])
        for invalid in ["  ", "Line\nbreak", String(repeating: "x", count: 61)] {
            chats.move(other.id, to: invalid)
            precondition(chats.ordered[0].project == "Renewal")
        }
        chats.move(other.id, to: "Accounts")
        precondition(chats.projects == ["Accounts", "Renewal"])
        chats.move(other.id, to: nil)
        precondition(chats.ordered[0].project == nil && chats.projects == ["Renewal"])

        // A late answer can arrive after a chat was moved or archived.
        chat.entries.append(.init(kind: .you, text: "Plan a trip", guideID: "atlas"))
        chat.entries.append(.init(kind: .reply, text: "A new answer"))
        chats.keep(chat)
        chats.flush()
        let reopened = Chats()
        let saved = reopened.archived[0]
        precondition(saved.guide == .atlas)
        var followUp = saved
        followUp.nanoModel = "local"
        precondition(followUp.guide == nil)
        followUp.nanoModel = nil
        followUp.entries.append(.init(kind: .you, text: "Thanks"))
        precondition(followUp.guide == nil)
        precondition(saved.isPinned && saved.isUnread && saved.project == "Renewal")
        precondition(saved.mentions("renew") && saved.mentions("answer") && saved.gist == "A new answer")
        var filter = ChatFilter(scope: .archived, project: "Renewal")
        precondition(filter.matches(reopened, query: "answer") == [saved])
        precondition(filter.matches(reopened, query: "missing").isEmpty)
        filter.project = "Other"
        precondition(filter.matches(reopened, query: "").isEmpty)
        filter = ChatFilter(scope: .unread)
        precondition(filter.matches(reopened, query: "").isEmpty)
        reopened.archive(saved.id, false)
        precondition(reopened.all.first?.id == chat.id && reopened.ordered.first?.id == chat.id)
        precondition(reopened.ordered[0].isUnread && reopened.archived.isEmpty)
        precondition(filter.matches(reopened, query: "renew").map(\.id) == [saved.id])
        reopened.markUnread(saved.id, false)
        precondition(filter.matches(reopened, query: "").isEmpty)
        reopened.flush()
        let restored = Chats()
        precondition(!restored.ordered[0].isUnread && restored.ordered[0].project == "Renewal")

        restored.pin(saved.id, false)
        restored.archive(saved.id, true)
        for index in 1...199 {
            restored.keep(Chat(id: UUID(), title: "Chat \(index)", started: now, updated: now, entries: []))
        }
        let branch = Chat(id: UUID(), title: "Branch", started: now, updated: now, entries: [])
        restored.keep(branch, preserving: other.id)
        precondition(restored.ordered.count == 200 && restored.ordered.first == branch)
        precondition(restored.ordered.last?.id == other.id && restored.archived.first?.id == saved.id)
        restored.archive(saved.id, false)
        restored.keep(branch)
        precondition(restored.ordered.count == 200 && restored.ordered[1].id == saved.id)
        for item in restored.ordered { restored.pin(item.id, true) }
        let incoming = Chat(id: UUID(), title: "Brief", started: now, updated: now, entries: [], unread: true)
        restored.keep(incoming)
        precondition(restored.ordered.count == 201 && restored.ordered.last == incoming)
        restored.remove(saved.id)
        precondition(restored.archived.isEmpty && restored.projects.isEmpty)
        print("PASS project names, archive, unread, late replies, legacy history, retention and restoration")
    }
}
