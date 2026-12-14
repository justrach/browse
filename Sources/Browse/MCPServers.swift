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
    private let figma = "http://127.0.0.1:3845/mcp"

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if !prefs.agentMCPServers.isEmpty {
                        heading("Your servers")
                        ForEach($prefs.agentMCPServers) { $server in
                            HStack(spacing: 12) {
                                Button { edit(server) } label: {
                                    HStack(spacing: 11) {
                                        Image(systemName: server.transport == .http ? "globe" : "terminal")
                                            .frame(width: 20)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(server.name).font(.system(size: 13, weight: .medium))
                                            Text(verbatim: server.endpoint)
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
                                Menu {
                                    Button("Edit…") { edit(server) }
                                    Button("Remove…", role: .destructive) { removing = server }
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
                            Rule(inset: 31)
                        }
                    }
                    heading("Add a server").padding(.top, prefs.agentMCPServers.isEmpty ? 0 : 21)
                    MCPAddRow(symbol: "globe", title: "HTTP server", detail: "Connect to a local or HTTPS address.") {
                        edit(AgentMCPServer())
                    }
                    Rule(inset: 31)
                    MCPAddRow(symbol: "terminal", title: "Local command", detail: "Choose a program to run on this Mac.") {
                        edit(AgentMCPServer(transport: .stdio))
                    }
                    if !prefs.agentMCPServers.contains(where: { $0.endpoint == figma }) {
                        Rule(inset: 31)
                        MCPAddRow(symbol: "square.on.square", title: "Figma Desktop", detail: "Use Figma’s local MCP server.") {
                            edit(AgentMCPServer(name: "figma", endpoint: figma))
                        }
                    }
                    heading("From other apps").padding(.top, 21)
                    MCPSetting("Use all configured servers", "Include servers from graff, Claude, Cursor and Codex. They can run programs for each chat.") {
                        Toggle("Use all configured servers", isOn: $prefs.agentAllTools)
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
                ? "Reconnect to apply changes to this chat, or start a new chat."
                : "This chat still has its previous tools. Reconnect once graff is idle."
        }
        if agent.backend != .graff { return "Choose graff to use the servers you add here." }
        return "Only add servers you trust. Changes take effect in new chats."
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
            .frame(height: 54)
            .background(hovering ? Palette.hover : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .contentShape(Rectangle())
        }
        .onHover { hovering = $0 }
        .buttonStyle(.plain)
        .accessibilityLabel("Add \(title)")
        .accessibilityHint(detail)
    }
}
