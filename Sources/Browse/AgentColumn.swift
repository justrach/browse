import SwiftUI

/// graff, down the right of the window (see Agent.swift for what it is
/// talking to) — or the whole stage, the talk as a page of its own, when
/// the door in its head or the Ask tab is pressed. The same ground, hairline
/// and pills as the rest of the app: what was said, in order, a question
/// when graff has one, and a field at the foot. The page you are on goes
/// with what you type unless you take it off.
///
/// On the stage, before anything has been said, it is graff's page
/// instead (see AgentHome.swift); after, each turn is what you asked, the
/// work folded into one line, and the answer.
struct AgentColumn: View {
    @ObservedObject var browser: Browser
    @ObservedObject var agent: Agent
    @ObservedObject var prefs: Preferences
    @ObservedObject private var shortcuts = ShortcutStore.shared

    /// The whole stage rather than a column beside it (see Browser.agentFull).
    var full = false
    /// True when sitting beside AsideBar or framed in Full Screen (`y = 0`), so
    /// the panel shares the page’s corner radius and gutter.
    var fullHeight = false
    /// True when the surrounding canvas is dark (e.g. pure-black macOS Full Screen).
    var darkCanvas = false
    /// True when the window is too narrow to dock beside a desktop webpage,
    /// floating the agent panel as an elevated trailing drawer instead of
    /// squeezing the page down to mobile width.
    var overlayDrawer = false
    /// At the smallest widths the blank tab's field sits above the chat.
    var stacked = false

    @FocusState private var typing: Bool
    @State private var confirmingReconnect = false
    @State private var showingGuide = false
    private struct TaskSheet: Identifiable {
        let id = UUID()
        var prompt: String?
    }
    @State private var taskSheet: TaskSheet?
    @State private var showingBrowserChat = false
    @State private var showingTelegram = false
    @State private var artifact: ChatArtifact?
    @State private var visualExpanded = false
    @State private var showingMCP = false
    @State private var menuHover = false
    @State private var showingHistory = false
    @State private var scrolledUp = false
    @State private var jumpToQuestion: UUID?
    @State private var revealVisual: UUID?
    @State private var pinAgentPages = true

    private var chatPage: Bool { full && (agent.frontend?.inline ?? true) && !agent.writeMode }

    private func closeHistory() {
        browser.chatHistoryShown = false
        browser.focusAgent()
    }

    /// The width the column had when the edge was picked up.
    @State private var grabbed: CGFloat?
    @State private var onEdge = false
    @State private var cursorPushed = false

    @Environment(\.colorScheme) private var scheme
    @Environment(\.agentColumnVisible) private var columnVisible

