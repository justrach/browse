import Foundation
import Combine

/// Local wall-clock time. A skipped time moves to the first available minute,
/// and a repeated time only runs at its first occurrence.
struct TaskRoutine: Codable, Equatable {
    enum Cadence: String, Codable, CaseIterable { case daily, weekdays, weekly }

    var cadence: Cadence
    var weekday: Int
    var hour: Int
    var minute: Int
    var nextRun: Date

    init(cadence: Cadence, weekday: Int, hour: Int, minute: Int,
         now: Date = Date(), calendar: Calendar = .current) {
        self.cadence = cadence
        self.weekday = weekday
        self.hour = hour
        self.minute = minute
        self.nextRun = .distantFuture
        advance(after: now, calendar: calendar)
    }

    fileprivate var valid: Bool {
        (1...7).contains(weekday) && (0...23).contains(hour) && (0...59).contains(minute)
    }

    mutating func advance(after now: Date, calendar: Calendar = .current) {
        nextRun = .distantFuture
        guard valid else { return }
        // Start with today, even after a long sleep. Missed runs never pile up.
        let today = calendar.startOfDay(for: now)
        for offset in 0...7 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: today) else { continue }
            let number = calendar.component(.weekday, from: day)
            if cadence == .weekdays && !(2...6).contains(number) { continue }
            if cadence == .weekly && weekday != number { continue }
            if let date = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day,
                                        matchingPolicy: .nextTime, repeatedTimePolicy: .first),
               date > now {
                nextRun = date
                return
            }
        }
    }
}

/// Instructions somebody chose to keep, separate from conversations and
/// never scheduled or sent just because they are saved.
struct AgentTask: Codable, Identifiable, Equatable {
    let id: UUID
    var title: String
    var prompt: String
    var routine: TaskRoutine? = nil

    func mentions(_ text: String) -> Bool {
        text.isEmpty || title.localizedCaseInsensitiveContains(text) || prompt.localizedCaseInsensitiveContains(text)
    }

    static func suggestedTitle(for prompt: String) -> String {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(text.split(whereSeparator: \.isNewline).first?.prefix(80) ?? "")
    }

    struct WorkStarter: Identifiable {
        let id: UUID
        let field: String
        let icon: String
        let title: String
        let detail: String
        let prompt: String

        var task: AgentTask { AgentTask(id: id, title: field + " · " + title, prompt: prompt) }
    }

    static let workStarters: [WorkStarter] = [
        WorkStarter(
            id: UUID(uuidString: "CC001001-0000-4000-8000-000000000004")!,
            field: "Law", icon: "scalemass", title: "Contract renewal",
            detail: "Compare two contracts clause by clause. See which fees, commitments and notice periods changed, with links to the original wording.",
            prompt: "Compare the current contract with the proposed renewal. Ask me for any missing documents first. Make a table of changes to fees, minimum commitments, renewal dates and notice periods. Cite the clause and link to the source for each change. Flag missing terms and list questions for counsel."
        ),
        WorkStarter(
            id: UUID(uuidString: "CC001001-0000-4000-8000-000000000005")!,
            field: "Finance", icon: "chart.bar", title: "Budget variance",
            detail: "Find where spending diverged from the budget. Trace the largest differences to their sources and flag figures that need checking.",
            prompt: "Compare actual spending with the budget for the same period and currency. Ask me for any missing figures first. Show each variance in amount and percent, flag zero budgets and reconcile the totals. Link each figure to its source. Rank the biggest differences and separate documented causes from open questions."
        ),
        WorkStarter(
            id: UUID(uuidString: "CC001001-0000-4000-8000-000000000006")!,
            field: "Operations", icon: "list.bullet.clipboard", title: "Vendor shortlist",
            detail: "Compare quotes on annual cost, setup fees and support. Get a shortlist with a follow-up question for each vendor.",
            prompt: "Compare the vendor proposals I attach. Ask about missing proposals, must-haves and team size first. Put annual costs, setup fees, commitments and support terms in a table. Link each finding to its source and flag any gaps. Shortlist the best fits and draft a question for each vendor."
        )
    ]
    static let workExamples = workStarters.map(\.task)

