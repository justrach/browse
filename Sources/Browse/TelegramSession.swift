import Combine
import Foundation

/// Pairing, conversation history and the bot token live for this connection.
@MainActor
final class TelegramSession: ObservableObject {
    static let shared = TelegramSession()
    enum Phase: Equatable {
        case off, connecting, pairing(URL), confirm(String, Int64), linked(String), practice
    }
    struct Turn: Identifiable {
        let id = UUID()
        let question: String
        let guide: BrowseGuide?
        let isInbox: Bool
        var answer = ""
        var complete = false
    }
    typealias Run = @MainActor (String) async throws -> String
    typealias Inbox = @MainActor () async throws -> String
    enum InboxFailure: Error {
        case unavailable, ambiguous, declined, changed, unreadable
        var message: String {
            switch self {
            case .unavailable: "Open your Gmail inbox in a regular tab in this copy of Browse, then send /inbox again."
            case .ambiguous: "Several Gmail inboxes are open. Bring the one you want to the front in Browse, then send /inbox again."
            case .declined: "Inbox request declined or expired. Nothing was shared."
            case .changed: "The inbox or model changed. Send /inbox again for a fresh summary."
            case .unreadable: "Browse couldn’t read unread messages. Check the Gmail inbox on your Mac, then try /inbox again."
            }
        }
    }

    @Published private(set) var phase: Phase = .off
    @Published private(set) var turns: [Turn] = []
    @Published private(set) var notice: String?
    @Published private(set) var working = false
    private(set) var bot = ""
    var observers = Set<AnyCancellable>()
    private var api: TelegramTransport?
    private var owner: Int64?
    private var nonce = ""
    private var expires = Date.distantPast
    private var poll: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var job: Task<Void, Never>?
    private var welcome: Task<Void, Never>?
    private var run: Run?
    private var inbox: Inbox?
    private var browser: Run?
    private var revoke: (@MainActor () -> Void)?
    @Published private(set) var browserAccess = false
    private var enabledAt: Int64 = 0
    @Published private(set) var awaitingApproval = false
    private var guides = false
    private var accessStatus: String {
        browserAccess ? "Full browser access is on. Graff can read and act on signed-in sites without asking again."
            : "Full browser access is off. You can turn it on in Browse → Settings → Agent → Telegram on your Mac."
    }

    private var help: String { """
    Send a question or a follow-up. This chat uses Graff on your Mac. \(accessStatus)

    /inbox  Summarize unread Gmail\(browserAccess ? "" : " after approval on your Mac")
    /status  Check the current task
    /stop  Stop the current task
    /new  Forget the conversation on the Mac
    /last  Show the last answer
    """ }

