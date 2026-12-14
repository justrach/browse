import SwiftUI

/// Only a failed start needs permanent space in the conversation.
struct AgentMCPWarning: View {
    @ObservedObject private var tools = AgentTools.shared
    let manage: () -> Void

    var body: some View {
        if let problem = tools.startupProblem {
            HStack {
                Text(problem).foregroundStyle(Palette.muted)
                Spacer(minLength: 4)
                Button("Check tools", action: manage).buttonStyle(.link)
            }
            .font(.system(size: 11.5))
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
        }
    }
}

/// A saved server gives graff more tools. A connected app gets access to
/// Browse. Keep the two directions distinct, including in Settings.
enum MCPDestination: Hashable, Identifiable {
    case tools, servers, setup(ConnectSetup.App), access

    var id: Self { self }

    var title: String {
        switch self {
        case .tools: return "Browser tools"
        case .servers: return "Servers"
        case .setup(let app): return app.rawValue
        case .access: return "App access"
        }
    }

    @ViewBuilder var icon: some View {
        switch self {
        case .tools: Image(systemName: "globe")
        case .servers: Image(systemName: "server.rack")
        case .setup(.codegraff): ProviderMark(provider: "codegraff", size: 15)
        case .setup(.codex): ProviderMark(provider: "codex", size: 15, tinted: false)
        case .setup(.claude): ProviderMark(provider: "claude", size: 15)
        case .setup(.json): Image(systemName: "curlybraces")
        case .access: Image(systemName: "hand.raised")
        }
    }
}

struct AgentMCPPanel: View {
    /// A SwiftUI sheet can have its own window without an AppKit sheetParent.
    /// Keep shortcuts and the consent dialog on that window while it is open.
    private(set) static weak var host: NSWindow?
    @ObservedObject var agent: Agent
    @ObservedObject var prefs: Preferences
    @ObservedObject private var connect = Connect.shared
    @Environment(\.dismiss) private var dismiss
    @State private var page: MCPDestination
    @State private var hovering: MCPDestination?
    @State private var editing: AgentMCPServer?
    @State private var query = ""
    @State private var expanded: Set<String> = []
    @State private var names: [String] = []

    init(agent: Agent, prefs: Preferences, start: MCPDestination = .tools) {
        self.agent = agent
        self.prefs = prefs
        _page = State(initialValue: start)
    }

    var body: some View {
        HStack(spacing: 0) {
            navigation.disabled(editing != nil)
            Rectangle().fill(Palette.hairline).frame(width: 1)
            Group {
                if let editing {
                    MCPServerEditor(prefs: prefs, server: editing) { self.editing = nil }
                        .id(editing.id)
                } else {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(spacing: 10) {
                            Text(page.title)
                                .font(.system(size: 19, weight: .semibold))
                                .accessibilityAddTraits(.isHeader)
                            Spacer()
                            Button("Done") { dismiss() }
                                .keyboardShortcut(.cancelAction)
                        }
                        detail
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(24)
        }
        .foregroundStyle(Palette.ink)
        .frame(width: 664, height: 480)
        .background(Palette.ground)
        .background(WindowSetup { Self.host = $0 })
        .onDisappear { Self.host = nil }
        .interactiveDismissDisabled(editing != nil)
    }

    @ViewBuilder private var detail: some View {
        switch page {
        case .tools:
            MCPBrowserTools(enabled: prefs.usesAgent, names: $names, query: $query, expanded: $expanded)
        case .servers:
            MCPServers(agent: agent, prefs: prefs, edit: { editing = $0 })
        case .setup(let app):
            MCPAppSetup(app: app)
                .id(app)
        case .access:
            MCPAppAccess { page = .setup($0) }
        }
    }

    private var navigation: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("MCP tools")
                .font(.system(size: 17, weight: .semibold))
                .padding(.leading, 10)
                .frame(height: 24)
            section("In Browse")
            row(.tools)
            row(.servers, count: prefs.agentMCPServers.count)
            section("Connected apps")
            ForEach(ConnectSetup.App.allCases, id: \.self) { app in
                row(.setup(app), paired: connect.clients.contains { app.matches($0.name) })
            }
            Spacer(minLength: 16)
            Rectangle().fill(Palette.hairline).frame(height: 1).padding(.horizontal, 9).padding(.bottom, 9)
            row(.access, count: connect.clients.count)
        }
        .padding(.horizontal, 12)
        .padding(.top, 24)
        .padding(.bottom, 14)
        .frame(width: 183)
        .background(Palette.wash.opacity(0.48))
    }