    static let examples: [AgentTask] = [
        AgentTask(id: UUID(uuidString: "CC001001-0000-4000-8000-000000000001")!, title: "Compare options", prompt: "Help me compare options. Ask what I am choosing between and which criteria matter. Use current primary sources, link to the evidence, and explain trade-offs and anything still uncertain."),
        AgentTask(id: UUID(uuidString: "CC001001-0000-4000-8000-000000000002")!, title: "Check the evidence", prompt: "Help me check a claim. Ask which claim I want to investigate, then find independent primary sources. Separate what the evidence supports from assumptions, and include source links."),
        AgentTask(id: UUID(uuidString: "CC001001-0000-4000-8000-000000000003")!, title: "Turn a page into next steps", prompt: "Read the attached page and suggest practical next steps. Separate required actions from suggestions, preserve relevant source links, and ask about missing context. Prepare a plan for me to review before taking any actions.")
    ] + workExamples
}

@MainActor
final class AgentTasks: ObservableObject {
    static let shared = AgentTasks()

    @Published private(set) var all: [AgentTask] = []
    @Published private(set) var trouble: String?
    private let file: URL
    private var unreadable = false

    init(file: URL = Store.file("agent-tasks.json")) {
        self.file = file
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do { all = try JSONDecoder().decode([AgentTask].self, from: Data(contentsOf: file)) }
        catch {
            unreadable = true
            trouble = "Saved tasks could not be read. The original file has been kept."
        }
    }

    /// Write before publishing: a failed save leaves both the list and its
    /// editor intact, rather than promising that words have been kept.
    @discardableResult
    func save(id: UUID? = nil, title: String, prompt: String) -> Bool {
        guard !unreadable else { return false }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !prompt.isEmpty, title.count <= 80, prompt.count <= 6_000 else {
            trouble = "Give the task a name and instructions: up to 80 and 6,000 characters."
            return false
        }
        var next = all
        var task = AgentTask(id: id ?? UUID(), title: title, prompt: prompt)
        if let at = next.firstIndex(where: { $0.id == task.id }) {
            // Approval to run automatically applies only to the reviewed text.
            if next[at].prompt == prompt { task.routine = next[at].routine }
            next[at] = task
        } else {
            guard next.count < 100 else { trouble = "You can keep up to 100 tasks. Remove one before adding another."; return false }
            next.insert(task, at: 0)
        }
        return write(next)
    }

    @discardableResult
    func remove(_ id: UUID) -> Bool { write(all.filter { $0.id != id }) }

    @discardableResult
    func setRoutine(_ id: UUID, _ routine: TaskRoutine?) -> Bool {
        guard let at = all.firstIndex(where: { $0.id == id }), routine?.valid != false else { return false }
        var next = all
        next[at].routine = routine
        return write(next)
    }

    /// Commit the next occurrence before starting work so a relaunch can't
    /// submit the same brief twice.
    func claimDue(at now: Date = Date()) -> AgentTask? {
        let due = all.compactMap { task -> (task: AgentTask, routine: TaskRoutine)? in
            guard let routine = task.routine, routine.valid, routine.nextRun <= now else { return nil }
            return (task, routine)
        }
        guard var first = due.min(by: { $0.routine.nextRun < $1.routine.nextRun }) else { return nil }
        first.routine.advance(after: now)
        guard setRoutine(first.task.id, first.routine) else { return nil }
        first.task.routine = first.routine
        return first.task
    }

    private func write(_ next: [AgentTask]) -> Bool {
        // A damaged file is never overwritten by an apparently empty list.
        guard !unreadable else { return false }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(next).write(to: file, options: .atomic)
            all = next
            trouble = nil
            return true
        } catch {
            trouble = "Could not save tasks on this Mac. Try again after checking disk access."
            return false
        }
    }
}
