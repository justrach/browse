import SwiftUI
import WebKit

/// The only chrome there is. Titles, one of them in a grey pill, and the pill
/// slides from the tab you left to the tab you picked rather than blinking out
/// of one and into the other.
struct TabBar: View {
    @ObservedObject var browser: Browser
    @ObservedObject private var shortcuts = ShortcutStore.shared

    @Namespace private var pill
    /// The neighbouring spaces' own grey, apart from this one's.
    @Namespace private var above
    @Namespace private var below

    /// Which tab is under the hand, where it started, and how far it has come.
    @State private var landing = false
    @State private var plussed = false
    /// How wide the doors at the far end are, extension buttons included.
    @State private var doors: CGFloat = 0
    /// Where the row of tabs starts in the window (see the tabs' Carried).
    @State private var stripOrigin: CGPoint = .zero

    var body: some View {
        // A GeometryReader is only here to measure the width. Its content is
        // put in a stack of its own and told to fill it: left to itself a
        // reader pins whatever it holds to the top corner, which is the row
        // riding at the very top of the strip while the traffic lights centre
        // themselves halfway down it.
        GeometryReader { geo in
            let layout = makeLayout(in: geo.size.width)
            let roomForEdit = geo.size.width - Metrics.lights - 12
            let activeID = browser.activeID
            let tabVisible = !showingNewTab && (!browser.talkOnStage || browser.active?.isChat == true)
            let editingTab = browser.editingTab
            let editingPin = browser.editingPin
            let showsIcon = browser.prefs.glyph == .icons
            let showsReading = browser.prefs.showsReading
            let refusals = browser.refusals

            ZStack(alignment: .leading) {
                // The empty half of the strip is what you grab to move the
                // window; the tabs keep the run they sit on.
                DragStrip(reserved: Metrics.lights + dot + (making ? min(540, layout.roomWidth) : layout.runWidth) + Metrics.tabGap + Metrics.plusWidth, trailing: doorWidth + 24, onDoubleClick: browser.newTab)
                // And the corner the lights sit in, which is title bar too —
                // the one stretch left to take hold of when tabs fill the row.
                DragStrip()
                    .frame(width: Metrics.lights)

                HStack(spacing: Metrics.tabGap) {
                    // The space on screen, first, when there are spaces.
                    if browser.prefs.usesSpaces { SpaceDot(browser: browser) }
                    // Codegraff's own tab, a square ahead of the others.
                    if browser.prefs.usesAgent {
                        if browser.active?.isChat == true && !showingNewTab {
                            NewChatTabButton(browser: browser)
                                .frame(width: agentButtonWidth)
                        } else {
                            AskTab(browser: browser, pill: pill)
                        }
                    }

                    // The tabs, in a run of their own. While they fit, it is
                    // exactly as wide as they are and nothing about the row
                    // changes. Past what the window holds at their narrowest
                    // it takes the room there is and scrolls inside its own
                    // edges — never under the lights, never over the doors —
                    // keeping the tab you are on in view.
                    // The spaces, one above the other: up or down over the bar
                    // and the next one's tabs come in as these go, with nothing
                    // between them (see SpaceSwipe). Past the last, a new one.
                    ZStack(alignment: .leading) {
                        if making {
                            NewSpaceCard(browser: browser, inline: true)
                                .fixedSize()
                                .offset(y: browser.spaceSwipe)
                        } else {
                            ScrollViewReader { reader in
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: Metrics.tabGap) {
                                        let visibleTabs = layout.visibleTabs
                                        ForEach(Array(visibleTabs.enumerated()), id: \.element.id) { index, tab in
                                            if layout.agentCount > 0 && tab.id == layout.firstAgentID {
                                                agentGroupChip(count: layout.agentCount)
                                            }
                                            if let expandedGroup = layout.firstGroupTabs[tab.id] {
                                                UserGroupChip(
                                                    browser: browser,
                                                    group: expandedGroup,
                                                    count: layout.groupCounts[expandedGroup.id] ?? 0
                                                )
                                            }
                                            // A pinned square moves among pinned squares, a title
                                            // among titles: each has its own stride.
                                            let step = (tab.pin != nil ? Metrics.pinWidth : layout.eachWidth) + Metrics.tabGap
                                            let isEditing = editingTab == tab.id
                                            TabPill(
                                                browser: browser,
                                                tab: tab,
                                                live: tab.id == activeID && tabVisible,
                                                editing: isEditing,
                                                editingPin: editingPin == tab.id,
                                                showsIcon: showsIcon,
                                                showsReading: showsReading,
                                                width: layout.eachWidth,
                                                room: roomForEdit,
                                                refusalTick: isEditing ? refusals : 0,
                                                pill: pill,
                                                close: { browser.close(tab) }
                                            )
                                            .overlay(alignment: .bottom) {
                                                if tab.isAgentTab {
                                                    Capsule()
                                                        .fill(Palette.accent.opacity(0.55))
                                                        .frame(height: 2)
                                                        .padding(.horizontal, 10)
                                                        .padding(.bottom, 1)
                                                        .allowsHitTesting(false)
                                                } else if tab.pin == nil, let gid = tab.userGroupID, let group = layout.groupByID[gid] {
                                                    Capsule()
                                                        .fill(Spaces.colours[(group.colour ?? 0) % Spaces.colours.count].opacity(0.65))
                                                        .frame(height: 2)
                                                        .padding(.horizontal, 10)
                                                        .padding(.bottom, 1)
                                                        .allowsHitTesting(false)
                                                }
                                            }
                                            // Pulled down off the strip onto the page, it
                                            // opens there beside what's on it (Split.swift).
                                            .modifier(Carried(
                                                index: index, count: visibleTabs.count, step: step, vertical: false, space: "strip",
                                                outside: { point in
                                                    guard !tab.isChat else { return false }
                                                    let at = CGPoint(x: point.x + stripOrigin.x, y: point.y + stripOrigin.y)
                                                    let out = at.y > Metrics.strip + 24
                                                    browser.dragOut(tab, at: out ? at : nil)
                                                    return out
                                                },
                                                land: { browser.dropOut(tab) }
                                            ) { target in
                                                moveVisibleTab(tab, to: target, in: visibleTabs)
                                            })
                                            .id(tab.id)
                                        }
                                        if layout.agentCount > 0 && browser.agentGroupCollapsed {
                                            agentGroupChip(count: layout.agentCount)
                                        }
                                        ForEach(layout.collapsedGroups) { group in
                                            UserGroupChip(
                                                browser: browser,
                                                group: group,
                                                count: layout.groupCounts[group.id] ?? 0
                                            )
                                        }
                                    }
                                    .frame(height: Metrics.strip)
                                }
                                .scrollDisabled(!layout.overflowing)
                                .frame(width: layout.runWidth)
                                .onAppear { reveal(reader, overflowing: layout.overflowing) }
                                .onChange(of: layout.overflowing) { _, nowOverflowing in reveal(reader, overflowing: nowOverflowing) }
                                .onChange(of: browser.activeID) { _, _ in reveal(reader, overflowing: layout.overflowing, gliding: true) }
                                .onChange(of: showingNewTab) { _, pending in
                                    if !pending { reveal(reader, overflowing: layout.overflowing, gliding: true) }
                                }
                            }
                            .offset(y: browser.spaceSwipe)
                        }
                        if browser.spaceSwipe > 0, spaceAt > 0 {
                            page(spaceAt - 1, in: geo.size.width, pill: above)
                                .offset(y: browser.spaceSwipe - Metrics.strip)
                        }
                        if browser.spaceSwipe < 0, spaceAt < browser.spaces.count {
                            page(spaceAt + 1, in: geo.size.width, pill: below)
                                .offset(y: browser.spaceSwipe + Metrics.strip)
                        }
                    }
                    .frame(width: making ? min(540, layout.roomWidth) : layout.runWidth, height: Metrics.strip, alignment: .leading)
                    .clipped()
                    .animation(Motion.reduced ? nil : .easeOut(duration: 0.16), value: browser.activeID)
                    .animation(Motion.glide, value: browser.editingTab)
                    .animation(Motion.reduced ? nil : Motion.settle, value: layout.visibleTabs.map(\.id))

                    if showingNewTab {
                        pendingTab
                            .transition(Motion.reduced ? .identity : .opacity.combined(with: .scale(scale: 0.94, anchor: .leading)))
                    }

                    // Keep the plus in the space reserved for it, even when
                    // the pointer is over the page or the tabs have scrolled.
                    let newTabKey = shortcuts.key(for: .newTab)?.display
                    Button { browser.newTab() } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(Palette.ink.opacity(plussed ? 1 : 0.68))
                            .frame(width: 15, height: 15)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 6)
                            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(plussed ? Palette.hover : .clear)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("New Tab")
                    .contextMenu {
                        Button("New Tab") { browser.newTab() }
                        if browser.prefs.usesAgent { NewChatTabItem(browser: browser) }
                    }
                    .chromeTooltip("New Tab" + (newTabKey.map { "   \($0)" } ?? "") + newChatHint)
                    .onHover { plussed = $0 }
                    .animation(Motion.quick, value: plussed)

                    Spacer(minLength: 0)

                    // Back, forward, reload, and the bookmarks, at the far end
                    // of the row. The dropdown hangs from the last one.
                    HStack(spacing: Metrics.tabGap) {
                        if browser.prefs.usesAgent { AgentTabsButton(browser: browser) }
                        UpdateChip(browser: browser)
                        ExtensionSlot()
                        Helm(browser: browser, trailingPadding: 8)
                        TabLayoutButton(browser: browser, sidebar: false)
                        Door(icon: "bookmark", help: "Bookmarks") { browser.bookmarksOpen.toggle() }
                            .popover(isPresented: $browser.bookmarksOpen, arrowEdge: .bottom) {
                                BookmarksDropdown(browser: browser, bookmarks: browser.bookmarks)
                            }
                    }
                    .background {
                        GeometryReader { box in
                            Color.clear
                                .onAppear { doors = box.size.width }
                                .onChange(of: box.size.width) { _, width in doors = width }
                        }
                    }
                }
                // The traffic lights are the system's. The row starts after
                // them and stays there — nothing here moves to get out of
                // their way, because nothing here was ever in it.
                .padding(.leading, Metrics.lights)
                .padding(.trailing, 12)
                // Where the row starts in the window, to turn a place along
                // it into a place over the page.
                .background {
                    GeometryReader { strip in
                        Color.clear
                            .onAppear { stripOrigin = strip.frame(in: .global).origin }
                            .onChange(of: strip.frame(in: .global).origin) { _, new in stripOrigin = new }
                    }
                }
                .coordinateSpace(name: "strip")
                .animation(Motion.reduced ? nil : .easeOut(duration: 0.16), value: showingNewTab)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .frame(height: Metrics.strip)
        .onAppear { SpaceSwipe.shared.start(for: browser) }
        // A link dragged onto the row opens there.
        .onDrop(of: [.url, .text], isTargeted: $landing) { providers in
            browser.take(providers)
        }
        .background(landing ? Palette.hover : .clear)
        .animation(Motion.quick, value: landing)
    }

    // MARK: - the spaces, one above the other

    private var making: Bool { browser.prefs.usesSpaces && browser.makingSpace }

    /// Where the space on screen sits among them: one past the last while
    /// the row for a new one is up.
    private var spaceAt: Int {
        browser.makingSpace ? browser.spaces.count : (browser.spaces.firstIndex { $0.id == browser.spaceID } ?? 0)
    }

    /// Another space's row, drawn with the same pills as this one's so the
    /// two read as one bar while they pass — nothing to press until it is
    /// the one on screen. Past the last, the row for a new space.
    private struct StripLayout {
        let visibleTabs: [Tab]
        let agentCount: Int
        let firstAgentID: Tab.ID?
        let firstGroupTabs: [Tab.ID: TabGroup]
        let groupByID: [UUID: TabGroup]
        let groupCounts: [UUID: Int]
        let collapsedGroups: [TabGroup]
        let eachWidth: CGFloat
        let roomWidth: CGFloat
        let runWidth: CGFloat
        let overflowing: Bool
    }

    private func makeLayout(in stripWidth: CGFloat) -> StripLayout {
        var groupByID: [UUID: TabGroup] = [:]
        groupByID.reserveCapacity(browser.tabGroups.count)
        var collapsedUserIDs: Set<UUID> = []
        for group in browser.tabGroups {
            groupByID[group.id] = group
            if group.collapsed { collapsedUserIDs.insert(group.id) }
        }

        var visibleTabs: [Tab] = []
        visibleTabs.reserveCapacity(browser.tabs.count)
        var groupCounts: [UUID: Int] = [:]
        var firstGroupTabs: [Tab.ID: TabGroup] = [:]
        var seenExpandedGroups: Set<UUID> = []
        var agentCount = 0
        var firstAgentID: Tab.ID?
        var pinnedTotal = 0
        var editedIsPin: Bool?
        let agentCollapsed = browser.agentGroupCollapsed
        let editingID = browser.editingTab
        let blank = browser.blankBehindNewTab

        for tab in browser.tabs {
            if tab.id == blank { continue }
            if tab.pin != nil { pinnedTotal += 1 }
            if tab.isAgentTab {
                agentCount += 1
                if firstAgentID == nil { firstAgentID = tab.id }
                if agentCollapsed { continue }
            } else if tab.pin == nil, let gid = tab.userGroupID {
                groupCounts[gid, default: 0] += 1
                if collapsedUserIDs.contains(gid) { continue }
                if !seenExpandedGroups.contains(gid), let group = groupByID[gid] {
                    seenExpandedGroups.insert(gid)
                    firstGroupTabs[tab.id] = group
                }
            }
            if tab.id == editingID {
                editedIsPin = (tab.pin != nil)
            }
            visibleTabs.append(tab)
        }

        var collapsedGroups: [TabGroup] = []
        var nonEmptyGroupCount = 0
        for group in browser.tabGroups {
            let count = groupCounts[group.id] ?? 0
            guard count > 0 else { continue }
            nonEmptyGroupCount += 1
            if group.collapsed { collapsedGroups.append(group) }
        }

        let agentChipW: CGFloat = agentCount > 0 ? (TabBar.agentChipWidth + Metrics.tabGap) : 0
        let userGroupChipW: CGFloat = nonEmptyGroupCount > 0
            ? CGFloat(nonEmptyGroupCount) * (UserGroupChip.chipWidth + Metrics.tabGap)
            : 0
        let extraChip = agentChipW + userGroupChipW
        let eachWidth = width(in: stripWidth - extraChip, pinned: pinnedTotal, count: visibleTabs.count)
        let pinnedF = CGFloat(pinnedTotal)
        let looseF = CGFloat(visibleTabs.count) - pinnedF
        var contentWidth = pinnedF * Metrics.pinWidth + looseF * eachWidth + extraChip
            + CGFloat(max(0, visibleTabs.count - 1)) * Metrics.tabGap
        if let editedIsPin {
            contentWidth += min(340, stripWidth - Metrics.lights - 12) - (editedIsPin ? Metrics.pinWidth : eachWidth)
        }
        let roomWidth = room(in: stripWidth)
        return StripLayout(
            visibleTabs: visibleTabs,
            agentCount: agentCount,
            firstAgentID: firstAgentID,
            firstGroupTabs: firstGroupTabs,
            groupByID: groupByID,
            groupCounts: groupCounts,
            collapsedGroups: collapsedGroups,
            eachWidth: eachWidth,
            roomWidth: roomWidth,
            runWidth: min(contentWidth, roomWidth),
            overflowing: contentWidth > roomWidth + 0.5
        )
    }

    @ViewBuilder
    private func page(_ index: Int, in strip: CGFloat, pill: Namespace.ID) -> some View {
        if index == browser.spaces.count {
            NewSpaceCard(browser: browser, inline: true)
                .fixedSize()
                .allowsHitTesting(false)
        } else {
            let space = browser.spaces[index]
            let row = space.id == browser.spaceID
                ? Parked(tabs: browser.tabs, active: browser.activeID)
                : browser.parked[space.id] ?? Parked(tabs: [], active: nil)
            let each = width(in: strip, pinned: row.tabs.filter { $0.pin != nil }.count, count: row.tabs.count)
            let showsIcon = browser.prefs.glyph == .icons
            let showsReading = browser.prefs.showsReading
            HStack(spacing: Metrics.tabGap) {
                ForEach(row.tabs) { tab in
                    TabPill(
                        browser: browser,
                        tab: tab,
                        live: tab.id == row.active,
                        editing: false,
                        editingPin: false,
                        showsIcon: showsIcon,
                        showsReading: showsReading,
                        width: each,
                        room: strip - Metrics.lights - 12,
                        refusalTick: 0,
                        pill: pill,
                        close: {}
                    )
                }
            }
            .frame(height: Metrics.strip)
            .allowsHitTesting(false)
        }
    }

    /// Brings the tab you are on into view once the run scrolls: at once
    /// when the window first shows it, on the strip's spring when you pick
    /// another. A turn of the run loop later, so the run has been laid out.
    private func reveal(_ reader: ScrollViewProxy, overflowing: Bool, gliding: Bool = false) {
        guard overflowing, let id = browser.activeID else { return }
        DispatchQueue.main.async {
            guard browser.activeID == id, !showingNewTab else { return }
            if gliding && !Motion.reduced {
                withAnimation(Motion.glide) { reader.scrollTo(id) }
            } else {
                reader.scrollTo(id)
            }
        }
    }

    private func moveVisibleTab(_ tab: Tab, to visibleIndex: Int, in visibleTabs: [Tab]) {
        guard !visibleTabs.isEmpty else { return }
        let clamped = min(max(0, visibleIndex), visibleTabs.count - 1)
        let targetID = visibleTabs[clamped].id
        let realTarget = browser.tabs.firstIndex(where: { $0.id == targetID }) ?? clamped
        browser.move(tab, to: realTarget)
    }

    private static let agentChipWidth: CGFloat = 78

    /// Compact collapsible pill for the Agent tab group in Top Tabs mode.
    private func agentGroupChip(count: Int) -> some View {
        let collapsed = browser.agentGroupCollapsed
        return Button {
            withAnimation(Motion.quick) { browser.agentGroupCollapsed.toggle() }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "sparkles")
                    .font(.system(size: 9.5, weight: .semibold))
                Text("Agent")
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .fixedSize()
                Text("\(count)")
                    .font(.system(size: 10, weight: .semibold, design: .rounded))
                    .opacity(0.82)
            }
            .foregroundStyle(Palette.accent)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(
                Capsule()
                    .fill(Palette.accent.opacity(collapsed ? 0.16 : 0.10))
            )
            .overlay(
                Capsule()
                    .strokeBorder(Palette.accent.opacity(collapsed ? 0.42 : 0.24), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
        .chromeTooltip(collapsed ? "Expand Agent Tab Group (\(count))" : "Collapse Agent Tab Group (\(count))", edge: .bottom)
        .contextMenu {
            Button(collapsed ? "Expand Agent Group" : "Collapse Agent Group") {
                withAnimation(Motion.quick) { browser.agentGroupCollapsed.toggle() }
            }
            Divider()
            Button("Close All Agent Tabs") { browser.clearAgentTabs() }
        }
    }

    private var showingNewTab: Bool { browser.openingNewTab && browser.newTabHomeShowing }
    private static let pendingWidth: CGFloat = 126

    /// Give the temporary home a visible destination without creating a
    /// WebKit tab or adding it to recently closed pages.
    private var pendingTab: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Palette.muted)
                .accessibilityHidden(true)
            Text("New Tab")
                .font(.system(size: 13, weight: .medium))
                .accessibilityAddTraits(.isSelected)
            Spacer(minLength: 0)
            Button { browser.dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Palette.ink.opacity(0.72))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close new tab")
            .help("Close new tab")
        }
        .padding(.leading, 10)
        .padding(.trailing, 5)
        .frame(width: Self.pendingWidth, height: 28)
        .background {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Palette.wash)
                .matchedGeometryEffect(id: "live", in: pill)
        }
        .overlay { MiddleClick(act: browser.dismiss) }
    }

    private var newChatHint: String {
        guard browser.prefs.usesAgent else { return "" }
        return "  ·  New Chat" + (shortcuts.key(for: .newChatTab).map { "   \($0.display)" } ?? " (right-click)")
    }

    private var doorWidth: CGFloat {
        doors > 0 ? doors : Metrics.helm + 2 * (28 + Metrics.tabGap)
    }

    /// Keep the tab strip out of the measured toolbar and the window controls.
    private func room(in strip: CGFloat) -> CGFloat {
        max(0, strip - Metrics.lights - dot - 12 - Metrics.plusWidth - Metrics.tabRowHold - doorWidth - 3 * Metrics.tabGap)
    }

    private var agentButtonWidth: CGFloat {
        let width = AskTab.compactWidth(for: shortcuts.key(for: .toggleAgent)?.display)
        return browser.active?.isChat == true && !showingNewTab ? max(92, width) : width
    }

    /// What goes before the tabs: the space's dot, when there are spaces,
    /// and the Ask button with its shortcut keycap, while Codegraff is on.
    private var dot: CGFloat {
        (browser.prefs.usesSpaces ? SpaceDot.width + Metrics.tabGap : 0)
            + (browser.prefs.usesAgent ? agentButtonWidth + Metrics.tabGap : 0)
            + (showingNewTab ? Self.pendingWidth + Metrics.tabGap : 0)
    }

    private func width(in strip: CGFloat, pinned pins: Int, count: Int) -> CGFloat {
        let pinned = CGFloat(pins)
        let loose = CGFloat(count) - pinned
        guard loose > 0 else { return Metrics.tabWidth }
        let spent = pinned * Metrics.pinWidth
            + CGFloat(max(0, count - 1)) * Metrics.tabGap
        return max(Metrics.tabMinWidth, min(Metrics.tabWidth, (room(in: strip) - spent) / loose))
    }
}