    var body: some View {
        let card = RoundedRectangle(cornerRadius: Split.corner, style: .continuous)
        let darkRim = darkCanvas || scheme == .dark
        let docked = !full && !overlayDrawer && !stacked
        let leadingGap: CGFloat = full || docked ? 0 : Split.gap
        let trailingGap: CGFloat = full ? 0 : Split.gap
        let cardWidth: CGFloat? = full || stacked ? nil : max(200, prefs.agentWidth - leadingGap - trailingGap)
        VStack(spacing: 0) {
            if agent.waitingForTab && (agent.ownsChatTab || browser.conversationOwner?.isChat == true) {
                waitingConversation
            } else if agent.writeMode {
                if full || !fullHeight { head() }
                NanoWritePage(browser: browser, agent: agent, full: full) {
                    withAnimation(Motion.quick) { agent.writeMode = false }
                    browser.focusAgent()
                }
                .transition(.opacity.combined(with: .scale(scale: 0.992)))
            } else if full, let preview = agent.frontend, !preview.inline {
                head()
                FrontendWorkspace(browser: browser, session: preview, working: agent.streamingPage, close: {
                    if agent.frontend?.html != nil {
                        agent.frontend?.picking = false
                        agent.frontend?.target = nil
                        agent.frontend?.inline = true
                    } else {
                        agent.frontend = nil
                    }
                    browser.focusAgent()
                }, example: { brief in
                    agent.prepareDraft(brief)
                    browser.focusAgent()
                }) {
                    conversation()
                }
            } else if full {
                ChatLayout(browser: browser, showing: browser.chatHistoryShown, close: closeHistory) { size in
                    VStack(spacing: 0) {
                        head(available: size.width)
                        if agent.entries.isEmpty {
                            AgentHome(browser: browser, agent: agent, typing: $typing)
                        } else {
                            AgentPageWorkspace(width: size.width, pinned: pinAgentPages,
                                               working: agent.phase == .working) { beside in
                                conversation(showPages: !beside)
                            }
                        }
                    }
                }
                .onDisappear { browser.chatHistoryShown = false }
            } else {
                conversation()
            }
        }
        .animation(Motion.quick, value: agent.writeMode)
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .frame(width: cardWidth)
        .background(full || stacked ? Palette.ground : Color.clear)
        .environment(\.colorScheme, docked && fullHeight ? (darkCanvas ? .dark : .light) : scheme)
        .clipShape(RoundedRectangle(cornerRadius: stacked || (full && fullHeight) ? Split.corner : 0, style: .continuous))
        .overlay {
            if full && fullHeight {
                ChatPaneBorder()
            } else if stacked {
                ZStack {
                    card.strokeBorder(
                        darkRim ? Color.white.opacity(0.095) : Color.black.opacity(0.075),
                        lineWidth: 0.75
                    )
                    PageShimmerRim(
                        corner: Split.corner,
                        dark: darkRim,
                        working: columnVisible && agent.phase == .working && agent.withPage && browser.active?.isBlank == false,
                        settling: false
                    )
                }
                .allowsHitTesting(false)
            }
        }
        .background {
            if stacked {
                // O(1) GPU CALayer.shadowPath + opaque occlusion backing
                // instead of SwiftUI .shadow(...) offscreen blur over the
                // entire chat transcript on every 120 Hz slide frame.
                BackdropShadowView(
                    corner: Split.corner,
                    fill: Palette.NS.ground,
                    shadowOpacity: darkRim ? 0.26 : 0.06,
                    shadowRadius: darkRim ? 8 : 5,
                    shadowOffset: CGSize(width: 0, height: -1.5)
                )
                .allowsHitTesting(false)
            }
        }
        .padding(.top, stacked ? Split.gap : 0)
        .padding(.trailing, trailingGap)
        .padding(.bottom, full ? 0 : Split.gap)
        .padding(.leading, leadingGap)
        .background {
            if overlayDrawer {
                TaskBackdrop()
                    .overlay(alignment: .leading) { Palette.hairline.frame(width: 1) }
            }
        }
        .frame(width: full || stacked ? nil : prefs.agentWidth)
        .frame(minWidth: stacked ? Metrics.agentMin : nil, maxWidth: full || stacked ? .infinity : nil, maxHeight: .infinity)
        .overlay(alignment: .leading) {
            if !full && !stacked { edge }
        }
        .animation(Motion.settle, value: agent.asking?.id)
        .modifier(InlineVisual(browser: browser,
                               session: chatPage && agent.frontend?.inline == true ? agent.frontend : nil,
                               artifact: agent.inlineArtifact(full: full)?.artifact,
                               expanded: $visualExpanded))
        // Timestamps seek the current video. Web links share the same
        // destination as the source cards and the list of visited pages.
        .environment(\.openURL, OpenURLAction { url in
            if url.scheme == YouTubeHelper.seekScheme,
               let host = url.host(), let seconds = Int(host) {
                browser.active?.seekVideo(to: seconds)
                return .handled
            }
            if url.isFileURL || url.scheme == nil {
                guard let view = ChatArtifact(link: url) else {
                    browser.announce("This local link isn’t a saved HTML preview.")
                    return .discarded
                }
                if agent.inlineArtifact(full: full)?.artifact == view {
                    withAnimation(Motion.reduced ? nil : Motion.glide) { visualExpanded = true }
                } else {
                    artifact = view
                }
                return .handled
            }
            guard ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { return .systemAction }
            browser.openChatLink(url)
            return .handled
        })
        .onChange(of: agent.chatID) { _, _ in
            artifact = nil
            visualExpanded = false
            if full, browser.chatSource != nil { browser.closePeek() }
        }
        .onAppear {
            agent.wake()
            focusInput()
        }
        .onChange(of: browser.agentFocusRequest) { _, _ in focusInput() }
        .sheet(item: $artifact) { view in
            ChatArtifactPreview(artifact: view, visit: browser.openChatLink)
        }
        .sheet(item: $browser.agentFeedback) { draft in
            AgentFeedbackView(draft: draft)
        }
        .sheet(item: $taskSheet) { request in
            AgentTaskLibrary(agent: agent, tasks: agent.tasks, focus: browser.focusAgent, prompt: request.prompt)
        }
        .sheet(isPresented: $agent.choosingComparison) {
            AgentComparison(browser: browser, agent: agent, full: full)
        }
        .sheet(isPresented: $showingMCP) {
            AgentMCPPanel(agent: agent, prefs: prefs)
        }
        .sheet(isPresented: $showingTelegram) {
            TelegramSetup(prefs: prefs)
        }
        .sheet(isPresented: $showingBrowserChat) {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Continue in browser").font(.headline)
                    Spacer()
                    Button("Done") { showingBrowserChat = false }.keyboardShortcut(.cancelAction)
                }
                AgentBrowserChatCard(chat: agent.browserChat)
            }
            .padding(24)
            .frame(width: 540)
            .background(Palette.ground)
        }
        .alert("Reconnect graff?", isPresented: $confirmingReconnect) {
            Button("Reconnect") { agent.reconnect() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This stops the current run and restores this conversation. Queued messages wait until you send another message. Browser actions already taken stay in place.")
        }
    }

    private func focusInput() {
        guard browser.takeAgentFocus() else { return }
        let request = browser.agentFocusRequest
        DispatchQueue.main.async {
            guard browser.consulting, !browser.editing, browser.agentFocusRequest == request else { return }
            typing = true
        }
    }

    private func conversation(showPages: Bool = true) -> some View {
        VStack(spacing: 0) {
            if !full {
                head()
            }
            measure(
                VStack(spacing: 0) {
                    AgentTaskStateView(
                        agent: agent,
                        showFinished: false,
                        focus: browser.focusAgent,
                        onOpenSettings: {
                            Store.settings.set("agent", forKey: "settings.page")
                            browser.tuning = true
                        },
                        onReportProblem: { browser.reportAgentProblem(kind: .stalled) }
                    )
                    AgentMCPWarning { showingMCP = true }
                    if showPages { AgentPagesView() }
                    if agent.waitingForTab {
                        HStack(spacing: 8) {
                            Text(agent.browserChat.on ? "Browser chat is connected" : "Waiting for the other chat")
                                .foregroundStyle(Palette.muted)
                            Spacer(minLength: 0)
                            if let owner = browser.tabs.first(where: { $0.id == agent.chatTab }) {
                                Button("Return to tab") { browser.select(owner) }
                                    .help(owner.label)
                            } else {
                                Button("Use shared chat") { prefs.agentTabChats = false }
                            }
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Palette.accent)
                        .font(.system(size: 11.5, weight: .medium))
                        .padding(.vertical, 6)
                        .help("This tab’s chat will appear when the other conversation is free. Your draft stays here.")
                    }
                }
                .padding(.horizontal, full ? 20 : 18)
            )
            said
                .transformAnchorPreference(key: VisualBounds.self, value: .bounds) { $0.viewport = $1 }
            if let session = agent.frontend, session.inline, session.missingDocument, agent.phase != .working {
                Text(session.html == nil ? "No complete visual was returned. Ask for a full HTML page under 512 KB."
                     : "Showing the previous visual. The latest reply had no complete HTML page.")
                    .font(.callout)
                    .foregroundStyle(Palette.muted)
                    .padding(8)
            }
            if let ask = agent.asking {
                measure(
                    AskCard(ask: ask) { agent.answer(ask, with: $0) }
                        .padding(.horizontal, 12)
                        .padding(.bottom, 8)
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            measure(
                AgentComposer(
                    browser: browser,
                    agent: agent,
                    full: full,
                    onShowGuide: { showingGuide = true },
                    onReconnect: { confirmingReconnect = true },
                    typing: $typing
                )
            )
            .layoutPriority(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Only the running turn owns the live agent. Show the selected tab's
    /// saved messages and let the user keep drafting until the turn ends.
    private var waitingConversation: some View {
        let tab = browser.conversationOwner
        let chat = tab?.chatID.flatMap { id in browser.chats.all.first { $0.id == id } }
        let owner = browser.tabs.first { $0.id == agent.chatTab }
        let page = browser.tabs.filter { !$0.isChat }.max { $0.touched < $1.touched }
        return VStack(spacing: 14) {
            HStack {
                Label(tab?.isChat == true ? (tab?.label ?? "New Chat") : "Chat", systemImage: "bubble.left")
                    .font(.headline).lineLimit(1)
                Spacer()
                Button {
                    if full, let tab, tab.isChat { browser.close(tab) } else { browser.toggleAgent() }
                } label: { Image(systemName: "xmark").frame(width: 24, height: 24) }
                .buttonStyle(.plain).help("Close")
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    ForEach(Turn.split(chat?.entries ?? [])) { turn in
                        if let question = turn.you {
                            Text(verbatim: question.text)
                                .padding(.horizontal, 14).padding(.vertical, 9)
                                .background(Palette.wash, in: RoundedRectangle(cornerRadius: 18))
                                .frame(maxWidth: .infinity, alignment: .trailing)
                        }
                        ForEach(turn.answer) { reply in
                            if reply.kind == .reply {
                                Text(verbatim: reply.previewHTML == nil ? reply.text : "Design preview")
                                    .textSelection(.enabled).lineSpacing(4)
                            }
                        }
                    }
                }
                .font(.system(size: 15))
            }
            .defaultScrollAnchor(.bottom)
            HStack(spacing: 10) {
                Image(systemName: "bubble.left.and.bubble.right")
                Text("Another chat is still active. You can send when it finishes.")
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if let source = owner ?? (agent.chatTab == nil ? page : nil) {
                    Button("Return to chat") {
                        browser.select(source)
                        if !source.isChat { browser.takeStage() }
                    }
                    .help(source.label)
                }
            }
            .font(.callout).foregroundStyle(Palette.muted)
            if agent.composer.editingQueueID == nil, agent.draftTab == (tab?.isChat == true ? tab?.id : nil) {
                WaitingDraft(agent: agent, composer: agent.composer)
                    .id(tab?.id)
            }
        }
        .frame(maxWidth: 828)
        .padding(full ? 22 : 14)
    }

    private struct WaitingDraft: View {
        let agent: Agent
        @ObservedObject var composer: ComposerBuffer

        var body: some View {
            TextField("Draft for this tab…", text: Binding(
                get: { composer.text }, set: { agent.syncDraftFromEditor($0) }
            ), axis: .vertical)
            .textFieldStyle(.plain)
            .font(.system(size: 15))
            .lineLimit(3...8)
            .padding(14)
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Palette.muted.opacity(0.45)))
        }
    }

    // MARK: - the head

    private func head(available: CGFloat = 0) -> some View {
        let expandKey = shortcuts.key(for: .expandAgent)?.display
        let toggleKey = shortcuts.key(for: .toggleAgent)?.display
        let compact = !full && prefs.agentWidth < 330
        return ZStack {
            HStack(spacing: compact ? 3 : 6) {
                if chatPage {
                    if !browser.chatHistoryShown {
                        Door(icon: "sidebar.left", help: "Show conversations") {
                            browser.chatHistoryShown = true
                        }
                        .accessibilityLabel("Show conversations")
                    }
                    ChatHeading(agent: agent, chats: agent.chats, announce: browser.announce)
                    if agent.phase == .working || agent.phase == .starting {
                        PulseDot(color: light, size: 5, active: true)
                            .accessibilityLabel(status)
                    }
                } else if full {
                    agentHeading
                } else {
                    taskMenu
                }

                Spacer(minLength: 4)
                HStack(spacing: 2) {
                    if chatPage {
                        QuestionMenu(entries: agent.entries) { jumpToQuestion = $0 }
                        if available >= AgentPageWorkspaceLayout.minimumWidth { AgentPageToggle(pinned: $pinAgentPages) }
                    } else if full {
                        AgentHistoryButton(browser: browser, agent: agent, focus: browser.focusAgent)
                            .disabled(agent.waitingForTab)
                    }
                    Door(icon: "square.and.pencil", help: full ? "New chat tab" : "New task beside this page") {
                        browser.newChatTab()
                        if !full, browser.active?.isChat == true { browser.talkToColumn() }
                    }
                    if full {
                        Menu {
                            conversationOptions
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(menuHover ? Palette.ink : Palette.muted)
                                .frame(width: 28, height: 28)
                                .background(menuHover ? Palette.hover : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .contentShape(Rectangle())
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)
                        .onHover { menuHover = $0 }
                        .animation(Motion.quick, value: menuHover)
                        .help("More options")
                        .accessibilityLabel("Conversation options")
                        .popover(isPresented: $showingGuide, arrowEdge: .bottom) { AgentGuide() }
                        Door(
                            icon: "sidebar.right",
                            help: "Beside the page" + (expandKey.map { "   \($0)" } ?? "")
                        ) {
                            withAnimation(Motion.gentle) { browser.talkToColumn() }
                        }
                    } else if !agent.entries.isEmpty {
                        Door(icon: "arrow.up.right", help: "Expand full view" + (expandKey.map { "   \($0)" } ?? "")) {
                            withAnimation(Motion.gentle) { browser.takeStage() }
                        }
                    }

                    Door(
                        icon: "xmark",
                        help: full && browser.active?.isChat == true ? "Close chat tab   ⌘W" : "Close" + (toggleKey.map { "   \($0)" } ?? "")
                    ) {
                        if full && browser.active?.isChat == true { browser.closeCurrentTab() }
                        else { browser.toggleAgent() }
                    }
                }
                .fixedSize()
            }
            .padding(.horizontal, chatPage ? Metrics.chatHeaderInset : full ? 20 : 8)
        }
        .frame(height: chatPage ? Metrics.chatHeader : full ? 52 : Metrics.taskHeader)
    }

    private var taskMenu: some View {
        let title = agent.entries.isEmpty ? "New task" : agent.title
        return Menu {
            if let owner = browser.conversationOwner, owner.isChat {
                Button("Return to chat tab") { browser.select(owner) }
            } else {
                Menu("Conversation mode") {
                    Picker("Conversations", selection: $prefs.agentTabChats) {
                        Text("Shared across tabs").tag(false)
                        Text("Separate per tab").tag(true)
                    }
                    .pickerStyle(.inline)
                }
            }
            Button("Recent conversations…") { showingHistory = true }
                .disabled(agent.waitingForTab)
            Button("New chat tab") { browser.newChatTab() }
            Divider()
            conversationOptions
        } label: {
            HStack(spacing: 6) {
                Text(verbatim: title.isEmpty ? "New task" : title)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                if agent.phase == .working || agent.phase == .starting {
                    PulseDot(color: light, size: 5, active: true)
                        .accessibilityLabel(status)
                }
            }
            .foregroundStyle(menuHover ? Palette.ink : Palette.ink.opacity(0.64))
            .frame(height: 28)
            .padding(.horizontal, 5)
            .background(menuHover ? Palette.hover : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .onHover { menuHover = $0 }
        .help("Task options and recent conversations")
        .popover(isPresented: $showingHistory, arrowEdge: .bottom) {
            ChatHistory(agent: agent, chats: agent.chats) { chat in
                showingHistory = false
                browser.openChat(chat)
            }
            .frame(width: 340, height: 420)
        }
        .popover(isPresented: $showingGuide, arrowEdge: .bottom) { AgentGuide() }
    }

    @ViewBuilder private var conversationOptions: some View {
        let expandKey = shortcuts.key(for: .expandAgent)?.display
        Button {
            withAnimation(Motion.gentle) {
                if full { browser.talkToColumn() } else { browser.takeStage() }
            }
        } label: {
            Text((full ? "Beside the page" : "Expand full view") + (expandKey.map { "   \($0)" } ?? ""))
        }
        if prefs.agentTasks {
            Button("Task library…") { taskSheet = TaskSheet() }
        }
        if prefs.agentFrontends, agent.frontend == nil {
            Button("Build a frontend") { browser.showFrontend() }
                .disabled(agent.waitingForTab || agent.asking != nil || agent.composer.editingQueueID != nil || agent.comparison != nil)
        }
        Button("Compare tabs…") { agent.choosingComparison = true }
            .disabled(agent.waitingForTab || agent.asking != nil || agent.composer.editingQueueID != nil)
        if AgentTools.harnessAvailable {
            Divider()
            Text("CodeGraff app detected")
        }
        Divider()
        Button("MCP tools…") { showingMCP = true }
        Button("Continue in browser…") { showingBrowserChat = true }
        Button("Telegram…") { showingTelegram = true }
        Button("How to use graff…") { showingGuide = true }
        Button("Report an agent problem…") { browser.reportAgentProblem() }
        Divider()
        Button("Reconnect…") { confirmingReconnect = true }
    }

    private var agentHeading: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                GraffMark(size: 17, color: Palette.ink.opacity(0.92))
                Text("graff")
                    .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .fixedSize()
            }
            if agent.taskState.signIn == nil {
                HStack(spacing: 5) {
                    PulseDot(color: light, size: 5, active: agent.phase == .starting || agent.phase == .working)
                    Text(status)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                        .contentTransition(.numericText())
                    if agent.phase == .working {
                        Button("Stop") { agent.stop() }
                            .buttonStyle(.plain)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Palette.accent)
                            .help("Stop current run")
                    }
                }
            }
        }
        .help(
            (agent.entries.isEmpty ? status : "\(agent.title) — \(status)")
                + (AgentTools.harnessAvailable ? " · CodeGraff app detected" : "")
        )
    }

    private var status: String {
        if agent.taskState != .idle { return agent.taskState.words }
        if !agent.phase.words.isEmpty { return agent.phase.words }
        if !full { return "Ready to help" }
        return agent.entries.isEmpty ? "Research and tasks" : agent.title
    }

    private var light: Color {
        switch agent.phase {
        case .ready: return .green.opacity(0.8)
        case .starting, .working: return .orange.opacity(0.85)
        case .asleep: return Palette.faint
        case .missing, .signedOut, .broken: return .red.opacity(0.75)
        }
    }

    // MARK: - what was said

    /// Everything said, a turn at a time: what you asked, the work graff did
    /// on it folded into one line, and its answer. A plain stack, not a lazy
    /// one: a lazy stack guesses the height of what it hasn't drawn, and
    /// with a reply growing at the bottom every guess moved the whole column.
    private var said: some View {
        Group {
            if agent.entries.isEmpty {
                GeometryReader { geo in
                    ScrollView {
                        measure(empty)
                            .padding(.horizontal, full ? 20 : 14)
                            .frame(minHeight: geo.size.height, alignment: .center)
                    }
                    .scrollIndicators(.never)
                }
            } else {
                ScrollViewReader { proxy in
                    ZStack(alignment: .bottom) {
                        ScrollView {
                            measure(
                                VStack(alignment: .leading, spacing: full ? 20 : 12) {
                                    if full, let first = agent.entries.first {
                                        Text(Self.day(first.at))
                                            .font(.system(size: 12))
                                            .foregroundStyle(Palette.muted)
                                            .frame(maxWidth: .infinity)
                                            .padding(.top, 6)
                                    }
                                    let turns = Turn.split(agent.entries)
                                    let previewEntry = agent.inlineArtifact(full: full)
                                    let visualTurn = turns.last { $0.answer.contains { $0.frontend == true } }?.id
                                    let seed = agent.chatID?.uuidString ?? "draft"
                                    let busy = agent.phase == .working || agent.phase == .starting
                                    let activeTurnID = (agent.phase == .working
                                        || (agent.phase == .starting && turns.last?.you != nil && turns.last?.answer.isEmpty == true))
                                        ? turns.last?.id : nil
                                    let waitingText = agent.asking.map { $0.isQuestion ? "Waiting for your answer…" : "Waiting for your approval…" }
                                    let canBranch = chatPage && agent.canBranchChat
                                    ForEach(turns) { turn in
                                        let isLive = turn.id == activeTurnID
                                        TurnView(
                                            turn: turn,
                                            guide: prefs.agentGuides ? turn.you?.guide : nil,
                                            // Working on it — or asked before graff was up,
                                            // and waiting for it to be.
                                            live: isLive,
                                            full: full,
                                            busy: busy,
                                            lastUpdate: isLive ? agent.lastStreamAt : nil,
                                            chatSeed: seed,
                                            waiting: isLive ? waitingText : nil,
                                            visit: browser.openChatLink,
                                            openPassage: browser.openPassage,
                                            previewing: agent.frontend != nil,
                                            inline: agent.frontend?.inline == true,
                                            visualID: agent.frontend?.revision,
                                            inlineArtifact: previewEntry.flatMap { entry in
                                                turn.work.contains { $0.id == entry.id } ? entry.artifact : nil
                                            },
                                            showVisual: chatPage && prefs.agentFrontends && agent.frontend == nil && !busy
                                                && (turn.id == visualTurn || (turn.id == turns.last?.id && turn.canRecoverVisual))
                                                ? {
                                                    browser.showFrontend(inline: true)
                                                    if agent.frontend?.revision != nil { revealVisual = turn.id }
                                                } : nil,
                                            onRetry: turn.you.map { prompt in {
                                                agent.resend(prompt.text, page: full || !agent.withPage || prompt.frontend == true ? nil : browser.active,
                                                             frontend: prompt.frontend == true, target: prompt.frontendTarget)
                                            } },
                                            onBranch: canBranch ? { reply in
                                                if agent.branchChat(through: reply) {
                                                    browser.focusAgent()
                                                    browser.announce("New branch created. The original is in Conversations.")
                                                }
                                            } : nil,
                                            onEditPrompt: { prompt in
                                                guard !agent.waitingForTab, agent.asking == nil,
                                                      agent.composer.editingQueueID == nil else {
                                                    browser.announce("Finish the current request before editing a prompt")
                                                    return
                                                }
                                                agent.prepareDraft(prompt)
                                                browser.focusAgent()
                                            },
                                            onSavePrompt: prefs.agentTasks ? { taskSheet = TaskSheet(prompt: $0) } : nil,
                                            onReconnect: { confirmingReconnect = true },
                                            onReportProblem: { browser.reportAgentProblem(kind: .stalled) },
                                            feedback: { browser.reportAgentProblem(kind: .answer) }
                                        )
                                        .equatable()
                                        .id(turn.id)
                                    }
                                    Color.clear
                                        .frame(height: 1)
                                        .id("transcript-bottom")
                                        .onAppear { scrolledUp = false }
                                        .onDisappear { scrolledUp = true }
                                }
                                .padding(.horizontal, full ? 20 : 14)
                                .padding(.vertical, 16)
                            )
                        }
                        .defaultScrollAnchor(.bottom)
                        // Wait for the inline card to replace the short source
                        // disclosure before scrolling to the bottom of its turn.
                        .task(id: revealVisual) {
                            guard let id = revealVisual else { return }
                            do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
                            guard agent.frontend?.inline == true else { return }
                            withAnimation(Motion.reduced ? nil : Motion.glide) {
                                proxy.scrollTo(id, anchor: .bottom)
                            }
                            revealVisual = nil
                        }
                        .onChange(of: jumpToQuestion) { _, id in
                            guard let id else { return }
                            withAnimation(Motion.snappy) { proxy.scrollTo(id, anchor: .top) }
                            jumpToQuestion = nil
                        }
                        .onChange(of: agent.chatID) { _, _ in
                            proxy.scrollTo("transcript-bottom", anchor: .bottom)
                        }
                        // Lightweight top fade overlay instead of `.mask(...)` on the
                        // entire ScrollView, avoiding an offscreen compositing pass on
                        // every 120 Hz scroll frame.
                        .overlay(alignment: .top) {
                            if stacked {
                                LinearGradient(
                                    colors: [Palette.ground, Palette.ground.opacity(0)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                                .frame(height: 12)
                                .allowsHitTesting(false)
                            }
                        }

                        if scrolledUp {
                            Button {
                                withAnimation(Motion.snappy) {
                                    proxy.scrollTo("transcript-bottom", anchor: .bottom)
                                }
                            } label: {
                                Image(systemName: "arrow.down")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Palette.ink)
                                    .frame(width: 28, height: 28)
                                    .background(Palette.ground, in: Circle())
                                    .overlay(Circle().strokeBorder(Palette.hairline, lineWidth: 0.75))
                                    .shadow(color: .black.opacity(0.16), radius: 8, y: 2)
                            }
                            .buttonStyle(TactilePress())
                            .padding(.bottom, 8)
                            .help("Jump to latest")
                            .transition(.scale(scale: 0.9).combined(with: .opacity))
                        }
                    }
                    .animation(Motion.quick, value: scrolledUp)
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    /// "Today 7:44 PM", or the day it was, over a conversation on the stage.
    private static func day(_ date: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDateInToday(date) { return "Today \(time)" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday \(time)" }
        return date.formatted(.dateTime.month(.abbreviated).day()) + " " + time
    }

    private static let sun: NSImage? = {
        let url = Bundle.main.url(forResource: "Sun", withExtension: "png")
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Icon/Sun.png")
        return NSImage(contentsOf: url)
    }()

    @ViewBuilder
    private var empty: some View {
        switch agent.phase {
        case .missing, .signedOut, .broken:
            AgentNotice(browser: browser, agent: agent)
        default:
            if agent.frontend != nil {
                Text("Describe the layout, content and interactions you want. You can attach a reference image.")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.muted)
                    .padding(.horizontal, 8)
            } else if !full, agent.guidesEnabled {
                GuideStarters(wrapped: true, compact: true) { prompt in
                    agent.prepareDraft(prompt)
                    browser.focusAgent()
                }
                .padding(.vertical, 10)
            } else if !full, let sun = Self.sun {
                Image(nsImage: sun)
                    .renderingMode(.template)
                    .resizable()
                    .frame(width: 48, height: 48)
                    .foregroundStyle(Palette.ink.opacity(0.12))
                    .shadow(color: Palette.ground.opacity(0.85), radius: 0, y: 1)
                    .frame(maxWidth: .infinity)
                    .accessibilityHidden(true)
                    .allowsHitTesting(false)
            }
        }
    }

    /// Everything the talk draws is held to one measure and centred on the
    /// stage it fills; in the column it fills the column and nothing more.
    private func measure<Content: View>(_ content: Content) -> some View {
        content
            .frame(maxWidth: full ? Metrics.chat : .infinity, alignment: .leading)
            .frame(maxWidth: .infinity)
    }

    private func setResizeCursor(_ active: Bool) {
        if active && !cursorPushed {
            cursorPushed = true
            NSCursor.resizeLeftRight.push()
        } else if !active && cursorPushed {
            cursorPushed = false
            NSCursor.pop()
        }
    }

    /// The column's edge: pulled left to widen it, double-clicked to put it
    /// back, as the sidebar's is. Clean frosted gutter at rest; reveals a
    /// crisp Split-View-style resize guide + grip pill only on hover or drag.
    private var edge: some View {
        let dragging = grabbed != nil
        return ZStack {
            // Full-height hairline guide on hover or drag.
            Rectangle()
                .fill(dragging ? Palette.accent.opacity(0.45) : Palette.ink.opacity(onEdge ? 0.12 : 0))
                .frame(width: 1)
                .padding(.vertical, 12)
            // Tactile center grip pill (invisible at rest so the gutter stays clean).
            Capsule()
                .fill(dragging ? Palette.accent : Palette.ink.opacity(onEdge ? 0.36 : 0))
                .frame(width: dragging ? 3.5 : 3, height: dragging ? 46 : 36)
        }
        .animation(Motion.quick, value: onEdge)
        .animation(Motion.quick, value: dragging)
        .frame(maxHeight: .infinity)
        .frame(width: 14)
        .offset(x: (fullHeight && !overlayDrawer) ? -10 : -4)
        .contentShape(Rectangle())
        .onHover { over in
            onEdge = over
            setResizeCursor(over)
        }
        .onDisappear { setResizeCursor(false) }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if grabbed == nil {
                        grabbed = prefs.agentWidth
                        prefs.isDraggingAgentWidth = true
                        if let pair = browser.shownSplit {
                            pair.left.built?.beginLiveResize()
                            pair.right.built?.beginLiveResize()
                        } else {
                            browser.active?.built?.beginLiveResize()
                        }
                    }
                    let wanted = (grabbed ?? prefs.agentWidth) - value.translation.width
                    let clamped = min(Metrics.agentMax, max(Metrics.agentMin, wanted))
                    var still = Transaction()
                    still.disablesAnimations = true
                    withTransaction(still) {
                        prefs.agentWidth = clamped
                    }
                }
                .onEnded { _ in
                    grabbed = nil
                    prefs.commitAgentWidth()
                    if let pair = browser.shownSplit {
                        pair.left.built?.endLiveResize()
                        pair.right.built?.endLiveResize()
                    } else {
                        browser.active?.built?.endLiveResize()
                    }
                }
        )
        .modifier(OneClick(double: true) {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            withAnimation(Motion.settle) { prefs.agentWidth = Metrics.agent }
        })
    }
}

/// Ask and the conversation share one provider menu and full model catalog.
struct ModelPicker: View {
    @ObservedObject var agent: Agent
    let current: Agent.Model
    var openRequest: Int = 0
    var onPresentationChange: ((Bool) -> Void)? = nil
    var fromNewTab = false

    @State private var open = false
    @State private var hovering = false

    private var effortLabel: String? {
        guard let value = agent.pickerEffort else { return nil }
        return Agent.Model.reasoningLabel(value, binary: current.binaryEffort)
    }

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 5) {
                ProviderMark(provider: current.makerKey, size: 13.5)
                Text(current.label)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(hovering || open ? Palette.ink : Palette.ink.opacity(0.9))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                    .contentTransition(.numericText())
                if let effortLabel {
                    Text(effortLabel)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Palette.muted)
                        .fixedSize()
                }
                if agent.serviceTier != .standard, current.supportedServiceTiers.contains(agent.serviceTier) {
                    let isUltra = agent.serviceTier == .ultrafast
                    HStack(spacing: 2) {
                        Image(systemName: isUltra ? "bolt.fill" : "bolt")
                            .font(.system(size: 8.5, weight: .bold))
                        Text(agent.serviceTier.shortLabel)
                            .font(.system(size: 9.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(isUltra ? Color.orange : Palette.accent)
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1.5)
                    .background(
                        Capsule().fill((isUltra ? Color.orange : Palette.accent).opacity(0.16))
                    )
                    .fixedSize()
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 7.5, weight: .semibold))
                    .foregroundStyle(Palette.muted)
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(hovering || open ? Palette.hover : .clear, in: Capsule())
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
        .accessibilityLabel(
            "Model: \(current.label)"
                + (effortLabel.map { ", reasoning \($0)" } ?? "")
                + (current.supportedServiceTiers.contains(agent.serviceTier) ? ", \(agent.serviceTier.label) speed" : "")
                + ", via \(Agent.Model.said(current.provider))"
        )
        .popover(isPresented: $open, arrowEdge: fromNewTab ? .bottom : .top) {
            NanoModelPopover(agent: agent, current: current) { open = false }
        }
        .onChange(of: open) { _, showing in
            if showing {
                agent.wake()
                if agent.nanoPreferences.agentNanoAttention { agent.refreshNanoAttention() }
            }
            onPresentationChange?(showing)
        }
        .onChange(of: openRequest) { _, _ in
            if openRequest > 0 { open = true }
        }
    }
}

private struct NanoModelPopover: View {
    @ObservedObject var agent: Agent
    let current: Agent.Model
    let done: () -> Void

    @MainActor
    private final class CatalogCache {
        var models: [Agent.Model] = []
        var favorites: Set<String> = []
        var starredOnly = false
        var query = ""
        var result: (flat: [Agent.Model], sections: [ModelProviderGroup]) = ([], [])
    }

    @Environment(\.colorScheme) private var scheme
    @State private var query = ""
    @State private var starredOnly = false
    @State private var highlightedID: String?
    @State private var catalogCache = CatalogCache()
    @State private var managing = false
    @State private var localSetup = false
    @FocusState private var searchFocused: Bool

    private var dark: Bool { scheme == .dark }

    var body: some View {
        Group {
            if localSetup {
                VStack(spacing: 0) {
                    HStack {
                        Button { localSetup = false } label: {
                            Label("Models", systemImage: "chevron.left")
                        }
                        Spacer()
                        Button("Done", action: done)
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 13, weight: .medium))
                    .padding(12)
                    Divider()
                    NanoAttentionSettings(prefs: agent.nanoPreferences, agent: agent)
                    ForEach(agent.nanoModels, id: \.self) { id in
                        let item = NanoAttention.model(id)
                        Button { commitModel(item) } label: {
                            HStack {
                                Image(systemName: "cpu")
                                Text(item.label)
                                Spacer()
                                if current == item { Image(systemName: "checkmark") }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 12)
                    }
                    if agent.nanoModel != nil {
                        Button("Return to \(agent.backend.title)") {
                            agent.leaveNanoAttention()
                            done()
                        }
                        .padding(.bottom, 12)
                    }
                }
                .frame(width: 338)
                .onExitCommand { localSetup = false }
            } else if managing {
                VStack(spacing: 0) {
                    HStack {
                        Button {
                            starredOnly = false
                            query = ""
                            managing = false
                        } label: {
                            Label("Models", systemImage: "chevron.left")
                        }
                        .buttonStyle(.plain)
                        Spacer()
                        Button("Done", action: done).buttonStyle(.plain)
                    }
                    .font(.system(size: 13, weight: .medium))
                    .padding(12)
                    Divider()
                    catalogList
                    Divider()
                    Button {
                        localSetup = true
                    } label: {
                        HStack {
                            Label("NanoAttention", systemImage: "cpu")
                            Spacer()
                            Text("Local models").foregroundStyle(Palette.muted)
                            Image(systemName: "chevron.right").foregroundStyle(Palette.muted)
                        }
                        .font(.system(size: 12))
                        .padding(12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .frame(width: 352)
                .onAppear {
                    highlightedID = current.id
                    agent.refreshBackends()
                    agent.prewarmSecondaryBackends()
                    DispatchQueue.main.async { searchFocused = true }
                }
            } else {
                let data = catalogRows(favs: agent.favoriteModelIDs)
                ProviderModelMenu(
                    current: current,
                    providers: data.sections.filter { $0.id == current.provider }
                        + data.sections.filter { $0.id != current.provider },
                    matches: data.flat,
                    phase: agent.phase, query: $query, choose: commitModel, manage: {
                        query = ""
                        managing = true
                    }, localSetup: (agent.nanoPreferences.agentNanoAttention && agent.nanoModels.isEmpty)
                        || agent.nanoModel != nil || (!trimmedQuery.isEmpty && "nanoattention".hasPrefix(trimmedQuery.lowercased()))
                        ? { localSetup = true } : nil, dismiss: done
                ) {
                    modelControls
                }
            }
        }
        .background(Palette.ground)
    }

    @ViewBuilder private var modelControls: some View {
        if agent.pickerEffortLevels.count > 1 {
            reasoningBar
            Divider()
        }
        if !current.supportedServiceTiers.isEmpty {
            serviceTierBar
            Divider()
        }
    }

    private var reasoningBar: some View {
        let levels = agent.pickerEffortLevels
        let binary = current.binaryEffort
        let accent = ProviderMark.brandAccent(for: current.makerKey, dark: dark)
        let activeValue = agent.pickerEffort ?? levels.first ?? ""
        let activeIndex = levels.firstIndex(of: activeValue) ?? 0
        let levelText = Agent.Model.reasoningLabel(activeValue, binary: binary)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(binary ? "THINKING" : "REASONING EFFORT")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Palette.muted)
                Text(levelText)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 1.5)
                    .background(accent.opacity(0.16), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(accent.opacity(0.32), lineWidth: 0.75))
                    .contentTransition(.numericText())
                Spacer(minLength: 4)
                if let ctx = current.window {
                    Text(ctx)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(Palette.muted)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(Palette.wash, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
            }

            EffortCapsuleSlider(
                count: levels.count,
                index: activeIndex,
                accent: accent,
                compact: true
            ) { next in
                guard levels.indices.contains(next) else { return }
                agent.choose(effort: levels[next])
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(binary ? "Thinking" : "Reasoning effort")
            .accessibilityValue(levelText)
            .accessibilityAdjustableAction { direction in
                let next = activeIndex + (direction == .increment ? 1 : -1)
                if levels.indices.contains(next) { agent.choose(effort: levels[next]) }
            }

            HStack {
                Text(Agent.Model.reasoningLabel(levels.first ?? "", binary: binary))
                Spacer()
                Text(Agent.Model.reasoningLabel(levels.last ?? "", binary: binary))
            }
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(Palette.muted)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    /// NanoHarness-style Speed selector (`Standard` | `Fast` | `Ultra Fast`) for
    /// models that support Codex / ChatGPT priority or ultrafast service tiers.
    private var serviceTierBar: some View {
        let tiers = current.supportedServiceTiers
        let active = tiers.contains(agent.serviceTier) ? agent.serviceTier : .standard

        return VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text("SPEED")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Palette.muted)
                Spacer(minLength: 4)
                Text(active.hint)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Palette.muted.opacity(0.85))
                    .lineLimit(1)
            }
            HStack(spacing: 4) {
                ForEach(tiers) { tier in
                    let on = tier == active
                    let tint: Color = tier == .ultrafast ? .orange : Palette.accent
                    Button { agent.choose(serviceTier: tier) } label: {
                        HStack(spacing: 4) {
                            if tier != .standard {
                                Image(systemName: tier == .ultrafast ? "bolt.fill" : "bolt")
                                    .font(.system(size: 9.5, weight: .semibold))
                            }
                            Text(tier.label)
                                .font(.system(size: 11, weight: on ? .semibold : .medium))
                                .lineLimit(1)
                                .fixedSize()
                        }
                        .foregroundStyle(on ? (tier == .standard ? Palette.ink : tint) : Palette.muted)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(on ? (tier == .standard ? Palette.ink.opacity(0.09) : tint.opacity(0.16)) : Palette.ink.opacity(0.03))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(on ? (tier == .standard ? Palette.ink.opacity(0.18) : tint.opacity(0.38)) : Palette.hairline, lineWidth: 0.75)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(on ? .isSelected : [])
                    .help(tier.hint)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    // MARK: - Searchable model catalog (352pt)

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func catalogRows(favs: Set<String>) -> (flat: [Agent.Model], sections: [ModelProviderGroup]) {
        let trimmed = trimmedQuery
        let models = agent.pickerModels
        if catalogCache.starredOnly == starredOnly,
           catalogCache.query == trimmed,
           catalogCache.favorites == favs,
           catalogCache.models.count == models.count,
           zip(catalogCache.models, models).allSatisfy({ a, b in
               a == b && a.billing == b.billing && a.context == b.context && a.displayName == b.displayName
                   && a.acpValue == b.acpValue && a.rawMaker == b.rawMaker && a.effortLevels == b.effortLevels
                   && a.fastSupported == b.fastSupported && a.ultrafastSupported == b.ultrafastSupported
                   && a.serviceTiers == b.serviceTiers
           }) {
            return catalogCache.result
        }

        let base = starredOnly ? models.filter { favs.contains($0.id) } : models
        let result: (flat: [Agent.Model], sections: [ModelProviderGroup])

        if !trimmed.isEmpty || starredOnly {
            let matched: [(model: Agent.Model, rank: Int)] = base.compactMap { m in
                guard let rank = m.searchRank(for: trimmed) else { return nil }
                return (m, rank)
            }
            let sorted = matched.sorted { a, b in
                if a.model.billingRank != b.model.billingRank { return a.model.billingRank < b.model.billingRank }
                if a.rank != b.rank { return a.rank < b.rank }
                return false
            }.map(\.model)
            result = (sorted, [])
        } else {
            // Preserve first-appearance route order, place `claude-agent` ahead of
            // `anthropic`, then order routes by best billing rank (plan → local →
            // credits → api), 1:1 with NanoHarness `model_picker.zig:rows`.
            var routeOrder: [String] = []
            var byRoute: [String: [Agent.Model]] = [:]
            for model in base {
                if byRoute[model.provider] == nil { routeOrder.append(model.provider) }
                byRoute[model.provider, default: []].append(model)
            }
            if let agentIdx = routeOrder.firstIndex(of: "claude-agent"),
               let anthIdx = routeOrder.firstIndex(of: "anthropic"),
               agentIdx > anthIdx {
                let moved = routeOrder.remove(at: agentIdx)
                routeOrder.insert(moved, at: anthIdx)
            }
            let sortedRoutes = routeOrder.enumerated().sorted { a, b in
                let ra = byRoute[a.element]?.map(\.billingRank).min() ?? 2
                let rb = byRoute[b.element]?.map(\.billingRank).min() ?? 2
                if ra != rb { return ra < rb }
                return a.offset < b.offset
            }.map(\.element)

            var sections: [ModelProviderGroup] = []
            var flat: [Agent.Model] = []
            for route in sortedRoutes {
                let items = (byRoute[route] ?? []).sorted { a, b in
                    if a.billingRank != b.billingRank { return a.billingRank < b.billingRank }
                    return false
                }
                guard !items.isEmpty else { continue }
                let isPlan = items.contains { $0.billingRank == 0 }
                sections.append(ModelProviderGroup(
                    id: route,
                    provider: route,
                    title: Agent.Model.said(route),
                    isPlan: isPlan,
                    models: items
                ))
                flat.append(contentsOf: items)
            }
            result = (flat, sections)
        }

        catalogCache.models = models
        catalogCache.favorites = favs
        catalogCache.starredOnly = starredOnly
        catalogCache.query = trimmed
        catalogCache.result = result
        return result
    }

    /// NanoHarness-style Agent Backend selector (`graff` | `Antigravity` |
    /// `OpenCode` | `Gemini` | `Pi`) for all ACP CLIs discovered on this Mac.
    private var backendBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("AGENT")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Palette.muted)
                Spacer(minLength: 4)
                Text(agent.backend.title)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Palette.muted.opacity(0.85))
                    .lineLimit(1)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(agent.availableBackends) { item in
                        let on = item == agent.backend
                        let tint = ProviderMark.brandAccent(for: item.providerKey, dark: dark)
                        Button {
                            if item != agent.backend {
                                query = ""
                                highlightedID = nil
                                agent.choose(backend: item)
                            }
                        } label: {
                            HStack(spacing: 4.5) {
                                ProviderMark(provider: item.providerKey, size: 11.5)
                                Text(item.shortName)
                                    .font(.system(size: 11, weight: on ? .semibold : .medium))
                                    .lineLimit(1)
                                    .fixedSize()
                            }
                            .foregroundStyle(on ? Palette.ink : Palette.muted)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4.5)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(on ? tint.opacity(dark ? 0.22 : 0.14) : Palette.ink.opacity(0.03))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .strokeBorder(on ? tint.opacity(0.42) : Palette.hairline, lineWidth: 0.75)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private var catalogList: some View {
        let favs = agent.favoriteModelIDs
        let data = catalogRows(favs: favs)
        let flat = data.flat
        let highlighted = flat.first { $0.id == highlightedID } ?? flat.first

        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.muted)
                TextField("Search \(agent.pickerModels.count) models", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($searchFocused)
                    .onSubmit {
                        if let pick = highlighted { commitModel(pick) }
                    }
                    .onKeyPress(.downArrow) {
                        moveHighlight(in: flat, delta: 1)
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        moveHighlight(in: flat, delta: -1)
                        return .handled
                    }
                    .onKeyPress(.escape) {
                        if !query.isEmpty {
                            query = ""
                        } else {
                            done()
                        }
                        return .handled
                    }
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.muted)
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    starredOnly.toggle()
                    highlightedID = nil
                } label: {
                    Image(systemName: starredOnly ? "star.fill" : "star")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(starredOnly ? Palette.accent : Palette.muted)
                        .frame(width: 24, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(starredOnly ? Palette.accent.opacity(0.14) : .clear)
                        )
                }
                .buttonStyle(.plain)
                .help(starredOnly ? "Show all models" : "Show starred models")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            Rectangle().fill(Palette.hairline).frame(height: 1)

            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                        if agent.availableBackends.count > 1 {
                            backendBar
                            Divider()
                        }
                        if trimmedQuery.isEmpty { modelControls }
                        if data.sections.isEmpty {
                            ForEach(flat, id: \.id) { model in
                                modelRow(model, lit: model.id == highlighted?.id, showRoute: true, starred: favs.contains(model.id))
                                    .id(model.id)
                            }
                        } else {
                            ForEach(data.sections) { section in
                                SwiftUI.Section {
                                    ForEach(section.models, id: \.id) { model in
                                        modelRow(model, lit: model.id == highlighted?.id, showRoute: false, starred: favs.contains(model.id))
                                            .id(model.id)
                                    }
                                } header: {
                                    HStack(spacing: 7) {
                                        ProviderMark(provider: section.provider, size: 13)
                                        Text(section.title)
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundStyle(Palette.muted)
                                        Spacer(minLength: 4)
                                        if section.isPlan {
                                            Text("Plan")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(Palette.accent)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 1.5)
                                                .background(Palette.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 12)
                                    .padding(.top, 9)
                                    .padding(.bottom, 4)
                                    .background(Palette.ground)
                                }
                            }
                        }
                        if flat.isEmpty {
                            Text(agent.phase == .starting
                                 ? "Starting \(agent.backend.title)…"
                                 : (starredOnly && trimmedQuery.isEmpty
                                    ? "No starred models yet — click ★ on any model."
                                    : (trimmedQuery.isEmpty
                                       ? "\(agent.backend.title) didn't list selectable models."
                                       : "No model matches “\(query)”")))
                                .font(.system(size: 12.5))
                                .foregroundStyle(Palette.muted)
                                .padding(16)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .onChange(of: highlightedID) { _, now in
                    if let now { reader.scrollTo(now) }
                }
            }
            .frame(height: 245)

            if let info = highlighted {
                Rectangle().fill(Palette.hairline).frame(height: 1)
                detailFooter(for: info)
            }
        }
        .frame(width: 352)
        .onChange(of: query) { _, _ in
            highlightedID = catalogRows(favs: agent.favoriteModelIDs).flat.first?.id
        }
    }

    private func modelRow(_ model: Agent.Model, lit: Bool, showRoute: Bool, starred: Bool) -> some View {
        let selected = model == current

        return HStack(spacing: 8) {
            ProviderMark(provider: model.makerKey, size: 14)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(model.label)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(lit || selected ? Palette.ink : Palette.ink.opacity(0.92))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let tag = model.tag {
                        Text(tag)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(Palette.muted)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Palette.wash, in: Capsule())
                    }
                }
                if showRoute {
                    Text("via \(Agent.Model.said(model.provider))")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            if showRoute && model.billingRank == 0 {
                Text("Plan")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Palette.accent)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Palette.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
            if let window = model.window {
                Text(window)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(Palette.muted.opacity(0.85))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Palette.wash, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
            if selected {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Palette.accent)
            }
            Button {
                agent.toggleFavorite(model)
            } label: {
                Image(systemName: starred ? "star.fill" : "star")
                    .font(.system(size: 10.5))
                    .foregroundStyle(starred ? Palette.accent : Palette.muted.opacity(lit ? 0.7 : 0.35))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(starred ? "Remove from starred" : "Star model")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, showRoute ? 5 : 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(lit || selected ? Palette.hover : .clear)
        )
        .padding(.horizontal, 6)
        .contentShape(Rectangle())
        .onTapGesture { commitModel(model) }
        .onHover { over in if over { highlightedID = model.id } }
        .accessibilityElement(children: .combine)
        .accessibilityValue(Agent.Model.said(model.provider))
    }

    /// Catalog-only facts strip under the list (matching NanoHarness detail card).
    private func detailFooter(for model: Agent.Model) -> some View {
        HStack(spacing: 8) {
            Text("via \(Agent.Model.said(model.provider))")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Palette.muted)
                .lineLimit(1)
            Spacer(minLength: 4)
            if let range = model.reasoningRange {
                factChip(range)
            }
            if let billing = model.billingLabel {
                factChip(billing)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Palette.ground.opacity(0.6))
    }

    private func factChip(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(Palette.muted)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Palette.wash, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .lineLimit(1)
    }

    private func moveHighlight(in flat: [Agent.Model], delta: Int) {
        guard !flat.isEmpty else { return }
        let idx = flat.firstIndex { $0.id == highlightedID } ?? 0
        let next = min(max(0, idx + delta), flat.count - 1)
        highlightedID = flat[next].id
    }

    private func commitModel(_ model: Agent.Model) {
        let levels = model.effortLevels
        let chosenEffort: String?
        if levels.count > 1 {
            let preferred = agent.preferredEffort
            if levels.contains(preferred) {
                chosenEffort = preferred
            } else if levels.contains("medium") {
                chosenEffort = "medium"
            } else {
                chosenEffort = levels.last
            }
        } else {
            chosenEffort = nil
        }
        done()
        agent.choose(model, effort: chosenEffort)
    }
}

/// Capsule reasoning slider 1:1 with NanoHarness `view_picker.zig:slider`:
/// brand-colored capsule fill, illuminated stop dots, continuous pointer drag
/// with alignment haptics, and smooth settle onto stops on release.
private struct EffortCapsuleSlider: View {
    let count: Int
    let index: Int
    let accent: Color
    let compact: Bool
    let onSelect: (Int) -> Void

    @State private var dragFraction: CGFloat?

    private var last: CGFloat { CGFloat(max(1, count - 1)) }
    private var fraction: CGFloat { dragFraction ?? (CGFloat(index) / last) }

    var body: some View {
        let railH: CGFloat = compact ? 28 : 26
        let thumbW: CGFloat = compact ? 40 : 28
        let thumbH: CGFloat = compact ? 30 : 28

        GeometryReader { geo in
            let w = max(thumbW, geo.size.width)
            let travel = max(1, w - thumbW)
            let fillW = max(railH, thumbW + fraction * travel)
            let thumbX = fraction * travel

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Palette.ink.opacity(0.07))
                    .overlay(Capsule().strokeBorder(Palette.hairline, lineWidth: 1))
                    .frame(height: railH)

                Capsule()
                    .fill(
                        LinearGradient(
                            colors: [accent.opacity(0.85), accent],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                    )
                    .frame(width: fillW, height: railH)

                // Stop dots along the rail.
                if count > 1 {
                    ForEach(0..<count, id: \.self) { stop in
                        let stopFrac = CGFloat(stop) / last
                        let x = thumbW / 2 + stopFrac * travel
                        let reached = stopFrac <= fraction + 0.01
                        Circle()
                            .fill(reached ? Color.white.opacity(0.65) : Palette.muted.opacity(0.35))
                            .frame(width: 4.5, height: 4.5)
                            .position(x: x, y: geo.size.height / 2)
                    }
                }

                // Tactile neutral thumb.
                Capsule()
                    .fill(Color.white)
                    .overlay(Capsule().strokeBorder(Color.black.opacity(0.14), lineWidth: 0.75))
                    .shadow(color: .black.opacity(dragFraction != nil ? 0.22 : 0.14), radius: dragFraction != nil ? 6 : 3, y: 1)
                    .frame(width: thumbW, height: thumbH)
                    .offset(x: thumbX)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let raw = min(1, max(0, (value.location.x - thumbW / 2) / travel))
                        dragFraction = raw
                        let snapped = Int((raw * last).rounded())
                        if snapped != index {
                            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                            onSelect(snapped)
                        }
                    }
                    .onEnded { value in
                        let raw = min(1, max(0, (value.location.x - thumbW / 2) / travel))
                        let snapped = Int((raw * last).rounded())
                        if snapped != index {
                            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                            onSelect(snapped)
                        }
                        withAnimation(Motion.snappy) { dragFraction = nil }
                    }
            )
            .animation(dragFraction == nil ? Motion.snappy : nil, value: index)
        }
        .frame(height: compact ? 34 : 32)
    }
}

/// The pages graff read in a row, on one card: each its icon, title and
/// site, and a click away from being a tab of yours.
struct PagesCard: View {
    let pages: [Agent.Entry]
    let open: (URL) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(pages) { page in
                PageLine(page: page, open: open)
            }
        }
        .padding(4)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1))
    }

    private struct PageLine: View {
        let page: Agent.Entry
        let open: (URL) -> Void
        @State private var hovering = false

        var body: some View {
            let url = URL(string: page.key)
            let host = url?.host()?.replacingOccurrences(of: "www.", with: "") ?? ""
            Button { if let url { open(url) } } label: {
                HStack(spacing: 8) {
                    if let icon = url?.host().flatMap({ Favicons.shared.cached($0.lowercased()) }) {
                        Image(nsImage: icon).resizable().frame(width: 14, height: 14)
                    } else {
                        Image(systemName: page.text.hasPrefix("Search: ") ? "magnifyingglass" : "globe")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Palette.muted)
                            .frame(width: 14, height: 14)
                    }
                    Text(page.text)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    Text(host)
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering ? Palette.hover : .clear))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help("Open \(page.key) in a tab")
        }
    }
}

