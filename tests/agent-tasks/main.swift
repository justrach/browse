import Foundation

// This store deliberately has no connection to a browser profile.
enum Store { static func file(_ name: String) -> URL { URL(fileURLWithPath: "/unused/" + name) } }
func expect(_ value: Bool, _ message: String) {
    if !value { fatalError(message) }
}

@main struct Checks {
    @MainActor static func main() throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("browse-tasks-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let file = scratch.appendingPathComponent("tasks.json")
        let tasks = AgentTasks(file: file)
        expect(tasks.all.isEmpty && !FileManager.default.fileExists(atPath: file.path), "Opening a library must not create tasks")
        let prompt = "  \n    Review these terms\nInclude citations and deadlines."
        expect(AgentTask.suggestedTitle(for: prompt) == "Review these terms", "Title included extra lines or whitespace")
        expect(AgentTask.suggestedTitle(for: String(repeating: "日", count: 95)).count == 80, "Title exceeds the editor's limit")
        for (topic, query) in [("law", "renewal"), ("finance", "budget"), ("vendor", "shortlist")] {
            let matches = DiaSkill.suggestions(for: topic, customTasks: [])
            guard let starter = matches.first else { fatalError("Missing $\(topic) starter") }
            expect(!starter.isCustom && starter.slug.contains(query), "Unexpected $\(topic) starter")
            expect(AgentTask.examples.contains { $0.prompt == starter.prompt }, "No matching task library example")
            expect(DiaSkill.suggestions(for: query, customTasks: []).contains(starter), "Cannot find starter by subject")
            expect(DiaSkill.expand("/" + starter.slug, customTasks: []) == nil, "Example registered a slash command")
            let custom = AgentTask(id: UUID(), title: starter.title, prompt: "Use my instructions")
            let customized = DiaSkill.suggestions(for: topic, customTasks: [custom])
            expect(customized.count == 1 && customized.first?.prompt == custom.prompt, "Example displaced a saved task")
        }
        expect(tasks.all.isEmpty && !FileManager.default.fileExists(atPath: file.path), "Previewing a prompt wrote to disk")
        expect(tasks.save(title: "  Compare sources  ", prompt: "  Keep citations.\nMark uncertainty.  "), "Could not save")
        let saved = tasks.all[0]
        let insert = DiaSkill.insertion(in: "Start with my notes.\n$comp")
        expect(insert?.prefix == "Start with my notes.\n" && insert?.query == "comp", "Insertion changed preceding text")
        let choices = DiaSkill.suggestions(for: "comp", customTasks: tasks.all)
        expect(choices.first?.prompt == saved.prompt && choices.contains { $0.slug == "compare" }, "Missing saved or built-in instructions")
        expect(DiaSkill.suggestions(for: "compare", customTasks: tasks.all).first?.slug == "compare", "Exact skill hidden")
        expect(DiaSkill.suggestions(for: "", customTasks: tasks.all).count == 7, "Keyboard and visible rows must agree")
        for text in ["$42", "cost$estimate", "check $cost today", "foo$"] {
            expect(DiaSkill.insertion(in: text) == nil, "Unexpected insertion for ordinary text")
        }
        let reloaded = AgentTasks(file: file)
        expect(reloaded.all == [saved] && saved.title == "Compare sources", "Saved task did not survive reopening")
        expect(saved.mentions("CITATIONS") && !saved.mentions("billing"), "Search did not cover instructions")
        expect(reloaded.save(id: saved.id, title: "Revised", prompt: "Different instructions"), "Could not edit")
        expect(AgentTasks(file: file).all.count == 1 && reloaded.all[0].id == saved.id, "Editing duplicated the task")
        let before = try Data(contentsOf: file)
        expect(!reloaded.save(title: " ", prompt: "Words"), "Blank title accepted")
        expect(!reloaded.save(title: "Long", prompt: String(repeating: "x", count: 6001)), "Oversize instructions accepted")
        expect(try Data(contentsOf: file) == before, "Invalid save altered the file")
        expect(reloaded.remove(saved.id) && AgentTasks(file: file).all.isEmpty, "Removal did not persist")
        let damaged = Data("invalid JSON".utf8)
        try damaged.write(to: file)
        let broken = AgentTasks(file: file)
        expect(broken.trouble != nil, "Unreadable file was silently treated as empty")
        expect(!broken.save(title: "", prompt: ""), "Invalid save unexpectedly worked")
        expect(!broken.save(title: "New", prompt: "New instructions"), "Damaged file was overwritten")
        expect(!broken.remove(UUID()), "Removal overwrote damaged file")
        expect(try Data(contentsOf: file) == damaged, "Damaged file was not preserved")
        let blocked = AgentTasks(file: scratch.appendingPathComponent("missing/tasks.json"))
        try Data("not a directory".utf8).write(to: scratch.appendingPathComponent("missing"))
        expect(!blocked.save(title: "Blocked", prompt: "Instructions"), "Write failure was ignored")
        expect(blocked.all.isEmpty && blocked.trouble != nil, "Failed save published an unsaved task")
        print("PASS prompt naming, work starters, task persistence, editing, search, removal, validation and write-failure recovery")
        try routines(in: scratch)
    }