struct TabLayoutButton: View {
    let browser: Browser
    let sidebar: Bool
    @ObservedObject private var shortcuts = ShortcutStore.shared

    var body: some View {
        let name = sidebar ? "Move Tabs to Top" : "Move Tabs to Sidebar"
        let key = shortcuts.key(for: .toggleSidebarLayout)?.display
        Door(icon: sidebar ? "rectangle.topthird.inset.filled" : "sidebar.left",
             help: name + (key.map { "   \($0)" } ?? "")) {
            browser.toggleSidebar()
        }
        .accessibilityLabel(name)
    }
}

struct NewChatTabItem: View {
    let browser: Browser

    var body: some View {
        Button { browser.newChatTab() } label: {
            Label("New Chat Tab", systemImage: "square.and.pencil")
        }
    }
}

struct NewChatTabButton: View {
    let browser: Browser
    @ObservedObject private var shortcuts = ShortcutStore.shared
    @State private var hovering = false

    var body: some View {
        let key = shortcuts.key(for: .newChatTab)?.display
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        Button { browser.newChatTab() } label: {
            HStack(spacing: 5) {
                Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                Text("New Chat").font(.system(size: 12, weight: .medium))
            }
            .fixedSize()
            .padding(.horizontal, 10)
            .frame(height: 28)
            .foregroundStyle(Palette.ink.opacity(hovering ? 1 : 0.88))
            .background(hovering ? Palette.hover : Palette.wash.opacity(0.68), in: shape)
            .overlay(shape.strokeBorder(Palette.hairline, lineWidth: 0.75))
            .contentShape(shape)
        }
        .buttonStyle(TactilePress())
        .accessibilityLabel("New Chat Tab")
        .onHover { hovering = $0 }
        .chromeTooltip("New Chat Tab" + (key.map { "   \($0)" } ?? ""), edge: .bottom)
    }
}

