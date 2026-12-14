import SwiftUI

/// A compact settings row with enough room for server names and scope
/// descriptions, including when a custom command has a very long path.
struct MCPSetting<Control: View>: View {
    let title: String
    let detail: String
    let padding: CGFloat
    @ViewBuilder let control: () -> Control

    init(_ title: String, _ detail: String, padding: CGFloat = 10, @ViewBuilder control: @escaping () -> Control) {
        self.title = title
        self.detail = detail
        self.padding = padding
        self.control = control
    }

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 12)).foregroundStyle(Palette.ink.opacity(0.74))
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            control().fixedSize()
        }
        .padding(.vertical, padding)
    }
}

struct MCPServers: View {
    @ObservedObject var agent: Agent
    @ObservedObject var prefs: Preferences
    let edit: (AgentMCPServer) -> Void
    @State private var removing: AgentMCPServer?
    @State private var setupIssue: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if !prefs.agentMCPServers.isEmpty {
                        heading("Your servers")
                        ForEach($prefs.agentMCPServers) { $server in
                            MCPServerRow(server: $server, edit: edit) { removing = $0 }
                            Rule(inset: 31)
                        }
                    }
                    heading("Add a server").padding(.top, prefs.agentMCPServers.isEmpty ? 0 : 14)
                    MCPAddRow(symbol: "globe", title: "HTTP server", detail: "Connect to a local or HTTPS address.") {
                        edit(AgentMCPServer())
                    }
                    Rule(inset: 31)
                    MCPAddRow(symbol: "terminal", title: "Local command", detail: "Choose a program to run on this Mac.") {
                        edit(AgentMCPServer(transport: .stdio))
                    }
                    if !prefs.agentMCPServers.contains(where: { $0.endpoint == AgentMCPServer.figmaURL }) {
                        Rule(inset: 31)
                        MCPAddRow(symbol: "square.on.square", title: "Figma Desktop",
                                  detail: "Enable the local server in Figma’s Dev Mode.") {
                            guard let figma = AgentMCPServer.figma(among: prefs.agentMCPServers) else { return }
                            setupIssue = figma.problem(among: prefs.agentMCPServers)
                            if setupIssue == nil { prefs.agentMCPServers.append(figma) }
                        }
                        if let setupIssue {
                            Text(setupIssue).font(.system(size: 12)).foregroundStyle(Palette.unsafe)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Divider().padding(.top, 6)
                    MCPSetting("Include servers from graff and other apps", "These servers can run programs in every chat.", padding: 8) {
                        Toggle("Include servers from graff and other apps", isOn: $prefs.agentAllTools)
                            .labelsHidden().toggleStyle(.switch).controlSize(.small).tint(Palette.accent)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            Divider()
            HStack(spacing: 10) {
                Text(footer)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.ink.opacity(0.74))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if pending {
                    Button("Reconnect") { agent.reconnect() }
                        .buttonStyle(.borderedProminent)
                        .disabled(!canReconnect)
                }
            }
        }
        .onChange(of: prefs.agentMCPServers) { setupIssue = nil }
        .alert("Remove \(removing?.name ?? "server")?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { server in
            Button("Remove", role: .destructive) {
                prefs.agentMCPServers.removeAll { $0.id == server.id }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The current chat keeps its tools until you reconnect or start a new chat.")
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.system(size: 13.5, weight: .semibold))
            .padding(.bottom, 4).accessibilityAddTraits(.isHeader)
    }

    private var pending: Bool { agent.needsMCPReconnect && prefs.usesAgent }
    private var canReconnect: Bool { agent.phase == .ready && !agent.waitingForTab && agent.asking == nil }
    private var footer: String {
        if pending {
            return canReconnect
                ? "Reconnect or start a new chat to apply changes."
                : "This chat still has its previous tools. Reconnect once graff is idle."
        }
        if agent.backend != .graff { return "Choose graff to use the servers you add here." }
        return "Only add servers you trust. Changes take effect in new chats."
    }
}

private struct MCPServerRow: View {
    @Binding var server: AgentMCPServer
    let edit: (AgentMCPServer) -> Void
    let remove: (AgentMCPServer) -> Void
    @State private var confirmRun = false
    @State private var request: UUID?
    @State private var result: Result<Int, MCPServerProbe.Failure>?

