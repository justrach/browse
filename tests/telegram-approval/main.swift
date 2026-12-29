import Foundation

// Shadow the presentation types so even cancellation runs entirely in memory.
@MainActor final class NSWindow {
    enum Response { case alertFirstButtonReturn, alertSecondButtonReturn, cancel }
    var attachedSheet: NSWindow?
    var answer: ((Response) -> Void)?
    func endSheet(_ sheet: NSWindow, returnCode: Response) {
        precondition(attachedSheet === sheet)
        attachedSheet = nil
        let completion = answer
        answer = nil
        completion?(returnCode)
    }
}
@MainActor enum NSApp {
    enum Attention { case informationalRequest }
    static func requestUserAttention(_ request: Attention) {}
}
@MainActor final class NSPopUpButton {
    var isEnabled = false
    var indexOfSelectedItem = -1
    var titles = [String]()
    init(frame: CGRect, pullsDown: Bool) {}
    func setAccessibilityLabel(_ value: String) {}
    func addItem(withTitle title: String) {
        titles.append(title)
        if indexOfSelectedItem == -1 { indexOfSelectedItem = 0 }
    }
    func selectItem(at index: Int) { indexOfSelectedItem = index }
}
@MainActor final class NSAlert {
    final class Button { var keyEquivalent = "" }
    static var shown: NSAlert?
    var messageText = "", informativeText = ""
    var accessoryView: NSPopUpButton?
    var buttons = [Button]()
    let window = NSWindow()
    func addButton(withTitle title: String) -> Button {
        let button = Button()
        buttons.append(button)
        return button
    }
    func beginSheetModal(for host: NSWindow, completion: @escaping (NSWindow.Response) -> Void) {
        precondition(host.attachedSheet == nil && NSAlert.shown == nil)
        host.attachedSheet = window
        NSAlert.shown = self
        host.answer = { response in
            NSAlert.shown = nil
            completion(response)
        }
    }
}

@MainActor final class WKWebView {
    var isLoading = false
    var url = URL(string: "https://mail.google.com/mail/u/0/#inbox")
}
@MainActor final class Tab {
    var shy = false, bench = false, popup = false, isChat = false, loading = false, asleep = false
    var agentGroup: UUID?
    var title = "Inbox"
    var built: WKWebView? = WKWebView()
    var documentRevision: UInt64 = 0
}
@MainActor final class Preferences {
    var usesAgent = true
    var agentModel = "test/model", agentEffort = "high", agentPath = "/mock"
}
@MainActor final class Browser {
    let prefs = Preferences()
    var tabs = [Tab]()
    var active: Tab?
}
@MainActor enum Links {
    static let window: NSWindow? = NSWindow()
    static let browser: Browser? = Browser()
}
@MainActor final class ModelBilling {
    static let shared = ModelBilling()
    var revision = 0
}
@MainActor final class TelegramSession {
    enum InboxFailure: Error { case unavailable, declined, changed, unreadable, ambiguous }
    enum Phase: Equatable { case linked(String), practice, off }
    var phase = Phase.linked("@tester")
    var browserAccess = false
    let bot = "example_bot"
    var onApproval: (() -> Void)?
    func inboxApproved() async { onApproval?() }
}
@MainActor enum TelegramInbox {
    enum Failure: Error { case noUnread }
    static var reads = [WKWebView]()
    static var onRead: (() -> Void)?
    static func canRead(_ url: URL) -> Bool { url.fragment == "inbox" }
    static func read(_ web: WKWebView) async throws -> String {
        reads.append(web)
        onRead?()
        return "test rows"
    }
}
struct Agent {
    let program: URL
    static func locate(custom: String) async -> Agent? { Agent(program: URL(fileURLWithPath: custom)) }
}
@MainActor struct BriefCommand {
    static var calls = 0
    static var onReply: (() -> Void)?
    func telegram(_ program: URL, prompt: String, model: String, effort: String, inbox: Bool) async throws -> String {
        precondition(program.path == "/mock" && prompt == "test rows" && model == "test/model" && effort == "high" && inbox)
        Self.calls += 1
        Self.onReply?()
        return "summary"
    }
}

