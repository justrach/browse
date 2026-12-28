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