/// Keep the idle label's dimensions so a run never shifts the tabs. Listen
/// only to phase changes on an agent the browser has already created.
struct AgentRunLabel: ViewModifier {
    let agent: Agent?
    @Binding var running: Bool

    func body(content: Content) -> some View {
        content
            .opacity(running ? 0 : 1)
            .overlay {
                if running {
                    HStack(spacing: 4) {
                        Ring(size: 10)
                        Text("Running")
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                    }
                    .allowsHitTesting(false)
                }
            }
            .background {
                if let agent {
                    Color.clear.onReceive(agent.$phase) { phase in
                        if running != (phase == .working) { running = phase == .working }
                    }
                }
            }
    }
}

/// The agent button also brings a full conversation back after a tab change.
struct AskTab: View {
    @ObservedObject var browser: Browser
    @ObservedObject private var shortcuts = ShortcutStore.shared
    let pill: Namespace.ID
    /// Wider in the column of tabs, where it is a row.
    var title: String?

    @State private var hovering = false
    @State private var running = false

    static func compactWidth(for key: String?) -> CGFloat {
        guard let key, !key.isEmpty else { return 64 }
        return key.count >= 3 ? 104 : 92
    }

    var body: some View {
        let live = browser.talkOnStage && browser.active?.isChat != true
        let returning = browser.offersChatReturn && browser.active?.isChat != true
        let sidebarOpen = browser.consulting && !browser.agentFull && browser.prefs.usesAgent
        let open = live || sidebarOpen
        let toggleKey = shortcuts.key(for: .toggleAgent)?.display
        let expandKey = shortcuts.key(for: .expandAgent)?.display
        let badgeKey = toggleKey ?? "."
        let compactW = Self.compactWidth(for: toggleKey)

        HStack(spacing: 0) {
            Button {
                if returning { browser.takeStage() }
                else { browser.toggleAgent() }
            } label: {
                HStack(spacing: title == nil ? 5 : 8) {
                    Image(systemName: returning || live ? "bubble.left" : "sparkle")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(open ? Palette.accent : (hovering ? Palette.ink : Palette.ink.opacity(0.76)))
                        .frame(width: title == nil ? 13 : 16, height: 16)
                    if let title {
                        Text(title)
                            .font(.system(size: 13, weight: open ? .medium : .regular))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                    } else {
                        Text(returning || live ? "Chat" : "Ask")
                            .font(.system(size: 12, weight: open ? .semibold : .medium))
                            .lineLimit(1)
                    }
                    if returning {
                        Image(systemName: "arrow.uturn.left")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Palette.muted)
                            .frame(width: 17, height: 16)
                    } else if title == nil {
                        ShortcutBadge(keys: badgeKey, active: open)
                    }
                }
                .foregroundStyle(open || hovering ? Palette.ink
                                 : title != nil ? Palette.ink.opacity(0.84)
                                 : Palette.ink.opacity(0.82))
                .padding(.leading, title == nil ? 8 : 10)
                .padding(.trailing, title == nil ? 6 : 4)
                .padding(.vertical, 5)
                .frame(maxWidth: title == nil ? nil : .infinity, alignment: .leading)
                .modifier(AgentRunLabel(agent: browser.agentLoaded ? browser.agent : nil, running: $running))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(returning ? "Back to chat" : open ? "Hide graff" : "Show graff")
            .accessibilityValue(running ? "Running" : "")

            if title != nil {
                HStack(spacing: 5) {
                    if hovering || open {
                        Button { browser.toggleAgentFull() } label: {
                            Image(systemName: live ? "sidebar.right" : "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(Palette.muted)
                                .frame(width: 20, height: 20)
                                .background(Palette.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .chromeTooltip(
                            (live ? "Move Agent to Sidebar" : "Expand Full View")
                                + (expandKey.map { "   \($0)" } ?? ""),
                            edge: .bottom
                        )
                    }
                    ShortcutBadge(keys: badgeKey, active: open)
                        .allowsHitTesting(false)
                }
                .padding(.trailing, 8)
            }
        }
        .frame(width: title == nil ? compactW : nil)
        .frame(maxWidth: title == nil ? nil : .infinity, alignment: .leading)
        .background {
            if live, title != nil {
                // The column's raised glass, as its tabs have.
                Raised(corner: 9)
                    .matchedGeometryEffect(id: "live", in: pill)
            } else if live {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Palette.wash)
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Palette.accent.opacity(0.32), lineWidth: 0.75)
                    )
                    .matchedGeometryEffect(id: "live", in: pill)
            } else if sidebarOpen {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(title != nil ? Palette.ink.opacity(0.085) : Palette.wash)
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Palette.accent.opacity(title != nil ? 0.30 : 0.38), lineWidth: 0.75)
                    )
            } else {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(title != nil ? Palette.ink.opacity(hovering ? 0.055 : 0)
                          : (hovering ? Palette.hover : Palette.wash.opacity(0.68)))
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(title != nil ? Color.clear : Palette.hairline, lineWidth: 0.75)
                    )
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .onHover { hovering = $0 }
        .contextMenu { NewChatTabItem(browser: browser) }
        .chromeTooltip(helpText(open: open, toggleKey: toggleKey, expandKey: expandKey), edge: .bottom)
        .animation(Motion.quick, value: hovering)
        .animation(Motion.quick, value: open)
    }

    private func helpText(open: Bool, toggleKey: String?, expandKey: String?) -> String {
        if browser.offersChatReturn, browser.active?.isChat != true {
            return "Back to chat" + (expandKey.map { "   \($0)" } ?? "")
                + (toggleKey.map { "  ·  Sidebar \($0)" } ?? "")
        }
        let primary = (open ? "Hide Agent Sidebar" : "Show Agent Sidebar") + (toggleKey.map { "   \($0)" } ?? "")
        let secondary = expandKey.map { "  ·  Full view \($0)" } ?? ""
        let chatKey = shortcuts.key(for: .newChatTab)?.display
        return (running ? "Task running  ·  " : "") + primary + secondary
            + "  ·  New Chat" + (chatKey.map { "   \($0)" } ?? " (right-click)")
    }
}

