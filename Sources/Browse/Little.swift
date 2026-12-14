import SwiftUI

// A small window for a link from another app: the page, and a thin line over
// it with the site, Open in Search and nothing else — to read and close, or
// to keep. Arc calls it Little Arc; the idea came to Search as #227.
//
// Off unless asked for, in Settings › General: a link from Mail opens in the
// browser's window, as it always has, for anyone who hasn't chosen this.
//
// The page is a tab of its own, as a peek is (see Peek.swift), only in a
// window of its own: Open in Search moves it into the browser's row, where
// the space on screen is, loaded as it is and nothing loaded twice.

@MainActor
final class LittleWindow: NSObject, NSWindowDelegate {
    /// Open ones, each until it is closed or kept.
    private static var open: [LittleWindow] = []

    let tab: Tab
    private weak var browser: Browser?
    private let window: NSWindow
    private var kept = false
    private var pending: URL?
    private let focus = LittleFocus()

    /// A link from another app, in a small window in front of it.
    /// `front: false` makes it without showing it — for the bench, which
    /// must never put a window on screen.
    static func show(_ url: URL, for browser: Browser, front: Bool = true) {
        let tab = Tab()
        browser.prepare(tab)
        // Give Page a destination so SwiftUI mounts the web view before
        // the first script checks its viewport or asks for keyboard focus.
        tab.setAddressOptimistically(url)
        let little = LittleWindow(tab: tab, browser: browser)
        open.append(little)
        little.window.center()
        little.window.contentView?.layoutSubtreeIfNeeded()
        let signIn = Tab.isAuthorization(url)
        // A view first attached with zero opacity may start as a hidden
        // document. A sign-in that waits for visibility cannot paint first.
        if signIn { tab.web.showFirstFrame() }
        little.window.initialFirstResponder = tab.web
        little.window.makeFirstResponder(tab.web)
        little.pending = url
        guard front else { return little.start() }
        if !signIn { little.start() }
        little.window.makeKeyAndOrderFront(nil)
        if !NSApp.isActive { little.window.orderFrontRegardless() }
        Links.comeForward(for: little.window)
        // Give the normal activation and its fallback time to complete
        // before asking for a click if the other app kept the keyboard.
        little.startIfVisible()
        if little.pending != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak little] in
                guard let little, little.pending != nil else { return }
                little.focus.needed = true
            }
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        startIfVisible()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        startIfVisible()
    }

    private func startIfVisible() {
        guard window.isKeyWindow, window.occlusionState.contains(.visible) else { return }
        start()
    }

    private func start() {
        guard let url = pending else { return }
        pending = nil
        focus.needed = false
        window.makeFirstResponder(tab.web)
        tab.go(to: url)
    }

    /// The small windows open now, newest last — for the bench.
    static var all: [LittleWindow] { open }

    /// Closed as its button closes it — for the bench.
    func close() { window.performClose(nil) }

    /// The small window a key was pressed in, if it was one.
    static func owning(_ window: NSWindow?) -> LittleWindow? {
        guard let window else { return nil }
        return open.first { $0.window === window }
    }

    private init(tab: Tab, browser: Browser) {
        self.tab = tab
        self.browser = browser
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 640),
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        super.init()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 420, height: 320)
        window.delegate = self
        window.contentView = NSHostingView(rootView: LittleView(tab: tab, focus: focus, keep: { [weak self] in self?.keep() }))
    }

    func reload(fromOrigin: Bool) {
        if pending != nil { startIfVisible() }
        else { tab.reload(fromOrigin: fromOrigin) }
    }

    /// Its keys, before the browser's: ⌘O keeps it, Escape and ⌘W close it.
    /// Everything else is the page's.
    func take(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if event.keyCode == 53 && flags.isEmpty || key == "w" && flags == .command {
            window.performClose(nil)
            return true
        }
        if key == "o" && flags == .command {
            keep()
            return true
        }
        return false
    }

    /// Into the browser's row, after the tab on screen (never among the
    /// pins), and in front; the small window goes.
    func keep() {
        guard let browser else { return }
        start()
        kept = true
        browser.insert(tab, at: browser.placeForNew())
        browser.select(tab)
        window.close()
        (Links.window ?? NSApp.windows.first { $0.contentView != nil && !($0 is NSPanel) && $0 !== window })?
            .makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        pending = nil
        if !kept { tab.close() }
        LittleWindow.open.removeAll { $0 === self }
    }
}

@Observable
private final class LittleFocus {
    var needed = false
}

/// The page, and the line over it.
private struct LittleView: View {
    @ObservedObject var tab: Tab
    let focus: LittleFocus
    let keep: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                // Room for the window's own buttons, which sit on this line.
                Spacer().frame(width: 64)
                Spacer(minLength: 0)
                Text(site)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Pill("Open in browse", action: keep)
                    .help("Open in browse   ⌘O")
            }
            .padding(.horizontal, 10)
            .frame(height: 34)
            Page(tab: tab)
                .overlay {
                    if focus.needed {
                        Text("Click this window to continue signing in.")
                            .font(.system(size: 13))
                            .foregroundStyle(Palette.muted)
                            .allowsHitTesting(false)
                    }
                }
        }
        .background(Palette.ground)
        .ignoresSafeArea()
    }

    private var site: String {
        guard let url = tab.address else { return "" }
        return SiteCard.site(url)
    }
}