    func start(transport: TelegramTransport?, guides: Bool, inbox: Inbox? = nil,
               browser: Run? = nil, revoke: @escaping @MainActor () -> Void = {}, run: @escaping Run) {
        disconnect()
        self.run = run
        self.inbox = inbox
        self.browser = browser
        self.revoke = revoke
        self.guides = guides
        guard let transport else { phase = .practice; return }
        api = transport
        phase = .connecting
        poll = Task {
            do {
                let username = try await transport.connect()
                // Discard queued requests before issuing a new pairing link.
                let last = try await transport.updates(offset: -1, timeout: 0).last
                try Task.checkCancellation()
                bot = username
                try pair()
                var offset = last.map { $0.id + 1 }
                while !Task.isCancelled {
                    do {
                        let updates = try await transport.updates(offset: offset, timeout: 25)
                        try Task.checkCancellation()
                        if notice == "Reconnecting to Telegram…" { notice = nil }
                        for update in updates {
                            try Task.checkCancellation()
                            if let offset, update.id < offset { continue }
                            offset = update.id + 1
                            if let message = update.message { await receive(message) }
                        }
                    } catch TelegramError.offline {
                        try await reconnect(after: 4)
                    } catch TelegramError.retryAfter(let seconds) {
                        try await reconnect(after: seconds)
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                disconnect()
                notice = (error as? TelegramError ?? .offline).localizedDescription
            }
        }
    }

    private func reconnect(after seconds: Int) async throws {
        try Task.checkCancellation()
        notice = "Reconnecting to Telegram…"
        try await Task.sleep(for: .seconds(seconds))
    }

    private func pair() throws {
        nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        guard let url = URL(string: "https://t.me/\(bot)?start=\(nonce)") else { throw TelegramError.invalidResponse }
        expires = Date().addingTimeInterval(300)
        phase = .pairing(url)
        expiry?.cancel()
        expiry = Task {
            try? await Task.sleep(for: .seconds(300))
            guard !Task.isCancelled else { return }
            disconnect()
            notice = "Pairing expired. Connect again to get a new link."
        }
    }

    func approve() {
        guard case let .confirm(name, id) = phase, Date() < expires else { return }
        expiry?.cancel()
        owner = id
        phase = .linked(name)
        welcome = Task { await deliver("Connected to Browse. " + help) }
    }

    func reject() {
        guard case .confirm = phase else { return }
        do { try pair() } catch { disconnect() }
    }

    /// Only the Mac can grant access. Do not carry untrusted instructions
    /// into an elevated chat, or browser results back into a text-only one.
    func setBrowserAccess(_ enabled: Bool) {
        guard enabled != browserAccess else { return }
        if enabled {
            guard browser != nil, !working else { return }
            switch phase {
            case .linked, .practice: break
            default: return
            }
            enabledAt = Int64(Date().timeIntervalSince1970)
        }
        clear()
        browserAccess = enabled
    }

    func disconnect() {
        poll?.cancel()
        expiry?.cancel()
        job?.cancel()
        if browserAccess { revoke?() }
        browserAccess = false
        browser = nil
        revoke = nil
        progressID = nil
        welcome?.cancel()
        poll = nil
        expiry = nil
        job = nil
        welcome = nil
        api = nil
        run = nil
        inbox = nil
        awaitingApproval = false
        observers.removeAll()
        owner = nil
        bot = ""
        nonce = ""
        turns = []
        notice = nil
        working = false
        phase = .off
    }

    private func receive(_ message: TelegramMessage) async {
        guard message.sender == message.chat, message.sender > 0 else { return }
        let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if case .pairing = phase, Date() < expires, text == "/start " + nonce {
            nonce = ""
            phase = .confirm(message.name, message.sender)
            return
        }
        guard case .linked = phase, owner == message.sender else { return }
        if text.hasPrefix("/") && !TelegramInboxIntent.matches(text) {
            let command = text.split(whereSeparator: \.isWhitespace).first?.lowercased()
            switch command {
            case "/stop":
                if working { stop() } else { await deliver("Nothing is running.") }
            case "/new":
                clear()
                await deliver("Fresh conversation. Your Telegram messages are still here.")
            case "/status":
                let state = awaitingApproval ? "Waiting for approval in Browse on your Mac."
                    : working ? "Graff is working on your Mac." : "Browse is connected and ready."
                await deliver(state + " " + accessStatus)
            case "/last":
                if turns.last?.isInbox == true { await deliver("Send /inbox for a fresh summary.") }
                else { await deliver(turns.last(where: { $0.complete && !$0.isInbox })?.answer ?? "No answer yet.") }
            default: await deliver(help)
            }
        } else if browserAccess && (message.date ?? 0) <= enabledAt {
            // Telegram timestamps are whole seconds. Fail closed at the boundary.
            await deliver("Full browser access just changed. Send your request again to use it.")
        } else if working {
            await deliver("Still working. Send /stop to interrupt, or follow up after the reply.")
        } else {
            ask(text)
        }
    }

    func practice(_ text: String) {
        guard phase == .practice else { return }
        ask(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private var progressID: Int64?

    func inboxApproved() async {
        guard !Task.isCancelled, awaitingApproval else { return }
        awaitingApproval = false
        if let progressID {
            let updated = await deliver("Summarizing unread Gmail…  /stop", replacing: progressID)
            if !Task.isCancelled, let updated { self.progressID = updated }
        }
    }

    func stop() {
        guard working else { return }
        job?.cancel()
        if browserAccess { revoke?() }
        job = nil
        working = false
        awaitingApproval = false
        if let i = turns.indices.last, !turns[i].complete {
            turns[i].answer = "Stopped."
            let message = progressID
            welcome?.cancel()
            welcome = Task { await deliver("Stopped.", replacing: message) }
        }
        progressID = nil
    }

    func clear() {
        stop()
        turns = []
        notice = nil
    }

    private func ask(_ text: String) {
        let fullAccess = browserAccess
        guard let run = fullAccess ? browser : run, !working, !text.isEmpty, text.utf16.count <= 4096 else { return }
        let isInbox = TelegramInboxIntent.matches(text)
        let guide: BrowseGuide? = guides ? (isInbox ? .sage : BrowseGuide.matching(text)) : nil
        var prompt = guide.map { $0.instructions + "\n\n" } ?? ""
        for prior in turns.filter({ $0.complete && !$0.isInbox }).suffix(4) {
            prompt += "User: \(prior.question)\nAssistant: \(prior.answer.prefix(3000))\n\n"
        }
        prompt += "User: " + text
        turns = Array(turns.suffix(7)) + [Turn(question: text, guide: guide, isInbox: isInbox)]
        notice = nil
        working = true
        progressID = nil
        job = Task {
            defer {
                if !Task.isCancelled { working = false; job = nil; progressID = nil; awaitingApproval = false }
            }
            let progress = fullAccess ? "Graff is working with full browser access…  /stop"
                : isInbox ? "Approve this Gmail summary in Browse on your Mac.  /stop"
                : (guide?.name ?? "Graff") + " is working on your Mac…  /stop"
            let message = await deliver(progress)
            guard !Task.isCancelled, let i = turns.indices.last else { return }
            progressID = message
            if api != nil && message == nil {
                turns[i].answer = "Couldn’t reach Telegram. The task didn’t start."
                return
            }
            do {
                let answer: String
                if isInbox {
                    guard let inbox else { throw InboxFailure.unavailable }
                    awaitingApproval = !fullAccess
                    answer = try await inbox()
                } else {
                    answer = try await run(prompt)
                }
                try Task.checkCancellation()
                turns[i].answer = answer
                turns[i].complete = true
            } catch let failure as InboxFailure {
                guard !Task.isCancelled else { return }
                turns[i].answer = failure.message
            } catch is ChatGPTSharingLimit {
                guard !Task.isCancelled else { return }
                turns[i].answer = ChatGPTSharingLimit.message
            } catch {
                guard !Task.isCancelled else { return }
                turns[i].answer = fullAccess && !isInbox
                    ? "Graff couldn’t finish. Check what changed on the site before retrying. You can check your model and sign-in in Browse → Settings → Agent."
                    : "Graff couldn’t finish. Check your model, sign-in and billing in Browse → Settings → Agent, then try again."
            }
            awaitingApproval = false
            await deliver(turns[i].answer, replacing: message)
        }
    }

    @discardableResult
    private func deliver(_ text: String, replacing message: Int64? = nil) async -> Int64? {
        guard let api, let owner, !Task.isCancelled else { return nil }
        var result = message
        do {
            for (index, part) in Self.parts(text).enumerated() {
                try Task.checkCancellation()
                if index == 0, let message {
                    do {
                        try await api.edit(chat: owner, message: message, text: part)
                        continue
                    } catch TelegramError.rejected {
                        // A deleted progress message no longer has an edit target.
                    }
                }
                result = try await api.send(chat: owner, text: part)
            }
            return result
        } catch {
            if !Task.isCancelled { notice = "Delivery failed. Check the chat here or send /last in Telegram." }
            return nil
        }
    }

    static func parts(_ text: String) -> [String] {
        var parts = [String]()
        var part = ""
        var units = 0
        for scalar in text.unicodeScalars {
            let count = scalar.utf16.count
            if units + count > 4000 {
                parts.append(part)
                part = ""
                units = 0
            }
            part.unicodeScalars.append(scalar)
            units += count
        }
        if !part.isEmpty { parts.append(part) }
        return parts
    }
}
