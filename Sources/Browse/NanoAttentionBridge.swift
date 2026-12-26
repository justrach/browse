import Foundation

/// The running CodeGraff engine owns the model, Metal worker and credentials.
/// Its bundled MCP client can ask that engine for one chat on this Mac.
@MainActor
final class NanoAttentionBridge {
    private typealias Object = [String: Any]

    private enum Failure: LocalizedError {
        case unavailable, missing, invalid, failed, input, timeout, tooLong

        var errorDescription: String? {
            switch self {
            case .unavailable: return "Open CodeGraff on this Mac and try again."
            case .missing: return "Start this model in CodeGraff › Settings › Agents › NanoAttention."
            case .invalid: return "Unexpected response from CodeGraff. Check for an app update."
            case .failed: return "NanoAttention couldn’t finish. Check the Browse chat in CodeGraff."
            case .input: return "NanoAttention requested input. Check the Browse chat in CodeGraff."
            case .timeout: return "CodeGraff took too long to respond. Check the Browse chat in CodeGraff."
            case .tooLong: return "This message is too long for CodeGraff. Shorten it and try again."
            }
        }
    }

    private let program: URL
    private let folder: URL
    private let timeout: TimeInterval
    private var pipe: AcpPipe?
    private var requestID = 0
    private var pending: CheckedContinuation<Object, Error>?
    private var cancelled = false
    private var creating = false
    private var interrupting = false

    init(program: URL, folder: URL, timeout: TimeInterval = 600) {
        self.program = program
        self.folder = folder
        self.timeout = timeout
    }

    func models() async throws -> [String] {
        try await session { try await catalog() }
    }

    func ask(model: String, prompt: String) async throws -> String {
        try await session {
            // The person can stop or switch the worker while the picker is open.
            guard try await catalog().contains(model) else { throw Failure.missing }
            try checkCancellation()
            creating = true
            let result = try await tool("create_chat", [
                "harness": "graff", "model": model, "title": "Browse",
                "cwd": folder.path, "sandbox": "read-only", "prompt": prompt, "wait": false
            ])
            creating = false
            guard let chat = result["chatId"] as? String, UUID(uuidString: chat) != nil else {
                throw Failure.invalid
            }
            do {
                guard result["harness"] as? String == "graff", result["model"] as? String == model else {
                    throw Failure.invalid
                }
                return try await reply(in: chat)
            } catch {
                // Closing the MCP process alone doesn't stop an engine-owned turn.
                interrupting = true
                _ = try? await tool("interrupt_chat", ["chat": chat], limit: 3)
                throw error
            }
        }
    }

    func cancel() {
        guard pipe != nil else { return }
        cancelled = true
        // Once create_chat has been sent, wait for its id so the interrupt
        // reaches exactly this chat. Never resend a cancelled prompt.
        if !creating && !interrupting { finish(.failure(CancellationError())) }
    }

    private func checkCancellation() throws {
        if cancelled || Task.isCancelled { throw CancellationError() }
    }

    private func catalog() async throws -> [String] {
        let result = try await tool("list_models", ["harness": "graff"])
        try checkCancellation()
        guard result["harness"] as? String == "graff", let rows = result["models"] as? [Object] else {
            throw Failure.invalid
        }
        var seen = Set<String>()
        return rows.compactMap { row in
            guard let id = row["id"] as? String,
                  id.range(of: #"\Ananoattention/[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}\z"#,
                           options: .regularExpression) != nil,
                  seen.insert(id).inserted else { return nil }
            return id
        }
    }

    private func reply(in chat: String) async throws -> String {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var empty = 0
        while true {
            try checkCancellation()
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { throw Failure.timeout }
            let result = try await tool("wait_for_turn", [
                "chat": chat, "timeout_secs": max(1, Int(min(30, remaining)))
            ], limit: min(40, remaining))
            try checkCancellation()
            guard result["chatId"] as? String == chat, let turn = result["turn"] as? Object else {
                throw Failure.invalid
            }
            switch turn["outcome"] as? String {
            case "completed":
                guard var replies = turn["replies"] as? [Object] else { throw Failure.failed }
                if turn["repliesTruncated"] as? Bool == true {
                    replies = try await fullReplies(replies, in: chat)
                    try checkCancellation()
                }
                let text = replies.compactMap { item in
                    item["role"] as? String == "assistant" ? item["text"] as? String : nil
                }.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { return text }
                // The engine's first session snapshot can precede the queued run.
                empty += 1
                guard replies.isEmpty, empty < 6 else { throw Failure.failed }
            case "timedOut": break
            case "awaitingInput": throw Failure.input
            case "errored": throw Failure.failed
            default: throw Failure.invalid
            }
            try await Task.sleep(for: .milliseconds(200))
        }
    }

