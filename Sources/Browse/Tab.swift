import ImageIO
import Observation
import SwiftUI
import WebKit

// One web view per tab, kept alive for as long as the tab is. Switching tabs
// takes the old view out of the window and puts the new one in — the page does
// not reload, does not lose its scroll position, and does not forget what you
// typed into it. That is the whole trick behind switching feeling instant.
//
// Kept alive, that is, while it is worth what it costs. A tab nobody has
// looked at for half an hour gives its view back (see `sleep(picture:)`) and
// keeps what it takes to come back exactly where it was.

enum Web {
    /// Where Search's own page scripts run, and where their messages come
    /// from: a world of their own beside the page's. They see the same page,
    /// and the page sees none of them — no variable of theirs, and no
    /// `window.webkit`, which Safari never shows a page and which sites read
    /// as an app's embedded web view rather than a browser. Google answered
    /// that with a CAPTCHA every few searches, and refused sign-ins as "not
    /// secure" (24 Sep 2026). Only Search's passkey patch has to stand in
    /// the page's own world, and nothing there leads back to it.
    @MainActor static let world = WKContentWorld.world(name: "Search")

    /// Every handler of Search's taken off a controller: in its own world,
    /// and in the page's, where they all were before 24 Sep 2026 — a tab
    /// opened by a link inherits its opener's configuration, handlers
    /// included, and registering a name twice is a hard crash.
    @MainActor static func release(_ controller: WKUserContentController) {
        for name in [ScrollRelay.name, SplitScrollSyncRelay.name, VeilRelay.name, FormRelay.name, ImageRelay.name,
                     StoreRelay.name, PasskeyRelay.name, MiddleRelay.name, SelectionRelay.name, WebNotifications.name] {
            controller.removeScriptMessageHandler(forName: name, contentWorld: world)
            controller.removeScriptMessageHandler(forName: name, contentWorld: .page)
        }
        controller.removeScriptMessageHandler(forName: HoveredLink.name, contentWorld: .defaultClient)
    }

    /// What every view says it is after "AppleWebKit … (KHTML, like Gecko)"
    /// — web tabs and extension views alike (see Extensions.init).
    ///
    /// The version is the Safari this Mac has, since its WebKit is the one
    /// every tab runs on. A fixed number went out of date with every macOS:
    /// a page told "Safari 26" by an engine that is Safari 18 sends what the
    /// engine can't run.
    static let userAgentName = "Version/\(safariVersion) Safari/605.1.15"

    private static let safariVersion: String = {
        for path in ["/System/Cryptexes/App/System/Applications/Safari.app", "/Applications/Safari.app"] {
            if let version = Bundle(path: path)?.infoDictionary?["CFBundleShortVersionString"] as? String {
                return version
            }
        }
        // Safari can't be read: say the Safari this macOS shipped with, the
        // oldest its WebKit can be. Under-claiming gets a page older code
        // that still runs; over-claiming is what this avoids.
        //
        // This hardly ever runs. Safari can't be removed from modern macOS,
        // so reading the installed Safari above should always work. The
        // formula only matters if that read fails.
        //
        // From macOS 26 Safari shares its number; before, it was 3 ahead (14 -> 17, 15 -> 18).
        let os = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        return os >= 26 ? "\(os).0" : "\(os + 3).0"
    }()

    /// Shared process pool configured with WebProcess caching and automatic
    /// prewarming (`_WKProcessPoolConfiguration`) via runtime lookup so we keep
    /// Safari-like process reuse with zero deprecated-symbol compiler warnings.
    private static let sharedProcessPool: AnyObject? = {
        guard let cfgCls = NSClassFromString("_WKProcessPoolConfiguration") as? NSObject.Type,
              let poolCls = NSClassFromString("WKProcessPool") as? NSObject.Type
        else { return nil }
        let pcfg = cfgCls.init()
        if pcfg.responds(to: NSSelectorFromString("setUsesWebProcessCache:")) {
            pcfg.setValue(true, forKey: "usesWebProcessCache")
        }
        if pcfg.responds(to: NSSelectorFromString("setPrewarmsProcessesAutomatically:")) {
            pcfg.setValue(true, forKey: "prewarmsProcessesAutomatically")
        }
        let allocSel = NSSelectorFromString("alloc")
        let initSel = NSSelectorFromString("_initWithConfiguration:")
        guard poolCls.responds(to: allocSel),
              let raw = poolCls.perform(allocSel)
        else { return nil }
        let rawObj = raw.takeUnretainedValue()
        guard rawObj.responds(to: initSel) else {
            raw.release()
            return nil
        }
        typealias InitFn = @convention(c) (Unmanaged<AnyObject>, Selector, AnyObject) -> Unmanaged<AnyObject>?
        let imp = unsafeBitCast(rawObj.method(for: initSel), to: InitFn.self)
        return imp(raw, initSel, pcfg)?.takeRetainedValue()
    }()

    /// `space`: the space the tab belongs to, when it is not the one on
    /// screen — a parked row made ahead of time (see Spaces.swift).
    /// `store`: a shy tab's own, for one opened from it — a link followed
    /// out of a private page is still signed in to whatever that page was.
    static func configuration(shy: Bool = false, space: UUID? = nil, store: WKWebsiteDataStore? = nil, extensionsInPrivate: Bool? = nil) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        if !shy, let pool = sharedProcessPool {
            config.setValue(pool, forKey: "processPool")
        }
        // The real store, not the ephemeral one: staying signed in between
        // launches is the difference between a browser and a preview pane. A
        // shy tab gets its own store, which exists only while it does — its own
        // cookies, its own sign-ins, and nothing left behind when it closes.
        // With spaces on, each space's tabs share a store of that space's.
        config.websiteDataStore = store ?? (shy ? .nonPersistent() : MainActor.assumeIsolated { Spaces.store(for: space ?? Spaces.current) })
        // Chrome extensions see every page but a private one, unless Settings
        // › Extensions says they may. The controller has to be there when the
        // view is made; it can't be added after.
        let allowPrivateExtensions = extensionsInPrivate ?? Store.settings.bool(forKey: "extensions.private")
        if #available(macOS 15.4, *), !shy || allowPrivateExtensions {
            MainActor.assumeIsolated {
                Extensions.attach(config)
                if shy, !ExtensionProxy.current.isEmpty {
                    ExtensionProxy.apply(to: [config.websiteDataStore])
                }
            }
        }
        // Left alone, WKWebView says only "AppleWebKit … (KHTML, like Gecko)" —
        // no browser, no version. Google reads that as something it doesn't
        // recognise and serves the stripped-back page from a decade ago:
        // no side panel, no dark mode, none of the modern tabs. Naming a
        // version turns it into the same string Safari sends, and the modern
        // page comes back.
        config.applicationNameForUserAgent = Web.userAgentName
        config.allowsAirPlayForMediaPlayback = true
        // Off by default on macOS, which is why a full-screen button on a video
        // did nothing at all: the page asks, and WebKit refuses without a word.
        config.preferences.isElementFullscreenEnabled = true
        // On by default on macOS: a page could open a new tab, and take you
        // to it, whenever it liked — on load, on a timer. Off, window.open
        // works only from a click or a key, as Safari's pop-up blocking has
        // it; a sign-in window opened by its button still opens.
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.mediaTypesRequiringUserActionForPlayback = .audio
        config.preferences.inactiveSchedulingPolicy = (Store.testing && !Store.measuring) ? .none : .throttle
        inspector(config.preferences)
        MainActor.assumeIsolated { FrameRate.apply(to: config.preferences) }
        return config
    }

    /// Every page view there is, for the bench.
    @MainActor static let pages = NSHashTable<PageView>.weakObjects()

    @MainActor private static var spare: (space: UUID?, page: PageView)?
    @MainActor private static var prewarmWork: DispatchWorkItem?

    /// Pre-builds a single spare `PageView` offscreen for instant new-tab and
    /// wake-from-sleep creation without touching `backForwardList` or `Web.pages`.
    @MainActor static func schedulePrewarm(for space: UUID? = nil, delay: TimeInterval = 1.0) {
        prewarmWork?.cancel()
        prewarmWork = nil
        guard FrameRate.retainTiles else { return }
        let wanted = space ?? Spaces.current
        if spare?.space == wanted { return }
        let work = DispatchWorkItem {
            prewarmWork = nil
            guard FrameRate.retainTiles else { return }
            if spare?.space == wanted { return }
            let config = Web.configuration(shy: false, space: wanted)
            FrameRate.apply(to: config.preferences)
            let web = PageView(frame: .zero, configuration: config)
            web.wantsLayer = true
            web.layer?.isOpaque = true
            web.allowsMagnification = true
            web.allowsBackForwardNavigationGestures = false
            Swipe.calm(web)
            Web.inspector(web.configuration.preferences)
            Shield.shared.protect(web.configuration.userContentController)
            spare = (wanted, web)
        }
        prewarmWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    @MainActor static func takeWarmPage(for space: UUID?) -> PageView? {
        let wanted = space ?? Spaces.current
        guard let cached = spare,
              cached.space == wanted,
              cached.page.configuration.websiteDataStore === Spaces.store(for: wanted)
        else { return nil }
        spare = nil
        schedulePrewarm(for: wanted, delay: 1.5)
        return cached.page
    }

    @MainActor static func dropWarmPage() {
        prewarmWork?.cancel()
        prewarmWork = nil
        spare = nil
    }

    /// WebKit's "developer extras": Inspect Element in a page's right-click
    /// menu, and the Web Inspector the View menu opens (see Inspector.swift).
    /// isInspectable alone only lets Safari's Develop menu reach the page.
    /// The name is outside the public framework, so it is asked first.
    static func inspector(_ preferences: WKPreferences, on: Bool = true) {
        let set = NSSelectorFromString("_setDeveloperExtrasEnabled:")
        guard preferences.responds(to: set) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
        unsafeBitCast(preferences.method(for: set), to: Setter.self)(preferences, set, on)
    }
}

/// WKWebView can pause a page's media, but not mute it and let it keep
/// playing, the one thing a tab's own speaker does everywhere else. WebKit
/// has that mute one call down from the public framework: the one Safari's
/// own tabs use, the page's JavaScript none the wiser. The names are asked
/// for first, the way `inspector(_:on:)` above asks, and a WebKit without
/// them leaves the tab heard rather than falling over.
enum Muter {
    /// `_mediaMutedState` is a bitmask. Its low bit is the page's own
    /// sound, the only one a tab's speaker should touch: the others are the
    /// camera and the microphone, someone else's to turn off.
    static func set(_ muted: Bool, on web: WKWebView) {
        let get = NSSelectorFromString("_mediaMutedState")
        let set = NSSelectorFromString("_setPageMuted:")
        guard web.responds(to: get), web.responds(to: set) else { return }
        typealias Read = @convention(c) (AnyObject, Selector) -> UInt
        typealias Write = @convention(c) (AnyObject, Selector, UInt) -> Void
        let state = unsafeBitCast(web.method(for: get), to: Read.self)(web, get)
        unsafeBitCast(web.method(for: set), to: Write.self)(web, set, muted ? state | 1 : state & ~UInt(1))
    }
}

/// How far down its page a tab is. Its own object, watched by the fill in
/// the tab's pill alone: as part of the tab, every percent scrolled re-ran
/// everything that watches the tab — the page's stage, the buttons, the
/// row — two to four milliseconds of the window's time each, while WebKit
/// needed that thread to put the scrolled page on screen.
@MainActor
final class Reading: ObservableObject {
    @Published var value: Double = 0
}

/// The fill itself: the grey that grows from the left of the tab you are on
/// as you read down its page, in a width it is given.
struct ReadingFill: View {
    @ObservedObject var meter: Reading
    let width: CGFloat

    var body: some View {
        Rectangle()
            .fill(Palette.ink.opacity(0.055))
            .frame(width: width * meter.value)
            .animation(Motion.quick, value: meter.value)
    }
}

@MainActor
@Observable
final class TabStageModel {
    var showsLiveWeb = false
    var hasOverlay = false
    var progress: Double = 0
    var pull: Pull? = nil
}

@MainActor
final class Tab: ObservableObject, Identifiable {
    let id = UUID()
    let stageModel = TabStageModel()
    @MainActor static let byWebView = NSMapTable<WKWebView, Tab>.weakToWeakObjects()

