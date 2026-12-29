import Foundation

protocol TelegramTransport: Sendable {
    func connect() async throws -> String
    func updates(offset: Int64?, timeout: Int) async throws -> [TelegramUpdate]
    func send(chat: Int64, text: String) async throws -> Int64
    func edit(chat: Int64, message: Int64, text: String) async throws
}

struct TelegramMessage: Sendable {
    let chat: Int64
    let sender: Int64
    let name: String
    let text: String
    var date: Int64? = nil
}

struct TelegramUpdate: Sendable {
    let id: Int64
    let message: TelegramMessage?
}

extension TelegramUpdate: Decodable {
    private enum Key: CodingKey { case update_id, message }
    private struct Message: Decodable {
        struct Chat: Decodable { let id: Int64; let type: String }
        struct User: Decodable {
            let id: Int64
            let is_bot: Bool
            let username, first_name: String?
        }
        struct Origin: Decodable {}
        let chat: Chat
        let from: User
        let text: String
        let date: Int64?
        let via_bot, sender_chat, sender_business_bot, forward_origin: Origin?
        let business_connection_id, guest_query_id: String?
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Key.self)
        id = try fields.decode(Int64.self, forKey: .update_id)
        // Keep the offset even for ignored updates. Telegram can deliver older
        // update types for a while after a change to allowed_updates.
        guard let raw = try? fields.decode(Message.self, forKey: .message),
              raw.chat.type == "private", raw.chat.id > 0, raw.chat.id == raw.from.id,
              !raw.from.is_bot, raw.via_bot == nil, raw.sender_chat == nil,
              raw.sender_business_bot == nil, raw.forward_origin == nil,
              raw.business_connection_id == nil, raw.guest_query_id == nil else {
            message = nil
            return
        }
        let display = raw.from.username.map { "@\($0)" } ?? raw.from.first_name ?? ""
        let name = display.components(separatedBy: .controlCharacters).joined().trimmingCharacters(in: .whitespacesAndNewlines)
        message = TelegramMessage(chat: raw.chat.id, sender: raw.from.id,
                                  name: name.isEmpty ? "Telegram user" : String(name.prefix(48)), text: raw.text, date: raw.date)
    }
}

enum TelegramError: LocalizedError, Equatable, Sendable {
    case invalidToken, webhook, conflict, blocked, invalidResponse, rejected, offline
    case retryAfter(Int)

    var errorDescription: String? {
        switch self {
        case .invalidToken: "Check the bot token in BotFather and try again."
        case .webhook: "This bot has a webhook. Create a separate bot for Browse."
        case .conflict: "Another app is using this bot. Use a dedicated bot for Browse."
        case .blocked: "Telegram blocked delivery. Check that the bot can message you."
        case .invalidResponse: "Browse couldn’t read Telegram’s response."
        case .rejected: "Telegram declined the request."
        case .offline: "Browse couldn’t reach Telegram."
        case .retryAfter(let seconds): "Telegram asked Browse to wait \(seconds) seconds."
        }
    }
}

final class TelegramAPI: TelegramTransport {
    private let endpoint: URL
    private let session: URLSession

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    init(token: String, configuration: URLSessionConfiguration = .ephemeral) throws {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.range(of: #"^[0-9]{1,20}:[A-Za-z0-9_-]{20,128}$"#, options: .regularExpression) != nil,
              let url = URL(string: "https://api.telegram.org/bot\(token)") else { throw TelegramError.invalidToken }
        endpoint = url
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        session = URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    func connect() async throws -> String {
        struct Bot: Decodable { let is_bot: Bool; let username: String }
        struct Webhook: Decodable { let url: String }
        let bot: Bot = try await call("getMe")
        guard bot.is_bot, bot.username.range(of: #"^[A-Za-z0-9_]{1,64}$"#, options: .regularExpression) != nil
        else { throw TelegramError.invalidResponse }
        let webhook: Webhook = try await call("getWebhookInfo")
        guard webhook.url.isEmpty else { throw TelegramError.webhook }
        return bot.username
    }

    func updates(offset: Int64?, timeout: Int) async throws -> [TelegramUpdate] {
        var body: [String: Any] = ["allowed_updates": ["message"], "timeout": timeout, "limit": 20]
        body["offset"] = offset
        return try await call("getUpdates", body, wait: timeout)
    }

    func send(chat: Int64, text: String) async throws -> Int64 {
        try await post(chat: chat, message: nil, text: text)
    }

    func edit(chat: Int64, message: Int64, text: String) async throws {
        _ = try await post(chat: chat, message: message, text: text)
    }

    private func post(chat: Int64, message: Int64?, text: String) async throws -> Int64 {
        struct Sent: Decodable { let message_id: Int64 }
        var body: [String: Any] = ["chat_id": chat, "text": text, "link_preview_options": ["is_disabled": true]]
        body["message_id"] = message
        let method = message == nil ? "sendMessage" : "editMessageText"
        let sent: Sent
        do {
            sent = try await call(method, body)
        } catch TelegramError.retryAfter(let seconds) where seconds <= 30 {
            // A long answer may hit a per-chat limit. Only retry an explicit
            // refusal, since a network timeout could duplicate a delivered part.
            try await Task.sleep(for: .seconds(seconds))
            sent = try await call(method, body)
        }
        return sent.message_id
    }

    private struct Reply<Value: Decodable>: Decodable {
        struct Parameters: Decodable { let retry_after: Int? }
        let ok: Bool
        let result: Value?
        let error_code: Int?
        let parameters: Parameters?
    }

    private func call<Value: Decodable>(_ method: String, _ body: [String: Any] = [:], wait: Int = 0) async throws -> Value {
        try Task.checkCancellation()
        var request = URLRequest(url: endpoint.appendingPathComponent(method), timeoutInterval: Double(wait) + 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        // Telegram puts the token in the URL. Never propagate network errors,
        // server descriptions or decoding diagnostics to the app.
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            try Task.checkCancellation()
            throw TelegramError.offline
        }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw TelegramError.invalidResponse }
        let reply = try? JSONDecoder().decode(Reply<Value>.self, from: data)
        if http.statusCode == 200, let reply, reply.ok, let value = reply.result { return value }
        switch reply?.error_code ?? http.statusCode {
        case 401, 404: throw TelegramError.invalidToken
        case 403: throw TelegramError.blocked
        case 409: throw TelegramError.conflict
        case 429: throw TelegramError.retryAfter(max(1, reply?.parameters?.retry_after ?? 5))
        case 500...599: throw TelegramError.offline
        case 400...499: throw TelegramError.rejected
        default: throw TelegramError.invalidResponse
        }
    }
}
