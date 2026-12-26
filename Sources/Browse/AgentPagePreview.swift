import SwiftUI

enum AgentPageWorkspaceLayout {
    static let minimumWidth: CGFloat = 800
}

extension AgentTools.OpenPage {
    var displayTitle: String {
        title.isEmpty || title.contains("://") ? SiteCard.site(url) : title
    }
}

/// Keep the conversation mounted when a page opens or the window narrows.
/// Only the active viewport refreshes continuously. The other tabs stay small.
struct AgentPageWorkspace<Conversation: View>: View {
    let width: CGFloat
    let pinned: Bool
    let working: Bool
    @ViewBuilder let conversation: (Bool) -> Conversation

    @ObservedObject private var tools = AgentTools.shared
    @State private var detail: AgentTools.OpenPage?

    var body: some View {
        let pages = tools.openPages
        let active = pages.first { $0.id == tools.activePageID } ?? pages.last
        let beside = pinned && width >= AgentPageWorkspaceLayout.minimumWidth && active != nil
        HStack(alignment: .top, spacing: 0) {
            conversation(beside)
            if beside, let active {
                ScrollView {
                    VStack(spacing: 10) {
                        AgentPageCard(page: active, working: working && detail == nil) { detail = active }
                        ForEach(pages.filter { $0.id != active.id }) { page in
                            AgentPageRow(page: page) { detail = page }
                        }
                    }
                    .padding(.bottom, 12)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(width: min(300, max(242, width * 0.25)))
                .padding(.trailing, 12)
                .transition(Motion.reduced ? .opacity : .offset(x: 14).combined(with: .opacity))
            }
        }
        .animation(Motion.quick, value: beside)
        .sheet(item: $detail) { page in
            if let browser = tools.browser {
                AgentPageDetail(browser: browser, agent: browser.agent, selection: page.id)
            }
        }
    }
}

struct AgentPageToggle: View {
    @Binding var pinned: Bool
    @ObservedObject private var tools = AgentTools.shared

    var body: some View {
        if !tools.openPages.isEmpty {
            let label = pinned ? "Hide agent previews" : "Show agent previews"
            Door(icon: "list.bullet.rectangle", on: pinned, help: label) { pinned.toggle() }
                .accessibilityLabel(label)
        }
    }
}

private struct AgentPageCard: View {
    let page: AgentTools.OpenPage
    let working: Bool
    let expand: () -> Void

    var body: some View {
        let outline = RoundedRectangle(cornerRadius: 15, style: .continuous)
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Button(action: expand) {
                    AgentPageTitle(page: page)
                }
                .help("Show activity")
                CloseAgentPage(page: page)
            }
            .padding(.leading, 12)
            .padding(.trailing, 4)
            .frame(height: 32)
            Button(action: expand) {
                AgentViewport(page: page, tracking: working)
                    .id(page.id).id(page.url)
                    .transition(.opacity)
            }
            .animation(Motion.fade, value: page.url)
            .accessibilityLabel("Enlarge preview of \(page.displayTitle)")
            .help("Show activity")
        }
        .buttonStyle(.plain)
        .background(Palette.ink.opacity(0.035))
        .clipShape(outline)
        .overlay(outline.strokeBorder(Palette.ink.opacity(0.14), lineWidth: 0.75).allowsHitTesting(false))
    }
}

private struct AgentPageTitle: View {
    let page: AgentTools.OpenPage