/// Back, forward, reload. They watch the live tab, not the window: whether
/// there is anywhere to go back to is the tab's to say, and it changes with
/// every page. Used here and, beside the traffic lights instead of at the
/// far end of the row, in the sidebar.
struct Helm: View {
    @ObservedObject var browser: Browser
    var trailingPadding: CGFloat = 0
    var compact = false

    var body: some View {
        if let tab = browser.active, !tab.isChat, browser.chatSource == nil {
            Wheel(browser: browser, tab: tab, trailingPadding: trailingPadding, compact: compact)
        }
    }

    private struct Wheel: View {
        let browser: Browser
        @ObservedObject var tab: Tab
        let trailingPadding: CGFloat
        let compact: Bool

        var body: some View {
            let back = !tab.isBlank && tab.canGoBack
            let forward = !tab.isBlank && tab.canGoForward
            if !tab.isBlank {
                HStack(spacing: 2) {
                    HistoryNavDoor(
                        icon: "chevron.left",
                        enabled: back,
                        help: "Back (hold or right-click for history)   ⌘[",
                        action: { browser.back() },
                        historyItems: { tab.backHistory },
                        onPick: { item, inNewTab, foreground in
                            if inNewTab {
                                browser.open(item.url, foreground: foreground, from: tab)
                            } else {
                                tab.go(to: item)
                            }
                        }
                    )
                    HistoryNavDoor(
                        icon: "chevron.right",
                        enabled: forward,
                        help: "Forward (hold or right-click for history)   ⌘]",
                        action: { browser.forward() },
                        historyItems: { tab.forwardHistory },
                        onPick: { item, inNewTab, foreground in
                            if inNewTab {
                                browser.open(item.url, foreground: foreground, from: tab)
                            } else {
                                tab.go(to: item)
                            }
                        }
                    )
                    // Reload, or stop while it is still coming.
                    if !compact {
                        Door(
                            icon: tab.loading ? "xmark" : "arrow.clockwise",
                            help: tab.loading ? "Stop   ⌘." : "Reload   ⌘R"
                        ) {
                            if tab.loading { tab.stop() } else { browser.reload() }
                        }
                    }
                }
                .padding(.trailing, trailingPadding)
                .animation(Motion.quick, value: back)
                .animation(Motion.quick, value: forward)
                .animation(Motion.quick, value: tab.loading)
            }
        }
    }
}

/// Stable navigation door (`<` / `>`) supporting normal click, right-click, and
/// press-and-hold (≥ 0.32s) to open a menu of recent back/forward history entries.
private struct HistoryNavDoor: View {
    let icon: String
    let enabled: Bool
    let help: String
    let action: () -> Void
    let historyItems: () -> [WKBackForwardListItem]
    let onPick: (WKBackForwardListItem, Bool, Bool) -> Void

