import CryptoKit
import WebKit

// The ad blocker. No settings, no counter, no shield icon going green — it is
// compiled once and then it is simply true that the page is lighter.
//
// A content rule list is enforced inside WebKit's networking, before a request
// is made and before a stylesheet is applied, so this costs nothing at run time
// in the way a JavaScript blocker does.
//
// Three lists. A short one of our own, restored or compiled first,
// so blocking starts with the first page. Then EasyList and EasyPrivacy, as
// ./shield-lists converts them and the app carries them (Resources/Shield): one
// list of what's never fetched, one of what's hidden. Those are 130,000 rules,
// a few seconds to compile, so WebKit keeps the compiled copy and only a new
// set of lists — a new release — is compiled again, in the background, with
// the short list standing in until it's done.

@MainActor
final class Shield: ObservableObject {
    static let shared = Shield()

    /// What's compiled so far, in the order it arrived.
    private(set) var lists: [WKContentRuleList] = []

    /// Tracks each controller's current host and how many of `lists` (plus the
    /// optional cookie-banner rule list) are attached, avoiding WebKit rule-list
    /// tear-down/re-attach IPC on normal navigations.
    private final class ControllerState {
        var host: String
        var attachedCount: Int
        var cookieAttached: Bool

        init(host: String, attachedCount: Int, cookieAttached: Bool) {
            self.host = host
            self.attachedCount = attachedCount
            self.cookieAttached = cookieAttached
        }
    }

    /// Every page's controller, with the site it's on (empty until it's
    /// going somewhere), so a list that arrives late reaches the pages open
    /// already — except on the sites it's paused for.
    private let controllers = NSMapTable<WKUserContentController, ControllerState>.weakToStrongObjects()

    /// Set the one time compiling our own list didn't work. The toggle in
    /// Settings can say "on" all it wants; nothing is actually blocked until
    /// this is nil, so it is the one thing worth telling a person about
    /// rather than failing the quiet way a missing ad is quiet.
    @Published private(set) var trouble: String?

    /// On unless somebody said otherwise. Every tab's controller is told when
    /// this changes, so it takes effect on the next request rather than the
    /// next launch.
    var enabled = true
    var blocksCookieBanners = false
    private var cookieList: WKContentRuleList?
    private var compilingCookies = false

    /// Sites it is off for — the ones it broke. A checkout that never
    /// finishes, a video that never starts: switching off here, for this site,
    /// beats switching off everywhere and forgetting to switch back.
    private(set) var paused: Set<String> = Set(
        Store.settings.stringArray(forKey: "shield.paused") ?? []
    )

    func isPaused(on host: String?) -> Bool {
        guard let host else { return false }
        return paused.contains(host)
    }

    func pause(_ host: String, _ off: Bool) {
        if off { paused.insert(host) } else { paused.remove(host) }
        Store.settings.set(Array(paused).sorted(), forKey: "shield.paused")
    }

    /// Before each page: the lists go on or off for the site this tab is
    /// heading to. A rule list is enforced from the moment it is added, so
    /// doing this at the navigation is what makes "off for this site" true
    /// for the whole page rather than for the second half of it.
    func tune(_ controller: WKUserContentController, for host: String?) {
        let hostKey = host ?? ""
        let paused = isPaused(on: host)
        let want = enabled && !paused
        let wantCookie = blocksCookieBanners && !paused
        if let state = controllers.object(forKey: controller) {
            state.host = hostKey
            sync(controller, state: state, want: want, wantCookie: wantCookie)
            return
        }
        // Unregistered controller (e.g. external caller): ensure clean initial state.
        let state = ControllerState(host: hostKey, attachedCount: 0, cookieAttached: false)
        controllers.setObject(state, forKey: controller)
        lists.forEach { controller.remove($0) }
        if let cookieList { controller.remove(cookieList) }
        if want {
            lists.forEach { controller.add($0) }
            state.attachedCount = lists.count
        }
        if wantCookie, let cookieList {
            controller.add(cookieList)
            state.cookieAttached = true
        }
    }

