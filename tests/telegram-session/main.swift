import Foundation

private func update(_ id: Int64, _ text: String, sender: Int64 = 8, chat: Int64? = nil, date: Int64? = nil) -> TelegramUpdate {
    TelegramUpdate(id: id, message: TelegramMessage(chat: chat ?? sender, sender: sender,
                                                   name: "@person\(sender)", text: text, date: date))
}

private actor Bot: TelegramTransport {
    let inbox = AsyncStream.makeStream(of: [TelegramUpdate].self)
    private(set) var offset: Int64?
    private(set) var sent: [String] = []
    private(set) var edits: [String] = []

    func connect() async throws -> String { "example_bot" }

    func updates(offset: Int64?, timeout: Int) async throws -> [TelegramUpdate] {
        if offset == -1 {
            precondition(timeout == 0)
            return [update(40, "queued before connection")]
        }
        precondition(timeout > 0)
        self.offset = offset
        for await batch in inbox.stream { return batch }
        throw CancellationError()
    }

    func send(chat: Int64, text: String) async throws -> Int64 {
        precondition(chat == 8)
        sent.append(text)
        return Int64(sent.count)
    }

    func edit(chat: Int64, message: Int64, text: String) async throws {
        precondition(chat == 8 && sent[Int(message) - 1].contains("/stop"))
        edits.append(text)
    }
}

