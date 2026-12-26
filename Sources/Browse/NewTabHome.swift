import SwiftUI

/// The regular new tab and the temporary ⌘T surface share an entry point.
/// The latter still waits for a destination before it creates a tab.
struct NewTabHome: View {
    let browser: Browser
    @ObservedObject var chats: Chats
    let over: Bool
    @State private var typing = false

    var body: some View {
        ChatLayout(browser: browser, showing: browser.omnibox.showingChats, close: {
            browser.omnibox.showingChats = false
        }) { size in
            ZStack(alignment: .topLeading) {
                if over {
                    Palette.ground.onTapGesture { browser.dismiss() }
                }
                page(width: size.width, height: size.height)
                if !browser.omnibox.showingChats && !chats.all.isEmpty && !typing {
                    Door(icon: "sidebar.left", help: "Show conversations") {
                        browser.omnibox.showingChats = true
                    }
                    .accessibilityLabel("Show conversations")
                    .padding(12)
                }
            }
        }
        .onDisappear { browser.omnibox.showingChats = false }
    }

    private func page(width available: CGFloat, height: CGFloat) -> some View {
        let width = min(828, max(0, available - 48))
        let shelfHeight = min(310, height * 0.43)
        let shelfTop = (height - shelfHeight) * 0.88
        let showShelf = width >= 350 && shelfHeight >= 165
        let fieldTop = showShelf ? shelfTop * 0.62 : max(12, height * 0.42 - 27)
        let markSize = min(60, fieldTop * 0.32)

        return ZStack(alignment: .top) {
            if fieldTop >= 88 {
                BrandMark()
                    .frame(width: markSize, height: markSize)
                    .accessibilityHidden(true)
                    .padding(.top, (fieldTop - markSize) * 0.74)
            }
            if showShelf {
                NewTabShelf(browser: browser, chats: chats, width: width, height: shelfHeight)
                    .padding(.top, shelfTop)
                    .opacity(typing ? 0 : 1)
                    .offset(y: typing && !Motion.reduced ? 6 : 0)
                    .animation(Motion.quick, value: typing)
                    .allowsHitTesting(!typing)
                    .accessibilityHidden(typing)
            }
            NewTabEntry(browser: browser, omnibox: browser.omnibox, width: min(738, width),
                        spaceBelow: height - fieldTop, typing: $typing)
                .padding(.top, fieldTop)
        }
        .frame(width: available, height: height, alignment: .top)
    }
}

private struct NewTabEntry: View {
    let browser: Browser
    let omnibox: OmniboxState
    let width: CGFloat
    let spaceBelow: CGFloat
    @Binding var typing: Bool

    // A search may become a question. An edited question must never leak
    // back to the search engine or its suggestion service when Tab is pressed.
    @State private var asking = false
    @StateObject private var dictation = NanoDictation()
    @State private var design = false
    @State private var question = ""
    @State private var edited = false
    @State private var editorHeight: CGFloat = 22
    @State private var editorFocused = false
    @State private var editorFocus = 1
    @State private var shake: CGFloat = 0
    @Namespace private var mode
    @Environment(\.colorScheme) private var scheme