    private func sync(_ controller: WKUserContentController, state: ControllerState, want: Bool, wantCookie: Bool) {
        if want {
            if state.attachedCount < lists.count {
                for i in state.attachedCount..<lists.count {
                    controller.add(lists[i])
                }
                state.attachedCount = lists.count
            }
        } else if state.attachedCount > 0 {
            lists.forEach { controller.remove($0) }
            state.attachedCount = 0
        }

        if let cookieList {
            if wantCookie, !state.cookieAttached {
                controller.add(cookieList)
                state.cookieAttached = true
            } else if !wantCookie, state.cookieAttached {
                controller.remove(cookieList)
                state.cookieAttached = false
            }
        } else {
            state.cookieAttached = false
        }
    }

    /// Toggles native cookie-banner blocking across all active controllers.
    func setCookieBlocking(_ on: Bool) {
        blocksCookieBanners = on
        if on, cookieList == nil, !compilingCookies {
            compileCookieList()
        }
        resyncAllControllers()
    }

    private func resyncAllControllers() {
        for controller in controllers.keyEnumerator().allObjects as? [WKUserContentController] ?? [] {
            guard let state = controllers.object(forKey: controller) else { continue }
            let host = state.host.isEmpty ? nil : state.host
            let paused = isPaused(on: host)
            sync(controller, state: state, want: enabled && !paused, wantCookie: blocksCookieBanners && !paused)
        }
    }

