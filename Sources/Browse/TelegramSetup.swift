import SwiftUI
import CoreImage.CIFilterBuiltins

struct TelegramCard: View {
    @ObservedObject var prefs: Preferences
    @ObservedObject private var chat = TelegramSession.shared
    @State private var showing = false

    var body: some View {
        Card {
            Line("Telegram", detail) {
                Pill(chat.phase == .off ? "Set up…" : "Open…") { showing = true }
            }
            if chat.browserAccess {
                Rule()
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("Full browser access is on").font(.system(size: 12, weight: .medium))
                    Spacer()
                    Pill("Turn off") { chat.setBrowserAccess(false) }
                        .accessibilityLabel("Turn off full browser access")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
            }
        }
        .sheet(isPresented: $showing) { TelegramSetup(prefs: prefs) }
    }

    private var detail: String {
        switch chat.phase {
        case .linked(let name): return "Connected to \(name) · " + (chat.working ? "Working" : "Ready")
        case .practice: return "Local test · Telegram is disconnected"
        case .off: return "Send tasks from your phone using Graff on this Mac"
        default: return "Finish pairing your phone"
        }
    }
}

/// Keep a stop control on the Mac even after the pairing sheet is closed.
struct TelegramActivity: View {
    @ObservedObject private var chat = TelegramSession.shared

    var body: some View {
        if chat.browserAccess, chat.working, case .linked(let name) = chat.phase {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(verbatim: "Telegram · \(name) · Full browser access")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Palette.ink).lineLimit(1)
                Pill("Stop", action: chat.stop)
                Pill("Turn off") { chat.setBrowserAccess(false) }
                    .help("Stop the task and turn off full browser access")
            }
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .padding(.vertical, 5)
            .background(Palette.ground, in: Capsule())
            .overlay(Capsule().strokeBorder(Palette.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(0.14), radius: 18, y: 6)
        }
    }
}