    @State private var hovering = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                .fill(enabled && hovering ? Palette.hover : .clear)
            Image(systemName: icon)
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(
                    enabled
                        ? (hovering ? Palette.ink.opacity(0.86) : Palette.muted.opacity(0.9))
                        : Palette.muted.opacity(0.30)
                )
        }
        .frame(width: 26, height: 26)
        .overlay {
            if enabled {
                Trigger(action: action, historyItems: historyItems, onPick: onPick)
            }
        }
        .onHover { hovering = $0 }
        .chromeTooltip(help, edge: .bottom)
        .allowsHitTesting(enabled)
        .animation(Motion.quick, value: hovering)
    }

    private struct Trigger: NSViewRepresentable {
        let action: () -> Void
        let historyItems: () -> [WKBackForwardListItem]
        let onPick: (WKBackForwardListItem, Bool, Bool) -> Void

        func makeNSView(context: Context) -> NavView { NavView() }

        func updateNSView(_ view: NavView, context: Context) {
            view.action = action
            view.historyItems = historyItems
            view.onPick = onPick
        }

        final class NavView: NSView {
            var action: () -> Void = {}
            var historyItems: () -> [WKBackForwardListItem] = { [] }
            var onPick: (WKBackForwardListItem, Bool, Bool) -> Void = { _, _, _ in }

            private var holdTimer: Timer?
            private var openedMenu = false
            private var pressedInside = false

            deinit {
                holdTimer?.invalidate()
            }

            override func mouseDown(with event: NSEvent) {
                pressedInside = true
                openedMenu = false
                holdTimer?.invalidate()
                holdTimer = Timer.scheduledTimer(withTimeInterval: 0.32, repeats: false) { [weak self] _ in
                    DispatchQueue.main.async { self?.popMenu() }
                }
            }

            override func mouseUp(with event: NSEvent) {
                holdTimer?.invalidate()
                holdTimer = nil
                let wasInside = pressedInside
                pressedInside = false
                guard wasInside, !openedMenu else { return }
                let local = convert(event.locationInWindow, from: nil)
                if bounds.contains(local) { action() }
            }

            override func rightMouseDown(with event: NSEvent) {
                holdTimer?.invalidate()
                holdTimer = nil
                popMenu()
            }

            private func popMenu() {
                let items = Array(historyItems().prefix(15))
                guard !items.isEmpty else { return }
                openedMenu = true
                pressedInside = false
                let menu = NSMenu()
                menu.autoenablesItems = false
                for item in items {
                    let rawTitle = (item.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    let title = rawTitle.isEmpty ? Address.pretty(item.url) : rawTitle
                    let entry = NavMenuItem(title) { [weak self] in
                        let flags = NSApp.currentEvent?.modifierFlags ?? []
                        let newTab = flags.contains(.command)
                        let foreground = !flags.contains(.shift)
                        self?.onPick(item, newTab, foreground)
                    }
                    if let host = item.url.host()?.lowercased(),
                       let favicon = Favicons.shared.cached(host) {
                        let copy = NSImage(size: NSSize(width: 14, height: 14))
                        copy.lockFocus()
                        favicon.draw(in: NSRect(x: 0, y: 0, width: 14, height: 14))
                        copy.unlockFocus()
                        entry.image = copy
                    }
                    menu.addItem(entry)
                }
                let anchor = NSPoint(x: 0, y: 0)
                menu.popUp(positioning: nil, at: anchor, in: self)
            }
        }

        private final class NavMenuItem: NSMenuItem {
            private let fire: () -> Void
            init(_ title: String, fire: @escaping () -> Void) {
                self.fire = fire
                super.init(title: title, action: #selector(run), keyEquivalent: "")
                target = self
            }
            required init(coder: NSCoder) { fatalError() }
            @objc private func run() { fire() }
        }
    }
}

extension Mark {
    /// Keep a blank tab's title aligned with sites as the first page loads.
    @ViewBuilder
    static func site(_ tab: Tab, size: CGFloat) -> some View {
        if tab.isChat || tab.isBlank {
            Image(systemName: tab.isChat ? "bubble.left" : "doc")
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(Palette.ink.opacity(0.68))
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            Mark(icon: tab.icon, letter: tab.monogram, size: size, dim: tab.asleep)
                .accessibilityHidden(true)
        }
    }

    /// A sleeping pin still needs a legible mark. Keep the editor outside
    /// this accessibility element so its native text field stays reachable.
    static func pin(_ tab: Tab, browser: Browser, showsIcon: Bool, live: Bool, size: CGFloat) -> some View {
        Group {
            if showsIcon, let icon = tab.icon {
                Mark(icon: icon, letter: tab.pin ?? "", size: size)
            } else {
                Text(tab.pin ?? "")
                    .font(.system(size: size * 0.75, weight: .medium))
                    .foregroundStyle(Palette.ink.opacity(live ? 1 : 0.78))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tab.label)
        .accessibilityAddTraits(live ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { browser.select(tab) }
    }
}

private struct TabPill: View {
    let browser: Browser
    @ObservedObject var tab: Tab
    let live: Bool
    let editing: Bool
    let editingPin: Bool
    let showsIcon: Bool
    let showsReading: Bool
    let width: CGFloat
    /// How much of the strip there is, for the field that grows over it.
    let room: CGFloat
    let refusalTick: Int
    let pill: Namespace.ID
    let close: () -> Void

    @State private var hovering = false
    @State private var shake: CGFloat = 0

    private var pinned: Bool { tab.pin != nil && !editing }
    /// Too narrow for a title: the site's mark alone, the title in the
    /// tooltip, and ⌘W or the menu to close it — a cross on something this
    /// small would be what a click to pick the tab lands on.
    private var compact: Bool { !editing && !pinned && width < Metrics.tabTitled }
    /// A speaker to press at the end of the pill: the page plays sound, or
    /// was muted. The ring, while the page is still coming, goes first.
    private var speaker: Bool { !editing && !tab.loading && (tab.noisy || tab.muted) }

    /// A pinned tab is a square, an edited one is a field, everything else is
    /// its share of what is left.
    private var span: CGFloat {
        if editing { return min(340, room) }
        return pinned ? Metrics.pinWidth : width
    }

    var body: some View {
        Group {
            if pinned {
                Group {
                    if editingPin {
                        PinField(browser: browser, tab: tab)
                    } else {
                        Mark.pin(tab, browser: browser, showsIcon: showsIcon, live: live, size: 16)
                    }
                }
                .frame(width: 16, height: 16)
                .padding(.horizontal, 7)
                .padding(.vertical, 6)
                .frame(width: span)
            } else {
                loose
            }
        }
        .background { ground }
        .modifier(Shake(travel: shake))
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        // Never both at once.
        //
        // A view carrying a single tap *and* a double tap has to wait out the
        // system's double-click delay before it can conclude that a click was
        // single — and that delay is a preference, adjustable up to a second.
        // Which is exactly how long a tab took to come forward.
        //
        // So each tab carries one gesture. The pinned square you are already
        // on has nothing to do on a single click, so it takes the double one
        // and edits its letter; everything else answers the first click at
        // once. Change Letter in the menu covers the rest.
        .modifier(OneClick(double: live && pinned) {
            if live && pinned {
                browser.editLetter(tab)
            } else if live && tab.isChat {
                browser.focusAgent()
            } else if live && !pinned {
                browser.beginTabEdit(tab)
            } else {
                browser.select(tab)
            }
        })
        .overlay { MiddleClick(act: close) }
        .onHover { hovering = $0 }
        .contextMenu { TabMenu(browser: browser, tab: tab, close: close) }
        .help(tab.asleep ? "\(tab.label) — Sleeping" : (pinned || compact ? tab.label : ""))
        .animation(Motion.quick, value: hovering)
        .animation(Motion.glide, value: editing)
        .animation(Motion.glide, value: tab.pin)
        .onChange(of: refusalTick) { _, _ in
            guard editing else { return }
            shake = 0
            withAnimation(.easeOut(duration: 0.5)) { shake = 1 }
        }
        // Arriving and leaving from the strip rather than from nowhere.
        .transition(.scale(scale: 0.9, anchor: .leading).combined(with: .opacity))
    }

    @ViewBuilder
    private var loose: some View {
        if compact {
            ZStack {
                if tab.loading {
                    Ring()
                } else if showsIcon || tab.isChat {
                    Mark.site(tab, size: 15)
                } else {
                    Mark(icon: nil, letter: tab.monogram, size: 15, dim: tab.asleep)
                }
            }
            .frame(width: 16, height: 16)
            .padding(.vertical, 6)
            .frame(width: span)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(tab.label)
            .accessibilityAddTraits(live ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { browser.select(tab) }
        } else {
            titled
        }
    }

    private var titled: some View {
        HStack(spacing: 6) {
            if editing {
                TabAddressField(browser: browser)
                    .frame(height: 16)
            } else {
                if showsIcon || tab.isChat {
                    Mark.site(tab, size: 15)
                }
                if tab.bench {
                    // A script's tab, not yours.
                    Image(systemName: "flask")
                        .font(.system(size: 9))
                        .foregroundStyle(colour.opacity(0.7))
                }
                if tab.shy {
                    // Quiet, and only on the tabs that keep nothing.
                    Image(systemName: "eye.slash")
                        .font(.system(size: 9))
                        .foregroundStyle(colour.opacity(0.7))
                }
                Text(tab.label)
                    .font(.system(size: 13, weight: live ? .medium : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(colour)
                    .accessibilityAddTraits(live ? [.isButton, .isSelected] : .isButton)
                    .accessibilityAction { browser.select(tab) }
                    .accessibilityAction(named: "Close Tab", close)
            }

            Spacer(minLength: 2)

            // The speaker, which can be pressed, is at the end of the pill on
            // its own, and one place in under the pointer, beside the cross
            // and clear of its reach.
            HStack(spacing: 0) {
                if speaker {
                    Speaker(tab: tab)
                        .padding(.trailing, hovering ? 8 : 0)
                        .transition(.opacity)
                }

                // Pinned to the right-hand end of the pill, not trailing the title.
                // One slot doing two jobs: the cross when the pointer is here, the
                // ring while the page is still coming, never both.
                ZStack {
                    if hovering {
                        Image(systemName: "xmark")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(Palette.muted)
                            .frame(width: 15, height: 15)
                            .background(Palette.ink.opacity(0.07), in: Circle())
                            .transition(.opacity)
                    } else if tab.loading {
                        Ring().transition(.opacity)
                    }
                }
                .frame(width: editing || (speaker && !hovering) ? 0 : 15, height: 15)
                .opacity(editing ? 0 : 1)
                // The cross is 15 points across because that is how big it should
                // look. What you have to hit is the whole right-hand end of the
                // tab: an overlay is not laid out, so it can reach past its own
                // frame without moving anything that is.
                //
                // A view of AppKit's own takes the click there, while the
                // cross shows (see CloseClick).
                .overlay {
                    if !editing {
                        CloseClick(armed: hovering, act: close)
                            .frame(width: 30, height: 28)
                    }
                }
                .animation(Motion.quick, value: hovering)
                .animation(Motion.quick, value: tab.loading)
            }
        }
        .padding(.leading, 11)
        .padding(.trailing, editing ? 11 : 7)
        .padding(.vertical, 6)
        .frame(width: span, alignment: .leading)
        .animation(Motion.quick, value: speaker)
    }

    @ViewBuilder
    private var ground: some View {
        if live {
            // The grey fills from the left as you read down the page. It is
            // the one thing in the window that says how far in you are, and
            // it says it without adding anything to the window.
            ZStack(alignment: .leading) {
                Rectangle().fill(Palette.wash)
                // Not on a pinned square, nor a tab down to its mark. Thirty
                // points of grey filling from the left behind a single letter
                // says nothing about anything — it needs the width of a title
                // to read as progress at all.
                if !pinned && !compact && showsReading && !tab.isChat {
                    ReadingFill(meter: tab.meter, width: span)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .matchedGeometryEffect(id: "live", in: pill)
        } else if hovering {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Palette.hover)
        } else if pinned {
            // A letter with nothing behind it reads as debris. A pinned tab
            // keeps a faint ground of its own so the block of them reads as
            // one thing.
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Palette.wash.opacity(0.55))
        }
    }

    private var colour: Color {
        if live { return Palette.ink }
        return Palette.ink.opacity(hovering ? 0.9 : 0.72)
    }
}

/// The address, inside its own tab.
///
/// A field of its own rather than SwiftUI's, for one reason: the system paints
/// selected text as a solid block of accent colour, which over a pale grey pill
/// this size is the loudest thing in the window. Here it is a tenth of the ink.
/// A tab picked up and carried along its row, the others making way as it
/// passes them — across the top or down the column alike.
///
/// The hand's travel is the tab's own: every move of the pointer redraws the
/// one tab being carried, not the whole column or bar around it (with the
/// neighbouring spaces drawn beside it, that was every row and every square
/// of three spaces, each frame, and the tab trailed behind the hand). The row
/// only redraws when the tab actually changes place.
struct Carried: ViewModifier {
    let index: Int
    let count: Int
    /// One place in the row: the tab's length and the gap after it.
    let step: CGFloat
    let vertical: Bool
    /// The row's coordinate space, not the tab's: a tab that has just moved
    /// keeps its bearings (see the sidebar's grid).
    let space: String
    /// Told where the tab is, in the row's space, as it's carried; true when
    /// that's out of the row altogether — onto the page, to open it there
    /// (Split.swift) — and it's to keep its place meanwhile.
    var outside: ((CGPoint) -> Bool)? = nil
    /// Let go of while outside.
    var land: (() -> Void)? = nil
    /// Sidebar drag-to-split support when carried vertically in `rows`.
    var rowFrames: SplitRowFrames? = nil
    var draggingTab: Tab? = nil
    var browserID: ObjectIdentifier? = nil
    var onMerge: ((Tab.ID, Bool) -> Void)? = nil
    let move: (Int) -> Void

    @State private var held = false
    @State private var from = 0
    @State private var travel: CGFloat = 0
    @State private var out = false
    @State private var mergeTarget: SplitMergeState.Shown?

    func body(content: Content) -> some View {
        // What it has travelled, less the ground its new place has already
        // given it.
        let shift = held ? travel - CGFloat(index - from) * step : 0
        return content
            .offset(x: vertical ? 0 : shift, y: vertical ? shift : 0)
            // Under the hand exactly. Its place in the row springs when it
            // passes another tab, and the offset springs back the same way —
            // until the next move of the hand cuts the offset's spring short
            // and leaves the place's running: the tab jumped a whole slot and
            // drifted back each time it passed one. Only the others glide.
            .transaction { if held { $0.animation = nil } }
            .zIndex(held ? 1 : 0)
            .shadow(color: .black.opacity(held && mergeTarget == nil ? 0.14 : 0), radius: 12, y: 4)
            .opacity(held && mergeTarget != nil ? 0.0 : 1)
            .gesture(
                DragGesture(minimumDistance: 5, coordinateSpace: .named(space))
                    .onChanged { value in
                        if !held {
                            held = true
                            from = index
                        }
                        out = outside?(value.location) ?? false
                        guard !out else {
                            clearMergeHint()
                            return
                        }
                        travel = vertical ? value.translation.height : value.translation.width
                        if vertical, let rowFrames, let draggingTab, let browserID, onMerge != nil {
                            let resolved = SplitMergeResolver.resolve(
                                point: value.location,
                                dragging: draggingTab.id,
                                in: rowFrames.currentRects(),
                                browserID: browserID,
                                canSplit: !draggingTab.isBlank && !draggingTab.isChat && draggingTab.pin == nil
                            )
                            if SplitMergeState.shared.shown != resolved {
                                SplitMergeState.shared.shown = resolved
                            }
                            mergeTarget = resolved
                            if resolved != nil { return }
                        }
                        let target = min(max(0, from + Int((travel / step).rounded())), count - 1)
                        if target != index {
                            withAnimation(Motion.settle) { move(target) }
                        }
                    }
                    .onEnded { _ in
                        let pendingMerge = mergeTarget
                        clearMergeHint()
                        if out {
                            land?()
                        } else if let pendingMerge {
                            onMerge?(pendingMerge.targetID, pendingMerge.onLeft)
                        }
                        out = false
                        withAnimation(Motion.settle) {
                            held = false
                            travel = 0
                        }
                    }
            )
            .onDisappear { clearMergeHint() }
    }

    private func clearMergeHint() {
        mergeTarget = nil
        if let id = draggingTab?.id, SplitMergeState.shared.shown?.sourceID == id {
            SplitMergeState.shared.shown = nil
        }
    }
}

struct TabAddressField: NSViewRepresentable {
    @ObservedObject var browser: Browser

    func makeCoordinator() -> Coordinator { Coordinator(browser: browser) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.delegate = context.coordinator
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 12.5)
        field.textColor = Palette.NS.ink
        field.cell?.usesSingleLineMode = true
        field.cell?.wraps = false
        field.stringValue = browser.tabDraft
        context.coordinator.watch(field)
        // The site card stands under whichever field the address is in.
        SiteCardPanel.follow(browser, anchor: field)
        return field
    }

    static func dismantleNSView(_ field: NSTextField, coordinator: Coordinator) {
        coordinator.unwatch()
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        let coordinator = context.coordinator
        coordinator.browser = browser
        if !coordinator.typing, field.stringValue != browser.tabDraft {
            field.stringValue = browser.tabDraft
        }
        guard !coordinator.claimed else { return }
        coordinator.claimed = true
        DispatchQueue.main.async {
            field.window?.makeFirstResponder(field)
            guard let editor = field.currentEditor() as? NSTextView else { return }
            editor.selectedTextAttributes = [
                .backgroundColor: NSColor(Palette.ink.opacity(0.11)),
                .foregroundColor: Palette.NS.ink,
            ]
            editor.selectAll(nil)
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var browser: Browser
        var claimed = false
        var typing = false

        init(browser: Browser) { self.browser = browser }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            typing = true
            browser.tabDraft = field.stringValue
            typing = false
        }

        func control(
            _ control: NSControl,
            textView: NSTextView,
            doCommandBy command: Selector
        ) -> Bool {
            switch command {
            case #selector(NSResponder.insertNewline(_:)):
                // Returning true keeps the field editing, which is what lets a
                // refused address stay on screen instead of being thrown away.
                browser.commitTabEdit()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                browser.cancelTabEdit()
                return true
            default:
                return false
            }
        }

        /// Clicking anywhere else keeps what was typed, as Return does.
        func controlTextDidEndEditing(_ note: Notification) {
            let browser = browser
            DispatchQueue.main.async { browser.finishTabEdit() }
        }

        /// A press on something that takes no focus — the strip's empty
        /// stretch, the column below the rows — leaves the field focused and
        /// editing, so presses are watched for while it is there: one anywhere
        /// but in the field ends the edit the same way. The press itself goes
        /// on to what it was for.
        private var watcher: Any?

        @MainActor func watch(_ field: NSTextField) {
            guard watcher == nil else { return }
            watcher = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self, weak field] event in
                guard let self, let field, event.window === field.window,
                      !field.bounds.contains(field.convert(event.locationInWindow, from: nil))
                else { return event }
                let browser = self.browser
                DispatchQueue.main.async { browser.finishTabEdit() }
                return event
            }
        }

        @MainActor func unwatch() {
            if let watcher { NSEvent.removeMonitor(watcher) }
            watcher = nil
        }
    }
}

/// What a right-click on any tab offers, wherever the tab is drawn.
struct TabMenu: View {
    @ObservedObject var browser: Browser
    @ObservedObject var tab: Tab
    let close: () -> Void

    private static let groupDotImages: [NSImage] = Spaces.colours.map { color in
        let size = NSSize(width: 9, height: 9)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor(color).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5)).fill()
            return true
        }
        image.isTemplate = false
        return image
    }

    @ViewBuilder private var pageActions: some View {
        if tab.pin == nil {
            Button("Pin") { browser.pin(tab) }
                .disabled(tab.isBlank)
            if tab.isAgentTab {
                Button("Move to My Tabs") { browser.moveOutOfAgentGroup(tab) }
            } else if !tab.isBlank {
                Button("Move to Agent Group") { browser.moveToAgentGroup(tab) }
                Button("Add to New Group") { browser.createTabGroup(from: tab) }
                if !browser.tabGroups.isEmpty {
                    Menu("Add to Group") {
                        ForEach(browser.tabGroups) { group in
                            let paletteCount = Self.groupDotImages.count
                            let idx = ((group.colour ?? 0) % paletteCount + paletteCount) % paletteCount
                            Toggle(isOn: Binding(
                                get: { tab.userGroupID == group.id },
                                set: { _ in browser.addTab(tab, toGroup: group.id) }
                            )) {
                                Label {
                                    Text(group.name)
                                } icon: {
                                    Image(nsImage: Self.groupDotImages[idx])
                                }
                            }
                        }
                    }
                }
                if tab.userGroupID != nil {
                    Button("Remove from Group") { browser.removeTabFromGroup(tab) }
                }
            }
        } else {
            Button("Change Letter") { browser.editLetter(tab) }
            Button("Unpin") { browser.unpin(tab) }
        }
        Divider()
        Button("Rename") { browser.beginTabRename(tab) }
        Button("Duplicate") {
            browser.select(tab)
            browser.duplicate()
        }
        .disabled(tab.isBlank)
        // The card a click on the tab you are on shows under its address.
        Button("Site Information…") {
            if browser.activeID != tab.id { browser.select(tab) }
            browser.beginTabEdit(tab)
        }
        .disabled(tab.isBlank || tab.address == nil || tab.pin != nil)
        Button("Copy Address") {
            browser.copyAddress(of: tab)
        }
        .disabled(tab.isBlank)
        Button("Copy as Markdown Link") {
            browser.copyMarkdownLink(of: tab)
        }
        .disabled(tab.isBlank)
        Button(tab.muted ? "Unmute Tab" : "Mute Tab") { tab.toggleMute() }
        if tab.asleep {
            Button("Wake Tab") { tab.wake() }
        } else if !tab.isBlank && tab.id != browser.activeID && !browser.showing(inSplit: tab) {
            Button("Sleep Tab") {
                browser.sleep(tab) { reason in
                    if reason == "asleep" {
                        browser.announce("Put \(tab.label) to sleep")
                    } else {
                        browser.announce("Kept awake: \(reason)")
                    }
                }
            }
        }
        Divider()
        // Side by side with the tab in front (Split.swift).
        if let split = browser.split, split.has(tab.id) {
            Button("Swap Sides") { browser.swapSplit() }
            Button(split.syncsScroll ? "✓ Sync Scrolling" : "Sync Scrolling") { browser.toggleSyncScroll() }
            Button("Leave Split View") { browser.unsplit() }
        } else if tab.id != browser.activeID {
            Button("Open in Split View") { browser.split(with: tab) }
                .disabled(browser.active?.isChat == true || (tab.isBlank && browser.active?.isBlank != false))
        } else {
            Button("Split View") { browser.toggleSplit() }
                .disabled(browser.tabs.filter { !$0.isBlank && !$0.isChat }.count < 2)
        }
        Divider()
        // graff on this tab alone (Browser.talk).
        Button("Ask graff About This Tab") { browser.talk(about: tab) }
            .disabled(tab.isBlank)
        Button("Fill In the Form with graff") { browser.talk(about: tab, task: Browser.fillTask) }
            .disabled(tab.isBlank)
    }

    var body: some View {
        if tab.isChat {
            NewChatTabItem(browser: browser)
            Button("Rename Tab") { browser.beginTabRename(tab) }
        } else {
            pageActions
        }
        Divider()
        Button("Close Tab", action: close)
        Button("Close Other Tabs") { browser.closeOthers(but: tab) }
            .disabled(browser.tabs.count < 2)
        // ⌘⇧T, and the History menu's Recently Closed, where few think to
        // look for it: here too, where tabs are closed.
        Button("Reopen Closed Tab") { browser.reopen() }
            .disabled(browser.ghosts.isEmpty)
        if browser.prefs.usesSpaces && browser.spaces.count > 1 {
            Divider()
            Menu("Move to Space") {
                ForEach(browser.spaces.filter { $0.id != browser.spaceID }) { space in
                    Button {
                        browser.moveTab(tab, toSpace: space.id)
                    } label: {
                        Label(space.name, systemImage: space.symbol)
                    }
                }
            }
        }
    }
}

