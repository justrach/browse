import SwiftUI

/// A short way back to a conversation, or into an editable task draft.
struct NewTabShelf: View {
    let browser: Browser
    @ObservedObject private var chats: Chats
    @ObservedObject private var tasks: AgentTasks
    let width: CGFloat
    let height: CGFloat

    private enum Shelf { case chats, tasks, work }
    @State private var shelf: Shelf
    @State private var library = false
    @State private var naming: ChatNamePrompt?
    @Namespace private var sectionPill

    init(browser: Browser, chats: Chats, width: CGFloat, height: CGFloat) {
        self.browser = browser
        self.chats = chats
        self.tasks = AgentTasks.shared
        self.width = width
        self.height = height
        _shelf = State(initialValue: chats.ordered.isEmpty ? .tasks : .chats)
    }

    var body: some View {
        let showingTasks = shelf != .chats
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 6) {
                section("Chats", .chats)
                section(browser.prefs.agentTasks ? "Tasks" : "Starters", .tasks)
                section("Work", .work)
                Spacer(minLength: 0)
                if showingTasks ? browser.prefs.agentTasks : !chats.all.isEmpty {
                    Button {
                        if showingTasks { library = true }
                        else { browser.omnibox.showingChats.toggle() }
                    } label: {
                        HStack(spacing: 5) {
                            Text(showingTasks ? "Task library" : "All chats")
                            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                        }
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Palette.ink.opacity(0.68))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(height: 28)
            .animation(Motion.reduced ? nil : Motion.glide, value: shelf)
            ZStack {
                if !showingTasks && chats.ordered.isEmpty {
                    Text(chats.all.isEmpty ? "Your chats will appear here." : "Find archived conversations in All chats.")
                        .font(.system(size: 13))
                        .foregroundStyle(Palette.muted)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    cards
                        .id(shelf)
                        .transition(Motion.reduced ? .opacity : .asymmetric(
                            insertion: .opacity.combined(with: .offset(x: showingTasks ? 9 : -9)),
                            removal: .opacity
                        ))
                }
            }
            .animation(Motion.settle, value: shelf)
        }
        .frame(width: width, height: height)
        .modifier(ChatNaming(chats: chats, prompt: $naming))
        .sheet(isPresented: $library) {
            AgentTaskLibrary(agent: browser.newChatAgent, tasks: tasks, focus: browser.newChatTab)
        }
    }

