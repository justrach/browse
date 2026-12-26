import SwiftUI

/// The title follows renames and pins from either the header or history.
struct ChatHeading: View {
    @ObservedObject var agent: Agent
    @ObservedObject var chats: Chats
    let announce: (String) -> Void
    @State private var naming: ChatNamePrompt?

    var body: some View {
        let chat = chats.all.first { $0.id == agent.chatID }
        let title = chat?.title ?? agent.title
        Group {
            if let chat {
                Menu {
                    ChatMenu(chat: chat, agent: agent, naming: $naming, inHeading: true)
                    Divider()
                    Button("Copy conversation as Markdown", action: copyConversation)
                } label: {
                    HStack(spacing: 6) {
                        if chat.isUnread { UnreadMark() }
                        if chat.isArchived {
                            Image(systemName: "archivebox")
                                .font(.system(size: 12))
                                .foregroundStyle(Palette.muted)
                                .accessibilityLabel("Archived")
                        } else if chat.isPinned {
                            Image(systemName: "pin.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(Palette.muted)
                        }
                        let name = title.isEmpty ? "Untitled" : title
                        ViewThatFits(in: .horizontal) {
                            if let project = chat.project {
                                HStack(spacing: 6) {
                                    Text(verbatim: project).foregroundStyle(Palette.muted)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 9, weight: .medium))
                                        .foregroundStyle(Palette.muted)
                                    Text(verbatim: name)
                                }
                                .fixedSize()
                            }
                            Text(verbatim: name)
                        }
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Palette.muted)
                    }
                    .frame(height: 28)
                    .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .help(chat.isArchived ? "Archived · Restore or send a reply to return to Chats" :
                      chat.project.map { "Project · " + $0 } ?? "Organize or copy this conversation")
            } else {
                Text(verbatim: title.isEmpty ? "New conversation" : title)
            }
        }
        .font(.system(size: 13.5, weight: .medium))
        .foregroundStyle(Palette.ink)
        .lineLimit(1)
        .modifier(ChatNaming(chats: chats, prompt: $naming))
    }

    /// Copy just the messages. Tool output and attached page context stay local.
    private func copyConversation() {
        let messages = agent.entries.compactMap { entry -> String? in
            switch entry.kind {
            case .you: return "## You\n\n" + entry.text
            case .reply: return "## graff\n\n" + entry.text
            default: return nil
            }
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(messages.joined(separator: "\n\n"), forType: .string)
        announce("Conversation copied")
    }
}

/// An outline for long chats. IDs distinguish repeated questions.
struct QuestionMenu: View {
    let entries: [Agent.Entry]
    let jump: (UUID) -> Void

    var body: some View {
        let questions = entries.filter { $0.kind == .you }
        if questions.count > 1 {
            Menu {
                ForEach(questions) { question in
                    let title = Chat.title(for: [question])
                    Button { jump(question.id) } label: {
                        Text(verbatim: title.isEmpty ? "Attachment" : title)
                    }
                }
            } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.muted)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .help("Jump to a question")
            .accessibilityLabel("Jump to a question")
        }
    }
}
