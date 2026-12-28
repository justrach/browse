import SwiftUI
import UniformTypeIdentifiers

/// The same input on the Ask page and beside a site. Backed by a dedicated
/// native AppKit `NanoComposerField` + isolated `ComposerBuffer` so typing
/// stays buttery 120 FPS without re-rendering the transcript, while bringing
/// NanoHarness ergonomics: rounded accent caret, `/` slash-command completion,
/// `↑`/`↓` prompt recall, `⌘↩` interrupt/send-queued, context ring, and `⌘⇧E`
/// full-page Write mode.
struct AgentComposer: View {
    @ObservedObject var browser: Browser
    @ObservedObject var agent: Agent
    @ObservedObject private var composer: ComposerBuffer
    @ObservedObject private var tasks = AgentTasks.shared
    var full = false
    var switchToSearch: (() -> Void)? = nil
    var onShowGuide: (() -> Void)? = nil
    var onReconnect: (() -> Void)? = nil

    var typing: FocusState<Bool>.Binding

    @Environment(\.colorScheme) private var scheme
    @State private var measuredHeight: CGFloat = 34
    @State private var editorFocused = false
    @State private var localFocusToken = 0
    @State private var recall = PromptRecallState()
    @State private var slashSelection = 0
    @State private var slashDismissed = false
    @State private var mentionSelection = 0
    @State private var mentionDismissed = false
    @State private var mentionHover = false
    @State private var modelOpenRequest = 0
    @StateObject private var dictation = NanoDictation()
    @State private var writeHover = false
    @State private var attachHover = false
    @State private var imageDropTargeted = false

    init(
        browser: Browser,
        agent: Agent,
        full: Bool = false,
        switchToSearch: (() -> Void)? = nil,
        onShowGuide: (() -> Void)? = nil,
        onReconnect: (() -> Void)? = nil,
        typing: FocusState<Bool>.Binding
    ) {
        self.browser = browser
        self.agent = agent
        self._composer = ObservedObject(wrappedValue: agent.composer)
        self.full = full
        self.switchToSearch = switchToSearch
        self.onShowGuide = onShowGuide
        self.onReconnect = onReconnect
        self.typing = typing
    }

    var body: some View {
        foot
            .onChange(of: browser.agentFocusRequest) { _, _ in
                guard browser.isSelectedAgent(agent) else { return }
                localFocusToken &+= 1
            }
            .onChange(of: typing.wrappedValue) { _, focused in
                if focused { localFocusToken &+= 1 }
            }
            .onChange(of: agent.chatID) { _, _ in
                dictation.cancel()
                recall.reset()
                slashDismissed = false
                mentionDismissed = false
            }
            .onChange(of: browser.activeID) { _, _ in dictation.cancel() }
            .onChange(of: browser.consulting) { _, open in if !open { dictation.cancel() } }
            .onChange(of: browser.tuning) { _, open in if open { dictation.cancel() } }
            .onChange(of: browser.chatHistoryShown) { _, open in if open { dictation.cancel() } }
            .onChange(of: composer.editingQueueID) { _, _ in dictation.cancel() }
    }

    // MARK: - slash completion

    /// Active `/` command token when the draft begins with `/` on a single word.
    private var slashQuery: String? {
        guard composer.editingQueueID == nil,
              agent.asking?.isQuestion != true,
              !slashDismissed,
              composer.text.hasPrefix("/")
        else { return nil }
        let rest = String(composer.text.dropFirst())
        if rest.contains(where: { $0.isWhitespace || $0.isNewline }) { return nil }
        return rest
    }

    private var slashMatches: [NanoSlashCommand] {
        guard composer.editingQueueID == nil, agent.asking?.isQuestion != true, !slashDismissed else { return [] }
        if let token = DiaSkill.insertion(in: composer.text) {
            return DiaSkill.suggestions(for: token.query, customTasks: browser.prefs.agentTasks ? tasks.all : []).map {
                NanoSlashCommand(id: $0.id, name: $0.title, description: $0.isCustom ? "Saved" : "",
                                 icon: $0.icon, action: .skill($0))
            }
        }
        guard let query = slashQuery else { return [] }
        let all = NanoSlashCommand.catalog(
            agentCommands: agent.commands,
            customTasks: browser.prefs.agentTasks ? tasks.all : [],
            working: agent.phase == .working,
            full: full
        )
        let needle = query.lowercased()
        let matches = needle.isEmpty ? all : all.filter { $0.name.lowercased().contains(needle) }
        return Array(matches.prefix(7))
    }

    private var slashMenuOpen: Bool { !slashMatches.isEmpty }

    // MARK: - Dia-style @-tab mentions

    /// Active trailing `@query` token when typing `@` at the start of the draft
    /// or after whitespace.
    private var mentionToken: (query: String, start: String.Index)? {
        guard composer.editingQueueID == nil,
              agent.asking?.isQuestion != true,
              !mentionDismissed,
              !slashMenuOpen
        else { return nil }
        let text = composer.text
        guard let at = text.lastIndex(of: "@") else { return nil }
        if at > text.startIndex {
            let before = text[text.index(before: at)]
            guard before.isWhitespace || before.isNewline else { return nil }
        }
        let after = text[text.index(after: at)...]
        if after.contains(where: { $0.isWhitespace || $0.isNewline }) { return nil }
        return (String(after), at)
    }

