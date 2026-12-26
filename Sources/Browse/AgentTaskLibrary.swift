import SwiftUI

/// A small library, explicitly opened: choosing an instruction puts words
/// in the composer, where the person can change the context and send them.
struct AgentTaskLibrary: View {
    @ObservedObject var agent: Agent
    @ObservedObject var tasks: AgentTasks
    let focus: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var looking = ""
    @State private var editing: Bool
    @State private var editingID: UUID?
    @State private var name: String
    @State private var instructions: String
    @State private var removing: AgentTask?
    @State private var scheduling: UUID?

    init(agent: Agent, tasks: AgentTasks, focus: @escaping () -> Void, prompt: String? = nil) {
        self.agent = agent
        self.tasks = tasks
        self.focus = focus
        _editing = State(initialValue: prompt != nil)
        _name = State(initialValue: AgentTask.suggestedTitle(for: prompt ?? ""))
        _instructions = State(initialValue: prompt ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let scheduling, let task = tasks.all.first(where: { $0.id == scheduling }) {
                BriefScheduleEditor(task: task) { routine in
                    if tasks.setRoutine(task.id, routine) { self.scheduling = nil }
                } cancel: {
                    self.scheduling = nil
                }
            } else {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(editing ? "Save a task" : "Task library").font(.system(size: 19, weight: .semibold))
                        Text(editing ? "Saves text only. Attach pages or files when you use the task."
                                     : "Add instructions to a draft or schedule a recurring brief.")
                            .font(.system(size: 12)).foregroundStyle(Palette.muted)
                    }
                    Spacer()
                    Button(editing ? "Cancel" : "Done") { dismiss() }.keyboardShortcut(.cancelAction)
                }
                if editing { editor } else { library }
            }
            if let trouble = tasks.trouble {
                Text(trouble).font(.system(size: 12)).foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(24)
        .foregroundStyle(Palette.ink)
        .frame(width: 540, height: 530)
        .background(Palette.ground)
        .alert("Remove saved task?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { task in
            Button("Remove", role: .destructive) { tasks.remove(task.id); removing = nil }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: { task in Text("“\(task.title)” will be removed from your library. Conversations and drafts stay as they are.") }
    }

    private var library: some View {
        VStack(spacing: 12) {
            TextField("Search tasks", text: $looking).textFieldStyle(.roundedBorder)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    let query = looking.trimmingCharacters(in: .whitespacesAndNewlines)
                    let saved = tasks.all.filter { $0.mentions(query) }
                    let examples = AgentTask.examples.filter { $0.mentions(query) }
                    if !saved.isEmpty {
                        caption("Your tasks")
                        ForEach(saved) { row($0, saved: true) }
                    } else if query.isEmpty {
                        Text("Save a question you use often, or adapt an example below.")
                            .font(.system(size: 12)).foregroundStyle(Palette.muted)
                    }
                    if !examples.isEmpty {
                        caption("Examples")
                        ForEach(examples) { row($0, saved: false) }
                    }
                    if saved.isEmpty && examples.isEmpty {
                        Text("No tasks match your search.").font(.system(size: 13)).foregroundStyle(Palette.muted)
                            .padding(.vertical, 24)
                    }
                }.padding(.vertical, 4)
            }
            HStack {
                Button("New task") { edit(nil) }
                Button("Save current draft") {
                    edit(nil)
                    instructions = agent.draft
                    name = AgentTask.suggestedTitle(for: agent.draft)
                }.disabled(agent.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Spacer()
                Text("Saved on this Mac").font(.system(size: 11)).foregroundStyle(Palette.muted)
            }
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Name").font(.system(size: 12, weight: .medium))
            TextField("For example, Weekly reading notes", text: $name).textFieldStyle(.roundedBorder)
            Text("Instructions").font(.system(size: 12, weight: .medium))
            TextEditor(text: $instructions).font(.system(size: 13))
                .scrollContentBackground(.hidden)
                .padding(8).background(Palette.wash, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityLabel("Task instructions")
            Text("Name: \(name.count)/80 · Instructions: \(instructions.count)/6,000")
                .font(.system(size: 11)).foregroundStyle(Palette.muted)
            if let existing = tasks.all.first(where: { $0.id == editingID }), existing.routine != nil {
                Label("Changing the instructions stops the schedule. Review and schedule the new version after saving.",
                      systemImage: "calendar.badge.exclamationmark")
                    .font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Back") { editing = false }
                Spacer()
                Button("Save task") {
                    if tasks.save(id: editingID, title: name, prompt: instructions) { editing = false }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.count > 80 || instructions.count > 6_000)
            }
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Palette.muted)
    }

    private func row(_ task: AgentTask, saved: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(task.title).font(.system(size: 13, weight: .medium))
                Spacer()
                Menu {
                    Button(saved ? "Edit…" : "Customize…") { edit(task, copy: !saved) }
                    if saved { Button("Remove…", role: .destructive) { removing = task } }
                } label: { Image(systemName: "ellipsis") }
                .menuIndicator(.hidden).menuStyle(.borderlessButton)
                .fixedSize().accessibilityLabel("Options for \(task.title)")
            }
            Text(task.prompt).font(.system(size: 12)).foregroundStyle(Palette.muted).lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Button("Add to draft") {
                    agent.prepareDraft(task.prompt)
                    dismiss()
                    focus()
                }
                .disabled(agent.waitingForTab || agent.asking != nil || agent.composer.editingQueueID != nil)
                .help(agent.draft.isEmpty ? "Prepare editable instructions without sending" : "Append instructions to your existing draft")
                if saved {
                    Spacer()
                    Button { scheduling = task.id } label: {
                        if let routine = task.routine {
                            Label("Next · \(routine.nextRun.formatted(date: .abbreviated, time: .shortened))",
                                  systemImage: "calendar.badge.clock")
                        } else {
                            Label("Schedule…", systemImage: "calendar.badge.plus")
                        }
                    }
                    .help(task.routine == nil ? "Schedule a recurring brief" : "Edit or stop this schedule")
                }
            }
        }
        .padding(12).background(Palette.wash, in: RoundedRectangle(cornerRadius: 12))
    }

    private func edit(_ task: AgentTask?, copy: Bool = false) {
        editingID = copy ? nil : task?.id
        name = task?.title ?? ""
        instructions = task?.prompt ?? ""
        editing = true
    }
}