    private func syncStageModel() {
        let live = !isChat && !isBlank && !asleep && !floating
        if stageModel.showsLiveWeb != live { stageModel.showsLiveWeb = live }
        let overlay = cover != nil || floating || failure != nil || firstPageStatus != nil || (loading && !isBlank) || pull != nil
        if stageModel.hasOverlay != overlay { stageModel.hasOverlay = overlay }
    }

    /// The page. Built the first time anyone asks for it, not when the tab
    /// is — a session of twenty tabs coming back is twenty objects, not
    /// twenty web views and their processes fighting the first frame.
    var web: PageView {
        if let built { return built }
        let view = build()
        built = view
        return view
    }
    /// The web view if there is one yet, for the callers that must not be
    /// the reason there is.
    private(set) var built: PageView?
    private let storedConfiguration: WKWebViewConfiguration?
    private let spaceHint: UUID?
    private let allowPrivateExtensions: Bool
    private var resolvedConfiguration: WKWebViewConfiguration?
    private var configuration: WKWebViewConfiguration {
        if let resolvedConfiguration { return resolvedConfiguration }
        let cfg = storedConfiguration
            ?? Web.configuration(shy: shy, space: spaceHint, extensionsInPrivate: shy ? allowPrivateExtensions : nil)
        resolvedConfiguration = cfg
        return cfg
    }
    let extensionReturn = ExtensionReturnNavigation()

    /// Whether its page was made with the extension controller in it — every
    /// ordinary tab, and a private one only when extensions were allowed
    /// there as it was made (a controller can't be added to a page later).
    @available(macOS 15.4, *)
    var carriesExtensions: Bool { configuration.webExtensionController != nil }
    /// Where its cookies and sign-ins are kept.
    var store: WKWebsiteDataStore { configuration.websiteDataStore }
    /// Whoever handles navigation and windows for this page; applied when
    /// the page is built, whenever that is.
    weak var delegate: (WKNavigationDelegate & WKUIDelegate)? {
        didSet {
            built?.navigationDelegate = delegate
            built?.uiDelegate = delegate
        }
    }
    /// The stylesheet a page not yet built is to be armed with.
    private var veils = ""
    private var armedSignature: ArmedSignature?
    private var wakeToken: UInt64 = 0
    private var wakeCommitted = false