    // wait_for_turn keeps only the last 16 KiB. Recover just the messages
    // it identified, even if someone continued this chat in CodeGraff.
    private func fullReplies(_ replies: [Object], in chat: String) async throws -> [Object] {
        let result = try await tool("read_chat", [
            "chat": chat, "include_tools": false, "include_reasoning": false
        ])
        guard result["chatId"] as? String == chat, let messages = result["messages"] as? [Object] else {
            throw Failure.invalid
        }
        return try replies.map { reply in
            guard let id = reply["id"] as? String, !id.isEmpty,
                  let full = messages.first(where: { $0["id"] as? String == id }) else {
                throw Failure.failed
            }
            return full
        }
    }

    private func session<T>(_ operation: () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        guard pipe == nil else { throw Failure.unavailable }
        // A launch from another agent must never inherit that agent's chat
        // identity, IPC credentials, profile or alternate engine destination.
        let environment = ProcessInfo.processInfo.environment.filter {
            ["HOME", "PATH", "USER", "LANG", "TMPDIR"].contains($0.key)
        }
        let client = AcpPipe(program: program, arguments: ["mcp"], environment: environment, folder: folder)
        pipe = client
        defer {
            client.stop()
            pipe = nil
            creating = false
            interrupting = false
            cancelled = false
        }
        client.onMessage = { [weak self, weak client] frame in
            guard let self, let client, self.pipe === client,
                  frame["id"] as? Int == self.requestID, frame["method"] == nil else { return }
            if let result = frame["result"] as? Object, frame["error"] == nil {
                self.finish(.success(result))
            } else {
                self.finish(.failure(Failure.invalid))
            }
        }
        client.onExit = { [weak self, weak client] _, _ in
            guard let self, let client, self.pipe === client else { return }
            self.finish(.failure(Failure.unavailable))
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try client.start()
        } catch { throw Failure.unavailable }
        return try await withTaskCancellationHandler {
            do {
                let version = "2025-06-18"
                let hello = try await request("initialize", [
                    "protocolVersion": version, "capabilities": Object(),
                    "clientInfo": ["name": "browse", "version": "1"]
                ], limit: min(timeout, 10))
                guard hello["protocolVersion"] as? String == version else { throw Failure.invalid }
                client.send(["jsonrpc": "2.0", "method": "notifications/initialized"])
                return try await operation()
            } catch {
                try checkCancellation()
                throw error
            }
        } onCancel: { [weak self, weak client] in
            Task { @MainActor in
                if let client, self?.pipe === client { self?.cancel() }
            }
        }
    }

    private func tool(_ name: String, _ arguments: Object, limit: TimeInterval? = nil) async throws -> Object {
        let result = try await request("tools/call", ["name": name, "arguments": arguments],
                                       limit: limit ?? min(timeout, 20))
        guard result["isError"] as? Bool != true else {
            throw name == "list_models" ? Failure.unavailable : Failure.failed
        }
        guard let content = result["structuredContent"] as? Object else { throw Failure.invalid }
        return content
    }

    private func request(_ method: String, _ params: Object, limit: TimeInterval) async throws -> Object {
        if !interrupting { try checkCancellation() }
        guard let pipe, pipe.isRunning else { throw Failure.unavailable }
        requestID += 1
        let id = requestID
        guard pipe.send(["jsonrpc": "2.0", "id": id, "method": method, "params": params]) else {
            throw Failure.tooLong
        }
        let timer = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(limit)) } catch { return }
            if self?.requestID == id { self?.finish(.failure(Failure.timeout)) }
        }
        defer { timer.cancel() }
        return try await withCheckedThrowingContinuation { pending = $0 }
    }

    private func finish(_ result: Result<Object, Error>) {
        let reply = pending
        pending = nil
        reply?.resume(with: result)
    }
}
