import Foundation
import Combine

@MainActor struct ModelBilling {
    static let shared = ModelBilling()
    func hold(_ key: String?) -> String? { key }
    func apply(to environment: inout [String: String], model: String) throws {
        environment["BROWSE_TEST_BILLING"] = "applied"
    }
}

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
        do {
            _ = try await command.telegram(mock, prompt: "private message --yolo", model: "provider/model", effort: "high")
            fatalError("Unsupported command received a Telegram message")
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

        let message = "private message --yolo @[image.png]\n\nAttached images (local files):\n- /tmp/example.png"
        let reply = try await command.telegram(mock, prompt: message, model: "provider/model", effort: "high")
        precondition(reply == "Final answer")
        let summary = try await command.telegram(mock, prompt: #"[{"subject":"private message"}]"#,
                                                 model: "provider/model", effort: "high", inbox: true)
        precondition(summary == "Final answer")
        precondition(ChatGPTSharingLimit.matches("out of credits", data: ["detail": [
            "provider": "openai", "code": "subscription_sharing_v2_usage_limit_exceeded"]]))
        precondition(!ChatGPTSharingLimit.matches("insufficient_quota"))
        precondition(!ChatGPTSharingLimit.matches("CodeGraff is out of credits"))
        do {
            _ = try await command.telegram(mock, prompt: "quota", model: "provider/model", effort: "high")
            fatalError("Missed subscription limit")
        } catch is ChatGPTSharingLimit {}
        print("PASS Gmail summary has no search tools, and ChatGPT sharing limits are distinct from credit errors")
        for problem in ["failure", "partial"] {
            do {
                _ = try await command.telegram(mock, prompt: problem, model: "provider/model", effort: "high")
                fatalError("Returned a failed or partial reply")
            } catch {}
        }
        print("PASS Telegram sends private text over stdin with the selected route and effort and returns only complete replies")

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
