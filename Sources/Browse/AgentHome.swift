import SwiftUI

/// graff's page, where the Ask tab opens before anything has been said:
/// a place to start a task and return to a conversation. It uses the same
/// composer as the column, so model choices and multiline drafts stay put.
///
/// The address field on an empty tab and ⌘L are untouched by any of this;
/// this is the agent's own page, a tab of its own.
struct AgentHome: View {
    @ObservedObject var browser: Browser
    @ObservedObject var agent: Agent
    @ObservedObject var chats: Chats

    var typing: FocusState<Bool>.Binding

    enum Mode { case search, ask }

    @State private var mode: Mode = .ask
    @State private var typed = ""
    @State private var everything = false
    /// What the chats are being searched for.
    @State private var looking = ""
    @State private var naming: ChatNamePrompt?
    @State private var filter = ChatFilter()
    @State private var shake: CGFloat = 0
    @FocusState private var focused: Bool

    init(browser: Browser, agent: Agent, typing: FocusState<Bool>.Binding) {
        self.browser = browser
        self.agent = agent
        self.chats = agent.chats
        self.typing = typing
    }

    /// As wide as the field and the row of cards under it get.
    private static let measure: CGFloat = 860

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.height < 500 || geo.size.width < 510
            ScrollView {
                VStack(spacing: 0) {
                    Spacer(minLength: compact ? 12 : 32)
                    if mode == .ask && agent.guidesEnabled {
                        GuideStarters(wrapped: geo.size.width < 540, compact: compact) { prompt in
                            agent.prepareDraft(prompt)
                            browser.focusAgent()
                        }
                        .padding(.bottom, compact ? 12 : 18)
                    } else if !compact {
                        BrandMark()
                            .frame(width: 44, height: 44)
                            .accessibilityHidden(true)
                            .padding(.bottom, 18)
                    }
                    Text("What would you like to explore?")
                        .font(.system(size: compact ? 19 : 26, weight: .semibold))
                        .foregroundStyle(Palette.ink)
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                        .padding(.bottom, compact ? 12 : 20)
                    switcher
                        .padding(.bottom, 10)
                    if mode == .ask {
                        AgentComposer(browser: browser, agent: agent, full: true, switchToSearch: { mode = .search; focused = true }, typing: typing)
                            .frame(maxWidth: Metrics.chat)
                        AgentStarters(browser: browser, agent: agent, compact: geo.size.width < 510)
                            .frame(maxWidth: Metrics.chat)
                            .padding(.horizontal, 12)
                    } else {
                        field
                            .frame(maxWidth: Metrics.chat)
                    }
                    if mode == .ask {
                        AgentNotice(browser: browser, agent: agent)
                            .frame(maxWidth: Self.measure - 120, alignment: .leading)
                            .padding(.top, 14)
                    }
                    Spacer(minLength: compact ? 18 : 32)
                    if !chats.all.isEmpty {
                        recent
                            .frame(maxWidth: Self.measure)
                            .padding(.bottom, 28)
                    } else if !compact {
                        Text("Press ⌘; while reading to open chat beside the page.")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.ink.opacity(0.65))
                            .padding(.bottom, 24)
                    }
                }
                .padding(.horizontal, compact ? 14 : 32)
                .frame(maxWidth: .infinity)
                .frame(minHeight: geo.size.height)
            }
            .scrollIndicators(.never)
        }
        .background(Palette.ground)
        .modifier(ChatNaming(chats: chats, prompt: $naming))
        .animation(Motion.settle, value: everything)
        .animation(Motion.quick, value: mode)
    }

    // MARK: - the field

    private var field: some View {
        HStack(spacing: 12) {
            TextField("", text: $typed, prompt: Text("Search or enter an address")
                .foregroundStyle(Palette.ink.opacity(0.65)))
                .textFieldStyle(.plain)
                .font(.system(size: 16))
                .foregroundStyle(Palette.ink)
                .focused($focused)
                .onSubmit(go)
                .onKeyPress(.tab) {
                    mode = .ask
                    browser.focusAgent()
                    return .handled
                }
            HStack(spacing: 6) {
                Text("Tab")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.muted)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Palette.wash, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                Text("to switch")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.muted)
            }
            .fixedSize()
        }
        .padding(.leading, 20)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .frame(minHeight: 56)
        .background(Palette.hover, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1))
        .shadow(color: .black.opacity(0.06), radius: 24, y: 8)
        .modifier(Shake(travel: shake))
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
    }

    /// Search or Ask, the one chosen raised a shade.
    private var switcher: some View {
        HStack(spacing: 2) {
            segment("Search", .search)
            segment("Ask", .ask)
        }
        .padding(3)
        .background(Palette.wash, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .fixedSize()
    }

    private func segment(_ title: String, _ which: Mode) -> some View {
        Button {
            mode = which
            if which == .search { focused = true } else { browser.focusAgent() }
        } label: {
            Text(title)
                .font(.system(size: 13, weight: mode == which ? .medium : .regular))
                .foregroundStyle(mode == which ? Palette.ink : Palette.ink.opacity(0.68))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background {
                    if mode == which {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Palette.ground)
                            .shadow(color: .black.opacity(0.09), radius: 2, y: 1)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(mode == which ? .isSelected : [])
    }

    private func go() {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard browser.visit(text) else { refuse(); return }
        typed = ""
    }

    private func refuse() {
        shake = 0
        withAnimation(.easeOut(duration: 0.5)) { shake = 1 }
    }

    // MARK: - the chats so far

    @ViewBuilder
    private var recent: some View {
        let found = filter.matches(chats, query: looking)
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Chats")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                    .fixedSize()
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.ink.opacity(0.65))
                    TextField("", text: $looking, prompt: Text("Search chats").foregroundStyle(Palette.ink.opacity(0.65)))
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Palette.ink)
                        .accessibilityLabel("Search chats")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: 220)
                .background(Palette.hover, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                if found.count > 4, looking.isEmpty {
                    Button { everything.toggle() } label: {
                        HStack(spacing: 4) {
                            Text(everything ? "Fewer" : "All Chats")
                            Image(systemName: everything ? "chevron.up" : "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .font(.system(size: 12.5))
                        .foregroundStyle(Palette.muted)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            ChatFilters(chats: chats, filter: $filter)
            let shown = everything || !looking.isEmpty ? found : Array(found.prefix(4))
            if shown.isEmpty {
                Text(looking.isEmpty ? filter.emptyMessage : "No chat mentions “\(looking)”.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(Palette.muted)
                    .padding(.vertical, 20)
            }
            VStack(spacing: 4) {
                ForEach(shown) { chat in
                    ChatRow(chat: chat) {
                        browser.openChat(chat)
                    }
                    .contextMenu { ChatMenu(chat: chat, agent: agent, naming: $naming) }
                }
            }
        }
    }
}

/// The same compact conversation row on the Ask page and in its history.
private struct ChatRow: View {
    let chat: Chat
    var selected = false
    let open: () -> Void
    @State private var hovering = false
    @State private var activity = ChatActivity.idle

    private static let previewLimit = 128
    private static var previewCache: [String: AttributedString] = [:]
    private static var previewRing: [String?] = Array(repeating: nil, count: 128)
    private static var previewCursor = 0

    private static func cachedRich(_ text: String) -> AttributedString {
        if let hit = previewCache[text] { return hit }
        let rendered = Agent.rich(text)
        if let evicted = previewRing[previewCursor] {
            previewCache.removeValue(forKey: evicted)
        }
        previewRing[previewCursor] = text
        previewCursor = (previewCursor + 1) % previewLimit
        previewCache[text] = rendered
        return rendered
    }

    private static let ago: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: 8) {
                Group {
                    if activity != .idle { activity }
                    else if chat.isUnread && !chat.isPinned { UnreadMark() }
                    else { Image(systemName: chat.isPinned ? "pin.fill" : "bubble.left") }
                }
                .font(.system(size: 12))
                .foregroundStyle(Palette.muted)
                .frame(width: 16, height: 16)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        if chat.isUnread && chat.isPinned { UnreadMark() }
                        Text(verbatim: chat.title.isEmpty ? "Untitled" : chat.title)
                            .font(.system(size: 13, weight: chat.isUnread ? .semibold : .medium))
                            .foregroundStyle(Palette.ink)
                            .lineLimit(1)
                        if chat.project == nil {
                            Spacer(minLength: 0)
                            timestamp
                        }
                    }
                    Text(Self.cachedRich(chat.failed ?? Self.preview(chat.gist)))
                        .font(.system(size: 12))
                        .foregroundStyle(chat.failed == nil ? Palette.muted : .red.opacity(0.85))
                        .lineLimit(1)
                        .allowsHitTesting(false)
                    if let project = chat.project {
                        HStack(spacing: 6) {
                            Image(systemName: "folder")
                            Text(verbatim: project).lineLimit(1)
                            Spacer(minLength: 0)
                            timestamp
                        }
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Palette.muted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(12)
            .background(selected ? Palette.ink.opacity(0.09) : hovering ? Palette.wash : .clear, in: RoundedRectangle(cornerRadius: 12))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .chatActivity(of: AgentTools.shared.browser?.loadedAgent(for: chat), into: $activity)
        .accessibilityValue(activity.label)
        .help(activity == .idle ? chat.title : "\(chat.title) — \(activity.label)")
    }

    private var timestamp: some View {
        Text(abs(chat.updated.timeIntervalSinceNow) < 60 ? "Now" : Self.ago.localizedString(for: chat.updated, relativeTo: Date()))
            .font(.system(size: 10.5))
            .foregroundStyle(Palette.muted)
            .fixedSize()
    }

    private static func preview(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).map { line in
            var words = line.trimmingCharacters(in: .whitespaces)
            while words.hasPrefix("#") { words.removeFirst() }
            return words.trimmingCharacters(in: .whitespaces)
        }.joined(separator: " ")
    }
}

/// Starting points fill a draft, leaving the question editable before Send.
struct AgentStarters: View {
    let browser: Browser
    @ObservedObject var agent: Agent
    var page: Tab? = nil
    var compact = false
    var inMenu = false
    private var canCompare: Bool { browser.tabs.lazy.filter { AgentMention.eligible($0) }.prefix(2).count > 1 }

    private var hasPage: Bool { page?.isBlank == false }
    private var prompts: [(String, String, String)] {
        var items: [(String, String, String)] = hasPage ? [
            ("Summarize this page", "doc.text", "Summarize this page and highlight its key takeaways."),
            ("Check a claim", "checkmark.shield", "Help me check a claim on this page. Ask which claim, then look for independent sources."),
            canCompare ? ("Compare tabs", "tablecells", "/compare") : ("Find related sources", "text.magnifyingglass", "Find useful sources related to this page and explain what each adds.")
        ] : [
            ("Research a topic", "text.magnifyingglass", "Help me research a topic. Ask what I want to explore, then gather and compare sources."),
            canCompare ? ("Compare tabs", "tablecells", "/compare") : ("Compare sources", "doc.on.doc", "Help me compare sources. Ask what I am comparing and which criteria matter."),
            ("Explore an idea", "lightbulb", "Help me explore an idea. Ask what I have in mind and what I want to understand.")
        ]
        if browser.prefs.agentFrontends { items.append(("Build a frontend", "rectangle.split.2x1", "/frontend")) }
        return items
    }

    private func start(_ prompt: String) {
        if prompt == "/compare" { agent.choosingComparison = true; return }
        if prompt == "/frontend" { browser.showFrontend(); return }
        agent.prepareDraft(prompt)
        browser.focusAgent()
    }

    var body: some View {
        if inMenu {
            ForEach(prompts, id: \.0) { title, icon, prompt in
                Button { start(prompt) } label: { Label(title, systemImage: icon) }
            }
        } else if compact {
            VStack(alignment: .leading, spacing: 1) {
                ForEach(prompts, id: \.0) { title, icon, prompt in
                    CompactStarterRow(title: title, icon: icon, disabled: agent.asking?.isQuestion == true) {
                        start(prompt)
                    }
                }
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { buttons }
                    .fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 8) { buttons }
            }
        }
    }

    private var buttons: some View {
        ForEach(prompts, id: \.0) { title, icon, prompt in
            Button { start(prompt) } label: {
                Label(title, systemImage: icon)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Palette.ink.opacity(0.75))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(Palette.hover, in: RoundedRectangle(cornerRadius: 10))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(agent.asking?.isQuestion == true)
        }
    }
}

private struct CompactStarterRow: View {
    let title: String
    let icon: String
    let disabled: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(hovering ? Palette.accent : Palette.ink.opacity(0.68))
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.ink.opacity(hovering ? 1 : 0.88))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "arrow.down.left")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.accent)
                    .opacity(hovering ? 1 : 0)
            }
            .padding(.horizontal, 9)
            .frame(minHeight: 34)
            .background(hovering ? Palette.hover : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(TactilePress())
        .disabled(disabled)
        .accessibilityLabel(title)
        .accessibilityHint("Inserts a draft you can edit before sending")
        .help("Add to draft")
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
    }
}