/// One exchange: what was asked, the work graff did on it — thinking, tools,
/// pages read — and the answer it ended on. What came before anything was
/// asked is a turn with no question.
private struct Turn: Identifiable, Equatable {
    let id: UUID
    var you: Agent.Entry?
    var work: [Agent.Entry] = []
    var answer: [Agent.Entry] = []
    var responding = false

    /// A tool can start between two visible messages. It changes the live
    /// status, but must never move a message into the collapsed work list.
    static func split(_ entries: [Agent.Entry]) -> [Turn] {
        var turns: [Turn] = []
        var said: [Agent.Entry] = []
        var asked: Agent.Entry?
        func close() {
            guard asked != nil || !said.isEmpty else { return }
            let boundary = said.lastIndex { $0.kind == .thought || ($0.kind == .tool && $0.artifact == nil) } ?? -1
            var turn = Turn(id: asked?.id ?? said.first?.id ?? UUID(), you: asked)
            for (index, entry) in said.enumerated() {
                if entry.kind == .reply || (index > boundary && entry.kind == .note) {
                    turn.answer.append(entry)
                    if entry.kind == .reply && index > boundary { turn.responding = true }
                } else {
                    turn.work.append(entry)
                }
            }
            turns.append(turn)
        }
        for entry in entries {
            if entry.kind == .you {
                close()
                asked = entry
                said = []
            } else if entry.kind != .thought || entry.thinkingSummary != nil {
                said.append(entry)
            }
        }
        close()
        return turns
    }