    private var mentionCandidates: [AgentMention] {
        guard let token = mentionToken else { return [] }
        var attached = Set(agent.mentionedTabs.map(\.id))
        if let page = agent.pinned ?? (agent.withPage ? contextTab : nil) {
            attached.insert(page.id)
        }
        return AgentMention.choices(
            for: token.query, tabs: browser.tabs, groups: browser.tabGroups, history: browser.history,
            attached: attached, attachedHistory: Set(agent.mentionedHistory.map(\.id))
        )
    }

    private func acceptMentionCandidate(_ chosen: AgentMention) {
        guard let token = mentionToken else { return }
        let remaining = browser.tabs.filter { AgentMention.eligible($0) }
        if case .tab(let tab) = chosen, !remaining.contains(where: { $0 === tab }) { return }
        agent.draft = String(composer.text[..<token.start])
        switch chosen {
        case .tab(let tab):
            agent.mentionTab(tab)
        case .group(_, let members):
            let live = Set(remaining.map(\.id))
            for tab in members where live.contains(tab.id) { agent.mentionTab(tab) }
        case .history(let trace):
            agent.mentionHistory(title: trace.title, url: trace.url)
        }
        mentionSelection = 0
        mentionDismissed = false
        localFocusToken &+= 1
    }

    private func insertAtMention() {
        guard composer.editingQueueID == nil, agent.asking?.isQuestion != true else { return }
        mentionDismissed = false
        mentionSelection = 0
        let current = composer.text
        if current.isEmpty || current.last?.isWhitespace == true || current.last?.isNewline == true {
            agent.draft = current + "@"
        } else if !current.hasSuffix("@") {
            agent.draft = current + " @"
        }
        localFocusToken &+= 1
    }

    private func acceptSlashCommand(_ chosen: NanoSlashCommand) {
        guard slashMatches.contains(chosen) else { return }
        slashDismissed = false
        slashSelection = 0
        switch chosen.action {
        case .newChat:
            agent.draft = ""
            browser.newChatTab()
        case .model:
            agent.draft = ""
            modelOpenRequest &+= 1
        case .fast:
            agent.draft = ""
            agent.choose(serviceTier: agent.serviceTier == .fast ? .standard : .fast)
            localFocusToken &+= 1
        case .ultrafast:
            agent.draft = ""
            agent.choose(serviceTier: agent.serviceTier == .ultrafast ? .standard : .ultrafast)
            localFocusToken &+= 1
        case .stop:
            agent.draft = ""
            agent.stop()
        case .expand:
            agent.draft = ""
            withAnimation(Motion.gentle) {
                if full { browser.talkToColumn() } else { browser.takeStage() }
            }
        case .writeMode:
            agent.draft = ""
            openWriteMode()
        case .feedback:
            agent.draft = ""
            browser.reportAgentProblem()
        case .reconnect:
            agent.draft = ""
            if let onReconnect { onReconnect() } else { agent.reconnect() }
        case .guide:
            agent.draft = ""
            onShowGuide?()
        case .skill(let skill):
            if let token = DiaSkill.insertion(in: composer.text) {
                agent.draft = token.prefix + skill.prompt
                slashDismissed = true
                localFocusToken &+= 1
                return
            }
            if skill.id == "skill-compare" {
                slashDismissed = true
                agent.choosingComparison = true
                return
            }
            // Run immediately when the draft is just the `/skill` token so Dia
            // skills feel effortless (`/` → `/summarize` → ↩).
            agent.draft = "/\(skill.slug)"
            slashDismissed = true
            send()
        case .insert(let prefix):
            agent.draft = prefix
            localFocusToken &+= 1
        }
    }

    private func openWriteMode() {
        guard agent.asking?.isQuestion != true, composer.editingQueueID == nil else { return }
        if agent.frontend?.picking == true { agent.frontend?.picking = false }
        withAnimation(Motion.quick) { agent.writeMode = true }
    }

    // MARK: - model & context footer

    @ViewBuilder
    private var choices: some View {
        HStack(spacing: 6) {
            if agent.pickerModel != nil || agent.availableBackends.count > 1 || agent.phase == .starting || agent.nanoPreferences.agentNanoAttention {
                // Keep an open picker mounted when the first model arrives.
                let current = agent.pickerModel ?? Agent.Model(
                    provider: agent.backend.providerKey,
                    name: agent.backend.rawValue,
                    displayName: agent.phase == .starting ? "Starting \(agent.backend.shortName)…" : agent.backend.title
                )
                ModelPicker(agent: agent, current: current, openRequest: modelOpenRequest)
                    .help("\(current.label) via \(Agent.Model.said(current.provider))\nSwitch model, reasoning effort or speed   /model")
            }
        }
        .disabled(agent.phase == .working)
    }

    private var canSubmit: Bool {
        guard !dictation.active else { return false }
        if composer.editingQueueID != nil { return true }
        if agent.frontend?.picking == true, agent.asking == nil { return false }
        return AgentFeedbackDraft.command(composer.text) != nil || agent.canSend
    }

    private var contextTab: Tab? {
        guard agent.asking?.isQuestion != true, agent.comparison == nil else { return nil }
        if let pinned = agent.pinned { return pinned }
        if !full, let tab = browser.active, !tab.isBlank { return tab }
        return nil
    }

    // MARK: - the foot

    /// Use the same picker as a typed prefix. Nothing runs until a choice
    /// is made, and these shortcuts never replace a draft.
    private func pickerShortcut(_ key: String, _ label: String) -> some View {
        Button {
            guard composer.text.isEmpty else { return }
            slashDismissed = false
            slashSelection = 0
            agent.prepareDraft(key)
            localFocusToken &+= 1
        } label: {
            Text("\(label)   \(key)")
        }
        .accessibilityLabel("Show \(label.lowercased())")
        .help("Show \(label.lowercased())   \(key)")
    }