/// One gesture or the other, never the two together.
struct OneClick: ViewModifier {
    let double: Bool
    let act: () -> Void

    func body(content: Content) -> some View {
        if double {
            content.onTapGesture(count: 2, perform: act)
        } else {
            content.onTapGesture(perform: act)
        }
    }
}

/// A click on a tab's cross closes it — taken by a real view laid over the
/// cross rather than by a SwiftUI tap. Out over the page, in the strip folded
/// away with ⌘S, the tap never came: the cross showed under the pointer and
/// clicking it did nothing (Drice). A view of AppKit's own is handed the
/// press by AppKit itself, as the middle button's is (MiddleClick), and it
/// answers only while the cross is there to be pressed, only to the left
/// button; to anything else it isn't there, and the tab goes on as before.
struct CloseClick: NSViewRepresentable {
    let armed: Bool
    let act: () -> Void

    func makeNSView(context: Context) -> NSView { Cross() }

    func updateNSView(_ view: NSView, context: Context) {
        (view as? Cross)?.armed = armed
        (view as? Cross)?.act = act
    }

    private final class Cross: NSView {
        var armed = false
        var act: () -> Void = {}
        private var pressed = false

        /// Never the window's to drag from: the press is the cross's.
        override var mouseDownCanMoveWindow: Bool { false }