/// Chats stay reachable without leaving the page or widening the column.
struct AgentHistoryButton: View {
    let browser: Browser
    let agent: Agent
    let focus: () -> Void
    @State private var open = false

    var body: some View {
        Door(icon: "clock.arrow.circlepath", help: "Recent conversations") { open.toggle() }
            .accessibilityLabel("Recent conversations")
            .popover(isPresented: $open, arrowEdge: .bottom) {
                ChatHistory(agent: agent, chats: agent.chats) { chat in
                    browser.openChat(chat)
                    open = false
                    focus()
                }
                .frame(width: 340, height: 420)
            }
    }
}

/// Dock history when there is room for the conversation alongside it.
/// On a narrow window, the same list floats over the content until a pick.
struct ChatLayout<Content: View>: View {
    let browser: Browser
    let showing: Bool
    let close: () -> Void
    @ViewBuilder let content: (CGSize) -> Content

    var body: some View {
        GeometryReader { geo in
            let width = min(288, geo.size.width)
            let docked = geo.size.width >= 760
            let inset = showing && docked ? width : 0
            let size = CGSize(width: geo.size.width - inset, height: geo.size.height)
            ZStack(alignment: .topLeading) {
                content(size)
                    .frame(width: size.width, height: size.height)
                    .padding(.leading, inset)
                    .accessibilityHidden(showing && !docked)
                if showing {
                    if !docked {
                        Color.black.opacity(0.16).onTapGesture(perform: close)
                    }
                    ChatHistory(agent: browser.agent, chats: browser.chats, close: close) { chat in
                        if browser.openChat(chat), !docked { close() }
                    }
                    .frame(width: width)
                    .overlay(alignment: .trailing) { Palette.hairline.frame(width: 1) }
                    .transition(.move(edge: .leading))
                }
            }
            .clipped()
            .animation(Motion.panelSlide, value: showing)
        }
    }
}

