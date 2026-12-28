import SwiftUI

/// The tabs, down the left instead of across the top.
///
/// The same pieces as the strip — the grey that slides to the tab you picked,
/// the pinned squares, the cross that appears under the pointer — laid out the
/// other way. The traffic lights keep their corner; the column starts under
/// them and the page takes the whole height beside it.
struct SideBar: View {
    private var showingNewTab: Bool { browser.openingNewTab && browser.newTabHomeShowing }
    @ObservedObject var browser: Browser
    @ObservedObject var prefs: Preferences
    /// True when sliding out over the page from a folded edge (Fold.swift),
    /// where the sidebar supplies its own glass surface and trailing edge.
    var floating: Bool = false

    @Namespace private var pill

    @State private var landing = false
    /// The width the column had when the edge was picked up.
    @State private var grabbed: CGFloat?
    @State private var onEdge = false
    @State private var cursorPushed = false
    @State private var headerHover = false
    @State private var clearHover = false
    @State private var agentHeaderHover = false
    @State private var agentClearHover = false
    @ObservedObject private var shortcuts = ShortcutStore.shared

    /// A pin, picked up out of the grid — a separate state from the loose
    /// rows above, since the two gestures never happen at once but move on
    /// two different axes.
    /// The neighbouring spaces' own grey, apart from this one's.
    @Namespace private var before
    @Namespace private var after

    /// Where the loose rows start in the window (see `loose`).
    @State private var rowsOrigin: CGPoint = .zero
    @State private var agentRowsOrigin: CGPoint = .zero
    @State private var rowFrames = SplitRowFrames()

    @State private var pinDragging: Tab.ID?
    @State private var pinFrom = 0
    @State private var pinTravel: CGSize = .zero

    /// A tab's line: room for 13-point type to breathe, as a Mac's own
    /// sidebars give it.
    static let row: CGFloat = 32
    static let gap: CGFloat = 2
    /// A pinned tile's height: tall enough for a site's icon to be the tile,
    /// as favourites are in Arc, rather than a key on a keyboard.
    private static let square: CGFloat = 48
    private static let pinGap: CGFloat = 6
    private static let actionsHeight: CGFloat = 36

    private var compactHelm: Bool { prefs.sideWidth < Metrics.sideLights + Metrics.helm + 48 }

    private var helmWidth: CGFloat {
        guard let tab = browser.active, !tab.isChat, !tab.isBlank, browser.chatSource == nil else { return 0 }
        return compactHelm ? 54 : Metrics.helm
    }

    var body: some View {
        ZStack(alignment: .top) {
            // Not under the card for a new space: it isn't made of views that
            // would take the click first.
            DragStrip(reserved: 0, below: browser.makingSpace ? .greatestFiniteMagnitude : rowsEnd, onDoubleClick: browser.newTab)

            // The band the lights sit in is this mode's title bar: the window
            // is dragged by it and a double-click fills the screen with it,
            // everywhere but over the three doors, which take their own
            // clicks. The lights are the title bar's own and answer first.
            HStack(spacing: 0) {
                DragStrip()
                    .frame(width: 10 + Metrics.sideLights)
                Color.clear
                    .frame(width: helmWidth)
                    .allowsHitTesting(false)
                DragStrip()
                Color.clear
                    .frame(width: 38)
                    .allowsHitTesting(false)
            }
            .frame(height: Metrics.strip)

            VStack(alignment: .leading, spacing: 0) {
                // The traffic lights' corner, with available nav buttons beside
                // them and the sidebar toggle tucked cleanly into the top-right
                // corner — no horizontal rule cutting across the column edge.
                let foldKey = shortcuts.key(for: .toggleFold)?.display
                let foldAction = browser.folded ? "Keep Sidebar Open" : "Hide Sidebar"
                HStack(spacing: 0) {
                    Color.clear.frame(width: Metrics.sideLights)
                    Helm(browser: browser, compact: compactHelm)
                    Spacer(minLength: 0)
                    Door(
                        icon: "sidebar.left",
                        help: foldAction + (foldKey.map { "   \($0)" } ?? "")
                    ) {
                        browser.toggleFold()
                    }
                    .accessibilityLabel(foldAction)
                }
                .frame(height: Metrics.strip)
                .padding(.bottom, 2)

                tabActions

                // The spaces side by side, as pages: two fingers sideways move
                // the one on screen and the next one together, the next one
                // coming in as this one goes, with nothing between them.
                pages
                    .animation(Motion.reduced ? nil : .easeOut(duration: 0.16), value: browser.activeID)
                    .animation(Motion.glide, value: browser.editingTab)
                    .animation(Motion.reduced ? nil : Motion.settle, value: browser.tabs.map(\.id))
                    .animation(Motion.settle, value: browser.pinnedCount)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            // Clear of the foot, which sits over the column's bottom edge.
            .padding(.bottom, SideBar.footHeight)

            VStack {
                Spacer()
                UpdateBanner(browser: browser)
                foot
            }
        }
        .frame(width: prefs.sideWidth)
        .frame(maxHeight: .infinity)
        // Rows on their way to or from another space stay in the column.
        .clipped()
        .onAppear { SpaceSwipe.shared.start(for: browser) }
        // When docked inside the unified Arc/Dia window frame, the window's own
        // continuous frosted canvas shines straight through with zero seam.
        // When peeking over a folded page, supply our own glass backdrop.
        .background {
            if floating {
                if browser.fullScreen {
                    ZStack {
                        Color.black.opacity(0.94)
                        if landing { Color.white.opacity(0.08) }
                    }
                } else {
                    ZStack {
                        SideGlass(dark: tint?.dark)
                        if let tint {
                            tint.wash
                            if landing { Palette.hover.opacity(0.45) }
                        } else {
                            (landing ? Palette.hover : Palette.ground).opacity(0.45)
                        }
                    }
                    .animation(Motion.glide, value: tint)
                }
            } else if landing {
                Palette.hover.opacity(0.45)
            }
        }
        .overlay(alignment: .trailing) {
            if floating {
                Rectangle().fill(browser.fullScreen ? Color.white.opacity(0.10) : seam).frame(width: 1)
            }
        }
        .overlay(alignment: .trailing) { edge }
        .onDrop(of: [.url, .text], isTargeted: $landing) { providers in
            browser.take(providers)
        }
        .animation(Motion.quick, value: landing)
        // On a dark page — or in Full Screen over the pure black bezel — the
        // column uses dark appearance so its text and icons stay crisp.
        .environment(\.colorScheme, browser.fullScreen ? .dark : (tint.map { $0.dark ? .dark : .light } ?? scheme))
    }

    @Environment(\.colorScheme) private var scheme

    /// The page's colour, for the column to wear — none on a blank tab, or
    /// with Settings › Tabs › Colour the sidebar like the page off.
    private var tint: PageTint? {
        prefs.sideTint ? PageTint(browser.activeHue, over: scheme) : nil
    }

    /// The column's lines — its edge, the rule over today's tabs. On a
    /// page's colour the theme's grey reads as a pale seam; a shade of
    /// whatever's there doesn't.
    private var seam: Color {
        if let tint {
            return tint.dark ? Color.white.opacity(0.09) : Color.black.opacity(0.065)
        }
        return scheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.065)
    }

