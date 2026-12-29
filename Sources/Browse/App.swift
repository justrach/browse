import SwiftUI
import AppKit
#if canImport(Translation)
import Translation
#endif

// A window, a row of titles, and a field. Typing an address gets you a page;
// there is nothing else to learn and nothing else to press.

@main
struct BrowseApp: App {
    @StateObject private var browser = Browser()
    @ObservedObject private var shortcuts = ShortcutStore.shared
    @ObservedObject private var icloud = ICloudSync.shared
    /// Links from other apps, and the Dock icon.
    @NSApplicationDelegateAdaptor(Links.self) private var links

    var body: some Scene {
        // Where you left it, at the size you left it. SwiftUI saves a
        // window's frame under its id and puts it back before the window
        // first shows; set by hand once the window was up, it showed at the
        // default size first and then jumped (#202). The id is the name the
        // frame has always been kept under. A test run keeps its own: the
        // name lives in the app's standard defaults, which every copy
        // shares, and a probe resized for a test once changed the size the
        // real window came back at.
        Window("browse", id: Store.world.map { "search (\($0))" } ?? "search") {
            ContentView(browser: browser)
                .frame(minWidth: 640, minHeight: 420)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 780)
        .commands {
            // One window. Tabs are the only kind of "new" there is.
            CommandGroup(replacing: .newItem) {
                Button("New Tab") { browser.newTab() }
                    .shortcut(shortcuts.key(for: .newTab))
                Button("New Chat Tab") { browser.newChatTab() }
                    .shortcut(shortcuts.key(for: .newChatTab))
                    .disabled(!browser.prefs.usesAgent)
                Button("New Private Tab") { browser.newShyTab() }
                    .shortcut(shortcuts.key(for: .newPrivateTab))
                Button("Reopen Closed Tab") { browser.reopen() }
                    .shortcut(shortcuts.key(for: .reopenTab))
                    .disabled(browser.ghosts.isEmpty)
                Divider()
                Button("Open Address…") { browser.edit() }
                    .shortcut(shortcuts.key(for: .openAddress))
                Divider()
                Button("Close Tab") { browser.closeCurrentTab() }
                    .shortcut(shortcuts.key(for: .closeTab))
            }
            CommandGroup(replacing: .printItem) {
                Button("Copy Page as Markdown") { browser.copyPageAsMarkdown() }
                    .disabled(browser.active?.isBlank ?? true)
                Menu("Capture Screenshot") {
                    Button("Copy Visible Screenshot") {
                        browser.captureScreenshot(fullPage: false, copyToClipboard: true)
                    }
                    Button("Save Visible Screenshot…") {
                        browser.captureScreenshot(fullPage: false, copyToClipboard: false)
                    }
                    Button("Save Full-Page Screenshot…") {
                        browser.captureScreenshot(fullPage: true, copyToClipboard: false)
                    }
                }
                .disabled(browser.active?.isBlank ?? true)
                Divider()
                Button("Save Page as PDF…") { browser.savePageAsPDF() }
                    .disabled(browser.active?.isBlank ?? true)
                Button("Share…") { browser.share() }
                    .shortcut(shortcuts.key(for: .share))
                    .disabled(browser.active?.isBlank ?? true)
                Button("Print…") { browser.printPage() }
                    .shortcut(shortcuts.key(for: .printPage))
                    .disabled(browser.active?.isBlank ?? true)
            }
            CommandGroup(after: .pasteboard) {
                Divider()
                Button("Find on Page…") { browser.openFind() }
                    .shortcut(shortcuts.key(for: .findOnPage))
                    .disabled(browser.active?.isBlank ?? true)
                Button("Find Next") { browser.look(forward: true) }
                    .shortcut(shortcuts.key(for: .findNext))
                    .disabled(!browser.finding)
                Button("Find Previous") { browser.look(forward: false) }
                    .shortcut(shortcuts.key(for: .findPrevious))
                    .disabled(!browser.finding)
            }
            CommandGroup(replacing: .toolbar) {
                Toggle("Show Tabs in Sidebar", isOn: Binding(
                    get: { browser.prefs.sidebar },
                    set: { _ in browser.toggleSidebar() }
                ))
                .shortcut(shortcuts.key(for: .toggleSidebarLayout))
                // Folded away, not moved (see Fold.swift) — the column, or the
                // strip across the top.
                Button(browser.prefs.sidebar
                       ? (browser.folded ? "Show Sidebar" : "Hide Sidebar")
                       : (browser.folded ? "Show Tab Bar" : "Hide Tab Bar")) { browser.toggleFold() }
                    .shortcut(shortcuts.key(for: .toggleFold))
                Picker("Tabs Wear", selection: Binding(
                    get: { browser.prefs.glyph },
                    set: { browser.prefs.glyph = $0 }
                )) {
                    ForEach(Glyph.allCases) { glyph in
                        Text(glyph.title).tag(glyph)
                    }
                }
                Divider()
                Button("Reload Page") { browser.reload() }
                    .shortcut(shortcuts.key(for: .reloadPage))
                Button("Reload Page From Origin") { browser.reload(fromOrigin: true) }
                    .shortcut(shortcuts.key(for: .reloadFromOrigin))
                Button("Reading Mode") { browser.toggleReader() }
                    .shortcut(shortcuts.key(for: .readingMode))
                Button("Float Video") { browser.toggleFloat() }
                    .shortcut(shortcuts.key(for: .floatVideo))
                Button(browser.shownSplit != nil ? "Leave Split View" : "Split View") { browser.toggleSplit() }
                    .shortcut(shortcuts.key(for: .toggleSplit))
                    .disabled(browser.active?.isChat != false)
                if browser.shownSplit != nil {
                    Button("Swap Sides") { browser.swapSplit() }
                        .shortcut(shortcuts.key(for: .swapSplit))
                }
                Button("Enter Full Screen") { browser.toggleFullScreen() }
                    .shortcut(shortcuts.key(for: .fullScreen))
                Divider()
                Button(browser.consulting && browser.prefs.usesAgent ? "Hide Agent Sidebar" : "Show Agent Sidebar") { browser.toggleAgent() }
                    .shortcut(shortcuts.key(for: .toggleAgent))
                Button(browser.talkOnStage ? "Move Agent to Sidebar" : "Expand Agent Full Screen") { browser.toggleAgentFull() }
                    .shortcut(shortcuts.key(for: .expandAgent))
                Divider()
                Button("Hide Elements…") { browser.toggleHiding() }
                    .shortcut(shortcuts.key(for: .hideElements))
                Button("Hidden on This Site…") { browser.reviewing.toggle() }
                    .shortcut(shortcuts.key(for: .hiddenOnSite))
                Button("Tidy This Page") { browser.tidy() }
                    .shortcut(shortcuts.key(for: .tidyPage))
                    .disabled(browser.tidying || browser.active?.isBlank != false)
                Button("Fill In This Form with graff") {
                    if let tab = browser.active { browser.talk(about: tab, task: Browser.fillTask) }
                }
                .shortcut(shortcuts.key(for: .fillFormWithAgent))
                .disabled(browser.active?.isBlank != false || browser.active?.isChat == true)
                Divider()
                Button("Zoom In") { browser.zoom(by: 1.1) }
                    .shortcut(shortcuts.key(for: .zoomIn))
                Button("Zoom Out") { browser.zoom(by: 1 / 1.1) }
                    .shortcut(shortcuts.key(for: .zoomOut))
                Button("Actual Size") { browser.resetZoom() }
                    .shortcut(shortcuts.key(for: .actualSize))
                Divider()
                // The Web Inspector, on the keys Chrome and Arc use (see Inspector.swift).
                Button("Web Inspector") { browser.toggleInspector() }
                    .shortcut(shortcuts.key(for: .webInspector))
                Button("JavaScript Console") { browser.showConsole() }
                    .shortcut(shortcuts.key(for: .jsConsole))
                Button("Inspect Element") { browser.inspectElement() }
                    .shortcut(shortcuts.key(for: .inspectElement))
                Button("Dock / Undock Web Inspector") { browser.toggleInspectorDock() }
            }
            CommandMenu("Tabs") {
                Button("Back") { browser.back() }
                    .shortcut(shortcuts.key(for: .back))
                    .disabled(browser.chatSource == nil && browser.active?.canGoBack != true)
                Button("Forward") { browser.forward() }
                    .shortcut(shortcuts.key(for: .forward))
                    .disabled((browser.chatSource ?? browser.active)?.canGoForward != true)
                Divider()
                Button("Next Tab") { browser.step(1) }
                    .shortcut(shortcuts.key(for: .nextTab))
                Button("Previous Tab") { browser.step(-1) }
                    .shortcut(shortcuts.key(for: .previousTab))
                Button("Search Tabs…") { browser.summon() }
                    .shortcut(shortcuts.key(for: .searchTabs))
                Button("Tab Overview") { browser.toggleTabOverview() }
                    .shortcut(shortcuts.key(for: .tabOverview))
                Divider()
                if let tab = browser.active {
                    if tab.pin == nil {
                        Button("Pin Tab") { browser.pin(tab) }
                            .shortcut(shortcuts.key(for: .pinTab))
                            .disabled(tab.isBlank)
                    } else {
                        Button("Change Letter") { browser.editLetter(tab) }
                        Button("Unpin Tab") { browser.unpin(tab) }
                            .shortcut(shortcuts.key(for: .pinTab))
                    }
                }
                Button("Rename Tab") { if let tab = browser.active { browser.beginTabRename(tab) } }
                    .shortcut(shortcuts.key(for: .renameTab))
                    .disabled(browser.active == nil)
                Button("Duplicate Tab") { browser.duplicate() }
                    .shortcut(shortcuts.key(for: .duplicateTab))
                    .disabled(browser.active?.isBlank ?? true)
                Button("Copy Address") { browser.copyAddress() }
                    .shortcut(shortcuts.key(for: .copyAddress))
                    .disabled(browser.active?.isBlank ?? true)
                Button("Copy as Markdown Link") { browser.copyMarkdownLink() }
                    .shortcut(shortcuts.key(for: .copyMarkdownLink))
                    .disabled(browser.active?.isBlank ?? true)
                Button("Paste and Go") { browser.pasteAndGo() }
                    .shortcut(shortcuts.key(for: .pasteAndGo))
                Divider()
                Button("Close Other Tabs") { if let tab = browser.active { browser.closeOthers(but: tab) } }
                    .shortcut(shortcuts.key(for: .closeOtherTabs))
                    .disabled(browser.tabs.count < 2)
                Button("Stop Sound in Tab") { browser.pauseMedia() }
                    .shortcut(shortcuts.key(for: .stopMedia))
            }
            CommandMenu("Bookmarks") {
                Button("Add This Page") { browser.bookmarkCurrent() }
                    .shortcut(shortcuts.key(for: .bookmarkPage))
                    .disabled(browser.active?.isBlank ?? true)
                Button("Show Bookmarks…") { browser.bookmarking = true }
                    .shortcut(shortcuts.key(for: .showBookmarks))
                Toggle("Show Bookmarks Bar", isOn: Binding(
                    get: { browser.prefs.bookmarksBar },
                    set: { on in withAnimation(Motion.glide) { browser.prefs.bookmarksBar = on } }
                ))
                .shortcut(shortcuts.key(for: .toggleBookmarksBar))
                // The bookmarks themselves follow, put in by AppKit (see
                // BookmarkMenu in Bookmarks.swift).
            }
            CommandMenu("History") {
                Section("Recently Visited") {
                    ForEach(browser.recentlyVisited) { trace in
                        Button {
                            browser.open(trace.url, foreground: true)
                        } label: {
                            MenuLine(title: trace.title.isEmpty ? trace.key : trace.title, url: trace.url)
                        }
                    }
                }
                if !browser.ghosts.isEmpty {
                    Section("Recently Closed") {
                        ForEach(browser.ghosts.reversed().prefix(10)) { ghost in
                            Button {
                                browser.reopen(ghost)
                            } label: {
                                if let url = ghost.url { MenuLine(title: ghost.label, url: url) }
                                else { Label(ghost.label, systemImage: "bubble.left") }
                            }
                        }
                    }
                }
                if icloud.on, !icloud.devices.isEmpty {
                    Section("Tabs on Your Other Devices") {
                        ForEach(icloud.devices, id: \.id) { device in
                            Menu(ICloudSync.title(device.tabs)) {
                                ForEach(device.tabs.tabs, id: \.self) { page in
                                    if let url = URL(string: page.url) {
                                        Button {
                                            browser.open(url, foreground: true)
                                        } label: {
                                            MenuLine(
                                                title: page.title.isEmpty ? Address.pretty(url) : page.title,
                                                url: url
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                Divider()
                Button("Show History…") { browser.recalling = true }
                    .shortcut(shortcuts.key(for: .showHistory))
                Button("Downloads…") { browser.hoarding = true }
                    .shortcut(shortcuts.key(for: .showDownloads))
                Divider()
                Button("Clear Browsing Data…") { browser.recallMode = .clearing }
                    .shortcut(shortcuts.key(for: .clearData))
                Button("Clear History") { browser.clearHistory() }
                    .shortcut(shortcuts.key(for: .clearHistory))
            }
            CommandGroup(after: .appSettings) {
                Button("Settings…") { browser.tuning = true }
                    .shortcut(shortcuts.key(for: .settings))
                Button("Check for Updates…") {
                    Updater.shared.snoozedBuild = nil
                    Updater.shared.check { found in
                        if let found {
                            browser.announce("browse \(found.version) is available")
                        } else {
                            browser.announce("You're up to date — browse \(Updater.version)")
                        }
                    }
                }
                Button("Welcome…") { browser.welcoming = true }
                    .shortcut(shortcuts.key(for: .welcome))
                Button("Passwords…") { browser.managing = true }
                    .shortcut(shortcuts.key(for: .passwords))
            }
            CommandGroup(replacing: .help) {
                Button("Keyboard Shortcuts…") { browser.showShortcuts() }
                    .shortcut(shortcuts.key(for: .showShortcuts))
                Button("Send Feedback…") { Links.writeFeedback() }
            }
        }
    }
}

/// A page, as a line in a menu: its icon if one is known, and its name.
private struct MenuLine: View {
    let title: String
    let url: URL

    var body: some View {
        if let host = url.host()?.lowercased(),
           let icon = Favicons.shared.menuIcon(for: host) {
            Label {
                Text(title)
            } icon: {
                Image(nsImage: icon)
            }
        } else {
            Text(title)
        }
    }
}

/// The base a sheet draws on, and the reason a panel is legible over a page
/// that has hidden its own cursor.
///
/// WebKit turns `cursor: none` into an AppKit cursor rect over the whole web
/// view. SwiftUI panels layered on top add no rect of their own, so when the
/// pointer crosses from the page into a sheet the invisible rect still wins,
/// and the sheet reads as empty air. This gives the sheet one arrow-sized
/// rect to win with, frontmost because its NSView sits above the web view
/// (a sheet is drawn by `.overlay { panels }` on `ContentView.body`).
private struct CursorGround: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { CursorGroundView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

private final class CursorGroundView: NSView {
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .arrow)
    }

    // Re-arm the rect each time this view joins a window or changes size, so
    // AppKit notices it even if the pointer has not moved since the sheet
    // appeared. Without this the arrow only shows after a twitch.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.invalidateCursorRects(for: self)
    }

    override func layout() {
        super.layout()
        window?.invalidateCursorRects(for: self)
    }
}

struct ContentView: View {
    @ObservedObject var browser: Browser
    /// Each theme put on (Theme.swift). What the window draws is built again
    /// once for it — the pages and the window's own set-up are kept.
    @ObservedObject private var themes = ThemeClock.shared
    @Environment(\.colorScheme) private var scheme

    @State private var keys: Any?
    @State private var window: NSWindow?
    @State private var resting: RestingLights?
    @State private var tooltipHub = TooltipHub()
    /// Ticket tracking in-flight sidebar / Agent open-close spring slides so
    /// WebKit's single-reflow GPU slide (`beginSlide` / `endSlide`) always
    /// exits balanced even when slides are toggled rapidly.
    @State private var panelSlideTicket = 0
    /// True once `AgentColumn` has been mounted in docked/drawer mode so
    /// subsequent ⌘; toggles animate via a pure GPU offset transform without
    /// destroying and recreating `NanoTextView` and the transcript each time.
    @State private var agentWarm = false
    /// True only when the window is too narrow to dock Agent beside a readable
    /// webpage — stored as a threshold Bool (not raw CGFloat width) so window
    /// resizes never trigger 30× full `ContentView` / `SideBar` re-renders.
    @State private var narrowForAgent = false
    @State private var fitsBlankTab = true
    /// Suppresses `NSWindow.didResizeNotification` threshold flips while
    /// `adjustWindowForAgent` animates the NSWindow frame.
    @State private var animatingWindowForAgent = false
    /// Horizontal window expansion applied when opening the Agent sidebar in
    /// windowed mode so webpages keep their desktop width; restored on close.
    @State private var agentWindowDelta: (width: CGFloat, originX: CGFloat, expandedWidth: CGFloat)?
    /// Pending horizontal window width delta from `adjustWindowForAgent` so
    /// `bracketPanelSlide` pins `WKWebView` to its exact post-slide width once.
    @State private var pendingWindowWidthDelta: CGFloat = 0
    /// Last observed docked agent trailing width so transitions where
    /// `agentTrailing` stays `0` (overlay drawer or full-stage exit) still
    /// consume `pendingWindowWidthDelta` and exit live-resize immediately.
    @State private var lastAgentTrailing: CGFloat = 0
    /// True while a sidebar or Agent slide animation is in flight so
    /// `WindowChromeGlass` keeps full-window backing until the cutout settles.
    @State private var panelSliding = false


    /// The tab strip and docked task share the window's backing. Only the
    /// page, including its navigation controls, sits on a raised surface.
    private var taskFrame: Bool {
        consulting && !browser.agentFull && !browser.prefs.sidebar && !browser.fullScreen
    }

    private var taskToolbar: Bool {
        taskFrame && topTabBarShown && !floatingAgentDrawer && browser.shownSplit == nil && browser.active?.isBlank == false
    }

    private var arcFrame: Bool {
        taskFrame || ((browser.prefs.sidebar || browser.fullScreen) && browser.active?.immersed != true)
    }

    private var windowTint: PageTint? {
        let tint = taskFrame ? browser.prefs.tintedTitleBar : browser.prefs.sideTint
        return tint ? PageTint(browser.activeHue, over: scheme) : nil
    }

    private var topTitleTint: PageTint? {
        guard !arcFrame, browser.prefs.tintedTitleBar, !browser.fullScreen, browser.active?.immersed != true else {
            return nil
        }
        return PageTint(browser.activeHue, over: scheme)
    }

    private var darkCanvas: Bool {
        browser.fullScreen || (windowTint?.dark ?? (scheme == .dark))
    }

    private var backdropCutout: NSEdgeInsets? {
        if panelSliding
            || browser.prefs.isDraggingSideWidth
            || browser.prefs.isDraggingAgentWidth
            || browser.shownSplit != nil
            || (consulting && browser.agentFull)
            || browser.active?.stageModel.showsLiveWeb != true {
            return nil
        }
        return NSEdgeInsets(
            top: chrome.height + ((taskFrame || asideBarShown || fullScreenTopHidden) ? 0 : Split.gap) + Split.corner,
            left: chrome.width + (sidebar ? 0 : Split.gap) + Split.corner,
            bottom: Split.gap + Split.corner,
            right: agentTrailing
                + (browser.sidePanelShown && !browser.sidePanelHeld ? min(browser.prefs.sidePanelWidth, 540) : 0)
                + Split.gap + Split.corner
        )
    }

    @ViewBuilder
    private var windowBackdrop: some View {
        if browser.active?.immersed == true || browser.fullScreen {
            Color.black
        } else if taskFrame && windowTint == nil {
            TaskBackdrop()
        } else if arcFrame {
            ZStack {
                WindowChromeGlass(dark: windowTint?.dark, cutout: backdropCutout)
                if let tint = windowTint {
                    tint.wash
                } else {
                    Palette.ground.opacity(scheme == .dark ? 0.42 : 0.48)
                }
            }
            .animation(Motion.glide, value: windowTint)
        } else if let tint = topTitleTint {
            ZStack(alignment: .top) {
                Palette.ground
                tint.wash
                    .frame(height: band + (barShown ? BookmarksBar.height : 0))
                    .overlay(alignment: .bottom) {
                        Rectangle()
                            .fill(tint.dark ? Color.white.opacity(0.08) : Palette.hairline)
                            .frame(height: 0.75)
                    }
            }
            .animation(Motion.glide, value: tint)
        } else {
            Palette.ground
        }
    }

    /// The window: unified frosted canvas, floating rounded stage card, and
    /// seamless sidebar/top-bar chrome.
    private var window_: some View {
        ZStack(alignment: .topLeading) {
            windowBackdrop

            // One stage, always, bound directly to `chrome` and `agentTrailing`
            // (zero `@State` mirror lag, zero delayed post-slide snap). WebKit
            // stays in async live-resize during every open/close slide and live
            // edge drag so the page card and adjacent sidebar move in 1:1
            // lockstep on every 120 Hz frame with a constant 6pt gutter.
            stage
                .padding(.leading, chrome.width)
                .padding(.trailing, agentTrailing)
                .padding(.top, chrome.height)

            // The column of tabs, in the way that has one. It takes the full
            // height, so the traffic lights sit in its own corner rather than
            // over the page.
            if sidebar {
                SideBar(browser: browser, prefs: browser.prefs, floating: false)
                    .frame(maxHeight: .infinity, alignment: .top)
                    .transition(.move(edge: .leading))
            }

            if topTabBarShown {
                TabBar(browser: browser, navigationInPage: taskToolbar)
                    .environment(\.colorScheme, (taskFrame ? windowTint : topTitleTint).map { $0.dark ? .dark : .light } ?? scheme)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            if embeddedAddressBarShown {
                EmbeddedAddressBar(browser: browser, tint: topTitleTint)
                    .padding(.leading, chrome.width)
                    .padding(.trailing, agentTrailing)
                    .padding(.top, Metrics.strip)
                    .transition(.opacity)
            }

            if asideBarShown {
                AsideBar(browser: browser, sidebarOpen: sidebar, framed: arcFrame, fullScreen: browser.fullScreen)
                    .padding(.leading, chrome.width)
                    .transition(.opacity)
            }

            // The bookmarks bar, under the strip or beside the column's top.
            if barShown {
                BookmarksBar(browser: browser, bookmarks: browser.bookmarks, framed: arcFrame, darkCanvas: darkCanvas)
                    .padding(.leading, chrome.width)
                    .padding(.trailing, agentTrailing)
                    .padding(.top, band)
                    .transition(.opacity)
            }

            // The rounded column docks beside the page or floats over a
            // narrow window as a drawer.
            // Kept warm after first open so repeated ⌘; toggles glide on a pure
            // GPU `.offset` without rebuilding `NanoTextView` or re-laying out
            // the transcript.
            let agentCardVisible = consulting && !browser.agentFull
            ZStack(alignment: .topTrailing) {
                Color.clear.allowsHitTesting(false)
                if (agentWarm || agentCardVisible) && !browser.agentFull && browser.prefs.usesAgent {
                    AgentColumn(
                        browser: browser,
                        agent: browser.agent,
                        prefs: browser.prefs,
                        fullHeight: fullHeightAgent && (!floatingAgentDrawer || stackedAddress),
                        darkCanvas: darkCanvas,
                        overlayDrawer: floatingAgentDrawer && !stackedAddress,
                        stacked: stackedAddress
                    )
                        .id(ObjectIdentifier(browser.agent))
                        .padding(.top, agentTop)
                        .padding(.leading, stackedAddress ? chrome.width : 0)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .offset(x: agentCardVisible ? 0 : browser.prefs.agentWidth)
                        .allowsHitTesting(agentCardVisible)
                        .disabled(!agentCardVisible)
                        .accessibilityHidden(!agentCardVisible)
                        .environment(\.agentColumnVisible, agentCardVisible)
                        .transition(.move(edge: .trailing))
                }
            }
            .clipped()
        }
        .ignoresSafeArea()
        // Measure against the same canvas the field uses. AppKit resize
        // notifications can be skipped during a window animation.
        .onGeometryChange(for: Bool.self) { [reserved = chrome.width + browser.prefs.agentWidth] proxy in
            proxy.size.width - reserved >= OmniboxLayout.minimum
        } action: { fits in
            fitsBlankTab = fits
        }
        .animation(Motion.panelSlide, value: browser.prefs.sidebar)
        .animation(Motion.panelSlide, value: browser.folded)
        .animation(Motion.glide, value: browser.fullScreen)
        .animation(Motion.panelSlide, value: consulting)
        .animation(Motion.panelSlide, value: floatingAgentDrawer)
        .animation(Motion.glide, value: browser.agentFull)
        .animation(Motion.glide, value: browser.active?.immersed)
        .onChange(of: chrome) { old, new in
            // A sidebar drag can cross the stacking threshold without
            // resizing the window. Only the slide animation waits it out.
            updateNarrowThreshold()
            guard !browser.prefs.isDraggingSideWidth else { return }
            let oldGap: CGFloat = (arcFrame && old.width == 0 && browser.shownSplit == nil) ? Split.gap : 0
            let newGap: CGFloat = (arcFrame && new.width == 0 && browser.shownSplit == nil) ? Split.gap : 0
            let deltaWidth = (old.width + oldGap) - (new.width + newGap)
            bracketPanelSlide(deltaWidth: deltaWidth, anchorTrailing: true)
        }
        .onChange(of: consulting) { _, now in
            if now && !browser.agentFull { agentWarm = true }
            if !now { handBack() }
            let winDelta = adjustWindowForAgent(opening: now)
            let nextTrailing = agentTrailing
            if nextTrailing != lastAgentTrailing {
                pendingWindowWidthDelta = winDelta
            } else {
                pendingWindowWidthDelta = 0
                if abs(winDelta) >= 0.5 {
                    bracketPanelSlide(deltaWidth: winDelta, anchorTrailing: false)
                } else {
                    visiblePageViews.forEach { $0.endLiveResize() }
                }
            }
        }
        .onChange(of: agentTrailing) { old, new in
            lastAgentTrailing = new
            guard old != new, !browser.prefs.isDraggingAgentWidth,
                  !browser.prefs.isDraggingSideWidth else { return }
            let winDelta = pendingWindowWidthDelta
            pendingWindowWidthDelta = 0
            bracketPanelSlide(deltaWidth: winDelta + (old - new), anchorTrailing: false)
        }
        .onChange(of: browser.agentFull) { _, full in
            if full {
                agentWarm = false
            } else if consulting {
                agentWarm = true
            }
        }
        .onChange(of: browser.prefs.usesAgent) { _, uses in
            if !uses { agentWarm = false }
        }
        .onChange(of: browser.prefs.agentWidth) { _, _ in updateNarrowThreshold() }
    }

    /// The page, or Codegraff's talk filling the stage — or the page with the
    /// talk in a column beside it, so what it's about stays in view (see
    /// Agent.swift).
    private var stage: some View {
        HStack(spacing: 0) {
            if consulting && browser.agentFull {
                ChatWithSource(browser: browser, framed: arcFrame) {
                    AgentColumn(browser: browser, agent: browser.agent, prefs: browser.prefs,
                                full: true, fullHeight: arcFrame, darkCanvas: darkCanvas)
                        .id(ObjectIdentifier(browser.agent))
                }
                .padding(.leading, arcFrame && !sidebar ? Split.gap : 0)
                .padding(.trailing, arcFrame ? Split.gap : 0)
                .padding(.top, arcFrame && !(taskFrame || asideBarShown || fullScreenTopHidden) ? Split.gap : 0)
                .padding(.bottom, arcFrame ? Split.gap : 0)
                .transition(.opacity.combined(with: .scale(scale: 0.99)))
            } else {
                page
                    // A tab carried out of the sidebar: the half it would
                    // open on (Split.swift).
                    .overlay { SplitDropZone(browser: browser) }
                if browser.sidePanelShown, !browser.sidePanelHeld {
                    SidePanelBeside(
                        browser: browser,
                        prefs: browser.prefs,
                        card: arcFrame,
                        width: min(browser.prefs.sidePanelWidth, 540),
                        darkCanvas: darkCanvas
                    )
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
        }
        .animation(Motion.gentle, value: browser.agentFull)
    }

    @ViewBuilder
    private var page: some View {
        if let pair = browser.shownSplit {
            // Two tabs side by side (Split.swift). StageView lives directly in
            // AppKit; SwiftUI only supplies overlays for Find, links and forms.
            SplitStage(browser: browser, left: pair.left, right: pair.right, inUnifiedCanvas: arcFrame) { tab in
                paneOverlays(tab)
            }
        } else if let tab = browser.active {
            let corner: CGFloat = arcFrame ? Split.corner : 0
            ZStack {
                if arcFrame && !stackedAddress {
                    FramedPageBackdrop(tab: tab, darkCanvas: darkCanvas)
                }
                // StageView rounds its own CALayer natively; avoid SwiftUI
                // .clipShape/.shadow directly on the NSViewRepresentable so
                // AppKit never promotes WKWebView above the Omnibox overlay.
                VStack(spacing: 0) {
                    if taskToolbar {
                        EmbeddedAddressBar(browser: browser, tint: nil, inPage: true)
                            .clipShape(UnevenRoundedRectangle(topLeadingRadius: corner, topTrailingRadius: corner))
                    }
                    pane(tab, corner: corner, belowToolbar: taskToolbar, active: browser.shownSplit == nil)
                }
                if arcFrame && !stackedAddress {
                    RoundedRectangle(cornerRadius: Split.corner, style: .continuous)
                        .strokeBorder(
                            darkCanvas ? Color.white.opacity(0.095) : Color.black.opacity(0.075),
                            lineWidth: 0.75
                        )
                        .allowsHitTesting(false)
                    if consulting && browser.agentLoaded && browser.agent.phase == .working && browser.agent.withPage && !tab.isBlank {
                        PageShimmerRim(
                            corner: Split.corner,
                            dark: darkCanvas,
                            working: true,
                            settling: false
                        )
                    }
                }
            }
            .padding(.leading, arcFrame ? (sidebar ? 0 : Split.gap) : 0)
            .padding(.trailing, arcFrame ? Split.gap : 0)
            .padding(.top, arcFrame && !(taskFrame || asideBarShown || fullScreenTopHidden) ? Split.gap : 0)
            .padding(.bottom, arcFrame ? Split.gap : 0)
        } else {
            Palette.ground
        }
    }

    /// A tab's page, with what goes over the page in front: the link under
    /// the pointer, Find, the offer to fill a form, saved sign-ins.
    private func pane(_ tab: Tab, corner: CGFloat = 0, belowToolbar: Bool = false, active: Bool = true) -> some View {
        Page(tab: tab, corners: .init(radius: corner, belowToolbar: belowToolbar), active: active)
            .overlay { paneOverlays(tab, includePageOverlays: false) }
    }

    @ViewBuilder
    private func paneOverlays(_ tab: Tab, includePageOverlays: Bool = true) -> some View {
        let front = tab.id == browser.activeID
        ZStack {
            if includePageOverlays { PageOverlays(tab: tab) }
            if front, browser.prefs.showsLinks { LinkBubble(status: browser.linkStatus) }
        }
        // With no hovered link the stack can be empty. Anchor controls to the
        // pane, not the zero-sized stack at its centre.
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topTrailing) {
            if front, browser.finding {
                FindBar(browser: browser)
                    .padding(.trailing, floatingAgentDrawer && !includePageOverlays ? browser.prefs.agentWidth : 0)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        // A form on the page: Codegraff offered to fill it in.
        .overlay(alignment: .bottomTrailing) {
            if front { FormPill(browser: browser, tab: tab) }
        }
        .overlay {
            PaneTransientOverlays(
                browser: browser,
                tab: tab,
                front: front,
                onTranslate: nativeTranslateAction
            )
        }
    }

    /// What the column and the strip take from the page right now: animated
    /// as they come and go.
    private var chrome: CGSize {
        CGSize(width: sidebar ? browser.prefs.sideWidth : 0, height: band + (barShown ? BookmarksBar.height : 0))
    }

    /// The bookmarks bar is up: asked for, there are bookmarks, and the tabs
    /// aren't folded away or under a video filling the screen.
    private var barShown: Bool {
        browser.prefs.bookmarksBar && !browser.bookmarks.isEmpty && !browser.folded
            && browser.active?.immersed != true
    }

    /// Visible WKWebView instances currently on stage (single tab or both split panes).
    private var visiblePageViews: [PageView] {
        if let pair = browser.shownSplit {
            return [pair.left.built, pair.right.built].compactMap { $0 }
        }
        return [browser.active?.built].compactMap { $0 }
    }

    /// Bracket an animated sidebar or Agent open/close spring with single-reflow
    /// GPU slide lockstep (`beginSlide(deltaWidth:)` / `endSlide()`): resizes
    /// each visible `WKWebView` ONCE to its exact final target width at `t = 0`
    /// while `StageView`'s rounded mask glides at 120 FPS in 1:1 lockstep with
    /// the sliding panel — eliminating 30× DOM/ResizeObserver reflow storms on
    /// heavy feeds like X/Twitter.
    private func bracketPanelSlide(deltaWidth: CGFloat, anchorTrailing: Bool = false) {
        guard !Motion.reduced else { return }
        panelSliding = true
        panelSlideTicket += 1
        let ticket = panelSlideTicket
        let pageViews = visiblePageViews
        if let pair = browser.shownSplit, let split = browser.split {
            pair.left.built?.beginSlide(deltaWidth: deltaWidth * split.fraction, anchorTrailing: anchorTrailing)
            pair.right.built?.beginSlide(deltaWidth: deltaWidth * (1 - split.fraction), anchorTrailing: anchorTrailing)
        } else {
            pageViews.forEach { $0.beginSlide(deltaWidth: deltaWidth, anchorTrailing: anchorTrailing) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Motion.panelSlideDuration + 0.04) {
            guard ticket == panelSlideTicket else { return }
            panelSliding = false
            guard !browser.prefs.isDraggingAgentWidth,
                  !browser.prefs.isDraggingSideWidth else { return }
            pageViews.forEach { $0.endSlide() }
        }
    }

    /// Everything that rises from the bottom edge to say one thing.
    private var bars: some View {
        VStack(spacing: 8) {
            AnnouncementToast(overlay: browser.overlayState)
            ConnectPill()
            TelegramActivity()
            if let ask = browser.asking {
                captureAsking(ask)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let offer = browser.offering {
                keepAsking(offer)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            StoreOffer(browser: browser)
            if browser.veiling {
                hint("Click anything to hide it   ⌘Z undo   esc done")
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.bottom, 30)
        .animation(Motion.settle, value: browser.veiling)
        .animation(Motion.settle, value: browser.asking)
        .animation(Motion.settle, value: browser.offering)
    }

    /// The address field: raised over a page by ⌘L or ⌘K, and standing on its
    /// own whenever a tab has nowhere to be yet.
    @ViewBuilder
    private var field: some View {
        // The blank tab's field stands in the middle of the stage — where the
        // chat's own field takes its place when the talk fills it — so it
        // stands down there. One raised by ⌘L or ⌘K is still welcome over.
        if !browser.hasModalOverlay, browser.fieldShowing, browser.editing || !(consulting && browser.agentFull) {
            GeometryReader { proxy in
                let panel = browser.sidePanelShown && !browser.sidePanelHeld && !browser.agentFull
                    ? min(browser.prefs.sidePanelWidth, 540) : 0
                let layout = OmniboxLayout(
                    window: proxy.size.width, sidebar: chrome.width,
                    docked: agentTrailing + panel,
                    drawer: floatingAgentDrawer ? browser.prefs.agentWidth : 0,
                    split: otherHalf
                )
                let stacked = stackedAddress
                let over = browser.active?.isBlank == false
                Omnibox(browser: browser, over: over,
                        availableWidth: layout.width, stacked: stacked)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: stacked ? .top : .center)
                    .padding(.top, stacked ? chrome.height + 2 * Split.gap : (over || browser.newTabHomeShowing ? chrome.height : 0))
                    .padding(.leading, layout.leading)
                    .padding(.trailing, layout.trailing)
            }
            .ignoresSafeArea(edges: stackedAddress || browser.newTabHomeShowing || browser.active?.isBlank == false ? .top : [])
            .animation(Motion.panelSlide, value: consulting)
            .transition(.scale(scale: 0.97).combined(with: .opacity))
        }
    }

    /// In a split, the field stands over the half in front — unless `⌘T` /
    /// `+ New Tab` raised the Arc-style Command Bar, which centres cleanly over
    /// the whole stage.
    private var otherHalf: (leading: CGFloat, trailing: CGFloat) {
        guard !browser.openingNewTab, let pair = browser.shownSplit, let split = browser.split else { return (0, 0) }
        let width = browser.stageFrame.width
        let usable = max(1, width - Split.gap * 3)
        let left = Split.gap * 1.5 + usable * min(0.82, max(0.18, split.fraction))
        return pair.left.id == browser.activeID ? (0, width - left) : (left, 0)
    }

    /// The panels. All the same kind of thing, so they are built the same way.
    @ViewBuilder
    private var panels: some View {
        if browser.recalling {
            sheet { HistoryPanel(browser: browser) } close: { browser.recalling = false }
        }
        if browser.hoarding {
            sheet { DownloadsPanel(browser: browser, loot: browser.loot) }
                close: { browser.hoarding = false }
        }
        if browser.tuning {
            sheet { SettingsPanel(browser: browser, prefs: browser.prefs) }
                close: { browser.tuning = false }
        }
        if browser.bookmarking {
            sheet { BookmarksPanel(browser: browser, bookmarks: browser.bookmarks) }
                close: { browser.bookmarking = false }
        }
        if browser.welcoming {
            WelcomePanel(browser: browser, prefs: browser.prefs)
                .ignoresSafeArea()
        }
        if browser.showingShortcuts {
            sheet { ShortcutGuide(browser: browser) }
                close: { browser.showingShortcuts = false }
        }
        if browser.tabCycleVisible {
            ZStack {
                Color.black.opacity(0.08)
                    .ignoresSafeArea()
                    .onTapGesture { browser.cancelTabCycle() }
                TabCycleHUD(
                    tabs: browser.tabCycleOrder,
                    selectedID: browser.tabCycleSelectedID,
                    onSelect: { browser.pickFromTabCycle($0) }
                )
            }
            .transition(.opacity)
        }
        if browser.managing {
            sheet { PasswordsPanel(browser: browser) } close: { browser.managing = false }
        }
        if browser.bringingIn != nil {
            sheet { ImportPanel(browser: browser) } close: { browser.bringingIn = nil }
        }
        if browser.reviewing {
            // No dimming for this one: the whole point is to keep looking at
            // the page while the list offers to put things back on it.
            ZStack(alignment: .topTrailing) {
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { browser.reviewing = false }
                HiddenPanel(browser: browser)
                    .padding(.top, Metrics.strip + 8)
                    .padding(.trailing, 14 + (consulting && !browser.agentFull ? browser.prefs.agentWidth : 0))
                    .transition(.scale(scale: 0.97, anchor: .topTrailing).combined(with: .opacity))
            }
            .ignoresSafeArea()
            .transition(.opacity)
        }
    }

    var body: some View {
        window_
            .id(themes.tick)
            .accessibilityHidden(browser.welcoming || browser.tuning)
            .disabled(browser.welcoming || browser.tuning)
            // The column folded away, and out again at the edge (see Fold.swift).
            .overlay(alignment: .leading) { Fold(browser: browser, prefs: browser.prefs).id(themes.tick) }
            .overlay(alignment: .bottom) { bars.id(themes.tick) }
            .overlay {
                // Over the page only: the column, the strip and the bookmarks
                // bar stay as they are, uncovered and in reach.
                PeekLayer(browser: browser)
                    .padding(.leading, chrome.width)
                    .padding(.trailing, agentTrailing)
                    .padding(.top, chrome.height)
                    // From the window's own top edge, as the page is:
                    // the title bar's band is page too.
                    .ignoresSafeArea()
            }
            .overlay { field.id(themes.tick) }
            .overlay {
                if let mode = browser.tabSwitcher {
                    TabSwitcherLayer(browser: browser, mode: mode)
                        .id(themes.tick)
                }
            }
            .overlay(alignment: .top) {
                if browser.shortcutReminder, !browser.welcoming {
                    ShortcutReminder(
                        show: { browser.showShortcuts() },
                        dismiss: { browser.shortcutReminder = false }
                    )
                    .padding(.top, Metrics.strip + 12)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .overlay {
                panels.id(themes.tick)
                    .animation(Motion.reduced ? nil : .easeOut(duration: 0.11), value: browser.tabCycleVisible)
            }
            .overlay { TooltipOverlay(hub: tooltipHub).id(themes.tick).ignoresSafeArea() }
            .coordinateSpace(name: TooltipSpace.name)
            .environment(tooltipHub)
            // The field comes on its spring, and goes quickly: once Return
            // is pressed the page is on its way, and the field is not what
            // there is to watch.
            .animation(browser.fieldShowing ? Motion.settle : Motion.quick, value: browser.fieldShowing)
            .background {
                ZStack {
                    WindowSetup { window = $0; dress($0) }
                    if let tab = browser.active {
                        Handoff(tab: tab, prefs: browser.prefs, window: window)
                    }
                }
                .onChange(of: browser.activeID) { _, id in
                    if id == nil, let window { Handoff.offer(nil, in: window) }
                }
            }
            .onChange(of: browser.prefs.sidebar) { _, _ in
                DispatchQueue.main.async { measureLights() }
            }
            // Stepping away to another app: macOS draws its own resting
            // buttons, and on a light window they come out nearly white. Ours
            // go on in their place until the app comes back.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                tooltipHub.dismissImmediately()
                measureLights()
                resting?.isHidden = false
                // Only the window you were in, or every window's video would come.
                browser.appLeft()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
                if let window, (note.object as? NSWindow) === window { Browser.front = browser }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willEnterFullScreenNotification)) { note in
                if let window, (note.object as? NSWindow) === window {
                    agentWindowDelta = nil
                    window.backgroundColor = .black
                    withAnimation(Motion.glide) {
                        browser.fullScreen = true
                        browser.topPeeking = false
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { note in
                if let window, (note.object as? NSWindow) === window {
                    window.backgroundColor = .black
                    browser.fullScreen = true
                    updateNarrowThreshold(for: window.frame.width)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResizeNotification)) { note in
                if let window, (note.object as? NSWindow) === window, !animatingWindowForAgent {
                    updateNarrowThreshold(for: window.frame.width)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willExitFullScreenNotification)) { note in
                if let window, (note.object as? NSWindow) === window {
                    window.backgroundColor = Palette.NS.ground
                    withAnimation(Motion.glide) {
                        browser.fullScreen = false
                        browser.topPeeking = false
                    }
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
                if let window, (note.object as? NSWindow) === window {
                    window.backgroundColor = Palette.NS.ground
                    browser.fullScreen = false
                    browser.topPeeking = false
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                resting?.isHidden = true
                browser.appBack()
            }
            .onChange(of: browser.fieldShowing) { _, showing in
                if showing {
                    tooltipHub.dismissImmediately()
                    let request = browser.focusRequest
                    DispatchQueue.main.async {
                        guard browser.fieldShowing, browser.focusRequest == request else { return }
                        // Tab may already have moved the caret from Search to Ask.
                        if browser.newTabHomeShowing, window?.firstResponder is NanoTextView { return }
                        browser.askFocus()
                    }
                } else {
                    handBack()
                }
            }
            .onChange(of: browser.hasModalOverlay) { _, modal in
                if modal { tooltipHub.dismissImmediately() }
            }
            .onChange(of: browser.activeID) { _, _ in handBack() }
            .onChange(of: browser.tabSwitcher) { _, mode in
                if mode == nil { handBack() }
            }
            .animation(Motion.quick, value: browser.tabSwitcher)
            .animation(Motion.settle, value: browser.recalling)
            .animation(Motion.settle, value: browser.hoarding)
            .animation(Motion.settle, value: browser.tuning)
            .animation(Motion.settle, value: browser.welcoming)
            .animation(Motion.settle, value: browser.shortcutReminder)
            .animation(Motion.settle, value: browser.showingShortcuts)
            .animation(Motion.settle, value: browser.bookmarking)
            .animation(Motion.settle, value: browser.managing)
            .animation(Motion.settle, value: browser.bringingIn != nil)
            .animation(Motion.settle, value: browser.reviewing)
            .nativeTranslationPresentation(text: $browser.translatingText)
        .onAppear {
            watchKeys()
            MenuKeySanitizer.shared.start()
            browser.askFocus()
            // Addresses from other apps have somewhere to go from here on.
            Links.hand(to: browser)
            BookmarkMenu.shared.start(for: browser)
            // Anonymous stats, if they have been switched on (Stats.swift).
            Stats.shared.start(for: browser)
            if browser.prefs.sync { CodegraffAccount.shared.refresh() }
            Sync.shared.start(for: browser)
            ScheduledBriefs.shared.start(for: browser)
            ICloudSync.shared.attach(browser: browser)
        }
    }

    /// Give the keyboard back to the page once the field is done with it.
    ///
    /// Nothing did this before, so after typing an address the window's first
    /// responder was a text field that no longer existed: typing went nowhere
    /// until you clicked the page. It also mattered more than it looked —
    /// WebAuthn refuses to run on a document that isn't focused, and so do a
    /// number of paste and shortcut handlers pages install for themselves.
    private func handBack() {
        guard let id = browser.activeID, !browser.fieldShowing, browser.editingTab == nil else { return }
        DispatchQueue.main.async {
            guard browser.activeID == id, !browser.fieldShowing, browser.editingTab == nil,
                  !browser.talkOnStage, !browser.hasModalOverlay, !browser.finding, browser.peekTab == nil,
                  let web = browser.active?.built, let window = web.window else { return }
            window.makeFirstResponder(web)
        }
    }

    // MARK: - the window

    /// A page asking to see or hear you. Named by the site, in its own words,
    /// with the answer remembered so it is asked once and not every call.
    private func captureAsking(_ ask: Browser.CaptureAsk) -> some View {
        let icon = ask.wants == "notifications" ? "bell" : (ask.wants == "microphone" ? "mic" : "video")
        let message = ask.wants == "notifications"
            ? "\(ask.host) wants to send notifications"
            : "\(ask.host) wants to use your \(ask.wants)"
        return HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Palette.muted)
            Text(message)
                .font(.system(size: 12.5))
                .foregroundStyle(Palette.ink)
            Button { browser.allowCapture() } label: {
                Text("Allow")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.ground)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(Palette.ink, in: Capsule())
            }
            .buttonStyle(.plain)
            Button { browser.denyCapture() } label: {
                Text("Don't allow")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.muted)
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 16)
        .padding(.trailing, 10)
        .padding(.vertical, 9)
        .background(Palette.ground, in: Capsule())
        .overlay(Capsule().strokeBorder(Palette.hairline, lineWidth: 1))
        .shadow(color: .black.opacity(0.12), radius: 20, y: 6)
    }

    /// Offered once, answered once. The password is never shown back to you —
    /// there is nothing to be learned from reading your own password.
    private func keepAsking(_ offer: Browser.Offer) -> some View {
        let login = offer.login
        return HStack(spacing: 12) {
            Text(offer.changed
                 ? "Update the password for \(login.user) on \(login.host)?"
                 : (login.user.isEmpty
                    ? "Save this password for \(login.host)?"
                    : "Save the password for \(login.user) on \(login.host)?"))
                .font(.system(size: 12.5))
                .foregroundStyle(Palette.ink)
                .lineLimit(1)
            Button(offer.changed ? "Update" : "Save") { browser.keepOffer() }
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(Palette.ground)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(Palette.ink, in: Capsule())
            Button("Not now") { browser.dropOffer() }
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(Palette.muted)
            if !offer.changed {
                Button("Never here") { browser.neverOffer() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.muted)
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .padding(.vertical, 9)
        .background(Palette.ground, in: Capsule())
        .overlay(Capsule().strokeBorder(Palette.hairline, lineWidth: 1))
        .shadow(color: .black.opacity(0.12), radius: 20, y: 6)
    }


    /// A dark pill, for the one mode this browser has. It stays up for as long
    /// as the mode does, which is how you know you are still in it.
    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(Palette.ground.opacity(0.92))
            .padding(.horizontal, 15)
            .padding(.vertical, 9)
            .background(Palette.ink.opacity(0.92), in: Capsule())
            .shadow(color: .black.opacity(0.18), radius: 18, y: 6)
    }

    /// The same dimmed ground and spring for every panel that floats over a
    /// page, so they read as one kind of thing.
    @ViewBuilder
    private func sheet<Panel: View>(
        @ViewBuilder _ panel: () -> Panel,
        close: @escaping () -> Void
    ) -> some View {
        ZStack {
            // The floor owns the cursor; see CursorGround.
            CursorGround()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .ignoresSafeArea()
            Color.black.opacity(0.10)
                .ignoresSafeArea()
                .onTapGesture(perform: close)
            panel()
                .transition(.scale(scale: 0.97).combined(with: .opacity))
        }
        .transition(.opacity)
    }

    /// True while Codegraff's column is showing: opened, still turned on, and
    /// not behind a page that has taken the whole screen.
    private var consulting: Bool {
        browser.consulting && browser.prefs.usesAgent && browser.active?.immersed != true
    }

    /// Only cover part of the page when the remaining column would be too narrow to read.
    private var floatingAgentDrawer: Bool {
        guard consulting && !browser.agentFull else { return false }
        // Never flip docked ↔ floating mid-drag while pulling the Agent edge.
        if browser.prefs.isDraggingAgentWidth { return false }
        // A blank tab only needs room for the field, not a desktop webpage.
        return singleBlankTab ? !fitsBlankTab : narrowForAgent
    }

    private var singleBlankTab: Bool {
        browser.active?.isBlank == true && browser.shownSplit == nil && !browser.sidePanelShown
    }

    private var stackedAddress: Bool {
        floatingAgentDrawer && singleBlankTab
    }

    private var agentTop: CGFloat {
        if stackedAddress { return chrome.height + Omnibox.fieldHeight + 4 * Split.gap }
        if asideBarShown || topTabBarShown { return Metrics.strip }
        return fullScreenTopHidden ? Fold.fullScreenGutter : 0
    }

    private func updateNarrowThreshold(for width: CGFloat? = nil) {
        guard let w = width ?? window?.frame.width else { return }
        let available = w - chrome.width - browser.prefs.agentWidth
        let next = available < 560
        if next != narrowForAgent { narrowForAgent = next }
    }

    /// The task column begins immediately below the top row.
    private var fullHeightAgent: Bool {
        consulting && !browser.agentFull && arcFrame
    }

    /// Trailing inset reserved for the docked Agent sidebar (0 when floating
    /// as an overlay drawer so the webpage never shrinks to mobile width).
    private var agentTrailing: CGFloat {
        (consulting && !browser.agentFull && !floatingAgentDrawer) ? browser.prefs.agentWidth : 0
    }

    /// In windowed mode, smoothly widen the NSWindow when opening the Agent
    /// sidebar (if screen space allows and the page would otherwise dip below
    /// comfortable desktop width), and restore the original frame on close.
    /// Returns the horizontal window width delta applied.
    @discardableResult
    private func adjustWindowForAgent(opening: Bool) -> CGFloat {
        guard let window, !browser.fullScreen, !browser.agentFull else { return 0 }
        if opening {
            let sideW: CGFloat = sidebar ? browser.prefs.sideWidth : 0
            let agentW = browser.prefs.agentWidth
            let currentPageW = window.frame.width - sideW
            // If docking would drop the webpage below comfortable desktop width
            // (1120pt, covering X.com 1095px and Gmail full tabs), expand the
            // window horizontally up to `agentW` within the visible screen.
            guard currentPageW - agentW < 1120,
                  let screen = window.screen ?? NSScreen.main else { return 0 }
            let visible = screen.visibleFrame
            let needed = min(agentW, max(0, 1120 - (currentPageW - agentW)))
            let maxGrowth = max(0, visible.width - window.frame.width)
            let growth = min(needed, maxGrowth)
            guard growth >= 24 else { return 0 }
            var target = window.frame
            target.size.width += growth
            if target.maxX > visible.maxX {
                target.origin.x = max(visible.minX, visible.maxX - target.size.width)
            }
            let dx = target.origin.x - window.frame.origin.x
            agentWindowDelta = (width: growth, originX: dx, expandedWidth: target.size.width)
            updateNarrowThreshold(for: target.size.width)
            animateWindowFrame(window, to: target)
            return growth
        } else if let delta = agentWindowDelta {
            agentWindowDelta = nil
            // Only restore if the user didn't manually resize the window far away.
            guard abs(window.frame.width - delta.expandedWidth) < 40 else { return 0 }
            var target = window.frame
            target.size.width = max(640, target.size.width - delta.width)
            target.origin.x -= delta.originX
            let applied = target.size.width - window.frame.width
            updateNarrowThreshold(for: target.size.width)
            animateWindowFrame(window, to: target)
            return applied
        }
        return 0
    }

    /// Non-blocking CoreAnimation window frame transition so NSWindow widening
    /// glides in lockstep with SwiftUI's 120 Hz AgentColumn slide (unlike
    /// `window.setFrame(..., animate: true)` which runs a blocking nested runloop).
    private func animateWindowFrame(_ window: NSWindow, to target: NSRect) {
        if Motion.reduced {
            window.setFrame(target, display: true, animate: false)
            return
        }
        animatingWindowForAgent = true
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = Motion.panelSlideDuration
            ctx.timingFunction = Motion.timingFunction
            window.animator().setFrame(target, display: true)
        }, completionHandler: {
            DispatchQueue.main.async {
                animatingWindowForAgent = false
                updateNarrowThreshold(for: window.frame.width)
            }
        })
    }

    /// True while the tabs are down the left, and not folded away (see Fold.swift).
    private var sidebar: Bool {
        browser.prefs.sidebar && !browser.folded && browser.active?.immersed != true
    }

    /// True when the compact Aside-style top bar is enabled for the current layout.
    private var asideBarWanted: Bool {
        (browser.prefs.compactTopBar || browser.prefs.alwaysShowAddressBar)
            && (browser.prefs.sidebar || browser.folded)
            && browser.active?.immersed != true
    }

    /// True when the compact Aside-style top bar is docked in the layout.
    /// In macOS Full Screen mode it tucks away to free up the top band and
    /// slides down on top-edge hover (see Fold.swift).
    private var asideBarShown: Bool {
        asideBarWanted && !browser.fullScreen
    }

    /// True when the classic top tab bar is docked in the layout.
    private var topTabBarShown: Bool {
        !browser.prefs.sidebar && !browser.folded && !browser.fullScreen
            && browser.active?.immersed != true
    }

    /// True when opt-in always-visible address bar shows beneath the top tab strip.
    private var embeddedAddressBarShown: Bool {
        topTabBarShown && browser.prefs.alwaysShowAddressBar && !taskToolbar
    }

    /// True in macOS Full Screen when the top bar (`AsideBar` or `TabBar`) has
    /// been freed up and replaced by the slim top-edge hint gutter.
    private var fullScreenTopHidden: Bool {
        browser.fullScreen && browser.active?.immersed != true
            && (asideBarWanted || (!browser.prefs.sidebar && !browser.folded))
    }

    /// The column has its own corner for the lights; the top strip or Aside
    /// address bar takes a band across the top of the page. In Full Screen,
    /// the top bar tucks away into a slim gutter that hosts subtle edge hints.
    private var band: CGFloat {
        guard browser.active?.immersed != true else { return 0 }
        if asideBarShown { return Metrics.strip }
        if fullScreenTopHidden { return Fold.fullScreenGutter }
        if topTabBarShown {
            return Metrics.strip + (embeddedAddressBarShown ? EmbeddedAddressBar.height : 0)
        }
        return 0
    }

    /// Put the resting circles in the title bar, exactly over the buttons.
    private func measureLights() {
        guard let window,
              let close = window.standardWindowButton(.closeButton),
              let titlebar = close.superview
        else { return }

        let view = resting ?? RestingLights()
        if view.superview !== titlebar {
            view.frame = titlebar.bounds
            view.autoresizingMask = [.width, .height]
            titlebar.addSubview(view, positioned: .above, relativeTo: nil)
            resting = view
        }
        view.spots = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton]
            .compactMap { window.standardWindowButton($0) }
            .map { $0.convert($0.bounds, to: titlebar) }
        view.isHidden = NSApp.isActive
    }

    private func dress(_ window: NSWindow) {
        Links.window = window
        window.isExcludedFromWindowsMenu = false
        updateNarrowThreshold(for: window.frame.width)
        browser.fullScreen = window.styleMask.contains(.fullScreen)
        // Light or dark is the app's to say (Settings › Appearance); the
        // window only has to be the ground colour that goes with it.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = browser.fullScreen ? .black : Palette.NS.ground
        // The strip does the dragging, so the page underneath can't be grabbed
        // by accident while selecting text.
        window.isMovableByWindowBackground = false
        // Nor by its title bar, which the strip is all the way down: AppKit
        // would move the window on any drag there, a tab picked up to take
        // it elsewhere in the row included. DragStrip moves it instead.
        window.isMovable = false

        // The traffic lights set in from the corner and centred in the strip's
        // height, in both modes, without a toolbar's rounder corners — see
        // Lights.swift. The column's first row is the strip's height too, so
        // its three doors sit on the lights' line.
        Lights.keep(window) { measureLights() }
        DispatchQueue.main.async { measureLights() }

        // The traffic lights are drawn — measured, they paint themselves — but
        // the window shows white where they are. The content view fills the
        // whole window, title bar included, and its layer was compositing over
        // the title bar's own. AppKit's subview order said otherwise; Core
        // Animation is the one actually deciding, so it is told directly.
        DispatchQueue.main.async {
            guard let close = window.standardWindowButton(.closeButton),
                  let container = close.superview?.superview,
                  let content = window.contentView,
                  let frame = content.superview
            else { return }
            frame.addSubview(container, positioned: .above, relativeTo: content)
            container.wantsLayer = true
            container.layer?.zPosition = 10
        }
    }

    // MARK: - keys

    /// A web view takes first responder and keeps most of the keyboard, so the
    /// shortcuts are caught before the event ever reaches it. The menu carries
    /// the same commands for anyone looking for them, and never sees these
    /// keystrokes because this runs first.
    private func watchKeys() {
        guard keys == nil else { return }
        HotKey.pressed = { browser.summonFromElsewhere() }
        ShortcutStore.shared.applyGlobalHotKey()
        keys = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            guard event.type == .keyDown else {
                // ⌘ let go of ends a ⌘K walk, wherever it stopped.
                if !event.modifierFlags.contains(.command) { browser.landSummon() }
                // ⌃ let go of commits a visual ⌃Tab MRU cycle.
                if !event.modifierFlags.contains(.control) { browser.commitTabCycle() }
                return event
            }
            if event.keyCode == 53, let window, event.window === window,
               window.styleMask.contains(.fullScreen),
               browser.active?.immersed != true {
                if FullScreenEscape.shared.cameBack(event) { return nil }
                if take(event) { return nil }
                if let page = (window.firstResponder as? NSView).flatMap(FullScreenEscape.page(holding:)) {
                    FullScreenEscape.shared.handOver(event)
                    page.keyDown(with: event)
                    return nil
                }
                return event
            }
            return take(event) ? nil : event
        }
        ContentView.keyHook = { event in take(event) ? nil : event }
    }

    /// The same handling the key monitor gives an event, for the bench to
    /// put a key through the app's own path.
    static var keyHook: ((NSEvent) -> NSEvent?)?

    /// The last key handed to the page before Search acted on it (see
    /// `pageFirst`): if WebKit sends it back unused, it is Search's.
    private static var passed: NSEvent?

    /// A key a page may want for itself — ⌘K in Slack, ⌘F in a Google Doc,
    /// ⌘S in an editor — goes to the page first, as it does in Chrome, and is
    /// Search's only if the page leaves it unused: WebKit then sends the same
    /// event back through the app, and it comes here a second time. Only
    /// while the page has the keyboard; in the address field or a panel,
    /// Search's keys are Search's. The keys that make and close tabs and move
    /// between them stay Search's first, as Chrome keeps them its own.
    ///
    /// ⌘K is always Search's, on every page: the way to any open page is
    /// the one key that must never be taken (Drice; #238). Slack, X, GitHub
    /// and ChatGPT use it themselves, and given it first they kept it.
    /// ⌘; belongs to Codegraff too, including while a page editor has focus.
    ///
    /// ⌘← and ⌘→ are Search's too while nothing is being typed: WebKit takes
    /// them to scroll the page sideways and never hands them back, so
    /// passing them on left them dead for going back and forward (#324).
    private func pageFirst(_ event: NSEvent, alwaysOurs: Bool) -> Bool {
        guard !alwaysOurs, event.window?.firstResponder is PageView else { return false }
        if let passed = ContentView.passed, PageView.same(passed, event) {
            ContentView.passed = nil
            return false
        }
        ContentView.passed = event
        return true
    }

    /// Whether the caret is in something editable: the address field or a
    /// panel's, or a text box on the page. The page's own word on typing
    /// misses a click straight into a frame and never reaches into another
    /// site's, such as an embedded comment box; the web view has an input
    /// context while the caret is in something editable, in any frame.
    private func caretIn(_ event: NSEvent) -> Bool {
        let page = browser.chatSource ?? browser.active
        return event.window?.firstResponder is NSTextView || page?.typing == true
            || page?.built?.inputContext != nil
    }

    /// The keys of the top row, by where they sit rather than what they type.
    static let digits: [UInt16: Int] = [
        18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9, 29: 0,
    ]

    /// The last event timestamp handled by an agent toggle (`⌘;` / `⇧⌘;`),
    /// preventing double-firing if an event visits both the monitor and performKeyEquivalent.
    private static var lastAgentToggleTimestamp: TimeInterval = -1

    private func take(_ event: NSEvent) -> Bool {
        // The new-tab picker owns Escape and Return even when AppKit
        // routes the key through its parent window above an existing page.
        if browser.omnibox.choosingModel { return false }
        // Let the active sheet handle its own Find, Escape and Return.
        // Otherwise searching MCP tools opens Find on the page underneath.
        if let panel = AgentMCPPanel.host, let target = event.window,
           target === panel || target.sheetParent === panel { return false }
        if let panel = TabCleanupReview.host, let target = event.window,
           target === panel || target.sheetParent === panel { return false }
        if let panel = AgentComparison.host, let target = event.window,
           target === panel || target.sheetParent === panel { return false }
        // While recording a custom shortcut in Settings › Shortcuts, let the recorder have every key.
        if ShortcutStore.shared.recording { return false }
        // A small window's keys are its own (see Little.swift).
        if let little = LittleWindow.owning(event.window) { return little.take(event) }

        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

        // ⌘; and ⇧⌘; always supersede web pages, editors, extensions, overlays,
        // and macOS Edit › Spelling and Grammar inside browse.
        if (!flags.isDisjoint(with: [.command, .option, .control]) || KeyCombo.isFunctionKeyCode(event.keyCode)),
           let combo = KeyCombo(event: event), combo.isUsable,
           let command = ShortcutStore.shared.command(for: combo),
           command.id == .toggleAgent || command.id == .expandAgent {
            if event.timestamp > 0 && event.timestamp == ContentView.lastAgentToggleTimestamp {
                return true
            }
            ContentView.lastAgentToggleTimestamp = event.timestamp
            if browser.tabSwitcher != nil { browser.closeTabSwitcher() }
            return perform(command.id, event: event)
        }

        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""

        // A period while reading opens the enabled agent beside the page.
        // Editors, including those in cross-origin frames, keep punctuation.
        if event.characters == ".", flags.isDisjoint(with: [.command, .option, .control, .shift]),
           !event.isARepeat, browser.prefs.usesAgent, !browser.editing, !browser.hasModalOverlay,
           browser.editingTab == nil,
           event.window?.firstResponder is PageView,
           event.window?.firstResponder === browser.active?.built,
           browser.active?.immersed != true, !caretIn(event) {
            browser.talkToColumn()
            return true
        }

        // Escape puts the page back. On a blank tab there is no page to put
        // back, so it belongs to whatever else wants it.
        if event.keyCode == 53 {
            if browser.talkOnStage, browser.chatHistoryShown, !browser.hasModalOverlay, event.window === Links.window {
                browser.chatHistoryShown = false
                browser.focusAgent()
                return true
            }
            if browser.newTabHomeShowing, browser.omnibox.showingChats, event.window === Links.window {
                browser.omnibox.showingChats = false
                return true
            }
            if browser.newTabHomeShowing, event.window?.firstResponder is NanoTextView {
                return false // Switch back to Search before dismissing ⌘T.
            }
            if browser.talkOnStage, browser.agent.frontend?.picking == true, !browser.hasModalOverlay {
                browser.agent.frontend?.picking = false
                return true
            }
            if let web = browser.active?.built, WindowFullScreen.shared.fills(web) {
                if browser.tabSwitcher != nil { browser.closeTabSwitcher() }
                WindowFullScreen.shared.end(web)
                return true
            }
            if browser.isTabCycling {
                browser.cancelTabCycle()
                return true
            }
            if browser.pageSelection != nil {
                browser.pageSelection = nil
                return true
            }
            if browser.tabSwitcher != nil {
                browser.closeTabSwitcher()
                return true
            }
            if browser.editingTab != nil {
                browser.cancelTabEdit()
                return true
            }
            if browser.chatSource != nil, !browser.hasModalOverlay, !browser.editing, event.window === Links.window {
                browser.returnToChat()
                return true
            }
            if browser.peekTab != nil, !browser.talkOnStage {
                browser.closePeek()
                return true
            }
            if browser.makingSpace {
                withAnimation(Motion.glide) { browser.makingSpace = false }
                return true
            }
            if browser.bookmarksOpen {
                browser.bookmarksOpen = false
                return true
            }
            if browser.welcoming {
                browser.prefs.welcomed = true
                browser.welcoming = false
                return true
            }
            if browser.tuning {
                if !browser.settingsSearchQuery.isEmpty {
                    browser.settingsSearchQuery = ""
                } else {
                    browser.tuning = false
                }
                return true
            }
            if browser.showingShortcuts {
                browser.showingShortcuts = false
                return true
            }
            if browser.bookmarking {
                if !browser.bookmarksHunt.isEmpty {
                    browser.bookmarksHunt = ""
                } else {
                    browser.bookmarking = false
                }
                return true
            }
            if browser.managing {
                browser.managing = false
                return true
            }
            if browser.bringingIn != nil {
                browser.bringingIn = nil
                return true
            }
            if browser.recalling {
                if !browser.recallHunt.isEmpty {
                    browser.recallHunt = ""
                } else {
                    browser.recalling = false
                }
                return true
            }
            if browser.hoarding {
                if !browser.downloadsHunt.isEmpty {
                    browser.downloadsHunt = ""
                } else {
                    browser.hoarding = false
                }
                return true
            }
            if browser.suggesting != nil {
                browser.dropChoice()
                return true
            }
            if browser.veiling {
                browser.toggleHiding()
                return true
            }
            if browser.reviewing {
                browser.reviewing = false
                return true
            }
            if browser.finding {
                browser.closeFind()
                return true
            }
            // One step at a time: the list first, then the field.
            if browser.picked != nil {
                browser.picked = nil
                return true
            }
            guard browser.editing, browser.openingNewTab || browser.active?.isBlank == false else { return false }
            browser.dismiss()
            return true
        }

        // ⇧↩ inside Find on Page steps to the previous match.
        if browser.finding && (event.keyCode == 36 || event.keyCode == 76) && flags == .shift {
            browser.look(forward: false)
            return true
        }

        // Keyboard navigation inside the ⌘K Tab Switcher / ⇧⌘\ Tab Overview.
        if let mode = browser.tabSwitcher {
            let plain = flags.isDisjoint(with: [.command, .option, .control, .shift])
            if plain && event.keyCode == 125 { // ↓
                browser.stepTabSwitcher(1)
                return true
            }
            if plain && event.keyCode == 126 { // ↑
                browser.stepTabSwitcher(-1)
                return true
            }
            if flags == .control && key == "n" {
                browser.stepTabSwitcher(1)
                return true
            }
            if flags == .control && key == "p" {
                browser.stepTabSwitcher(-1)
                return true
            }
            if mode == .grid && plain && browser.tabSwitcherState.query.isEmpty {
                if event.keyCode == 124 { // →
                    browser.stepTabSwitcher(1)
                    return true
                }
                if event.keyCode == 123 { // ←
                    browser.stepTabSwitcher(-1)
                    return true
                }
            }
            if event.keyCode == 48 && flags.isDisjoint(with: [.command, .option, .control]) { // Tab / ⇧Tab
                browser.stepTabSwitcher(flags.contains(.shift) ? -1 : 1)
                return true
            }
            if (event.keyCode == 36 || event.keyCode == 76) && plain { // Return
                browser.confirmTabSwitcher()
                return true
            }
            if event.keyCode == 51 && flags == .command { // ⌘⌫ close highlighted tab
                browser.closeSelectedTabFromSwitcher()
                return true
            }
            if key == "d" && flags == .command { // ⌘D open highlighted tab in Split View
                browser.splitSelectedTabFromSwitcher()
                return true
            }
        }

        // Tab is the page's: it moves between a form's fields and a page's
        // links, as in every browser. It used to walk the row of tabs, which
        // took it from anyone filling in a form. ⌃Tab cycles recent tabs.
        //
        // While an address is being typed, the list under the field is what
        // there is to move through, and Return takes whatever the walk landed on.
        if event.keyCode == 48, !flags.contains(.command), !flags.contains(.option) {
            if flags.contains(.control) {
                browser.stepMRU(flags.contains(.shift) ? -1 : 1)
                return true
            }
            if browser.editingTab != nil { return true }
            // The new tab field handles Tab itself. Arrows still walk completions.
            if browser.newTabHomeShowing, !flags.contains(.shift) { return false }
            if browser.fieldShowing, !browser.offers.isEmpty, !(event.window?.firstResponder is NanoTextView) {
                browser.walk(flags.contains(.shift) ? -1 : 1)
                return true
            }
            return false
        }

        // ⌃1–⌃9 go to that space, when there are spaces — by the key, as
        // ⌘1–⌘9 are below, so the top row works on every layout.
        if browser.prefs.usesSpaces, flags.contains(.control),
           flags.isDisjoint(with: [.command, .option, .shift]),
           let number = ContentView.digits[event.keyCode], number > 0 {
            browser.switchSpace(index: number - 1)
            return true
        }

        // A shortcut an extension registered — ⌥⇧D, ⌃⇧Y — before ours, unless
        // the user bound that key to a browser command in Settings › Shortcuts.
        if #available(macOS 15.4, *), !flags.intersection([.command, .option, .control]).isEmpty,
           let combo = KeyCombo(event: event), ShortcutStore.shared.command(for: combo) == nil,
           Extensions.shared.take(event) {
            return true
        }

        let shifted = flags.contains(.shift)

        // ⌘↩ in the address field: the words go to Codegraff, not to a page.
        if flags.contains(.command), !flags.contains(.option), !flags.contains(.control),
           event.keyCode == 36, browser.fieldShowing, !browser.talkOnStage, !browser.omnibox.showingChats,
           !(event.window?.firstResponder is NanoTextView) {
            if browser.newTabHomeShowing && browser.agentLoaded && browser.agent.hasDraft && browser.agent.canLeaveChatTab {
                browser.openNewTabDraft(browser.typed)
            } else {
                browser.askFromAddress(browser.typed)
            }
            return true
        }

        // ⌘1 through ⌘9, by the key rather than the character it types (AZERTY, etc.).
        if flags.contains(.command), !shifted, !flags.contains(.option), !flags.contains(.control),
           let number = ContentView.digits[event.keyCode], number > 0 {
            browser.select(index: number == 9 ? browser.tabs.count - 1 : number - 1)
            return true
        }

        // ⌘Z while pointing to hide elements undoes the last veil.
        if flags.contains(.command), !shifted, !flags.contains(.option), !flags.contains(.control),
           key == "z", browser.veiling {
            browser.undoHiding()
            return true
        }

        // Custom and default shortcuts from ShortcutStore.
        if let combo = KeyCombo(event: event), combo.isUsable,
           let command = ShortcutStore.shared.command(for: combo) {
            if combo.movesCaret, caretIn(event) { return false }
            // The first Back in a source with no history belongs to the
            // conversation, even when WebKit has the keyboard.
            let sourceNavigation = browser.chatSource != nil && (command.id == .back || command.id == .forward)
            if pageFirst(event, alwaysOurs: command.alwaysOurs || sourceNavigation) { return false }
            return perform(command.id, event: event)
        }

        // ⌘← and ⌘→, for hands that never learned the brackets.
        if flags.contains(.command), !shifted, !flags.contains(.option), !flags.contains(.control),
           !caretIn(event) {
            if event.keyCode == 123 { browser.back(); return true }
            if event.keyCode == 124 { browser.forward(); return true }
        }
        return false
    }

    private func perform(_ id: CommandID, event: NSEvent) -> Bool {
        switch id {
        case .newTab:
            browser.newTab()
        case .newChatTab:
            browser.newChatTab()
        case .newPrivateTab:
            browser.newShyTab()
        case .reopenTab:
            browser.reopen()
        case .openAddress:
            browser.edit()
        case .closeTab:
            browser.closeCurrentTab()
        case .share:
            browser.share()
        case .printPage:
            browser.printPage()
        case .findOnPage:
            if browser.tuning {
                browser.focusSettingsSearch()
            } else {
                browser.openFind()
            }
        case .findNext:
            browser.look(forward: true)
        case .findPrevious:
            browser.look(forward: false)
        case .toggleSidebarLayout:
            browser.toggleSidebar()
        case .toggleFold:
            browser.toggleFold()
        case .reloadPage:
            browser.reload()
        case .reloadFromOrigin:
            browser.reload(fromOrigin: true)
        case .readingMode:
            browser.toggleReader()
        case .floatVideo:
            browser.toggleFloat()
        case .toggleSplit:
            browser.toggleSplit()
        case .swapSplit:
            if browser.shownSplit != nil { browser.swapSplit() }
        case .fullScreen:
            browser.toggleFullScreen()
        case .hideElements:
            browser.toggleHiding()
        case .hiddenOnSite:
            browser.reviewing.toggle()
        case .tidyPage:
            browser.tidy()
        case .zoomIn:
            browser.zoom(by: 1.1)
        case .zoomOut:
            browser.zoom(by: 1 / 1.1)
        case .actualSize:
            browser.resetZoom()
        case .webInspector:
            browser.toggleInspector()
        case .jsConsole:
            browser.showConsole()
        case .inspectElement:
            browser.inspectElement()
        case .toggleAgent:
            browser.toggleAgent()
        case .expandAgent:
            browser.toggleAgentFull()
        case .fillFormWithAgent:
            if let tab = browser.active, !tab.isBlank { browser.talk(about: tab, task: Browser.fillTask) }
        case .back:
            browser.back()
        case .forward:
            browser.forward()
        case .nextTab:
            browser.step(1)
        case .previousTab:
            browser.step(-1)
        case .searchTabs:
            if browser.tabSwitcher == .palette {
                browser.stepSummon()
            } else {
                browser.openTabSwitcher(.palette)
            }
        case .tabOverview:
            browser.toggleTabOverview()
        case .pinTab:
            browser.togglePin()
        case .renameTab:
            if let tab = browser.active { browser.beginTabRename(tab) }
        case .duplicateTab:
            browser.duplicate()
        case .copyAddress:
            browser.copyAddress()
        case .copyMarkdownLink:
            browser.copyMarkdownLink()
        case .pasteAndGo:
            // In a text field ⇧⌘V is paste without formatting; only Paste and Go when not typing.
            if browser.active?.typing == true || browser.active?.built?.inputContext != nil
                || browser.editing || event.window?.firstResponder is NSTextView {
                _ = event.window?.firstResponder?.tryToPerform(#selector(NSTextView.pasteAsPlainText(_:)), with: nil)
            } else {
                browser.pasteAndGo()
            }
        case .closeOtherTabs:
            if let tab = browser.active { browser.closeOthers(but: tab) }
        case .stopMedia:
            browser.pauseMedia()
        case .bookmarkPage:
            browser.bookmarkCurrent()
        case .showBookmarks:
            browser.bookmarking.toggle()
        case .toggleBookmarksBar:
            withAnimation(Motion.glide) { browser.prefs.bookmarksBar.toggle() }
        case .showHistory:
            browser.recalling.toggle()
        case .showDownloads:
            browser.hoarding.toggle()
        case .clearData:
            browser.recallMode = .clearing
        case .clearHistory:
            browser.clearHistory()
        case .settings:
            browser.tuning.toggle()
        case .passwords:
            browser.managing.toggle()
        case .showShortcuts:
            browser.showingShortcuts.toggle()
        case .welcome:
            browser.welcoming.toggle()
        }
        return true
    }
}

@MainActor
private final class FullScreenEscape {
    static let shared = FullScreenEscape()
    private var handed: NSEvent?

    func handOver(_ event: NSEvent) {
        handed = event
    }

    func cameBack(_ event: NSEvent) -> Bool {
        guard let handed, PageView.same(handed, event) else { return false }
        self.handed = nil
        return true
    }

    static func page(holding view: NSView) -> PageView? {
        var current: NSView? = view
        while let candidate = current {
            if let page = candidate as? PageView { return page }
            current = candidate.superview
        }
        return nil
    }
}

private struct PaneTransientOverlays: View {
    let browser: Browser
    let tab: Tab
    let front: Bool
    let onTranslate: (() -> Void)?

    var body: some View {
        let asked = browser.overlayState.suggesting
        let selection = front ? browser.overlayState.pageSelection : nil
        Color.clear
            .allowsHitTesting(false)
            .overlay(alignment: .topLeading) {
                if let asked, asked.tab == tab.id {
                    AccountList(browser: browser, asked: asked)
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .topLeading) {
                if let selection, selection.tabID == tab.id {
                    SelectionBar(
                        browser: browser,
                        selection: selection,
                        viewport: tab.built?.bounds.size ?? .zero,
                        usesAgent: browser.prefs.usesAgent,
                        onAsk: { browser.runSelectionAction(.ask) },
                        onExplain: { browser.runSelectionAction(.explain) },
                        onRewrite: { browser.runSelectionAction(.rewrite) },
                        onTranslate: onTranslate,
                        onCopy: { browser.runSelectionAction(.copy) }
                    )
                }
            }
            .animation(Motion.quick, value: asked)
            .animation(Motion.quick, value: selection)
    }
}

/// A line that rises from the bottom, says one thing, and leaves — isolated onto
/// `BrowserOverlayState` so toast show/hide never invalidates the whole window.
private struct AnnouncementToast: View {
    let overlay: BrowserOverlayState

    var body: some View {
        ZStack {
            if let text = overlay.announcement {
                Text(text)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.ink)
                    .padding(.horizontal, 15)
                    .padding(.vertical, 9)
                    .background(Palette.ground, in: Capsule())
                    .overlay(Capsule().strokeBorder(Palette.hairline, lineWidth: 1))
                    .shadow(color: .black.opacity(0.10), radius: 18, y: 6)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(Motion.settle, value: overlay.announcement)
    }
}

private extension ContentView {
    var nativeTranslateAction: (() -> Void)? {
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            return { browser.runSelectionAction(.translate) }
        }
        #endif
        return nil
    }
}

private extension View {
    @ViewBuilder
    func nativeTranslationPresentation(text: Binding<String?>) -> some View {
        #if canImport(Translation)
        if #available(macOS 15.0, *) {
            self.translationPresentation(
                isPresented: Binding(
                    get: { text.wrappedValue != nil },
                    set: { if !$0 { text.wrappedValue = nil } }
                ),
                text: text.wrappedValue ?? ""
            )
        } else {
            self
        }
        #else
        self
        #endif
    }
}
