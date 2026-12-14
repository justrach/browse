import SwiftUI

/// Both settings shortcuts lead to the same workspace as the chat menu.
struct MCPSettings: View {
    @ObservedObject var agent: Agent
    @ObservedObject var prefs: Preferences
    @ObservedObject private var connect = Connect.shared
    @State private var page: MCPDestination?

    var body: some View {
        Card {
            Line("MCP tools", "Find browser tools or add servers.") {
                Pill("Manage…") { page = .tools }
                    .accessibilityLabel("Manage MCP tools")
            }
            Rule()
            Line("Connected apps", connect.startupProblem ?? "Use Browse from CodeGraff, Codex and other apps.") {
                HStack(spacing: 10) {
                    Pill(connect.clients.isEmpty ? "Set up…" : "Manage…") { page = .access }
                        .accessibilityLabel(connect.clients.isEmpty ? "Set up connected apps" : "Manage connected apps")
                    Switch(on: Binding(get: { connect.on }, set: connect.switchOn))
                }
            }
        }
        .sheet(item: $page) { destination in
            AgentMCPPanel(agent: agent, prefs: prefs, start: destination)
        }
    }
}

/// A saved grant can outlive the listener. Ready means the app can
/// connect, not that it is currently driving Browse.
enum MCPPairingState: String {
    case paused = "Paused"
    case starting = "Starting"
    case unavailable = "Unavailable"
    case ready = "Ready"

    var icon: some View {
        let symbol: String
        let tint: Color
        switch self {
        case .paused: (symbol, tint) = ("pause.circle", Palette.ink.opacity(0.76))
        case .starting: (symbol, tint) = ("clock", Palette.ink.opacity(0.76))
        case .unavailable: (symbol, tint) = ("exclamationmark.triangle", Palette.unsafe)
        case .ready: (symbol, tint) = ("checkmark.circle.fill", Palette.safe)
        }
        return Image(systemName: symbol).foregroundStyle(tint)
    }
}

extension Connect {
    var pairingState: MCPPairingState {
        if !on { return .paused }
        if startupProblem != nil { return .unavailable }
        return listeningPort == nil ? .starting : .ready
    }
}

private struct MCPSharing: View {
    @ObservedObject private var connect = Connect.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("Allow connected apps").font(.system(size: 13, weight: .medium))
                    .accessibilityHidden(true)
                Spacer()
                Toggle("Allow connected apps", isOn: Binding(get: { connect.on }, set: connect.switchOn))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small).tint(Palette.accent)
            }
            HStack(spacing: 6) {
                if !connect.on {
                    Text(connect.clients.isEmpty ? "Each app needs your approval." : "Access is paused for all paired apps.")
                } else if let problem = connect.startupProblem {
                    connect.pairingState.icon.accessibilityHidden(true)
                    Text(problem).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Retry") { connect.retry() }
                } else if connect.listeningPort != nil {
                    connect.pairingState.icon.accessibilityHidden(true)
                    Text(connect.clients.isEmpty ? "Ready on this Mac" : "Ready on this Mac. Turning this off pauses all apps.")
                } else {
                    ProgressView().controlSize(.small)
                    Text("Starting the local connection…")
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(Palette.ink.opacity(0.76))
            .padding(.bottom, 6)
            Divider()
        }
    }
}

private extension ConnectSetup.App {
    var method: String {
        switch self {
        case .codegraff: return "Pair directly in CodeGraff Settings"
        case .codex, .claude: return "Run a command in Terminal"
        case .json: return "Copy an MCP configuration as JSON"
        }
    }
}

struct MCPAppSetup: View {
    let app: ConnectSetup.App
    @ObservedObject private var connect = Connect.shared
    @State private var showSetup = false