    private func section(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(Palette.ink.opacity(0.68))
            .padding(.leading, 10)
            .padding(.top, 25)
            .padding(.bottom, 6)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ item: MCPDestination, count: Int = 0, paired: Bool = false) -> some View {
        let selected = page == item
        return Button { page = item } label: {
            HStack(spacing: 9) {
                item.icon.font(.system(size: 14, weight: .medium))
                    .frame(width: 17).accessibilityHidden(true)
                Text(item.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if paired {
                    let state = connect.pairingState
                    state.icon
                        .font(.system(size: 12, weight: .medium))
                        .accessibilityLabel("Saved pairing, \(state.rawValue)")
                        .help("Saved pairing · \(state.rawValue)")
                } else if count > 0 {
                    Text("\(count)").monospacedDigit().font(.system(size: 12))
                        .foregroundStyle(Palette.ink.opacity(0.7))
                }
            }
            .foregroundStyle(Palette.ink.opacity(selected ? 1 : 0.84))
            .padding(.horizontal, 10)
            .frame(height: 34)
            .background {
                let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
                if selected {
                    shape.fill(Palette.ground).shadow(color: .black.opacity(0.08), radius: 3, y: 1)
                } else if hovering == item { shape.fill(Palette.hover) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { over in
            if over { hovering = item } else if hovering == item { hovering = nil }
        }
    }
}

private struct MCPBrowserTools: View {
    let enabled: Bool
    @Binding var names: [String]
    @Binding var query: String
    @Binding var expanded: Set<String>
    @ObservedObject private var tools = AgentTools.shared
    @State private var checking = false
    @State private var failed = false
    @State private var attempt = 0
    @State private var hoveredGroup: String?
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var searching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var problem: Bool { failed || tools.startupProblem != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if enabled {
                HStack(spacing: 7) {
                    if checking {
                        ProgressView().controlSize(.small)
                        Text("Checking browser tools…")
                    } else if problem {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(Palette.unsafe).accessibilityHidden(true)
                        Text(tools.startupProblem ?? "Couldn’t load the tool list.")
                            .fixedSize(horizontal: false, vertical: true)
                    } else if !names.isEmpty {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.safe).accessibilityHidden(true)
                        Text("\(names.count) tools available on this Mac")
                    }
                    Spacer(minLength: 4)
                    Button { attempt += 1 } label: {
                        if problem {
                            Label("Retry", systemImage: "arrow.clockwise")
                        } else {
                            Label("Check browser tools again", systemImage: "arrow.clockwise")
                                .labelStyle(.iconOnly)
                                .frame(width: 24, height: 24)
                                .contentShape(Rectangle())
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(checking)
                    .help("Check the local connection without reading pages")
                }
                .font(.system(size: 12))
                .foregroundStyle(Palette.ink.opacity(0.78))
                if !names.isEmpty && !problem {
                    search
                    directory
                } else if problem {
                    Text("Retry to check the local connection. Pairing with an app isn’t required.")
                        .font(.system(size: 13)).foregroundStyle(Palette.ink.opacity(0.75))
                }
            } else {
                Text("Turn on graff in Settings › Agent to use browser tools.")
            }
        }
        .task(id: attempt) {
            guard enabled else { return }
            checking = true
            defer { checking = false }
            do {
                let result = try await tools.checkBrowserTools()
                guard !Task.isCancelled else { return }
                names = result
                failed = false
            } catch {
                guard !Task.isCancelled else { return }
                names = []
                failed = true
            }
        }
    }

    private var search: some View {
        HStack(spacing: 8) {
            Button { focused = true } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(.plain)
                .keyboardShortcut("f", modifiers: .command)
                .accessibilityLabel("Find a browser tool")
            TextField("Search tools", text: $query, prompt: Text("Search tools").foregroundStyle(Palette.ink.opacity(0.7)))
                .textFieldStyle(.plain)
                .focused($focused)
                .onExitCommand {
                    if !query.isEmpty { query = "" } else { focused = false }
                }
            if !focused && query.isEmpty {
                Text("⌘F")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Palette.ink.opacity(0.64))
                    .accessibilityHidden(true)
            } else if !query.isEmpty {
                Button { query = ""; focused = true } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 11)
        .frame(height: 34)
        .background(Palette.wash.opacity(0.76), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
            .strokeBorder(focused ? Palette.accent.opacity(0.6) : Color.clear, lineWidth: 1.5))
    }

    private var directory: some View {
        let groups = MCPToolDirectory.groups(names: names, matching: query)
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if groups.isEmpty {
                    Text("No matching tools").font(.system(size: 14, weight: .medium))
                        .padding(.top, 14).padding(.bottom, 6)
                    Text("Try an action like “read” or a tool name like “open_tab”.")
                        .font(.system(size: 12)).foregroundStyle(Palette.ink.opacity(0.75))
                }
                ForEach(groups) { group in
                    if group.id != groups.first?.id {
                        Rectangle().fill(Palette.hairline).frame(height: 1)
                    }
                    if searching {
                        sectionTitle(group, open: true)
                    } else {
                        Button {
                            withAnimation(reduceMotion ? nil : Motion.quick) {
                                if !expanded.insert(group.id).inserted { expanded.remove(group.id) }
                            }
                        } label: { sectionTitle(group, open: expanded.contains(group.id)) }
                        .buttonStyle(.plain)
                        .onHover { over in
                            if over { hoveredGroup = group.id } else if hoveredGroup == group.id { hoveredGroup = nil }
                        }
                        .accessibilityValue(expanded.contains(group.id) ? "Expanded" : "Collapsed")
                    }
                    if searching || expanded.contains(group.id) {
                        ForEach(group.tools) { tool in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 8) {
                                    Text(tool.title).font(.system(size: 13, weight: .medium))
                                    Spacer(minLength: 2)
                                    Text(verbatim: tool.id)
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .textSelection(.enabled)
                                }
                                Text(tool.detail).font(.system(size: 12))
                                    .foregroundStyle(Palette.ink.opacity(0.74))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.leading, 31)
                            .padding(.trailing, 3)
                            .padding(.bottom, 15)
                        }
                    }
                }
                if !searching && AgentTools.harnessAvailable {
                    Text("CodeGraff app detected. graff can request its tools while it’s running.")
                        .font(.system(size: 12)).foregroundStyle(Palette.ink.opacity(0.72))
                        .fixedSize(horizontal: false, vertical: true).padding(.top, 9)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .id(query)
    }

    private func sectionTitle(_ group: MCPToolDirectory.Group, open: Bool) -> some View {
        HStack(spacing: 11) {
            Image(systemName: group.symbol)
                .font(.system(size: 16, weight: .regular)).frame(width: 20)
                .foregroundStyle(Palette.ink.opacity(0.8))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(group.title).font(.system(size: 13.5, weight: .semibold))
                if !open {
                    Text(group.summary)
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.ink.opacity(0.69))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Text("\(group.tools.count)").monospacedDigit()
                .foregroundStyle(Palette.ink.opacity(0.7))
            if !searching {
                Image(systemName: open ? "chevron.down" : "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Palette.ink.opacity(0.62))
                    .frame(width: 12)
                    .accessibilityHidden(true)
            }
        }
        .padding(.trailing, 4)
        .frame(height: open ? 44 : 56)
        .background(!searching && hoveredGroup == group.id ? Palette.hover : .clear, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
    }
}