    private enum PasskeyMode { case browser, extensions, off }
    private var passkeyMode: PasskeyMode {
        if FormRelay.passkeysOffered { return .browser }
        if #available(macOS 15.4, *), carriesExtensions, Extensions.shared.installed.contains(where: \.enabled) {
            return .extensions
        }
        return .off
    }

    private struct ArmedSignature: Equatable {
        let scrollRelay: Bool
        let autoScroll: Bool
        let videoKeys: Bool
        let syncsSplitScroll: Bool
        let bench: Bool
        let hoveredLink: Bool
        let windowFullScreen: Bool
        let passkeys: PasskeyMode
        let css: String
    }

    @Published private(set) var title = "" {
        didSet {
            if title != oldValue { onTitle?(self, title) }
        }
    }
    @Published private(set) var address: URL? {
        didSet {
            syncStageModel()
            if address != oldValue { onAddress?(self, address) }
        }
    }
    /// The address of the page that is actually on screen. `address` moves
    /// to where the tab is going as soon as a load starts, while the page
    /// and its certificate are still the old one's: what is said about the
    /// connection, and which passwords a sign-in box is offered, go by this
    /// one, set when the new page has arrived.
    @Published private(set) var committed: URL?
    /// A reload can replace the selected document at the same address.
    private(set) var documentRevision: UInt64 = 0
    var pageAddress: URL? { committed ?? address }

    func didCommit() {
        documentRevision &+= 1
        wakeCommitted = true
        signInCheck?.cancel()
        signInCheck = nil
        if openingSignIn {
            openingSignIn = false
            if firstPageStatus == .waiting { firstPageStatus = .renderingSignIn }
            checkSignInPage()
        } else if firstPageStatus != nil {
            firstPageStatus = nil
        }
        // A new document: whatever the old one waited for under its field
        // went with it.
        if let built { Passkeys.shared.forget(built) }
        if let url = built?.url, url.absoluteString != "about:blank" { committed = url }
        // A page arrived after all: the address is its own again.
        if held != nil, let url = built?.url, url.absoluteString != "about:blank" {
            held = nil
            address = url
        }
    }

    /// An address the tab shows, and reports to extensions, without loading
    /// it (see ExtensionAuth.handOver). The page on screen stays. WebKit
    /// going back to that page's address as the cancelled load unwinds is not
    /// a move, so the observer below lets it pass. The page is WebKit's own
    /// current item, not `committed`, which a same-site load in progress has
    /// already moved on.
    private(set) var held: URL?
    private var heldOver: URL?

    func hold(_ url: URL) {
        held = url
        heldOver = built?.backForwardList.currentItem?.url
        address = url
        failure = nil
    }
    func benchSetProgress(_ value: Double, loading: Bool) {
        if self.loading != loading { self.loading = loading }
        let clamped = min(max(0, value), 1)
        if abs(self.progress - clamped) > 0.01 || clamped == 0 || clamped == 1 {
            self.progress = clamped
        }
    }

    private(set) var progress: Double {
        get { stageModel.progress }
        set { if stageModel.progress != newValue { stageModel.progress = newValue } }
    }
    @Published private(set) var loading = false {
        didSet {
            syncStageModel()
            if !loading, firstPageStatus == .waiting { firstPageStatus = nil }
        }
    }

    // WebKit can spend several seconds following redirects while the only
    // document in a new view is about:blank. Keep this with the tab so a
    // Little Window moved into the row keeps the same request and message.
    enum FirstPageStatus { case waiting, renderingSignIn, emptySignIn }
    @Published private(set) var firstPageStatus: FirstPageStatus? {
        didSet { syncStageModel() }
    }

    private(set) var openingSignIn = false
    var hasSignInPage: Bool { openingSignIn || signInCheck != nil }
    private var startPending = false
    private var signInCheck: Task<Void, Never>?

    func signInPainted() {
        if firstPageStatus == .renderingSignIn { firstPageStatus = nil }
    }

    // A script-only response can finish loading without ever showing a
    // form. Only ask for a Boolean, in the browser's isolated world. A late
    // form dismisses the suggestion and is never obscured by a failure page.
    private func checkSignInPage() {
        signInCheck = Task { [weak self, weak view = built] in
            let deadline = ContinuousClock.now + .seconds(3)
            try? await Task.sleep(for: .seconds(1))
            while !Task.isCancelled {
                guard let view, self?.failure == nil, self?.built === view else { return }
                let empty = try? await view.evaluateJavaScript("""
                    (() => {
                      const b = document.body;
                      if (!b) return true;
                      if (b.checkVisibility && !b.checkVisibility({ opacityProperty: true, visibilityProperty: true })) return true;
                      if (b.innerText.trim()) return false;
                      return !Array.from(b.querySelectorAll('input,button,select,iframe,svg,canvas,img,video'))
                        .some(e => e.getClientRects().length && e.getBoundingClientRect().height > 1);
                    })()
                    """, in: nil, contentWorld: Web.world) as? Bool
                guard !Task.isCancelled, self?.failure == nil else { return }
                if empty != true {
                    if self?.firstPageStatus != nil { self?.firstPageStatus = nil }
                    return
                }
                if ContinuousClock.now >= deadline, self?.firstPageStatus != .emptySignIn {
                    self?.firstPageStatus = .emptySignIn
                }
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func startPage(_ url: URL) {
        let view = web
        let token = wakeToken
        let start = { [weak self, weak view] in
            guard let self, let view, self.wakeToken == token, self.startPending else { return }
            self.startPending = false
            view.onMoveToWindow = nil
            guard self.address == url else { return }
            view.open(url)
        }
        // A foreground sign-in can be requested before SwiftUI puts the
        // view into either window. Give it a viewport before its scripts run.
        // A background tab still has to load if no stage ever takes it.
        if openingSignIn, view.window == nil {
            view.onMoveToWindow = { DispatchQueue.main.async { start() } }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { start() }
        } else {
            start()
        }
    }
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    /// Set when the page never arrived — no host, no network, a refused
    /// connection. Shown in place of the page rather than in a dialog.
    @Published var failure: String? {
        didSet {
            if failure != nil {
                signInCheck?.cancel()
                if firstPageStatus != nil { firstPageStatus = nil }
            }
            syncStageModel()
        }
    }
    /// How far down the page you are, nought to one. The tab's own pill fills
    /// with it. Kept apart from the rest of the tab (see Reading): it changes
    /// all the way down a page, and only the fill has any use for it.
    let meter = Reading()
    var reading: Double {
        get { meter.value }
        set { if meter.value != newValue { meter.value = newValue } }
    }

    /// True while the page has been stripped back to its article.
    @Published private(set) var reader = false

    /// The page's own colour: what it asks a browser's chrome to be
    /// (`<meta name="theme-color">`), or else what WebKit sees behind its
    /// content. The sidebar takes it on (PageTint). Nil on a blank tab; a
    /// tab put to sleep keeps the last one.
    @Published private(set) var hue: NSColor? {
        didSet {
            if hue != oldValue { onHue?(self, hue) }
        }
    }

    private func readHue() {
        guard let web = built else { return }
        let next = isBlank ? nil : (web.themeColor ?? web.underPageBackgroundColor)
        if next != hue { hue = next }
    }

    /// Non-destructive Reading Mode: clones the extracted article into a styled
    /// fixed overlay so exiting removes only `#office-reader-root` and leaves the
    /// live page intact without reloading.
    func toggleReader(
        theme: Preferences.ReaderTheme = .auto,
        font: Preferences.ReaderFont = .serif,
        size: Int = 18,
        _ done: @escaping (Bool) -> Void
    ) {
        guard !isBlank else {
            done(false)
            return
        }
        guard !reader else {
            reader = false
            built?.evaluateJavaScript(Reader.exitScript, completionHandler: nil)
            done(true)
            return
        }
        web.evaluateJavaScript(Reader.enterScript(theme: theme, font: font, size: size)) { [weak self] answer, _ in
            let worked = (answer as? String) == "read"
            if worked { self?.reader = true }
            done(worked)
        }
    }

    func updateReaderStyle(theme: Preferences.ReaderTheme, font: Preferences.ReaderFont, size: Int) {
        guard reader else { return }
        built?.evaluateJavaScript(Reader.updateStyleScript(theme: theme, font: font, size: size), completionHandler: nil)
    }

    /// The site's icon, for tabs set to wear one. From the cache the moment
    /// the tab has an address, and from the page a moment after it loads.
    @Published var icon: NSImage?

    /// The letter a pinned tab is reduced to, and what a tab shows in place of
    /// an icon it doesn't have yet.
    var monogram: String {
        let host = address?.host()?.replacingOccurrences(of: "www.", with: "") ?? ""
        return host.first.map { String($0).uppercased() } ?? "•"
    }

    private func adoptIcon() {
        guard let host = address?.host()?.lowercased() else {
            icon = nil
            return
        }
        icon = Favicons.shared.cached(host)
    }

    /// True while the caret is in something on the page that takes typing.
    @Published var typing = false
    /// True while the page has taken over the screen.
    @Published var immersed = false

    /// True while this tab's page is out in the little window.
    @Published var floating = false {
        didSet { syncStageModel() }
    }

    /// A sideways swipe in progress, for the disc that shows it.
    var pull: Pull? {
        get { stageModel.pull }
        set {
            guard stageModel.pull != newValue else { return }
            let wasNil = (stageModel.pull == nil)
            stageModel.pull = newValue
            if wasNil != (newValue == nil) { syncStageModel() }
        }
    }

    /// What a site opens at until you zoom it yourself: Settings › General ›
    /// Page zoom. Read from the file, not from the one object the window holds.
    static var defaultZoom: CGFloat {
        CGFloat(Store.settings.object(forKey: "pageZoom") as? Double ?? 1)
    }

    /// Remembered for the site, not for the tab: setting a paper's type to
    /// 125% once should be the last time you think about it. A site at the
    /// size every site starts at keeps nothing, and follows that size.
    func rememberZoom() {
        guard let host = address?.host(), !shy else { return }
        if abs(zoom - Tab.defaultZoom) < 0.01 {
            Store.settings.removeObject(forKey: "zoom." + host)
        } else {
            Store.settings.set(Double(zoom), forKey: "zoom." + host)
        }
    }

    func applyRememberedZoom() {
        guard let host = address?.host() else { return }
        let kept = (Store.settings.object(forKey: "zoom." + host) as? Double).map { CGFloat($0) }
            ?? Tab.defaultZoom
        guard abs(kept - web.pageZoom) > 0.004 else { return }
        web.pageZoom = kept
        zoom = kept
    }

    /// How much bigger the page is being drawn. Not a magnifying glass over
    /// the rendered page — the page is laid out again at this size, so text
    /// stays as sharp at 200% as it was at 100%.
    @Published private(set) var zoom: CGFloat = 1

    var onZoom: ((Tab, CGFloat) -> Void)?
    var onAddress: ((Tab, URL?) -> Void)?
    var onTitle: ((Tab, String) -> Void)?
    var onHue: ((Tab, NSColor?) -> Void)?
    /// The keys have gone to this tab's page (PageView.onFocus).
    var onFocus: ((Tab) -> Void)?
    /// The resolved address under the pointer, or nil when it leaves a link.
    var onLink: ((Tab, String?) -> Void)?
    /// Floating Dia-style selection action bar reported from the page.
    var onSelection: ((Tab, PageSelection?) -> Void)?

    /// True while something on the page is making noise, so the row can say
    /// which tab it is coming from.
    @Published var noisy = false
    /// Silenced by hand from its speaker or its menu: the page plays on and
    /// is not heard. WebKit keeps the mute on the view from one page to the
    /// next, so it is only set again on a view built new, as a sleeping tab
    /// wakes (see build()).
    @Published var muted = false

    /// Not `web`: a tab asleep is muted without being woken, and hears of
    /// it when its page is built again.
    func toggleMute() {
        muted.toggle()
        if let built { Muter.set(muted, on: built) }
    }

    /// Toggles HTML5 audio/video playback in the active frame, falling back
    /// to muting when no `<video>`/`<audio>` element is controllable directly.
    func toggleMediaPlayback() {
        guard let web = built else { return }
        let script = """
        (function () {
          var media = Array.prototype.slice.call(document.querySelectorAll('video, audio'));
          if (!media.length) return 'none';
          var playing = media.filter(function (m) { return !m.paused && !m.ended; });
          if (playing.length) {
            playing.forEach(function (m) { try { m.pause(); } catch (_) {} });
            return 'paused';
          }
          var target = media.find(function (m) { return m.readyState > 0; }) || media[0];
          if (!target) return 'none';
          try {
            var p = target.play();
            if (p && p.catch) p.catch(function () {});
            return 'playing';
          } catch (_) { return 'none'; }
        })()
        """
        web.evaluateJavaScript(script) { [weak self] result, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if (result as? String) == "none" {
                    self.toggleMute()
                }
            }
        }
    }

    /// What the page hands back when you point at something and click it.
    var onPick: ((Tab, String, String, String) -> Void)?
    /// The page has a sign-in on it; the page has just sent one.
    var onSignIn: ((Tab) -> Void)?
    /// The caret has entered or left one of the sign-in boxes; where the box
    /// is, in the web view's points, or nil when it has left.
    var onField: ((Tab, CGRect?, Bool) -> Void)?
    /// The site the sign-in was sent from — not the one it landed on —
    /// then the name and the password, and whether that page came over
    /// plain http.
    var onCredentials: ((Tab, String, String, String, Bool) -> Void)?
    var onPickEnd: ((Tab) -> Void)?
    var onPickTrouble: ((Tab, String) -> Void)?
    /// Right-click landed on an image. WebKit's own menu offers to copy or
    /// download it and then, on at least some sites, does neither — see
    /// ImageMenu.swift for why this is built rather than patched.
    var onImageMenu: ((Tab, URL) -> Void)?
    var searchName: (() -> String?)?
    var onSearch: ((Tab, String) -> Void)?
    var canAskSelection: (() -> Bool)?
    var onAskSelection: ((Tab, String) -> Void)?
    /// "Add to Search" was pressed on the Chrome Web Store page this tab shows.
    var onStoreAdd: ((Tab) -> Void)?
    /// The middle button was let go over a link. The browser opens it in a
    /// tab of its own beside this one, without leaving the page you are on.
    var onMiddleClick: ((Tab, URL) -> Void)?
    /// Scroll delta callback used when Split View Sync Scrolling is enabled.
    var onScrollBy: ((Tab, Double) -> Void)?
    private var lastSplitScrollY: Double?
    var syncsSplitScroll = false
    /// Hover/press suppression check under folded sidebar or modal cover.
    var isUnderCover: ((PageView, NSPoint, Bool) -> Bool)?
    /// Sent where this tab's view can't go: from an extension's page to the
    /// web or another extension, or from the web to an extension's page.
    /// WebKit keeps each kind of view to its own pages, so the tab has to be
    /// swapped for one built for the address (see Browser.replace).
    var onCross: ((Tab, URL) -> Void)?
    /// Prompt callback for `window.Notification.requestPermission()`.
    var onNotificationPermission: ((String, String, @escaping (Bool) -> Void) -> Void)?
    /// The extension whose store page has its own "Add to Search" button in
    /// place — so the bar at the bottom of the window doesn't offer it twice.
    @Published var storePlaced: String?

    // Restored and parked tabs don't need WebKit message handlers until
    // they have a page to listen to.
    private lazy var relay = ScrollRelay()
    private lazy var splitScrollRelay = SplitScrollSyncRelay()
    private lazy var veils_ = VeilRelay()
    private lazy var forms = FormRelay()
    private lazy var images = ImageRelay()
    private lazy var shop = StoreRelay()
    private lazy var middles = MiddleRelay()
    private lazy var passkeyRelay = PasskeyRelay()
    private lazy var hovered = HoveredLink()
    private lazy var selectionRelay = SelectionRelay()
    private lazy var notifications = WebNotificationRelay()
    private lazy var ears = AudioWatch()

    /// A tab that keeps nothing: its own cookies, no history, no place in the
    /// session. Signed in as nobody, and forgotten when it goes.
    let shy: Bool

    /// A tab a script opened through the bench, beside yours. Signed in as
    /// you, so it sees what you see — but never selected for you, never in
    /// the session or the history, and gone when the script is done.
    let bench: Bool

    /// The tab whose page opened this one, when a script did. Sign-in flows
    /// hand you back to it when they are done.
    var opener: Tab.ID?

    /// A window a page opened at a size of its own, or without a toolbar:
    /// a pop-up, not a link. It is named by its site, never by its title — a
    /// page that opens one can call it anything, "Sign in with Google" over
    /// somebody else's address included.
    var popup = false

    /// One letter, when the tab has been pinned. A pinned tab keeps its place
    /// at the head of the row and gives up its title for that letter — which
    /// is all you need for the five or six pages you keep open all day.
    @Published var pin: String?

    /// A name you gave it, in place of whatever the page calls itself. It
    /// stays through navigation: a tab you named is a tab you are keeping for
    /// a job, not for a page.
    @Published var name: String?

    /// Non-nil when this tab lives in the dedicated Agent tab group (opened
    /// by the agentic browser via MCP tools, citations, or moved there by the
    /// user) so agent-driven browsing stays cleanly separated from personal tabs.
    @Published var agentGroup: String?

    /// True while this tab is grouped under the Agent tab group (pinning a tab
    /// promotes it out of the Agent group into the pinned grid).
    var isAgentTab: Bool { agentGroup != nil && pin == nil }

    /// Optional user-created Tab Group ID (mutually exclusive with `pin` and `agentGroup`).
    @Published var userGroupID: UUID? = nil

    /// When you last looked at it. The summon lists pages by this, because
    /// what you were just reading is what you are most likely to want back.
    private(set) var touched = Date()
    /// Background opens count as activity for sleep, but have never been selected.
    var lastSelected: TimeInterval = 0

    /// Set on a tab brought back from the last session and not yet opened. It
    /// has a name and an address in the row, and costs nothing until you go to
    /// it — which is the difference between a browser that starts in half a
    /// second with twenty tabs and one that doesn't.
    private(set) var pending: URL? {
        didSet { syncStageModel() }
    }

    /// For a tab put to sleep for not being looked at: the page's own history
    /// — the back list, the page, where it was scrolled to — handed to the
    /// view built to wake it, so it opens exactly where this one was left.
    private var memory: Any?
    /// The last picture of that page, compressed, for the moment it wakes.
    private var picture: Data?
    /// That picture, over the stage while the page is rebuilt underneath it:
    /// coming back to a tab that slept starts from what you left, not white.
    @Published private(set) var cover: NSImage? {
        didSet {
            built?.hasCover = (cover != nil)
            syncStageModel()
        }
    }

    private var watch: [NSKeyValueObservation] = []

    /// A tab that has never been anywhere shows the address field instead of a
    /// page. It still owns a web view — built now, warm by the time it's needed.
    var isBlank: Bool { address == nil && !isChat }

    // A conversation owns a place in the row without a WebKit document.
    // It gets a history identifier only after the first question is sent.
    private(set) var isChat = false
    private(set) var chatID: UUID?

    func showChat(_ id: UUID?, title: String) {
        isChat = true
        chatID = id
        let label = title.isEmpty ? "New Chat" : title
        if self.title != label { self.title = label }
    }

    /// The title if the page has offered one, the address until it does. A tab
    /// that says nothing at all for the first second of every load is a tab you
    /// can't find your way back to.
    var label: String {
        if let name, !name.isEmpty { return name }
        if popup, let host = address?.host(), !host.isEmpty {
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        if !title.isEmpty { return title }
        if let address { return Address.pretty(address) }
        return "New Tab"
    }

    init(shy: Bool = false, bench: Bool = false, configuration: WKWebViewConfiguration? = nil, space: UUID? = nil) {
        self.shy = shy
        self.bench = bench
        self.storedConfiguration = configuration
        self.spaceHint = space
        self.allowPrivateExtensions = configuration == nil && shy ? Store.settings.bool(forKey: "extensions.private") : false
    }

    private func build() -> PageView {
        // Here rather than in Web.configuration: a tab's configuration is
        // made with the tab, often long before its page, and a site or an
        // extension can hand over one of its own.
        let web: PageView
        let fromWarm: Bool
        if !shy, !bench, storedConfiguration == nil, resolvedConfiguration == nil,
           let warm = Web.takeWarmPage(for: spaceHint ?? Spaces.current) {
            resolvedConfiguration = warm.configuration
            FrameRate.apply(to: warm.configuration.preferences)
            web = warm
            fromWarm = true
        } else {
            FrameRate.apply(to: configuration.preferences)
            let fresh = PageView(frame: .zero, configuration: configuration)
            fresh.wantsLayer = true
            fresh.layer?.isOpaque = true
            // The trackpad pinch is WebKit's own: it magnifies what is on screen
            // and lets you move around inside it, the way pinching does everywhere
            // else on a Mac. ⌘+ and ⌘- are the other thing — they lay the page out
            // again at a bigger size — and both are worth having.
            fresh.allowsMagnification = true
            // WebKit's own two-finger swipe stays off. It drags the page across
            // the window with a picture of the last one behind it; ours is in
            // PageView, and it moves nothing but a disc.
            fresh.allowsBackForwardNavigationGestures = false
            Swipe.calm(fresh)
            web = fresh
            fromWarm = false
        }
        web.onPull = { [weak self] pull in self?.pull = pull }
        web.hasCover = (cover != nil)
        web.onTouch = { [weak self] in self?.uncover() }
        web.onFocus = { [weak self] in
            guard let self else { return }
            self.onFocus?(self)
        }
        web.searchName = { [weak self] in self?.searchName?() }
        web.onSearch = { [weak self] text in
            guard let self else { return }
            self.onSearch?(self, text)
        }
        web.canAskSelection = { [weak self] in self?.canAskSelection?() == true }
        web.onAskSelection = { [weak self] text in
            guard let self else { return }
            self.onAskSelection?(self, text)
        }
        web.isUnderCover = { [weak self] view, point, press in
            self?.isUnderCover?(view, point, press) ?? false
        }
        web.holdForFirstFrame()
        // Pages follow the appearance of the window they are drawn in, and the
        // window follows Settings › Appearance — so a site that honours
        // prefers-color-scheme goes dark with the frame, and not otherwise.
        // Safari's Develop menu can reach it, and so can the page's own
        // Inspect Element — a configuration handed over by an opener included.
        if #available(macOS 13.3, *) { web.isInspectable = true }
        Web.pages.add(web)
        Web.inspector(web.configuration.preferences)
        web.navigationDelegate = delegate
        web.uiDelegate = delegate

        // Each name is cleared before being claimed — registering one twice is
        // a hard crash rather than an error. A tab opened by a link gets a
        // controller of its own (Browser's createWebViewWith), never its
        // opener's.
        let controller = web.configuration.userContentController
        Web.release(controller)
        controller.add(relay, contentWorld: Web.world, name: ScrollRelay.name)
        splitScrollRelay.tab = self
        controller.add(splitScrollRelay, contentWorld: Web.world, name: SplitScrollSyncRelay.name)
        controller.add(veils_, contentWorld: Web.world, name: VeilRelay.name)
        controller.add(images, contentWorld: Web.world, name: ImageRelay.name)
        controller.add(shop, contentWorld: Web.world, name: StoreRelay.name)
        controller.add(forms, contentWorld: Web.world, name: FormRelay.name)
        controller.addScriptMessageHandler(passkeyRelay, contentWorld: Web.world, name: PasskeyRelay.name)
        hovered.tab = self
        controller.add(hovered, contentWorld: .defaultClient, name: HoveredLink.name)
        controller.add(middles, contentWorld: Web.world, name: MiddleRelay.name)
        controller.add(selectionRelay, contentWorld: Web.world, name: SelectionRelay.name)
        controller.add(notifications, contentWorld: Web.world, name: WebNotifications.name)
        if !fromWarm { Shield.shared.protect(controller) }
        built = web
        Tab.byWebView.setObject(self, forKey: web)
        // A tab muted before it went to sleep wakes muted.
        if muted { Muter.set(true, on: web) }
        arm(hiding: veils)

        watch = [
            web.observe(\.title, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let next = self.built?.title ?? ""
                    if self.title != next { self.title = next }
                }
            },
            web.observe(\.url, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self, let fresh = self.built?.url else { return }
                    // about:blank is never a destination. Putting a pinned tab
                    // to sleep loads it deliberately to make WebKit give the
                    // page back — and letting that overwrite the address is how
                    // a pinned tab lost the only thing that could bring it
                    // back, and vanished from the session altogether.
                    guard fresh.absoluteString != "about:blank" else { return }
                    if self.held != nil {
                        if fresh == self.heldOver { return }
                        self.held = nil
                    }
                    let freshHost = fresh.host()?.lowercased()
                    let currentHost = self.address?.host()?.lowercased()
                    let moved = freshHost != currentHost
                    self.address = fresh
                    // Within the same origin — history.pushState, a fragment —
                    // the page on screen is the one at the new address.
                    if let now = self.committed, now.scheme == fresh.scheme, now.host() == fresh.host(), now.port == fresh.port {
                        self.committed = fresh
                    }
                    if moved { self.adoptIcon() }
                    self.readHue()
                }
            },
            web.observe(\.estimatedProgress, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let next = self.built?.estimatedProgress ?? 0
                    if abs(self.progress - next) > 0.01 || next == 0 || next == 1 { self.progress = next }
                }
            },
            web.observe(\.isLoading, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let next = self.built?.isLoading ?? false
                    if self.loading != next { self.loading = next }
                }
            },
            web.observe(\.canGoBack, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let next = self.built?.canGoBack ?? false
                    if self.canGoBack != next { self.canGoBack = next }
                }
            },
            web.observe(\.canGoForward, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let next = self.built?.canGoForward ?? false
                    if self.canGoForward != next { self.canGoForward = next }
                }
            },
            web.observe(\.themeColor, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.readHue() }
            },
            web.observe(\.underPageBackgroundColor, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.readHue() }
            },
        ]

        relay.tab = self
        veils_.tab = self
        forms.tab = self
        passkeyRelay.tab = self
        images.tab = self
        shop.tab = self
        middles.tab = self
        selectionRelay.tab = self
        notifications.tab = self
        notifications.onRequest = { [weak self] host, origin, done in
            self?.onNotificationPermission?(host, origin, done)
        }
        ears.watch(web) { [weak self] on in self?.noisy = on }
        return web
    }

    /// Between two fifths and three times for web pages, or 20%–600% for PDFs
    /// (matching WebKit's own PDF plugin zoom bar).
    func magnify(to value: CGFloat) {
        let pdf = showsPDF
        let wanted = pdf ? min(Tab.pdfZooms.upperBound, max(Tab.pdfZooms.lowerBound, value)) : min(3, max(0.4, value))
        guard abs(wanted - web.pageZoom) > 0.004 else { return }
        web.pageZoom = wanted
        zoom = wanted
        if !pdf { rememberZoom() }
        onZoom?(self, wanted)
    }

    static let pdfZooms: ClosedRange<CGFloat> = 0.2...6

    var showsPDF: Bool {
        guard let web = built, web.responds(to: NSSelectorFromString("_isDisplayingPDF")) else { return false }
        return (web.value(forKey: "_isDisplayingPDF") as? Bool) == true
    }

    func magnify(by factor: CGFloat) { magnify(to: web.pageZoom * factor) }

    /// ⌘0 undoes both kinds of zoom at once — whichever one you reached for —
    /// back to the size every site starts at (or 100% actual size for PDFs).
    func resetZoom() {
        magnify(to: showsPDF ? 1 : Tab.defaultZoom)
        guard web.magnification != 1 else { return }
        web.magnification = 1
        onZoom?(self, 1)
    }

    // MARK: - taking things off the page

    /// What gets injected into the *next* document: the scroll reporter, the
    /// pointing mode, and this site's stylesheet of things you have hidden. The
    /// stylesheet goes in before the document has a body, so nothing is ever
    /// seen arriving and then leaving again.
    @MainActor
    private enum Scripts {
        static let scrollRelay = WKUserScript(source: ScrollRelay.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: Web.world)
        static let mainStartCore = WKUserScript(source: MiddleRelay.watch + "\n" + WebNotifications.bridge, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: Web.world)
        static let mainEndCore = WKUserScript(source: FormRelay.script + "\n" + SelectionRelay.script + "\n" + Frames.rootCustomPropertyGuard, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: Web.world)
        static let frames = Frames.userScript
        static let autoScroll = WKUserScript(source: AutoScroll.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: Web.world)
        static let videoKeys = WKUserScript(source: VideoKeys.script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: Web.world)
        static let splitScrollSync = WKUserScript(source: SplitScrollSyncRelay.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: Web.world)
        static let benchTiming = WKUserScript(source: "performance.setResourceTimingBufferSize(100000)", injectionTime: .atDocumentStart, forMainFrameOnly: true, in: Web.world)
        // Both relays need the same isolated world in every frame. Install
        // them together so embeds pay for a single script evaluation.
        static let frameRelays = WKUserScript(source: ImageRelay.watch + "\n" + PasskeyRelay.bridge, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: Web.world)
        static let hoveredLink = WKUserScript(source: HoveredLink.script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .defaultClient)
        static let windowFullScreenPage = WKUserScript(source: WindowFullScreen.page, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
        static let windowFullScreenBridge = WKUserScript(source: WindowFullScreen.bridge, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: Web.world)
        static let withoutPasskeys = WKUserScript(source: PasskeyRelay.withoutPasskeys(extensions: false), injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
        static let extensionPasskeys = WKUserScript(source: PasskeyRelay.withoutPasskeys(extensions: true), injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
        static let passkeyPage = WKUserScript(source: PasskeyRelay.page, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page)
        static let webNotificationsPage = WKUserScript(source: WebNotifications.page, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page)
    }

    func arm(hiding css: String) {
        veils = css
        guard let built else { return }
        let signature = ArmedSignature(
            scrollRelay: ScrollRelay.on,
            autoScroll: AutoScroll.on,
            videoKeys: VideoKeys.on,
            syncsSplitScroll: syncsSplitScroll,
            bench: bench,
            hoveredLink: HoveredLink.on,
            windowFullScreen: WindowFullScreen.on,
            passkeys: passkeyMode,
            css: css
        )
        guard armedSignature != signature else { return }
        armedSignature = signature
        let controller = built.configuration.userContentController
        controller.removeAllUserScripts()
        if signature.scrollRelay { controller.addUserScript(Scripts.scrollRelay) }
        controller.addUserScript(Scripts.mainStartCore)
        controller.addUserScript(Scripts.mainEndCore)
        if signature.autoScroll { controller.addUserScript(Scripts.autoScroll) }
        if signature.videoKeys { controller.addUserScript(Scripts.videoKeys) }
        if signature.syncsSplitScroll { controller.addUserScript(Scripts.splitScrollSync) }
        // A bench tab keeps every request it made, not WebKit's first 250,
        // for benchmarks/shield_check.py to count.
        if signature.bench { controller.addUserScript(Scripts.benchTiming) }
        // Google's sign-in card without a white box round it (Frames.swift).
        controller.addUserScript(Scripts.frames)
        controller.addUserScript(Scripts.frameRelays)
        // Only while Settings says so: off, pages get nothing at all.
        if signature.hoveredLink {
            controller.addUserScript(Scripts.hoveredLink)
        }
        if signature.windowFullScreen {
            controller.addUserScript(Scripts.windowFullScreenPage)
            controller.addUserScript(Scripts.windowFullScreenBridge)
        }
        // Passkeys stand in the page's own world — they replace the page's
        // functions — and reach Search through a bridge in Search's, off or on:
        // an extension's page script can carry the patch either way (see
        // Passkeys.swift and ExtensionShims.passkeys).
        switch signature.passkeys {
        case .browser: controller.addUserScript(Scripts.passkeyPage)
        case .extensions: controller.addUserScript(Scripts.extensionPasskeys)
        case .off: controller.addUserScript(Scripts.withoutPasskeys)
        }
        controller.addUserScript(Scripts.webNotificationsPage)
        guard !css.isEmpty else { return }
        controller.addUserScript(
            WKUserScript(source: Veiling.style(css), injectionTime: .atDocumentStart, forMainFrameOnly: true, in: Web.world)
        )
    }

    /// The same stylesheet, for the page that is already up.
    func applyVeils(_ css: String) {
        built?.evaluateInSearch(Veiling.style(css))
    }

    private func runVeil(_ call: String) {
        web.evaluateInSearch(Veiling.picker + "\n" + call)
    }

    func startPicking() { runVeil("window.__officeVeil && window.__officeVeil.on()") }
    func stopPicking() { built?.evaluateInSearch("window.__officeVeil && window.__officeVeil.off()") }

    /// Seeks the active `<video>` element on this page (e.g. YouTube timestamp
    /// click from an agent reply) cleanly in place without reloading.
    func seekVideo(to seconds: Int) {
        built?.evaluateJavaScript(YouTubeHelper.seekScript(seconds: seconds), completionHandler: nil)
    }

    func foundSignIn() { onSignIn?(self) }

    /// From the page, in CSS pixels; passed on in points. Page zoom is the
    /// only scale between the two that matters here.
    /// `passwords`: a box of a sign-in with a password, not one only for
    /// passkeys.
    func fieldFocused(_ rect: CGRect?, passwords: Bool = true) {
        guard let rect else {
            onField?(self, nil, false)
            return
        }
        let zoom = built?.pageZoom ?? 1
        onField?(self, CGRect(
            x: rect.minX * zoom, y: rect.minY * zoom,
            width: rect.width * zoom, height: rect.height * zoom
        ), passwords)
    }

    /// A name and password the page has just sent — held, not yet offered.
    /// Whether the sign-in worked is only known afterwards: a page that
    /// comes back without a password box took it, one that still has the
    /// box refused it, and only the first is worth remembering.
    private var sent: (host: String, user: String, password: String, clear: Bool, at: Date)?

    func sentSignIn(user: String, password: String) {
        // The host now, while the page is still the sign-in page: a moment
        // later it may be somewhere else entirely, and that is not where
        // the password belongs.
        guard let host = pageAddress?.host()?.lowercased() else { return }
        let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        sent = (bare, user, password, pageAddress?.scheme?.lowercased() == "http", Date())
    }

    /// The page has moved on — a new document has loaded, or the sign-in
    /// fields have gone. If a password went out recently and there is no
    /// longer a box for it, that is a sign-in that took.
    ///
    /// A new document is judged at once. Fields that a page removed by
    /// itself are given a moment first: a sign-in built into the page closes
    /// its form the instant you press the button and puts it back if the
    /// server says no — and offering in between is offering a password that
    /// may be wrong.
    func settleSignIn(navigated: Bool = true) {
        guard let sent else { return }
        guard Date().timeIntervalSince(sent.at) < 45 else {
            self.sent = nil
            return
        }
        guard navigated else {
            let stamp = sent.at
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                // Only if nothing newer went out in the meantime.
                guard let self, self.sent?.at == stamp else { return }
                self.settleSignIn(navigated: true)
            }
            return
        }
        web.evaluateInSearch("!!(window.__officeForms && window.__officeForms.hasPassword())") { [weak self] still in
            MainActor.assumeIsolated {
                guard let self, let sent = self.sent else { return }
                // The box is still there: a refused sign-in, or the second
                // step of one. Kept for a moment longer, in case the page is
                // still on its way.
                if (still as? Bool) == true { return }
                self.sent = nil
                self.onCredentials?(self, sent.host, sent.user, sent.password, sent.clear)
            }
        }
    }

    /// Puts a remembered name and password where a person would have typed
    /// them. Nothing is echoed back and nothing is written down here.
    /// `done`, when given, hears back `false` for the one case worth saying
    /// something about: the sign-in fields that were there a moment ago,
    /// when this was offered, are gone by the time it actually runs.
    func fill(user: String, password: String, done: ((Bool) -> Void)? = nil) {
        web.evaluateInSearch(
            "window.__officeForms && window.__officeForms.fill(`\(escape(user))`, `\(escape(password))`)"
        ) { result in
            done?((result as? Bool) ?? false)
        }
    }

    func picked(selector: String, label: String, note: String) {
        onPick?(self, selector, label, note)
    }

    /// Show one hidden thing while the pointer rests on its row in the list.
    func peek(_ selector: String, keeping css: String) {
        runVeil("window.__officeVeil && window.__officeVeil.peek(`\(escape(css))`, `\(escape(selector))`)")
    }

    func unpeek(_ css: String) {
        runVeil("window.__officeVeil && window.__officeVeil.unpeek(`\(escape(css))`)")
    }

    private func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "`", with: "\\`")
            .replacingOccurrences(of: "$", with: "\\$")
    }
    func pickingEnded() { onPickEnd?(self) }
    func pickingFailed(_ reason: String) { onPickTrouble?(self, reason) }

    /// Called from the page, a few dozen times a second at most — the script
    /// already waits for a frame before it says anything.
    func scrolled(to y: Double, of ceiling: Double) {
        // In hundredths, and only when that changes. The page reports once a
        // frame while it scrolls — 120 times a second on a 120 Hz screen — and
        // each new value had the window redraw the tab's fill, a third of a
        // core on the thread WebKit needs to put the scrolled page on screen.
        let fraction = ceiling > 0 ? (min(1, max(0, y / ceiling)) * 100).rounded() / 100 : 0
        if fraction != reading { reading = fraction }
    }

    static func isAuthorization(_ url: URL) -> Bool {
        guard url.scheme == "https" || url.scheme == "http", url.lastPathComponent == "authorize" else { return false }
        let names = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.map(\.name) ?? []
        return names.contains("client_id") && names.contains("response_type")
    }

    func go(to url: URL) {
        guard !isChat else { return }
        // Judged by the page it shows, not by how it was made: a tab an
        // extension's page opened with window.open is built from that
        // extension's configuration too. A tab with no page yet was just
        // built for where it is going, so it goes there.
        if let onCross, let here = built?.url ?? address,
           Browser.extensionHost(of: here) != Browser.extensionHost(of: url) {
            onCross(self, url)
            return
        }
        // Set straight away rather than waiting for the observer: the tab has to
        // stop being blank in the same frame the field disappears, or the empty
        // state flashes back for an instant on its way out.
        address = url
        held = nil
        title = ""
        failure = nil
        reading = 0
        reader = false
        typing = false
        immersed = false
        // Sent somewhere new, a sleeping tab is simply awake again — with
        // nothing of where it was before to bring back.
        wakeToken &+= 1
        built?.onMoveToWindow = nil
        let token = wakeToken
        startPending = true
        signInCheck?.cancel()
        signInCheck = nil
        if firstPageStatus != nil { firstPageStatus = nil }
        openingSignIn = Self.isAuthorization(url)
        if committed == nil, url.scheme == "https" || url.scheme == "http" {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
                guard let self, self.wakeToken == token, self.committed == nil,
                      self.failure == nil, self.startPending || self.loading, !self.isBlank else { return }
                self.firstPageStatus = .waiting
            }
        }
        pending = nil
        memory = nil
        picture = nil
        cover = nil
        adoptIcon()
        Shield.shared.whenReady { [weak self] in
            guard let self, self.wakeToken == token, self.startPending else { return }
            self.startPage(url)
        }
    }

    /// Brought back from the last session: everything the row needs to draw it,
    /// and nothing fetched.
    func restore(url: URL, title: String, name: String? = nil) {
        address = url
        self.title = title
        self.name = name
        pending = url
        adoptIcon()
    }

    /// True for a tab that has a place and an address but is holding no page —
    /// brought back from the last session, or put down with ⌘W while pinned.
    var asleep: Bool { pending != nil }

    /// ⌘W on a pinned tab. The letter keeps its place in the row and the
    /// address is remembered; everything the page was holding is let go, so a
    /// pin you are not reading costs a line in a file and nothing else.
    func rest() {
        guard let url = address else { return }
        wakeToken &+= 1
        pending = url
        memory = nil
        picture = nil
        reading = 0
        noisy = false
        stale = false
        pull = nil
        // Loading about:blank here looked like letting the page go, and
        // wasn't: WebKit keeps the document it just left in the back-forward
        // cache — alive, suspended, and still counted by its own origin as an
        // open tab. Coming back then started a second x.com beside a first
        // that would never answer, and the second waited for it until you
        // gave up and reloaded by hand. Only tearing the view down ends the
        // page; the next wake() builds a fresh one, and a fresh one boots.
        discard()
    }

    /// Nobody has looked at this page for a while. Its view goes, as with a
    /// pin put down by hand, but its history and a picture of it stay: the
    /// view built to wake it opens the same page, at the same place, with
    /// Back still going back. What was typed and not sent is the one thing
    /// that can't come back, which is why the browser asks `unsaved` first.
    func sleep(picture: Data?) {
        guard let url = address, let built else { return }
        wakeToken &+= 1
        memory = built.interactionState
        self.picture = picture
        pending = url
        stale = false
        pull = nil
        Stuck.watch(built)
        discard()
    }

    /// Release any decoded wake-cover bitmap under memory pressure; the
    /// compressed JPEG (`picture`) stays for instant re-decode on wake.
    func dropCover() { cover = nil }

    /// Whether the page holds something typed and not yet sent — a draft, a
    /// half-filled form. A page that can't answer is treated as holding
    /// nothing: a PDF, an image, a page whose process has already gone.
    func unsaved(_ done: @escaping (Bool) -> Void) {
        guard let built else { return done(false) }
        built.evaluateInSearch(
            "!!(window.__officeForms && window.__officeForms.unsaved && window.__officeForms.unsaved())"
        ) { value in
            MainActor.assumeIsolated { done((value as? Bool) == true) }
        }
    }

    /// The page as it looks right now, compressed. Drawn by the page's own
    /// process, so a view that is off screen — every tab but the one you are
    /// on — can still be pictured. Nil when there is nothing to draw.
    func snapshot(_ done: @escaping (Data?) -> Void) {
        guard let built else { return done(nil) }
        // Capture at 1x logical width (capped at 960px) instead of full 2x
        // Retina to cut peak wake-cover bitmap RAM by ~4x.
        let shot = WKSnapshotConfiguration()
        shot.afterScreenUpdates = false
        let width = built.bounds.width
        if width > 0 { shot.snapshotWidth = NSNumber(value: min(960, max(1, Double(width)))) }
        built.takeSnapshot(with: shot) { image, _ in
            guard let image, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                return done(nil)
            }
            DispatchQueue.global(qos: .utility).async {
                let data = Tab.jpeg(cg)
                DispatchQueue.main.async { done(data) }
            }
        }
    }

    /// Lightweight visual preview image for the Tab Switcher sneak-peek and
    /// Tab Overview grid. Uses the existing `cover` or compressed `picture`
    /// if asleep; otherwise takes a low-cost 1x WebKit snapshot without a JPEG
    /// round-trip.
    func capturePreview(width: CGFloat = 560, _ done: @escaping (NSImage?) -> Void) {
        if let cover { return done(cover) }
        if let built {
            let shot = WKSnapshotConfiguration()
            shot.afterScreenUpdates = false
            let boundsW = built.bounds.width
            if boundsW > 0 {
                shot.snapshotWidth = NSNumber(value: min(Double(width), max(1, Double(boundsW))))
            }
            built.takeSnapshot(with: shot) { image, _ in
                done(image)
            }
            return
        }
        if let data = picture {
            Task { @MainActor in
                let cg: CGImage? = await Task.detached(priority: .utility) {
                    guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
                    return CGImageSourceCreateImageAtIndex(src, 0, nil)
                }.value
                done(cg.map { NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height)) })
            }
            return
        }
        done(nil)
    }

    nonisolated private static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.55] as CFDictionary)
        return CGImageDestinationFinalize(out) ? data as Data : nil
    }

    /// What the store page's own button should say: added, on its way, or
    /// free to add.
    func tellStore(installed: [String], busy: String?) {
        guard let built,
              let data = try? JSONSerialization.data(withJSONObject: ["installed": installed, "busy": busy.map { $0 as Any } ?? NSNull()]),
              let json = String(data: data, encoding: .utf8)
        else { return }
        built.evaluateInSearch(StoreRelay.script + "\nwindow.__officeStore && window.__officeStore.state(\(json))")
    }

    /// The picture comes off the moment there is something better under it
    /// — the page, painted — or you reach for the page yourself.
    func uncover(after delay: TimeInterval = 0) {
        guard let shown = cover else { return }
        guard delay > 0 else {
            cover = nil
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.cover === shown else { return }
            self.cover = nil
        }
    }

    /// Set when WebKit said the page's process went away while nobody was
    /// looking at the tab. Coming back to it loads the page again rather
    /// than showing the white that is left.
    var stale = false

    /// The process behind this page just died while it was the one on
    /// screen. `reload()`/`reloadFromOrigin()` lean on state the dead
    /// process was keeping — asking for the address back instead is the
    /// same trick `revive()` and the hollow branch of `reload()` already
    /// use, and the one that doesn't depend on anything the crash took with
    /// it. Tried twice: right after a process dies, WebKit doesn't always
    /// accept the very next load, which is what a reload that looks like it
    /// did nothing actually was.
    func recoverFromCrash() {
        guard let address else { return }
        failure = nil
        loadAndVerify(address)
    }

    /// `web.load`, checked a moment later rather than trusted outright: a
    /// load handed to WebKit right after a process just died, or as the
    /// very first thing a freshly-built view is asked to do, doesn't always
    /// take — no error, no navigation, just a view that goes on sitting on
    /// about:blank with nothing left to say so. Still there, or still
    /// answering for a process that's already gone, is asked once more.
    private func loadAndVerify(_ url: URL, state: Any? = nil) {
        // Wait for the stage to take the view back before loading into it. A
        // page loaded while its view is off any window boots as a hidden tab,
        // and a site that holds everything until it is shown — x.com does,
        // right down to making no request at all — can then miss being shown a
        // moment later and sit on its placeholder for good. Coming back to a
        // pinned tab after ⌘W is exactly that: select() asks for the view back
        // and wakes the page in the same breath, one synchronous step ahead of
        // SwiftUI actually putting the view on screen. Driven directly from
        // PageView.viewDidMoveToWindow, with a 1s fallback if no stage attaches.
        wakeToken &+= 1
        let token = wakeToken
        wakeCommitted = false
        let view = web
        var loaded = false
        let startLoad = { [weak self, weak view] in
            guard let self, !loaded, self.wakeToken == token else { return }
            loaded = true
            self.wakeCommitted = false
            view?.onMoveToWindow = nil
            let target = view ?? self.web
            // A tab that slept has its own history to go back to — the page, its
            // back list and its scroll position, in one. Anything else starts
            // from the address.
            if let state {
                target.interactionState = state
            } else {
                target.open(url)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self, self.wakeToken == token, !self.wakeCommitted else { return }
                guard self.built?.url?.absoluteString != "about:blank" else {
                    self.web.open(url)
                    return
                }
                self.web.evaluateJavaScript("document.readyState") { [weak self] _, error in
                    MainActor.assumeIsolated {
                        guard let self, self.wakeToken == token, !self.wakeCommitted,
                              let error = error as NSError?
                        else { return }
                        guard error.domain == WKErrorDomain,
                              error.code == WKError.webContentProcessTerminated.rawValue
                        else { return }
                        self.web.open(url)
                    }
                }
            }
        }
        if view.window != nil {
            startLoad()
        } else {
            view.onMoveToWindow = startLoad
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                startLoad()
            }
        }
    }

    /// Coming back to a tab. A page whose process was taken away out of sight
    /// — memory pressure, a long sleep — comes back as a white rectangle, and
    /// WebKit does not always say so for a view that was out of its window.
    /// Asked anything at all, the page answers with one particular error, and
    /// the answer to that is to load it again.
    private static let reviveProbeCooldown: TimeInterval = 60

    func revive(idleFor: TimeInterval? = nil) {
        guard !isChat else { return }
        // Keeping a Little Window selects the tab. It can still be waiting
        // for Shield or its window and has no WebKit URL to revive yet.
        guard !startPending else { return }
        if stale {
            stale = false
            recoverFromCrash()
            return
        }
        guard !isBlank, pending == nil, !loading, failure == nil else { return }
        // A view with no document behind an address: whatever emptied it, the
        // address is what to show, and reload alone would have nothing to do.
        if hollow, let address {
            web.open(address)
            return
        }
        let elapsed = idleFor ?? Date().timeIntervalSince(touched)
        guard elapsed >= Tab.reviveProbeCooldown else { return }
        web.evaluateJavaScript("document.readyState") { [weak self] _, error in
            MainActor.assumeIsolated {
                guard let self, let error = error as NSError? else { return }
                guard error.domain == WKErrorDomain,
                      error.code == WKError.webContentProcessTerminated.rawValue
                else { return }
                self.recoverFromCrash()
            }
        }
    }

    /// Opened for the first time since the app started, or coming back from
    /// ⌘W while pinned. Answers whether there was anything to wake — the
    /// caller's own `revive()`, right after this, is for a tab that went
    /// quiet a different way, and firing it too here raced this very load
    /// with a second one of its own for the same address.
    @discardableResult
    func wake() -> Bool {
        guard let url = pending else { return false }
        pending = nil
        failure = nil
        reading = 0
        reader = false
        typing = false
        immersed = false
        let state = memory
        memory = nil
        if let picture, let image = NSImage(data: picture) {
            cover = image
            // Whatever happens to the page, the picture doesn't outstay it.
            uncover(after: 4)
        }
        picture = nil
        loadAndVerify(url, state: state)
        return true
    }

    /// A tab opened by a link is not blank, even though WebKit hasn't started
    /// loading it yet. Saying so now keeps the empty state from flashing up in
    /// the frame between the tab appearing and the page committing.
    func setAddressOptimistically(_ url: URL) {
        address = url
        failure = nil
        adoptIcon()
    }

    /// A new tab again: where it was going turned out to be a file, not a
    /// page, and an address kept for it downloads the file once more
    /// whenever the tab is opened (see Browser.dropEmpty).
    func forget() {
        address = nil
        icon = nil
    }

    func touch() { touched = Date() }

    /// True when the web view holds nothing — never loaded, or emptied —
    /// while the tab still names a page. The white page, in other words.
    var hollow: Bool {
        guard let built else { return address != nil }
        guard let there = built.url else { return address != nil }
        return there.absoluteString == "about:blank" && pending == nil && address != nil
    }

    /// A view that has lost its document is given the address back instead:
    /// there is nothing else for it to reload.
    func reload(fromOrigin: Bool = false) {
        guard !startPending else { return }
        // A pin put down with ⌘W has no view left to reload; waking it is
        // the reload.
        guard !wake() else { return }
        reader = false
        if openingSignIn, failure != nil, let address {
            go(to: address)
            return
        }
        if firstPageStatus == .emptySignIn {
            signInCheck?.cancel()
            firstPageStatus = nil
            openingSignIn = true
        }
        if hollow, let address {
            web.open(address)
        } else if fromOrigin {
            web.reloadFromOrigin()
        } else {
            web.reload()
        }
    }
    func stop() {
        if startPending {
            startPending = false
            built?.onMoveToWindow = nil
            firstPageStatus = nil
        }
        web.stopLoading()
    }
    /// Straight through, every time. A page that has to be fetched again is
    /// fetched again — nothing is kept behind to make that look otherwise.
    func back() { web.goBack() }
    func forward() { web.goForward() }

    var backHistory: [WKBackForwardListItem] {
        built?.backForwardList.backList.reversed() ?? []
    }

    var forwardHistory: [WKBackForwardListItem] {
        built?.backForwardList.forwardList ?? []
    }

    func go(to item: WKBackForwardListItem) {
        built?.go(to: item)
    }

    /// Called when the tab is thrown away. Without it the view keeps running
    /// whatever the page left behind — timers, video, sockets.
    func close() {
        if let built { Stuck.watch(built) }
        onZoom = nil
        onAddress = nil
        onTitle = nil
        onHue = nil
        onScrollBy = nil
        isUnderCover = nil
        onLink = nil
        onPick = nil
        onPickEnd = nil
        onSignIn = nil
        onField = nil
        onCredentials = nil
        onNotificationPermission = nil
        discard()
    }

    func splitScrolled(to y: Double, first: Bool, echo: Bool) {
        let was = lastSplitScrollY
        lastSplitScrollY = y
        if !first, !echo, let was, y != was {
            onScrollBy?(self, y - was)
        }
    }

    func setSplitScrollSync(_ on: Bool) {
        guard syncsSplitScroll != on else { return }
        syncsSplitScroll = on
        if !on { lastSplitScrollY = nil }
        arm(hiding: veils)
        built?.evaluateInSearch(on ? SplitScrollSyncRelay.script : SplitScrollSyncRelay.off)
    }

    /// The view and everything listening to it, gone — timers, video,
    /// sockets, and the document WebKit would otherwise keep in its
    /// back-forward cache. The tab keeps its address; `web` builds again the
    /// next time anyone asks for it.
    private func discard() {
        wakeToken &+= 1
        startPending = false
        signInCheck?.cancel()
        signInCheck = nil
        if firstPageStatus != nil { firstPageStatus = nil }
        openingSignIn = false
        armedSignature = nil
        watch = []
        guard let web = built else { return }
        ears.stop()
        notifications.tab = nil
        notifications.onRequest = nil
        built = nil
        Tab.byWebView.removeObject(forKey: web)
        web.onMoveToWindow = nil
        Passkeys.shared.forget(web)
        let controller = web.configuration.userContentController
        Web.release(controller)
        controller.removeAllUserScripts()
        web.onPull = nil
        web.onTouch = nil
        web.onFocus = nil
        web.searchName = nil
        web.onSearch = nil
        web.canAskSelection = nil
        web.onAskSelection = nil
        web.stopWheelGlide()
        web.stopLoading()
        web.navigationDelegate = nil
        web.uiDelegate = nil
        web.removeFromSuperview()
    }
}


