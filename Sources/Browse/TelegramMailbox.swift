import AppKit
import WebKit

@MainActor
enum TelegramMailbox {
    private typealias Failure = TelegramSession.InboxFailure

    private struct Source {
        let tab: Tab
        let web: WKWebView
        let url: URL
        let revision: UInt64

        @MainActor init?(_ tab: Tab) {
            guard !tab.shy, !tab.bench, !tab.popup, !tab.isChat, tab.agentGroup == nil,
                  !tab.loading, !tab.asleep, let web = tab.built, !web.isLoading,
                  let url = web.url, TelegramInbox.canRead(url) else { return nil }
            self.tab = tab
            self.web = web
            self.url = url
            self.revision = tab.documentRevision
        }

        @MainActor func current(in browser: Browser) -> Bool {
            guard browser.tabs.contains(where: { $0 === tab }), let live = Source(tab) else { return false }
            return live.web === web && live.url == url && live.revision == revision
        }
    }

    static func summarize(prefs: Preferences, session: TelegramSession) async throws -> String {
        guard let browser = Links.browser, browser.prefs === prefs, prefs.usesAgent,
              let window = Links.window else { throw Failure.unavailable }
        let sources = browser.tabs.compactMap(Source.init)
        guard !sources.isEmpty else { throw Failure.unavailable }
        let recipient: String
        switch session.phase {
        case .linked(let name): recipient = "\(name) via @\(session.bot) on Telegram"
        case .practice: recipient = "this local test window"
        default: throw Failure.declined
        }
        let model = prefs.agentModel
        let billing = ModelBilling.shared.revision
        let path = prefs.agentPath
        let route = model.isEmpty ? "your default Graff model" : model
        let alert = NSAlert()
        alert.messageText = "Share one Gmail summary?"
        alert.informativeText = """
        Browse will send the sender, subject, time and preview of up to 10 unread inbox rows to \(route). \
        The summary goes to \(recipient).

        No emails will be opened or marked as read. This approval expires in two minutes.
        """
        let picker = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 320, height: 28), pullsDown: false)
        for (i, source) in sources.enumerated() {
            let title = source.tab.title.isEmpty ? "Gmail inbox" : source.tab.title
            picker.addItem(withTitle: "\(i + 1) · \(title)")
            if source.tab === browser.active { picker.selectItem(at: i) }
        }
        picker.setAccessibilityLabel("Gmail inbox")
        picker.isEnabled = sources.count > 1
        alert.accessoryView = picker
        alert.addButton(withTitle: "Decline").keyEquivalent = "\r"
        alert.addButton(withTitle: "Approve Once").keyEquivalent = ""
        var host = window
        while let sheet = host.attachedSheet { host = sheet }
        try Task.checkCancellation()
        let request = Approval(alert: alert, host: host)
        guard await request.ask(), sources.indices.contains(picker.indexOfSelectedItem) else { throw Failure.declined }
        let source = sources[picker.indexOfSelectedItem]
        func verify() throws {
            try Task.checkCancellation()
            guard prefs.usesAgent, prefs.agentModel == model, prefs.agentPath == path,
                  ModelBilling.shared.revision == billing, source.current(in: browser) else { throw Failure.changed }
        }
        try verify()
        let rows: String
        do {
            rows = try await TelegramInbox.read(source.web)
        } catch TelegramInbox.Failure.noUnread {
            try verify()
            return "There are no unread messages in the visible Gmail inbox rows."
        } catch { throw Failure.unreadable }
        guard let program = await Agent.locate(custom: path)?.program else { throw CocoaError(.executableNotLoadable) }
        try verify()
        await session.inboxApproved()
        try verify()
        return try await BriefCommand().telegram(program, prompt: rows, model: model, effort: prefs.agentEffort, inbox: true)
    }

    @MainActor
    private final class Approval {
        let alert: NSAlert
        let host: NSWindow

        init(alert: NSAlert, host: NSWindow) {
            self.alert = alert
            self.host = host
        }

        func ask() async -> Bool {
            let expires = ContinuousClock.now + .seconds(120)
            let timeout = Task {
                try? await Task.sleep(until: expires, clock: .continuous)
                if !Task.isCancelled { dismiss() }
            }
            defer { timeout.cancel() }
            return await withTaskCancellationHandler {
                guard !Task.isCancelled else { return false }
                NSApp.requestUserAttention(.informationalRequest)
                return await withCheckedContinuation { done in
                    alert.beginSheetModal(for: host) { response in
                        done.resume(returning: response == .alertSecondButtonReturn && ContinuousClock.now < expires)
                    }
                }
            } onCancel: {
                Task { @MainActor in self.dismiss() }
            }
        }

        private func dismiss() {
            if host.attachedSheet === alert.window { host.endSheet(alert.window, returnCode: .cancel) }
        }
    }
}