    private var address: String {
        if server.transport == .stdio { return URL(fileURLWithPath: server.endpoint).lastPathComponent }
        guard var url = URLComponents(string: server.endpoint) else { return "HTTP" }
        url.path = ""
        return url.string ?? "HTTP"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 9) {
                Button { edit(server) } label: {
                    HStack(spacing: 11) {
                        Image(systemName: server.transport == .http ? "globe" : "terminal")
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(server.name).font(.system(size: 13, weight: .medium))
                            Text(verbatim: address)
                                .font(.system(size: 12))
                                .foregroundStyle(Palette.ink.opacity(0.74))
                        }
                        .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                    }
                    .frame(height: 50)
                    .contentShape(Rectangle())
                }
                .help("Edit \(server.name)")
                .buttonStyle(.plain)
                testButton
                Menu {
                    Button("Edit…") { edit(server) }
                    Button("Remove…", role: .destructive) { remove(server) }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 22, height: 22)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Options for \(server.name)")
                Toggle("Use \(server.name)", isOn: $server.enabled)
                    .labelsHidden().toggleStyle(.switch).controlSize(.small).tint(Palette.accent)
            }
            if let result {
                status(result)
                    .font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 31)
                    .padding(.bottom, 10)
            }
        }
        .alert("Run \(server.name) to test the connection?", isPresented: $confirmRun) {
            Button("Run and Test") { request = UUID() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This starts the saved command with your Mac permissions and asks for its tool list. Only run programs you trust.")
        }
        .onChange(of: server) { request = nil; result = nil; confirmRun = false }
        .onDisappear { request = nil }
        .task(id: request) {
            guard let attempt = request else { return }
            result = nil
            let outcome = await MCPServerProbe.check(server)
            guard !Task.isCancelled, attempt == request else { return }
            result = outcome
            request = nil
        }
    }

    @ViewBuilder private var testButton: some View {
        if request != nil {
            ProgressView().controlSize(.small)
            Button("Cancel") { request = nil }
                .controlSize(.small)
                .accessibilityLabel("Cancel test for \(server.name)")
        } else {
            Button("Test Connection") {
                if server.transport == .stdio { confirmRun = true } else { request = UUID() }
            }
            .controlSize(.small)
            .fixedSize()
            .accessibilityLabel("Test connection to \(server.name)")
            .help(server.transport == .stdio ? "Run the saved command to list its tools" : "Connect and list tools without calling them")
        }
    }

    @ViewBuilder private func status(_ outcome: Result<Int, MCPServerProbe.Failure>) -> some View {
        switch outcome {
        case .success(let count):
            Label {
                Text(count == 1 ? "Test passed · 1 tool" : "Test passed · \(count) tools")
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.safe)
            }
        case .failure(let issue):
            Label(issue.message(for: server), systemImage: "exclamationmark.triangle")
                .foregroundStyle(Palette.unsafe)
        }
    }
}

private struct MCPAddRow: View {
    let symbol: String
    let title: String
    let detail: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: symbol).font(.system(size: 15)).frame(width: 20)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 13, weight: .medium))
                    Text(detail).font(.system(size: 12)).foregroundStyle(Palette.ink.opacity(0.72))
                }
                Spacer()
                Image(systemName: "plus").font(.system(size: 13, weight: .medium))
                    .foregroundStyle(hovering ? Palette.ink : Palette.ink.opacity(0.68))
                    .frame(width: 30)
            }
            .frame(minHeight: 48)
            .background(hovering ? Palette.hover : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .onHover { hovering = $0 }
        .buttonStyle(.plain)
        .accessibilityLabel("Add \(title)")
        .accessibilityHint(detail)
    }
}