    private func setResizeCursor(_ active: Bool) {
        if active && !cursorPushed {
            cursorPushed = true
            NSCursor.resizeLeftRight.push()
        } else if !active && cursorPushed {
            cursorPushed = false
            NSCursor.pop()
        }
    }

    /// The column's edge: pull it to make the column wider or narrower,
    /// double-click it to put it back. The hairline darkens under the pointer
    /// so the edge says it can be taken before it is.
    private var edge: some View {
        Rectangle()
            .fill(Palette.ink.opacity(onEdge || grabbed != nil ? 0.18 : 0))
            .frame(width: onEdge || grabbed != nil ? 2 : 1)
            .frame(width: 9)
            .contentShape(Rectangle())
            .onHover { over in
                onEdge = over
                setResizeCursor(over)
            }
            .onDisappear { setResizeCursor(false) }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        if grabbed == nil {
                            grabbed = prefs.sideWidth
                            prefs.isDraggingSideWidth = true
                            if let pair = browser.shownSplit {
                                pair.left.built?.beginLiveResize()
                                pair.right.built?.beginLiveResize()
                            } else {
                                browser.active?.built?.beginLiveResize()
                            }
                        }
                        let wanted = (grabbed ?? prefs.sideWidth) + value.translation.width
                        let clamped = min(Metrics.sideMax, max(Metrics.sideMin, wanted))
                        var still = Transaction()
                        still.disablesAnimations = true
                        withTransaction(still) {
                            prefs.sideWidth = clamped
                        }
                    }
                    .onEnded { _ in
                        grabbed = nil
                        prefs.commitSideWidth()
                        if let pair = browser.shownSplit {
                            pair.left.built?.endLiveResize()
                            pair.right.built?.endLiveResize()
                        } else {
                            browser.active?.built?.endLiveResize()
                        }
                    }
            )
            .modifier(OneClick(double: true) {
                withAnimation(Motion.settle) { prefs.sideWidth = Metrics.side }
            })
            .animation(Motion.quick, value: onEdge)
    }

    // MARK: - the spaces, as pages

    /// Where the space on screen sits among them: one past the last while
    /// the card for a new one is up.
    private var spaceAt: Int {
        browser.makingSpace ? browser.spaces.count : (browser.spaces.firstIndex { $0.id == browser.spaceID } ?? 0)
    }

    /// Stay in reach even after scrolling through a long list of tabs.
    private var tabActions: some View {
        let chat = prefs.usesAgent
        let title = chat ? "New Chat" : "Search Tabs"
        let shortcut = shortcuts.key(for: chat ? .newChatTab : .searchTabs)?.display
        let searchKey = shortcuts.key(for: .searchTabs)?.display
        return HStack(spacing: 2) {
            Button {
                if chat { browser.newChatTab() }
                else { browser.summon() }
            } label: {
                HStack(spacing: 0) {
                    Image(systemName: chat ? "square.and.pencil" : "magnifyingglass")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 16)
                        .padding(.trailing, 6)
                    Text(title)
                        .font(.system(size: 12.5, weight: .medium))
                        .lineLimit(1)
                        .fixedSize()
                    Spacer(minLength: 0)
                    if let shortcut {
                        ViewThatFits(in: .horizontal) {
                            ShortcutBadge(keys: shortcut).padding(.leading, 6).fixedSize()
                            Color.clear.frame(width: 0, height: 0)
                        }
                        .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 8)
                .frame(height: 30)
                .foregroundStyle(Palette.ink.opacity(0.88))
                .background(Palette.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(TactilePress())
            .accessibilityLabel(title)
            .chromeTooltip(title + (shortcut.map { "   \($0)" } ?? ""), edge: .bottom)
            if chat {
                Door(icon: "magnifyingglass", help: "Search Tabs" + (searchKey.map { "   \($0)" } ?? "")) {
                    browser.summon()
                }
                .accessibilityLabel("Search Tabs")
            }
            TabLayoutButton(browser: browser, sidebar: true)
        }
        .frame(height: SideBar.actionsHeight, alignment: .top)
    }

    private var pages: some View {
        let width = prefs.sideWidth
        let swipe = browser.spaceSwipe
        let at = spaceAt
        return ZStack(alignment: .topLeading) {
            page(at, pill: pill)
                .offset(x: swipe)
            // Only while the fingers are bringing one in: the one they are
            // bringing, a page's width away.
            if swipe > 0, at > 0 {
                page(at - 1, pill: before)
                    .offset(x: swipe - width)
            }
            if swipe < 0, at < browser.spaces.count {
                page(at + 1, pill: after)
                    .offset(x: swipe + width)
            }
        }
        // The pages are the column's whole width, each with its own margin.
        .padding(.horizontal, -10)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// One space's page: the rows on screen, another space's rows as they
    /// were left, or past the last the card for a new one.
    @ViewBuilder
    private func page(_ index: Int, pill: Namespace.ID) -> some View {
        Group {
            if index == browser.spaces.count {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    NewSpaceCard(browser: browser)
                    Spacer(minLength: 0)
                    Spacer(minLength: 0)
                }
                .frame(maxHeight: .infinity)
            } else if browser.spaces[index].id == browser.spaceID {
                VStack(alignment: .leading, spacing: 0) {
                    if browser.pinnedCount > 0 {
                        pinned
                            .padding(.bottom, 10)
                    }
                    // A row too long for the window scrolls between the pins
                    // and the foot, rather than running under the lights at one
                    // end and the foot at the other. Capping maxHeight to
                    // `rowsContentHeight` shrinks the ScrollView to the rows
                    // when they fit so empty space below keeps dragging the window.
                    ScrollViewReader { proxy in
                        ScrollView(.vertical) {
                            rows.padding(.trailing, 10)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                        .frame(maxHeight: rowsContentHeight)
                        .padding(.trailing, -10)
                        // The tab you go to is the tab you see — ⌘1–⌘9,
                        // ⇧⌘], a link opening beside the one on screen.
                        .onChange(of: browser.activeID) { _, id in
                            guard let id else { return }
                            withAnimation(Motion.reduced ? nil : Motion.glide) { proxy.scrollTo(id) }
                        }
                        .onChange(of: showingNewTab) { _, pending in
                            withAnimation(Motion.reduced ? nil : Motion.glide) {
                                if pending { proxy.scrollTo("pending-tab") }
                                else if let id = browser.activeID { proxy.scrollTo(id) }
                            }
                        }
                        .onAppear {
                            if let id = browser.activeID { proxy.scrollTo(id, anchor: .center) }
                        }
                    }
                }
            } else {
                preview(browser.parked[browser.spaces[index].id] ?? Parked(tabs: [], active: nil), pill: pill)
            }
        }
        .padding(.horizontal, 10)
        .frame(width: prefs.sideWidth, alignment: .topLeading)
    }

    /// Another space's rows, drawn with the same pieces as this one's so the
    /// two read as one column while they pass — and nothing to press until
    /// it is the one on screen.
    private func preview(_ row: Parked, pill: Namespace.ID) -> some View {
        let pins = row.tabs.filter { $0.pin != nil }
        let rest = row.tabs.filter { $0.pin == nil }
        let cols = SideBar.pinColumns(pins.count)
        let width = pinWidth(for: pins.count)
        let height = min(SideBar.square, width)
        let showsIcon = prefs.glyph == .icons
        let showsReading = prefs.showsReading
        return VStack(alignment: .leading, spacing: 0) {
            if !pins.isEmpty {
                VStack(spacing: 0) {
                    PinGrid(columns: cols, width: width, height: height, spacing: SideBar.pinGap) {
                        ForEach(pins) { tab in
                            PinSquare(
                                browser: browser,
                                tab: tab,
                                live: tab.id == row.active,
                                editingPin: false,
                                showsIcon: showsIcon,
                                pill: pill,
                                width: width,
                                height: height
                            )
                        }
                    }
                }
                .padding(.bottom, 10)
            }
            today(loose: !rest.isEmpty)
            VStack(spacing: SideBar.gap) {
                ForEach(rest) { tab in
                    SideRow(
                        browser: browser,
                        tab: tab,
                        live: tab.id == row.active,
                        editing: false,
                        inSplit: false,
                        showsIcon: showsIcon,
                        showsReading: showsReading,
                        consultingAgent: false,
                        refusals: 0,
                        pill: pill,
                        close: {}
                    )
                }
            }
        }
        .allowsHitTesting(false)
    }

    /// Total intrinsic height of `rows` (agent section, user groups, Today header,
    /// New Tab row, and loose rows) so the ScrollView collapses to exact content
    /// height when it fits and keeps empty sidebar space draggable.
    private var rowsContentHeight: CGFloat {
        let agentCount = agentTabs.count
        let agentBlock: CGFloat = agentCount == 0 ? 0 : (
            SideBar.todayHeight + 4
            + (browser.agentGroupCollapsed ? 0 : CGFloat(agentCount) * SideBar.row + CGFloat(max(0, agentCount - 1)) * SideBar.gap + 8)
        )
        let userGroupsHeight: CGFloat = browser.tabGroups.reduce(0) { sum, group in
            let count = browser.tabs(inGroup: group.id).count
            guard count > 0 else { return sum }
            return sum + 26 + (group.collapsed ? 0 : CGFloat(count) * SideBar.row + CGFloat(max(0, count - 1)) * SideBar.gap + 6)
        }
        let looseCount = looseTabs.count
        let looseBlock: CGFloat = looseCount == 0 ? 0 : (
            CGFloat(looseCount) * SideBar.row + CGFloat(max(0, looseCount - 1)) * SideBar.gap
        )
        return agentBlock + userGroupsHeight + (SideBar.todayHeight + 4) + (SideBar.row + SideBar.gap) + looseBlock
    }

    /// Where the rows stop and the window's own drag area starts. Added up
    /// from what was drawn rather than measured: a measurement would arrive a
    /// frame late, and for one frame the whole column would drag the window.
    private var rowsEnd: CGFloat {
        let pins = browser.pinnedCount
        let cols = SideBar.pinColumns(pins)
        let pinRows = pins == 0 ? 0 : (pins + cols - 1) / cols
        let pinBlock = pinRows == 0 ? 0
            : CGFloat(pinRows) * pinHeight + CGFloat(pinRows - 1) * SideBar.pinGap + 10
        return Metrics.strip + 2 + SideBar.actionsHeight + pinBlock + rowsContentHeight + 6
    }

    // MARK: - the pinned squares

    private var pinnedTabs: [Tab] { browser.tabs.filter { $0.pin != nil } }
    private var agentTabs: [Tab] { browser.agentTabs }
    private var looseTabs: [Tab] { Self.visibleLooseTabs(browser) }

    private static func visibleLooseTabs(_ browser: Browser) -> [Tab] {
        let tabs = browser.personalLooseTabs
        guard let blank = browser.blankBehindNewTab else { return tabs }
        return tabs.filter { $0.id != blank }
    }

    /// Three columns is the block's own shape — up to six pins, that's two
    /// full rows, and one or two is just those same three places with a
    /// couple of them empty rather than a lonely row of its own width. Only
    /// past six does the block widen, one column at a time, to stay at two
    /// rows for as long as that's a reasonable shape at all.
    private static func pinColumns(_ count: Int) -> Int {
        max(3, (count + 1) / 2)
    }

    /// However many columns the count calls for, they split the row's own
    /// width between them — the row is what fills edge to edge, not each
    /// cell on its own, so this grows past 34 just as readily as it shrinks
    /// below it.
    private var pinWidth: CGFloat { pinWidth(for: browser.pinnedCount) }

    private func pinWidth(for count: Int) -> CGFloat {
        let cols = SideBar.pinColumns(count)
        guard cols > 0 else { return SideBar.square }
        let available = prefs.sideWidth - 20 - CGFloat(cols - 1) * SideBar.pinGap
        return max(20, available / CGFloat(cols))
    }

    /// The one dimension that doesn't chase the sidebar's width: past three
    /// columns' worth of room a cell would otherwise turn into a big square
    /// rather than the wide, short button pinned tabs actually look like
    /// everywhere else in this app. It only shrinks below 48 alongside the
    /// width, once a narrow column leaves no other choice.
    private var pinHeight: CGFloat {
        min(SideBar.square, pinWidth)
    }

    /// The grid itself: fixed-size cells, left-aligned, so a half-empty last
    /// row holds its ground rather than stretching to fill it.
    private var pinned: some View {
        let tabs = pinnedTabs
        let cols = SideBar.pinColumns(tabs.count)
        let width = pinWidth
        let height = pinHeight
        // Measured in the grid's own space, not the square's: a square that
        // has just been moved to a new cell would otherwise report the drag
        // from where it now is, the target would jump back, and the square
        // would shuttle between two cells for as long as the finger stayed.
        let showsIcon = prefs.glyph == .icons
        let editingPin = browser.editingPin
        let activeID = showingNewTab ? nil : browser.activeID
        let talkOnStage = browser.talkOnStage
        return VStack(spacing: 0) { PinGrid(columns: cols, width: width, height: height, spacing: SideBar.pinGap) {
            ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                let held = pinDragging == tab.id
                PinSquare(
                    browser: browser,
                    tab: tab,
                    live: tab.id == activeID && !talkOnStage,
                    editingPin: editingPin == tab.id,
                    showsIcon: showsIcon,
                    pill: pill,
                    width: width,
                    height: height
                )
                .offset(pinOffset(held: held, index: index, columns: cols))
                // Under the hand exactly, as a row is (see the rows below).
                .transaction { if held { $0.animation = nil } }
                .zIndex(held ? 1 : 0)
                .shadow(color: .black.opacity(held ? 0.16 : 0), radius: 10, y: 3)
                .gesture(pinReorder(tab: tab, index: index, columns: cols, width: width, height: height))
            }
        } }
        .coordinateSpace(name: "pins")
    }

    /// The one square actually held stays glued to the fingers; every other
    /// square is already exactly where it belongs, because `browser.move`
    /// put it there — this only cancels out the bit of that same movement
    /// the held square already got for free by changing index underneath
    /// its own drag.
    private func pinOffset(held: Bool, index: Int, columns: Int) -> CGSize {
        guard held else { return .zero }
        let stepX = pinWidth + SideBar.pinGap
        let stepY = pinHeight + SideBar.pinGap
        let from = (row: pinFrom / columns, col: pinFrom % columns)
        let now = (row: index / columns, col: index % columns)
        return CGSize(
            width: pinTravel.width - CGFloat(now.col - from.col) * stepX,
            height: pinTravel.height - CGFloat(now.row - from.row) * stepY
        )
    }

    /// How many cells the drag has moved, in the grid's own row-major order
    /// — a straight line through the array a column-major offset would get
    /// wrong the moment it crossed a row. Row and column travel each measure
    /// themselves against that axis's own step now that a cell's width and
    /// height aren't the same number.
    private func pinDelta(columns: Int, stepX: CGFloat, stepY: CGFloat) -> Int {
        let col = Int((pinTravel.width / stepX).rounded())
        let row = Int((pinTravel.height / stepY).rounded())
        return row * columns + col
    }

    private func pinTarget(from: Int, moved: Int) -> Int {
        min(max(0, from + moved), max(0, pinnedTabs.count - 1))
    }

    /// Pick a square up and the others make way — across a row, and down
    /// into the next, exactly as far as the fingers actually moved.
    private func pinReorder(tab: Tab, index: Int, columns: Int, width: CGFloat, height: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named("pins"))
            .onChanged { value in
                if pinDragging != tab.id {
                    pinDragging = tab.id
                    pinFrom = index
                }
                pinTravel = value.translation
                let stepX = width + SideBar.pinGap
                let stepY = height + SideBar.pinGap
                let target = pinTarget(from: pinFrom, moved: pinDelta(columns: columns, stepX: stepX, stepY: stepY))
                if target != index {
                    withAnimation(Motion.settle) {
                        browser.move(tab, to: target)
                    }
                }
            }
            .onEnded { _ in
                withAnimation(Motion.settle) {
                    pinDragging = nil
                    pinTravel = .zero
                }
            }
    }

    // MARK: - the rows

    private func loose(
        tabs: [Tab],
        pinnedCount: Int,
        agentCount: Int,
        activeID: Tab.ID?,
        talkOnStage: Bool,
        editingTab: Tab.ID?,
        splitPair: (left: Tab.ID, right: Tab.ID)?,
        showsIcon: Bool,
        showsReading: Bool,
        consultingAgent: Bool,
        refusals: Int
    ) -> some View {
        let step = SideBar.row + SideBar.gap
        let tops = pairTops(in: tabs)
        return VStack(spacing: SideBar.gap) {
            ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                let isLive = tab.id == activeID && (!talkOnStage || tab.isChat)
                let isEditing = editingTab == tab.id
                let inSplit = splitPair.map { $0.left == tab.id || $0.right == tab.id } ?? false
                SideRow(
                    browser: browser,
                    tab: tab,
                    live: isLive,
                    editing: isEditing,
                    inSplit: inSplit,
                    showsIcon: showsIcon,
                    showsReading: showsReading,
                    consultingAgent: consultingAgent,
                    refusals: isEditing ? refusals : 0,
                    pill: pill,
                    close: { browser.close(tab) }
                )
                // A pair side by side (Split.swift), held in one frame: drawn
                // behind the upper of the two, reaching over the lower.
                .background(alignment: .top) {
                    if tops.contains(tab.id) {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(Palette.ink.opacity(0.035))
                            .overlay(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .strokeBorder(Palette.ink.opacity(0.10), lineWidth: 1)
                            )
                            .padding(-3)
                            .frame(height: SideBar.row * 2 + SideBar.gap)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                    }
                }
                .modifier(Carried(
                    index: index, count: tabs.count, step: step, vertical: true, space: "rows",
                    outside: { point in
                        guard !tab.isChat else { return false }
                        let at = CGPoint(x: point.x + rowsOrigin.x, y: point.y + rowsOrigin.y)
                        let out = at.x > prefs.sideWidth + 16
                        browser.dragOut(tab, at: out ? at : nil)
                        return out
                    },
                    land: { browser.dropOut(tab) },
                    rowFrames: rowFrames,
                    draggingTab: tab,
                    browserID: ObjectIdentifier(browser),
                    onMerge: { targetID, onLeft in
                        guard let target = browser.tabs.first(where: { $0.id == targetID }),
                              !target.isBlank, !target.isChat, !tab.isChat
                        else { return }
                        if browser.activeID != target.id { browser.select(target) }
                        browser.open(tab, on: onLeft ? .left : .right)
                    }
                ) {
                    browser.move(tab, to: $0 + pinnedCount + agentCount)
                })
            }
        }
    }

    /// The upper row of each pair that sits together in the list — one, as
    /// there's one pair at a time.
    private func pairTops(in loose: [Tab]) -> Set<Tab.ID> {
        guard let split = browser.split else { return [] }
        let ids = loose.map(\.id)
        guard let l = ids.firstIndex(of: split.left), let r = ids.firstIndex(of: split.right),
              abs(l - r) == 1 else { return [] }
        return [ids[min(l, r)]]
    }

    /// Dedicated collapsible Agent tab group: separates tabs opened by the
    /// agentic browser from your personal Today tabs, with a subtle accent rail
    /// and one-click Clear.
    private var agentGroupSection: some View {
        let grouped = agentTabs
        let collapsed = browser.agentGroupCollapsed
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5) {
                Button {
                    withAnimation(Motion.quick) { browser.agentGroupCollapsed.toggle() }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(Palette.accent.opacity(0.82))
                            .frame(width: 9)
                        Image(systemName: "sparkles")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Palette.accent)
                        Text("Agent")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Palette.accent.opacity(0.92))
                            .lineLimit(1)
                        Text("\(grouped.count)")
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(Palette.accent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Palette.accent.opacity(0.12)))
                    }
                    .padding(.leading, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .chromeTooltip(collapsed ? "Expand Agent Tab Group" : "Collapse Agent Tab Group", edge: .trailing)

                Rectangle()
                    .fill(Palette.accent.opacity(0.22))
                    .frame(height: 0.75)
                    .frame(maxWidth: .infinity)

                if agentHeaderHover {
                    Button { browser.clearAgentTabs() } label: {
                        Text("Clear")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(agentClearHover ? Palette.ink.opacity(0.88) : Palette.muted)
                            .padding(.horizontal, 7)
                            .frame(height: 19)
                            .background(
                                Capsule()
                                    .fill(Palette.ink.opacity(agentClearHover ? 0.09 : 0.048))
                            )
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .onHover { agentClearHover = $0 }
                    .chromeTooltip("Close All Tabs in Agent Group", edge: .trailing)
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }
            }
            .padding(.trailing, 4)
            .frame(height: SideBar.todayHeight)
            .contentShape(Rectangle())
            .onHover { agentHeaderHover = $0 }
            .padding(.bottom, 4)
            .animation(Motion.quick, value: agentHeaderHover)
            .animation(Motion.quick, value: agentClearHover)

            if !collapsed {
                HStack(spacing: 0) {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(Palette.accent.opacity(0.42))
                        .frame(width: 2)
                        .padding(.leading, 6)
                        .padding(.trailing, 5)
                        .padding(.vertical, 3)

                    VStack(spacing: SideBar.gap) {
                        let step = SideBar.row + SideBar.gap
                        let activeID = showingNewTab ? nil : browser.activeID
                        let talkOnStage = browser.talkOnStage
                        let editingTab = browser.editingTab
                        let splitPair = browser.shownSplit.map { ($0.left.id, $0.right.id) }
                        let showsIcon = prefs.glyph == .icons
                        let showsReading = prefs.showsReading
                        let consultingAgent = browser.consulting && prefs.usesAgent
                        let refusals = browser.refusals
                        let pinnedCount = browser.pinnedCount
                        ForEach(Array(grouped.enumerated()), id: \.element.id) { index, tab in
                            let isLive = tab.id == activeID && (!talkOnStage || tab.isChat)
                            let isEditing = editingTab == tab.id
                            let inSplit = splitPair.map { $0.0 == tab.id || $0.1 == tab.id } ?? false
                            SideRow(
                                browser: browser,
                                tab: tab,
                                live: isLive,
                                editing: isEditing,
                                inSplit: inSplit,
                                showsIcon: showsIcon,
                                showsReading: showsReading,
                                consultingAgent: consultingAgent,
                                refusals: isEditing ? refusals : 0,
                                pill: pill,
                                close: { browser.close(tab) }
                            )
                            .modifier(Carried(
                                index: index, count: grouped.count, step: step, vertical: true, space: "agentRows",
                                outside: { point in
                                    guard !tab.isChat else { return false }
                                    let at = CGPoint(x: point.x + agentRowsOrigin.x, y: point.y + agentRowsOrigin.y)
                                    let out = at.x > prefs.sideWidth + 16
                                    browser.dragOut(tab, at: out ? at : nil)
                                    return out
                                },
                                land: { browser.dropOut(tab) }
                            ) {
                                browser.move(tab, to: $0 + pinnedCount)
                            })
                        }
                    }
                    .coordinateSpace(name: "agentRows")
                    .background {
                        GeometryReader { geo in
                            Color.clear
                                .onAppear { agentRowsOrigin = geo.frame(in: .global).origin }
                                .onChange(of: geo.frame(in: .global).origin) { _, new in agentRowsOrigin = new }
                        }
                    }
                }
                .padding(.bottom, 8)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(Motion.quick, value: collapsed)
    }

    /// The loose tabs and the Arc-style "+ New Tab" row, which scroll as one.
    private var rows: some View {
        let agentList = agentTabs
        let looseList = looseTabs
        let pinnedCount = browser.pinnedCount
        let activeID = showingNewTab ? nil : browser.activeID
        let talkOnStage = browser.talkOnStage
        let editingTab = browser.editingTab
        let splitPair = browser.shownSplit.map { (left: $0.left.id, right: $0.right.id) }
        let showsIcon = prefs.glyph == .icons
        let showsReading = prefs.showsReading
        let consultingAgent = browser.consulting && prefs.usesAgent
        let refusals = browser.refusals
        let step = SideBar.row + SideBar.gap
        let rowWidth = max(0, prefs.sideWidth - 20)
        rowFrames.resolver = { [weak browser] in
            Self.computeRowRects(browser: browser, width: rowWidth)
        }

        return VStack(alignment: .leading, spacing: 0) {
            if !agentList.isEmpty {
                agentGroupSection
            }
            ForEach(browser.tabGroups) { group in
                let members = browser.tabs(inGroup: group.id)
                if !members.isEmpty {
                    let indexByID = Dictionary(uniqueKeysWithValues: members.enumerated().map { ($0.element.id, $0.offset) })
                    UserGroupSection(browser: browser, group: group, members: members) { tab in
                        let isLive = tab.id == activeID && (!talkOnStage || tab.isChat)
                        let isEditing = editingTab == tab.id
                        let inSplit = splitPair.map { $0.left == tab.id || $0.right == tab.id } ?? false
                        let groupIndex = indexByID[tab.id] ?? 0
                        SideRow(
                            browser: browser,
                            tab: tab,
                            live: isLive,
                            editing: isEditing,
                            inSplit: inSplit,
                            showsIcon: showsIcon,
                            showsReading: showsReading,
                            consultingAgent: consultingAgent,
                            refusals: isEditing ? refusals : 0,
                            pill: pill,
                            close: { browser.close(tab) }
                        )
                        .modifier(Carried(
                            index: groupIndex,
                            count: members.count,
                            step: step,
                            vertical: true,
                            space: "rows",
                            outside: { point in
                                guard !tab.isChat else { return false }
                                let at = CGPoint(x: point.x + rowsOrigin.x, y: point.y + rowsOrigin.y)
                                let out = at.x > prefs.sideWidth + 16
                                browser.dragOut(tab, at: out ? at : nil)
                                return out
                            },
                            land: { browser.dropOut(tab) },
                            rowFrames: rowFrames,
                            draggingTab: tab,
                            browserID: ObjectIdentifier(browser),
                            onMerge: { targetID, onLeft in
                                guard let target = browser.tabs.first(where: { $0.id == targetID }),
                                      !target.isBlank, !target.isChat, !tab.isChat
                                else { return }
                                if browser.activeID != target.id { browser.select(target) }
                                browser.open(tab, on: onLeft ? .left : .right)
                            }
                        ) { targetGroupIndex in
                            guard members.indices.contains(targetGroupIndex) else { return }
                            let targetTab = members[targetGroupIndex]
                            if let realIndex = browser.tabs.firstIndex(where: { $0.id == targetTab.id }) {
                                browser.move(tab, to: realIndex)
                            }
                        })
                    }
                }
            }
            today(loose: !looseList.isEmpty)
            NewTabRow(browser: browser, shortcut: shortcuts.key(for: .newTab)?.display, pending: showingNewTab)
                .id("pending-tab")
                .padding(.bottom, SideBar.gap)
            loose(
                tabs: looseList,
                pinnedCount: pinnedCount,
                agentCount: agentList.count,
                activeID: activeID,
                talkOnStage: talkOnStage,
                editingTab: editingTab,
                splitPair: splitPair,
                showsIcon: showsIcon,
                showsReading: showsReading,
                consultingAgent: consultingAgent,
                refusals: refusals
            )
        }
        .coordinateSpace(name: "rows")
        // Single origin probe for all draggable rows in `"rows"`; individual row
        // frames are computed mathematically on demand during a drag.
        .background {
            GeometryReader { geo in
                Color.clear
                    .onAppear { rowsOrigin = geo.frame(in: .global).origin }
                    .onChange(of: geo.frame(in: .global).origin) { _, new in rowsOrigin = new }
            }
        }
    }

    /// Computes exact `"rows"` coordinate-space hit boxes for uncollapsed tabs on demand
    /// during drag-to-split so idle sidebar rows allocate zero `GeometryReader`s.
    private static func computeRowRects(browser: Browser?, width: CGFloat) -> [Tab.ID: CGRect] {
        guard let browser, width > 0 else { return [:] }
        var rects: [Tab.ID: CGRect] = [:]
        let step = SideBar.row + SideBar.gap
        var y: CGFloat = 0

        let agentList = browser.agentTabs
        if !agentList.isEmpty {
            y += SideBar.todayHeight + 4
            if !browser.agentGroupCollapsed {
                y += CGFloat(agentList.count) * SideBar.row + CGFloat(max(0, agentList.count - 1)) * SideBar.gap + 8
            }
        }

        for group in browser.tabGroups {
            let members = browser.tabs(inGroup: group.id)
            guard !members.isEmpty else { continue }
            y += 26
            if !group.collapsed {
                let insetWidth = max(0, width - 8)
                for (i, tab) in members.enumerated() where !tab.isChat {
                    rects[tab.id] = CGRect(x: 8, y: y + CGFloat(i) * step, width: insetWidth, height: SideBar.row)
                }
                y += CGFloat(members.count) * SideBar.row + CGFloat(max(0, members.count - 1)) * SideBar.gap + 6
            }
        }

        y += (SideBar.todayHeight + 4) + step

        for (i, tab) in visibleLooseTabs(browser).enumerated() where !tab.isChat {
            rects[tab.id] = CGRect(x: 0, y: y + CGFloat(i) * step, width: width, height: SideBar.row)
        }
        return rects
    }

    /// The foot's door and its margin beneath.
    private static let footHeight: CGFloat = 26 + 10

    private static let todayHeight: CGFloat = 24

    /// Arc-style section divider above today's tabs: subtle hairline with
    /// space name (or "Today") and a hover-only Clear capsule.
    private func today(loose: Bool) -> some View {
        let label: String = {
            if prefs.usesSpaces, let space = browser.spaces.first(where: { $0.id == browser.spaceID }), !space.name.isEmpty {
                return space.name
            }
            return "Today"
        }()
        return HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Palette.ink.opacity(0.64))
                .lineLimit(1)
                .padding(.leading, 10)
            Rectangle()
                .fill(seam)
                .frame(height: 0.75)
                .frame(maxWidth: .infinity)
            if loose && headerHover {
                Button { browser.clearLoose() } label: {
                    Text("Clear")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(clearHover ? Palette.ink.opacity(0.88) : Palette.muted)
                        .padding(.horizontal, 7)
                        .frame(height: 19)
                        .background(
                            Capsule()
                                .fill(Palette.ink.opacity(clearHover ? 0.09 : 0.048))
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .onHover { clearHover = $0 }
                .chromeTooltip("Close Tabs That Aren't Pinned", edge: .trailing)
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }
        }
        .padding(.trailing, 4)
        .frame(height: SideBar.todayHeight)
        .contentShape(Rectangle())
        .onHover { headerHover = $0 }
        .padding(.bottom, 4)
        .animation(Motion.quick, value: loose)
        .animation(Motion.quick, value: headerHover)
        .animation(Motion.quick, value: clearHover)
    }

    /// Quiet utility row anchored at the bottom of the sidebar.
    private var foot: some View {
        HStack(spacing: 2) {
            if browser.prefs.usesSpaces { SpaceDot(browser: browser) }
            ExtensionSlot(edge: .trailing)
            Door(icon: "bookmark", on: browser.bookmarksOpen || browser.bookmarking, help: "Bookmarks   ⌥⌘B", tooltipEdge: .top) { browser.bookmarksOpen.toggle() }
                .popover(isPresented: $browser.bookmarksOpen, arrowEdge: .trailing) {
                    BookmarksDropdown(browser: browser, bookmarks: browser.bookmarks)
                }
            Door(icon: "clock", on: browser.recalling, help: "History   ⌘Y", tooltipEdge: .top) { browser.recalling = true }
            if browser.activeDownloadCount > 0 || !browser.loot.kept.isEmpty {
                ZStack(alignment: .topTrailing) {
                    Door(
                        icon: "arrow.down.circle",
                        on: browser.hoarding,
                        help: browser.activeDownloadCount > 0
                            ? "Downloading (\(browser.activeDownloadCount))   ⇧⌘J"
                            : "Downloads   ⇧⌘J",
                        tooltipEdge: .top,
                        tooltipPace: browser.activeDownloadCount > 0 ? .status : .standard
                    ) { browser.hoarding = true }
                    if browser.activeDownloadCount > 0 {
                        PulseDot(color: Palette.accent, size: 4.5, active: true)
                            .offset(x: -1, y: 1)
                            .allowsHitTesting(false)
                    }
                }
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
            Spacer(minLength: 0)
            Door(icon: "gearshape", on: browser.tuning, help: "Settings   ⌘,", tooltipEdge: .top) { browser.tuning = true }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
        .animation(Motion.quick, value: browser.activeDownloadCount)
    }

}

/// The pinned squares' grid, every cell laid out at once. A lazy grid makes
/// its cells only once the column is on screen, where the column's slide
/// can't take them along: folded with ⌘S and brought back, the squares stood
/// in place while the column came in beneath them. A dozen squares need no
/// laziness.
private struct PinGrid: Layout {
    let columns: Int
    let width: CGFloat
    let height: CGFloat
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = (subviews.count + columns - 1) / columns
        return CGSize(
            width: CGFloat(columns) * width + CGFloat(max(0, columns - 1)) * spacing,
            height: CGFloat(rows) * height + CGFloat(max(0, rows - 1)) * spacing
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (index, subview) in subviews.enumerated() {
            subview.place(
                at: CGPoint(
                    x: bounds.minX + CGFloat(index % columns) * (width + spacing),
                    y: bounds.minY + CGFloat(index / columns) * (height + spacing)
                ),
                proposal: ProposedViewSize(width: width, height: height)
            )
        }
    }
}

/// A pinned tab as a cell in the block at the top of the column — as wide as
/// its row asks for, but never taller than the classic square, so a row with
/// room to spare turns into a wide, short button rather than a bigger icon.
private struct PinSquare: View {
    let browser: Browser
    @ObservedObject var tab: Tab
    let live: Bool
    let editingPin: Bool
    let showsIcon: Bool
    let pill: Namespace.ID
    var width: CGFloat = 34
    var height: CGFloat = 34

    @State private var hovering = false

    /// Everything drawn inside scales off the shorter edge — the one that
    /// stays put — so the glyph sits at its usual size, centred, rather than
    /// stretching to chase the width.
    private var scale: CGFloat { min(width, height) }

    var body: some View {
        Group {
            if editingPin {
                PinField(browser: browser, tab: tab)
            } else {
                Mark.pin(tab, browser: browser, showsIcon: showsIcon, live: live, size: scale * 16 / 34)
            }
        }
        .frame(width: scale * 16 / 34, height: scale * 16 / 34)
        .frame(width: width, height: height)
        .background {
            if live {
                Raised(corner: scale * 9 / 34)
                    .matchedGeometryEffect(id: "live", in: pill)
            } else {
                // The ink, thinly, rather than a grey of its own: on glass a
                // solid grey is a patch; this is a shade of whatever's behind.
                RoundedRectangle(cornerRadius: scale * 9 / 34, style: .continuous)
                    .fill(Palette.ink.opacity(hovering ? 0.095 : 0.055))
                    .overlay(
                        RoundedRectangle(cornerRadius: scale * 9 / 34, style: .continuous)
                            .strokeBorder(Palette.ink.opacity(hovering ? 0.11 : 0.06), lineWidth: 0.5)
                    )
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: scale * 9 / 34, style: .continuous))
        .modifier(OneClick(double: live) {
            if live { browser.editLetter(tab) } else { browser.select(tab) }
        })
        // Put down, like ⌘W: close() is what knows a pin isn't removed.
        .overlay { MiddleClick { browser.close(tab) } }
        .onHover { hovering = $0 }
        .contextMenu { TabMenu(browser: browser, tab: tab, close: { browser.close(tab) }) }
        .help(tab.asleep ? "\(tab.label) — Sleeping" : tab.label)
        .animation(Motion.quick, value: hovering)
        .transition(.scale(scale: 0.8).combined(with: .opacity))
    }
}

/// Arc-style "+ New Tab" action row tucked cleanly at the top of Today's tabs.
private struct NewTabRow: View {
    let browser: Browser
    let shortcut: String?
    let pending: Bool
    @State private var hovering = false

    var body: some View {
        Button { browser.newTab() } label: {
            HStack(spacing: 9) {
                Image(systemName: pending ? "magnifyingglass" : "plus")
                    .font(.system(size: 12, weight: .medium))
                    .frame(width: 16, height: 16)
                Text("New Tab")
                    .font(.system(size: 13))
                    .lineLimit(1)
                    .fixedSize()
                Spacer(minLength: 4)
                if pending {
                    Color.clear.frame(width: 20, height: 20)
                } else if let shortcut {
                    ViewThatFits(in: .horizontal) {
                        Text(shortcut)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Palette.ink.opacity(0.64))
                            .fixedSize()
                        Color.clear.frame(width: 0, height: 0)
                    }
                    .accessibilityHidden(true)
                }
            }
            .foregroundStyle(Palette.ink.opacity(hovering ? 1 : 0.74))
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: SideBar.row)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(pending ? Palette.wash : Palette.ink.opacity(hovering ? 0.055 : 0))
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel("New Tab")
        .accessibilityAddTraits(pending ? .isSelected : [])
        .overlay(alignment: .trailing) {
            if pending {
                Button { browser.dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .medium))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close new tab")
                .padding(.trailing, 6)
            }
        }
        .chromeTooltip("New Tab" + (shortcut.map { "   \($0)" } ?? ""), edge: .trailing)
        .animation(Motion.quick, value: hovering)
    }
}