    var body: some View {
        let grants = connect.clients.filter { app.matches($0.name) }
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !connect.on && grants.isEmpty {
                    introduction
                } else {
                    MCPSharing()
                    if !grants.isEmpty {
                        HStack {
                            Text(showSetup ? "Setup" : grants.count == 1 ? "Permissions" : "Saved pairings")
                                .font(.system(size: 14, weight: .semibold))
                                .accessibilityAddTraits(.isHeader)
                            Spacer()
                            if connect.listeningPort != nil {
                                Button(showSetup ? "Show permissions" : "Set up again") { showSetup.toggle() }
                                    .buttonStyle(.link)
                            }
                        }
                        if !showSetup {
                            MCPGrants(clients: grants, state: connect.pairingState, inPreset: true)
                            if app == .codegraff && connect.listeningPort != nil {
                                HStack(spacing: 12) {
                                    Text("Start a new run in CodeGraff to use Browse.")
                                        .font(.system(size: 12))
                                        .foregroundStyle(Palette.ink.opacity(0.76))
                                    Spacer(minLength: 0)
                                    OpenCodeGraff().controlSize(.small)
                                }
                            }
                        }
                    }
                    if connect.listeningPort != nil && (grants.isEmpty || showSetup) {
                        if app == .codegraff {
                            CodeGraffSetup()
                        } else {
                            MCPCommandSetup(app: app)
                        }
                    }
                }
            }
            .font(.system(size: 13))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .onChange(of: connect.listeningPort) { showSetup = false }
        .onChange(of: grants.map(\.id)) { showSetup = false }
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 12) {
            let name = app == .json ? "your app" : app.rawValue
            Text("Connect on this Mac").font(.system(size: 15, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text("Let \(name) open pages with your sign-ins. You’ll compare a code and choose permissions before it gets access.")
                .fixedSize(horizontal: false, vertical: true)
            if !connect.clients.isEmpty {
                Text("This also resumes access for all previously paired apps.")
                    .font(.system(size: 12))
            }
            Button("Turn on connected apps") { connect.switchOn(true) }
                .buttonStyle(.borderedProminent)
                .padding(.vertical, 4)
            Text("Next step · \(app.method)")
                .font(.system(size: 12)).foregroundStyle(Palette.ink.opacity(0.76))
        }
    }
}

/// CodeGraff's Accounts pane initiates pairing. Opening the app alone
/// neither sends a request nor approves one.
private struct CodeGraffSetup: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("1. Pair in CodeGraff").font(.system(size: 14, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text("Select this Mac and open **Settings › Accounts › browse**. Click **Connect** to request a pairing code.")
                .foregroundStyle(Palette.ink.opacity(0.82))
                .fixedSize(horizontal: false, vertical: true)
            OpenCodeGraff()
                .buttonStyle(.borderedProminent)
                .padding(.top, 2)
        }
        MCPVerification()
    }
}

private struct OpenCodeGraff: View {
    @State private var opening = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: open) {
                Label("Open CodeGraff", systemImage: "arrow.up.right.square")
            }
            .disabled(opening)
            .fixedSize()
            if let problem {
                Text(problem).foregroundStyle(Palette.unsafe).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func open() {
        guard !Store.testing else {
            problem = "CodeGraff connects to your regular Browse profile. Open it outside this test window."
            return
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "harness.codegraff.app") else {
            problem = "CodeGraff wasn’t found. Install the Mac app and try again."
            return
        }
        opening = true
        problem = nil
        NSWorkspace.shared.openApplication(at: url, configuration: .init()) { _, error in
            DispatchQueue.main.async {
                opening = false
                if error != nil { problem = "Couldn’t open CodeGraff. Try opening it from Applications." }
            }
        }
    }
}