    private func compileCookieList() {
        guard !compilingCookies, let spec = CookieShield.spec, let store = WKContentRuleListStore.default() else { return }
        compilingCookies = true
        let identifier = spec.identifier
        let json = spec.json
        store.getAvailableContentRuleListIdentifiers { kept in
            for old in kept ?? [] where old.hasPrefix("office-cookies") && old != identifier {
                store.removeContentRuleList(forIdentifier: old) { _ in }
            }
        }
        store.lookUpContentRuleList(forIdentifier: identifier) { [weak self] found, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let found {
                    self.compilingCookies = false
                    self.cookieList = found
                    self.resyncAllControllers()
                    return
                }
                store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: json) { [weak self] compiled, error in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.compilingCookies = false
                        guard let compiled else {
                            NSLog("shield: cookie banner rules didn't compile: \(error?.localizedDescription ?? "unknown")")
                            return
                        }
                        self.cookieList = compiled
                        self.resyncAllControllers()
                    }
                }
            }
        }
    }

    /// Third parties whose only job is to watch or to sell. First-party
    /// requests are untouched: a site's own scripts are the site.
    private static let unwanted = [
        "doubleclick.net", "googlesyndication.com", "googleadservices.com",
        "googletagservices.com", "google-analytics.com", "googletagmanager.com",
        "adservice.google.com", "amazon-adsystem.com", "adnxs.com", "adsrvr.org",
        "criteo.com", "criteo.net", "taboola.com", "outbrain.com",
        "rubiconproject.com", "pubmatic.com", "openx.net", "casalemedia.com",
        "smartadserver.com", "sharethrough.com", "indexww.com", "bidswitch.net",
        "33across.com", "teads.tv", "moatads.com", "adroll.com",
        "scorecardresearch.com", "quantserve.com", "chartbeat.com",
        "hotjar.com", "mouseflow.com", "fullstory.com", "clarity.ms",
        "mixpanel.com", "amplitude.com", "segment.com", "segment.io",
        "branch.io", "appsflyer.com", "adjust.com", "analytics.tiktok.com",
        "connect.facebook.net", "ads-twitter.com", "analytics.twitter.com",
    ]

    /// The few slots that are reliably an advertisement and nothing else. Kept
    /// deliberately short — a generous cosmetic list is how a blocker starts
    /// eating the page it was meant to clean.
    private static let slots = [
        ".adsbygoogle", "ins.adsbygoogle", "div[id^=\"google_ads_\"]",
        "div[id^=\"div-gpt-ad\"]", "div[id^=\"taboola-\"]", "#taboola-below-article",
        "iframe[src*=\"doubleclick.net\"]", "iframe[src*=\"googlesyndication\"]",
        "iframe[src*=\"amazon-adsystem\"]",
    ]

    private var compiling = false
    private var held: [() -> Void] = []
    private var settled = false

    /// Runs `load` immediately, or waits up to 1 second once per launch while
    /// the initial block list compiles so first-launch tabs don't leak ads.
    func whenReady(_ load: @escaping () -> Void) {
        guard !settled, compiling, enabled else { return load() }
        if held.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                MainActor.assumeIsolated { self?.release() }
            }
        }
        held.append(load)
    }

    private func release() {
        settled = true
        let loads = held
        held = []
        loads.forEach { $0() }
    }

    /// Reddit's promoted post elements in its light DOM (feed, comments, sidebar).
    private static let reddit = [
        "shreddit-ad-post", "shreddit-comments-page-ad", "shreddit-sidebar-ad",
        "shreddit-dynamic-ad-link", "comment-tree-ad", ".promotedlink",
    ]

    private static let builtinSpec: (identifier: String, json: String)? = {
        var rules: [[String: Any]] = Shield.unwanted.map { domain in
            let escaped = domain.replacingOccurrences(of: ".", with: "\\.")
            return [
                "trigger": [
                    "url-filter": "^https?://([^/]+\\.)?\(escaped)",
                    "load-type": ["third-party"],
                ],
                "action": ["type": "block"],
            ]
        }
        rules.append([
            "trigger": ["url-filter": ".*"],
            "action": ["type": "css-display-none", "selector": Shield.slots.joined(separator: ", ")],
        ])
        rules.append([
            "trigger": ["url-filter": ".*", "if-domain": ["*reddit.com"]],
            "action": ["type": "css-display-none", "selector": Shield.reddit.joined(separator: ", ")],
        ])
        // WebKit indexes compiled rules by the digest below. Dictionary
        // iteration order varies across launches even when every rule matches.
        guard let data = try? JSONSerialization.data(withJSONObject: rules, options: .sortedKeys),
              let json = String(data: data, encoding: .utf8)
        else { return nil }
        let digest = SHA256.hash(data: data).prefix(6).map { String(format: "%02x", $0) }.joined()
        return ("office-shield-\(digest)", json)
    }()

    func compile() {
        guard lists.isEmpty, !compiling else { return }
        compiling = true
        trouble = nil
        guard let builtin = Shield.builtinSpec else {
            compiling = false
            trouble = "Couldn't build the block list"
            release()
            return
        }

        guard let store = WKContentRuleListStore.default() else {
            compiling = false
            trouble = "WebKit has nowhere to compile it"
            release()
            return
        }
        let builtinIdentifier = builtin.identifier
        let json = builtin.json
        store.getAvailableContentRuleListIdentifiers { kept in
            for old in kept ?? [] where old.hasPrefix("office-shield") && old != builtinIdentifier {
                store.removeContentRuleList(forIdentifier: old) { _ in }
            }
        }
        store.lookUpContentRuleList(forIdentifier: builtinIdentifier) { [weak self] found, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let found {
                    self.compiling = false
                    self.arrived(found)
                    self.release()
                    self.bring(store)
                    return
                }
                store.compileContentRuleList(
                    forIdentifier: builtinIdentifier,
                    encodedContentRuleList: json
                ) { [weak self] compiled, error in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.compiling = false
                        guard let compiled else {
                            self.trouble = error?.localizedDescription ?? "Compiling the block list failed"
                            self.release()
                            return
                        }
                        self.arrived(compiled)
                        self.release()
                        self.bring(store)
                    }
                }
            }
        }
    }

    // MARK: - EasyList and EasyPrivacy

    /// Where ./shield-lists put them: in the app, or beside the source for a
    /// `swift build` run.
    private nonisolated static var folder: URL? {
        if let bundled = Bundle.main.url(forResource: "Shield", withExtension: nil) { return bundled }
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("../../Assets/Shield", isDirectory: true)
            .standardizedFileURL
        return FileManager.default.fileExists(atPath: source.path) ? source : nil
    }

    /// Each of the carried lists: the compiled copy if this set was
    /// compiled before, else compiled now, off to one side. Copies of older
    /// sets are thrown away once this one is in.
    private func bring(_ store: WKContentRuleListStore) {
        guard let folder = Shield.folder,
              let version = try? String(contentsOf: folder.appendingPathComponent("version"), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
              !version.isEmpty
        else { return }
        // v6 batches adjacent simple selectors with the same host exemptions.
        // As in v5, the list preserves 100% of domain-scoped rules while
        // structurally restricting global (non-`if-domain`) rules to fast,
        // unambiguous, explicitly ad-named `#id`/`.class` selectors (>= 10
        // chars, no `unless-domain` breakage history, no unindexed CSS). This
        // prevents minified/Closure/Webpack class collisions (like `.ads`
        // hiding Gmail's `<div class="adn ads">` or short `.ad*` classes
        // hiding content on other web apps) across EVERY site on the web, and
        // cuts global StyleResolver work ~7.5x.
        let wanted = [
            ("network", "shield-network-\(version)"),
            ("cosmetic", "shield-cosmetic-v6-\(version)"),
        ]

        store.getAvailableContentRuleListIdentifiers { kept in
            for old in kept ?? [] where old.hasPrefix("shield-") && !wanted.contains(where: { $0.1 == old }) {
                store.removeContentRuleList(forIdentifier: old) { _ in }
            }
        }
        for (name, identifier) in wanted {
            store.lookUpContentRuleList(forIdentifier: identifier) { [weak self] found, _ in
                MainActor.assumeIsolated {
                    if let found {
                        self?.arrived(found)
                        return
                    }
                    let file = folder.appendingPathComponent("\(name).json.xz")
                    Task.detached(priority: .utility) {
                        guard let packed = try? Data(contentsOf: file),
                              let json = try? (packed as NSData).decompressed(using: .lzma) as Data,
                              let text = (name == "cosmetic" ? Shield.pruneSlowGlobalCosmetics(json) : nil)
                                  ?? String(data: json, encoding: .utf8)
                        else {
                            NSLog("shield: couldn't open \(file.lastPathComponent)")
                            return
                        }
                        await MainActor.run {
                            store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: text) { [weak self] compiled, error in
                                MainActor.assumeIsolated {
                                    guard let compiled else {
                                        NSLog("shield: \(name) didn't compile: \(error?.localizedDescription ?? "no reason given")")
                                        return
                                    }
                                    self?.arrived(compiled)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Structurally hardens EasyList's cosmetic list so global rules can never
    /// hide legitimate content on ANY site (e.g. `.ads`, `.ad10`, `.adHz`
    /// colliding with minified Closure/Webpack/React classes on Gmail or other
    /// web apps — because WebKit content blockers drop `#@#` / `$generichide`
    /// cosmetic exceptions):
    ///
    /// - Preserves 100% of domain-scoped rules (`if-domain` present).
    /// - Drops any global rule that uses unindexed CSS (`[`, ` `, `>`, `+`, `~`, `:`).
    /// - Drops any global rule that already carries an `unless-domain` list
    ///   (proven history of breaking real sites in EasyList, like `.ads`).
    /// - Keeps global `#id`/`.class` rules ONLY when the identifier is at least
    ///   10 characters long and contains an unambiguous ad-network or ad-slot
    ///   marker (`adsbygoogle`, `doubleclick`, `taboola`, `ad-banner`, `adslot`,
    ///   `advertis`, etc.), shrinking global rules from ~14,000 to ~1,800.
    /// - Also exempts ultra-heavy hashed-class web apps from global cosmetic
    ///   overhead while keeping all 106k+ network ad/tracker rules active.
    nonisolated static func pruneSlowGlobalCosmetics(_ data: Data) -> String? {
        guard let rules = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        let slowChars: Set<Character> = ["[", " ", ">", "+", "~", ":"]
        let safeMarkers = [
            "adsbygoogle", "google_ads", "google-ads", "doubleclick", "googlesyndication",
            "taboola", "outbrain", "amazon-ad", "gpt-ad", "gpt_ad", "dfp-", "dfp_",
            "advertis", "ad-banner", "ad_banner", "ad-container", "ad_container",
            "ad-wrapper", "ad_wrapper", "ad-slot", "ad_slot", "ad-unit", "ad_unit",
            "ad-leaderboard", "ad_leaderboard", "ad-skyscraper", "ad_skyscraper",
            "sponsored-", "sponsored_", "promo-ad", "banner-ad", "banner_ad",
            "prebid", "mgid", "revcontent", "criteo", "pubmatic", "adthrive",
            "mediavine", "ezoic", "adnxs", "adslot", "adunit", "adbanner",
            "adwrapper", "adcontainer", "ad-placeholder", "ad_placeholder",
        ]
        let exemptGlobalHosts = [
            "*mail.google.com", "*docs.google.com", "*drive.google.com", "*calendar.google.com",
            "*x.com", "*twitter.com",
            "*github.com", "*linear.app", "*notion.so", "*figma.com", "*slack.com", "*discord.com",
        ]
        var lean: [[String: Any]] = []
        lean.reserveCapacity(rules.count)

        // WebKit's ContentExtensionCompiler leaves conditional actions separate.
        // Avoid repeating the same unless-domain check per selector. A malformed
        // selector can invalidate a whole CSS list, so only group plain IDs and
        // classes. Keep all other rules in place, including exception boundaries.
        let simple = #/[.#][A-Za-z_][A-Za-z0-9_-]*/#
        var pending: [String] = []
        func flush() {
            guard !pending.isEmpty else { return }
            lean.append([
                "trigger": ["url-filter": ".*", "unless-domain": exemptGlobalHosts],
                "action": ["type": "css-display-none", "selector": pending.joined(separator: ",")],
            ])
            pending.removeAll(keepingCapacity: true)
        }
        for var rule in rules {
            if let action = rule["action"] as? [String: Any],
               action["type"] as? String == "ignore-previous-rules" {
                flush()
                lean.append(rule)
                continue
            }
            var trigger = rule["trigger"] as? [String: Any] ?? [:]
            if trigger["if-domain"] != nil {
                flush()
                lean.append(rule)
                continue
            }
            // Any global rule with existing `unless-domain` exceptions has a
            // proven history of breaking real sites (e.g. `.ads` on Gmail/Yahoo).
            if let existingUnless = trigger["unless-domain"] as? [String], !existingUnless.isEmpty {
                continue
            }
            guard let action = rule["action"] as? [String: Any],
                  let selector = action["selector"] as? String else {
                continue
            }
            guard !selector.contains(where: { slowChars.contains($0) }),
                  let first = selector.first, (first == "#" || first == ".") else {
                continue
            }
            let body = selector.dropFirst()
            guard body.count >= 10 else { continue }
            let low = body.lowercased()
            guard safeMarkers.contains(where: { low.contains($0) }) else { continue }

            if rule.count == 2, trigger.count == 1, trigger["url-filter"] as? String == ".*",
               action.count == 2, action["type"] as? String == "css-display-none",
               selector.utf8.count <= 128, selector.wholeMatch(of: simple) != nil {
                pending.append(selector)
                if pending.count == 64 { flush() }
                continue
            }
            flush()
            trigger["unless-domain"] = exemptGlobalHosts
            rule["trigger"] = trigger
            lean.append(rule)
        }
        flush()
        guard let encoded = try? JSONSerialization.data(withJSONObject: lean) else { return nil }
        return String(data: encoded, encoding: .utf8)
    }

    /// A list ready: on every page already open that wants blocking.
    private func arrived(_ list: WKContentRuleList) {
        lists.append(list)
        guard enabled else { return }
        resyncAllControllers()
    }

    /// Every tab asks for it; whoever asks before it is ready gets it as
    /// each list arrives.
    func protect(_ controller: WKUserContentController) {
        let attachCookie = blocksCookieBanners ? cookieList : nil
        let state = ControllerState(host: "", attachedCount: enabled ? lists.count : 0, cookieAttached: attachCookie != nil)
        controllers.setObject(state, forKey: controller)
        if enabled { lists.forEach { controller.add($0) } }
        if let attachCookie { controller.add(attachCookie) }
    }

    /// Switched on or off for every page that is already open.
    func apply(to controllers: [WKUserContentController]) {
        for controller in controllers {
            if let state = self.controllers.object(forKey: controller) {
                let host = state.host.isEmpty ? nil : state.host
                let paused = isPaused(on: host)
                sync(controller, state: state, want: enabled && !paused, wantCookie: blocksCookieBanners && !paused)
            } else {
                lists.forEach { controller.remove($0) }
                if enabled { lists.forEach { controller.add($0) } }
                if let cookieList {
                    controller.remove(cookieList)
                    if blocksCookieBanners { controller.add(cookieList) }
                }
            }
        }
    }
}
