import Foundation

// All child processes are copies of this test binary.
@main struct Checks {
    static func main() async throws {
        alarm(25)
        if CommandLine.arguments.count > 1 {
            try mock()
            return
        }
        precondition(getenv("BROWSE_TEST_TOKEN") != nil)
        let cases: [(String, Result<Int, MCPServerProbe.Failure>)] = [
            ("list", .success(1)), ("close", .failure(.closed)), ("broken-pipe", .failure(.closed)),
            ("invalid", .failure(.invalid)),
            ("oversized", .failure(.oversized)), ("silent", .failure(.timeout))
        ]
        for (mode, expected) in cases {
            let result = await MCPServerProbe.check(server(mode), timeout: mode == "silent" ? .milliseconds(300) : .seconds(3))
            precondition(result == expected, "Unexpected result for \(mode): \(result)")
        }
        var missing = server("list")
        missing.endpoint += ".missing"
        let missingResult = await MCPServerProbe.check(missing)
        precondition(missingResult == .failure(.launch))

        for mode in ["hang", "launcher-exits", "launcher-waits"] {
            try await checkCancellation(mode)
        }
        print("PASS MCP stdio handshake, arguments, environment, launch failure, EOF, broken pipe, invalid reply, size limit, timeout, cancellation and launcher cleanup")
    }

    static func checkCancellation(_ mode: String) async throws {
        let ownGroup = getpgrp()
        let pidFile = CommandLine.arguments[0] + "." + mode + ".pid"
        let check = Task { try await MCPStdioProbe.run(server(mode, pidFile)) }
        for _ in 0..<300 where !FileManager.default.fileExists(atPath: pidFile) {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard let pid = pid_t(try String(contentsOfFile: pidFile, encoding: .utf8)), pid > 1 else {
            fatalError("Expected a live child")
        }
        let group = getpgid(pid)
        precondition(group > 1 && group != ownGroup, "Probe must have an isolated group")
        if mode != "hang" {
            precondition(group != pid, "Server must inherit its launcher's group")
            if mode == "launcher-waits" { precondition(kill(group, 0) == 0) }
        }
        check.cancel()
        do {
            _ = try await check.value
            fatalError("Unexpected success after cancellation")
        } catch is CancellationError {}
        for _ in 0..<300 where kill(pid, 0) == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(kill(pid, 0) == -1 && errno == ESRCH, "Child still running for \(mode)")
        precondition(getpgrp() == ownGroup && killpg(ownGroup, 0) == 0)
    }

    static func server(_ mode: String, _ path: String = "") -> AgentMCPServer {
        AgentMCPServer(name: "mock", transport: .stdio, endpoint: CommandLine.arguments[0],
                       arguments: [mode, "two words", "$HOME", path])
    }

    static func mock() throws {
        let args = CommandLine.arguments
        guard args.count == 5, args[2] == "two words", args[3] == "$HOME",
              getenv("BROWSE_TEST_TOKEN") == nil else { exit(1) }
        if args[1].hasPrefix("launcher-") {
            // Unlike Process, default spawn attributes keep the launcher's group.
            var child = args
            child[1] = args[1] == "launcher-exits" ? "orphan" : "hang"
            let argv = child.map { strdup($0) } + [nil]
            defer { argv.forEach { free($0) } }
            var pid: pid_t = 0
            guard posix_spawn(&pid, args[0], nil, nil, argv, environ) == 0 else { exit(1) }
            if args[1] == "launcher-waits" { sleep(10) }
            return
        }
        let request = try receive("initialize")
        switch args[1] {
        case "close": return
        case "silent": sleep(10)
        case "invalid": FileHandle.standardOutput.write(Data("invalid JSON\n".utf8))
        case "hang", "orphan":
            signal(SIGTERM, SIG_IGN)
            // Publish readiness only once the original launcher has exited.
            if args[1] == "orphan" {
                while getppid() == getpgrp() { usleep(10_000) }
            }
            try String(getpid()).write(toFile: args[4], atomically: true, encoding: .utf8)
            sleep(10)
        case "oversized":
            FileHandle.standardOutput.write(Data(repeating: 65, count: MCPServerProbe.byteLimit + 1))
        default:
            guard let params = request["params"] as? [String: Any],
                  let version = params["protocolVersion"] as? String else { exit(1) }
            if args[1] == "broken-pipe" { close(STDIN_FILENO) }
            try reply(request, ["protocolVersion": version, "capabilities": ["tools": [:]],
                                "serverInfo": ["name": "mock", "version": "1"]])
            if args[1] == "broken-pipe" { sleep(10); return }
            let notification = try receive("notifications/initialized")
            guard notification["id"] == nil else { exit(1) }
            let list = try receive("tools/list")
            FileHandle.standardOutput.write(Data("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/tools/list_changed\"}\n".utf8))
            try reply(list, ["tools": [["name": "sample", "description": String(repeating: "x", count: 32_768)]]])
        }
    }

    static func receive(_ method: String) throws -> [String: Any] {
        guard let line = readLine(),
              let message = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              message["jsonrpc"] as? String == "2.0", message["method"] as? String == method else { exit(1) }
        return message
    }

    static func reply(_ request: [String: Any], _ result: [String: Any]) throws {
        guard let id = request["id"] as? Int else { exit(1) }
        let message: [String: Any] = ["jsonrpc": "2.0", "id": id, "result": result]
        var line = try JSONSerialization.data(withJSONObject: message)
        line.append(10)
        FileHandle.standardOutput.write(line)
    }
}
