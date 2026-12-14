import CryptoKit
import Foundation
import MCP
import Network

// Stdio MCP server for browse, built on modelcontextprotocol/swift-sdk.
//
// Bridges any MCP coding agent (Antigravity, Claude Code, Codex, Cursor, etc.)
// to a running browse.app using browse's signed Connected Apps protocol
// (v1-p256-sig). On first tool discovery or use, browse opens a pairing dialog
// where you choose scopes (including whether the agent may inspect/screenshot
// your open tabs).
//
//   browse-mcp [--name "Antigravity"] [--world NAME] [--session ID] [--pair-only]

@main
struct BrowseMCP {
    static func main() async {
        let config = Config.parse(Array(CommandLine.arguments.dropFirst()))
        let bridge = BrowseBridge(config: config)

        if config.pairOnly {
            do {
                try await bridge.ensurePaired()
                log("Paired with browse as \"\(config.name)\".")
                exit(0)
            } catch {
                log("Pairing failed: \(error.localizedDescription)")
                exit(1)
            }
        }

        let server = Server(
            name: "browse",
            version: "1.5.0",
            capabilities: .init(
                resources: .init(subscribe: false, listChanged: false),
                tools: .init(listChanged: false)
            )
        )

        await server.withMethodHandler(ListTools.self) { _ in
            do {
                return try await bridge.listTools()
            } catch {
                log("tools/list error: \(error.localizedDescription)")
                // Clients cache a successful empty catalog, even after browse opens.
                throw MCPError.serverError(code: -32010, message: error.localizedDescription)
            }
        }

        await server.withMethodHandler(CallTool.self) { params in
            do {
                return try await bridge.callTool(name: params.name, arguments: params.arguments)
            } catch {
                return .init(
                    content: [.text(text: error.localizedDescription, annotations: nil, _meta: nil)],
                    isError: true
                )
            }
        }

        await server.withMethodHandler(ListResources.self) { _ in
            .init(resources: [
                Resource(
                    name: "Open Tabs",
                    uri: "browse://tabs",
                    description: "JSON list of open browser tabs and this agent's pages (ids, titles, URLs, frontmost tab).",
                    mimeType: "application/json"
                ),
                Resource(
                    name: "Active Tab (Markdown)",
                    uri: "browse://active",
                    description: "Structured Markdown of the user's currently active browser tab (requires “Read and act in your tabs” scope).",
                    mimeType: "text/markdown"
                ),
            ])
        }

        await server.withMethodHandler(ReadResource.self) { params in
            try await bridge.readResource(uri: params.uri)
        }

        let transport = StdioTransport()
        do {
            try await server.start(transport: transport)
            await server.waitUntilCompleted()
        } catch {
            log("server error: \(error.localizedDescription)")
            exit(1)
        }
        await bridge.closeSession()
    }
}

private func log(_ message: String) {
    FileHandle.standardError.write(Data(("[browse-mcp] \(message)\n").utf8))
}

// MARK: - CLI configuration

private struct Config: Sendable {
    let name: String
    let world: String?
    let session: String
    let pairOnly: Bool

    static func parse(_ args: [String]) -> Config {
        var name = "Coding Agent"
        var world: String? = ProcessInfo.processInfo.environment["SEARCH_PROBE"]
        var session = "mcp-" + UUID().uuidString.prefix(12).lowercased()
        var pairOnly = false
        var i = 0
        while i < args.count {
            switch args[i] {
            case "--name" where i + 1 < args.count:
                name = args[i + 1]
                i += 2
            case "--world" where i + 1 < args.count:
                world = args[i + 1]
                i += 2
            case "--session" where i + 1 < args.count:
                session = args[i + 1]
                i += 2
            case "--pair-only":
                pairOnly = true
                i += 1
            default:
                i += 1
            }
        }
        return Config(name: name, world: world, session: session, pairOnly: pairOnly)
    }

    var supportFolder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        guard let world, !world.isEmpty else {
            return base.appendingPathComponent("browse", isDirectory: true)
        }
        let cleaned = world.lowercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        let suffix = cleaned.isEmpty || cleaned == "1" ? "test" : cleaned
        return base.appendingPathComponent("browse (\(suffix))", isDirectory: true)
    }

    var connectFile: URL {
        supportFolder.appendingPathComponent("Agent/connect.json")
    }

    var clientStateFile: URL {
        let slug = name.lowercased().map { ($0.isASCII && ($0.isLetter || $0.isNumber)) ? String($0) : "-" }.joined()
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let safe = slug.isEmpty ? "agent" : slug
        return supportFolder.appendingPathComponent("Agent/mcp-clients/\(safe).json")
    }
}

