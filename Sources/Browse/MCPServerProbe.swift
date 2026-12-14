import Foundation

/// A short, independent MCP session. Never sends a prompt, calls a tool or
/// shares a chat's credentials. Only a count or a local explanation reaches UI.
enum MCPServerProbe {
    static let byteLimit = 2_097_152

    enum Failure: Error, Equatable {
        case launch, closed, invalid, oversized, timeout, unreachable, rejected, unsupported, configuration
        case http(Int)

        func message(for server: AgentMCPServer) -> String {
            switch self {
            case .launch: return "Couldn’t start the command. Check that the program is installed and executable."
            case .closed: return "The program stopped responding. Check its arguments and dependencies."
            case .configuration: return "Edit this server to check its settings."
            case .invalid: return "Unexpected reply. Check that this is an MCP server."
            case .oversized: return "The tool list is too large to check. Try a smaller set of tools."
            case .rejected: return "The server rejected the request. Check its access settings."
            case .unsupported: return "Incompatible MCP version. Check for a server update."
            case .http(401), .http(403): return "Access denied. Check the server’s sign-in requirements."
            case .http(300..<400): return "The server redirected the test. Enter the final MCP URL."
            case .http(404), .http(405): return "Check the URL for the server’s Streamable HTTP endpoint."
            case .http(let code): return "HTTP \(code). Check the server and try again."
            case .timeout, .unreachable:
                let reason = self == .timeout ? "Test timed out." : "Couldn’t connect."
                if server.endpoint == AgentMCPServer.figmaURL { return "\(reason) \(AgentMCPServer.figmaSetup)" }
                if server.transport == .stdio { return "\(reason) Check the command and its arguments." }
                return "\(reason) Check the URL and make sure the server is running."
            }
        }
    }

    static func check(_ server: AgentMCPServer, timeout: Duration = .seconds(10),
                      configuration: URLSessionConfiguration = .ephemeral) async -> Result<Int, Failure> {
        guard server.problem(among: []) == nil else { return .failure(.configuration) }
        do {
            let count = try await withThrowingTaskGroup(of: Int.self) { group in
                group.addTask {
                    try Task.checkCancellation()
                    switch server.transport {
                    case .http: return try await MCPHTTPProbe.run(server, configuration: configuration)
                    case .stdio: return try await MCPStdioProbe.run(server)
                    }
                }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    throw Failure.timeout
                }
                defer { group.cancelAll() }
                guard let value = try await group.next() else { throw CancellationError() }
                return value
            }
            return .success(count)
        } catch let error as Failure {
            return .failure(error)
        } catch let error as URLError where error.code == .timedOut {
            return .failure(.timeout)
        } catch {
            return .failure(server.transport == .http ? .unreachable : .closed)
        }
    }

    private typealias Object = [String: Any]

    /// Stream transports can carry unrelated notifications before the reply.
    static func matches(_ data: Data, id: Int) throws -> Bool {
        guard let reply = try? JSONSerialization.jsonObject(with: data) as? Object,
              reply["jsonrpc"] as? String == "2.0" else { throw Failure.invalid }
        guard reply["method"] == nil, let number = reply["id"] as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return false }
        return number == NSNumber(value: id)
    }

    static func handshake(send: (Data, Int?, String?) async throws -> Data) async throws -> Int {
        func request(_ method: String, _ params: Object, id: Int?, version: String?) async throws -> Object {
            try Task.checkCancellation()
            var message: Object = ["jsonrpc": "2.0", "method": method, "params": params]
            if let id { message["id"] = id }
            let data = try await send(JSONSerialization.data(withJSONObject: message), id, version)
            guard let id else { return [:] }
            guard try matches(data, id: id),
                  let reply = try? JSONSerialization.jsonObject(with: data) as? Object else { throw Failure.invalid }
            guard reply["error"] == nil else { throw Failure.rejected }
            guard let result = reply["result"] as? Object else { throw Failure.invalid }
            return result
        }

        let hello = try await request("initialize", [
            "protocolVersion": "2025-11-25", "capabilities": [:],
            "clientInfo": ["name": "Browse", "version": "1.0"]
        ], id: 1, version: nil)
        guard let version = hello["protocolVersion"] as? String,
              let capabilities = hello["capabilities"] as? Object else { throw Failure.invalid }
        guard ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"].contains(version) else {
            throw Failure.unsupported
        }
        _ = try await request("notifications/initialized", [:], id: nil, version: version)
        guard capabilities["tools"] is Object else { return 0 }

        var count = 0
        var params: Object = [:]
        for id in 2...9 {
            let result = try await request("tools/list", params, id: id, version: version)
            guard let tools = result["tools"] as? [Object],
                  tools.allSatisfy({ ($0["name"] as? String)?.isEmpty == false }) else { throw Failure.invalid }
            count += tools.count
            guard let cursor = result["nextCursor"] as? String, !cursor.isEmpty else { return count }
            guard cursor.utf8.count <= 4096 else { throw Failure.oversized }
            params["cursor"] = cursor
        }
        throw Failure.oversized
    }
}