    var started: Date? { you?.at ?? work.first?.at }
    var artifacts: [ChatArtifact] {
        var seen = Set<String>()
        return work.compactMap(\.artifact).filter { seen.insert($0.id).inserted }
    }
    var canRecoverVisual: Bool {
        you?.frontend == true && work.contains {
            guard let step = $0.step, $0.status == "completed", step.kind == .edit || step.kind == .write else { return false }
            return step.detail.lowercased().hasSuffix(".html")
        }
    }
    var ended: Date? {
        let workEnd = work.lazy.map(\.until).max()
        let answerEnd = answer.lazy.map(\.until).max()
        switch (workEnd, answerEnd) {
        case let (a?, b?): return max(a, b)
        case let (a?, nil): return a
        case let (nil, b?): return b
        case (nil, nil): return nil
        }
    }
}

extension AgentColumn {
    static func visibleReplies(in entries: [Agent.Entry]) -> [String] {
        Turn.split(entries).flatMap { $0.answer.compactMap { $0.kind == .reply ? $0.text : nil } }
    }

    static func thinkingSummaryLength(in entries: [Agent.Entry]) -> Int {
        guard let turn = Turn.split(entries).last else { return 0 }
        return AgentActivitySummary(turn.work).latestThinking?.thinkingSummary?.count ?? 0
    }
}