        /// Asked about every event over the cross, the pointer moving included;
        /// only a left press, while the cross shows, is this view's.
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard armed, let event = NSApp.currentEvent,
                  event.type == .leftMouseDown, event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
            else { return nil }
            return super.hitTest(point)
        }

        override func mouseDown(with event: NSEvent) {
            pressed = true
        }

        /// On the release, and only if it is still over the cross: a press
        /// taken back by moving off before letting go closes nothing.
        override func mouseUp(with event: NSEvent) {
            guard pressed else { return }
            pressed = false
            if bounds.contains(convert(event.locationInWindow, from: nil)) { act() }
        }
    }
}

/// The middle button on a tab closes it, as it does in every other browser.
///
/// SwiftUI has no gesture for that button, so this is a real view laid over
/// the tab — and a real view is asked first (see DragStrip). It says yes for
/// the middle button and nothing else: to a left click, a drag or a right
/// click it isn't there, and the tab's own gestures and menu go on as before.
struct MiddleClick: NSViewRepresentable {
    let act: () -> Void

    func makeNSView(context: Context) -> NSView { Catch() }

    func updateNSView(_ view: NSView, context: Context) {
        (view as? Catch)?.act = act
    }

    private final class Catch: NSView {
        var act: () -> Void = {}
        private var pressed = false