/// One tab, as a line in the column.
private struct SideRow: View {
    let browser: Browser
    @ObservedObject var tab: Tab
    let live: Bool
    let editing: Bool
    let inSplit: Bool
    let showsIcon: Bool
    let showsReading: Bool
    let consultingAgent: Bool
    let refusals: Int
    let pill: Namespace.ID
    let close: () -> Void

    @State private var hovering = false
    @State private var shake: CGFloat = 0
    @State private var activity = ChatActivity.idle

    /// The ring or the speaker, which stay for as long as the page loads or
    /// plays (or is muted) and so keep a place of their own at the end of the
    /// row. The cross is only there under the pointer, and takes none.
    private var status: Bool { !editing && (tab.loading || speaker || activity != .idle) }
    /// The speaker, which can be pressed, and so steps in beside the cross
    /// under the pointer rather than hiding beneath it as the ring does.
    private var speaker: Bool { !tab.loading && (tab.noisy || tab.muted) }

    var body: some View {
        let showBadge = live && !tab.isChat && !tab.isBlank && consultingAgent && !status
        let fadeTrailing = (hovering || showBadge) && !editing && !status

        HStack(spacing: 9) {
            if editing {
                TabAddressField(browser: browser)
                    .frame(height: 16)
            } else {
                if showsIcon || tab.isChat {
                    Mark.site(tab, browser: browser, size: 16)
                }
                if tab.bench {
                    // A script's tab, not yours.
                    Image(systemName: "flask")
                        .font(.system(size: 9))
                        .foregroundStyle(colour.opacity(0.7))
                }
                if inSplit {
                    // One of a pair side by side (Split.swift).
                    Image(systemName: "rectangle.split.2x1")
                        .font(.system(size: 9.5))
                        .foregroundStyle(colour.opacity(0.7))
                }
                if tab.shy {
                    Image(systemName: "eye.slash")
                        .font(.system(size: 9))
                        .foregroundStyle(colour.opacity(0.7))
                }
                Text(tab.label)
                    .font(.system(size: 13, weight: live ? .medium : .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(colour)
                    .accessibilityValue(activity.label)
                    .accessibilityAddTraits(live ? [.isButton, .isSelected] : .isButton)
                    .accessibilityAction { browser.select(tab) }
                    .accessibilityAction(named: "Close Tab", close)
            }

            if status {
                Spacer(minLength: 2)

                ZStack {
                    if tab.loading {
                        Ring().transition(.opacity)
                    } else if !speaker {
                        activity.transition(.opacity)
                    } else {
                        Speaker(tab: tab).transition(.opacity)
                    }
                }
                .frame(width: 15, height: 15)
                // The cross takes this place while the pointer is here; the
                // speaker moves one place in, clear of the cross's reach.
                .opacity(hovering && !speaker ? 0 : 1)
                .padding(.trailing, hovering && speaker ? 23 : 0)
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, status ? 7 : 10)
        .frame(height: SideBar.row)
        .frame(maxWidth: .infinity, alignment: .leading)
        // Fade the trailing edge only on the row being hovered or showing the
        // agent mark so idle rows pay zero offscreen mask compositing passes.
        .modifier(TrailingFadeMask(active: fadeTrailing))
        .overlay(alignment: .trailing) {
            if !editing {
                ZStack {
                    if hovering {
                        Image(systemName: "xmark")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(Palette.muted)
                            .frame(width: 15, height: 15)
                            .background(Palette.ink.opacity(0.07), in: Circle())
                            .transition(.opacity)
                    } else if showBadge {
                        AgentTabBadge(agent: browser.agent)
                            .transition(.opacity)
                    }
                }
                .frame(width: 15, height: 15)
                .overlay {
                    Color.clear
                        .frame(width: 30, height: SideBar.row)
                        .contentShape(Rectangle())
                        .onTapGesture { if hovering { close() } }
                }
                .padding(.trailing, 7)
            }
        }
        .animation(Motion.quick, value: tab.loading)
        .animation(Motion.quick, value: activity)
        .animation(Motion.quick, value: speaker)
        .tabActivity(tab, browser: browser, into: $activity)
        .background { ground }
        .overlay {
            if tab.pin == nil, !tab.isChat {
                MergeHint(browser: browser, tab: tab)
            }
        }
        .modifier(Shake(travel: shake))
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .modifier(OneClick(double: false) {
            if live && tab.isChat { browser.focusAgent() }
            else if live { browser.beginTabEdit(tab) }
            else { browser.select(tab) }
        })
        .overlay { MiddleClick(act: close) }
        .onHover { hovering = $0 }
        .contextMenu { TabMenu(browser: browser, tab: tab, close: close) }
        .help(rowHelp)
        .animation(Motion.quick, value: hovering)
        .animation(Motion.glide, value: editing)
        .onChange(of: refusals) { _, _ in
            guard editing else { return }
            shake = 0
            withAnimation(.easeOut(duration: 0.5)) { shake = 1 }
        }
        .transition(.scale(scale: 0.94, anchor: .leading).combined(with: .opacity))
    }

    @ViewBuilder
    private var ground: some View {
        if live {
            ZStack(alignment: .leading) {
                Raised(corner: 9)
                if showsReading && !tab.isChat {
                    GeometryReader { geo in
                        ReadingFill(meter: tab.meter, width: geo.size.width)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
            }
            .matchedGeometryEffect(id: "live", in: pill)
        } else if paired {
            // On screen beside the tab in front: raised less, but raised.
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Palette.ink.opacity(hovering ? 0.09 : 0.065))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Palette.ink.opacity(0.06), lineWidth: 0.75)
                )
        } else if hovering {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Palette.ink.opacity(0.05))
        }
    }

    /// The other half of the pair on screen.
    private var paired: Bool { !live && inSplit }

    private var rowHelp: String {
        let host = tab.address.map { Address.pretty($0) }
        let base = (host != nil && !tab.title.isEmpty && host != tab.label) ? "\(tab.label) — \(host!)" : tab.label
        if activity != .idle { return "\(base) — \(activity.label)" }
        return tab.asleep ? "\(base) (Sleeping)" : base
    }

    /// Every title in ink, as a list you read rather than a list of
    /// what's switched off; the one you're on is only a shade stronger.
    private var colour: Color {
        if live || hovering || paired { return Palette.ink }
        return Palette.ink.opacity(tab.asleep ? 0.62 : 0.78)
    }
}

private struct TrailingFadeMask: ViewModifier {
    let active: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if active {
            content.mask {
                HStack(spacing: 0) {
                    Rectangle()
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 16)
                    Color.clear.frame(width: 26)
                }
            }
        } else {
            content
        }
    }
}