/// Whether the page is making noise.
///
/// WebKit knows, but only says so through a name that isn't part of the public
/// framework — so it is asked whether it answers to that name at all before
/// anyone listens, and the tab simply goes without the indicator if it doesn't.
final class AudioWatch: NSObject {
    private static let key = "_isPlayingAudio"

    private weak var web: WKWebView?
    private var tell: ((Bool) -> Void)?

    func watch(_ web: WKWebView, _ tell: @escaping (Bool) -> Void) {
        guard web.responds(to: NSSelectorFromString(AudioWatch.key)) else { return }
        self.web = web
        self.tell = tell
        web.addObserver(self, forKeyPath: AudioWatch.key, options: [.new], context: nil)
    }

    func stop() {
        guard let web, tell != nil else { return }
        web.removeObserver(self, forKeyPath: AudioWatch.key)
        tell = nil
        self.web = nil
    }

    override func observeValue(
        forKeyPath path: String?,
        of object: Any?,
        change: [NSKeyValueChangeKey: Any]?,
        context: UnsafeMutableRawPointer?
    ) {
        guard path == AudioWatch.key else { return }
        let on = (change?[.newKey] as? Bool) ?? false
        DispatchQueue.main.async { self.tell?(on) }
    }

    deinit { stop() }
}

/// The middle button on a link, as the page reports it.
///
/// A middle-click on a link opens it beside the tab you are on, in every
/// other browser, and WebKit leaves that to the browser: it tells the page
/// about the click and hands this app no navigation action for it at all, the
/// way it does for ⌘-click (and where it does report a button, it answers
/// with a mask — 1 left, 2 right, 4 middle — so a check for the middle button
/// as 2 would catch the right one). The page can see the click, though, so
/// the page is asked: its own `auxclick` for the middle button names the link
/// under the pointer, and from there it is an ordinary address to open.
///
/// Only the main frame, only a real link to somewhere this browser
/// would go, and only the middle button. A page's own handler runs as it
/// always did — this says where to, and changes nothing about the click.
///
/// Two things are checked before anything is opened. The event has to carry a
/// real click: a synthesized `auxclick` is not one, so a page that dispatches
/// its own does not get a tab per dispatch. And it has to be unclaimed — a
/// click a page has called `preventDefault` on is a click it has dealt with,
/// which is why this listens as the event comes back up rather than on the
/// way down, where nothing has answered yet.
final class MiddleRelay: NSObject, WKScriptMessageHandler {
    static let name = "officeMiddle"