    private var foot: some View {
        let radius: CGFloat = full ? 22 : 16
        let minH: CGFloat = full ? 36 : 33
        let maxH: CGFloat = full ? 210 : 156
        let dark = scheme == .dark
        let activeSlashMatches = slashMatches
        let isSlashOpen = !activeSlashMatches.isEmpty
        let selectedCommand = min(slashSelection, max(0, activeSlashMatches.count - 1))
        let activeMentionCandidates = isSlashOpen ? [] : mentionCandidates
        let isMentionOpen = !activeMentionCandidates.isEmpty
        // Keyboard and pointer use the same rows, even if a tab closes
        // and the old selection is past the end of the updated list.
        let selectedMention = min(mentionSelection, max(0, activeMentionCandidates.count - 1))
        let isAnyCompletionOpen = isSlashOpen || isMentionOpen

        return VStack(alignment: .leading, spacing: 8) {
            if full, agent.entries.isEmpty, agent.pinned == nil, let tab = browser.active, !tab.isChat, !tab.isBlank, agent.asking == nil {
                Button { agent.pin(tab) } label: {
                    Label("Attach current page", systemImage: "plus")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Palette.muted)
                }
                .buttonStyle(.plain)
                .help("Attach \(tab.label) to this conversation")
            }
            if let passage = agent.passage {
                AgentPassageCard(passage: passage, remove: { agent.passage = nil }, visit: browser.openPassage)
                if agent.asking?.isQuestion == true {
                    Text("Your words answer the question. Selected text stays for your next message.")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            // NanoHarness slash-command or Dia @-tab completion popover anchored above the composer.
            if isSlashOpen {
                slashMenu(matches: activeSlashMatches)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if isMentionOpen {
                mentionMenu(items: activeMentionCandidates, selected: selectedMention)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            // What was typed while it worked, in the order it will go.
            if !agent.queue.isEmpty {
                QueuePanel(agent: agent, full: full)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let progress = AgentPlanProgress(agent.entries, live: agent.phase == .working) {
                TaskProgressButton(progress: progress)
                    .id(progress.id)
                    .padding(.leading, 6)
            }
            VStack(alignment: .leading, spacing: 0) {
                if let tab = contextTab {
                    AgentPageContext(tab: tab, agent: agent, embedded: true, sidebar: !full)
                }
                if agent.frontend != nil, agent.asking == nil, composer.editingQueueID == nil {
                    FrontendTargetBar(agent: agent)
                }
                if agent.comparison != nil, agent.asking?.isQuestion != true, composer.editingQueueID == nil {
                    comparisonStrip
                }
                if ((!agent.mentionedTabs.isEmpty && agent.comparison == nil) || !agent.mentionedHistory.isEmpty), agent.asking?.isQuestion != true {
                    mentionedStrip
                }
                if !agent.pendingImages.isEmpty, agent.asking?.isQuestion != true {
                    pendingImagesStrip
                }

                VStack(alignment: .leading, spacing: full ? 8 : 6) {
                    ZStack(alignment: .topLeading) {
                        if composer.text.isEmpty {
                            Text(prompt)
                                .font(.system(size: full ? 14.5 : 13.5))
                                .foregroundStyle(Palette.ink.opacity(0.65))
                                .padding(.top, 1)
                                .allowsHitTesting(false)
                        }
                        NanoComposerField(
                            text: composer.text,
                            revision: composer.revision,
                            fontSize: full ? 14.5 : 13.5,
                            minHeight: minH,
                            maxHeight: maxH,
                            newlinesOnReturn: false,
                            slashMenuOpen: isAnyCompletionOpen,
                            recallingUnchanged: recall.isShowingUnchanged(composer.text),
                            focusRequest: localFocusToken,
                            measuredHeight: $measuredHeight,
                            isFocused: $editorFocused,
                            onTextChange: { newText in
                                slashDismissed = false
                                slashSelection = 0
                                mentionDismissed = false
                                mentionSelection = 0
                                agent.syncDraftFromEditor(newText)
                            },
                            onSubmit: send,
                            onCommandReturn: commandReturn,
                            onSlashMove: { delta in
                                if isSlashOpen {
                                    let count = activeSlashMatches.count
                                    slashSelection = (selectedCommand + delta + count) % count
                                } else if isMentionOpen {
                                    let count = activeMentionCandidates.count
                                    mentionSelection = (selectedMention + delta + count) % count
                                }
                            },
                            onSlashAccept: {
                                if isSlashOpen {
                                    acceptSlashCommand(activeSlashMatches[selectedCommand])
                                } else if isMentionOpen {
                                    acceptMentionCandidate(activeMentionCandidates[selectedMention])
                                }
                            },
                            onSlashDismiss: {
                                if isSlashOpen { slashDismissed = true }
                                if isMentionOpen { mentionDismissed = true }
                            },
                            onRecall: stepRecall,
                            onEscape: handleEscape,
                            onToggleWriteMode: openWriteMode,
                            onTab: switchToSearch,
                            onPasteImages: { images in
                                agent.attachImages(images)
                            },
                            dictation: dictation
                        )
                        .frame(height: max(minH, min(maxH, measuredHeight)))
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .contentShape(Rectangle())
                    .onTapGesture { localFocusToken &+= 1 }

                    let narrow = !full && browser.prefs.agentWidth < 340
                    let toolSide: CGFloat = narrow ? 20 : 24
                    HStack(spacing: narrow ? 1 : 4) {
                        if (!full || replyBox), agent.asking == nil, composer.editingQueueID == nil {
                            attachmentMenu
                        }
                        if let preview = agent.frontend, preview.inline {
                            Button {
                                withAnimation(Motion.gentle) { agent.frontend?.designNext.toggle() }
                                browser.focusAgent()
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "paintpalette")
                                    Text("Design").fixedSize()
                                    if preview.designNext {
                                        Image(systemName: "xmark").font(.system(size: 9, weight: .medium))
                                    }
                                }
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(preview.designNext ? Palette.onAccent : Palette.muted)
                                .padding(.horizontal, 9)
                                .frame(height: 25)
                                .background(preview.designNext ? Palette.accent : Palette.wash, in: Capsule())
                            }
                            .buttonStyle(TactilePress())
                            .help(preview.designNext ? "Send a normal reply" : "Request a design for the next message")
                            .accessibilityLabel("Design")
                            .accessibilityAddTraits(preview.designNext ? .isSelected : [])
                        }
                        choices
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .layoutPriority(1)
                        if let ctx = agent.context, ctx.window > 0 {
                            ContextUsageRing(used: ctx.used, window: ctx.window, compact: narrow)
                        }
                        if full, agent.asking?.isQuestion != true, composer.editingQueueID == nil {
                            if !replyBox {
                                Button(action: pickImageFiles) {
                                    Image(systemName: "photo.badge.plus")
                                        .font(.system(size: narrow ? 10 : 11, weight: .medium))
                                        .foregroundStyle(attachHover ? Palette.ink : Palette.muted.opacity(0.82))
                                        .frame(width: toolSide, height: toolSide)
                                        .background(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .fill(attachHover ? Palette.hover : .clear)
                                        )
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(TactilePress())
                                .onHover { attachHover = $0 }
                                .animation(Motion.quick, value: attachHover)
                                .help("Attach image (or paste with ⌘V / drag & drop)")
                                .accessibilityLabel("Attach image")
                                if browser.tabs.contains(where: { !$0.isBlank }) {
                                    Button(action: insertAtMention) {
                                        Text("@")
                                            .font(.system(size: narrow ? 11.5 : 12.5, weight: .medium, design: .rounded))
                                            .foregroundStyle(mentionHover ? Palette.ink : Palette.muted.opacity(0.82))
                                            .frame(width: toolSide, height: toolSide)
                                            .background(
                                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                    .fill(mentionHover ? Palette.hover : .clear)
                                            )
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(TactilePress())
                                    .onHover { mentionHover = $0 }
                                    .animation(Motion.quick, value: mentionHover)
                                    .help("Add tabs, groups or recent pages   @")
                                    .accessibilityLabel("Add tabs, groups or recent pages")
                                }
                            }
                            Button(action: openWriteMode) {
                                Image(systemName: "arrow.up.left.and.arrow.down.right")
                                    .font(.system(size: narrow ? 9.5 : 10.5, weight: .medium))
                                    .foregroundStyle(writeHover ? Palette.ink : Palette.muted.opacity(0.8))
                                    .frame(width: toolSide, height: toolSide)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .fill(writeHover ? Palette.hover : .clear)
                                    )
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(TactilePress())
                            .onHover { writeHover = $0 }
                            .animation(Motion.quick, value: writeHover)
                            .help("Expand editor   ⌘⇧E")
                            .accessibilityLabel("Expand editor")
                        }
                        let voiceFirst = !full && browser.prefs.agentDictation && browser.prefs.usesAgent
                            && agent.phase != .working && composer.editingQueueID == nil && !canSubmit
                        DictationButton(voice: dictation, prefs: browser.prefs, prominent: voiceFirst)
                        if !voiceFirst {
                            actions.disabled(dictation.active && agent.phase != .working)
                        }
                    }
                }
                .padding(.leading, full ? 14 : 12)
                .padding(.trailing, 10)
                .padding(.top, full ? 12 : 15)
                .padding(.bottom, full ? 8 : 10)
            }
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .background {
                let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
                shape.fill(Palette.ground)
                    .overlay(shape.fill(Palette.ink.opacity(dark ? (replyBox ? 0.075 : 0.05) : 0)))
                    .shadow(color: .black.opacity(dark ? 0.18 : 0.06), radius: 9, y: 3)
            }
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        imageDropTargeted
                            ? Palette.accent.opacity(0.85)
                            : (editorFocused
                                ? Palette.accent.opacity(full ? (dark ? 0.55 : 0.45) : 0.23)
                                : Palette.ink.opacity(0.15)),
                        lineWidth: imageDropTargeted ? 1.5 : 0.75
                    )
            )
            .onDrop(of: [.image, .fileURL], isTargeted: $imageDropTargeted, perform: handleImageDrop)
            .animation(Motion.quick, value: editorFocused)
            .animation(Motion.quick, value: imageDropTargeted)
        }
        .animation(Motion.quick, value: isSlashOpen)
        .animation(Motion.quick, value: isMentionOpen)
        .animation(Motion.quick, value: agent.mentionedTabs.map(\.id))
        .animation(Motion.quick, value: agent.pendingImages.map(\.id))
        .animation(Motion.settle, value: agent.queue.map(\.id))
        .padding(.horizontal, replyBox ? 20 : full ? 12 : 4)
        .padding(.top, full ? 4 : 6)
        .padding(.bottom, full ? 12 : 4)
    }

    /// Keep the editor and send button in view in short windows. Only the
    /// overflowing list needs its own scroll view and keyboard tracking.
    private func picker<Rows: View>(selected: Int, @ViewBuilder rows: () -> Rows) -> some View {
        let content = rows()
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        return ViewThatFits(in: .vertical) {
            content.fixedSize(horizontal: false, vertical: true)
            ScrollViewReader { proxy in
                ScrollView { content }
                    .frame(minHeight: 88, idealHeight: 144, maxHeight: 150)
                    .onChange(of: selected, initial: true) { _, index in
                        proxy.scrollTo(index)
                    }
            }
        }
        .padding(5)
        .background {
            shape.fill(Palette.ground)
                .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
        }
        .overlay(shape.strokeBorder(Palette.hairline, lineWidth: 0.75))
    }

    private func slashMenu(matches: [NanoSlashCommand]) -> some View {
        let inserting = DiaSkill.insertion(in: composer.text) != nil
        return picker(selected: min(slashSelection, max(0, matches.count - 1))) {
            VStack(alignment: .leading, spacing: 2) {
                if inserting {
                    Text("Insert instructions")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Palette.ink.opacity(0.68))
                        .padding(.horizontal, 9)
                        .padding(.top, 4)
                }
                ForEach(Array(matches.enumerated()), id: \.element.id) { index, cmd in
                    let lit = index == min(slashSelection, max(0, matches.count - 1))
                    Button { acceptSlashCommand(cmd) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: cmd.icon)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(lit ? Palette.accent : Palette.ink.opacity(0.68))
                                .frame(width: 16)
                            Text(verbatim: inserting ? cmd.name : "/\(cmd.name)")
                                .font(.system(size: 12, weight: .medium, design: inserting ? .default : .monospaced))
                                .foregroundStyle(Palette.ink)
                                .lineLimit(1)
                                .layoutPriority(1)
                            Text(cmd.description)
                                .font(.system(size: 11.5))
                                .foregroundStyle(Palette.ink.opacity(0.68))
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 4)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(lit ? Palette.hover : .clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .id(index)
                    .accessibilityAddTraits(lit ? .isSelected : [])
                    .onHover { over in if over { slashSelection = index } }
                }
            }
        }
    }

    private func mentionMenu(items: [AgentMention], selected: Int) -> some View {
        picker(selected: selected) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Add tabs, groups or @history")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Palette.ink.opacity(0.68))
                    .padding(.horizontal, 9)
                    .padding(.top, 4)
                    .padding(.bottom, 2)
                ForEach(Array(items.enumerated()), id: \.element.id) { index, candidate in
                    let lit = index == selected
                    Button { acceptMentionCandidate(candidate) } label: {
                        HStack(spacing: 8) {
                            switch candidate {
                            case .tab(let tab):
                                let host: String = {
                                    guard let h = tab.address?.host(), !h.isEmpty else { return "" }
                                    return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
                                }()
                                Mark(icon: tab.icon, letter: tab.monogram, size: 14)
                                Text(tab.label)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Palette.ink)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                if !host.isEmpty {
                                    Text(host)
                                        .font(.system(size: 11))
                                        .foregroundStyle(Palette.ink.opacity(0.68))
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                            case .group(let group, let members):
                                let dotColor = Spaces.toned(group.colour ?? 0, dark: scheme == .dark)
                                Circle()
                                    .fill(dotColor)
                                    .frame(width: 9, height: 9)
                                    .frame(width: 14, height: 14)
                                Text(group.name)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Palette.ink)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer(minLength: 0)
                                Text("Add \(members.count) \(members.count == 1 ? "tab" : "tabs")")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(Palette.ink.opacity(0.68))
                                    .fixedSize()
                            case .history(let trace):
                                let host = (trace.url.host() ?? "").replacingOccurrences(of: "www.", with: "")
                                Image(systemName: "clock")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(Palette.ink.opacity(0.68))
                                    .frame(width: 14, height: 14)
                                Text(trace.title.isEmpty ? host : trace.title)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(Palette.ink)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                if !host.isEmpty, !trace.title.isEmpty, trace.title != host {
                                    Text(host)
                                        .font(.system(size: 11))
                                        .foregroundStyle(Palette.ink.opacity(0.68))
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(lit ? Palette.hover : .clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .id(index)
                    .accessibilityAddTraits(lit ? .isSelected : [])
                    .accessibilityLabel(mentionLabel(candidate))
                    .onHover { over in if over { mentionSelection = index } }
                }
            }
        }
    }

    private func mentionLabel(_ candidate: AgentMention) -> String {
        switch candidate {
        case .tab(let tab): return "Tab, \(tab.label)"
        case .group(let group, let members): return "Group, \(group.name), add \(members.count) tabs"
        case .history(let trace): return "History, " + (trace.title.isEmpty ? trace.url.host() ?? "" : trace.title)
        }
    }

    /// Pasted / dropped / picked image thumbnails docked neatly inside the composer card.
    private var pendingImagesStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(agent.pendingImages) { item in
                    ZStack(alignment: .topTrailing) {
                        Group {
                            if let nsImg = item.nsImage {
                                Image(nsImage: nsImg)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                            } else {
                                Color.secondary.opacity(0.15)
                                    .overlay(Image(systemName: "photo").foregroundStyle(Palette.muted))
                            }
                        }
                        .frame(width: 56, height: 56)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Palette.hairline, lineWidth: 0.75)
                        )

                        Button { agent.removeImage(item.id) } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 16, height: 16)
                                .background(Circle().fill(Color.black.opacity(0.72)))
                        }
                        .buttonStyle(.plain)
                        .offset(x: 4, y: -4)
                        .help("Remove \(item.label)")
                    }
                    .padding(.top, 4)
                    .padding(.trailing, 4)
                    .help("\(item.label) (\(item.width)×\(item.height))")
                }
            }
            .padding(.horizontal, full ? 14 : 11)
            .padding(.top, 6)
            .padding(.bottom, 4)
        }
    }

    private var replyBox: Bool { full && (agent.frontend?.inline ?? true) && !agent.entries.isEmpty }

    private var attachmentMenu: some View {
        Menu {
            Button(action: pickImageFiles) { Label("Attach images…", systemImage: "photo") }
            Button(action: insertAtMention) { Label("Mention tabs or history", systemImage: "at") }
            if !full {
                Button(action: openWriteMode) { Label("Expand editor", systemImage: "arrow.up.left.and.arrow.down.right") }
                if composer.text.isEmpty, agent.phase == .ready, agent.passage == nil {
                    Divider()
                    pickerShortcut("$", "Instructions")
                    pickerShortcut("/", "Commands")
                    Menu("Suggested tasks") {
                        AgentStarters(browser: browser, agent: agent,
                                      page: agent.pinned ?? (agent.withPage ? browser.active : nil), inMenu: true)
                    }
                }
            }
            if agent.pinned == nil, let tab = browser.active, !tab.isChat, !tab.isBlank {
                Button { agent.pin(tab) } label: {
                    Label("Attach current page", systemImage: "pin")
                }
            }
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.ink.opacity(0.78))
                .frame(width: 26, height: 26)
                .background(Palette.ink.opacity(0.07), in: Circle())
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .help("Attach images or add context")
        .accessibilityLabel("Attach images or add context")
    }

    private func pickImageFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .webP, .gif, .heic, .tiff, .bmp]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Attach"
        guard panel.runModal() == .OK else { return }
        let images = Agent.PastedImage.fromFileURLs(panel.urls)
        agent.attachImages(images)
        localFocusToken &+= 1
    }

    private func handleImageDrop(_ providers: [NSItemProvider]) -> Bool {
        let destination = agent.draftTab
        // Loading a drop can outlast a tab switch. Never attach its bytes
        // to the next tab's draft.
        let deliver: @MainActor ([Agent.PastedImage]) -> Void = { images in
            guard agent.draftTab == destination else {
                browser.announce("The tab changed. Drop the image again to attach it here.")
                return
            }
            agent.attachImages(images)
        }
        var matched = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                matched = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url: URL?
                    if let data = item as? Data {
                        url = URL(dataRepresentation: data, relativeTo: nil)
                    } else {
                        url = item as? URL
                    }
                    guard let url else { return }
                    let encoded = Agent.PastedImage.fromFileURLs([url])
                    if !encoded.isEmpty {
                        DispatchQueue.main.async { deliver(encoded) }
                    }
                }
            } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                matched = true
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let data, let nsImg = NSImage(data: data),
                          let encoded = Agent.PastedImage.encode(nsImg, label: "Dropped image")
                    else { return }
                    DispatchQueue.main.async { deliver([encoded]) }
                }
            }
        }
        return matched
    }

    private var comparisonStrip: some View {
        let titles = agent.mentionedTabs.map(\.label)
        return HStack(spacing: 8) {
            Button { agent.choosingComparison = true } label: {
                HStack(spacing: 7) {
                    Image(systemName: "tablecells")
                    Text(titles.count < 2 ? "Review tabs" : "\(titles.count) tabs").fixedSize()
                    Text(verbatim: titles.joined(separator: " · "))
                        .foregroundStyle(Palette.muted).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    Text("Edit").fixedSize()
                }
                .frame(height: 32)
                .contentShape(Rectangle())
            }
            .help(titles.joined(separator: "\n"))
            .accessibilityHint("Review the pages to compare")
            Button {
                if let criteria = ComparisonPages.criteria(in: agent.draft) { agent.draft = criteria }
                agent.clearMentionedTabs()
            } label: {
                Image(systemName: "xmark").frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .help("Remove comparison")
            .accessibilityLabel("Remove comparison")
        }
        .buttonStyle(.plain)
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(Palette.ink.opacity(0.88))
        .padding(.horizontal, 10)
        .background(Palette.wash.opacity(0.5))
        .overlay(alignment: .bottom) { Divider() }
    }

    /// Attached `@`-mentioned tab pills docked neatly inside the composer card.
    private var mentionedStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(agent.comparison == nil ? agent.mentionedTabs : []) { tab in
                    HStack(spacing: 5) {
                        Button {
                            guard browser.tab(withID: tab.id) === tab else {
                                browser.announce("This tab isn't in the current space")
                                return
                            }
                            browser.select(tab)
                        } label: {
                            HStack(spacing: 5) {
                                if tab.asleep {
                                    Image(systemName: "moon.zzz").foregroundStyle(Palette.muted)
                                } else {
                                    Mark(icon: tab.icon, letter: tab.monogram, size: 12)
                                }
                                Text("@\(tab.label)")
                                    .foregroundStyle(Palette.ink.opacity(0.9))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .frame(maxWidth: 150, alignment: .leading)
                            }
                            .font(.system(size: 11.5, weight: .medium))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(tab.asleep ? "Wake \(tab.label)" : "Show \(tab.label)")
                        .accessibilityLabel(tab.asleep ? "Wake \(tab.label)" : "Show \(tab.label)")
                        Button { agent.unmentionTab(tab.id) } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(Palette.muted)
                                .frame(width: 14, height: 14)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help("Remove \(tab.label)")
                        .accessibilityLabel("Remove \(tab.label)")
                    }
                    .padding(.leading, 7)
                    .padding(.trailing, 5)
                    .frame(height: 24)
                    .background(
                        Capsule()
                            .fill(Palette.accent.opacity(scheme == .dark ? 0.14 : 0.09))
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(Palette.accent.opacity(0.24), lineWidth: 0.75)
                    )
                }
                ForEach(agent.mentionedHistory) { item in
                    HStack(spacing: 5) {
                        Image(systemName: "clock")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Palette.muted)
                        Text("@\(item.title)")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Palette.ink.opacity(0.9))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: 150, alignment: .leading)
                        Button { agent.unmentionHistory(item.id) } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(Palette.muted)
                                .frame(width: 14, height: 14)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help("Remove \(item.title)")
                    }
                    .padding(.leading, 7)
                    .padding(.trailing, 5)
                    .frame(height: 24)
                    .background(
                        Capsule()
                            .fill(Palette.ink.opacity(scheme == .dark ? 0.08 : 0.05))
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(Palette.hairline, lineWidth: 0.75)
                    )
                }
            }
            .padding(.horizontal, full ? 12 : 10)
            .padding(.vertical, 6)
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(scheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.055))
                .frame(height: 1)
        }
    }

    private var actions: some View {
        HStack(spacing: 5) {
            if composer.editingQueueID != nil {
                round(icon: "checkmark", help: "Save to queue   ↩", live: true, act: send)
            } else if AgentFeedbackDraft.command(composer.text) != nil {
                round(icon: "arrow.up", help: "Review feedback", live: true, act: send)
            } else if agent.phase == .working, agent.asking?.isQuestion != true {
                round(icon: "stop.fill", help: "Stop", live: composer.text.isEmpty) { agent.stop() }
                if !composer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    round(icon: "arrow.up", help: "Queue   ↩  ·  Interrupt & send now   ⌘↩", live: true, act: send)
                }
            } else {
                round(icon: "arrow.up", help: "Send   ↩", live: canSubmit, act: send)
                    .disabled(!canSubmit)
            }
        }
    }

    private var prompt: String {
        if composer.editingQueueID != nil { return "Edit queued message…" }
        if agent.asking?.isQuestion == true { return "Answer graff" }
        if agent.phase == .working { return full ? "Queue a follow-up (⌘↩ to interrupt)…" : "Queue a follow-up…" }
        if agent.requestsPage {
            if agent.frontend?.target != nil { return "What should change here?" }
            return agent.frontend?.html == nil ? "Describe a web page…" : "What would you change?"
        }
        if replyBox { return "Reply, or type @ to add context" }
        return full ? "Ask anything, or @ a tab…" : "Give Browse a task or ask anything…"
    }

    private func round(icon: String, help: String, live: Bool, act: @escaping () -> Void) -> some View {
        let size: CGFloat = full ? 30 : 27
        return Button(action: act) {
            Image(systemName: icon)
                .font(.system(size: full ? 11.5 : 10.5, weight: .bold))
                .foregroundStyle(live ? Palette.onAccent : Palette.muted)
                .frame(width: size, height: size)
                .background(live ? Palette.accent : Palette.wash, in: Circle())
        }
        .buttonStyle(TactilePress())
        .accessibilityLabel(help)
        .animation(Motion.snappy, value: live)
        .help(help)
    }

    private func stepRecall(_ delta: Int) {
        guard composer.editingQueueID == nil, agent.asking?.isQuestion != true else { return }
        if let replacement = recall.step(delta: delta, currentText: composer.text, history: agent.sessionPrompts) {
            agent.draft = replacement
        }
    }

    private func handleEscape() {
        if composer.editingQueueID != nil {
            agent.cancelQueueEdit()
            localFocusToken &+= 1
        }
    }

    private func send() {
        guard browser.isSelectedAgent(agent), canSubmit else { return }
        recall.reset()
        slashDismissed = false
        agent.send(page: agent.withPage && !full ? browser.active : nil, frontend: agent.requestsPage)
        if browser.agentFeedback == nil { localFocusToken &+= 1 }
    }

    private func commandReturn() {
        guard browser.isSelectedAgent(agent), !dictation.active else { return }
        recall.reset()
        slashDismissed = false
        agent.sendInterrupt(page: agent.withPage && !full ? browser.active : nil, frontend: agent.requestsPage)
        if browser.agentFeedback == nil { localFocusToken &+= 1 }
    }
}