        /// Asked about every event that lands on the tab, the pointer moving
        /// over it included; the one being delivered is the one to judge by.
        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent,
                  event.type == .otherMouseDown || event.type == .otherMouseUp,
                  event.buttonNumber == 2
            else { return nil }
            return super.hitTest(point)
        }

        override func otherMouseDown(with event: NSEvent) {
            pressed = true
        }

        /// On the release, not the press, and only if it is still over the
        /// tab: a middle button pressed by mistake can be taken back the way
        /// a click on the cross can, by moving off before letting go.
        override func otherMouseUp(with event: NSEvent) {
            guard pressed else { return }
            pressed = false
            if bounds.contains(convert(event.locationInWindow, from: nil)) { act() }
        }
    }
}

/// An almost-closed ring, turning — the same one the canvas app uses, small
/// enough to sit inside a tab without becoming the loudest thing in it.
///
/// Turned by Core Animation rather than SwiftUI. A SwiftUI animation that
/// never ends has the whole window's view tree laid out and redrawn every
/// frame for as long as it runs — a fifth of a core, all the while a page
/// in some tab behind was still loading. A layer's own animation is played
/// by the render server and costs this process nothing.
struct Ring: NSViewRepresentable {
    var size: CGFloat = 10

    func makeNSView(context: Context) -> RingView { RingView() }
    func updateNSView(_ view: RingView, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: RingView, context: Context) -> CGSize? {
        CGSize(width: size, height: size)
    }

    final class RingView: NSView {
        private let ring = CAShapeLayer()

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            ring.fillColor = nil
            ring.lineWidth = 1.4
            ring.lineCap = .round
            ring.strokeEnd = 0.78
            // Nothing but the turn moves: a new size or colour is there at
            // once, not eased into by Core Animation's own quarter second.
            ring.actions = ["bounds": NSNull(), "position": NSNull(), "path": NSNull(), "strokeColor": NSNull()]
            layer?.addSublayer(ring)
        }

        required init?(coder: NSCoder) { nil }

        /// Seen, never pressed: it sits in a tab, over the × while the page
        /// loads and in the middle of a tab down to its mark, and a real view
        /// would take the click meant for either.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func layout() {
            super.layout()
            let inset = ring.lineWidth / 2
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            ring.frame = bounds
            ring.path = CGPath(ellipseIn: bounds.insetBy(dx: inset, dy: inset), transform: nil)
            CATransaction.commit()
        }

        /// The colour is resolved against the window's appearance, so it is
        /// set again whenever that changes.
        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            effectiveAppearance.performAsCurrentDrawingAppearance {
                ring.strokeColor = Palette.NS.muted.withAlphaComponent(0.7).cgColor
            }
        }

        /// Turning only while it is in a window: a layer animation is dropped
        /// when the view leaves one, so it is added each time it arrives.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            viewDidChangeEffectiveAppearance()
            ring.removeAnimation(forKey: "turn")
            guard window != nil else { return }
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            // Clockwise, as the SwiftUI one turned: a layer's positive angle
            // is anticlockwise in a view that isn't flipped.
            turn.fromValue = 0
            turn.toValue = -2 * Double.pi
            turn.duration = 0.85
            turn.repeatCount = .infinity
            ring.add(turn, forKey: "turn")
        }
    }
}


/// The letter of a pinned tab, typed in the square itself.
///
/// A field of its own rather than SwiftUI's, for the same reason as the address
/// in a tab: the system paints selected text as a solid block of accent colour,
/// and over a thirty-point grey square that is the loudest thing on screen.
struct PinField: NSViewRepresentable {
    @ObservedObject var browser: Browser
    @ObservedObject var tab: Tab

    func makeCoordinator() -> Coordinator { Coordinator(browser: browser, tab: tab) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.delegate = context.coordinator
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.alignment = .center
        field.font = .systemFont(ofSize: 12, weight: .medium)
        field.textColor = Palette.NS.ink
        field.cell?.usesSingleLineMode = true
        field.cell?.wraps = false
        field.stringValue = tab.pin ?? ""
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        let coordinator = context.coordinator
        coordinator.browser = browser
        coordinator.tab = tab
        if !coordinator.typing, field.stringValue != tab.pin ?? "" {
            field.stringValue = tab.pin ?? ""
        }
        guard !coordinator.claimed else { return }
        coordinator.claimed = true
        DispatchQueue.main.async {
            field.window?.makeFirstResponder(field)
            guard let editor = field.currentEditor() as? NSTextView else { return }
            editor.selectedTextAttributes = [
                .backgroundColor: NSColor(Palette.ink.opacity(0.12)),
                .foregroundColor: Palette.NS.ink,
            ]
            // The guessed letter arrives selected, so one keystroke replaces it
            // and doing nothing keeps it.
            editor.selectAll(nil)
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var browser: Browser
        var tab: Tab
        var claimed = false
        var typing = false

        init(browser: Browser, tab: Tab) {
            self.browser = browser
            self.tab = tab
        }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            typing = true
            browser.letter(field.stringValue, for: tab)
            // One character only, and shown as it will be worn.
            field.stringValue = tab.pin ?? ""
            typing = false
        }

        func control(
            _ control: NSControl,
            textView: NSTextView,
            doCommandBy command: Selector
        ) -> Bool {
            switch command {
            case #selector(NSResponder.insertNewline(_:)),
                 #selector(NSResponder.cancelOperation(_:)),
                 #selector(NSResponder.insertTab(_:)):
                browser.endPinEdit()
                return true
            default:
                return false
            }
        }

        func controlTextDidEndEditing(_ note: Notification) {
            let browser = browser
            DispatchQueue.main.async { browser.endPinEdit() }
        }
    }
}