    var body: some View {
        HStack(spacing: 7) {
            if page.loading { Ring(size: 11) }
            else { Image(systemName: "globe").foregroundStyle(Palette.muted) }
            Text(verbatim: page.displayTitle)
                .contentTransition(.opacity)
                .animation(Motion.fade, value: page.displayTitle)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(Palette.ink)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

private struct CloseAgentPage: View {
    let page: AgentTools.OpenPage

    var body: some View {
        Door(icon: "xmark", help: "Close agent tab") {
            AgentTools.shared.closeAgentPage(page.id)
        }
        .accessibilityLabel("Close agent tab \(page.displayTitle)")
    }
}

private struct AgentPageRow: View {
    let page: AgentTools.OpenPage
    let select: () -> Void
    @State private var hover = false

    var body: some View {
        HStack(spacing: 6) {
            Button(action: select) {
                AgentPageTitle(page: page)
                    .frame(height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(page.url.absoluteString)
            CloseAgentPage(page: page)
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .background(hover ? Palette.hover : .clear, in: RoundedRectangle(cornerRadius: 9))
        .onHover { hover = $0 }
    }
}

/// A preview is local, read-only and discarded on navigation. The pointer
/// comes from the last successful click in this exact WebKit viewport.
private struct AgentViewport: View {
    let page: AgentTools.OpenPage
    let tracking: Bool
    var large = false

    @ObservedObject private var tools = AgentTools.shared
    @Environment(\.agentColumnVisible) private var visible
    @State private var image: NSImage?
    @State private var unavailable = false
    @State private var pointer: CGPoint?

    private struct Capture: Equatable {
        let page: AgentTools.OpenPage
        let visible: Bool
        let tracking: Bool
    }

    var body: some View {
        let click = tools.lastPageClick
        Color.clear
            .aspectRatio(1280.0 / 900.0, contentMode: .fit)
            .background(Palette.wash)
            .overlay {
                if let image {
                    Image(nsImage: image).resizable().scaledToFit()
                } else if unavailable {
                    Label("Preview unavailable", systemImage: "rectangle.slash")
                        .font(.system(size: 12)).foregroundStyle(Palette.muted)
                } else {
                    Ring(size: 14)
                }
            }
            .overlay {
                if let pointer, image != nil {
                    GeometryReader { box in
                        Image(systemName: "cursorarrow")
                            .font(.system(size: large ? 22 : 15, weight: .bold))
                            .foregroundStyle(.blue)
                            .shadow(color: .white, radius: 1)
                            .shadow(color: .black.opacity(0.32), radius: 4, y: 2)
                            .position(x: box.size.width * pointer.x + 4, y: box.size.height * pointer.y + 5)
                            .accessibilityHidden(true)
                    }
                }
            }
            .clipped()
            .contentShape(Rectangle())
            .task(id: click?.at) {
                pointer = nil
                guard let click, click.pageID == page.id, click.url == page.url else { return }
                let remaining = 1.3 - Date().timeIntervalSince(click.at)
                guard remaining > 0 else { return }
                pointer = click.point
                try? await Task.sleep(for: .seconds(remaining))
                if !Task.isCancelled { pointer = nil }
            }
            .task(id: Capture(page: page, visible: visible, tracking: tracking)) {
                guard visible else { image = nil; return }
                // During provisional navigation WebKit can still snapshot
                // the previous document or a blank canvas under the new URL.
                // A loading-state change starts a new capture immediately.
                if page.loading && image == nil {
                    try? await Task.sleep(for: .milliseconds(500))
                    guard !Task.isCancelled else { return }
                }
                var attempts = 0
                repeat {
                    let frame = await tools.preview(page, width: large ? 880 : 420)
                    guard !Task.isCancelled else { return }
                    attempts += 1
                    if let frame { image = frame }
                    unavailable = image == nil && attempts >= 2
                    if !tracking && (image != nil || unavailable) { return }
                    try? await Task.sleep(for: .milliseconds(750))
                } while !Task.isCancelled
            }
    }
}

/// The same list is reachable from the toolbar even after leaving the chat.
struct AgentTabsButton: View {
    let browser: Browser
    @ObservedObject private var tools = AgentTools.shared
    @State private var showing = false
    @State private var detail: AgentTools.OpenPage?

    var body: some View {
        if !tools.openPages.isEmpty {
            Button { showing.toggle() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "rectangle.on.rectangle")
                    ViewThatFits(in: .horizontal) {
                        Text("Agent Tabs").fixedSize()
                        Text("\(tools.openPages.count)").monospacedDigit()
                    }
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Palette.ink.opacity(0.75))
                .padding(.horizontal, 9)
                .frame(height: 27)
                .background(Palette.wash, in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Palette.hairline, lineWidth: 0.75))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Agent Tabs")
            .accessibilityValue("\(tools.openPages.count) open")
            .help("See graff’s open tabs")
            .popover(isPresented: $showing, arrowEdge: .bottom) {
                VStack(spacing: 3) {
                    HStack {
                        Text("Agent Tabs").font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.muted)
                        Spacer()
                        Door(icon: "arrow.up.right.and.arrow.down.left", help: "Show activity") {
                            if let active = tools.openPages.first(where: { $0.id == tools.activePageID }) ?? tools.openPages.last {
                                show(active)
                            }
                        }
                        .accessibilityLabel("Show activity")
                    }
                    .padding(.leading, 10)
                    ForEach(tools.openPages) { page in
                        AgentPageRow(page: page) { show(page) }
                    }
                }
                .padding(8)
                .frame(width: 272)
                .background(Palette.ground)
            }
            .sheet(item: $detail) { page in
                AgentPageDetail(browser: browser, agent: browser.agent, selection: page.id)
            }
        }
    }

    private func show(_ page: AgentTools.OpenPage) {
        showing = false
        detail = page
    }
}

private struct AgentPageDetail: View {
    let browser: Browser
    @ObservedObject var agent: Agent
    @State var selection: String
    @ObservedObject private var tools = AgentTools.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let pages = tools.openPages
        let width = min(820, max(320, (Links.window?.frame.width ?? 980) - 72),
                        max(320, ((Links.window?.frame.height ?? 820) - 180) * 1280 / 900))
        VStack(spacing: 0) {
            if let page = pages.first(where: { $0.id == selection }) ?? pages.first {
                HStack(spacing: 8) {
                    AgentPageTitle(page: page)
                    if pages.count > 1 {
                        Menu {
                            ForEach(pages) { item in
                                Button(item.displayTitle) { selection = item.id }
                            }
                        } label: {
                            Text("\(pages.count) tabs").fixedSize()
                        }
                        .menuStyle(.borderlessButton)
                        .fixedSize()
                    }
                    Door(icon: "arrow.up.right.square", help: "Open in a tab") {
                        dismiss()
                        tools.inspectPage(page.id)
                    }
                    .accessibilityLabel("Open in a tab")
                    Door(icon: "xmark", help: "Close preview") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .accessibilityLabel("Close preview")
                }
                .padding(.horizontal, 12)
                .frame(height: 42)
                AgentViewport(page: page, tracking: agent.phase == .working, large: true)
                    .id(page.id).id(page.url)
                HStack(spacing: 8) {
                    Text(verbatim: SiteCard.site(page.url)).lineLimit(1)
                    Spacer(minLength: 4)
                    Button("View chat  ↗") {
                        dismiss()
                        if browser.talkOnStage { browser.focusAgent() } else { browser.takeStage() }
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Palette.muted)
                .padding(.horizontal, 14)
                .frame(height: 34)
            }
        }
        .frame(width: width)
        .background(Palette.ground)
        .onChange(of: tools.activePageID) { previous, active in
            // Follow graff until the viewer selects another tab to inspect.
            if let active, selection == previous || !pages.contains(where: { $0.id == selection }) {
                selection = active
            }
        }
        .onChange(of: pages.isEmpty) { _, empty in if empty { dismiss() } }
    }
}