    weak var tab: Tab?

    static let watch = """
    (function () {
      if (window.__officeMiddle) return;
      window.__officeMiddle = true;
      // Heard on the way down, before the page's own handlers, since some
      // stop the event there — YouTube's links did, and a middle-click on
      // them opened nothing, only some of the time. Whether the page wanted
      // the click for itself is asked once they have all run: a page that
      // prevented it keeps it, as in Chrome.
      // The link is found now: once the event is over its path is empty.
      window.addEventListener('auxclick', function (e) {
        if (e.button !== 1 || !e.isTrusted) return;
        var href = link(e);
        if (!href) return;
        setTimeout(function () {
          if (!e.defaultPrevented) window.webkit.messageHandlers.officeMiddle.postMessage({ href: href });
        }, 0);
      }, true);
      function link(e) {
        // The path, not the parents: a link inside an open shadow root is
        // on it too. An <area> of an image map is a link, and so is an SVG
        // <a>, whose href is an object that holds the address as written.
        var path = e.composedPath();
        for (var i = 0; i < path.length; i++) {
          var el = path[i];
          var tag = el.tagName ? el.tagName.toLowerCase() : '';
          if (tag !== 'a' && tag !== 'area') continue;
          var href = el.href;
          if (href && typeof href === 'object') {
            try { href = href.baseVal ? new URL(href.baseVal, el.baseURI).href : ''; } catch (_) { href = ''; }
          }
          if (!href) continue;
          return href;
        }
        return '';
      }
    })();
    """