private struct MCPVerification: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("2. Confirm in Browse").font(.system(size: 14, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            Text("Compare the six-digit codes in both apps. If they match, choose permissions and click **Connect** in Browse.")
                .foregroundStyle(Palette.ink.opacity(0.8))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Resolve the helper only when its instructions are actually needed.
private struct MCPCommandSetup: View {
    let app: ConnectSetup.App
    @State private var setup: ConnectSetup?
    @State private var missing = false
    @State private var copied: String?
    @State private var copyFailed = false
    @State private var pairingHelp = false

    private var instruction: String {
        switch app {
        case .codex: return "Run this command in Terminal, then start a new Codex session."
        case .claude: return "Open your project in Terminal and run this command to add Browse to Claude Code."
        case .json: return "Add the browse entry to mcpServers in your app’s JSON configuration."
        case .codegraff: return app.method
        }
    }

    var body: some View {
        let json = app == .json
        VStack(alignment: .leading, spacing: 9) {
            if let setup {
                Text(pairingHelp ? "1. Show the code in Terminal" : json ? "1. Copy the JSON configuration" : "1. Add Browse to \(app.rawValue)")
                    .font(.system(size: 14, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(pairingHelp ? "Run this command in Terminal to see the pairing code for the same app." : instruction)
                    .foregroundStyle(Palette.ink.opacity(0.8))
                    .fixedSize(horizontal: false, vertical: true)
                command(pairingHelp ? setup.pairingCommand : setup.configuration,
                        label: pairingHelp ? "Copy pairing command" : json ? "Copy JSON" : "Copy command")
                MCPVerification().padding(.top, 8)
                Button(pairingHelp ? "Back to setup" : "Pair again or show the code in Terminal") { pairingHelp.toggle() }
                    .buttonStyle(.link)
                    .font(.system(size: 12.5))
            } else if missing {
                Text("The browse-mcp helper is missing. Open a copy of Browse that includes it.")
                    .foregroundStyle(Palette.unsafe)
            }
        }
        .task(id: app) {
            guard let binary = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("browse-mcp"),
                  FileManager.default.isExecutableFile(atPath: binary.path) else {
                missing = true
                return
            }
            setup = ConnectSetup(app: app, executable: binary.path, world: Store.world)
            missing = setup == nil
        }
        .onChange(of: pairingHelp) { copied = nil; copyFailed = false }
        .task(id: copied) {
            guard copied != nil else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { copied = nil }
        }
    }

    private func command(_ value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: value)
                .font(.system(size: 11.5, design: .monospaced))
                .lineSpacing(2)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                if copyFailed { Text("Copy failed. Select the text to copy it.").font(.caption) }
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    copyFailed = !NSPasteboard.general.setString(value, forType: .string)
                    copied = copyFailed ? nil : value
                } label: {
                    Label(copied == value ? "Copied" : label, systemImage: copied == value ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(11)
        .background(Palette.wash.opacity(0.8), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

struct MCPAppAccess: View {
    let setup: (ConnectSetup.App) -> Void
    @ObservedObject private var connect = Connect.shared
    @State private var hovered: ConnectSetup.App?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 17) {
                MCPSharing()
                if connect.clients.isEmpty {
                    Text("Choose an app to pair").font(.system(size: 14, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)
                    VStack(spacing: 0) {
                        ForEach(ConnectSetup.App.allCases, id: \.self) { app in
                            Button { setup(app) } label: {
                                HStack(spacing: 12) {
                                    MCPDestination.setup(app).icon.frame(width: 20).accessibilityHidden(true)
                                    MCPSetting(app.rawValue, app.method, padding: 9) {
                                        Image(systemName: "chevron.right").foregroundStyle(Palette.muted)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .padding(.horizontal, 9)
                                .background(hovered == app ? Palette.hover : .clear, in: RoundedRectangle(cornerRadius: 9))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .onHover { over in
                                if over { hovered = app } else if hovered == app { hovered = nil }
                            }
                        }
                    }
                } else {
                    MCPGrants(clients: connect.clients, state: connect.pairingState)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

private struct MCPGrants: View {
    let clients: [Connect.Client]
    let state: MCPPairingState
    var inPreset = false
    @State private var revoking: Connect.Client?
    @State private var expanded: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(clients) { client in
                permissions(for: client)
                if client.id != clients.last?.id { Divider() }
            }
        }
        .task(id: clients.map(\.id)) {
            expanded = clients.count == 1 ? Set(clients.map(\.id)) : []
        }
        .alert("Revoke access for \(revoking?.name ?? "this app")?", isPresented: Binding(
            get: { revoking != nil }, set: { if !$0 { revoking = nil } }
        ), presenting: revoking) { client in
            Button("Revoke access", role: .destructive) { Connect.shared.revoke(client.id) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Browse will close this app’s background pages and require a new pairing before it can reconnect.")
        }
    }

    private func permissions(for client: Connect.Client) -> some View {
        let duplicate = clients.contains { $0.name == client.name && $0.id != client.id }
        return DisclosureGroup(isExpanded: Binding(get: { expanded.contains(client.id) }, set: { on in
            if on { expanded.insert(client.id) } else { expanded.remove(client.id) }
        })) {
            VStack(spacing: 0) {
                ForEach(Connect.Scope.allCases) { scope in
                    MCPSetting(scope.title, scope.detail, padding: 6) {
                        Toggle(scope.title, isOn: Binding(
                            get: { client.scopes.contains(scope) },
                            set: { Connect.shared.set(scope, $0, for: client.id) }
                        ))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small).tint(Palette.accent)
                        .accessibilityHint(scope.detail)
                    }
                }
            }
            .padding(.top, 5)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    if !inPreset || duplicate {
                        Text(verbatim: client.name).font(.system(size: 14, weight: .semibold))
                    }
                    if duplicate {
                        Text("Paired \(client.created.formatted(date: .abbreviated, time: .standard))")
                            .font(.system(size: 12)).foregroundStyle(Palette.ink.opacity(0.72))
                    }
                    HStack(spacing: 5) {
                        state.icon.accessibilityHidden(true)
                        let activity = client.used.map { "Last used \($0.formatted(.relative(presentation: .named)))" } ?? "No activity yet"
                        Text("\(state.rawValue) · \(activity)")
                    }
                    .font(.system(size: 12)).foregroundStyle(Palette.ink.opacity(0.76))
                }
                Spacer()
                Text("\(client.scopes.count) of \(Connect.Scope.allCases.count) allowed")
                    .font(.system(size: 12)).foregroundStyle(Palette.ink.opacity(0.76))
                Button("Revoke…", role: .destructive) { revoking = client }
                    .controlSize(.small).accessibilityLabel("Revoke access for \(client.name)")
            }
        }
    }
}