@MainActor @main struct Check {
    typealias Failure = TelegramSession.InboxFailure
    static func main() async throws {
        alarm(15)
        let browser = Links.browser!, session = TelegramSession()
        let host = NSWindow()
        Links.window?.attachedSheet = host
        let inbox = Tab(), second = Tab()
        let invalid: [(Tab) -> Void] = [
            { $0.shy = true }, { $0.bench = true }, { $0.popup = true }, { $0.isChat = true },
            { $0.agentGroup = UUID() }, { $0.loading = true }, { $0.asleep = true }, { $0.built = nil },
            { $0.built?.isLoading = true }, { $0.built?.url = URL(string: "https://example.invalid") }
        ]
        browser.tabs = invalid.map { change in let tab = Tab(); change(tab); return tab }
        do {
            _ = try await TelegramMailbox.summarize(prefs: browser.prefs, session: session)
            fatalError("Accepted invalid inbox")
        } catch Failure.unavailable {}
        browser.tabs += [inbox, second]
        browser.active = second

        func pending() async -> Task<String, Error> {
            let reads = TelegramInbox.reads.count
            let request = Task { try await TelegramMailbox.summarize(prefs: browser.prefs, session: session) }
            while host.attachedSheet == nil { await Task.yield() }
            let alert = NSAlert.shown!
            precondition(alert.informativeText.contains("@tester") && alert.informativeText.contains(browser.prefs.agentModel))
            precondition(alert.buttons.map(\.keyEquivalent) == ["\r", ""])
            precondition(alert.accessoryView?.titles.count == 2 && alert.accessoryView?.indexOfSelectedItem == 1)
            precondition(TelegramInbox.reads.count == reads)
            return request
        }
        func expect(_ failure: Failure, _ request: Task<String, Error>) async throws {
            do { _ = try await request.value; fatalError("Expected \(failure)") }
            catch let error as Failure { precondition(error == failure) }
            precondition(host.attachedSheet == nil && BriefCommand.calls == 1)
        }

        let approved = await pending()
        NSAlert.shown?.accessoryView?.selectItem(at: 0)
        host.endSheet(host.attachedSheet!, returnCode: .alertSecondButtonReturn)
        let response = try await approved.value
        precondition(response == "summary" && BriefCommand.calls == 1 && TelegramInbox.reads.count == 1)
        precondition(TelegramInbox.reads.first === inbox.built)
        let denied = await pending()
        host.endSheet(host.attachedSheet!, returnCode: .alertFirstButtonReturn)
        try await expect(.declined, denied)
        let stopped = await pending()
        stopped.cancel()
        try await expect(.declined, stopped)
        print("PASS Only eligible inboxes appear, approval reads one chosen inbox, a new request can be declined or cancelled")

        let changes: [() -> Void] = [
            { second.documentRevision += 1 }, { second.built = WKWebView() },
            { ModelBilling.shared.revision += 1 }, { browser.prefs.agentPath += "2" },
            { browser.prefs.agentModel = "test/model2" }
        ]
        for change in changes {
            let changed = await pending()
            change()
            host.endSheet(host.attachedSheet!, returnCode: .alertSecondButtonReturn)
            try await expect(.changed, changed)
        }
        precondition(TelegramInbox.reads.count == 1)
        session.onApproval = { ModelBilling.shared.revision += 1 }
        let changedAfterRead = await pending()
        host.endSheet(host.attachedSheet!, returnCode: .alertSecondButtonReturn)
        try await expect(.changed, changedAfterRead)
        precondition(TelegramInbox.reads.count == 2)
        print("PASS Inbox or route changes invalidate approval before reading or sending data")

        browser.prefs.agentModel = "test/model"
        browser.prefs.agentPath = "/mock"
        session.onApproval = nil
        let switched = await pending()
        session.browserAccess = true
        host.endSheet(host.attachedSheet!, returnCode: .alertSecondButtonReturn)
        try await expect(.changed, switched)
        precondition(TelegramInbox.reads.count == 2)

        browser.active = browser.tabs.first
        do {
            _ = try await TelegramMailbox.summarize(prefs: browser.prefs, session: session)
            fatalError("Guessed an inbox")
        } catch Failure.ambiguous {}
        precondition(TelegramInbox.reads.count == 2 && BriefCommand.calls == 1)
        browser.active = second
        let active = try await TelegramMailbox.summarize(prefs: browser.prefs, session: session)
        precondition(active == "summary" && TelegramInbox.reads.last === second.built)
        browser.active = browser.tabs.first
        second.shy = true
        let only = try await TelegramMailbox.summarize(prefs: browser.prefs, session: session)
        precondition(only == "summary" && TelegramInbox.reads.last === inbox.built)
        precondition(NSAlert.shown == nil && BriefCommand.calls == 3)
        TelegramInbox.onRead = { session.browserAccess = false }
        do {
            _ = try await TelegramMailbox.summarize(prefs: browser.prefs, session: session)
            fatalError("Shared a preview after access was revoked")
        } catch Failure.changed {}
        precondition(BriefCommand.calls == 3)
        session.browserAccess = true
        TelegramInbox.onRead = nil
        BriefCommand.onReply = { session.browserAccess = false }
        do {
            _ = try await TelegramMailbox.summarize(prefs: browser.prefs, session: session)
            fatalError("Returned a summary after access was revoked")
        } catch Failure.changed {}
        precondition(BriefCommand.calls == 4)
        print("PASS Full access uses only the active or sole eligible inbox and mode changes invalidate requests")
    }
}