    func userContentController(
        _ controller: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard let body = message.body as? [String: Any],
              message.frameInfo.isMainFrame,
              let href = body["href"] as? String,
              let url = URL(string: href),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else { return }
        MainActor.assumeIsolated { [weak self] in
            guard let self, let tab else { return }
            tab.onMiddleClick?(tab, url)
        }
    }
}

/// A web view that reads the two-finger swipe for itself.
final class PageView: WKWebView {
    var onMoveToWindow: (() -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            onMoveToWindow?()
        }
    }

    /// True while a Split View divider is being dragged or animated, so
    /// WebKit's drawing area treats frame updates as an asynchronous live
    /// resize instead of blocking the main thread on DidUpdateGeometry IPC.
    var splitLiveResizing = false
    /// Avoids invoking `onTouch` on every 120 Hz scroll event when no wake cover is shown.
    var hasCover = false
    private var slideWatchdog: DispatchWorkItem?

    override var inLiveResize: Bool {
        splitLiveResizing || super.inLiveResize
    }

    /// Tells the hosting `StageView` + WebKit to switch into async live-resize
    /// mode (with background colour backing) so edge drags and sidebar slides
    /// run at 120 FPS without synchronous `DidUpdateGeometry` main-thread stalls.
    func beginLiveResize() {
        slideWatchdog?.cancel()
        slideWatchdog = nil
        if let stage = superview as? StageView {
            stage.startLiveResize()
        } else if !splitLiveResizing {
            splitLiveResizing = true
            viewWillStartLiveResize()
        }
    }

    /// Arms WebKit async live-resize ahead of an upcoming animated slide while
    /// guarding against slides that end up not resizing the stage.
    func prepareSlideLiveResize() {
        if let stage = superview as? StageView {
            stage.prepareForSlide()
        } else {
            beginLiveResize()
            let work = DispatchWorkItem { [weak self] in
                self?.slideWatchdog = nil
                self?.endLiveResize()
            }
            slideWatchdog = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
        }
    }

    /// Single-reflow GPU slide: resizes the inner WKWebView once to its exact
    /// post-slide width at `t = 0` while `StageView` smoothly masks its bounds.
    func beginSlide(deltaWidth: CGFloat, anchorTrailing: Bool = false) {
        slideWatchdog?.cancel()
        slideWatchdog = nil
        if let stage = superview as? StageView {
            stage.beginSlide(deltaWidth: deltaWidth, anchorTrailing: anchorTrailing)
        } else {
            beginLiveResize()
        }
    }

    func endSlide() {
        slideWatchdog?.cancel()
        slideWatchdog = nil
        if let stage = superview as? StageView {
            stage.endSlide()
        } else {
            endLiveResize()
        }
    }

    private lazy var wheelGlide = WheelGlide(self)

    func glide(_ event: NSEvent) {
        super.scrollWheel(with: event)
    }

    func stopWheelGlide() {
        wheelGlide.stop()
    }

    func endLiveResize() {
        slideWatchdog?.cancel()
        slideWatchdog = nil
        if let stage = superview as? StageView {
            stage.endLiveResize()
        } else if splitLiveResizing {
            splitLiveResizing = false
            viewDidEndLiveResize()
        }
    }

    /// What extensions added to the right-click menu, at the end of it.
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        // WebKit names it for a window, but a new window's page arrives here
        // as a new tab (Browser's createWebViewWith), so it says so.
        if let item = menu.items.first(where: { $0.identifier?.rawValue == "WKMenuItemIdentifierOpenLinkInNewWindow" }) {
            item.title = "Open Link in New Tab"
        }
        if let item = menu.items.first(where: { $0.identifier?.rawValue == "WKMenuItemIdentifierSearchWeb" }) {
            webSearch = (item.target, item.action)
            selection = nil
            selectionURL = url
            let source = url
            let ask = NSMenuItem(title: "Ask graff about Selection", action: #selector(askSelection(_:)), keyEquivalent: "")
            ask.target = self
            ask.isEnabled = false
            if canAskSelection?() == true {
                menu.insertItem(ask, at: (menu.index(of: item) + 1))
            }
            evaluateJavaScript(PageView.selected, in: nil, in: .defaultClient) { [weak self] result in
                guard self?.url == source else { return }
                self?.selection = (try? result.get()) as? String ?? ""
                ask.isEnabled = self?.selection?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            }
            if let name = searchName?() {
                item.title = "Search with \(name)"
                item.target = self
                item.action = #selector(searchSelection(_:))
            }
        }
        guard #available(macOS 15.4, *),
              let tab = Extensions.shared.browser?.tabs.first(where: { $0.built === self })
        else { return }
        let items = Extensions.shared.menuItems(for: tab)
        guard !items.isEmpty else { return }
        menu.addItem(.separator())
        items.forEach { menu.addItem($0) }
    }

    var searchName: (() -> String?)?
    var onSearch: ((String) -> Void)?
    var canAskSelection: (() -> Bool)?
    var onAskSelection: ((String) -> Void)?
    private var selection: String?
    private var selectionURL: URL?

    @objc private func askSelection(_ item: NSMenuItem) {
        guard canAskSelection?() == true, url == selectionURL, let selection else { return }
        onAskSelection?(selection)
    }

    /// The words selected where the right-click was, read when the menu
    /// opens. The selection of a text field is its own, not the page's, so a
    /// field with the caret in it is asked first; a frame with the caret in it
    /// is looked into when it is of the same site. One of another site can't
    /// be, and gives nothing, so WebKit's own action takes the click, as it
    /// always did. A password field gives nothing either.
    static let selected = """
    (function read(doc) {
      var el = doc.activeElement;
      if (el && /^(IFRAME|FRAME)$/.test(el.tagName)) {
        try { return el.contentDocument ? read(el.contentDocument) : ''; } catch (e) { return ''; }
      }
      if (el && (el.tagName === 'TEXTAREA' || (el.tagName === 'INPUT' && el.type !== 'password'))) {
        try {
          var from = el.selectionStart, to = el.selectionEnd;
          if (typeof from === 'number' && typeof to === 'number' && to > from) return el.value.slice(from, to);
        } catch (e) {}
      }
      if (el && el.tagName === 'INPUT' && el.type === 'password') return '';
      var s = doc.getSelection();
      return s ? s.toString() : '';
    })(document)
    """
    private var webSearch: (target: AnyObject?, action: Selector?) = (nil, nil)

    @objc private func searchSelection(_ item: NSMenuItem) {
        defer { selection = nil }
        guard let selection, !selection.isEmpty else {
            if let action = webSearch.action { NSApp.sendAction(action, to: webSearch.target, from: item) }
            return
        }
        let words = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        if !words.isEmpty { onSearch?(words) }
    }

    /// Told where a sideways swipe has got to, and nil when there is none.
    var onPull: ((Pull?) -> Void)?
    /// Told the moment the page is reached for — a click, a scroll — so the
    /// picture of a tab waking up never stands between you and the page.
    var onTouch: (() -> Void)?
    var isUnderCover: ((PageView, NSPoint, Bool) -> Bool)?
    private var covered = false

    private func underCover(_ event: NSEvent, press: Bool = false) -> Bool {
        guard let window, event.window == nil || event.window === window,
              isUnderCover?(self, event.locationInWindow, press) == true
        else {
            covered = false
            return false
        }
        covered = true
        return true
    }

    override func mouseMoved(with event: NSEvent) {
        if underCover(event) { return }
        super.mouseMoved(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        if underCover(event, press: true) { return }
        if hasCover { onTouch?() }
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        if underCover(event, press: true) { return }
        super.rightMouseDown(with: event)
    }

    /// Told when the keys start going to this page — a click, a Tab from
    /// elsewhere, or a page that puts its own search box in focus as it
    /// loads. In a split that's which page is in front (Split.swift).
    var onFocus: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        let took = super.becomeFirstResponder()
        if took { onFocus?() }
        return took
    }

    /// The side buttons a mouse has for back and forward — button 3 and 4.
    /// No standard hands out that numbering; it's the X11 button order
    /// (0 left, 1 right, 2 middle, 3 back, 4 forward) that most mouse
    /// drivers settled on regardless, so it's what a mouse's own firmware
    /// is tuned to send.
    override func otherMouseDown(with event: NSEvent) {
        if underCover(event, press: true) { return }
        switch event.buttonNumber {
        case 3 where canGoBack: goBack()
        case 4 where canGoForward: goForward()
        default: super.otherMouseDown(with: event)
        }
    }

    /// Logi Options+ sends its Back/Forward buttons as a swipe, not buttons
    /// 3 and 4 — deltaX 1 for back, -1 for forward, as Safari reads it.
    override func swipe(with event: NSEvent) {
        if event.deltaX > 0, canGoBack { goBack() }
        else if event.deltaX < 0, canGoForward { goForward() }
        else { super.swipe(with: event) }
    }

    // MARK: - keys the page didn't use

    /// The last key handed to the page. WebKit sends a key the page didn't
    /// use back up the responder chain — the same event, a second time —
    /// where nothing takes it and macOS plays its "can't do that" sound.
    /// Editors that put the text in themselves (X's reply box, anything built
    /// on Draft.js) leave WebKit thinking their keys unused, so typing into
    /// them beeped. Safari keeps those quiet, and so does this view. The
    /// app's own shortcuts never get this far: its key monitor takes them
    /// before the page sees the key.
    private var handed: NSEvent?
    /// How many came back unused and were kept quiet, for the bench.
    static var quieted = 0

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if ShortcutStore.shared.isAgentToggle(event) {
            _ = ContentView.keyHook?(event)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if let handed, PageView.same(handed, event) {
            self.handed = nil
            PageView.quieted += 1
            return
        }
        handed = event
        super.keyDown(with: event)
    }

    /// The same key press: the event WebKit sends back is the one it was
    /// given, and no two presses share a timestamp.
    static func same(_ one: NSEvent, _ other: NSEvent) -> Bool {
        one === other || (one.timestamp == other.timestamp && one.keyCode == other.keyCode && one.type == other.type)
    }

    // MARK: - the first frame

    /// A web view that has never drawn is opaque white. In a dark window that
    /// is a flash of it between a link that opens a tab and the page arriving,
    /// so a fresh view starts unseen, over the window's own ground, and comes
    /// in once WebKit says there is something on it worth seeing.
    private(set) var unpainted = false

    /// WebKit says when the first frame is only through names outside the
    /// public framework, so it is asked whether it answers to them first. One
    /// that doesn't gets a view shown straight away, as before.
    func holdForFirstFrame() {
        let observe = NSSelectorFromString("_setObservedRenderingProgressEvents:")
        guard responds(to: observe) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, UInt) -> Void
        unsafeBitCast(method(for: observe), to: Setter.self)(self, observe, PageView.firstFrame)
        unpainted = true
        alphaValue = 0
    }

    /// In at once: WebKit says the first visually non-empty layout is ready,
    /// so show the page immediately without an artificial opacity fade.
    func showFirstFrame() {
        guard unpainted else { return }
        unpainted = false
        alphaValue = 1
    }

    /// _WKRenderingProgressEventFirstVisuallyNonEmptyLayout — the moment
    /// Safari takes down the picture it shows while a page comes back.
    static let firstFrame: UInt = 1 << 1

    // MARK: - two fingers sideways

    private enum Axis { case across, down }

    private var sideways: CGFloat = 0
    private var gatheredX: CGFloat = 0
    private var gatheredY: CGFloat = 0
    private var axis: Axis?
    /// Which way the gesture set off, decided once and kept. Turning round
    /// mid-swipe pulls the disc back; it never becomes the other disc.
    private var back = true
    /// The page's word on whether this swipe is its own. Nil until it says.
    private var free: Bool?
    private var asked: Date?
    /// Already went somewhere, or was refused: nothing more this gesture.
    private var spent = false
    private var armedNow = false
    private var showing = false
    private var going = false
    private var pulls = 0

    /// How far the fingers travel before letting go means it. It was 110,
    /// and going back took a long reach across the trackpad — "too far",
    /// people said; Safari goes on less.
    private static let arm: CGFloat = 70
    /// A quick flick goes too, short of that, as it does in Safari: at least
    /// this far, within `flickTime` of setting off.
    private static let flick: CGFloat = 30
    private static let flickTime: TimeInterval = 0.25
    /// Less than this and there is nothing to show yet — or nothing left to.
    private static let show: CGFloat = 6

    // MARK: - two fingers together

    // The pinch itself is WebKit's own: during the gesture it scales the
    // rendered layers on the GPU around the fingers and only lays the page
    // out again once they lift. Doing the same from here — a real change of
    // scale on every event — was measured at a few frames a second, and the
    // public `setMagnification(_:centeredAt:)` ignores its point and resets
    // the scroll besides, so the pinch stays with WebKit. What is handled
    // here is the one-shot gesture WebKit does not do well on its own.

    /// Two fingers, tapped twice: the block under them fills the width, the
    /// way Safari's smart zoom does; tapped again, the page is back at its
    /// own size with the same spot still under the fingers. The page picks
    /// the block — it is the only one that knows where a column ends.
    override func smartMagnify(with event: NSEvent) {
        guard allowsMagnification else {
            super.smartMagnify(with: event)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        let js = PageView.smart(x: point.x, y: point.y, scale: magnification, width: bounds.width)
        evaluateJavaScript(js) { [weak self] value, _ in
            MainActor.assumeIsolated {
                guard let self, let text = value as? String, let data = text.data(using: .utf8),
                      let zoom = try? JSONDecoder().decode(SmartZoom.self, from: data)
                else { return }
                self.setMagnification(zoom.scale, centeredAt: point)
                self.evaluateJavaScript("window.scrollTo(\(zoom.x), \(zoom.y))")
            }
        }
    }

    private struct SmartZoom: Decodable {
        var scale: CGFloat
        var x: CGFloat
        var y: CGFloat
    }

    /// Where a smart zoom should land: the scale that fits the block under
    /// the fingers to the width, and the scroll that puts it there with the
    /// tapped spot at the same height. Zoomed in already, it is the way back.
    /// Scroll positions are CSS pixels of the whole page — `window.scrollTo`
    /// moves the magnified view here even on a page whose own overflow is
    /// hidden — and they are read before the scale changes, since the
    /// change itself sends the scroll to the corner.
    static func smart(x: CGFloat, y: CGFloat, scale: CGFloat, width: CGFloat) -> String {
        """
        (function (x, y, s, W) {
          var ox = window.scrollX, oy = window.scrollY;
          var cx = x / s, cy = y / s;
          if (s > 1.05) {
            return JSON.stringify({ scale: 1, x: Math.max(0, ox + cx - x), y: Math.max(0, oy + cy - y) });
          }
          var el = document.elementFromPoint(cx, cy);
          if (!el) return null;
          // The innermost block wide enough to be a column of something — a
          // paragraph's column, a card, a feed — rather than the whole page's
          // layout, which is what walking up to a wide ancestor finds.
          var vw = W / s, best = null, enough = Math.max(240, vw * 0.2);
          for (var e = el; e && e !== document.documentElement; e = e.parentElement) {
            var r = e.getBoundingClientRect();
            if (r.width < 80 || r.height < 16) continue;
            var d = getComputedStyle(e).display;
            if (d === 'inline' || d === 'contents') continue;
            if (!best) best = r;
            if (r.width >= enough) { best = r; break; }
          }
          if (!best) best = el.getBoundingClientRect();
          var pad = 12;
          var target = Math.max(1, Math.min(3, W / (best.width + 2 * pad)));
          if (target < 1.15) target = Math.min(3, s * 2);
          return JSON.stringify({
            scale: target,
            x: Math.max(0, ox + best.left - pad),
            y: Math.max(0, oy + cy - y / target)
          });
        })(\(x), \(y), \(scale), \(width))
        """
    }

    override func scrollWheel(with event: NSEvent) {
        if hasCover { onTouch?() }
        if wheelGlide.take(event) { return }
        // The page gets every event first and scrolls as it always did. The
        // swipe is only read, never taken.
        super.scrollWheel(with: event)
        // Only a live trackpad gesture — not its glide afterwards, and not a
        // mouse wheel, which has no beginning or end to speak of.
        guard event.momentumPhase == [] else { return }

        switch event.phase {
        case .mayBegin, .began:
            sideways = 0
            gatheredX = 0
            gatheredY = 0
            axis = nil
            free = nil
            asked = nil
            spent = false
            armedNow = false
            showing = false
            // A disc still on its way out belongs to the last gesture. It is
            // already invisible; it is only taken off the stage so the next
            // one arrives fresh rather than fading back in.
            pulls += 1
            if going {
                going = false
                onPull?(nil)
            }
        case .changed:
            guard !spent else { return }
            if axis == nil {
                // A few points in, the gesture has shown which way it means
                // to go. Only a clearly sideways one is read further.
                gatheredX += abs(event.scrollingDeltaX)
                gatheredY += abs(event.scrollingDeltaY)
                sideways += event.scrollingDeltaX
                guard gatheredX + gatheredY > 6 else { return }
                axis = gatheredX > gatheredY * 1.3 ? .across : .down
                if axis == .down {
                    spent = true
                    return
                }
                back = sideways > 0
                // Nowhere to go that way: nothing to show, and nothing more
                // to read from this gesture.
                if back ? !canGoBack : !canGoForward {
                    spent = true
                    return
                }
                asked = Date()
                // One-shot horizontal overflow probe ONLY on a sideways swipe —
                // zero wheel/scroll JS listeners exist during vertical scrolling.
                let pt = convert(event.locationInWindow, from: nil)
                let zoom = max(0.25, pageZoom)
                let px = pt.x / zoom
                let py = (isFlipped ? pt.y : (bounds.height - pt.y)) / zoom
                let gesture = pulls
                evaluateInSearch(Swipe.probe(x: px, y: py, dx: -sideways)) { [weak self] result in
                    MainActor.assumeIsolated {
                        guard let self, self.pulls == gesture else { return }
                        let taken = (result as? Bool) ?? false
                        self.answer(free: !taken)
                    }
                }
                tell()
                return
            }
            sideways += event.scrollingDeltaX
            tell()
        case .ended:
            release()
        case .cancelled:
            spent = true
            settle(nil)
        default:
            break
        }
    }

    /// The page has said whether the swipe would scroll something.
    func answer(free yes: Bool) {
        guard axis != .down, !spent else { return }
        guard yes else {
            free = false
            spent = true
            settle(nil)
            return
        }
        guard free == nil else { return }
        free = true
        tell()
    }

    /// Only the distance in the direction it set off in. Past the origin the
    /// other way is just nought.
    private var travel: CGFloat { max(0, back ? sideways : -sideways) }

    private func tell() {
        if free == nil, let asked, Date().timeIntervalSince(asked) > 0.18 {
            // A page that never answers — a PDF, a page that failed to load —
            // still has to be leavable by hand.
            free = true
        }
        guard free == true else { return }

        let travel = travel
        // Drawn all the way back, the disc goes; drawn out again, it returns.
        // Nothing is decided until the fingers lift.
        guard travel >= PageView.show else {
            if showing { settle(nil) }
            return
        }

        let armed = travel >= PageView.arm
        if armed != armedNow {
            // Two different taps: one for reaching it, a lighter one for
            // stepping back from it, so you know without looking that
            // letting go now is safe.
            NSHapticFeedbackManager.defaultPerformer.perform(
                armed ? .levelChange : .alignment, performanceTime: .now
            )
        }
        armedNow = armed
        settle(Pull(back: back, travel: travel, armed: armed, going: false))
    }

    private func release() {
        defer { spent = true }
        let flicked = !spent && free == true && travel >= PageView.flick
            && (asked.map { Date().timeIntervalSince($0) <= PageView.flickTime } ?? false)
        guard !spent, free == true, armedNow || flicked else {
            settle(nil)
            return
        }
        going = true
        settle(Pull(back: back, travel: travel, armed: true, going: true))
        if back { goBack() } else { goForward() }
        pulls += 1
        let mine = pulls
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) { [weak self] in
            guard let self, pulls == mine else { return }
            going = false
            settle(nil)
        }
    }

    private func settle(_ pull: Pull?) {
        showing = pull != nil
        onPull?(pull)
    }

}

