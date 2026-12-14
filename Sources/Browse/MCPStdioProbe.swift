import Foundation

/// A short-lived, independent connection. Never forward the browser's credentials
/// to a local command, or show its output (including stderr) in Settings.
enum MCPStdioProbe {
    private typealias Failure = MCPServerProbe.Failure

    static func run(_ server: AgentMCPServer) async throws -> Int {
        guard server.transport == .stdio, server.endpoint.hasPrefix("/") else { throw Failure.launch }
        let input = Pipe(), output = Pipe()
        // A server may quit before the first write, or stay silent forever.
        // Never block a worker thread or change SIGPIPE handling for the app.
        let writer = input.fileHandleForWriting.fileDescriptor
        let reader = output.fileHandleForReading.fileDescriptor
        guard fcntl(writer, F_SETNOSIGPIPE, 1) == 0,
              fcntl(writer, F_SETFL, O_NONBLOCK) == 0,
              fcntl(reader, F_SETFL, O_NONBLOCK) == 0 else { throw Failure.launch }
        try Task.checkCancellation()
        let pid = try launch(server, input: input.fileHandleForReading.fileDescriptor,
                             output: output.fileHandleForWriting.fileDescriptor)
        defer {
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
            stop(pid)
        }
        try? input.fileHandleForReading.close()
        try? output.fileHandleForWriting.close()

        var pending = Data()
        var remaining = MCPServerProbe.byteLimit
        return try await MCPServerProbe.handshake { message, id, _ in
            try Task.checkCancellation()
            var line = message
            line.append(0x0a)
            while !line.isEmpty {
                let written = line.withUnsafeBytes { Darwin.write(writer, $0.baseAddress, $0.count) }
                if written == -1 && (errno == EAGAIN || errno == EINTR) {
                    try await Task.sleep(for: .milliseconds(10))
                    continue
                }
                guard written > 0 else { throw Failure.closed }
                line.removeFirst(written)
            }
            guard let id else { return Data() }

            var bytes = [UInt8](repeating: 0, count: 8192)
            var start = pending.startIndex
            while true {
                try Task.checkCancellation()
                while let end = pending[start...].firstIndex(of: 0x0a) {
                    let reply = pending[..<end]
                    pending.removeSubrange(...end)
                    start = pending.startIndex
                    if !reply.isEmpty, try MCPServerProbe.matches(reply, id: id) { return reply }
                }
                start = pending.endIndex
                let count = Darwin.read(reader, &bytes, bytes.count)
                if count == -1 && (errno == EAGAIN || errno == EINTR) {
                    try await Task.sleep(for: .milliseconds(10))
                    continue
                }
                guard count > 0 else { throw Failure.closed }
                remaining -= count
                guard remaining >= 0 else { throw Failure.oversized }
                pending.append(contentsOf: bytes.prefix(count))
            }
        }
    }

    /// Create our own process group atomically. Unlike Process, posix_spawn
    /// lets us postpone reaping a launcher that exits before its helpers.
    private static func launch(_ server: AgentMCPServer, input: Int32, output: Int32) throws -> pid_t {
        var attributes: posix_spawnattr_t?
        var actions: posix_spawn_file_actions_t?
        guard posix_spawnattr_init(&attributes) == 0 else { throw Failure.launch }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw Failure.launch }
        defer { posix_spawn_file_actions_destroy(&actions) }
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            guard posix_spawn_file_actions_addchdir(&actions, NSHomeDirectory()) == 0 else { throw Failure.launch }
        } else {
            guard posix_spawn_file_actions_addchdir_np(&actions, NSHomeDirectory()) == 0 else { throw Failure.launch }
        }
        #else
        guard posix_spawn_file_actions_addchdir_np(&actions, NSHomeDirectory()) == 0 else { throw Failure.launch }
        #endif
        let flags = Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)
        guard posix_spawnattr_setflags(&attributes, flags) == 0,
              posix_spawnattr_setpgroup(&attributes, 0) == 0,
              posix_spawn_file_actions_adddup2(&actions, input, STDIN_FILENO) == 0,
              posix_spawn_file_actions_adddup2(&actions, output, STDOUT_FILENO) == 0,
              posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0
        else { throw Failure.launch }

        var environment = ProcessInfo.processInfo.environment.filter {
            ["HOME", "USER", "TMPDIR", "LANG", "PATH"].contains($0.key)
        }
        environment["PATH"] = (environment["PATH"] ?? "/usr/bin:/bin") + ":/opt/homebrew/bin:/usr/local/bin"
        var argv = ([server.endpoint] + server.arguments).map { strdup($0) }
        var envp = environment.map { strdup("\($0.key)=\($0.value)") }
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        guard !argv.contains(nil), !envp.contains(nil) else { throw Failure.launch }
        argv.append(nil)
        envp.append(nil)
        var pid: pid_t = 0
        guard posix_spawn(&pid, server.endpoint, &actions, &attributes, &argv, &envp) == 0,
              pid > 1 else { throw Failure.launch }
        return pid
    }

    private static func stop(_ pid: pid_t) {
        // Until waitpid reaps our child its pid cannot be reused, even when
        // the launcher has exited and only its helpers need the signal.
        killpg(pid, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.25) {
            killpg(pid, SIGKILL)
            while waitpid(pid, nil, 0) == -1 && errno == EINTR {}
        }
    }
}