/// A row that is an action rather than a page. Quiet until the pointer is on it.
struct Quiet: View {
    let icon: String
    let title: String
    var height: CGFloat = 28
    let act: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: act) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .medium))
                    .frame(width: 15)
                Text(title)
                    .font(.system(size: 12.5))
                Spacer(minLength: 0)
            }
            .foregroundStyle(hovering ? Palette.ink.opacity(0.7) : Palette.faint)
            .padding(.leading, 10)
            .frame(height: height)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(hovering ? Palette.hover : .clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Motion.quick, value: hovering)
    }
}

/// The speaker at the end of a tab that plays sound, or that was muted and
/// so says it is: a press mutes the tab or lets it be heard again. Drawn as
/// it was before it could be pressed, with the cross's faint disc behind
/// it only while the pointer is on it.
struct Speaker: View {
    @ObservedObject var tab: Tab

    @State private var hovering = false

    var body: some View {
        Button(action: tab.toggleMute) {
            Image(systemName: tab.muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 8))
                .foregroundStyle(Palette.muted)
                .frame(width: 15, height: 15)
                .background(Palette.ink.opacity(hovering ? 0.07 : 0), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(tab.muted ? "Unmute Tab" : "Mute Tab")
        .animation(Motion.quick, value: hovering)
    }
}

/// Quiet Dia-style mark on the active tab row when `graff` is open and linked
/// to the current page. Isolated in its own view so agent state updates only
/// re-evaluate this badge rather than re-rendering the entire tab row.
private struct AgentTabBadge: View {
    @ObservedObject var agent: Agent

    var body: some View {
        if agent.withPage {
            GraffMark(
                size: 11.5,
                color: agent.phase == .working ? Palette.accent : Palette.muted.opacity(0.68)
            )
            .chromeTooltip(
                agent.phase == .working ? "graff is working with this tab" : "Connected to graff",
                edge: .trailing,
                pace: .status
            )
            .animation(Motion.quick, value: agent.phase == .working)
        }
    }
}

/// A small square holding one symbol. Lit when what it opens is open.
struct Door: View {
    let icon: String
    var on = false
    var help = ""
    var tooltipEdge: TooltipEdge = .bottom
    var tooltipPace: TooltipPace = .standard
    let act: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: act) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(on ? Palette.ink : (hovering ? Palette.ink.opacity(0.82) : Palette.muted.opacity(0.84)))
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                        .fill(on ? Palette.wash : (hovering ? Palette.hover : .clear))
                )
                .contentShape(RoundedRectangle(cornerRadius: 7.5, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .chromeTooltip(help, edge: tooltipEdge, pace: tooltipPace)
        .animation(Motion.quick, value: hovering)
        .animation(Motion.quick, value: on)
    }
}