/// Carries the page's scroll position back to its tab.
///
/// A content controller holds its handlers strongly, so this stands between the
/// two rather than the tab registering itself — otherwise a closed tab is kept
/// alive by the very page it was told to stop showing.
final class ScrollRelay: NSObject, WKScriptMessageHandler {
    static let name = "officeScroll"
    @MainActor static var on = true

    weak var tab: Tab?

    func userContentController(
        _ controller: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard let body = message.body as? [String: Any] else { return }
        if let side = body["side"] as? String {
            MainActor.assumeIsolated { tab?.web.answer(free: side == "free") }
            return
        }
        guard let y = body["y"] as? Double,
              let ceiling = body["max"] as? Double
        else { return }
        MainActor.assumeIsolated { tab?.scrolled(to: y, of: ceiling) }
    }

    /// Reports reading progress strictly on trailing-edge debounce / native
    /// `scrollend` — zero `scrollHeight` layout reads, zero IPC, and zero
    /// SwiftUI `ReadingFill` redraws during active 120 Hz scrolling across
    /// every website (verified by `Browse.ScrollFastPath`).
    static let script = """
    (function () {
      var timer = null;
      var lastPct = -1;
      function tell() {
        if (timer !== null) { clearTimeout(timer); timer = null; }
        var root = document.documentElement;
        var y = window.scrollY || root.scrollTop || 0;
        var ceiling = Math.max(1, (root.scrollHeight || 0) - window.innerHeight);
        var pct = Math.round(Math.min(1, Math.max(0, y / ceiling)) * 100);
        if (lastPct >= 0 && pct !== 0 && pct !== 100 && Math.abs(pct - lastPct) < 2) return;
        lastPct = pct;
        window.webkit.messageHandlers.\(name).postMessage({ y: y, max: ceiling });
      }
      if ('onscrollend' in window) {
        window.addEventListener('scrollend', tell, { passive: true });
      } else {
        window.addEventListener('scroll', function () {
          if (timer !== null) clearTimeout(timer);
          timer = setTimeout(tell, 180);
        }, { passive: true });
      }
      tell();
    })();
    """
}

