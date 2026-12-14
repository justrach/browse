import Foundation

/// Intercept every request, including any unexpected redirect or retry.
private final class Mock: URLProtocol {
    static let loading = AsyncStream.makeStream(of: Bool.self)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {
        if request.url?.path == "/cancel" { Self.loading.continuation.yield(false) }
    }

    override func startLoading() {
        guard let url = request.url, url.host == "example.invalid" else { fatalError("Unexpected host") }
        precondition(request.httpMethod == "POST")
        precondition(request.value(forHTTPHeaderField: "Cookie") == nil)
        precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
        precondition(request.value(forHTTPHeaderField: "Accept") == "application/json, text/event-stream")
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 8192)
            let n = stream.read(&bytes, maxLength: bytes.count)
            precondition(n > 0)
            data.append(contentsOf: bytes.prefix(n))
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let method = json["method"] as? String else { fatalError("No JSON request") }
        var headers = ["Content-Type": "application/json"]
        var status = 200
        var body = ""
        var streaming = false
        let session = request.value(forHTTPHeaderField: "Mcp-Session-Id")
        let version = request.value(forHTTPHeaderField: "MCP-Protocol-Version")
        if method == "initialize" {
            precondition(session == nil && version == nil)
            precondition(json["id"] as? Int == 1)
            headers["Mcp-Session-Id"] = "private-test-id"
            body = #"{"jsonrpc":"2.0","id":1,"result":{"protocolVersion":"2025-06-18","capabilities":{"tools":{}}}}"#
            switch url.path {
            case "/denied": status = 401
            case "/timeout": return
            case "/stream-timeout", "/cancel":
                headers["Content-Type"] = "text/event-stream"
                streaming = true
                body = ": waiting\n\n"
            case "/invalid": body = #"{"jsonrpc":"2.0","id":true,"result":{}}"#
            case "/error": body = #"{"jsonrpc":"2.0","id":1,"error":{"message":"private-test-id"}}"#
            default: break
            }
        } else {
            precondition(session == "private-test-id" && version == "2025-06-18")
            if url.path == "/redirect" {
                guard let target = URL(string: "https://other.invalid/"),
                      let redirect = HTTPURLResponse(url: url, statusCode: 307, httpVersion: nil,
                                                     headerFields: ["Location": target.absoluteString])
                else { fatalError("Invalid redirect") }
                var forwarded = request
                forwarded.url = target
                client?.urlProtocol(self, wasRedirectedTo: forwarded, redirectResponse: redirect)
                client?.urlProtocol(self, didReceive: redirect, cacheStoragePolicy: .notAllowed)
                client?.urlProtocolDidFinishLoading(self)
                return
            }
            switch method {
            case "notifications/initialized":
                precondition(json["id"] == nil)
                status = 202
            case "tools/list":
                if json["id"] as? Int == 2 {
                    body = #"{"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"first"}],"nextCursor":"more"}}"#
                } else {
                    precondition(json["id"] as? Int == 3)
                    precondition((json["params"] as? [String: String])?["cursor"] == "more")
                    headers["Content-Type"] = "text/event-stream; charset=utf-8"
                    streaming = true
                    body = ": ready\r\ndata: \r\n\r\ndata: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/message\"}\n\n"
                    body += "event: message\ndata: {\"jsonrpc\":\"2.0\",\ndata: \"id\":3,\"result\":{\"tools\":[{\"name\":\"second\"}]}}\n\n"
                }
            default: fatalError("Unexpected method")
            }
        }
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)
        else { fatalError("Invalid response") }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: Data(body.utf8)) }
        if url.path == "/cancel" { Self.loading.continuation.yield(true) }
        if !streaming { client?.urlProtocolDidFinishLoading(self) }
    }
}

@main struct Checks {
    static func main() async {
        alarm(15)
        typealias Server = AgentMCPServer
        let saved = Server(name: "FIGMA", endpoint: "https://example.invalid/custom", enabled: false)
        guard let preset = Server.figma(among: [saved]) else { fatalError("Missing preset") }
        precondition(preset.name == "figma-2" && preset.enabled && preset.problem(among: [saved]) == nil)
        precondition(Server.figma(among: [preset]) == nil)
        precondition(MCPServerProbe.Failure.unreachable.message(for: preset).contains("Dev Mode"))
        for (path, expected): (String, Result<Int, MCPServerProbe.Failure>) in [
            ("ok", .success(2)), ("error", .failure(.rejected)), ("invalid", .failure(.invalid)),
            ("denied", .failure(.http(401))), ("redirect", .failure(.http(307))),
            ("timeout", .failure(.timeout)), ("stream-timeout", .failure(.timeout))
        ] {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [Mock.self]
            let server = Server(name: "test", endpoint: "https://example.invalid/\(path)", enabled: false)
            let result = await MCPServerProbe.check(server, timeout: .seconds(1), configuration: config)
            precondition(result == expected, "\(path): \(result)")
            if case .failure(let error) = result {
                precondition(!error.message(for: server).contains("private-test-id"))
            }
        }
        // Cancel across the handoff from URLSession's header wait to the
        // open SSE stream. A pending test must release its URL task.
        var loading = Mock.loading.stream.makeAsyncIterator()
        for _ in 0..<20 {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [Mock.self]
            let server = Server(name: "test", endpoint: "https://example.invalid/cancel")
            let attempt = Task { try await MCPHTTPProbe.run(server, configuration: config) }
            let started = await loading.next()
            precondition(started == true)
            attempt.cancel()
            let result = await attempt.result
            guard case .failure = result else { fatalError("Cancelled test succeeded") }
            let stopped = await loading.next()
            precondition(stopped == false)
        }
        print("PASS MCP preset, HTTP/SSE, session and version negotiation, pagination, redirects, failures, timeout, cancellation and redaction")
    }
}