struct TelegramSetup: View {
    @ObservedObject var prefs: Preferences
    @ObservedObject private var chat = TelegramSession.shared
    @ObservedObject private var billing = ModelBilling.shared
    @Environment(\.dismiss) private var dismiss
    @State private var token = ""
    @State private var error: String?
    @State private var draft = ""
    @State private var confirmingAccess = false
    @FocusState private var typing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "paperplane.fill")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.white)
                    .frame(width: 39, height: 39)
                    .background(.blue.gradient, in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Telegram").font(.system(size: 17, weight: .semibold))
                    Text(subtitle).font(.system(size: 12)).foregroundStyle(Palette.muted)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            switch chat.phase {
            case .off: setup
            case .connecting:
                HStack { ProgressView().controlSize(.small); Text("Checking your bot…") }
            case .pairing(let url): pairing(url)
            case let .confirm(name, id):
                VStack(alignment: .leading, spacing: 9) {
                    Text("Is this your account?").font(.headline)
                    Text(verbatim: "\(name) · Telegram ID \(id)").textSelection(.enabled)
                    detail("Only approve your own account. Its messages will use your Graff model and allowance on this Mac.")
                    HStack {
                        Button("Approve", action: chat.approve).buttonStyle(.borderedProminent)
                        Button("Use a different account", action: chat.reject)
                    }
                }
            case .practice, .linked: conversation
            }
            if let message = error ?? chat.notice {
                Label(message, systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            if chat.phase != .off {
                HStack {
                    Button(closeLabel) {
                        chat.disconnect()
                        draft = ""
                    }
                    Spacer()
                    if chat.working {
                        Button("Stop", action: chat.stop)
                    } else if !chat.turns.isEmpty {
                        Button("New chat", action: chat.clear)
                    }
                }
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(Palette.ink)
        .padding(24)
        .frame(width: 500)
        .background(Palette.ground)
        .animation(Motion.quick, value: chat.phase)
        .onChange(of: chat.phase) { _, _ in confirmingAccess = false }
        .alert("Allow full browser access?", isPresented: $confirmingAccess) {
            Button("Cancel", role: .cancel) {}
            Button("Allow for This Connection", role: .destructive) { chat.setBrowserAccess(true) }
        } message: {
            Text(verbatim: accessWarning)
        }
        .onDisappear {
            token = ""
            if chat.phase == .practice { chat.disconnect() }
        }
    }

    private var subtitle: String {
        switch chat.phase {
        case .linked(let name): return "\(name) · @\(chat.bot)"
        case .practice: return "Local test · No messages sent to Telegram"
        case .pairing, .confirm: return "Pair @\(chat.bot)"
        default: return "Send a task from your phone"
        }
    }

    private var closeLabel: String {
        switch chat.phase {
        case .practice: "Back to setup"
        case .linked: "Disconnect"
        default: "Cancel setup"
        }
    }

    private func detail(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).lineSpacing(2)
            .foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
    }

    private var model: String {
        let route = prefs.agentModel.split(separator: "/", maxSplits: 1)
        guard route.count == 2 else { return prefs.agentModel.isEmpty ? "Graff default" : prefs.agentModel }
        let selected = Agent.Model(provider: String(route[0]), name: String(route[1]))
        let provider = selected.provider == "codegraff" ? "CodeGraff · " + billing.payer : Agent.Model.said(selected.provider)
        return selected.label + " · " + provider
    }

    private var setup: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 7) {
                Text("1   Create a dedicated bot").font(.headline)
                detail("Send /newbot to @BotFather in Telegram. Choose a name and a username, then copy the token.")
                Button("Open BotFather ↗") { open("BotFather") }
                    .buttonStyle(.link)
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("2   Connect and pair your phone").font(.headline)
                HStack(spacing: 10) {
                    SecureField("Bot token", text: $token)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { connect() }
                    Button("Connect") { connect() }
                        .buttonStyle(.borderedProminent).disabled(token.isEmpty)
                }
                detail("Browse skips pending messages. The token stays in memory until you disconnect or quit. Keep this Mac awake and Browse open.")
            }
            Divider()
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    detail("Your plan or credits apply. By default, you approve each Gmail summary on this Mac.")
                }
                Spacer()
                Button("Try without a bot") {
                    token = ""
                    start(nil)
                    draft = BrowseGuide.tally.starter
                    typing = true
                }
            }
        }
    }

    private func open(_ bot: String, link: URL? = nil) {
        var parts = URLComponents(string: "tg://resolve")
        parts?.queryItems = [URLQueryItem(name: "domain", value: bot)]
            + (link.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? [])
        if let url = parts?.url, NSWorkspace.shared.urlForApplication(toOpen: url) != nil,
           NSWorkspace.shared.open(url) { return }
        if let url = link ?? URL(string: "https://t.me/\(bot)") { NSWorkspace.shared.open(url) }
    }

    private func pairing(_ url: URL) -> some View {
        HStack(spacing: 18) {
            if let image = Self.qr(url) {
                Image(decorative: image, scale: 1).interpolation(.none).resizable()
                    .frame(width: 136, height: 136).padding(9).background(.white, in: RoundedRectangle(cornerRadius: 10))
            }
            VStack(alignment: .leading, spacing: 9) {
                Text("Scan with your phone").font(.headline)
                detail("Tap Start in Telegram, then approve your account on this Mac. The link expires in five minutes.")
                Button("Open in Telegram ↗") { open(chat.bot, link: url) }
            }
        }
    }

    private static func qr(_ url: URL) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        guard let image = filter.outputImage else { return nil }
        return CIContext().createCGImage(image, from: image.extent)
    }

    private var accessWarning: String {
        let recipient: String
        if case .linked(let name) = chat.phase {
            recipient = "Anyone using \(name) via @\(chat.bot) can direct Graff. Replies go back to that Telegram chat."
        } else {
            recipient = "This local test uses your real browser. No replies go to Telegram."
        }
        return """
        \(recipient)

        Graff can search, read regular tabs, take page screenshots, run page scripts and submit forms without asking again, even on signed-in sites like Gmail. This can send messages, change account data or make purchases.

        Private page content may go to your selected model (\(model)). Switching modes clears the chat on this Mac. Access lasts until you turn it off, disconnect or quit Browse.
        """
    }

    private var accessControl: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("Full browser access").fontWeight(.medium)
                }
                detail(chat.browserAccess
                    ? "Graff can read signed-in pages and act without asking, including in Gmail."
                    : "Allow Graff to search, read and act on signed-in pages without asking each time.")
            }
            Spacer(minLength: 0)
            Toggle("Full browser access", isOn: Binding(
                get: { chat.browserAccess },
                set: { enabled in
                    if enabled { confirmingAccess = true }
                    else { chat.setBrowserAccess(false) }
                }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(chat.working && !chat.browserAccess)
        }
        .padding(12)
        .background(chat.browserAccess ? Color.orange.opacity(0.1) : Palette.wash, in: RoundedRectangle(cornerRadius: 10))
    }

    private var conversation: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(model).lineLimit(1).truncationMode(.middle).fontWeight(.medium)
                Spacer()
                if !prefs.agentEffort.isEmpty { detail(prefs.agentEffort.capitalized) }
            }
            accessControl
            if chat.turns.isEmpty {
                if chat.browserAccess {
                    detail("Try “Summarize the page I’m on” or “Search for reviews of the camera in my current tab.”")
                } else if chat.phase == .practice {
                    detail("Try a sample or type a message. The reply uses your actual Graff model and allowance.")
                } else {
                    detail("Send a question to @\(chat.bot) in Telegram. Use /stop to interrupt a task or /new to start fresh.")
                }
            } else {
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(chat.turns) { turn in
                                Text(verbatim: turn.question)
                                    .padding(.horizontal, 12).padding(.vertical, 8)
                                    .background(Palette.wash, in: RoundedRectangle(cornerRadius: 14))
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                                    .padding(.leading, 32)
                                HStack(alignment: .top, spacing: 8) {
                                    if let guide = turn.guide {
                                        GuideAvatar(guide: guide, size: 26, active: turn.answer.isEmpty)
                                    }
                                    if turn.answer.isEmpty {
                                        ProgressView().controlSize(.small)
                                        detail(chat.awaitingApproval ? "Waiting for approval on this Mac…" :
                                               (turn.guide?.name ?? "Graff") + " is working…")
                                    } else {
                                        Text(verbatim: turn.answer).textSelection(.enabled).lineSpacing(2)
                                    }
                                }
                            }
                            Color.clear.frame(height: 1).id("end")
                        }
                        .padding(.trailing, 6)
                    }
                    .frame(height: 216)
                    .onChange(of: chat.turns.last?.id, initial: true) { _, _ in reader.scrollTo("end") }
                    .onChange(of: chat.working) { _, working in
                        if !working { reader.scrollTo("end") }
                    }
                }
            }
            if chat.phase == .practice {
                HStack(spacing: 8) {
                    TextField("Ask a question", text: $draft)
                        .textFieldStyle(.plain).focused($typing)
                        .onSubmit(send)
                    Button(action: send) {
                        Image(systemName: "arrow.up.circle.fill").font(.system(size: 24))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Send to Graff")
                    .disabled(!canSend)
                }
                .padding(10)
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Palette.hairline))
                if draft.utf16.count > 4096 { detail("Shorten your message to 4,096 characters.") }
            } else {
                if chat.browserAccess {
                    detail("Send /inbox for a Gmail summary without a Mac prompt. Done leaves full access on.")
                } else {
                    detail("Send /inbox with Gmail open in Browse. Approve each summary on this Mac. Done keeps Telegram connected.")
                }
                detail("Keep Browse running. Disconnect clears this chat on the Mac.")
            }
        }
    }

    private var canSend: Bool {
        !chat.working && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && draft.utf16.count <= 4096
    }

    private func send() {
        guard canSend else { return }
        chat.practice(draft)
        draft = ""
    }

    private func connect() {
        do {
            let api = try TelegramAPI(token: token)
            token = ""
            start(api)
        } catch {
            self.error = TelegramError.invalidToken.localizedDescription
        }
    }

    private func start(_ api: TelegramTransport?) {
        guard prefs.usesAgent else { return }
        error = nil
        chat.start(transport: api, guides: prefs.agentGuides, inbox: { [prefs, weak chat] in
            guard let chat else { throw CancellationError() }
            return try await TelegramMailbox.summarize(prefs: prefs, session: chat)
        }, browser: { [prefs, weak chat] prompt in
            guard let chat, chat.browserAccess, prefs.usesAgent,
                  let command = await Agent.locate(custom: prefs.agentPath),
                  let window = Links.browser, window.prefs === prefs else { throw CocoaError(.executableNotLoadable) }
            try Task.checkCancellation()
            return try await AgentTools.shared.withTelegramTools(in: window) { tools in
                guard chat.browserAccess else { throw CancellationError() }
                return try await BriefCommand().telegram(command.program, prompt: prompt,
                    model: prefs.agentModel, effort: prefs.agentEffort, browser: tools)
            }
        }, revoke: {
            AgentTools.shared.revokeTelegramTools()
        }) { [prefs] prompt in
            guard prefs.usesAgent, let command = await Agent.locate(custom: prefs.agentPath), prefs.usesAgent
            else { throw CocoaError(.executableNotLoadable) }
            try Task.checkCancellation()
            return try await BriefCommand().telegram(command.program, prompt: prompt,
                                                      model: prefs.agentModel, effort: prefs.agentEffort)
        }
        prefs.$usesAgent.sink { [weak chat] enabled in
            if !enabled { chat?.disconnect() }
        }.store(in: &chat.observers)
        NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
            .sink { [weak chat] _ in chat?.disconnect() }
            .store(in: &chat.observers)
    }
}