/// Opt-in scroll relay installed only on tabs actively participating in a
/// Split View with Sync Scrolling enabled (kept completely separate from
/// `ScrollRelay` so 120 Hz scrolling on normal tabs pays zero overhead).
final class SplitScrollSyncRelay: NSObject, WKScriptMessageHandler {
    static let name = "browseSplitScroll"
    static let off = "window.__browseSplitSync = false;"

    weak var tab: Tab?

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let y = body["y"] as? Double
        else { return }
        let first = body["first"] as? Bool ?? false
        let echo = body["echo"] as? Bool ?? false
        MainActor.assumeIsolated {
            tab?.splitScrolled(to: y, first: first, echo: echo)
        }
    }

    static let script = """
    (function () {
      window.__browseSplitSync = true;
      if (window.__browseSplitSyncInstalled) {
        window.__browseSplitSyncReset && window.__browseSplitSyncReset();
        return;
      }
      window.__browseSplitSyncInstalled = true;
      var waiting = false;
      function tell(first) {
        if (!window.__browseSplitSync) return;
        var root = document.documentElement;
        var y = window.scrollY || (root && root.scrollTop) || 0;
        var mark = window.__browseSynced;
        window.__browseSynced = null;
        var echo = mark != null && Math.abs(y - mark) < 1;
        window.webkit.messageHandlers.\(name).postMessage({ y: y, first: !!first, echo: echo });
      }
      window.__browseSplitSyncReset = function () { tell(true); };
      window.addEventListener('scroll', function () {
        if (!window.__browseSplitSync || waiting) return;
        waiting = true;
        requestAnimationFrame(function () { waiting = false; tell(false); });
      }, { passive: true });
      window.addEventListener('pageshow', function (e) { if (e.persisted) tell(true); });
      tell(true);
    })();
    """
}



extension WKWebView {
    /// An address, or a file on this Mac. WebKit reads a file only when told
    /// which folder the page may read from, and loads nothing at all
    /// otherwise: an .html double-clicked in the Finder, once Search is the
    /// Mac's browser, opened a tab that stayed empty.
    func open(_ url: URL) {
        if url.isFileURL {
            loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            load(URLRequest(url: url))
        }
    }

    /// JavaScript run in Search's own world (see Web.world), where its page
    /// scripts are, answered the way `evaluateJavaScript` answers: the value,
    /// or nil for none or an error.
    func evaluateInSearch(_ js: String, then: ((Any?) -> Void)? = nil) {
        evaluateJavaScript(js, in: nil, in: Web.world) { result in
            then?(try? result.get())
        }
    }
}