@MainActor @main struct Checks {
    static func wait(_ line: UInt = #line, until ready: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !(await ready()) {
            precondition(ContinuousClock.now < deadline, "Timed out at line \(line)")
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    static func challenge(_ session: TelegramSession) -> String {
        guard case let .pairing(url) = session.phase, url.host == "t.me", url.path == "/example_bot",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              items.count == 1, items.first?.name == "start", let key = items.first?.value,
              (20...64).contains(key.count) else { fatalError("Missing one-time pairing link") }
        return "/start " + key
    }

    static func browserAccess() async throws {
        let session = TelegramSession(), bot = Bot()
        let stream = bot.inbox.continuation
        var ordinary = [String](), browser = [String]()
        var revoked = 0, cancelled = 0, summaries = 0
        session.start(transport: bot, guides: false, inbox: {
            precondition(session.browserAccess && !session.awaitingApproval)
            summaries += 1
            return "Inbox result \(summaries)"
        }, browser: { prompt in
            browser.append(prompt)
            if prompt.hasSuffix("wait") {
                do { try await Task.sleep(for: .seconds(30)) }
                catch is CancellationError { cancelled += 1 }
                return "Late browser result"
            }
            return "Browser result \(browser.count)"
        }, revoke: { revoked += 1 }) { prompt in
            session.setBrowserAccess(true)
            precondition(!session.browserAccess)
            ordinary.append(prompt)
            return "Ordinary result"
        }
        try await wait { await bot.offset == 41 }
        stream.yield([update(41, challenge(session))])
        try await wait { await bot.offset == 42 }
        session.setBrowserAccess(true)
        precondition(!session.browserAccess)
        session.approve()
        try await wait { await bot.sent.first?.contains("Full browser access is off") == true }
        stream.yield([update(42, "/browser on"), update(43, "Search for maps")])
        try await wait { ordinary.count == 1 && !session.working }
        precondition(!session.browserAccess && browser.isEmpty)

        let before = Int64(Date().timeIntervalSince1970)
        session.setBrowserAccess(true)
        precondition(session.browserAccess && session.turns.isEmpty)
        let fresh = before + 60
        stream.yield([update(44, "Missing date"), update(45, "Already queued", date: before),
                      update(46, "Other account", sender: 7, date: fresh), update(47, "/status", date: fresh)])
        try await wait { await bot.offset == 48 }
        let status = await bot.sent.last
        precondition(status?.contains("Full browser access is on") == true && browser.isEmpty && ordinary.count == 1)
        stream.yield([update(48, "Read my tabs", date: fresh)])
        try await wait { browser.count == 1 && !session.working }
        precondition(browser[0].contains("Read my tabs") && !browser[0].contains("Ordinary result"))
        stream.yield([update(49, "/inbox", date: fresh)])
        try await wait { summaries == 1 && !session.working }
        precondition(session.turns.last?.isInbox == true && session.turns.last?.answer == "Inbox result 1")
        stream.yield([update(50, "/last", date: fresh)])
        try await wait { await bot.offset == 51 }
        let replay = await bot.sent.last
        precondition(replay?.contains("Inbox result") == false)
        stream.yield([update(51, "Check my inbox", date: fresh)])
        try await wait { summaries == 2 && !session.working }
        precondition(browser.count == 1 && session.turns.last?.isInbox == true)

        stream.yield([update(52, "wait", date: fresh)])
        try await wait { browser.count == 2 }
        precondition(!browser[1].contains("Inbox result"))
        let running = revoked
        stream.yield([update(53, "/stop", date: fresh)])
        try await wait { cancelled == 1 && !session.working }
        precondition(revoked > running && session.browserAccess && session.turns.last?.complete == false)
        stream.yield([update(54, "wait", date: fresh)])
        try await wait { browser.count == 3 }
        let next = revoked
        session.setBrowserAccess(false)
        precondition(revoked > next && !session.browserAccess && !session.working && session.turns.isEmpty)
        stream.yield([update(55, "Read my tabs", date: fresh)])
        try await wait { ordinary.count == 2 && cancelled == 2 && !session.working }
        precondition(ordinary.last == "User: Read my tabs" && browser.count == 3)
        session.setBrowserAccess(true)
        stream.yield([update(56, "wait", date: fresh)])
        try await wait { browser.count == 4 }
        let final = revoked
        session.disconnect()
        precondition(revoked > final && !session.browserAccess)
        try await wait { cancelled == 3 }
        let edits = await bot.edits
        precondition(!edits.contains("Late browser result"))

        session.start(transport: nil, guides: false, browser: { _ in "Practice browser result" }) { _ in "Chat" }
        precondition(!session.browserAccess)
        session.setBrowserAccess(true)
        session.practice("Search for maps")
        try await wait { session.turns.last?.complete == true }
        precondition(session.turns.last?.answer == "Practice browser result")
        session.disconnect()
        print("PASS Browser opt-in, owner, backlog, context separation, inbox, stop, revocation and practice")
    }

    static func main() async throws {
        let session = TelegramSession(), bot = Bot()
        let stream = bot.inbox.continuation
        var calls = [String](), cancelled = 0
        var approvals = 0
        session.start(transport: bot, guides: false, inbox: {
            approvals += 1
            precondition(session.awaitingApproval)
            if approvals == 1 { throw TelegramSession.InboxFailure.declined }
            if approvals == 4 { try await Task.sleep(for: .seconds(30)) }
            await session.inboxApproved()
            return "Private summary \(approvals)"
        }) { prompt in
            calls.append(prompt)
            if prompt.hasSuffix("wait") {
                do { try await Task.sleep(for: .seconds(30)) }
                catch is CancellationError { cancelled += 1 }
                return "Late answer"
            }
            return "Answer \(calls.count)"
        }
        try await wait { await bot.offset == 41 }
        let first = challenge(session)
        stream.yield([update(40, first), update(41, "/start invalid"), update(42, first, chat: 3)])
        try await wait { await bot.offset == 43 }
        precondition(challenge(session) == first)
        stream.yield([update(43, first, sender: 7), update(44, first), update(45, "Too soon", sender: 7)])
        try await wait { await bot.offset == 46 }
        precondition(session.phase == .confirm("@person7", 7) && calls.isEmpty)
        session.reject()
        let second = challenge(session)
        precondition(second != first)
        stream.yield([update(46, first, sender: 7), update(47, second), update(48, "Too soon")])
        try await wait { await bot.offset == 49 }
        let beforeApproval = await bot.sent
        precondition(session.phase == .confirm("@person8", 8) && calls.isEmpty && beforeApproval.isEmpty)
        session.approve()
        try await wait { await bot.sent.count == 1 }
        precondition(session.phase == .linked("@person8"))
        stream.yield([update(49, "Other account", sender: 7), update(50, "First"), update(50, "Duplicate")])
        try await wait { await bot.offset == 51 && session.turns.last?.complete == true && !session.working }
        stream.yield([update(50, "Replay"), update(51, "Follow up")])
        try await wait { session.turns.count == 2 && !session.working }
        precondition(calls.count == 2 && calls[0] == "User: First" && calls[1].contains("Assistant: Answer 1"))
        stream.yield([update(52, "wait")])
        try await wait { calls.count == 3 }
        stream.yield([update(53, "/stop"), update(54, "/last")])
        try await wait { await bot.edits.count == 3 && cancelled == 1 && !session.working }
        try await wait { await bot.sent.last == "Answer 2" }
        let edits = await bot.edits
        precondition(edits == ["Answer 1", "Answer 2", "Stopped."] && session.turns.last?.complete == false)
        stream.yield([update(55, "/new"), update(56, "/last")])
        try await wait { await bot.sent.last == "No answer yet." }
        precondition(session.turns.isEmpty)
        stream.yield([update(57, "/inbox", sender: 9), update(58, "/inbox")])
        try await wait { session.turns.count == 1 && !session.working }
        precondition(approvals == 1 && session.turns.last?.answer == TelegramSession.InboxFailure.declined.message)
        stream.yield([update(59, "can we go thru the the new mails that i have on my email?")])
        try await wait { approvals == 2 && !session.working }
        precondition(session.turns.last?.answer == "Private summary 2")
        stream.yield([update(60, "/last")])
        try await wait { await bot.sent.last?.contains("fresh summary") == true }
        stream.yield([update(61, "/gmail")])
        try await wait { approvals == 3 && !session.working }
        precondition(session.turns.last?.answer == "Private summary 3")
        stream.yield([update(62, "/inbox")])
        try await wait { approvals == 4 && session.awaitingApproval }
        stream.yield([update(63, "/stop")])
        try await wait { await bot.edits.last == "Stopped." && !session.working }
        precondition(!session.awaitingApproval && calls.count == 3)
        let beforePractice = await bot.edits
        precondition(beforePractice.filter { $0.contains("Private summary") }.count == 2)
        print("PASS Inbox owner, fresh approvals, rejection, cancellation and no replay")
        stream.yield([update(64, "wait")])
        try await wait { calls.count == 4 }
        precondition(calls.last == "User: wait")
        session.disconnect()
        try await wait { cancelled == 2 }
        precondition(session.phase == .off && session.bot.isEmpty && session.turns.isEmpty && !session.working)
        session.start(transport: nil, guides: true) { _ in "Practice answer" }
        session.setBrowserAccess(true)
        precondition(!session.browserAccess)
        session.practice(BrowseGuide.tally.starter)
        try await wait { session.turns.last?.complete == true }
        precondition(session.phase == .practice && session.turns.last?.guide == .tally)
        let finalEdits = await bot.edits
        precondition(session.turns.last?.answer == "Practice answer" && finalEdits == beforePractice)
        session.disconnect()
        let long = String(repeating: "a🙂", count: 3200)
        let parts = TelegramSession.parts(long)
        precondition(parts.joined() == long && parts.allSatisfy { (1...4096).contains($0.utf16.count) })
        print("PASS Telegram backlog, pairing, rejection, replay, owner, follow-ups, stop, last, new, disconnect, practice and Unicode")
        try await browserAccess()
    }
}
