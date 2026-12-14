import SwiftUI

/// A draft in the MCP detail pane. Only the explicit save action changes graff’s servers.
struct MCPServerEditor: View {
    @ObservedObject var prefs: Preferences
    @State var server: AgentMCPServer
    let onFinish: () -> Void

    @State private var problem: String?
    @State private var picking = false
    @FocusState private var naming: Bool

    private var local: Bool { server.transport == .stdio }
    private var adding: Bool { !prefs.agentMCPServers.contains { $0.id == server.id } }
    private var title: String {
        if local { return adding ? "Add local command" : "Edit local command" }
        if adding && server.endpoint == "http://127.0.0.1:3845/mcp" { return "Add Figma Desktop" }
        return adding ? "Add HTTP server" : "Edit HTTP server"
    }

    private var incomplete: Bool {
        server.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
        server.endpoint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title)
                .font(.system(size: 19, weight: .semibold))
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        label("Server name")
                        TextField("Server name", text: $server.name, prompt: prompt("team-docs"))
                            .focused($naming)
                            .accessibilityHint("Start with a letter or number. Use up to 48 letters, numbers, hyphens or underscores.")
                    }
                    if local { commandFields } else { addressFields }
                }
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }
            .scrollBounceBehavior(.basedOnSize)
            .padding(.horizontal, -4) // Leave room for the focus ring at both edges.
            actions
        }
        .font(.system(size: 13))
        .foregroundStyle(Palette.ink)
        .onAppear { naming = server.name.isEmpty }
        .onChange(of: server) { problem = nil }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.item]) { result in
            switch result {
            case .success(let url): server.endpoint = url.path
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled {
                    problem = "Couldn’t open that file. Choose another executable or enter its full path."
                }
            }
        }
    }

    @ViewBuilder private var commandFields: some View {
        VStack(alignment: .leading, spacing: 6) {
            label("Executable")
            HStack(spacing: 8) {
                TextField("Executable path", text: $server.endpoint, prompt: prompt("/usr/local/bin/server"))
                Button("Choose file…") { picking = true }
                    .accessibilityLabel("Choose executable file")
            }
        }
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                label("Arguments")
                hint("Optional, one argument per line")
            }
            TextEditor(text: Binding(
                get: { server.arguments.joined(separator: "\n") },
                set: { server.arguments = $0.components(separatedBy: "\n") }
            ))
            .font(.system(size: 12, design: .monospaced))
            .frame(height: 64)
            .padding(6)
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Palette.hairline))
            .accessibilityLabel("Arguments")
            .accessibilityHint("Enter one argument per line. Spaces stay in the same argument.")
        }
        hint("Choose a program you trust. graff runs it with your Mac permissions. Browse saves arguments in plain text. Leave out passwords and tokens.")
    }

    @ViewBuilder private var addressFields: some View {
        VStack(alignment: .leading, spacing: 6) {
            label("Server URL")
            TextField("Server URL", text: $server.endpoint, prompt: prompt("https://example.org/mcp"))
            if server.endpoint == "http://127.0.0.1:3845/mcp" {
                hint("Turn on the local MCP server in Figma Desktop first.")
            } else {
                hint("Use a trusted HTTPS server or a local HTTP server on this Mac. Set up any required sign-in separately.")
            }
        }
        hint("Browse saves this URL in plain text. Leave out passwords, tokens and other secrets.")
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.unsafe)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Rule(inset: 0)
            HStack(spacing: 10) {
                Toggle("Enabled", isOn: $server.enabled)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityLabel("Enable this server for graff")
                Spacer()
                Button("Cancel", action: onFinish).keyboardShortcut(.cancelAction)
                Button(adding ? "Add" : "Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(incomplete)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func label(_ text: String) -> some View {
        Text(text).font(.system(size: 13, weight: .medium)).accessibilityHidden(true)
    }

    private func prompt(_ text: String) -> Text {
        Text(text).foregroundStyle(Palette.ink.opacity(0.72))
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(Palette.ink.opacity(0.72))
            .fixedSize(horizontal: false, vertical: true)
    }

    private func save() {
        var item = server
        item.name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
        item.endpoint = item.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        item.arguments = local ? item.arguments.filter { !$0.isEmpty } : []
        if let issue = item.problem(among: prefs.agentMCPServers) {
            problem = issue
            return
        }
        var directory: ObjCBool = false
        if local && item.enabled && (!FileManager.default.fileExists(atPath: item.endpoint, isDirectory: &directory)
            || directory.boolValue || !FileManager.default.isExecutableFile(atPath: item.endpoint)) {
            problem = "Choose an executable file on this Mac."
            return
        }
        if let index = prefs.agentMCPServers.firstIndex(where: { $0.id == item.id }) {
            prefs.agentMCPServers[index] = item
        } else {
            prefs.agentMCPServers.append(item)
        }
        onFinish()
    }
}
