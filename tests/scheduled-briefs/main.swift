import Foundation
import Combine

enum Store {
    static let testing = true
    static let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    static func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
    static func quarantine(_ file: URL) { fatalError("Corrupt history") }
}

struct Agent {
    var chatID: UUID?
    struct Entry: Codable, Equatable {
        enum Kind: String, Codable { case you, reply }
        let kind: Kind
        let text: String
        var output = ""
        var guideID: String?
        var guide: BrowseGuide? { guideID.flatMap(BrowseGuide.init(rawValue:)) }
        var at = Date()
        var until = Date()
    }

    static func locate(custom: String) async -> (program: URL, path: String?)? {
        precondition(custom == Store.file("mock").path)
        return (Store.file("mock"), nil)
    }
}

@MainActor final class Browser {
    final class Preferences {
        @Published var usesAgent = true
        @Published var agentTasks = false
        let agentPath = Store.file("mock").path
    }

    let prefs = Preferences()
    let chats = Chats()
    let agentLoaded = false
    var agent: Agent { fatalError("An unattended brief loaded the interactive agent") }
}

@main struct Checks {
    @MainActor static func main() {
        Task {
            do {
                try await run()
                exit(0)
            } catch {
                fatalError("Unexpected test error: \(error)")
            }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(20))
        fatalError("Timed out waiting for scheduled brief")
    }

    @MainActor static func run() async throws {
        let mock = Store.file("mock")
        let calls = Store.file("calls")
        let command = BriefCommand()
        try Data().write(to: Store.file("old"))
        do {
            _ = try await command.run(mock, prompt: "morning")
            fatalError("Unsupported command received a prompt")
        } catch {}
        precondition(!FileManager.default.fileExists(atPath: calls.path))
        try FileManager.default.removeItem(at: Store.file("old"))
        do {
            _ = try await command.run(mock, prompt: "failed")
            fatalError("Returned partial output after failure")
        } catch {}
        do {
            _ = try await command.run(mock, prompt: "timeout", timeout: 0.1)
            fatalError("No timeout")
        } catch is CancellationError {}
        print("PASS Unsupported commands receive no prompt, partial output is rejected and slow commands time out")

        try Data().write(to: calls)
        let tasks = AgentTasks.shared
        precondition(tasks.save(title: "Daily notes", prompt: "morning"))
        let id = tasks.all[0].id
        let due = TaskRoutine(cadence: .daily, weekday: 2, hour: 9, minute: 0, now: Date().addingTimeInterval(-172800))
        precondition(tasks.setRoutine(id, due))
        let browser = Browser()
        let scheduler = ScheduledBriefs.shared
        scheduler.start(for: browser)
        scheduler.start(for: browser)
        try await Task.sleep(for: .milliseconds(400))
        precondition(tasks.all[0].routine == due && browser.chats.all.isEmpty)
        browser.prefs.agentTasks = true
        while browser.chats.all.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        let chat = browser.chats.all[0]
        precondition(chat.title == "Daily notes" && chat.isUnread && chat.failed == nil)
        precondition(chat.entries.map(\.text) == ["morning", "Morning update"])
        precondition(tasks.all[0].routine!.nextRun > Date())
        let log = try String(contentsOf: calls, encoding: .utf8)
        precondition(log == "started\n")
        print("PASS Disabled library skips missed runs, enabling catches up once into an unread chat")
    }
}