/// Shared by the history popover and both conversation sidebars.
struct ChatHistory: View {
    let agent: Agent
    @ObservedObject var chats: Chats
    var close: (() -> Void)? = nil
    let select: (Chat) -> Void
    @State private var looking = ""
    @State private var naming: ChatNamePrompt?
    @State private var filter = ChatFilter()
    @FocusState private var searching: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Conversations")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.ink)
                Spacer()
                if let close {
                    Door(icon: "sidebar.left", help: "Hide conversations", act: close)
                        .accessibilityLabel("Hide conversations")
                }
            }
            let found = filter.matches(chats, query: looking)
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.muted)
                TextField("Search conversations", text: $looking)
                    .textFieldStyle(.plain)
                    .focused($searching)
                    .onSubmit { if close != nil, let first = found.first { select(first) } }
                if !looking.isEmpty {
                    Button { looking = ""; searching = true } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.muted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .font(.system(size: 12.5))
            .padding(10)
            .background(Palette.wash, in: RoundedRectangle(cornerRadius: 9))
            ChatFilters(chats: chats, filter: $filter)
            ScrollView {
                LazyVStack(spacing: 4) {
                    if found.isEmpty {
                        Text(chats.all.isEmpty ? "Your conversations will appear here." :
                             looking.isEmpty ? filter.emptyMessage : "No conversations found.")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.muted)
                            .padding(.vertical, 24)
                    }
                    ForEach(found) { chat in
                        ChatRow(chat: chat, selected: chat.id == agent.chatID) { select(chat) }
                            .contextMenu { ChatMenu(chat: chat, agent: agent, naming: $naming) }
                    }
                }
            }
        }
        .padding(16)
        .background(Palette.ground)
        .modifier(ChatNaming(chats: chats, prompt: $naming))
        .onAppear { if close != nil { searching = true } }
    }
}