    private var suggesting: Bool {
        !asking && !omnibox.offers.isEmpty && (!omnibox.typed.isEmpty || omnibox.picked != nil)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 23, style: .continuous)
        let showActions = asking && !question.isEmpty
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                if asking {
                    editor.transition(.identity)
                } else {
                    AddressField(browser: browser, completed: browser.completed,
                                 typedCount: omnibox.typed.count, focusRequest: omnibox.focusRequest,
                                 openingNewTab: browser.openingNewTab, compact: width < 410,
                                 switchToAsk: { choose(true) })
                        .frame(maxWidth: .infinity, minHeight: 22)
                        .transition(.identity)
                }
                if width >= 520, !dictation.active, asking ? question.isEmpty : omnibox.typed.isEmpty {
                    HStack(spacing: 5) {
                        ShortcutBadge(keys: "Tab")
                        Text("to switch").font(.system(size: 12))
                    }
                    .foregroundStyle(Palette.muted)
                    .fixedSize()
                    .accessibilityHidden(true)
                }
                if asking {
                    DictationButton(voice: dictation, prefs: browser.prefs)
                }
                HStack(spacing: 0) {
                    segment("Search", ask: false)
                    segment("Ask", ask: true)
                }
                .padding(3)
                .background(Palette.ink.opacity(0.055), in: Capsule())
                .animation(Motion.reduced ? nil : Motion.glide, value: asking)
                .fixedSize()
            }
            .frame(minHeight: 32)
            if showActions {
                NewTabActions(agent: browser.agent, design: $design, canDesign: browser.prefs.agentFrontends,
                              review: review, submit: submit) { showing in
                    omnibox.choosingModel = showing
                    if !showing && asking && browser.newTabHomeShowing && !omnibox.showingChats { editorFocus &+= 1 }
                }
                .onDisappear { omnibox.choosingModel = false }
                .disabled(dictation.active)
                .transition(Motion.reduced ? .opacity : .opacity.combined(with: .offset(y: -5)))
            }
        }
        .padding(.leading, 18)
        .padding(.trailing, 11)
        .padding(.vertical, 11)
        .frame(width: width)
        .background {
            shape.fill(Palette.ground)
                .overlay(shape.fill(Palette.ink.opacity(scheme == .dark ? 0.075 : 0.012)))
                .shadow(color: .black.opacity(scheme == .dark ? 0.18 : 0.08), radius: 12, y: 5)
        }
        .overlay(shape.strokeBorder(Palette.ink.opacity(0.11), lineWidth: 0.8).allowsHitTesting(false))
        // Animate the first and last character's layout change, never the caret or each keystroke.
        .animation(Motion.reduced ? nil : Motion.settle, value: showActions)
        .modifier(Shake(travel: shake))
        .overlay(alignment: .top) {
            if suggesting {
                OmniboxList(browser: browser, omnibox: omnibox, availableHeight: max(36, spaceBelow - 90))
                    .offset(y: 62)
            }
        }
        .onChange(of: omnibox.refusals) { _, _ in
            shake = 0
            withAnimation(.easeOut(duration: 0.5)) { shake = 1 }
        }
        .onChange(of: suggesting || showActions, initial: true) { _, busy in
            typing = busy
        }
        .onChange(of: omnibox.focusRequest) { _, _ in
            asking = false
            omnibox.showingChats = false
        }
        .onChange(of: omnibox.showingChats) { _, open in
            if open { dictation.cancel() }
            if !open && browser.newTabHomeShowing {
                if asking { editorFocus &+= 1 } else { browser.askFocus() }
            }
        }
    }

    private func segment(_ title: String, ask: Bool) -> some View {
        let selected = asking == ask
        return Button { choose(ask) } label: {
            Text(title)
                .font(.system(size: width < 410 ? 12 : 13.5, weight: .medium))
                .foregroundStyle(selected ? Palette.ink : Palette.ink.opacity(0.62))
                .frame(width: width < 410 ? 50 : 64, height: 26)
                .background {
                    if selected {
                        Raised(corner: 13)
                            .matchedGeometryEffect(id: "mode", in: mode)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(ask ? "Ask graff   Tab" : "Search the web   Tab")
    }

    private func choose(_ ask: Bool) {
        if ask {
            // Carry only the words actually typed, never the suggested ending.
            if !edited { question = omnibox.typed }
            browser.picked = nil
            editorFocus &+= 1
        } else if !asking {
            browser.askFocus()
        }
        asking = ask
    }

    private var editor: some View {
        let limit = min(132, max(24, spaceBelow - 96))
        return ZStack(alignment: .topLeading) {
            if question.isEmpty {
                Text(width < 520 ? "Ask graff" : "Give graff a task or ask anything")
                    .font(.system(size: 15.5))
                    .foregroundStyle(Palette.ink.opacity(0.65))
                    .lineLimit(1)
                    .allowsHitTesting(false)
            }
            NanoComposerField(
                text: question, revision: 0, fontSize: 15.5, minHeight: 22, maxHeight: limit,
                newlinesOnReturn: false, slashMenuOpen: false, recallingUnchanged: false,
                focusRequest: editorFocus, measuredHeight: $editorHeight, isFocused: $editorFocused,
                onTextChange: { question = $0; edited = true }, onSubmit: submit, onCommandReturn: submit,
                onSlashMove: { _ in }, onSlashAccept: {}, onSlashDismiss: {}, onRecall: { _ in },
                onEscape: { choose(false) }, onToggleWriteMode: review, onTab: { choose(false) },
                dictation: dictation
            )
            .frame(height: min(limit, max(22, editorHeight)))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func review() {
        guard !dictation.active else { return }
        let openDesign = design && browser.prefs.agentFrontends && browser.agent.canStartNewTabChat
        browser.openNewTabDraft(question)
        if openDesign { browser.showFrontend() }
    }

    private func submit() {
        guard !dictation.active else { return }
        browser.askFromAddress(question, design: design)
    }
}

private struct NewTabActions: View {
    @ObservedObject var agent: Agent
    @Binding var design: Bool
    let canDesign: Bool
    let review: () -> Void
    let submit: () -> Void
    let modelPresentationChanged: (Bool) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button(action: review) {
                ViewThatFits(in: .horizontal) {
                    Label("Open draft in graff", systemImage: "square.and.pencil").fixedSize()
                    Image(systemName: "square.and.pencil").frame(width: 24, height: 28)
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Palette.ink.opacity(0.75))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open draft in graff")
            .help("Edit your draft or attach a tab before sending")
            if canDesign && agent.canStartNewTabChat {
                Button {
                    withAnimation(Motion.quick) { design.toggle() }
                } label: {
                    ViewThatFits(in: .horizontal) {
                        Label("Design", systemImage: "paintpalette").fixedSize()
                        Image(systemName: "paintpalette")
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(design ? Palette.onAccent : Palette.muted)
                    .padding(.horizontal, 8)
                    .frame(height: 25)
                    .background(design ? Palette.accent : Palette.wash, in: Capsule())
                }
                .buttonStyle(TactilePress())
                .accessibilityLabel("Design")
                .accessibilityAddTraits(design ? .isSelected : [])
                .help("Build an interactive HTML visual in this conversation")
            }
            Spacer(minLength: 0)
            // Keep the same picker mounted while the live catalog replaces the placeholder.
            let current = agent.pickerModel ?? Agent.Model(
                provider: agent.backend.providerKey, name: agent.backend.rawValue,
                displayName: agent.phase == .starting ? "Starting \(agent.backend.shortName)…" : "Default"
            )
            ModelPicker(agent: agent, current: current, onPresentationChange: modelPresentationChanged, fromNewTab: true)
                .disabled(agent.phase == .working)
                .help("Switch agent, model, or reasoning effort")
            if agent.canStartNewTabChat {
                Button(action: submit) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.onAccent)
                        .frame(width: 28, height: 28)
                        .background(Palette.accent, in: Circle())
                }
                .buttonStyle(TactilePress())
                .accessibilityLabel("Send as a new chat")
                .help("Start a new chat   ↩")
            }
        }
        .frame(height: 28)
    }
}

extension Browser {
    /// The Ask segment, ⌘Return and "Ask graff" suggestion all use the same
    /// rules. A page underneath a temporary new tab isn't part of the question.
    func askFromAddress(_ question: String, design: Bool = false) {
        guard newTabHomeShowing else { ask(question); return }
        let words = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, agent.canStartNewTabChat else {
            openNewTabDraft(words)
            return
        }
        if agent.chatID != nil { agent.startOver() }
        agent.prepareDraft(words)
        takeStage()
        if design && prefs.agentFrontends { showFrontend(inline: true) }
        if agent.canSend { agent.send(page: nil, frontend: design && prefs.agentFrontends) }
    }

    func openNewTabDraft(_ words: String) {
        guard !agent.waitingForTab, agent.asking == nil, agent.composer.editingQueueID == nil else {
            announce("Finish the current request before adding a draft")
            return
        }
        if !words.isEmpty { agent.prepareDraft(words) }
        takeStage()
    }

    /// History on a new tab and inside a chat share the same switching rules.
    @discardableResult
    func openChat(_ chat: Chat) -> Bool {
        if chat.id != agent.chatID {
            guard !agent.waitingForTab, agent.canSwitchChat else {
                announce("Finish the current chat before switching")
                return false
            }
            guard agent.passage == nil, agent.comparison == nil else {
                announce("Send or remove the attached context before switching chats")
                return false
            }
            agent.resume(chat)
        }
        if talkOnStage { focusAgent() } else { takeStage() }
        return true
    }
}
