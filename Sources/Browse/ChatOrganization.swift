import SwiftUI

/// Present from the list or header so the text field outlives its menu.
struct ChatNamePrompt: Identifiable {
    let chat: Chat
    var newProject = false
    var id: UUID { chat.id }
}

struct ChatNaming: ViewModifier {
    let chats: Chats
    @Binding var prompt: ChatNamePrompt?

    func body(content: Content) -> some View {
        content.sheet(item: $prompt) { request in
            ChatNameEditor(chats: chats, request: request)
        }
    }
}

private struct ChatNameEditor: View {
    let chats: Chats
    let request: ChatNamePrompt
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        let project = request.newProject
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let valid = !trimmed.isEmpty && trimmed.count <= 60 && !trimmed.contains(where: \.isNewline)
        VStack(alignment: .leading, spacing: 12) {
            Text(project ? "Move to project" : "Rename chat")
                .font(.system(size: 16, weight: .semibold))
            TextField(project ? "Project name" : "Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
            Text(project ? "Group chats on this Mac with a name up to 60 characters."
                         : "Leave it empty to use your first question as the title.")
                .font(.system(size: 12))
                .foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(project ? "Move" : "Rename") {
                    if project { chats.move(request.chat.id, to: trimmed) }
                    else {
                        chats.rename(request.chat.id, to: name)
                        if let chat = chats.all.first(where: { $0.id == request.chat.id }),
                           let browser = AgentTools.shared.browser {
                            for tab in browser.tabs where tab.chatID == chat.id {
                                tab.showChat(chat.id, title: chat.title)
                            }
                        }
                    }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(project && !valid)
            }
        }
        .padding(22)
        .frame(width: 364)
        .onAppear {
            name = project ? "" : request.chat.title
            focused = true
        }
    }
}

struct ChatMenu: View {
    let chat: Chat
    let agent: Agent
    @Binding var naming: ChatNamePrompt?
    var inHeading = false

    var body: some View {
        let chats = agent.chats
        Button("Rename…") { naming = ChatNamePrompt(chat: chat) }
        Button(chat.isPinned ? "Unpin" : "Pin to Top") { chats.pin(chat.id, !chat.isPinned) }
        Button(chat.isUnread ? "Mark as Read" : "Mark as Unread") { chats.markUnread(chat.id, !chat.isUnread) }
        Menu("Move to Project") {
            Button("New Project…") { naming = ChatNamePrompt(chat: chat, newProject: true) }
            if chat.project != nil {
                Button("Remove from Project") { chats.move(chat.id, to: nil) }
            }
            let projects = chats.projects
            if !projects.isEmpty {
                Divider()
                ForEach(projects, id: \.self) { project in
                    Button { chats.move(chat.id, to: project) } label: {
                        if project == chat.project { Label(project, systemImage: "checkmark") }
                        else { Text(verbatim: project) }
                    }
                }
            }
        }
        Button(chat.isArchived ? "Restore to Chats" : "Archive Chat") { chats.archive(chat.id, !chat.isArchived) }
        if !inHeading {
            Divider()
            let owner = AgentTools.shared.browser?.loadedAgent(for: chat) ?? agent
            Button("Delete Chat", role: .destructive) { owner.forget(chat) }
                .disabled(chat.id == owner.chatID && !owner.canSwitchChat)
        }
    }
}

/// Keep the history controls out of the way until the first chat is organized.
struct ChatFilters: View {
    @ObservedObject var chats: Chats
    @Binding var filter: ChatFilter

    var body: some View {
        let projects = chats.projects
        let organized = chats.all.contains { $0.isUnread || $0.isArchived } || filter.scope != .chats
        if organized || !projects.isEmpty || filter.project != nil {
            VStack(alignment: .leading, spacing: 8) {
                if !projects.isEmpty {
                    Menu {
                        Button("All projects") { filter.project = nil }
                        Divider()
                        ForEach(projects, id: \.self) { name in
                            Button { filter.project = name } label: {
                                if name == filter.project { Label(name, systemImage: "checkmark") }
                                else { Text(verbatim: name) }
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "folder")
                            Text(verbatim: filter.project ?? "All projects").lineLimit(1)
                            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                        }
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(filter.project == nil ? Palette.muted : Palette.ink)
                        .padding(.horizontal, 6)
                        .frame(height: 23)
                        .contentShape(Rectangle())
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .help("Filter by project")
                }
                if organized {
                    HStack(spacing: 2) {
                        ForEach(ChatFilter.Scope.allCases, id: \.self) { scope in
                            let selected = scope == filter.scope
                            Button { filter.scope = scope } label: {
                                Text(scope.rawValue)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(selected ? Palette.ink : Palette.muted)
                                    .padding(.horizontal, 10)
                                    .frame(height: 26)
                                    .background(selected ? Palette.hover : .clear, in: Capsule())
                                    .contentShape(Capsule())
                            }
                            .buttonStyle(TactilePress())
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                    .animation(Motion.quick, value: filter.scope)
                }
            }
            .onChange(of: projects) { _, available in
                if let project = filter.project, !available.contains(project) { filter.project = nil }
            }
        }
    }
}

struct UnreadMark: View {
    var body: some View {
        Circle().fill(Color.accentColor).frame(width: 7, height: 7)
            .accessibilityLabel("Unread")
    }
}