private struct BriefScheduleEditor: View {
    let task: AgentTask
    let save: (TaskRoutine?) -> Void
    let cancel: () -> Void
    @State private var cadence: TaskRoutine.Cadence
    @State private var weekday: Int
    @State private var time: Date

    init(task: AgentTask, save: @escaping (TaskRoutine?) -> Void, cancel: @escaping () -> Void) {
        self.task = task
        self.save = save
        self.cancel = cancel
        let schedule = task.routine
        _cadence = State(initialValue: schedule?.cadence ?? .weekly)
        _weekday = State(initialValue: schedule?.weekday ?? 2)
        let clock = Calendar.current.date(bySettingHour: schedule?.hour ?? 9, minute: schedule?.minute ?? 0,
                                          second: 0, of: Date(timeIntervalSinceReferenceDate: 0))
        _time = State(initialValue: clock ?? Date())
    }

    private func schedule(at now: Date) -> TaskRoutine {
        let calendar = Calendar.current
        return TaskRoutine(cadence: cadence, weekday: weekday,
                           hour: calendar.component(.hour, from: time), minute: calendar.component(.minute, from: time),
                           now: now, calendar: calendar)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Recurring brief").font(.system(size: 19, weight: .semibold))
            Text(verbatim: task.title).font(.system(size: 13, weight: .medium)).lineLimit(2)
            ScrollView {
                Text(verbatim: task.prompt)
                    .font(.system(size: 13))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .frame(maxHeight: .infinity)
            .background(Palette.wash, in: RoundedRectangle(cornerRadius: 10))
            Picker("Repeat", selection: $cadence) {
                Text("Daily").tag(TaskRoutine.Cadence.daily)
                Text("Weekdays").tag(TaskRoutine.Cadence.weekdays)
                Text("Weekly").tag(TaskRoutine.Cadence.weekly)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            HStack(spacing: 14) {
                if cadence == .weekly {
                    Picker("On", selection: $weekday) {
                        ForEach(1...7, id: \.self) { day in
                            Text(verbatim: Calendar.current.weekdaySymbols[day - 1]).tag(day)
                        }
                    }
                    .fixedSize()
                }
                DatePicker("At", selection: $time, displayedComponents: .hourAndMinute)
                    .datePickerStyle(.stepperField)
                Spacer()
                Text("Local time").foregroundStyle(Palette.muted)
            }
            TimelineView(.everyMinute) { context in
                let next = schedule(at: context.date).nextRun
                Label("Next brief · \(next.formatted(date: .abbreviated, time: .shortened))",
                      systemImage: "calendar.badge.clock")
                    .font(.system(size: 13, weight: .medium))
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Browse must be open. If you miss several runs, Browse catches up once when it reopens. Each brief arrives as an unread chat.")
                Text("Each run uses graff’s default model even if your chat uses another model. Credits may apply. Web search depends on your provider. Tabs, attachments and local tools are excluded.")
                Text("The text above goes to graff as a command-line argument. Keep secrets out of it.")
            }
            .font(.system(size: 12))
            .foregroundStyle(Palette.muted)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                if task.routine != nil {
                    Button("Stop schedule", role: .destructive) { save(nil) }
                }
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button(task.routine == nil ? "Schedule brief" : "Save schedule") { save(schedule(at: Date())) }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}