/// NanoHarness compact context ring + tabular percentage (`DESIGN.md` / `view_session_footer.zig`):
/// muted below 80%, warm warning at 80%+, danger at 95%+.
struct ContextUsageRing: View {
    let used: Int
    let window: Int
    var compact = false

    private var ratio: Double {
        guard window > 0 else { return 0 }
        return min(1, max(0, Double(used) / Double(window)))
    }

    private var percent: Int { Int((ratio * 100).rounded()) }

    private var ringColor: Color {
        if ratio >= 0.95 { return Color(red: 0.88, green: 0.30, blue: 0.30) }
        if ratio >= 0.80 { return Color(red: 0.92, green: 0.62, blue: 0.18) }
        return Palette.muted
    }

    var body: some View {
        HStack(spacing: compact ? 0 : 4) {
            ZStack {
                Circle()
                    .stroke(Palette.ink.opacity(0.12), lineWidth: 1.6)
                Circle()
                    .trim(from: 0, to: max(0.03, ratio))
                    .stroke(ringColor, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 12, height: 12)

            if !compact {
                Text("\(percent)%")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(ratio >= 0.80 ? ringColor : Palette.muted.opacity(0.85))
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, compact ? 3 : 5)
        .frame(height: 22)
        .help("Context window: \(Self.formatTokens(used)) / \(Self.formatTokens(window)) tokens (\(percent)%)")
        .accessibilityLabel("Context window \(percent) percent used")
    }

    private static func formatTokens(_ n: Int) -> String {
        if n >= 1_000_000 { return String(format: "%.1fM", Double(n) / 1_000_000) }
        if n >= 1_000 { return String(format: "%.1fk", Double(n) / 1_000) }
        return "\(n)"
    }
}

/// NanoHarness full-page Write editor (`⌘⇧E`, matching `view_write.zig`):
/// edits the exact same `ComposerBuffer` draft on a distraction-free canvas.
/// Enter inserts a newline; ⌘↩ sends; Esc or ⌘⇧E returns to the chat.
struct NanoWritePage: View {
    @ObservedObject var browser: Browser
    @ObservedObject var agent: Agent
    @ObservedObject private var composer: ComposerBuffer
    let full: Bool
    let close: () -> Void

    @State private var measuredHeight: CGFloat = 240
    @State private var editorFocused = true
    @State private var focusToken = 1

    init(browser: Browser, agent: Agent, full: Bool, close: @escaping () -> Void) {
        self.browser = browser
        self.agent = agent
        self._composer = ObservedObject(wrappedValue: agent.composer)
        self.full = full
        self.close = close
    }

    private var words: Int { NanoSlashCommand.wordCount(composer.text) }
    private var canSend: Bool { !composer.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            // Toolbar
            ZStack {
                if !full { DragStrip() }
                HStack(spacing: 8) {
                    Button(action: close) {
                        HStack(spacing: 5) {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 11, weight: .semibold))
                            Text("Back")
                                .font(.system(size: 12.5, weight: .medium))
                        }
                        .foregroundStyle(Palette.muted)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(Palette.ink.opacity(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(TactilePress())
                    .help("Return to composer   Esc")

                    Spacer(minLength: 4)

                    Text(words == 1 ? "1 word" : "\(words) words")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Palette.muted)
                        .monospacedDigit()
                        .contentTransition(.numericText())

                    Button(action: sendFromWrite) {
                        HStack(spacing: 5) {
                            Text("Send")
                                .font(.system(size: 12, weight: .medium))
                            Text("⌘↩")
                                .font(.system(size: 10.5, weight: .medium))
                                .opacity(0.8)
                        }
                        .foregroundStyle(canSend ? Palette.onAccent : Palette.muted)
                        .padding(.horizontal, 10)
                        .frame(height: 26)
                        .background(canSend ? Palette.accent : Palette.wash, in: Capsule())
                    }
                    .buttonStyle(TactilePress())
                    .disabled(!canSend)
                    .help("Send draft   ⌘↩")
                }
                .padding(.horizontal, full ? 20 : 14)
            }
            .frame(height: full ? 48 : Metrics.strip)
            .overlay(alignment: .bottom) {
                Rectangle().fill(Palette.hairline).frame(height: 1)
            }

            if agent.frontend != nil { FrontendTargetBar(agent: agent) }
            // Full-height writing canvas
            GeometryReader { geo in
                let maxW: CGFloat = full ? 720 : .infinity
                ZStack(alignment: .topLeading) {
                    if composer.text.isEmpty {
                        Text("Do anything…")
                            .font(.system(size: full ? 17 : 15))
                            .foregroundStyle(Palette.muted.opacity(0.6))
                            .padding(.top, 1)
                            .allowsHitTesting(false)
                    }
                    NanoComposerField(
                        text: composer.text,
                        revision: composer.revision,
                        fontSize: full ? 17 : 15,
                        minHeight: max(180, geo.size.height - 32),
                        maxHeight: max(180, geo.size.height - 32),
                        newlinesOnReturn: true,
                        slashMenuOpen: false,
                        recallingUnchanged: false,
                        focusRequest: focusToken,
                        measuredHeight: $measuredHeight,
                        isFocused: $editorFocused,
                        onTextChange: { agent.syncDraftFromEditor($0) },
                        onSubmit: {},
                        onCommandReturn: sendFromWrite,
                        onSlashMove: { _ in },
                        onSlashAccept: {},
                        onSlashDismiss: {},
                        onRecall: { _ in },
                        onEscape: close,
                        onToggleWriteMode: close,
                        onPasteImages: { images in
                            agent.attachImages(images)
                        }
                    )
                    .frame(maxWidth: maxW, maxHeight: .infinity)
                }
                .padding(.horizontal, full ? 32 : 16)
                .padding(.vertical, 16)
                .frame(maxWidth: maxW, maxHeight: .infinity, alignment: .topLeading)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Palette.ground)
        .onAppear { focusToken &+= 1 }
    }

    private func sendFromWrite() {
        guard browser.isSelectedAgent(agent), canSend else { return }
        agent.send(page: agent.withPage && !full ? browser.active : nil, frontend: agent.requestsPage)
        if agent.draft.isEmpty { close() }
    }
}