    private func section(_ title: String, _ item: Shelf) -> some View {
        let selected = shelf == item
        return Button { shelf = item } label: {
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(selected ? Palette.ink : Palette.muted)
                .padding(.horizontal, 11)
                .frame(height: 28)
                .background {
                    if selected {
                        Raised(corner: 14)
                            .matchedGeometryEffect(id: "section", in: sectionPill)
                    }
                }
                .background(Palette.ink.opacity(0.055), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(TactilePress())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var cards: some View {
        let columns = width >= 680 ? 3 : width >= 464 ? 2 : 1
        let cardWidth = (width + 16) / CGFloat(columns) - 16
        let cardHeight = height - 44
        return ScrollView(.horizontal) {
            HStack(spacing: 16) {
                if shelf == .work {
                    ForEach(AgentTask.workStarters) { starter in
                        ShelfCard(caption: starter.field, icon: starter.icon, title: starter.title,
                                  preview: starter.detail, compact: height < 240) {
                            browser.openNewTabDraft(starter.prompt)
                        }
                        .frame(width: cardWidth, height: cardHeight)
                        .accessibilityHint("Add to an editable draft")
                        .help("Add to draft")
                    }
                } else if shelf == .tasks {
                    let saved = browser.prefs.agentTasks ? tasks.all : []
                    ForEach((saved + AgentTask.examples).prefix(3)) { task in
                        ShelfCard(caption: saved.contains(task) ? "Saved task" : "Starter",
                                  title: task.title, preview: task.prompt, compact: height < 205) {
                            browser.openNewTabDraft(task.prompt)
                        }
                        .frame(width: cardWidth, height: cardHeight)
                        .accessibilityHint("Add to an editable draft")
                        .help("Add to draft")
                    }
                } else {
                    ForEach(chats.ordered.prefix(3)) { chat in
                        ShelfCard(caption: When.said(chat.updated), guide: browser.prefs.agentGuides ? chat.guide : nil,
                                  pinned: chat.isPinned,
                                  unread: chat.isUnread, project: chat.project,
                                  title: chat.title.isEmpty ? "Untitled" : chat.title,
                                  preview: chat.failed ?? Self.preview(chat.gist), compact: height < 205,
                                  failed: chat.failed != nil, owner: browser.loadedAgent(for: chat)) {
                            browser.openChat(chat)
                        }
                        .frame(width: cardWidth, height: cardHeight)
                        .contextMenu {
                            ChatMenu(chat: chat, agent: browser.agent, naming: $naming)
                        }
                        .accessibilityHint("Resume conversation")
                        .help(chat.title)
                    }
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .frame(width: width, height: cardHeight)
    }

    /// Keep even long, formatted replies cheap to preview. Links should open
    /// only from the transcript, never from a click to resume the chat.
    private static func preview(_ reply: String) -> String {
        let excerpt = reply.prefix(640).split(whereSeparator: \.isNewline).map {
            $0.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)
        }.joined(separator: " ")
        return String(Agent.rich(excerpt).characters)
    }
}

private struct ShelfCard: View {
    let caption: String
    var icon: String?
    var guide: BrowseGuide?
    var pinned = false
    var unread = false
    var project: String?
    let title: String
    let preview: String
    let compact: Bool
    var failed = false
    var owner: Agent?
    let action: () -> Void
    @State private var hovering = false
    @State private var activity = ChatActivity.idle

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        Button(action: action) {
            VStack(alignment: .leading, spacing: compact ? 6 : 9) {
                HStack(spacing: 5) {
                    if let guide {
                        GuideAvatar(guide: guide, size: 20)
                        Text(guide.name + " ·")
                    }
                    if let icon { Image(systemName: icon).accessibilityHidden(true) }
                    if unread { UnreadMark() }
                    if activity == .idle {
                        Text(caption).fixedSize()
                    } else {
                        activity
                        Text(activity.label).lineLimit(1)
                    }
                    if pinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10))
                            .accessibilityLabel("Pinned")
                    }
                    if let project {
                        Text("·")
                        Text(verbatim: project).lineLimit(1)
                    }
                }
                .font(.system(size: 11.5))
                .foregroundStyle(Palette.muted)
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(compact ? 1 : 2)
                    .layoutPriority(1)
                if failed {
                    Label(preview, systemImage: "exclamationmark.circle.fill")
                        .font(.system(size: 12.5))
                        .foregroundStyle(Color.red)
                        .padding(9)
                        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                } else {
                    Text(preview)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Palette.ink.opacity(0.67))
                        .lineSpacing(3)
                        .lineLimit(12)
                }
                if icon != nil, !compact {
                    Spacer(minLength: 0)
                    HStack(spacing: 5) {
                        Text("Add to draft")
                        Image(systemName: "arrow.right")
                            .font(.system(size: 10, weight: .medium))
                            .offset(x: hovering && !Motion.reduced ? 2 : 0)
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(hovering ? Palette.ink : Palette.muted)
                    .fixedSize()
                }
            }
            .multilineTextAlignment(.leading)
            .padding(compact ? 14 : 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(Palette.ink.opacity(hovering ? 0.05 : 0.012), in: shape)
            .overlay(shape.strokeBorder(Palette.ink.opacity(hovering ? 0.18 : 0.1), lineWidth: 0.8))
            .offset(y: hovering && !Motion.reduced ? -2 : 0)
            .padding(.vertical, 2)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .chatActivity(of: owner, into: $activity)
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
    }
}