    @MainActor static func routines(in scratch: URL) throws {
        let iso = ISO8601DateFormatter()
        func at(_ stamp: String) -> Date { iso.date(from: stamp)! }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let friday = at("2026-03-06T14:00:00Z")
        let monday = at("2026-03-09T13:00:00Z")
        func routine(_ cadence: TaskRoutine.Cadence, _ now: Date, hour: Int = 9, minute: Int = 0) -> TaskRoutine {
            TaskRoutine(cadence: cadence, weekday: 2, hour: hour, minute: minute, now: now, calendar: calendar)
        }
        expect(routine(.daily, friday.addingTimeInterval(-1)).nextRun == friday, "Skipped today's occurrence")
        expect(routine(.daily, friday, hour: 0).nextRun == at("2026-03-07T05:00:00Z"), "Midnight was skipped")
        expect(routine(.weekdays, friday).nextRun == monday, "Weekday schedule missed the DST weekend")
        expect(routine(.weekly, monday).nextRun == at("2026-03-16T13:00:00Z"), "Repeated the same Monday")
        let spring = routine(.daily, at("2026-03-08T06:59:59Z"), hour: 2, minute: 30)
        expect(spring.nextRun == at("2026-03-08T07:00:00Z"), "Missing hour did not move forward")
        var fall = routine(.daily, at("2026-11-01T05:00:00Z"), hour: 1, minute: 30)
        expect(fall.nextRun == at("2026-11-01T05:30:00Z"), "Did not use the first repeated hour")
        fall.advance(after: fall.nextRun, calendar: calendar)
        expect(fall.nextRun == at("2026-11-02T06:30:00Z"), "Scheduled a duplicate during the repeated hour")

        let file = scratch.appendingPathComponent("routines.json")
        let id = UUID()
        try Data(#"[{"id":"\#(id)","title":"News","prompt":"Latest headlines"}]"#.utf8).write(to: file)
        let tasks = AgentTasks(file: file)
        expect(tasks.all.count == 1 && tasks.all[0].routine == nil, "A legacy task was scheduled")
        let schedule = routine(.weekly, friday)
        expect(!tasks.setRoutine(id, routine(.daily, friday, hour: 25)), "Accepted an invalid time")
        expect(tasks.setRoutine(id, schedule), "Could not schedule")
        expect(tasks.save(id: id, title: "Brief", prompt: "Latest headlines"), "Could not rename")
        let reloaded = AgentTasks(file: file)
        expect(reloaded.all[0].routine == schedule, "Rename or reload lost the schedule")
        expect(reloaded.claimDue(at: monday.addingTimeInterval(-1)) == nil, "Started too soon")
        let late = at("2026-04-07T15:00:00Z")
        let claimed = reloaded.claimDue(at: late)
        expect(claimed?.id == id && claimed?.routine?.nextRun == TaskRoutine(cadence: .weekly, weekday: 2, hour: 9, minute: 0, now: late).nextRun,
               "Did not advance past missed occurrences")
        expect(AgentTasks(file: file).claimDue(at: late) == nil, "Restart replayed a claimed task")
        expect(reloaded.setRoutine(id, nil) && AgentTasks(file: file).all[0].routine == nil, "Disabling did not persist")
        expect(reloaded.setRoutine(id, schedule) && reloaded.save(id: id, title: "Brief", prompt: "Changed"),
               "Could not edit a scheduled task")
        expect(AgentTasks(file: file).all[0].routine == nil, "Changed instructions kept scheduling approval")
        expect(reloaded.setRoutine(id, schedule), "Could not reschedule")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        expect(reloaded.claimDue(at: monday) == nil && reloaded.all[0].routine == schedule && reloaded.trouble != nil,
               "Claimed work without a durable write")
        print("PASS local calendars, DST, missed runs, durable claims and schedule consent")
    }
}