/// A turn's question, reported activity and answer. Live work remains
/// visible; completed work folds away so the answer has room to be read.
private struct TurnView: View, Equatable {
    let turn: Turn
    let guide: BrowseGuide?
    let live: Bool
    let full: Bool
    var busy: Bool = false
    let lastUpdate: Date?
    let chatSeed: String
    let waiting: String?
    let visit: (URL) -> Void
    let openPassage: (AgentPassage) -> Void
    let previewing: Bool
    let inline: Bool
    let visualID: UUID?
    let inlineArtifact: ChatArtifact?
    let showVisual: (() -> Void)?
    var onRetry: (() -> Void)? = nil
    var onBranch: ((UUID) -> Void)? = nil
    var onEditPrompt: ((String) -> Void)? = nil
    var onSavePrompt: ((String) -> Void)? = nil
    var onReconnect: (() -> Void)? = nil
    var onReportProblem: (() -> Void)? = nil

    @State private var copied = false
    let feedback: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.turn == rhs.turn && lhs.guide == rhs.guide
            && lhs.live == rhs.live
            && lhs.full == rhs.full
            && lhs.busy == rhs.busy
            && lhs.previewing == rhs.previewing
            && lhs.inline == rhs.inline && lhs.visualID == rhs.visualID
            && lhs.inlineArtifact == rhs.inlineArtifact
            && (lhs.showVisual == nil) == (rhs.showVisual == nil)
            && (lhs.onBranch == nil) == (rhs.onBranch == nil)
            && (lhs.onSavePrompt == nil) == (rhs.onSavePrompt == nil)
            && lhs.lastUpdate == rhs.lastUpdate
            && lhs.chatSeed == rhs.chatSeed
            && lhs.waiting == rhs.waiting
    }

    var body: some View {
        let page = live && turn.you?.frontend == true && turn.answer.last?.kind == .reply
            && FrontendDocument.startsPage(turn.answer.last?.text ?? "")
        VStack(alignment: .leading, spacing: full ? 12 : 10) {
            if let you = turn.you {
                EntryRow(entry: you, full: full, visit: visit, openPassage: openPassage,
                         onEditPrompt: onEditPrompt, onSavePrompt: onSavePrompt)
                    .equatable()
            }
            if !turn.work.isEmpty || live {
                AgentActivity(entries: turn.work, started: turn.started, ended: turn.ended,
                              lastUpdate: lastUpdate, chatSeed: chatSeed,
                              live: live, responding: turn.responding, full: full, visit: visit,
                              guide: guide, design: page || turn.answer.contains { $0.frontend == true },
                              waiting: live ? waiting : nil,
                              onReconnect: onReconnect, onReportProblem: onReportProblem)
            } else if let guide, !turn.answer.isEmpty {
                GuideLabel(guide: guide, full: full)
            }
            ForEach(turn.answer) { entry in
                if inline && entry.id == visualID {
                    VisualSlot(building: false)
                    if entry.frontendHTML != nil {
                        DisclosureGroup("Design notes") {
                            EntryRow(entry: entry, full: full, visit: visit).equatable()
                        }
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(Palette.muted)
                    }
                } else if !previewing, entry.kind == .reply, entry.frontend == true, entry.frontendHTML == nil {
                    DisclosureGroup("HTML source") {
                        EntryRow(entry: entry, full: full, visit: visit).equatable()
                    }
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Palette.muted)
                } else if previewing, entry.kind == .reply, entry.frontend == true || (page && entry.id == turn.answer.last?.id) {
                    if entry.frontendHTML != nil {
                        EntryRow(entry: entry, full: full, visit: visit).equatable()
                    } else if !inline {
                        Label(live ? "Writing index.html…" : "index.html", systemImage: "doc.text")
                            .font(.system(size: 12, weight: .medium, design: .monospaced))
                            .foregroundStyle(Palette.muted)
                    }
                } else {
                    EntryRow(entry: entry, full: full, visit: visit)
                        .equatable()
                }
            }
            ForEach(turn.artifacts) { artifact in
                if artifact == inlineArtifact {
                    VisualSlot(building: false, saved: true)
                } else {
                    ChatArtifactButton(artifact: artifact)
                }
            }
            if inline && page {
                VisualSlot(building: true)
            } else if let showVisual {
                Button(action: showVisual) {
                    Label("Show visual", systemImage: "rectangle.inset.filled")
                        .font(.system(size: 13, weight: .medium))
                        .padding(.horizontal, 12).frame(height: 32)
                        .background(Palette.wash, in: Capsule())
                }
                .buttonStyle(TactilePress())
            }
            if !live, let reply = turn.answer.last(where: { $0.kind == .reply }) {
                foot(reply)
            }
        }
        .animation(Motion.settle, value: live)
    }

    /// Copy, retry, report, and when it was said.
    private func foot(_ reply: Agent.Entry) -> some View {
        HStack(spacing: 12) {
            Button {
                let all = turn.answer.filter { $0.kind == .reply }.map(\.text).joined(separator: "\n\n")
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(all, forType: .string)
                copied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
            } label: {
                Image(systemName: copied ? "checkmark" : "square.on.square")
                    .font(.system(size: 11, weight: .medium))
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Copy")
            .accessibilityLabel("Copy answer")
            if let onBranch {
                Button { onBranch(reply.id) } label: {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Branch from this answer into a new chat")
                .accessibilityLabel("Branch from this answer")
            }
            if let onRetry, !busy {
                Button(action: onRetry) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Ask again")
                .accessibilityLabel("Ask again")
            }
            Button(action: feedback) {
                Image(systemName: "flag")
                    .font(.system(size: 11))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Report a problem with this answer")
            .accessibilityLabel("Report a problem with this answer")
            if !full { Spacer(minLength: 0) }
            // A short stamp leaves the answer's actions easy to find.
            Text(reply.until.formatted(date: Calendar.current.isDateInToday(reply.until) ? .omitted : .abbreviated, time: .shortened))
                .font(.system(size: full ? 11.5 : 10.5))
        }
        .foregroundStyle(Palette.muted)
        .padding(.top, 3)
    }


}

/// One thing said, by you or by it, or one thing it did.
struct EntryRow: View, Equatable {
    let entry: Agent.Entry
    /// On the stage, where the words are set larger.
    var full = false
    var live = false
    let visit: (URL) -> Void
    let openPassage: (AgentPassage) -> Void
    var onEditPrompt: ((String) -> Void)? = nil
    var onSavePrompt: ((String) -> Void)? = nil

    @State private var hoveringPrompt = false
    @State private var copiedPrompt = false

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.entry == rhs.entry && lhs.full == rhs.full && lhs.live == rhs.live
            && (lhs.onSavePrompt == nil) == (rhs.onSavePrompt == nil)
    }

    init(entry: Agent.Entry, full: Bool = false, live: Bool = false, visit: @escaping (URL) -> Void,
         openPassage: ((AgentPassage) -> Void)? = nil, onEditPrompt: ((String) -> Void)? = nil,
         onSavePrompt: ((String) -> Void)? = nil) {
        self.entry = entry
        self.full = full
        self.live = live
        self.visit = visit
        self.openPassage = openPassage ?? { visit($0.url) }
        self.onEditPrompt = onEditPrompt
        self.onSavePrompt = onSavePrompt
    }

    var body: some View {
        switch entry.kind {
        case .you:
            VStack(alignment: .trailing, spacing: 4) {
                if let target = entry.frontendTarget {
                    Label(target.selector, systemImage: "cursorarrow.click")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1).truncationMode(.head)
                        .help(target.selector)
                }
                if let page = entry.page {
                    Label(page, systemImage: "doc.text")
                        .font(.system(size: 10.5))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                }
                if let passage = entry.passage {
                    AgentPassageCard(passage: passage, visit: openPassage)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let images = entry.images, !images.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(images) { item in
                            if let nsImg = item.nsImage {
                                Image(nsImage: nsImg)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .frame(width: 112, height: 80)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(Palette.hairline, lineWidth: 0.75)
                                    )
                                    .help("\(item.label) (\(item.width)×\(item.height))")
                            }
                        }
                    }
                }
                if !entry.text.isEmpty {
                    VStack(alignment: .trailing, spacing: 3) {
                        Text(entry.text)
                            .font(.system(size: full ? 14.5 : 13))
                            .foregroundStyle(Palette.ink)
                            .textSelection(.enabled)
                            .padding(.horizontal, full ? 15 : 11)
                            .padding(.vertical, full ? 9 : 7)
                            .background(full ? Palette.wash : Palette.ink.opacity(0.035), in: RoundedRectangle(cornerRadius: full ? 18 : 14, style: .continuous))

                        let showPromptActions = hoveringPrompt || copiedPrompt
                        HStack(spacing: 8) {
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(entry.text, forType: .string)
                                copiedPrompt = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copiedPrompt = false }
                            } label: {
                                Image(systemName: copiedPrompt ? "checkmark" : "square.on.square")
                                    .font(.system(size: 10, weight: .medium))
                                    .frame(width: 16, height: 16)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Copy prompt")

                            if let onEditPrompt {
                                Button {
                                    onEditPrompt(entry.text)
                                } label: {
                                    Image(systemName: "pencil")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .frame(width: 16, height: 16)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help("Edit in composer")
                            }
                            if let onSavePrompt {
                                Button { onSavePrompt(entry.text) } label: {
                                    Image(systemName: "bookmark")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .frame(width: 16, height: 16)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help("Save as task…")
                                .accessibilityLabel("Save prompt as task")
                            }
                        }
                        .foregroundStyle(Palette.muted)
                        .opacity(showPromptActions ? 1 : 0)
                        .allowsHitTesting(showPromptActions)
                        .animation(Motion.quick, value: showPromptActions)
                    }
                    .onHover { hoveringPrompt = $0 }
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, full ? 80 : 28)
        case .reply:
            ReplyText(text: entry.text, size: full ? 14.5 : 14)
        case .thought:
            if let summary = entry.thinkingSummary {
                VStack(alignment: .leading, spacing: 5) {
                    Label("Thinking", systemImage: "ellipsis")
                        .font(.system(size: full ? 13 : 12, weight: .medium))
                        .foregroundStyle(Palette.ink.opacity(0.72))
                    Text(Agent.rich(summary))
                        .font(.system(size: full ? 14.5 : 13))
                        .foregroundStyle(Palette.ink)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }
        case .tool:
            // A card of its own, as Harness draws a step (AgentCards.swift).
            StepCard(entry: entry, visit: visit)
        case .plan:
            TodoCard(items: entry.todo ?? [], expanded: live)
        case .note:
            Text(entry.text)
                .font(.system(size: 11.5))
                .foregroundStyle(Palette.muted)
                .frame(maxWidth: .infinity, alignment: .center)
        case .page:
            // Drawn with the others on a card (see PagesCard).
            EmptyView()
        }
    }
}

/// A reply's markdown and LaTeX rendered via MarkdownReplyView (MarkdownView.swift).
private struct ReplyText: View {
    let text: String
    var size: CGFloat = 13

    var body: some View {
        MarkdownReplyView(text: text, size: size).equatable()
    }
}

/// graff waiting on you: a question it asked mid-turn, or leave to do
/// something.
private struct AskCard: View {
    let ask: Agent.Ask
    let choose: (Agent.Ask.Option?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(ask.title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(Palette.ink)
                .fixedSize(horizontal: false, vertical: true)
            if let detail = ask.detail, !detail.isEmpty {
                Text(detail)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(6)
                    .textSelection(.enabled)
            }
            if ask.isQuestion {
                // Its choices, if it offered any, one to a line; the field
                // below takes an answer in your own words either way.
                ForEach(ask.options) { option in
                    Pill(option.name) { choose(option) }
                }
                HStack(spacing: 6) {
                    Text("Or type an answer below")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.muted)
                    Spacer(minLength: 0)
                    Pill("Skip") { choose(nil) }
                }
            } else {
                HStack(spacing: 6) {
                    ForEach(ask.options) { option in
                        Pill(option.name, filled: option == ask.options.first(where: \.allows)) {
                            choose(option)
                        }
                    }
                    if !ask.options.contains(where: \.refuses) {
                        Pill("Don't") { choose(nil) }
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.ground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1))
        .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
    }
}

/// Settings › Agent: on or off, where graff is, and signing in to it.
struct AgentPage: View {
    @ObservedObject var browser: Browser
    @ObservedObject var prefs: Preferences
    @ObservedObject var agent: Agent

    /// Where Search found graff, looked up again when the path changes.
    @State private var found: String?
    @State private var looked = false

    var body: some View {
        Card {
            Line("graff", "Open with ⌘; or press . while reading.") {
                HStack(spacing: 10) {
                    if prefs.usesAgent {
                        Pill("Open beside page", filled: true) {
                            browser.tuning = false
                            browser.talkToColumn()
                        }
                        .help("Review the included page and write a question. Return sends it.")
                    }
                    Switch(on: $prefs.usesAgent)
                }
            }
            if prefs.usesAgent {
                Text("graff can read pages, fill forms, run commands and edit files on your Mac without asking before each action. Send only the work you want it to do.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
            }
        }
        if prefs.usesAgent {
            ModelBillingCard(browser: browser)
            TelegramCard(prefs: prefs)
            Card { NanoAttentionSettings(prefs: prefs, agent: agent) }
        }
        MCPSettings(agent: agent, prefs: prefs)
        AccountCard(browser: browser)
        if prefs.usesAgent { AgentBrowserChatCard(chat: agent.browserChat) }
        Card {
            Line("graff", location) {
                HStack(spacing: 6) {
                    if looked, found == nil {
                        Pill("Get graff", filled: true) {
                            browser.tuning = false
                            browser.open(Agent.download, foreground: true)
                        }
                    }
                    if !prefs.agentPath.isEmpty {
                        Pill("Look for it") { use("") }
                    }
                    Pill("Choose…") { choose() }
                }
            }
            Rule()
            Line("Floating selection bar", "Show a quiet Ask / Explain / Rewrite pill when you highlight text on a page") {
                Switch(on: $prefs.selectionToolbar)
            }
            Rule()
            VStack(alignment: .leading, spacing: 6) {
                Text("Personal memory")
                    .font(.system(size: 13))
                    .foregroundStyle(Palette.ink)
                Text("Kept locally on this Mac and included once per chat — writing style, preferred stack, or formatting preferences.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                TextEditor(text: $prefs.agentMemory)
                    .font(.system(size: 12))
                    .frame(height: 62)
                    .padding(6)
                    .scrollContentBackground(.hidden)
                    .background(Palette.wash, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Palette.hairline, lineWidth: 0.75)
                    )
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            Rule()
            Line("Ask about selected text", "Right-click a passage and choose Ask graff about Selection. Review the excerpt and its source before sending") {
                Switch(on: $prefs.agentSelection)
            }
            Rule()
            Line("Automatic agents", "See eight agents on new tabs and in empty chats. Click one for an editable example or type your own task. They use your current graff chat and model.") {
                Switch(on: $prefs.agentGuides)
            }
            Rule()
            Line("Task library", "Save instructions on this Mac. Add them to a draft from chat or the text selection toolbar, then review before sending") {
                Switch(on: $prefs.agentTasks)
            }
            Rule()
            Line("Frontend previews", "Choose Build a frontend in graff to describe a web page, try it beside the chat and save it as HTML. Previews run inline scripts with external resources blocked") {
                Switch(on: $prefs.agentFrontends)
            }
            Rule()
            Line("Keep a conversation per tab", "Switch tabs to pick up each chat and its draft. Pinned chats stay in view. Active work finishes before switching. Chats still appear in history") {
                Switch(on: $prefs.agentTabChats)
            }
            if !prefs.agentTabChats {
                Rule()
                Line("Keep a draft per tab", "Keep unsent text, images, excerpts and mentions with each tab until you close it or quit Browse. Pin a page to keep its draft in view") {
                    Switch(on: $prefs.agentDrafts)
                }
            }
            Rule()
            Line(
                "Quick steps with Jev",
                "On a form or a search's filters, Jev picks each click and field in one quick call, through your CodeGraff sign-in, and graff says what gets typed. The page's words and controls go to Jev as they do to graff's model"
            ) {
                Switch(on: Binding(
                    get: { prefs.agentJev },
                    set: { prefs.agentJev = $0 }
                ))
            }
            Rule()
            Line("Other accounts", "graff login, in Terminal — Codex, Kimi and the other providers graff knows") {
                Pill("Open…") { agent.loginInTerminal() }
            }
        }
        .task(id: prefs.agentPath) {
            looked = false
            if let cached = await AgentEngine.shared.binary(for: .graff, customGraff: prefs.agentPath)?.program.path {
                found = cached
            } else {
                found = await Agent.locate(custom: prefs.agentPath)?.program.path
            }
            looked = true
        }
    }

    private var location: String {
        guard looked else { return "Looking…" }
        guard let found else {
            return prefs.agentPath.isEmpty
                ? "Not found — install graff, or show browse where graff is"
                : "Nothing to run at \(prefs.agentPath)"
        }
        return found.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = true
        panel.prompt = "Use this graff"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        use(url.path)
    }

    /// A different graff: the one running goes, the new one starts the next
    /// time it's wanted.
    private func use(_ path: String) {
        prefs.agentPath = path
        if agent.phase != .asleep { agent.shutDown() }
    }
}
