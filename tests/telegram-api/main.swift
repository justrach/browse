import Foundation

private let fake = String(repeating: "x", count: 26)

private final class TelegramMock: URLProtocol {
    static let pending = AsyncStream.makeStream(of: Bool.self)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() { Self.pending.continuation.yield(false) }

    override func startLoading() {
        guard let url = request.url, url.host == "api.telegram.org", url.scheme == "https",
              url.query == nil, request.httpMethod == "POST",
              request.value(forHTTPHeaderField: "Content-Type") == "application/json",
              request.value(forHTTPHeaderField: "Cookie") == nil else { fatalError("Unexpected request") }
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            let n = stream.read(&buffer, maxLength: buffer.count)
            precondition(n > 0)
            data.append(contentsOf: buffer.prefix(n))
        }
        guard let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { fatalError("No JSON request") }
        var status = 200
        var reply = #"{"ok":true,"result":{"is_bot":true,"username":"test_bot"}}"#
        switch url.lastPathComponent {
        case "getMe": precondition(body.isEmpty)
        case "getWebhookInfo":
            reply = url.path.contains("bot2:")
                ? #"{"ok":true,"result":{"url":"https://example.invalid/"}}"#
                : #"{"ok":true,"result":{"url":""}}"#
        case "getUpdates":
            precondition(body["allowed_updates"] as? [String] == ["message"])
            precondition(request.timeoutInterval > Double(body["timeout"] as? Int ?? 999))
            switch body["offset"] as? Int {
            case nil: reply = #"{"ok":true,"result":[]}"#
            case -1:
                reply = #"""
                {"ok":true,"result":[
                  {"update_id":11,"message":{"chat":{"id":6123456789,"type":"private"},"from":{"id":6123456789,"is_bot":false,"username":"alice"},"text":"hi","date":1800000000}},
                  {"update_id":12,"message":{"chat":{"id":1,"type":"group"},"from":{"id":1,"is_bot":false},"text":"group"}},
                  {"update_id":13,"message":{"chat":{"id":1,"type":"private"},"from":{"id":1,"is_bot":true},"text":"bot"}},
                  {"update_id":14,"message":{"chat":{"id":1,"type":"private"},"from":{"id":2,"is_bot":false},"text":"mismatch"}},
                  {"update_id":15,"message":{"chat":{"id":1,"type":"private"},"from":{"id":1,"is_bot":false},"forward_origin":{},"text":"forward"}},
                  {"update_id":16,"message":{"chat":{"id":1,"type":"private"},"from":{"id":1,"is_bot":false},"business_connection_id":"other","text":"business"}},
                  {"update_id":17,"message":{"chat":{"id":1,"type":"private"},"from":{"id":1,"is_bot":false}}},
                  {"update_id":18,"edited_message":{"text":"edit"}}
                ]}
                """#
            case 19: status = 409
            case 20: status = 429
            case 21: status = 401
            case 22:
                guard let target = URL(string: "https://other.invalid/"),
                      let redirect = HTTPURLResponse(url: url, statusCode: 307, httpVersion: nil,
                                                     headerFields: ["Location": target.absoluteString])
                else { fatalError("Bad redirect fixture") }
                var forwarded = request
                forwarded.url = target
                client?.urlProtocol(self, wasRedirectedTo: forwarded, redirectResponse: redirect)
                client?.urlProtocol(self, didReceive: redirect, cacheStoragePolicy: .notAllowed)
                client?.urlProtocolDidFinishLoading(self)
                return
            case 23:
                client?.urlProtocol(self, didFailWithError: URLError(.timedOut, userInfo: [NSURLErrorFailingURLErrorKey: url]))
                return
            case 24: Self.pending.continuation.yield(true); return
            default: fatalError("Unexpected offset")
            }
        case "sendMessage", "editMessageText":
            if body["chat_id"] as? Int == 777 {
                status = 429
                break
            }
            precondition(body["chat_id"] as? Int == 6123456789 && body["text"] as? String == "*plain*")
            precondition(body["parse_mode"] == nil && (body["link_preview_options"] as? [String: Bool])?["is_disabled"] == true)
            precondition((body["message_id"] as? Int) == (url.lastPathComponent == "sendMessage" ? nil : 7))
            reply = #"{"ok":true,"result":{"message_id":7}}"#
        default: fatalError("Unexpected method")
        }
        if status != 200 {
            let seconds = body["chat_id"] as? Int == 777 ? 1 : 13
            reply = #"{"ok":false,"description":"\#(fake)","error_code":\#(status),"parameters":{"retry_after":\#(seconds)}}"#
        }
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
        else { fatalError("Bad response fixture") }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main struct Checks {
    static func main() async throws {
        alarm(15)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TelegramMock.self]
        for value in ["", "test", "1:\(fake)/other", "1:\(fake)?redirect", "1:\(fake)#fragment"] {
            do { _ = try TelegramAPI(token: value, configuration: config); fatalError("Bad token accepted") }
            catch TelegramError.invalidToken {}
        }
        do {
            _ = try await TelegramAPI(token: "2:\(fake)", configuration: config).connect()
            fatalError("Bot already uses a webhook")
        } catch TelegramError.webhook {}
        let api = try TelegramAPI(token: " 1:\(fake)\n", configuration: config)
        let name = try await api.connect()
        let empty = try await api.updates(offset: nil, timeout: 0)
        let batch = try await api.updates(offset: -1, timeout: 25)
        precondition(name == "test_bot" && empty.isEmpty && batch.map(\.id) == Array(11...18))
        let messages = batch.compactMap(\.message)
        precondition(messages.count == 1 && messages[0].sender == 6123456789 && messages[0].name == "@alice")
        precondition(messages[0].date == 1_800_000_000)
        let sent = try await api.send(chat: messages[0].chat, text: "*plain*")
        try await api.edit(chat: messages[0].chat, message: sent, text: "*plain*")
        let start = ContinuousClock.now
        do { _ = try await api.send(chat: 777, text: "Retry once"); fatalError("Expected a rate limit") }
        catch TelegramError.retryAfter(1) { precondition(start.duration(to: .now) >= .seconds(1)) }
        let expected: [TelegramError] = [.conflict, .retryAfter(13), .invalidToken, .invalidResponse, .offline]
        for (i, kind) in expected.enumerated() {
            do { _ = try await api.updates(offset: 19 + Int64(i), timeout: 0); fatalError("Expected error") }
            catch let error as TelegramError { precondition(error == kind && !error.localizedDescription.contains(fake)) }
        }
        let poll = Task { try await api.updates(offset: 24, timeout: 25) }
        for await started in TelegramMock.pending.stream where started { break }
        poll.cancel()
        do { _ = try await poll.value; fatalError("Expected cancellation") } catch is CancellationError {}
        print("PASS Telegram validation, webhook, private sender filtering, offsets, send, edit, retries, redaction, redirects and cancellation")
    }
}
