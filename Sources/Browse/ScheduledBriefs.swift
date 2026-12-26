import AppKit
import Combine

/// One timer per application. Read the saved schedule again after every
/// change, including edits made while a different brief is running.
@MainActor
final class ScheduledBriefs {
    static let shared = ScheduledBriefs()

    private weak var browser: Browser?
    private var observers = Set<AnyCancellable>()
    private var timer: Timer?
    private var running: AgentTask?
    private var work: Task<Void, Never>?
    private let runner = BriefCommand()

    func start(for browser: Browser) {
        guard self.browser == nil else { return }
        self.browser = browser
        Publishers.CombineLatest3(browser.prefs.$usesAgent, browser.prefs.$agentTasks, AgentTasks.shared.$all)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.schedule() }
            .store(in: &observers)
        NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            .sink { [weak self] _ in
                guard let self else { return }
                timer?.invalidate()
                work?.cancel()
                runner.stop()
            }
            .store(in: &observers)
    }

    private var enabled: Bool {
        guard let prefs = browser?.prefs else { return false }
        return prefs.usesAgent && prefs.agentTasks && (!Store.testing || !prefs.agentPath.isEmpty)
    }

    private func stillScheduled(_ task: AgentTask) -> Bool {
        enabled && AgentTasks.shared.all.contains {
            $0.id == task.id && $0.prompt == task.prompt && $0.routine == task.routine
        }
    }

    private func schedule(retry: Bool = false) {
        timer?.invalidate()
        timer = nil
        if let running {
            if !stillScheduled(running) {
                work?.cancel()
                runner.stop()
            }
            return
        }
        guard enabled, let next = AgentTasks.shared.all.compactMap({ $0.routine?.nextRun }).min() else { return }
        let fire = retry ? max(next, Date().addingTimeInterval(60)) : next
        let alarm = Timer(fire: fire, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.runNext() }
        }
        timer = alarm
        RunLoop.main.add(alarm, forMode: .common)
    }

    private func runNext() {
        guard running == nil, enabled, let browser else { return }
        guard let task = AgentTasks.shared.claimDue() else {
            schedule(retry: true)
            return
        }
        running = task
        let start = Date()
        let path = browser.prefs.agentPath
        work = Task {
            defer {
                running = nil
                work = nil
                schedule()
            }
            let result: String?
            if let command = await Agent.locate(custom: path), !Task.isCancelled, stillScheduled(task) {
                result = try? await runner.run(command.program, prompt: task.prompt)
            } else {
                result = nil
            }
            guard !Task.isCancelled, stillScheduled(task) else { return }
            var entries = [Agent.Entry(kind: .you, text: task.prompt, at: start, until: start)]
            if let result { entries.append(Agent.Entry(kind: .reply, text: result)) }
            let failure = "This scheduled brief couldn’t finish. Check that graff is up to date and signed in."
            let chat = Chat(id: UUID(), title: task.title, started: start, updated: Date(), entries: entries,
                            failed: result == nil ? failure : nil, named: true, project: "Scheduled briefs", unread: true)
            browser.chats.keep(chat, preserving: browser.agentLoaded ? browser.agent.chatID : nil)
        }
    }
}

/// A one-shot brief never inherits a live session, page, project directory
/// or the browser's tools. Hosted search depends on the configured provider.
@MainActor
final class BriefCommand {
    private var process: Process?

    func stop() {
        if let process, process.isRunning { process.terminate() }
    }

    func run(_ program: URL, prompt: String, timeout: TimeInterval = 180) async throws -> String {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: folder) }
        let config = folder.appendingPathComponent("mcp.json")
        try Data(#"{"mcpServers":{}}"#.utf8).write(to: config)
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GRAFF_") }
        environment["GRAFF_MCP_CONFIG"] = config.path
        environment["GRAFF_NO_PLUGINS"] = "1"
        environment["GRAFF_NO_LOCAL_TOOLS"] = "1"
        environment["GRAFF_AUTO_ISOLATE"] = "0"
        environment["GRAFF_NO_UPDATE_CHECK"] = "1"

        // Older commands may lack the process-wide tool limit. Check before
        // handing over the prompt, and never retry with fewer restrictions.
        let help = try await output(program, arguments: ["--help"], folder: folder, environment: environment, timeout: 10)
        let required = ["--safe", "--no-local-tools", "--max-run-tool-calls", "--no-resume"]
        guard required.allSatisfy({ help.contains($0) }) else { throw CocoaError(.executableLoad) }
        let instructions = """
        Prepare a standalone scheduled brief in Markdown. You have only the submitted text and any \
        provider-hosted web search available. Cite primary sources with links for current facts. \
        Be explicit about missing information or unavailable live search. Do not perform actions.
        """
        return try await output(program, arguments: [
            "--safe", "--no-local-tools", "--no-resume", "--no-orchestrator", "--no-rlm",
            "--no-unharnessed", "--no-telemetry", "--max-run-tool-calls", "0", "--max-tool-calls", "0",
            "--max-model-calls", "3", "--system-prompt", instructions, "-p", "Scheduled brief\n\n" + prompt
        ], folder: folder, environment: environment, timeout: timeout)
    }

    private func output(_ program: URL, arguments: [String], folder: URL, environment: [String: String],
                        timeout: TimeInterval) async throws -> String {
        try Task.checkCancellation()
        let file = folder.appendingPathComponent(UUID().uuidString)
        try Data().write(to: file)
        let handle = try FileHandle(forUpdating: file)
        defer { try? handle.close() }
        let child = Process()
        child.currentDirectoryURL = folder
        child.executableURL = program
        child.arguments = arguments
        child.environment = environment
        child.standardInput = FileHandle.nullDevice
        child.standardOutput = handle
        child.standardError = FileHandle.nullDevice
        try child.run()
        process = child
        defer { process = nil }
        let deadline = Date().addingTimeInterval(timeout)
        while child.isRunning {
            if Task.isCancelled || Date() >= deadline {
                stop()
                if child.isRunning { kill(child.processIdentifier, SIGKILL) }
                throw CancellationError()
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        try Task.checkCancellation()
        try handle.seek(toOffset: 0)
        let limit = 512 * 1024
        guard child.terminationStatus == 0, let data = try handle.read(upToCount: limit + 1),
              data.count <= limit, let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { throw CocoaError(.fileReadUnknown) }
        return text
    }
}
