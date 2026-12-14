import Foundation

/// Only the saved endpoint receives the probes, including the temporary MCP
/// session header. No browser cookies, cached credentials or redirects.
final class MCPHTTPProbe: NSObject, URLSessionTaskDelegate {
    private typealias Failure = MCPServerProbe.Failure

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static func run(_ server: AgentMCPServer, configuration: URLSessionConfiguration) async throws -> Int {
        guard let url = URL(string: server.endpoint) else { throw Failure.configuration }
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForResource = 10
        let session = URLSession(configuration: configuration, delegate: MCPHTTPProbe(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var sessionID: String?
        return try await MCPServerProbe.handshake { message, id, version in
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.httpBody = message
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
            request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id")
            request.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version")
            let (bytes, response) = try await session.bytes(for: request)
            defer { bytes.task.cancel() }
            guard let http = response as? HTTPURLResponse else { throw Failure.invalid }
            guard (200..<300).contains(http.statusCode) else { throw Failure.http(http.statusCode) }
            guard let id else { return Data() }
            if version == nil, let value = http.value(forHTTPHeaderField: "Mcp-Session-Id") {
                guard (1...1024).contains(value.utf8.count), value.utf8.allSatisfy({ (33...126).contains($0) })
                else { throw Failure.invalid }
                sessionID = value
            }
            // bytes(for:) cancels while waiting for headers. Once headers
            // arrive, cancel just this stream and keep the session valid
            // until all request creation and reads have unwound.
            let task = bytes.task
            return try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await read(bytes, streaming: http.mimeType == "text/event-stream", id: id)
            } onCancel: {
                task.cancel()
            }
        }
    }

    /// Bound the bytes, including unterminated lines. An SSE response can
    /// stay open after the matching event, so don't wait for EOF.
    private static func read(_ bytes: URLSession.AsyncBytes, streaming: Bool, id: Int) async throws -> Data {
        var buffer = Data()
        var event = Data()
        var received = 0
        for try await byte in bytes {
            received += 1
            guard received <= MCPServerProbe.byteLimit else { throw Failure.oversized }
            if !streaming || byte != 10 {
                buffer.append(byte)
                continue
            }
            if buffer.last == 13 { buffer.removeLast() }
            if buffer.isEmpty {
                if !event.isEmpty, try MCPServerProbe.matches(event, id: id) { return event }
                event.removeAll(keepingCapacity: true)
            } else if buffer.starts(with: "data:".utf8) {
                let content = buffer.dropFirst(5)
                if !event.isEmpty { event.append(10) }
                event.append(content.first == 32 ? content.dropFirst() : content)
            }
            buffer.removeAll(keepingCapacity: true)
        }
        guard !streaming, !buffer.isEmpty else { throw Failure.invalid }
        return buffer
    }
}