// MARK: - Signed bridge to browse.app (v1-p256-sig)

private enum BridgeError: LocalizedError {
    case notRunning
    case pairingRemoved
    case pairingFailed(String)
    case httpError(Int, String)
    case untrustedResponse
    case badResponse(String)

    var errorDescription: String? {
        switch self {
        case .notRunning:
            return "Open browse, turn on Settings › Agent › Connected apps, then reconnect your MCP client."
        case .pairingRemoved:
            return "This pairing is no longer valid. Run browse-mcp with --pair-only and the same --name to request access again."
        case .pairingFailed(let msg):
            return "Could not pair with browse: \(msg)"
        case .httpError(let code, let msg):
            return "browse refused the request (\(code)): \(msg)"
        case .untrustedResponse:
            return "Response signature from browse did not verify."
        case .badResponse(let msg):
            return "Unexpected response from browse: \(msg)"
        }
    }
}

private struct Endpoint {
    let port: Int
    let browseKey: Data
    let publicKey: P256.Signing.PublicKey
}

private struct ClientState: Codable {
    var key: String
    var clientID: String?
    var pendingNonce: String?
}

private actor BrowseBridge {
    private let config: Config
    private var state: ClientState
    private var privateKey: P256.Signing.PrivateKey
    private var rpcID = 0
    private var pairing: Task<Void, Error>?
    private var verifiedClientID: String?

    init(config: Config) {
        self.config = config
        if let (loaded, key) = Self.savedClient(at: config.clientStateFile) {
            self.state = loaded
            self.privateKey = key
        } else {
            let key = P256.Signing.PrivateKey()
            self.privateKey = key
            self.state = ClientState(key: key.rawRepresentation.base64EncodedString(), clientID: nil)
        }
    }

    private static func savedClient(at file: URL) -> (ClientState, P256.Signing.PrivateKey)? {
        guard let data = try? Data(contentsOf: file),
              let loaded = try? JSONDecoder().decode(ClientState.self, from: data),
              let raw = Data(base64Encoded: loaded.key),
              let key = try? P256.Signing.PrivateKey(rawRepresentation: raw) else { return nil }
        return (loaded, key)
    }

    @discardableResult
    private func restoreClient(approvedOnly: Bool = false, excluding rejected: String? = nil) -> Bool {
        guard let (saved, key) = Self.savedClient(at: config.clientStateFile),
              rejected == nil || saved.clientID != rejected,
              !approvedOnly || saved.pendingNonce == nil,
              state.clientID == nil || (saved.clientID != nil && saved.clientID != state.clientID) else { return false }
        state = saved
        privateKey = key
        return true
    }

    private func saveClient() throws {
        let file = config.clientStateFile
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(state).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        } catch {
            throw BridgeError.pairingFailed("could not save the client key. Check write access to browse’s Application Support folder and retry.")
        }
    }

    private func discover() throws -> Endpoint {
        guard let data = try? Data(contentsOf: config.connectFile),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let port = json["port"] as? Int,
              let keyString = json["browse_key"] as? String,
              let keyData = Data(base64Encoded: keyString),
              let pub = try? P256.Signing.PublicKey(x963Representation: keyData)
        else { throw BridgeError.notRunning }
        return Endpoint(port: port, browseKey: keyData, publicKey: pub)
    }

    func ensurePaired() async throws {
        // Every /mcp request still checks the current grant and scopes in
        // Browse. Once verified, skip the extra key read and status round trip.
        if let verifiedClientID, verifiedClientID == state.clientID { return }
        // MCP can dispatch tools/list and resources/read at the same time.
        // Let them share one confirmation and, importantly, one refusal.
        if let pairing { return try await pairing.value }
        let task = Task { try await self.checkPairing() }
        pairing = task
        defer { pairing = nil }
        try await task.value
    }

    private func checkPairing() async throws {
        // The client can start just before browse publishes its listening port.
        for _ in 0..<5 {
            if FileManager.default.fileExists(atPath: config.connectFile.path) { break }
            try await Task.sleep(for: .milliseconds(200))
        }
        let endpoint = try discover()
        // A foreground --pair-only may have paired this name since we started.
        if state.clientID == nil { restoreClient() }
        var waiting = false
        var rejected: String?
        for _ in 0..<250 {
            if state.clientID == nil {
                try await beginPairing(endpoint: endpoint, excluding: rejected)
            }
            let (reply, trusted) = try await signedPOST("/pair/status", body: Data("{}".utf8), endpoint: endpoint)
            guard trusted else { throw BridgeError.untrustedResponse }
            let phase = (reply.status == 200 ? reply.json?["status"] : reply.json?["error"]) as? String
            switch (reply.status, phase) {
            case (200, "paired"):
                if state.pendingNonce != nil {
                    state.pendingNonce = nil
                    try saveClient()
                }
                verifiedClientID = state.clientID
                return
            case (200, "pending"):
                // A restarted client can still show and confirm the original code.
                if !waiting, let nonce = state.pendingNonce {
                    showCode(nonce: nonce, endpoint: endpoint)
                }
                waiting = true
                try await Task.sleep(for: .milliseconds(500))
            case (401, "connected_apps_off"):
                throw BridgeError.notRunning
            case (200, "declined"), (200, "expired"), (401, "unknown_client"):
                // Another process may have obtained a fresh grant for this
                // name while we were polling an earlier one.
                if phase == "unknown_client", restoreClient() {
                    waiting = false
                    continue
                }
                let wasPending = waiting || state.pendingNonce != nil
                if !wasPending, phase != "declined" {
                    // Keep the old id on disk until a deliberate pairing
                    // succeeds. A revoked grant is not a first launch.
                    guard config.pairOnly else { throw BridgeError.pairingRemoved }
                    rejected = state.clientID
                    state.clientID = nil
                    continue
                }
                state.clientID = nil
                state.pendingNonce = nil
                try saveClient()
                if phase == "declined" {
                    throw BridgeError.pairingFailed("the connection was declined. Reconnect your MCP client to request access again.")
                }
                throw BridgeError.pairingFailed("the request expired. Reconnect your MCP client and verify the code in browse.")
            default:
                throw BridgeError.pairingFailed("browse could not verify this client. Reconnect with the same --name and try again.")
            }
        }
        throw BridgeError.pairingFailed("timed out. Run browse-mcp with --pair-only and the same --name, then verify the code in browse.")
    }

    private func beginPairing(endpoint: Endpoint, excluding rejected: String?) async throws {
        let nonce = Self.randomHex(bytes: 16)
        let payload: [String: Any] = [
            "client_key": privateKey.publicKey.x963Representation.base64EncodedString(),
            "name": config.name,
            "nonce": nonce,
            "protocol": ["v1-p256-sig"],
        ]
        let body = try JSONSerialization.data(withJSONObject: payload)
        let reply = try await rawPOST("/pair", body: body, headers: [:], endpoint: endpoint)
        guard reply.status == 200,
              let dict = reply.json,
              let clientID = dict["client_id"] as? String,
              dict["browse_key"] as? String == endpoint.browseKey.base64EncodedString()
        else {
            switch reply.status {
            case 403: throw BridgeError.notRunning
            case 409:
                // Two processes may have started before either saved the ID.
                // Only resume a request for this name, via signed /pair/status.
                for _ in 0..<5 {
                    try await Task.sleep(for: .milliseconds(100))
                    restoreClient(excluding: rejected)
                    if state.clientID != nil { return }
                }
                throw BridgeError.pairingFailed("another request is open. Finish or dismiss it in browse, then reconnect your MCP client.")
            case 400: throw BridgeError.pairingFailed("use a --name between 1 and 64 characters and try again.")
            default: throw BridgeError.pairingFailed("unexpected reply. Restart browse and reconnect your MCP client.")
            }
        }

        state.clientID = clientID
        state.pendingNonce = nonce
        try saveClient()
    }

    private func showCode(nonce: String, endpoint: Endpoint) {
        let nonceBytes = Self.hexBytes(nonce)
        let digest = Array(SHA256.hash(data: endpoint.browseKey + privateKey.publicKey.x963Representation + nonceBytes))
        let number = (UInt32(digest[0]) << 24 | UInt32(digest[1]) << 16 | UInt32(digest[2]) << 8 | UInt32(digest[3])) % 1_000_000
        let code = String(format: "%06u", number)
        log("Pairing with browse — verify code \(code) in browse's window and click Connect.")
    }

    func listTools() async throws -> ListTools.Result {
        let result = try await forwardRPC(method: "tools/list", params: [:])
        guard let rawTools = result["tools"] as? [[String: Any]] else {
            throw BridgeError.badResponse("missing tool list. Reconnect your MCP client.")
        }
        let tools: [Tool] = rawTools.compactMap { item in
            guard let name = item["name"] as? String else { return nil }
            var description = item["description"] as? String ?? ""
            if name == "open_tab" {
                description += " Requires permission to use the user's tabs. Use open for your own page."
            }
            let schema = Self.toMCPValue(item["inputSchema"] ?? ["type": "object"])
            return Tool(
                name: name,
                description: description,
                inputSchema: schema,
                annotations: Self.annotations(for: name)
            )
        }
        return .init(tools: tools)
    }

    func readResource(uri: String) async throws -> ReadResource.Result {
        switch uri {
        case "browse://tabs":
            let reply = try await callTool(name: "tabs", arguments: nil)
            let text = Self.extractText(reply)
            return .init(contents: [.text(text, uri: uri, mimeType: "application/json")])
        case "browse://active":
            let reply = try await callTool(name: "read_markdown", arguments: ["page": .string("active")])
            if reply.isError == true {
                throw BridgeError.badResponse(Self.extractText(reply))
            }
            let text = Self.extractText(reply)
            return .init(contents: [.text(text, uri: uri, mimeType: "text/markdown")])
        default:
            throw BridgeError.badResponse("Unknown resource URI: \(uri)")
        }
    }

    private static func extractText(_ result: CallTool.Result) -> String {
        result.content.compactMap { item -> String? in
            if case .text(let text, _, _) = item { return text }
            return nil
        }.joined(separator: "\n")
    }

    private static func annotations(for tool: String) -> Tool.Annotations {
        switch tool {
        case "search", "read_pages", "read", "read_markdown", "page_info", "links", "tabs", "snapshot", "form_fields", "screenshot", "wait_for":
            return .init(readOnlyHint: true, destructiveHint: false, idempotentHint: true, openWorldHint: true)
        case "open", "open_tab", "go", "back", "forward", "reload", "scroll", "hover", "show":
            return .init(readOnlyHint: false, destructiveHint: false, idempotentHint: false, openWorldHint: true)
        case "close":
            return .init(readOnlyHint: false, destructiveHint: true, idempotentHint: false, openWorldHint: false)
        default:
            // click, click_at, type, fill, press_key, submit, drive, run_js
            return .init(readOnlyHint: false, destructiveHint: true, idempotentHint: false, openWorldHint: true)
        }
    }

    func callTool(name: String, arguments: [String: Value]?) async throws -> CallTool.Result {
        var jsonArgs: [String: Any] = [:]
        if let arguments {
            for (k, v) in arguments { jsonArgs[k] = Self.fromMCPValue(v) }
        }
        let params: [String: Any] = [
            "name": name,
            "arguments": jsonArgs,
            "_meta": ["browse/session": config.session],
        ]
        let result = try await forwardRPC(method: "tools/call", params: params)
        let isError = result["isError"] as? Bool ?? false
        let rawContent = result["content"] as? [[String: Any]] ?? []
        var items: [Tool.Content] = []
        for entry in rawContent {
            let kind = entry["type"] as? String ?? "text"
            if kind == "image",
               let data = entry["data"] as? String,
               let mime = entry["mimeType"] as? String {
                items.append(.image(data: data, mimeType: mime, annotations: nil, _meta: nil))
            } else if let text = entry["text"] as? String {
                items.append(.text(text: text, annotations: nil, _meta: nil))
            }
        }
        if items.isEmpty {
            items.append(.text(text: "ok", annotations: nil, _meta: nil))
        }
        return .init(content: items, isError: isError)
    }

    func closeSession() async {
        guard state.clientID != nil, let endpoint = try? discover() else { return }
        if let body = try? JSONSerialization.data(withJSONObject: ["session": config.session]) {
            _ = try? await signedPOST("/session/close", body: body, endpoint: endpoint)
        }
    }

    private func forwardRPC(method: String, params: [String: Any], retried: Bool = false) async throws -> [String: Any] {
        try await ensurePaired()
        // A cancelled call must not run when a shared pairing completes later.
        try Task.checkCancellation()
        let endpoint = try discover()
        rpcID += 1
        let message: [String: Any] = [
            "jsonrpc": "2.0",
            "id": rpcID,
            "method": method,
            "params": params,
        ]
        let body = try JSONSerialization.data(withJSONObject: message)
        let reply: HTTPReply
        let trusted: Bool
        let requestedID = state.clientID
        do {
            (reply, trusted) = try await signedPOST("/mcp", body: body, endpoint: endpoint,
                                                    timeout: method == "tools/list" ? 10 : nil)
        } catch {
            // Re-read discovery after a restart. Never replay a tool call
            // after a lost response: it may already have acted on the page.
            if method == "tools/list", !retried {
                try? await Task.sleep(nanoseconds: 250_000_000)
                return try await forwardRPC(method: method, params: params, retried: true)
            }
            if method == "tools/call" {
                throw BridgeError.badResponse("The connection was lost. Check the page before trying the action again.")
            }
            throw BridgeError.notRunning
        }
        guard trusted else { throw BridgeError.untrustedResponse }
        if reply.status == 401, let refusal = reply.json?["error"] as? String {
            if refusal == "connected_apps_off" { throw BridgeError.notRunning }
            if refusal == "unknown_client" {
                if verifiedClientID == requestedID { verifiedClientID = nil }
                // A separate --pair-only process may already have replaced
                // this grant. Never overwrite its file or repeat an action.
                guard method == "tools/list", !retried,
                      state.clientID != requestedID || restoreClient(approvedOnly: true)
                else { throw BridgeError.pairingRemoved }
                return try await forwardRPC(method: method, params: params, retried: true)
            }
        }
        if reply.status == 403, let dict = reply.json, let err = dict["error"] as? String {
            throw BridgeError.httpError(403, Self.explainRefusal(err, dict))
        }
        guard reply.status == 200, let dict = reply.json else {
            let text = String(data: reply.body, encoding: .utf8) ?? "status \(reply.status)"
            throw BridgeError.httpError(reply.status, text)
        }
        if let err = dict["error"] as? [String: Any] {
            let msg = err["message"] as? String ?? "RPC error"
            throw BridgeError.badResponse(msg)
        }
        guard let result = dict["result"] as? [String: Any] else {
            throw BridgeError.badResponse("missing result")
        }
        return result
    }

    private static func explainRefusal(_ code: String, _ payload: [String: Any]) -> String {
        switch code {
        case "out_of_scope":
            let scope = payload["scope"] as? String ?? ""
            let setting: String
            switch scope {
            case "act-user-tabs": setting = "“Read and act in your tabs”"
            case "read": setting = "“Read the web and list tab titles and URLs”"
            case "act-own-pages": setting = "“Act in its own pages with your sign-ins”"
            case "run-js": setting = "“Run scripts in its pages”"
            default: setting = "the required scope (\(scope))"
            }
            return "Permission required: enable \(setting) for this client in browse → Settings › Agent › Connected apps."
        case "declined":
            return "The user declined access to their open tabs for this session."
        case "connected_apps_off":
            return "Connected apps is turned off. Turn it on in browse → Settings › Agent › Connected apps."
        default:
            return code
        }
    }

    // MARK: - HTTP + ECDSA signing

    private struct HTTPReply {
        let status: Int
        let headers: [String: String]
        let body: Data
        var json: [String: Any]? { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] }
    }

    private func signedPOST(_ path: String, body: Data, endpoint: Endpoint, timeout: TimeInterval? = 5) async throws -> (HTTPReply, Bool) {
        let clientID = state.clientID ?? ""
        let stamp = Int64(Date().timeIntervalSince1970 * 1000)
        let nonce = Self.randomHex(bytes: 16)
        let digestHex = Self.hex(SHA256.hash(data: body))
        let canonical = "POST|\(path)|\(digestHex)|\(stamp)|\(nonce)|\(clientID)"
        let signature = try privateKey.signature(for: Data(canonical.utf8)).derRepresentation.base64EncodedString()
        let headers = [
            "X-Client-Id": clientID,
            "X-Timestamp": String(stamp),
            "X-Nonce": nonce,
            "X-Signature": signature,
        ]
        let reply = try await rawPOST(path, body: body, headers: headers, endpoint: endpoint, timeout: timeout)
        let expected = "\(Self.hex(SHA256.hash(data: reply.body)))|\(nonce)"
        let trusted = reply.headers["x-signature"]
            .flatMap { Data(base64Encoded: $0) }
            .flatMap { try? P256.Signing.ECDSASignature(derRepresentation: $0) }
            .map { endpoint.publicKey.isValidSignature($0, for: Data(expected.utf8)) } ?? false
        return (reply, trusted)
    }

    private static let netQueue = DispatchQueue(label: "browse.mcp.net")

    /// Fresh TCP loopback HTTP/1.1 POST per request — AgentTools closes each
    /// connection after replying, which makes URLSession's keep-alive pool drop
    /// follow-up requests with "The network connection was lost".
    private func rawPOST(_ path: String, body: Data, headers: [String: String], endpoint: Endpoint, timeout: TimeInterval? = 5) async throws -> HTTPReply {
        guard let number = UInt16(exactly: endpoint.port), number > 0, let port = NWEndpoint.Port(rawValue: number) else {
            throw BridgeError.notRunning
        }
        var head = "POST \(path) HTTP/1.1\r\nHost: 127.0.0.1:\(endpoint.port)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        for (k, v) in headers { head += "\(k): \(v)\r\n" }
        let payload = Data((head + "\r\n").utf8) + body

        let raw: Data = try await withCheckedThrowingContinuation { done in
            let conn = NWConnection(host: .ipv4(.loopback), port: port, using: .tcp)
            var finished = false
            var collected = Data()
            var deadline: DispatchWorkItem?
            func finish(_ result: Result<Data, Error>) {
                guard !finished else { return }
                finished = true
                deadline?.cancel()
                deadline = nil
                conn.cancel()
                done.resume(with: result)
            }
            func receiveMore() {
                conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { chunk, _, isComplete, error in
                    if let chunk, !chunk.isEmpty { collected.append(chunk) }
                    if isComplete || error != nil {
                        if !collected.isEmpty {
                            finish(.success(collected))
                        } else {
                            finish(.failure(error ?? BridgeError.notRunning))
                        }
                    } else {
                        receiveMore()
                    }
                }
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    conn.send(content: payload, completion: .contentProcessed { err in
                        if let err { finish(.failure(err)); return }
                        receiveMore()
                    })
                case .waiting, .failed:
                    // A stale connect.json can point to a port that no longer listens.
                    finish(.failure(BridgeError.notRunning))
                default:
                    break
                }
            }
            // Bound pairing, listing and shutdown at a stale endpoint.
            // Tool calls can span several page loads and user confirmations.
            if let timeout {
                let work = DispatchWorkItem { finish(.failure(BridgeError.notRunning)) }
                deadline = work
                Self.netQueue.asyncAfter(deadline: .now() + timeout, execute: work)
            }
            conn.start(queue: Self.netQueue)
        }

        guard let split = raw.range(of: Data("\r\n\r\n".utf8)),
              let headText = String(data: raw[..<split.lowerBound], encoding: .utf8)
        else { throw BridgeError.badResponse("malformed HTTP reply") }
        var lines = headText.components(separatedBy: "\r\n")
        let statusParts = lines.removeFirst().split(separator: " ")
        let status = statusParts.count >= 2 ? (Int(statusParts[1]) ?? 0) : 0
        var lowered: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            lowered[line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()] =
                line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return HTTPReply(status: status, headers: lowered, body: Data(raw[split.upperBound...]))
    }

    // MARK: - Encoding helpers

    private static func hex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func randomHex(bytes count: Int) -> String {
        hex((0..<count).map { _ in UInt8.random(in: 0...255) })
    }

    private static func hexBytes(_ string: String) -> Data {
        var out = Data()
        var idx = string.startIndex
        while idx < string.endIndex, let next = string.index(idx, offsetBy: 2, limitedBy: string.endIndex) {
            if let byte = UInt8(string[idx..<next], radix: 16) { out.append(byte) }
            idx = next
        }
        return out
    }

    private static func toMCPValue(_ any: Any) -> Value {
        switch any {
        case is NSNull:
            return .null
        case let b as Bool:
            return .bool(b)
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            if floor(n.doubleValue) == n.doubleValue, n.doubleValue >= Double(Int.min), n.doubleValue <= Double(Int.max) {
                return .int(n.intValue)
            }
            return .double(n.doubleValue)
        case let s as String:
            return .string(s)
        case let arr as [Any]:
            return .array(arr.map(toMCPValue))
        case let dict as [String: Any]:
            var obj: [String: Value] = [:]
            for (k, v) in dict { obj[k] = toMCPValue(v) }
            return .object(obj)
        default:
            return .string(String(describing: any))
        }
    }

    private static func fromMCPValue(_ value: Value) -> Any {
        switch value {
        case .null:
            return NSNull()
        case .bool(let b):
            return b
        case .int(let i):
            return i
        case .double(let d):
            return d
        case .string(let s):
            return s
        case .data(_, let d):
            return d.base64EncodedString()
        case .array(let arr):
            return arr.map(fromMCPValue)
        case .object(let dict):
            var out: [String: Any] = [:]
            for (k, v) in dict { out[k] = fromMCPValue(v) }
            return out
        }
    }
}