/// What is in the way of talking to graff, if anything: it isn't on
/// this Mac, nobody is signed in, or it stopped. Nothing when all is well.
struct AgentNotice: View {
    let browser: Browser
    @ObservedObject var agent: Agent

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch agent.phase {
            case .missing:
                words("graff isn't on this Mac", "browse runs the `graff` command the CodeGraff app installs. Get it, or show browse where yours is in Settings › Agent.")
                HStack(spacing: 6) {
                    Pill("Get graff", filled: true) { browser.open(Agent.download, foreground: true) }
                    Pill("Settings…") {
                        Store.settings.set("agent", forKey: "settings.page")
                        browser.tuning = true
                    }
                    Pill("Try again") { agent.restart() }
                }
            case .signedOut(let target):
                words(target.title, agent.signInDetail(target))
                if agent.chatGPTLogin != nil {
                    Pill("Cancel") { agent.cancelSignIn() }
                } else {
                    HStack(spacing: 6) {
                        Pill("Sign in", filled: true) { agent.signIn() }
                        Pill("Reconnect") { agent.reconnect() }
                    }
                }
            case .broken(let why) where agent.billingIssue:
                words("Model billing", why)
                AgentBillingActions(agent: agent)
            case .broken(let why):
                words("graff stopped", why)
                HStack(spacing: 6) {
                    Pill("Reconnect", filled: true) { agent.reconnect() }
                    Pill("Report problem") { browser.reportAgentProblem(why, kind: .stalled) }
                }
            default:
                EmptyView()
            }
        }
    }

    @ViewBuilder
    private func words(_ title: String, _ detail: String) -> some View {
        Text(title)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Palette.ink)
        Text(Agent.rich(detail))
            .font(.system(size: 12))
            .foregroundStyle(Palette.muted)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }
}
