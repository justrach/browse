import AppKit
import AuthenticationServices
import QuartzCore
import SwiftUI
import WebKit

// A way for a script on this Mac to drive the browser you already have open,
// in tabs of its own, without ever taking the window from you.
//
// Off unless switched on in Settings › General. On, the app listens on a Unix
// socket in its own folder — readable by this user and nobody else, and the
// other end is checked for the same uid before a word is read. One JSON
// object per line in, one per line out, one request per connection. The
// tabs it opens sit at the end of your row with a flask on them, are never
// selected on your behalf, never enter the session or the history, and go
// when the script says so. `./bench` at the root of the repository speaks
// this protocol from the shell.
//
// Pages a script has opened but you are not looking at live in a window of
// their own, off every screen: WebKit lays out and paints a page only when
// it has a size and a window, and a snapshot of a page that has neither is
// a snapshot of nothing.

@MainActor
final class Bench {
    static let shared = Bench()
    private var awake: NSObjectProtocol?

    private weak var browser: Browser?
    private var listener: Int32 = -1
    private var accepting: DispatchSourceRead?
    private var clients: [Int32: Client] = [:]

    /// Where the socket is. Beside the session file, so a test run's bench is
    /// as separate from the real one as everything else it keeps.
    static var socket: URL { Store.file("bench.sock") }

    /// True while something is listening.
    private(set) var running = false

    /// The key code of a letter on a US keyboard, which is what WebKit reads
    /// alongside the characters; anything else goes as the space bar's.
    static func keyCode(for character: Character) -> UInt16 {
        let codes: [Character: UInt16] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
            "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32,
            "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46,
        ]
        return codes[Character(character.lowercased())] ?? 49
    }

    /// Where the traffic lights are: each one's left edge and its centre's
    /// height from the top, in the window's points.
    static func lights(of window: NSWindow) -> [[Int]] {
        [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { type in
            guard let button = window.standardWindowButton(type) else { return nil }
            let frame = button.convert(button.bounds, to: nil)
            return [Int(frame.minX.rounded()), Int((window.frame.height - frame.midY).rounded())]
        }
    }

    // MARK: - who switched it on

    /// Whether the bench was switched on in Settings, by you. The setting
    /// itself lives in the defaults, which any program you run can write; on
    /// its own it opens nothing. The switch also leaves a mark in the
    /// keychain — its data protection half, where only apps signed as Search
    /// with its profile can read or write, under the app's own access group —
    /// and without the mark the setting is put back to off at launch, with a
    /// word about it. Test runs keep the setting alone: their worlds hold
    /// nothing of yours, and scripts set them up with a defaults write.
    @MainActor
    enum Consent {
        private static var query: [String: Any] {
            [kSecClass as String: kSecClassGenericPassword,
             kSecUseDataProtectionKeychain as String: true,
             kSecAttrService as String: "com.codegraff.browse.bench",
             kSecAttrAccount as String: Store.world.map { "consent (\($0))" } ?? "consent"]
        }

        /// The mark is there — or there is nowhere to keep one: a copy built
        /// without Search's provisioning profile has no access group, and
        /// keeps the switch as it always was.
        static var given: Bool {
            var asked = query
            asked[kSecReturnAttributes as String] = true
            let status = SecItemCopyMatching(asked as CFDictionary, nil)
            return status == errSecSuccess || status == errSecMissingEntitlement
        }

        static func grant() {
            var item = query
            item[kSecValueData as String] = Data("on".utf8)
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let status = SecItemAdd(item as CFDictionary, nil)
            if status != errSecSuccess, status != errSecDuplicateItem, status != errSecMissingEntitlement {
                NSLog("Bench: the switch left no mark (%d)", status)
            }
        }

        static func revoke() {
            SecItemDelete(query as CFDictionary)
        }
    }

    // MARK: - starting and stopping

    func start(for browser: Browser) {
        guard !running else { return }
        self.browser = browser
        // Nor App Nap, which a test run behind other windows falls into.
        if Store.testing, !Store.measuring, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Bench")
        }
        let path = Bench.socket.path
        try? FileManager.default.createDirectory(
            at: Bench.socket.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        unlink(path)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let room = MemoryLayout.size(ofValue: address.sun_path)
        guard path.utf8.count < room else { close(fd); return }
        withUnsafeMutablePointer(to: &address.sun_path) { sun in
            sun.withMemoryRebound(to: CChar.self, capacity: room) { bytes in
                _ = strlcpy(bytes, path, room)
            }
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) }
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 8) == 0 else {
            close(fd)
            unlink(path)
            return
        }
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in self?.accept() }
        source.resume()
        accepting = source
        listener = fd
        running = true
    }

    func stop() {
        guard running else { return }
        accepting?.cancel()
        accepting = nil
        close(listener)
        listener = -1
        unlink(Bench.socket.path)
        clients.values.forEach { $0.drop() }
        clients = [:]
        running = false
        // The tabs a script left open go with it.
        if let browser {
            for tab in browser.tabs where tab.bench { browser.close(tab) }
        }
    }

    private func accept() {
        let fd = Darwin.accept(listener, nil, nil)
        guard fd >= 0 else { return }
        // Only this user. The file mode already says so; this says it again,
        // for the day the folder's permissions are not what they were.
        var uid = uid_t(0)
        var gid = gid_t(0)
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else {
            close(fd)
            return
        }
        let client = Client(fd: fd) { [weak self] request, answer in
            self?.handle(request, answer)
        } gone: { [weak self] fd in
            self?.clients[fd] = nil
        }
        clients[fd] = client
    }

    // MARK: - one connection

    /// Reads until a newline, hands the line up, writes the answer, closes.
    private final class Client {
        let fd: Int32
        private var bytes = Data()
        private let source: DispatchSourceRead
        private let handle: ([String: Any], @escaping ([String: Any]) -> Void) -> Void
        private let gone: (Int32) -> Void
        private var answered = false

        init(
            fd: Int32,
            handle: @escaping ([String: Any], @escaping ([String: Any]) -> Void) -> Void,
            gone: @escaping (Int32) -> Void
        ) {
            self.fd = fd
            self.handle = handle
            self.gone = gone
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
            source.setEventHandler { [weak self] in self?.read() }
            source.resume()
        }

        private func read() {
            var chunk = [UInt8](repeating: 0, count: 65536)
            let count = Darwin.read(fd, &chunk, chunk.count)
            if count <= 0 {
                if count == 0 || errno != EAGAIN { drop() }
                return
            }
            bytes.append(contentsOf: chunk[0..<count])
            // A line that never ends is not a request.
            if bytes.count > 4_000_000 {
                say(["error": "request too long"])
                return
            }
            guard let newline = bytes.firstIndex(of: 0x0A) else { return }
            let line = bytes[bytes.startIndex..<newline]
            bytes = Data()
            source.cancel()
            guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
                say(["error": "not a JSON object"])
                return
            }
            handle(json) { [weak self] answer in self?.say(answer) }
        }

        private func say(_ answer: [String: Any]) {
            guard !answered else { return }
            answered = true
            var out = (try? JSONSerialization.data(withJSONObject: answer)) ?? Data("{\"error\":\"unwritable answer\"}".utf8)
            out.append(0x0A)
            out.withUnsafeBytes { raw in
                var sent = 0
                while sent < raw.count {
                    let n = write(fd, raw.baseAddress! + sent, raw.count - sent)
                    if n <= 0 {
                        if errno == EAGAIN { usleep(2000); continue }
                        break
                    }
                    sent += n
                }
            }
            drop()
        }

        func drop() {
            if !source.isCancelled { source.cancel() }
            close(fd)
            gone(fd)
        }
    }

    // MARK: - the commands

    private func handle(_ request: [String: Any], _ given: @escaping ([String: Any]) -> Void) {
        // One answer, and always one: a page that never replies to a script
        // would otherwise hold the bench — every later command waits behind it.
        var answered = false
        let answer: ([String: Any]) -> Void = { reply in
            guard !answered else { return }
            answered = true
            given(reply)
        }
        let patience = (request["do"] as? String) == "wait" ? (request["seconds"] as? Double ?? 30) + 5 : 25
        DispatchQueue.main.asyncAfter(deadline: .now() + patience) { answer(["error": "no answer within \(Int(patience)) s"]) }
        guard let browser else {
            answer(["error": "no browser"])
            return
        }
        let verb = request["do"] as? String ?? ""

        switch verb {
        case "tabs":
            // A private tab is nobody's business but yours: a test run has none
            // of yours, so there every tab is listed.
            answer(["tabs": browser.tabs.filter { Store.testing || !$0.shy }.map(describe)])

        case "open":
            guard let url = (request["url"] as? String).flatMap(Address.url(from:)) else {
                answer(["error": "open needs a url"])
                return
            }
            let tab = browser.benchOpen(url)
            house(tab)
            answer(describe(tab))

        case "go":
            guard let tab = find(request, in: browser) else { answer(missing(request)); return }
            guard let url = (request["url"] as? String).flatMap(Address.url(from:)) else {
                answer(["error": "go needs a url"])
                return
            }
            tab.go(to: url)
            answer(describe(tab))

        case "close":
            if (request["id"] as? String) == "all" {
                let mine = browser.tabs.filter { $0.bench }
                mine.forEach { browser.close($0) }
                answer(["closed": mine.count])
                return
            }
            guard let tab = find(request, in: browser) else { answer(missing(request)); return }
            guard tab.bench else {
                answer(["error": "not a bench tab — only tabs the bench opened can be closed from here"])
                return
            }
            browser.close(tab)
            answer(["closed": 1])

        case "wait":
            guard let tab = find(request, in: browser) else { answer(missing(request)); return }
            let limit = Date().addingTimeInterval(request["seconds"] as? Double ?? 20)
            wait(for: tab, until: limit, answer)

        case "sleep":
            // Now rather than after half an hour, but past every other check
            // a tab has to clear — the answer says which one kept it awake.
            guard let tab = find(request, in: browser) else { answer(missing(request)); return }
            browser.sleep(tab) { said in answer(["said": said, "asleep": tab.asleep]) }

        case "sources":
            // What an import can see of each other browser from here: its
            // folder, whether macOS lets this app list it (and why not), and
            // the profiles in it — the question behind an import that brings
            // nothing. Names and counts only; nothing is read out of them.
            answer(["sources": Chromium.known.map { source -> [String: Any] in
                let root = source.root
                var row: [String: Any] = ["name": source.name, "present": FileManager.default.fileExists(atPath: root.path)]
                do {
                    let inside = try FileManager.default.contentsOfDirectory(atPath: root.path)
                    row["entries"] = inside.count
                    row["profiles"] = inside.filter { $0 == "Default" || $0.hasPrefix("Profile ") }.sorted()
                    // Per file Chromium keeps, how many profiles have it.
                    let folders = source.folders
                    row["files"] = Dictionary(uniqueKeysWithValues: Chromium.marks.map { mark in
                        (mark, folders.filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent(mark).path) }.count)
                    })
                } catch {
                    row["error"] = (error as NSError).localizedDescription + " (" + String((error as NSError).code) + ")"
                }
                return row
            }])

        case "shield":
            // The ad blocker on or off, as Settings › General does it, for the
            // next page each tab loads. A test run's only: it's a setting.
            guard Store.testing else { answer(["error": "shield only works on a --test run"]); return }
            if let on = request["on"] as? Bool { browser.prefs.shielded = on }
            answer(["on": browser.prefs.shielded, "lists": Shield.shared.lists.count, "trouble": Shield.shared.trouble ?? ""])

        case "tidy":
            // Tidy This Page on a tab of the bench's: every line the page
            // offered Jev, its odds, and whether it went (see Tidy.swift).
            guard let tab = find(request, in: browser) else { answer(missing(request)); return }
            house(tab)
            browser.tidy(tab) { outcome in
                switch outcome {
                case .judged(let judged):
                    answer(["lines": judged.map { item -> [String: Any] in
                        ["about": item.candidate.about, "selector": item.candidate.selector,
                         "odds": item.odds, "hidden": item.hides]
                    }])
                case .signedOut: answer(["error": "not signed in to CodeGraff"])
                case .unreadable: answer(["error": "the page couldn't be read (blank, no site, or already tidying)"])
                case .unavailable(let why): answer(["error": "Jev is unavailable: \(why)"])
                }
            }

        case "select":
            // Picking a tab takes the window over, which the bench never does
            // to someone using it: only on a SEARCH_PROBE run.
            guard Store.testing else {
                answer(["error": "select only works on a --test run — it would take your window over"])
                return
            }
            guard let tab = find(request, in: browser) else { answer(missing(request)); return }
            browser.select(tab)
            answer(describe(tab))

        case "split":
            // The tab in front and this one side by side (Split.swift); `split
            // off` goes back to one page. Takes the window over, as select does.
            guard Store.testing else {
                answer(["error": "split only works on a --test run — it would take your window over"])
                return
            }
            if request["id"] as? String == "off" {
                browser.unsplit()
                answer(["ok": true])
                return
            }
            guard let tab = find(request, in: browser) else { answer(missing(request)); return }
            browser.split(with: tab)
            answer(["ok": browser.shownSplit != nil, "fraction": browser.split?.fraction ?? 0])

        case "text":
            guard let tab = find(request, in: browser) else { answer(missing(request)); return }
            house(tab)
            tab.web.evaluateJavaScript("document.body ? document.body.innerText : ''") { value, error in
                MainActor.assumeIsolated {
                    if let error { answer(["error": error.localizedDescription]); return }
                    var text = (value as? String) ?? ""
                    var cut = false
                    if text.count > 120_000 { text = String(text.prefix(120_000)); cut = true }
                    answer(["text": text, "truncated": cut, "url": tab.address?.absoluteString ?? "", "title": tab.title])
                }
            }

        case "eval":
            guard let tab = find(request, in: browser) else { answer(missing(request)); return }
            guard let js = request["js"] as? String else { answer(["error": "eval needs js"]); return }
            house(tab)
            // Search's own world is where its page scripts live (see Web.world).
            if request["world"] as? String == "search" {
                tab.web.evaluateJavaScript(js, in: nil, in: Web.world) { result in
                    switch result {
                    case .success(let value): answer(["value": Bench.plain(value)])
                    case .failure(let error): answer(["error": error.localizedDescription])
                    }
                }
                return
            }
            tab.web.evaluateJavaScript(js) { value, error in
                MainActor.assumeIsolated {
                    if let error { answer(["error": error.localizedDescription]); return }
                    answer(["value": Bench.plain(value)])
                }
            }

        case "tap":
            // A real click on an element, delivered to the view as mouse
            // events — trusted, as a hand's is — where `click` only runs
            // element.click() in the page, which a password manager, for one,
            // is right to ignore. `text=Sign in` picks a button or link by its
            // words. Only on a SEARCH_PROBE run.
            guard Store.testing else { answer(["error": "tap only works on a --test run — it would click in your page"]); return }
            guard let tab = find(request, in: browser), let selector = request["selector"] as? String else { answer(missing(request)); return }
            house(tab)
            let view = tab.web
            view.evaluateJavaScript(Bench.locate(selector)) { value, error in
                MainActor.assumeIsolated {
                    guard let point = value as? [Double], point.count == 2, let window = view.window else {
                        answer(["error": error?.localizedDescription ?? "nothing matches \(selector)"])
                        return
                    }
                    let local = NSPoint(x: point[0], y: view.isFlipped ? point[1] : view.bounds.height - point[1])
                    let spot = view.convert(local, to: nil)
                    // Held while clicking: "shift", "cmd", "opt".
                    var held: NSEvent.ModifierFlags = []
                    for name in request["mods"] as? [String] ?? [] {
                        if name == "shift" { held.insert(.shift) }
                        if name == "cmd" { held.insert(.command) }
                        if name == "opt" { held.insert(.option) }
                    }
                    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        guard let event = NSEvent.mouseEvent(
                            with: type, location: spot, modifierFlags: held,
                            timestamp: ProcessInfo.processInfo.systemUptime,
                            windowNumber: window.windowNumber, context: nil,
                            eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0
                        ) else { continue }
                        if type == .leftMouseDown { view.mouseDown(with: event) } else { view.mouseUp(with: event) }
                    }
                    answer(["ok": true, "at": point.map { Int($0) }])
                }
            }

        case "click", "type", "submit":
            guard let tab = find(request, in: browser) else { answer(missing(request)); return }
            guard let selector = request["selector"] as? String else {
                answer(["error": "\(verb) needs a selector"])
                return
            }
            house(tab)
            let text = request["text"] as? String ?? ""
            tab.web.evaluateJavaScript(Bench.act(verb, selector: selector, text: text)) { value, error in
                MainActor.assumeIsolated {
                    if let error { answer(["error": error.localizedDescription]); return }
                    let said = (value as? String) ?? "?"
                    answer(said == "ok" ? ["ok": true] : ["error": said])
                }
            }

        case "middle":
            // The middle button pressed and let go at X Y of a tab's page (its
            // own points from the top left), handed to its view as AppKit
            // would: the page sees trusted mousedown, mouseup and auxclick.
            // Only on a SEARCH_PROBE run.
            guard Store.testing else { answer(["error": "middle only works on a --test run"]); return }
            guard let tab = find(request, in: browser), let x = request["x"] as? Double, let y = request["y"] as? Double
            else { answer(missing(request)); return }
            house(tab)
            let web = tab.web
            let before = browser.tabs.count
            let inView = NSPoint(x: x, y: web.isFlipped ? y : web.bounds.height - y)
            let point = web.convert(inView, to: nil)
            for type in [NSEvent.EventType.otherMouseDown, .otherMouseUp] {
                guard let event = NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: web.window?.windowNumber ?? 0, context: nil, eventNumber: 0, clickCount: 1,
                    pressure: type == .otherMouseDown ? 1 : 0
                ) else { continue }
                // A made event is button 0; the middle is 2, set on its CG form.
                guard let cg = event.cgEvent else { continue }
                cg.setIntegerValueField(.mouseEventButtonNumber, value: 2)
                let middle = NSEvent(cgEvent: cg) ?? event
                if type == .otherMouseDown { web.otherMouseDown(with: middle) } else { web.otherMouseUp(with: middle) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                answer(["tabsBefore": before, "tabsAfter": browser.tabs.count])
            }

        case "shot":
            guard let tab = find(request, in: browser) else { answer(missing(request)); return }
            house(tab)
            let path = (request["path"] as? String)
                ?? NSTemporaryDirectory() + "browse-bench-\(Bench.short(tab)).png"
            let width = request["width"] as? Double
            shoot(tab, to: URL(fileURLWithPath: path), width: width, answer)

        case "probe":
            // The state of the window itself, for the bug that is not in a
            // page: which panels are up, whether something modal has the
            // app, and every window the app owns.
            var out: [String: Any] = [
                "settings": browser.tuning,
                "welcome": browser.welcoming,
                // Two tabs side by side (Split.swift): kept, and on screen.
                "split": browser.split.map { ["left": $0.left.uuidString, "right": $0.right.uuidString,
                                              "fraction": $0.fraction, "shown": browser.shownSplit != nil] as [String: Any] } ?? [:],
                "talkOnStage": browser.talkOnStage,
                // The tab whose page the keys go to, if any.
                "keys": browser.tabs.first { tab in
                    guard let web = tab.built, let responder = web.window?.firstResponder as? NSView else { return false }
                    return responder.isDescendant(of: web)
                }.map { String($0.id.uuidString.prefix(8)).lowercased() } ?? "",
                "passwords": browser.managing,
                "history": browser.recalling,
                "downloads": browser.hoarding,
                "bookmarks": browser.bookmarking,
                "field": browser.editing,
                "suggesting": browser.suggesting != nil,
                "sync": Store.testing ? Sync.shared.probe : [:],
                // Test runs only, and never a password: who is saved where.
                "logins": Store.testing ? Vault.all().map { "\($0.user)@\($0.host)" } : [],
                "account": Store.testing ? CodegraffAccount.shared.probe : [:],
                "modelBilling": Store.testing ? ModelBilling.shared.probe : [:],
                "engine": Store.testing ? WebKitCheck.shared.probe : [:],
                "offering": browser.offering != nil,
                "modal": NSApp.modalWindow.map { "\(type(of: $0)) “\($0.title)”" } ?? "",
                "look": browser.prefs.look.rawValue,
                "theme": browser.prefs.theme,
                "appearance": NSApp.appearance?.name.rawValue ?? "system",
                "key": NSApp.keyWindow.map { "\(type(of: $0)) “\($0.title)”" } ?? "",
            ]
            out["windows"] = NSApp.windows.map { window -> [String: Any] in
                [
                    "kind": "\(type(of: window))",
                    "title": window.title,
                    "visible": window.isVisible,
                    "level": window.level.rawValue,
                    "frame": [Int(window.frame.minX), Int(window.frame.minY), Int(window.frame.width), Int(window.frame.height)],
                    "number": window.windowNumber,
                ]
            }
            if let window = Links.window { out["lights"] = Bench.lights(of: window) }
            if Store.testing {
                out["newTabHome"] = browser.newTabHomeShowing
                out["tabCycleVisible"] = browser.tabCycleVisible
                out["tabCycleTarget"] = browser.tabCycleSelectedID?.uuidString ?? ""
                out["switcherTarget"] = browser.tabSwitcherState.selectedID?.uuidString ?? ""
                out["chatHistoryShown"] = browser.chatHistoryShown || browser.omnibox.showingChats
                out["newTabAsking"] = browser.newTabHomeShowing && Links.window?.firstResponder is NanoTextView
                out["addressText"] = browser.typed
                out["addressHasOffers"] = !browser.offers.isEmpty
                out["pageRevealed"] = browser.active?.built.map { $0.window != nil && $0.alphaValue > 0 } ?? false
                out["pageWaiting"] = browser.active?.firstPageStatus == .waiting
                out["selectionReady"] = browser.pageSelection != nil
                out["findQuery"] = browser.finding ? browser.needle : ""
                out["findMatches"] = browser.findMatches
                out["emptySignIn"] = browser.active?.firstPageStatus == .emptySignIn
                let little = LittleWindow.all.last
                out["littleWaiting"] = little?.tab.firstPageStatus == .waiting
                out["littleRevealed"] = little?.tab.built.map {
                    little?.tab.committed != nil && LittleWindow.owning($0.window) === little && !$0.visibleRect.isEmpty &&
                        !$0.isHiddenOrHasHiddenAncestor && $0.alphaValue > 0
                } ?? false
                out["peekFailure"] = browser.peekTab?.failure ?? ""
                out["littleFailure"] = LittleWindow.all.last?.tab.failure ?? ""
                out["connectedAppDriving"] = Connect.shared.driving != nil
                // Measure the actual preview surface, including across a
                // resize, without evaluating anything inside the document.
                if browser.agent.inlineArtifact(full: browser.agentFull) != nil,
                   let window = Links.window, let root = window.contentView {
                    func preview(in view: NSView) -> WKWebView? {
                        if let page = view as? WKWebView {
                            return page.navigationDelegate is FrontendWebView.Coordinator ? page : nil
                        }
                        for child in view.subviews {
                            if let found = preview(in: child) { return found }
                        }
                        return nil
                    }
                    if let page = preview(in: root) {
                        let rect = page.convert(page.bounds, to: nil)
                        out["previewFrame"] = [rect.minX, window.frame.height - rect.maxY, rect.width, rect.height]
                        out["previewInstance"] = ObjectIdentifier(page).hashValue
                    }
                }
                out["agent"] = [
                    "shown": browser.consulting && browser.prefs.usesAgent,
                    "full": browser.agentFull,
                    "frontend": browser.agent.frontend != nil,
                    "artifacts": browser.agent.entries.compactMap { $0.artifact?.id },
                    "inlineArtifact": browser.agent.inlineArtifact(full: browser.agentFull)?.artifact?.id ?? "",
                    "visibleReplies": AgentColumn.visibleReplies(in: browser.agent.entries),
                    "thinkingSummaryLength": AgentColumn.thinkingSummaryLength(in: browser.agent.entries),
                    "requestsPage": browser.agent.requestsPage,
                    "streamingPage": browser.agent.streamingPage,
                    "nanoModels": browser.agent.nanoModels,
                    "nanoModel": browser.agent.nanoModel ?? "",
                    "nanoStatus": browser.agent.nanoStatus,
                    "pickerEffort": browser.agent.pickerEffort ?? "",
                    "pickerSpeeds": browser.agent.pickerModel?.supportedServiceTiers.map(\.rawValue) ?? [],
                    "serviceTier": browser.agent.serviceTier.rawValue,
                    "frontendHTML": browser.agent.frontend?.html ?? "",
                    "frontendMissing": browser.agent.frontend?.missingDocument ?? false,
                    "pickingElement": browser.agent.frontend?.picking ?? false,
                    "selectedElement": browser.agent.frontend?.target?.selector ?? "",
                    "phase": browser.agent.phase.words,
                    "taskState": browser.agent.taskState.words,
                    "billingIssue": browser.agent.billingIssue,
                    "chatGPTLimit": browser.agent.entries.last?.text == ChatGPTSharingLimit.message,
                    "guide": browser.agent.activeGuide?.rawValue ?? "",
                    "signInTarget": browser.agent.taskState.signIn?.rawValue ?? "",
                    "signingIn": browser.agent.chatGPTLogin != nil,
                    "loginFailed": browser.agent.loginFailed,
                    "draft": browser.agent.draft,
                    "hasDraft": browser.agent.hasDraft,
                    "withPage": browser.agent.withPage,
                    "images": browser.agent.pendingImages.count,
                    "mentionedTabs": browser.agent.mentionedTabs.count,
                    "mentionedHistory": browser.agent.mentionedHistory.count,
                    "chatID": browser.agent.chatID?.uuidString ?? "",
                    "passage": browser.agent.passage.map { ["text": $0.text, "title": $0.title, "url": $0.url.absoluteString] } ?? [:],
                    "openPages": AgentTools.shared.openPages.map { ["id": $0.id, "title": $0.title, "url": $0.url.absoluteString] },
                    "activePageID": AgentTools.shared.activePageID ?? "",
                    "connected": browser.agent.started,
                    "enabled": browser.prefs.usesAgent,
                    "browserChat": browser.agent.browserChat.probe,
                    "queue": browser.agent.queue.count,
                    "queueHeld": browser.agent.queueHeld,
                    "entries": browser.agent.entries.count,
                    "feedback": browser.agentFeedback != nil,
                    "pendingTools": browser.agent.entries.filter {
                        $0.kind == .tool && ["pending", "in_progress"].contains($0.status)
                    }.count,
                ] as [String: Any]
            }
            out["keysQuieted"] = PageView.quieted
            // Settings › General › Web Inspector, as each page's WebKit has it.
            let asked = NSSelectorFromString("_developerExtrasEnabled")
            out["inspector"] = browser.tabs.compactMap { tab -> Bool? in
                guard let preferences = tab.built?.configuration.preferences, preferences.responds(to: asked) else { return nil }
                return preferences.value(forKey: "developerExtrasEnabled") as? Bool
            }
            // Settings › General › Pages at 120 Hz, as each page's WebKit has
            // it: true is held near 60, WebKit's own default.
            out["prefersNear60FPS"] = browser.tabs.compactMap { tab -> Bool? in
                guard let preferences = tab.built?.configuration.preferences else { return nil }
                return FrameRate.prefersNear60(preferences)
            }
            // The column folded away, out for a look, and the lights with it (see Fold.swift).
            out["peek"] = browser.peekTab?.address?.absoluteString ?? ""
            // Where the peek's page sits in the window, from its top-left corner, in points.
            if let web = browser.peekTab?.built, let window = web.window {
                let r = web.convert(web.bounds, to: nil)
                out["peekFrame"] = [Int(r.minX), Int(window.frame.height - r.maxY), Int(r.width), Int(r.height)]
                if Store.testing, let stage = web.superview as? StageView {
                    let layer = stage.layer
                    out["peekRadius"] = layer?.masksToBounds == true ? layer?.cornerRadius ?? 0 : 0
                    out["peekBottomOnly"] = layer?.maskedCorners == [.layerMinXMinYCorner, .layerMaxXMinYCorner]
                }
            }
            out["folded"] = browser.folded
            out["peeking"] = browser.peeking
            out["sideHides"] = browser.prefs.sideHides
            out["lightsHidden"] = Fold.titlebar?.isHidden ?? false
            out["siteCard"] = SiteCardPanel.isShown
            // Whether this Mac lets the browser use its passkeys at all — the
            // one-time permission macOS asks a browser other than Safari for.
            switch ASAuthorizationWebBrowserPublicKeyCredentialManager().authorizationStateForPlatformCredentials {
            case .authorized: out["passkeyAccess"] = "authorized"
            case .denied: out["passkeyAccess"] = "denied"
            default: out["passkeyAccess"] = "notDetermined"
            }
            out["passkeyAsks"] = Passkeys.asked
            out["handedOff"] = Browser.handedOff
            out["passkeyLast"] = Passkeys.last
            answer(out)

        case "press":
            // A key pressed on the app as a whole, through its event queue —
            // so its own shortcuts see it first, as they do a real press;
            // `key` goes straight to a page instead. Only on a SEARCH_PROBE run.
            guard Store.testing else { answer(["error": "press only works on a --test run — it would press keys in your browser"]); return }
            guard let code = request["code"] as? Int, let chars = request["chars"] as? String
            else { answer(["error": "press needs a key code and the characters it types"]); return }
            var flags: NSEvent.ModifierFlags = []
            for name in request["mods"] as? [String] ?? [] {
                switch name {
                case "cmd": flags.insert(.command)
                case "shift": flags.insert(.shift)
                case "ctrl": flags.insert(.control)
                case "opt": flags.insert(.option)
                default: break
                }
            }
            let window = LittleWindow.owning(NSApp.keyWindow) != nil ? NSApp.keyWindow : Links.window
            // "repeat": the press a key held down sends again and again.
            let repeats = (request["mods"] as? [String] ?? []).contains("repeat")
            // Model a physical Control release independently of the Tab key.
            var events: [NSEvent.EventType] = request["flagsChanged"] as? Bool == true ? [.flagsChanged] : [.keyDown, .keyUp]
            if request["releaseControl"] as? Bool == true { events.append(.flagsChanged) }
            for type in events {
                let release = type == .flagsChanged
                guard let event = NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: release ? flags.subtracting(.control) : flags,
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window?.windowNumber ?? 0, context: nil,
                    characters: chars, charactersIgnoringModifiers: chars,
                    isARepeat: repeats && type == .keyDown, keyCode: release ? 59 : UInt16(code)
                ) else { continue }
                NSApp.postEvent(event, atStart: false)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                answer(["active": browser.active.map { String($0.id.uuidString.prefix(8)).lowercased() } ?? ""])
            }

        case "key":
            // Keys pressed on a tab, as real key events handed to its view —
            // for what the page does with them, and what comes back unused.
            // Only on a SEARCH_PROBE run: it types into a page.
            guard Store.testing else { answer(["error": "key only works on a --test run — it would type into your page"]); return }
            guard let tab = find(request, in: browser), let text = request["text"] as? String else { answer(missing(request)); return }
            house(tab)
            let view = tab.web
            view.window?.makeFirstResponder(view)
            let before = PageView.quieted
            // What WebKit sends back through the app because the page didn't
            // use it: a key press seen here again after it was handed over.
            var pressed: [NSEvent] = []
            var resent = 0
            let watch = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                if pressed.contains(where: { PageView.same($0, event) }) { resent += 1 }
                return event
            }
            for character in text {
                let chars = String(character)
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    guard let event = NSEvent.keyEvent(
                        with: type, location: .zero, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: view.window?.windowNumber ?? 0, context: nil,
                        characters: chars, charactersIgnoringModifiers: chars,
                        isARepeat: false, keyCode: Bench.keyCode(for: character)
                    ) else { continue }
                    if type == .keyDown { pressed.append(event); view.keyDown(with: event) } else { view.keyUp(with: event) }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                if let watch { NSEvent.removeMonitor(watch) }
                answer(["typed": text, "sentBackUnused": resent, "quieted": PageView.quieted - before])
            }

        case "resize":
            // The window taken to another size in steps, a frame apart, the
            // way a hand drags its corner — for what that does to the title
            // bar. It moves the window, so only on a SEARCH_PROBE run.
            guard Store.testing else {
                answer(["error": "resize only works on a --test run — it would move your window"])
                return
            }
            guard let window = Links.window,
                  let width = request["width"] as? Double, let height = request["height"] as? Double
            else { answer(["error": "resize needs a width and a height"]); return }
            let steps = max(1, request["steps"] as? Int ?? 12)
            let from = window.frame
            func step(_ n: Int) {
                let t = CGFloat(n) / CGFloat(steps)
                var frame = from
                frame.size.width = from.width + (CGFloat(width) - from.width) * t
                frame.size.height = from.height + (CGFloat(height) - from.height) * t
                frame.origin.y = from.maxY - frame.height
                window.setFrame(frame, display: true)
                if n < steps {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { step(n + 1) }
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        answer(["size": [Int(window.frame.width), Int(window.frame.height)], "lights": Bench.lights(of: window)])
                    }
                }
            }
            step(1)

        case "carry":
            // A tab held over a point of the window as if carried out of the
            // tabs (Split.swift), or let go of there — the drop without the
            // hand, for a window that can't be brought forward to drag in.
            guard Store.testing else { answer(["error": "carry only works on a --test run"]); return }
            guard let tab = find(request, in: browser) else { answer(missing(request)); return }
            if request["drop"] as? Bool == true {
                browser.dropOut(tab)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    answer(["shown": browser.shownSplit != nil, "left": browser.shownSplit?.left.title ?? "",
                            "right": browser.shownSplit?.right.title ?? "", "active": browser.active?.title ?? ""])
                }
            } else if let x = request["x"] as? Double, let y = request["y"] as? Double {
                browser.dragOut(tab, at: CGPoint(x: x, y: y))
                answer(["side": browser.splitSide(at: CGPoint(x: x, y: y)) == .left ? "left" : "right",
                        "stage": [browser.stageFrame.minX, browser.stageFrame.minY, browser.stageFrame.width, browser.stageFrame.height]])
            } else {
                answer(["error": "carry ID X Y, or carry ID drop"])
            }

        case "drag":
            // A press, a pull and a let-go through the app's own queue, a
            // frame apart, as a hand would: the split's gap, a tab carried
            // out onto the page. Points from the window's top left.
            guard Store.testing else { answer(["error": "drag only works on a --test run"]); return }
            guard let window = Links.window,
                  let x1 = request["x1"] as? Double, let y1 = request["y1"] as? Double,
                  let x2 = request["x2"] as? Double, let y2 = request["y2"] as? Double
            else { answer(["error": "drag needs x1 y1 x2 y2"]); return }
            let steps = max(2, request["steps"] as? Int ?? 20)
            let height = Double(window.frame.height)
            // A window in the back takes a press as the click that brings it
            // forward, and no drag follows: forward first, as a hand would.
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            func post(_ type: NSEvent.EventType, _ x: Double, _ y: Double) {
                guard let event = NSEvent.mouseEvent(
                    with: type, location: NSPoint(x: x, y: height - y), modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1
                ) else { return }
                NSApp.postEvent(event, atStart: false)
            }
            post(.leftMouseDown, x1, y1)
            for i in 1...steps {
                let t = Double(i) / Double(steps)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.016 * Double(i)) {
                    post(.leftMouseDragged, x1 + (x2 - x1) * t, y1 + (y2 - y1) * t)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.016 * Double(steps + 2)) {
                post(.leftMouseUp, x2, y2)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    answer(["split": browser.split.map { ["fraction": $0.fraction, "shown": browser.shownSplit != nil] as [String: Any] } ?? [:],
                            "active": browser.active?.title ?? ""])
                }
            }

        case "hit":
            // What a press at a point of the window lands on, and whether
            // AppKit would carry the window off on a drag from there — the
            // question behind a tab that moved the window instead of itself.
            // Only looked at, unless asked for a double-click.
            // In a test world a sheet receives its own local coordinates,
            // just like a numbered picture. Never fall through to the parent.
            var destination = Links.window
            if let number = request["window"] as? Int {
                guard Store.testing else { answer(["error": "numbered hits require a test run"]); return }
                destination = NSApp.window(withWindowNumber: number)
            }
            guard let window = destination, let x = request["x"] as? Double, let y = request["y"] as? Double,
                  let frame = window.contentView?.superview
            else { answer(["error": "hit needs an x and a y"]); return }
            let point = NSPoint(x: x, y: Double(window.frame.height) - y)
            let hit = frame.hitTest(frame.convert(point, from: nil))
            if request["middle"] as? Bool == true {
                // The middle button pressed and let go there. A probe's window
                // is hidden and takes no events through the app, so they are
                // handed to the view that catches the middle button over the
                // tabs (MiddleClick in TabBar.swift), the topmost one there.
                guard Store.testing else { answer(["error": "hit … middle only works on a --test run"]); return }
                func catcher(in view: NSView) -> NSView? {
                    for sub in view.subviews.reversed() { if let found = catcher(in: sub) { return found } }
                    guard String(describing: type(of: view)).contains("Catch") else { return nil }
                    return view.convert(view.bounds, to: nil).contains(point) ? view : nil
                }
                guard let target = catcher(in: frame) else { answer(["error": "nothing catches the middle button there"]); return }
                let before = browser.tabs.count
                for type in [NSEvent.EventType.otherMouseDown, .otherMouseUp] {
                    guard let event = NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                        pressure: type == .otherMouseUp ? 0 : 1
                    ) else { continue }
                    if type == .otherMouseDown { target.otherMouseDown(with: event) } else { target.otherMouseUp(with: event) }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    answer(["tabsBefore": before, "tabsAfter": browser.tabs.count])
                }
                return
            }
            if request["post"] as? Bool == true {
                // A press and release put in the app's own queue, so they go
                // the way a real click does — past the app's event monitors
                // (a split's PaneClick), through the window, to the view.
                guard Store.testing else { answer(["error": "hit … post only works on a --test run"]); return }
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    guard let event = NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                        pressure: type == .leftMouseUp ? 0 : 1
                    ) else { continue }
                    NSApp.postEvent(event, atStart: false)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    answer(["view": hit.map { String("\(type(of: $0))".prefix(60)) } ?? "", "active": browser.active?.title ?? ""])
                }
                return
            }
            if request["click"] as? Bool == true {
                // One press and release there, handed to the view under it the
                // way the double-click below is — for a button that a second
                // click would undo. Test runs only.
                guard Store.testing else { answer(["error": "hit … click only works on a --test run"]); return }
                // NSButton tracks the mouse synchronously. Sending mouseUp
                // after its mouseDown returns would hang the test window.
                if let button = hit as? NSButton {
                    button.performClick(nil)
                    answer(["view": String(describing: type(of: button)),
                            "talkOnStage": browser.talkOnStage, "active": browser.active?.title ?? ""])
                    return
                }
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    guard let event = NSEvent.mouseEvent(
                        with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                        pressure: type == .leftMouseUp ? 0 : 1
                    ) else { continue }
                    if type == .leftMouseDown { hit?.mouseDown(with: event) } else { hit?.mouseUp(with: event) }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    answer(["view": hit.map { String("\(type(of: $0))".prefix(60)) } ?? "",
                            "talkOnStage": browser.talkOnStage, "active": browser.active?.title ?? ""])
                }
                return
            }
            if request["double"] as? Bool == true {
                // A double-click there, handed to the view under it — through
                // the window it would never arrive, the probe being in the
                // back. On a test run only, and meant for a probe started
                // hidden, where the window changing size shows on no screen.
                guard Store.testing else { answer(["error": "hit … double only works on a --test run"]); return }
                let before = window.frame
                func event(_ type: NSEvent.EventType, _ clicks: Int) -> NSEvent? {
                    NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks,
                                       pressure: type == .leftMouseUp ? 0 : 1)
                }
                for clicks in [1, 2] {
                    if let down = event(.leftMouseDown, clicks) { hit?.mouseDown(with: down) }
                    if let up = event(.leftMouseUp, clicks) { hit?.mouseUp(with: up) }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    let after = window.frame
                    answer(["view": hit.map { String("\(type(of: $0))".prefix(60)) } ?? "",
                            "before": [Int(before.width), Int(before.height)], "after": [Int(after.width), Int(after.height)],
                            "zoomed": window.isZoomed])
                }
                return
            }
            answer([
                "view": hit.map { String("\(type(of: $0))".prefix(60)) } ?? "",
                "canMoveWindow": hit?.mouseDownCanMoveWindow ?? false,
                "windowMovable": window.isMovable,
                "titleBar": y <= Double(window.frame.height - window.contentLayoutRect.height),
            ])

        case "field":
            // Text put into the address field the way a paste puts it — the
            // whole of it replacing what is selected — or typed a character
            // at a time, each timed from the moment it goes in to the moment
            // the run loop next rests: the list worked out, SwiftUI's update
            // and Core Animation's commit included. Only on a SEARCH_PROBE run.
            guard Store.testing else { answer(["error": "field only works on a --test run — it would type into your browser"]); return }
            guard let text = request["text"] as? String, !text.isEmpty else { answer(["error": "field needs some text"]); return }
            let pieces = request["type"] as? Bool == true ? text.map(String.init) : [text]
            if browser.fieldShowing { browser.askFocus() } else { browser.edit() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                guard let field = Bench.addressField(in: Links.window?.contentView),
                      let editor = field.currentEditor() as? NSTextView
                else { answer(["error": "the address field has no editor"]); return }
                var times: [[Double]] = []
                @MainActor func next(_ index: Int) {
                    guard index < pieces.count else {
                        var out: [String: Any] = ["field": field.stringValue, "typed": browser.typed, "offers": browser.offers.map(\.key), "ms": times]
                        guard request["go"] as? Bool == true, let tab = browser.active else { answer(out); return }
                        // Then Return, as the field's own delegate takes it:
                        // how long until WebKit is loading the page.
                        out["viewWasBuilt"] = tab.built != nil
                        let start = CACurrentMediaTime()
                        var loading: Double?
                        let watch = tab.$loading.first(where: { $0 }).sink { _ in loading = (CACurrentMediaTime() - start) * 1000 }
                        browser.submit()
                        out["returned"] = (CACurrentMediaTime() - start) * 1000
                        Bench.whenResting(since: start) { rested in
                            out["rested"] = rested
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                                watch.cancel()
                                out["loading"] = loading ?? -1
                                answer(out)
                            }
                        }
                        return
                    }
                    let start = CACurrentMediaTime()
                    editor.insertText(pieces[index], replacementRange: NSRange(location: NSNotFound, length: 0))
                    let inserted = (CACurrentMediaTime() - start) * 1000
                    Bench.whenResting(since: start) { rested in
                        times.append([inserted, rested])
                        DispatchQueue.main.async { next(index + 1) }
                    }
                }
                next(0)
            }

        case "bookmark":
            // A bookmark picked from the button's list, through the same
            // call the list makes: how long until WebKit is loading it, and
            // until the run loop rests. Only on a SEARCH_PROBE run.
            guard Store.testing else { answer(["error": "bookmark only works on a --test run — it would load a page in your tab"]); return }
            guard let url = (request["url"] as? String).flatMap(Address.url(from:)) else { answer(["error": "bookmark needs a url"]); return }
            // "new": into a new tab, whose page has yet to be built.
            if request["new"] as? Bool == true { browser.newTab(immediate: true) }
            guard let tab = browser.active else { answer(["error": "no tab to open it in"]); return }
            browser.bookmarksOpen = true
            let built = tab.built != nil
            var loading: Double?
            let start = CACurrentMediaTime()
            let watch = tab.$loading.first(where: { $0 }).sink { _ in loading = (CACurrentMediaTime() - start) * 1000 }
            browser.pickBookmark(url)
            let returned = (CACurrentMediaTime() - start) * 1000
            Bench.whenResting(since: start) { rested in
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    watch.cancel()
                    answer(["returned": returned, "loading": loading ?? -1, "rested": rested,
                            "viewWasBuilt": built, "listStillOpen": browser.bookmarksOpen, "sameTab": browser.active?.id == tab.id])
                }
            }

        case "agent-context":
            guard Store.testing else { answer(["error": "agent-context only works on a --test run"]); return }
            if let on = request["guides"] as? Bool { browser.prefs.agentGuides = on }
            if let on = request["frontends"] as? Bool { browser.prefs.agentFrontends = on }
            if let on = request["nanoEnabled"] as? Bool { browser.prefs.agentNanoAttention = on }
            switch request["action"] as? String {
            case "prewarm": AgentEngine.shared.prewarm(backend: browser.agent.backend, prefs: browser.prefs)
            case "nano-refresh": browser.agent.refreshNanoAttention()
            case "nano-choose": browser.agent.chooseNanoAttention(request["model"] as? String ?? "")
            case "nano-leave": browser.agent.leaveNanoAttention()
            case "branch":
                let replies = browser.agent.entries.filter { $0.kind == .reply }
                let index = request["reply"] as? Int ?? 0
                answer(["branched": replies.indices.contains(index) && browser.agent.branchChat(through: replies[index].id)])
                return
            case "frontend": browser.showFrontend()
            case "inline-visual": browser.showFrontend(inline: true)
            case "design-next": browser.agent.frontend?.designNext.toggle()
            case "pick-element": browser.toggleFrontendPicker()
            case "clear-element": browser.agent.frontend?.target = nil
            case "parent-element":
                if let parent = browser.agent.frontend?.target?.parent { browser.agent.frontend?.target = parent }
            case "close-frontend": browser.agent.frontend = nil
            case "check-mcp":
                Task {
                    let names = try? await AgentTools.shared.checkBrowserTools()
                    answer(["tools": names ?? [], "failed": AgentTools.shared.startupProblem != nil])
                }
                return
            case "toggle-mcp":
                if let name = request["server"] as? String, let enabled = request["on"] as? Bool,
                   let i = browser.prefs.agentMCPServers.firstIndex(where: { $0.name == name }) {
                    browser.prefs.agentMCPServers[i].enabled = enabled
                }
                answer(["pending": browser.agent.needsMCPReconnect])
                return
            case "selection":
                guard let tab = browser.active, let web = tab.built else { answer(["error": "no active page"]); return }
                web.evaluateJavaScript(PageView.selected, in: nil, in: .defaultClient) { result in
                    browser.askAboutSelection((try? result.get()) as? String ?? "", from: tab)
                    answer(["attached": browser.agent.passage != nil])
                }
                return
            case "remove": browser.agent.passage = nil
            case "explain": browser.runSelectionAction(.explain)
            case "open-chat-link":
                guard let text = request["url"] as? String, let url = URL(string: text), Browser.peekable(url)
                else { answer(["error": "expected a web link"]); return }
                browser.openChatLink(url)
            case "keep-chat-link":
                if browser.chatSource != nil { browser.keepPeek() }
            case "open-passage":
                guard let passage = browser.agent.passage ?? browser.agent.entries.last(where: { $0.passage != nil })?.passage else {
                    answer(["error": "no selected passage"])
                    return
                }
                browser.openPassage(passage)
            case "compare":
                let ids = request["ids"] as? [String] ?? []
                let pages = ids.compactMap { find(["id": $0], in: browser) }
                var selection = ComparisonPages(browser: browser, documents: [:])
                for tab in pages { selection.documents[tab.id] = ComparisonPages.Document(tab) }
                let focus = request["focus"] as? String ?? ""
                let prepared = ids.count == pages.count && browser.agent.prepareComparison(selection, tabs: pages, focus: focus)
                answer(["prepared": prepared])
                return
            case "send":
                browser.agent.send(page: browser.agent.withPage && !browser.agentFull ? browser.active : nil,
                                   frontend: browser.agent.requestsPage)
            case "stop": browser.agent.stop()
            case "pin": browser.agent.pin(request["on"] as? Bool == true ? browser.active : nil)
            case "attachments":
                guard let tab = find(request, in: browser) else { answer(missing(request)); return }
                browser.agent.mentionTab(tab)
                browser.agent.mentionHistory(title: "Sample", url: URL(string: "https://example.test/sample")!)
                browser.agent.attachImages([Agent.PastedImage(
                    mimeType: "image/png", base64: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=",
                    label: "Sample", width: 1, height: 1
                )])
            case "editQueue":
                if let first = browser.agent.queue.first { browser.agent.edit(first.id) }
            case "cancelEdit": browser.agent.cancelQueueEdit()
            case "resumeQueue": browser.agent.resumeHeldQueue()
            case "inspect":
                if let id = request["id"] as? String { AgentTools.shared.inspectPage(id) }
            default: break
            }
            if let words = request["draft"] as? String { browser.agent.draft = words }
            if let on = request["withPage"] as? Bool { browser.agent.withPage = on }
            if let on = request["enabled"] as? Bool { browser.prefs.agentSelection = on }
            if let on = request["drafts"] as? Bool { browser.prefs.agentDrafts = on }
            if let on = request["tabChats"] as? Bool { browser.prefs.agentTabChats = on }
            if let words = request["prepare"] as? String { browser.agent.prepareDraft(words) }
            answer(["ok": true])

        case "acp":
            // A turn built from ACP updates by hand: `ask` starts one, each
            // update goes in through the door graff's do, `done` ends it.
            // For drawing steps, plans and diffs a model won't do on cue.
            guard Store.testing else { answer(["error": "acp only works on a --test run — it would write into your chats"]); return }
            if !browser.consulting {
                browser.prefs.usesAgent = true
                browser.consulting = true
            }
            if let asking = request["ask"] as? String {
                browser.agent.rehearse(asking: asking)
            } else if request["done"] as? Bool == true {
                browser.agent.rehearse(piece: "")
                browser.agent.rehearsed()
            } else if let update = request["update"] as? [String: Any] {
                browser.agent.rehearse(update: update)
            }
            answer(["entries": browser.agent.entries.count])

        case "stream":
            // A long answer arriving in the column a piece at a time, through
            // the door graff's own updates come in by: each piece timed from
            // going in to the run loop's next rest — SwiftUI's update, the
            // text laid out, Core Animation's commit. The same answer every
            // run, so one build can be held against the next. Only on a
            // SEARCH_PROBE run. The column is opened, as `ui agent on` opens
            // it, and graff — which opening it wakes — left to finish coming
            // up first, so it doesn't change the column halfway through.
            guard Store.testing else { answer(["error": "stream only works on a --test run — it would write into your chats"]); return }
            guard browser.agent.phase != .working else { answer(["error": "graff is working. Try again once it's done"]); return }
            if !browser.consulting {
                browser.prefs.usesAgent = true
                browser.consulting = true
            }
            let settleBy = Date().addingTimeInterval(15)
            @MainActor func whenSettled(_ then: @escaping @MainActor () -> Void) {
                let phase = browser.agent.phase
                if (phase != .asleep && phase != .starting) || Date() > settleBy {
                    // And a beat for the column to be drawn.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { then() }
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { whenSettled(then) }
                }
            }
            let size = max(200, request["size"] as? Int ?? 12_000)
            let piece = max(1, request["piece"] as? Int ?? 24)
            let answerText = Bench.longAnswer(size)
            var pieces: [String] = []
            var rest = Substring(answerText)
            while !rest.isEmpty { pieces.append(String(rest.prefix(piece))); rest = rest.dropFirst(piece) }
            var times: [Double] = []
            @MainActor func next(_ index: Int) {
                guard index < pieces.count else {
                    browser.agent.rehearsed()
                    let sorted = times.sorted()
                    let tenth = max(1, times.count / 10)
                    let mean = { (slice: ArraySlice<Double>) in slice.reduce(0, +) / Double(slice.count) }
                    answer([
                        "pieces": times.count, "chars": answerText.count,
                        "totalMs": times.reduce(0, +),
                        "firstTenthMs": mean(times.prefix(tenth)), "lastTenthMs": mean(times.suffix(tenth)),
                        "p50Ms": sorted[sorted.count / 2], "p95Ms": sorted[min(sorted.count - 1, sorted.count * 95 / 100)],
                        "maxMs": sorted.last ?? 0,
                        "over8ms": times.filter { $0 > 8.33 }.count, "over16ms": times.filter { $0 > 16.67 }.count,
                    ])
                    return
                }
                let start = CACurrentMediaTime()
                browser.agent.rehearse(piece: pieces[index])
                Bench.whenResting(since: start) { rested in
                    times.append(rested)
                    DispatchQueue.main.async { next(index + 1) }
                }
            }
            whenSettled {
                browser.agent.rehearse(asking: "Tell me everything, with sources.")
                next(0)
            }

        case "import":
            // Another browser's passwords, bookmarks and history, brought in
            // through the same calls the import sheet makes. Only on a test
            // run, which reads made-up profiles from its own folder's Import/
            // (see Chromium.base), never a real browser.
            guard Store.testing else { answer(["error": "import only works on a --test run"]); return }
            let found = ImportSource.installed()
            guard let source = found.first(where: { $0.name == request["from"] as? String }) else {
                answer(["found": found.map(\.name)])
                return
            }
            let what = request["what"] as? [String] ?? []
            let profile = request["profile"] as? String
            var out: [String: Any] = ["found": found.map(\.name), "profiles": source.profiles.map(\.id)]
            let preview = source.preview(profile: profile)
            out["preview"] = ["bookmarks": preview.bookmarks, "places": preview.places, "passwords": preview.passwords,
                              "extensions": preview.extensions, "sealedBookmarks": preview.sealedBookmarks]
            if what.contains("bookmarks") {
                let (added, already) = browser.takeBookmarks(from: source, profile: profile)
                out["bookmarks"] = ["added": added, "already": already, "total": browser.bookmarks.count,
                                    "top": browser.bookmarks.roots.map(\.title)]
            }
            if what.contains("history") {
                let places = source.places(profile: profile, limit: 10_000)
                for place in places { browser.history.take(place.url, title: place.title, count: place.count, last: place.last) }
                browser.history.settle()
                out["places"] = places.count
            }
            if what.contains("passwords") {
                let outcome = Result { try source.read(profile: profile) }
                if case .success(let read) = outcome { out["read"] = read.logins.count }
                browser.took(outcome, from: source.name)
                out["saved"] = browser.saved.count
            }
            answer(out)

        case "menu":
            // The Bookmarks menu as it is about to open: the menu bar
            // told it is being tracked, SwiftUI's own update run on it, its
            // first folder opened — then what each holds. Only on a
            // SEARCH_PROBE run; nothing is drawn.
            guard Store.testing else { answer(["error": "menu only works on a --test run"]); return }
            guard let main = NSApp.mainMenu, let menu = main.items.first(where: { $0.title == "Bookmarks" })?.submenu
            else { answer(["error": "no Bookmarks menu"]); return }
            let before = menu.items.count
            let wrapped = menu.delegate.map { "\(type(of: $0))" } ?? "none"
            let start = CACurrentMediaTime()
            NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: main)
            let filled = (CACurrentMediaTime() - start) * 1000
            menu.delegate?.menuNeedsUpdate?(menu)
            let folder = menu.items.first { $0.submenu != nil && $0.tag != 0 }?.submenu
            if let folder { folder.delegate?.menuNeedsUpdate?(folder) }
            // "open": the first bookmark in that folder picked, as a click would.
            if request["open"] as? Bool == true, let folder,
               let index = folder.items.firstIndex(where: { $0.representedObject is URL }) {
                folder.performActionForItem(at: index)
            }
            answer(["delegate": wrapped, "before": before, "after": menu.items.count, "ours": BookmarkMenu.shared.count, "fillMs": filled,
                    "titles": menu.items.prefix(8).map { $0.isSeparatorItem ? "—" : $0.title },
                    "firstFolder": folder?.items.prefix(4).map(\.title) ?? [],
                    "active": browser.active?.address?.absoluteString ?? ""])

        case "keyeq":
            // A ⌘ shortcut pressed while the page has the keyboard, put
            // through the app's key handling and then to the page's view, as
            // AppKit does with a key window — which a hidden probe hasn't.
            // Reports what Search did and what the page saw. Only on a
            // SEARCH_PROBE run.
            guard Store.testing else { answer(["error": "keyeq only works on a --test run"]); return }
            guard let tab = browser.active, let web = tab.built, let window = web.window,
                  let chars = request["chars"] as? String, let code = request["code"] as? Int
            else { answer(["error": "keyeq needs a loaded tab, the characters and the key code"]); return }
            var flags: NSEvent.ModifierFlags = [.command]
            if (request["mods"] as? [String] ?? []).contains("shift") { flags.insert(.shift) }
            window.makeFirstResponder(web)
            guard let event = NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: flags,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: UInt16(code)
            ) else { answer(["error": "no event"]); return }
            let before = (finding: browser.finding, summoning: browser.editing, folded: browser.folded)
            var firstPass = "search"
            if ContentView.keyHook?(event) != nil {
                firstPass = "page"
                _ = web.performKeyEquivalent(with: event)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                web.evaluateJavaScript("JSON.stringify(window.__keys || [])") { seen, _ in
                    MainActor.assumeIsolated {
                        answer(["firstPass": firstPass, "pageSaw": seen as? String ?? "",
                                "finding": [before.finding, browser.finding], "fieldUp": [before.summoning, browser.editing],
                                "folded": [before.folded, browser.folded]])
                    }
                }
            }

        case "accounts":
            // The list under the sign-in box the caret is in — passkeys, then
            // passwords — and, with "pick", a click on its row by number,
            // counted from 0. Only on a SEARCH_PROBE run: it would sign in.
            guard Store.testing else { answer(["error": "accounts only works on a --test run"]); return }
            guard let list = browser.suggesting else { answer(["shown": false]); return }
            let rows = list.passkeys.map { ["passkey": $0.name] } + list.logins.map { ["login": $0.user] }
            if let pick = request["pick"] as? Int {
                guard rows.indices.contains(pick) else { answer(["error": "no row \(pick)"]); return }
                if pick < list.passkeys.count { browser.choose(list.passkeys[pick]) } else { browser.choose(list.logins[pick - list.passkeys.count]) }
            }
            answer(["shown": true, "rows": rows, "spot": [list.spot.minX, list.spot.minY, list.spot.width, list.spot.height]])

        case "split-drag":
            // Hill-climb benchmark for Split View divider dragging at 120 Hz:
            // moves the divider STEPS times, 8.33 ms apart, measuring main-thread
            // + Core Animation commit latency per frame (8.33 ms = 120 FPS budget).
            guard Store.testing else { answer(["error": "split-drag only works on a --test run"]); return }
            if browser.shownSplit == nil { browser.toggleSplit() }
            guard browser.shownSplit != nil else { answer(["error": "split-drag needs two tabs in Split View"]); return }
            let steps = min(max(request["steps"] as? Int ?? 60, 10), 240)
            var times: [Double] = []
            SplitDragBench.begin()
            @MainActor func step(_ n: Int) {
                guard n < steps else {
                    SplitDragBench.end()
                    let sorted = times.sorted()
                    let p50 = sorted[sorted.count / 2]
                    let p95 = sorted[min(sorted.count - 1, sorted.count * 95 / 100)]
                    let maxMs = sorted.last ?? 0
                    let over8 = times.filter { $0 > 8.33 }.count
                    let over16 = times.filter { $0 > 16.67 }.count
                    answer([
                        "steps": steps, "p50Ms": p50, "p95Ms": p95, "maxMs": maxMs,
                        "over8ms": over8, "over16ms": over16,
                        "mode": SplitDragBench.mode,
                    ])
                    return
                }
                let start = CACurrentMediaTime()
                let t = Double(n % 60 < 30 ? n % 30 : 60 - n % 30) / 30.0
                let frac = CGFloat(0.28 + t * 0.44)
                if !SplitDragBench.move(to: frac) {
                    browser.split?.fraction = frac
                }
                Bench.whenResting(since: start) { ms in
                    times.append(ms)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.00833) { step(n + 1) }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { step(0) }

        case "fill":
            // What the window spends on the page scrolling: the page's report
            // of where it is, STEPS times, 8 ms apart, each timed until the
            // run loop rests again — SwiftUI's update and Core Animation's
            // commit included. For the reading fill and what watches the tab.
            guard Store.testing else { answer(["error": "fill only works on a --test run"]); return }
            guard let tab = browser.active else { answer(["error": "no tab"]); return }
            let steps = request["steps"] as? Int ?? 200
            var times: [Double] = []
            @MainActor func step(_ n: Int) {
                guard n < steps else {
                    let sorted = times.sorted()
                    answer(["steps": steps, "median": sorted[sorted.count / 2], "p90": sorted[sorted.count * 9 / 10],
                            "total": times.reduce(0, +), "reading": tab.reading])
                    return
                }
                let start = CACurrentMediaTime()
                // Down and back, half a percent at a time.
                let at = Double(n % 200 < 100 ? n % 100 : 100 - n % 100) / 100
                tab.scrolled(to: at * 4000, of: 4000)
                Bench.whenResting(since: start) { ms in
                    times.append(ms)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.008) { step(n + 1) }
                }
            }
            step(0)

        case "tab-switch":
            guard Store.testing else { answer(["error": "tab-switch only works on a --test run"]); return }
            let loaded = browser.tabs.filter { !$0.isBlank }
            guard loaded.count >= 2 else {
                answer(["error": "tab-switch needs at least two non-blank tabs"])
                return
            }
            let first = (browser.active?.isBlank == false ? browser.active : nil) ?? loaded[0]
            guard let second = loaded.first(where: { $0.id != first.id }) else {
                answer(["error": "tab-switch needs two distinct tabs"])
                return
            }
            let steps = min(max(request["steps"] as? Int ?? 40, 4), 200)
            var times: [Double] = []
            times.reserveCapacity(steps)
            @MainActor func step(_ n: Int) {
                guard n < steps else {
                    browser.select(first)
                    let sorted = times.sorted()
                    let p50 = sorted[sorted.count / 2]
                    let p95 = sorted[min(sorted.count - 1, sorted.count * 95 / 100)]
                    let maxMs = sorted.last ?? 0
                    answer([
                        "steps": steps,
                        "p50Ms": p50,
                        "p95Ms": p95,
                        "maxMs": maxMs,
                        "totalMs": times.reduce(0, +),
                    ])
                    return
                }
                let start = CACurrentMediaTime()
                browser.select(n % 2 == 0 ? second : first)
                Bench.whenResting(since: start) { ms in
                    times.append(ms)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { step(n + 1) }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { step(0) }

        case "progress-churn":
            guard Store.testing else { answer(["error": "progress-churn only works on a --test run"]); return }
            guard let tab = browser.active, !tab.isBlank else {
                answer(["error": "progress-churn needs a loaded active tab"])
                return
            }
            let steps = min(max(request["steps"] as? Int ?? 60, 10), 200)
            var times: [Double] = []
            times.reserveCapacity(steps)
            tab.benchSetProgress(0.05, loading: true)
            @MainActor func step(_ n: Int) {
                guard n < steps else {
                    tab.benchSetProgress(1.0, loading: false)
                    let sorted = times.sorted()
                    let p50 = sorted[sorted.count / 2]
                    let p95 = sorted[min(sorted.count - 1, sorted.count * 95 / 100)]
                    let maxMs = sorted.last ?? 0
                    answer([
                        "steps": steps,
                        "p50Ms": p50,
                        "p95Ms": p95,
                        "maxMs": maxMs,
                        "totalMs": times.reduce(0, +),
                    ])
                    return
                }
                let start = CACurrentMediaTime()
                let value = 0.05 + 0.90 * Double(n % 40) / 40.0
                tab.benchSetProgress(value, loading: true)
                Bench.whenResting(since: start) { ms in
                    times.append(ms)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.008) { step(n + 1) }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { step(0) }

        case "find-perf":
            guard Store.testing else { answer(["error": "find-perf only works on a --test run"]); return }
            guard let tab = browser.active, !tab.isBlank, let web = tab.built else {
                answer(["error": "find-perf needs a loaded active tab"])
                return
            }
            let rawQuery = (request["query"] as? String ?? "field").trimmingCharacters(in: .whitespacesAndNewlines)
            let query = rawQuery.isEmpty ? "field" : rawQuery
            let repeats = min(max(request["repeats"] as? Int ?? 3, 1), 10)
            var inputs: [String] = []
            let chars = Array(query)
            for _ in 0..<repeats {
                for len in 1...chars.count {
                    inputs.append(String(chars.prefix(len)))
                }
            }
            guard let countScript = browser.findCountScript(for: query) else {
                answer(["error": "invalid find query"])
                return
            }
            browser.openFind()
            var times: [Double] = []
            times.reserveCapacity(inputs.count)
            @MainActor func step(_ n: Int) {
                guard n < inputs.count else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) {
                        let debouncedMatches = browser.findMatches
                        let jsStart = CACurrentMediaTime()
                        web.evaluateJavaScript(countScript) { result, _ in
                            MainActor.assumeIsolated {
                                let countMs = (CACurrentMediaTime() - jsStart) * 1000
                                let matches = (result as? NSNumber)?.intValue ?? 0
                                browser.closeFind()
                                let sorted = times.sorted()
                                let p50 = sorted.isEmpty ? 0 : sorted[sorted.count / 2]
                                let p95 = sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, sorted.count * 95 / 100)]
                                let maxMs = sorted.last ?? 0
                                answer([
                                    "query": query,
                                    "keystrokes": inputs.count,
                                    "typeP50Ms": p50,
                                    "typeP95Ms": p95,
                                    "typeMaxMs": maxMs,
                                    "countMs": countMs,
                                    "matches": matches,
                                    "debouncedMatches": debouncedMatches,
                                ])
                            }
                        }
                    }
                    return
                }
                let start = CACurrentMediaTime()
                browser.needle = inputs[n]
                Bench.whenResting(since: start) { ms in
                    times.append(ms)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { step(n + 1) }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { step(0) }

        case "scroll-fps":
            // Drive STEPS continuous vertical trackpad scroll events at 120 Hz
            // into the active WKWebView and measure frame cadence + main-thread
            // scrollWheel cost alongside WebKit scroll performance samples and
            // live WebContent requestAnimationFrame cadence.
            guard Store.testing else { answer(["error": "scroll-fps only works on a --test run"]); return }
            guard let tab = browser.active, let web = tab.built else {
                answer(["error": "scroll-fps needs a loaded active tab"])
                return
            }
            let steps = min(max(request["steps"] as? Int ?? 120, 20), 600)
            let dy = request["dy"] as? Double ?? -36
            let setPerfSel = NSSelectorFromString("_setScrollPerformanceDataCollectionEnabled:")
            let perfDataSel = NSSelectorFromString("_scrollPerformanceData")
            let getOcclSel = NSSelectorFromString("_windowOcclusionDetectionEnabled")
            let setOcclSel = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
            func setPerfCollection(_ on: Bool) {
                guard web.responds(to: setPerfSel) else { return }
                typealias SetFn = @convention(c) (AnyObject, Selector, Bool) -> Void
                unsafeBitCast(web.method(for: setPerfSel), to: SetFn.self)(web, setPerfSel, on)
            }
            func getOcclusionDetection() -> Bool {
                guard web.responds(to: getOcclSel) else { return true }
                typealias GetFn = @convention(c) (AnyObject, Selector) -> Bool
                return unsafeBitCast(web.method(for: getOcclSel), to: GetFn.self)(web, getOcclSel)
            }
            func setOcclusionDetection(_ on: Bool) {
                guard web.responds(to: setOcclSel) else { return }
                typealias SetFn = @convention(c) (AnyObject, Selector, Bool) -> Void
                unsafeBitCast(web.method(for: setOcclSel), to: SetFn.self)(web, setOcclSel, on)
                if let win = web.window {
                    NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: win)
                }
            }
            let priorOcclusion = getOcclusionDetection()
            setOcclusionDetection(false)
            setPerfCollection(true)
            let startRafJS = """
            (() => {
              window.__browseScrollFps = { vis: document.visibilityState, dts: [], run: true };
              let last = performance.now();
              function tick(now) {
                const s = window.__browseScrollFps;
                if (!s || !s.run) return;
                s.vis = document.visibilityState;
                s.dts.push(+(now - last).toFixed(2));
                last = now;
                requestAnimationFrame(tick);
              }
              requestAnimationFrame(tick);
              return document.visibilityState;
            })()
            """
            let stopRafJS = """
            (() => {
              const s = window.__browseScrollFps;
              if (!s) return null;
              s.run = false;
              const dts = s.dts.slice(1).sort((a, b) => a - b);
              const avg = dts.length ? dts.reduce((a, b) => a + b, 0) / dts.length : 0;
              return JSON.stringify({
                vis: s.vis || document.visibilityState,
                n: dts.length,
                fps: avg ? +(1000 / avg).toFixed(1) : 0,
                p50: dts[Math.floor(dts.length * 0.5)] || 0,
                p95: dts[Math.floor(dts.length * 0.95)] || 0,
                max: dts[dts.length - 1] || 0,
                over17: dts.filter(v => v > 17).length,
                over33: dts.filter(v => v > 33).length
              });
            })()
            """
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                web.evaluateJavaScript("window.scrollY") { startVal, _ in
                    MainActor.assumeIsolated {
                        let scrollYStart = (startVal as? NSNumber)?.doubleValue ?? 0
                        web.evaluateInSearch(startRafJS) { _ in
                            MainActor.assumeIsolated {
                                var holder: ScrollBenchDriver?
                                let driver = ScrollBenchDriver(web: web, steps: steps, dy: dy) { frameTimes, workTimes, midY, mode in
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                                        web.evaluateJavaScript("window.scrollY") { endVal, _ in
                                            MainActor.assumeIsolated {
                                                let scrollYEnd = (endVal as? NSNumber)?.doubleValue ?? 0
                                                web.evaluateInSearch(stopRafJS) { rafRaw in
                                                    MainActor.assumeIsolated {
                                                        var rafStats: [String: Any] = [:]
                                                        if let jsonText = rafRaw as? String,
                                                           let data = jsonText.data(using: .utf8),
                                                           let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                                                            rafStats = parsed
                                                        }
                                                        var samples = 0
                                                        if web.responds(to: perfDataSel),
                                                           let raw = web.perform(perfDataSel)?.takeUnretainedValue() {
                                                            if let arr = raw as? [Any] { samples = arr.count }
                                                            else if let dict = raw as? [AnyHashable: Any] { samples = dict.count }
                                                        }
                                                        setPerfCollection(false)
                                                        setOcclusionDetection(priorOcclusion)
                                                        let fSorted = frameTimes.sorted()
                                                        let wSorted = workTimes.sorted()
                                                        let fP50 = fSorted.isEmpty ? 0 : fSorted[fSorted.count / 2]
                                                        let fP95 = fSorted.isEmpty ? 0 : fSorted[min(fSorted.count - 1, fSorted.count * 95 / 100)]
                                                        let fMax = fSorted.last ?? 0
                                                        let wP50 = wSorted.isEmpty ? 0 : wSorted[wSorted.count / 2]
                                                        let wP95 = wSorted.isEmpty ? 0 : wSorted[min(wSorted.count - 1, wSorted.count * 95 / 100)]
                                                        let wMax = wSorted.last ?? 0
                                                        answer([
                                                            "steps": steps,
                                                            "mode": mode,
                                                            "frameP50Ms": fP50,
                                                            "frameP95Ms": fP95,
                                                            "frameMaxMs": fMax,
                                                            "over8ms": frameTimes.filter { $0 > 8.33 }.count,
                                                            "over16ms": frameTimes.filter { $0 > 16.67 }.count,
                                                            "workP50Ms": wP50,
                                                            "workP95Ms": wP95,
                                                            "workMaxMs": wMax,
                                                            "scrollYStart": scrollYStart,
                                                            "scrollYMid": midY,
                                                            "scrollYEnd": scrollYEnd,
                                                            "prefersNear60FPS": FrameRate.prefersNear60(web.configuration.preferences) as Any,
                                                            "scrollPerfSamples": samples,
                                                            "visibilityState": rafStats["vis"] as? String ?? "unknown",
                                                            "pageFrames": rafStats["n"] as? Int ?? 0,
                                                            "pageFps": rafStats["fps"] as? Double ?? 0,
                                                            "pageFrameP50Ms": rafStats["p50"] as? Double ?? 0,
                                                            "pageFrameP95Ms": rafStats["p95"] as? Double ?? 0,
                                                            "pageFrameMaxMs": rafStats["max"] as? Double ?? 0,
                                                            "pageOver17ms": rafStats["over17"] as? Int ?? 0,
                                                            "pageOver33ms": rafStats["over33"] as? Int ?? 0,
                                                        ])
                                                        holder = nil
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                                holder = driver
                                driver.start()
                                _ = holder
                            }
                        }
                    }
                }
            }

        case "peek":
            // A link's page in the peek panel over the tab in front, as a
            // shift-click on it would open it (see Peek.swift); "close" puts
            // it away. Only on a SEARCH_PROBE run.
            guard Store.testing else { answer(["error": "peek only works on a --test run"]); return }
            if request["url"] as? String == "close" {
                browser.closePeek()
                answer(["peek": ""])
                return
            }
            guard let tab = browser.active, let text = request["url"] as? String, let url = URL(string: text)
            else { answer(["error": "peek needs a tab in front and an address"]); return }
            browser.peek(url, from: tab)
            answer(["peek": url.absoluteString])

        case "pull":
            // Two fingers sideways over the page: DX points in STEPS scroll
            // events spread over MS milliseconds, with a trackpad's phases,
            // handed to the page's view — for the swipe back and forward.
            // Reports where the tab is after. Only on a SEARCH_PROBE run.
            guard Store.testing else { answer(["error": "pull only works on a --test run"]); return }
            guard let tab = browser.active, let web = tab.built, let dx = request["dx"] as? Double
            else { answer(["error": "pull needs a loaded tab and a distance"]); return }
            let steps = max(2, request["steps"] as? Int ?? 10)
            let ms = max(1, request["ms"] as? Double ?? 200)
            let before = tab.address?.absoluteString ?? ""
            func send(_ phase: Int64, _ delta: Double) {
                guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: 0, wheel2: Int32(delta), wheel3: 0) else { return }
                cg.setIntegerValueField(CGEventField(rawValue: 88)!, value: 1) // kCGScrollWheelEventIsContinuous
                cg.setIntegerValueField(CGEventField(rawValue: 99)!, value: phase) // kCGScrollWheelEventScrollPhase
                cg.setIntegerValueField(CGEventField(rawValue: 97)!, value: Int64(delta)) // kCGScrollWheelEventPointDeltaAxis2
                if let event = NSEvent(cgEvent: cg) { web.scrollWheel(with: event) }
            }
            send(1, 0)
            for n in 1...steps {
                DispatchQueue.main.asyncAfter(deadline: .now() + ms / 1000 * Double(n) / Double(steps)) {
                    send(2, dx / Double(steps))
                    if n == steps { send(4, 0) }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + ms / 1000 + 1.2) {
                answer(["before": before, "after": tab.address?.absoluteString ?? ""])
            }

        case "place":
            // A tab put at another place in the row, as a drag would.
            guard let id = request["id"] as? String, let to = request["to"] as? Int,
                  let tab = browser.tabs.first(where: { Bench.short($0) == id && (Store.testing || $0.bench) })
            else { answer(["error": "place needs a tab id and an index"]); return }
            browser.move(tab, to: to)
            answer(["at": browser.tabs.firstIndex { $0.id == tab.id } ?? -1])

        case "window":
            // The browser's window, when a probe started hidden came up
            // without one: the Window menu's own item for it.
            guard Store.testing else { answer(["error": "window only works on a --test run"]); return }
            if Links.window?.contentView != nil, NSApp.windows.contains(where: { $0 === Links.window }) {
                answer(["window": "there"])
                return
            }
            let items = NSApp.mainMenu?.items.first { $0.submenu?.title == "Window" }?.submenu?.items ?? []
            guard let item = items.first(where: { $0.title == "browse" || $0.title == "Search" }), let action = item.action else {
                answer(["error": "no app item in the Window menu", "items": items.map(\.title)])
                return
            }
            NSApp.sendAction(action, to: item.target, from: item)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                answer(["window": NSApp.windows.map { "\(type(of: $0))" }, "hidden": NSApp.isHidden])
            }

        case "pages":
            // Pages that WebKit will paint, for `picture`, from a probe started
            // hidden: the app shown again without coming forward, but only
            // once its windows are all off the screen — the browser's own put
            // away, the bench's room far off every screen. Anything of the
            // app's that would show on a screen and the app is hidden again.
            guard Store.testing, let window = Links.window else { answer(["error": "pages only works on a --test run"]); return }
            func onScreen(_ w: NSWindow) -> Bool { NSScreen.screens.contains { $0.frame.intersects(w.frame) } }
            if request["on"] as? Bool == true {
                _ = room ?? makeRoom()
                window.orderOut(nil)
                for other in NSApp.windows where other !== room && onScreen(other) { other.orderOut(nil) }
                NSApp.unhideWithoutActivation()
                let showing = NSApp.windows.filter { $0.isVisible && onScreen($0) }
                if !showing.isEmpty {
                    NSApp.hide(nil)
                    answer(["error": "a window would have shown: \(showing.map { "\(type(of: $0))" })"])
                    return
                }
                answer(["pages": true])
            } else {
                NSApp.hide(nil)
                window.orderFront(nil)
                answer(["pages": false])
            }

        case "picture":
            // The whole window as a picture — the app's own drawing, with each
            // page on screen put in as WebKit pictures it — from a probe
            // started hidden, so nothing shows on anybody's screen. For the
            // images on the site.
            guard Store.testing else { answer(["error": "picture only works on a --test run"]); return }
            // A sheet or popover has its own window; `probe` gives its number.
            let pictured: NSWindow?
            if let number = request["window"] as? Int {
                pictured = NSApp.windows.first { $0.windowNumber == number }
            } else {
                pictured = Links.window
            }
            guard let window = pictured, let frame = window.contentView?.superview,
                  let path = request["path"] as? String, !path.isEmpty
            else { answer(["error": "picture needs a path"]); return }
            func pages(in view: NSView) -> [WKWebView] {
                if let web = view as? WKWebView { return [web] }
                return view.subviews.flatMap(pages)
            }
            // The page, when WebKit paints (see `pages`): the tab's address
            // loaded afresh in a view of its own in the bench's room, sized
            // as the page is, and pictured there.
            if !NSApp.isHidden, request["page"] as? Bool != false, let tab = browser.active, let address = tab.address,
               let live = tab.built, live.window === window {
                let rect = live.convert(live.bounds, to: nil)
                guard let chrome = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else { answer(["error": "nothing drawn"]); return }
                frame.cacheDisplay(in: frame.bounds, to: chrome)
                let stand = room ?? makeRoom()
                // The tab's own page by default — as it is, reader view or
                // things hidden included — lent to the room for the picture
                // and handed back; or, with `fresh`, the address loaded anew.
                let fresh = request["fresh"] as? Bool == true
                let home = live.superview
                let homeFrame = live.frame
                let page = fresh ? WKWebView(frame: NSRect(origin: .zero, size: rect.size), configuration: Web.configuration()) : live
                if !fresh {
                    live.removeFromSuperview()
                    live.frame = NSRect(origin: .zero, size: rect.size)
                    live.alphaValue = 1
                }
                func giveBack() {
                    guard !fresh else { page.removeFromSuperview(); return }
                    live.removeFromSuperview()
                    live.frame = homeFrame
                    home?.addSubview(live)
                }
                // A window off every screen counts as covered, and WebKit
                // paints nothing it thinks nobody sees; this one is told to
                // paint regardless.
                let occlusion = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
                if page.responds(to: occlusion) {
                    typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
                    unsafeBitCast(page.method(for: occlusion), to: Setter.self)(page, occlusion, false)
                }
                stand.contentView?.addSubview(page)
                if fresh { page.load(URLRequest(url: address)) }
                let settle = request["settle"] as? Double ?? 3
                func whenLoaded(_ tries: Int) {
                    guard page.isLoading, tries > 0 else {
                        DispatchQueue.main.asyncAfter(deadline: .now() + settle) {
                            page.takeSnapshot(with: nil) { image, _ in
                                MainActor.assumeIsolated {
                                    giveBack()
                                    let drawn = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: chrome.pixelsWide, pixelsHigh: chrome.pixelsHigh,
                                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
                                    guard let drawn else { answer(["error": "nothing drawn"]); return }
                                    drawn.size = frame.bounds.size
                                    NSGraphicsContext.saveGraphicsState()
                                    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: drawn)
                                    chrome.draw(in: frame.bounds)
                                    image?.draw(in: rect)
                                    NSGraphicsContext.restoreGraphicsState()
                                    do {
                                        try drawn.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                                        answer(["saved": path, "pixels": [drawn.pixelsWide, drawn.pixelsHigh], "page": [Int(rect.minX), Int(frame.bounds.height - rect.maxY), Int(rect.width), Int(rect.height)],
                                                "points": [Int(frame.bounds.width), Int(frame.bounds.height)], "lights": Bench.lights(of: window)])
                                    } catch { answer(["error": error.localizedDescription]) }
                                }
                            }
                        }
                        return
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { whenLoaded(tries - 1) }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { whenLoaded(80) }
                return
            }
            let shown = pages(in: frame).filter { !$0.isHidden && $0.alphaValue > 0 && !$0.frame.isEmpty }
            var taken: [(WKWebView, NSImage)] = []
            var left = shown.count
            func draw() {
                // Hiding a page for a snapshot resigns its first responder.
                // Keep a sequence of pictures from swallowing the next key.
                let focused = (window.firstResponder as? NSView).flatMap { responder in
                    taken.contains(where: { responder.isDescendant(of: $0.0) }) ? responder : nil
                }
                // Each page's picture where the page is, the page itself put
                // aside for the one drawing.
                var covers: [NSImageView] = []
                for (web, image) in taken {
                    let cover = NSImageView(frame: web.frame)
                    cover.image = image
                    cover.imageScaling = .scaleAxesIndependently
                    cover.autoresizingMask = web.autoresizingMask
                    web.superview?.addSubview(cover, positioned: .above, relativeTo: web)
                    web.isHidden = true
                    covers.append(cover)
                }
                frame.layoutSubtreeIfNeeded()
                defer {
                    covers.forEach { $0.removeFromSuperview() }
                    taken.forEach { $0.0.isHidden = false }
                    if let focused, focused.window === window { window.makeFirstResponder(focused) }
                }
                guard let picture = frame.bitmapImageRepForCachingDisplay(in: frame.bounds) else {
                    answer(["error": "nothing drawn"])
                    return
                }
                frame.cacheDisplay(in: frame.bounds, to: picture)
                do {
                    try picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    answer(["saved": path, "pixels": [picture.pixelsWide, picture.pixelsHigh],
                            "points": [Int(frame.bounds.width), Int(frame.bounds.height)], "lights": Bench.lights(of: window)])
                } catch { answer(["error": error.localizedDescription]) }
            }
            guard left > 0 else { draw(); return }
            for web in shown {
                web.takeSnapshot(with: nil) { image, _ in
                    MainActor.assumeIsolated {
                        if let image { taken.append((web, image)) }
                        left -= 1
                        if left == 0 { draw() }
                    }
                }
            }

        case "film":
            // The whole window, title bar and lights included, drawn every few
            // hundredths of a second while something animates — what a person
            // would see of it, from a probe started hidden that nobody sees.
            // The lights' own slide is a Core Animation one, which a drawing
            // doesn't show: where they are is reported beside each frame.
            guard Store.testing else { answer(["error": "film only works on a --test run"]); return }
            guard let window = Links.window, let frame = window.contentView?.superview,
                  let path = request["path"] as? String, !path.isEmpty
            else { answer(["error": "film needs something to do and a path"]); return }
            let count = min(60, max(1, request["frames"] as? Int ?? 14))
            let every = min(0.5, max(0.01, request["every"] as? Double ?? 0.03))
            // The column's corner — the lights, the pins, the first rows — is
            // what moves; the whole window would take longer to draw than a
            // frame lasts. Written out once the filming is over.
            let corner = NSRect(x: 0, y: frame.bounds.height - 460, width: min(380, frame.bounds.width), height: 460)
            // The pages under it take a third of a second each to draw into a
            // picture, longer than the whole animation: they sit the filming
            // out, and come back after.
            func pages(in view: NSView) -> [NSView] { view is WKWebView ? [view] : view.subviews.flatMap(pages) }
            let resting = pages(in: frame).filter { !$0.isHidden }
            resting.forEach { $0.isHidden = true }
            var shots: [[String: Any]] = []
            var pictures: [NSBitmapImageRep] = []
            let started = CACurrentMediaTime()
            func take(_ index: Int) {
                guard index < count else {
                    resting.forEach { $0.isHidden = false }
                    for (index, picture) in pictures.enumerated() {
                        let file = path + String(format: "-%02d.png", index)
                        if let data = picture.representation(using: .png, properties: [:]),
                           (try? data.write(to: URL(fileURLWithPath: file))) != nil { shots[index]["file"] = file }
                    }
                    answer(["frames": shots])
                    return
                }
                var shot: [String: Any] = ["t": Int((CACurrentMediaTime() - started) * 1000)]
                if let picture = frame.bitmapImageRepForCachingDisplay(in: corner) {
                    frame.cacheDisplay(in: corner, to: picture)
                    pictures.append(picture)
                }
                if let bar = Fold.titlebar {
                    let moved = bar.layer?.presentation()?.value(forKeyPath: "transform.translation.x") as? CGFloat ?? 0
                    let lifted = bar.layer?.presentation()?.value(forKeyPath: "transform.translation.y") as? CGFloat ?? 0
                    shot["lights"] = ["hidden": bar.isHidden, "x": Int(moved.rounded()), "y": Int(lifted.rounded()),
                                      "flipped": bar.superview?.isFlipped ?? false]
                }
                shots.append(shot)
                DispatchQueue.main.asyncAfter(deadline: .now() + every) { take(index + 1) }
            }
            take(0)
            switch request["action"] as? String {
            case "peek": browser.peek(true)
            case "unpeek": browser.peek(false)
            case "fold": browser.toggleFold()
            default: break
            }

        case "strip":
            // The row of tabs across the top, drawn off screen at a width,
            // with what the browser has now — for what the row looks like
            // without a window on anybody's screen.
            guard let path = request["path"] as? String else { answer(["error": "strip needs a path"]); return }
            let width = request["width"] as? Double ?? 1100
            let host = NSHostingView(rootView: TabBar(browser: browser).frame(width: width, height: Metrics.strip).background(Palette.ground))
            host.frame = NSRect(x: 0, y: 0, width: width, height: Double(Metrics.strip))
            let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = NSApp.effectiveAppearance
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                guard let picture = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { answer(["error": "nothing drawn"]); return }
                host.cacheDisplay(in: host.bounds, to: picture)
                do {
                    try picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    answer(["saved": path])
                } catch { answer(["error": error.localizedDescription]) }
                window.contentView = nil
            }

        case "consent":
            // The mark the Settings switch leaves (see Consent), in this test
            // world's own account: given, then granted or revoked if asked.
            guard Store.testing else { answer(["error": "consent only works on a --test run"]); return }
            let before = Consent.given
            switch request["action"] as? String {
            case "grant": Consent.grant()
            case "revoke": Consent.revoke()
            default: break
            }
            answer(["before": before, "after": Consent.given])

        case "fold":
            // The strip or the column as it comes out over the page once
            // folded (see Fold.swift), drawn off screen over red: whatever of
            // the page would show through it shows red. `picture` can't say —
            // it lays the page's own picture over everything drawn above it.
            guard Store.testing else { answer(["error": "fold only works on a --test run"]); return }
            guard let path = request["path"] as? String else { answer(["error": "fold needs a path"]); return }
            guard browser.folded, browser.peeking else { answer(["error": "fold and peek first: ui folded on, ui peek on"]); return }
            let width = request["width"] as? Double ?? 1100
            let size = NSSize(width: width, height: browser.prefs.sidebar ? 500 : 120)
            let host = NSHostingView(rootView: ZStack(alignment: .topLeading) {
                Color.red
                Fold(browser: browser, prefs: browser.prefs)
            }.frame(width: size.width, height: size.height))
            host.frame = NSRect(origin: .zero, size: size)
            let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = NSApp.effectiveAppearance
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                guard let picture = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { answer(["error": "nothing drawn"]); return }
                host.cacheDisplay(in: host.bounds, to: picture)
                do {
                    try picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    answer(["saved": path])
                } catch { answer(["error": error.localizedDescription]) }
                window.contentView = nil
            }

        case "little":
            // A small window for a link, made without being shown (see
            // Little.swift); then kept into the row, or closed.
            switch request["what"] as? String ?? "" {
            case "keep": LittleWindow.all.last?.keep()
            case "close": LittleWindow.all.last?.close()
            default:
                guard let text = request["what"] as? String, let url = URL(string: text) else { answer(["error": "little needs a url, keep or close"]); return }
                LittleWindow.show(url, for: browser, front: false)
            }
            answer([
                "littles": LittleWindow.all.map { $0.tab.address?.absoluteString ?? "" },
                "tabs": browser.tabs.map { ($0.pin != nil ? "PIN " : "") + ($0.address?.host() ?? "blank") },
                "active": browser.active?.address?.host() ?? "",
            ])

        case "site":
            // The site card for the tab on screen, or one step in on its
            // connection, drawn off screen (see SiteCard.swift).
            guard Store.testing else { answer(["error": "site only works on a --test run — it would picture your tab"]); return }
            guard let path = request["path"] as? String else { answer(["error": "site needs a path"]); return }
            guard let tab = browser.active, !tab.isBlank else { answer(["error": "no page on screen"]); return }
            let deeper = request["security"] as? Bool == true
            // On the ground: off screen there is no glass to stand on.
            let host = NSHostingView(rootView: AnyView(SiteCard(browser: browser, tab: tab, deeper: deeper) {}.fixedSize().background(Palette.ground)))
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = NSApp.effectiveAppearance
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                host.frame = NSRect(origin: .zero, size: host.fittingSize)
                guard let picture = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { answer(["error": "nothing drawn"]); return }
                host.cacheDisplay(in: host.bounds, to: picture)
                do {
                    try picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    answer(["saved": path])
                } catch { answer(["error": error.localizedDescription]) }
                window.contentView = nil
            }

        case "column":
            // The column of tabs, drawn off screen at its width, with what the
            // browser has now — the rows, the card for a new space, the dots.
            guard Store.testing else { answer(["error": "column only works on a --test run — it would picture your tabs"]); return }
            guard let path = request["path"] as? String else { answer(["error": "column needs a path"]); return }
            let height = request["height"] as? Double ?? 600
            let width = Double(browser.prefs.sideWidth)
            let host = NSHostingView(rootView: SideBar(browser: browser, prefs: browser.prefs).frame(width: width, height: height))
            host.frame = NSRect(x: 0, y: 0, width: width, height: height)
            let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.appearance = NSApp.effectiveAppearance
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                guard let picture = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { answer(["error": "nothing drawn"]); return }
                host.cacheDisplay(in: host.bounds, to: picture)
                do {
                    try picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                    answer(["saved": path])
                } catch { answer(["error": error.localizedDescription]) }
                window.contentView = nil
            }

        case "space":
            // The spaces, and switching between them, for a test of what a
            // space keeps apart. Test runs only: it moves your tabs about.
            guard Store.testing else { answer(["error": "space only works on a --test run"]); return }
            switch request["action"] as? String ?? "" {
            case "new": browser.addSpace(named: request["name"] as? String ?? "Test", sharesSignIns: request["fresh"] as? Bool != true)
            case "go": browser.switchSpace(index: (request["index"] as? Int ?? 1) - 1)
            case "delete": browser.deleteSpace(browser.spaceID)
            case "swipe":
                // Two fingers sideways over the column, as the swipe reads
                // them — the trackpad's own events can't reach a probe in the back.
                let dx = request["dx"] as? Double ?? -120
                SpaceSwipe.shared.start(for: browser)
                SpaceSwipe.shared.began()
                for _ in 0..<12 { SpaceSwipe.shared.moved(along: dx / 12) }
                SpaceSwipe.shared.ended()
            case "hold":
                // The fingers down and DX along, not yet let go — for a look
                // at the column mid-swipe.
                let dx = request["dx"] as? Double ?? -120
                SpaceSwipe.shared.start(for: browser)
                SpaceSwipe.shared.began()
                for _ in 0..<12 { SpaceSwipe.shared.moved(along: dx / 12) }
            case "release":
                SpaceSwipe.shared.ended()
            case "move":
                if let index = request["index"] as? Int { browser.moveSpace(browser.spaceID, to: index - 1) }
            default: break
            }
            let out: [String: Any] = [
                "on": browser.prefs.usesSpaces,
                "current": browser.space.name,
                "spaces": browser.spaces.map { ["name": $0.name, "id": $0.id.uuidString, "downloads": $0.downloads ?? "", "shared": $0.sharesSignIns == true] },
                "parked": browser.parked.map { [$0.key.uuidString: $0.value.tabs.count] },
                "tabs": browser.tabs.count,
                "making": browser.makingSpace,
                "swipe": Double(browser.spaceSwipe),
                "pages": Web.pages.allObjects.map { $0.configuration.websiteDataStore.identifier?.uuidString ?? "default" },
            ]
            // And the stores WebKit keeps by identifier, a moment later —
            // what a deleted space should have taken with it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                WKWebsiteDataStore.fetchAllDataStoreIdentifiers { ids in
                    MainActor.assumeIsolated {
                        // What is still in the stores of deleted spaces — none, if deleting emptied them.
                        let erasing = (Store.settings.stringArray(forKey: "spaces.erasing") ?? []).compactMap(UUID.init)
                        guard request["records"] as? Bool == true, !erasing.isEmpty else {
                            answer(out.merging(["stores": ids.map(\.uuidString)]) { a, _ in a })
                            return
                        }
                        Task { @MainActor in
                            var left: [String: [String]] = [:]
                            for id in erasing where ids.contains(id) {
                                let records = await WKWebsiteDataStore(forIdentifier: id)
                                    .dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
                                left[id.uuidString] = records.map { "\($0.displayName): \($0.dataTypes.sorted().joined(separator: ","))" }
                            }
                            answer(out.merging(["stores": ids.map(\.uuidString), "erasingRecords": left]) { a, _ in a })
                        }
                    }
                }
            }

        case "ui":
            // Open or close the app's own panels, to reproduce what a person
            // did without a person.
            if let on = request["settings"] as? Bool { browser.tuning = on }
            if let q = request["settingsquery"] as? String { browser.settingsSearchQuery = q }
            if let on = request["passwords"] as? Bool, Store.testing { browser.managing = on }
            if let on = request["welcome"] as? Bool { browser.welcoming = on }
            if let on = request["history"] as? Bool { browser.recalling = on }
            if let on = request["downloads"] as? Bool { browser.hoarding = on }
            if let on = request["bookmarks"] as? Bool { browser.bookmarking = on }
            if let on = request["hidden"] as? Bool { browser.reviewing = on }
            // Codegraff's column, and the chat filling the stage instead —
            // the two states of AgentColumn.swift, up without the doors.
            if let on = request["agent"] as? Bool {
                if on { browser.prefs.usesAgent = true }
                browser.consulting = on
            }
            if let on = request["agentfull"] as? Bool { browser.agentFull = on }
            // Simulate a link from another app without asking macOS to open
            // it in the user's default browser.
            if Store.testing, let text = request["arrive"] as? String,
               let url = Address.url(from: text), Browser.peekable(url) {
                browser.arrive(url)
            }
            if let mode = request["tabswitcher"] as? String {
                switch mode {
                case "palette": browser.openTabSwitcher(.palette)
                case "grid": browser.openTabSwitcher(.grid)
                default: browser.closeTabSwitcher()
                }
            }
            if request["agentfeedback"] as? Bool == false, Store.testing { browser.agentFeedback = nil }
            // graff put to rest now, as ten quiet minutes would (Agent.rest).
            if request["rest"] as? Bool == true { browser.agent.rest() }
            if request["reconnect"] as? Bool == true, Store.testing { browser.agent.reconnect() }
            if request["agentSignIn"] as? Bool == true, Store.testing { browser.agent.signIn() }
            if request["modelBillingSignIn"] as? Bool == true, Store.testing {
                ModelBilling.shared.signIn(show: { _ in })
            }
            if request["retryBilling"] as? Bool == true, Store.testing { browser.agent.retryBilling() }
            if request["cancelAgentSignIn"] as? Bool == true, Store.testing { browser.agent.cancelSignIn() }
            // Words for Codegraff, as ⌘↩ in the address field sends them.
            if let words = request["ask"] as? String, Store.testing { browser.ask(words) }
            if let on = request["agentenabled"] as? Bool, Store.testing { browser.prefs.usesAgent = on }
            if let on = request["browserchat"] as? Bool, Store.testing { browser.agent.browserChat.switchOn(on) }
            // One of the chats so far back on screen, by its place on the
            // Ask tab's page (0 the newest) — or none, for the page itself.
            if let which = request["chat"] as? String {
                let chats = browser.agent.chats.all
                if let n = Int(which), chats.indices.contains(n) { browser.agent.resume(chats[n]) } else { browser.agent.startOver() }
            }
            // Sync, as Settings › Sync drives it — test runs only: a code
            // entered as if pasted, a round now, a page forgotten.
            if Store.testing {
                if let code = request["syncjoin"] as? String { Task { _ = await Sync.shared.join(code) } }
                // A connected app's question, pairing or tabs, answered.
                if let said = request["connect"] as? String { Connect.shared.answer(said == "yes") }
                if let on = request["connectedApps"] as? Bool { Connect.shared.switchOn(on) }
                if request["retryConnect"] as? Bool == true { Connect.shared.retry() }
                if let name = request["revokeApp"] as? String,
                   let client = Connect.shared.clients.first(where: { $0.name == name }) {
                    Connect.shared.revoke(client.id)
                }
                // A login saved, as if signed in with: "host|user|password".
                if let spec = request["vault"] as? String {
                    let parts = spec.split(separator: "|", maxSplits: 2).map(String.init)
                    if parts.count == 3 { Vault.save(host: parts[0], user: parts[1], password: parts[2], used: Date()) }
                }
                if request["syncnow"] as? Bool == true { Sync.shared.now() }
                if request["signin"] as? Bool == true {
                    CodegraffAccount.shared.signIn(show: { browser.open($0, foreground: true) }, done: { browser.signedIn() })
                }
                if request["signincancel"] as? Bool == true { CodegraffAccount.shared.cancel() }
                if request["signout"] as? Bool == true { Task { await CodegraffAccount.shared.signOut() } }
                if let url = (request["forget"] as? String).flatMap(URL.init(string:)) {
                    browser.history.forget(Address.pretty(url).lowercased())
                }
            }
            if let look = (request["look"] as? String).flatMap(Look.init) { browser.prefs.look = look }
            if let theme = request["theme"] as? String { browser.prefs.theme = theme }
            if let on = request["pages120"] as? Bool { browser.prefs.fastPages = on }
            if let on = request["sidebar"] as? Bool { browser.prefs.sidebar = on }
            if let on = request["spaces"] as? Bool { browser.prefs.usesSpaces = on }
            if let on = request["hides"] as? Bool { browser.prefs.sideHides = on }
            if let on = request["folded"] as? Bool { browser.folded = on }
            if let on = request["peek"] as? Bool { browser.peeking = on }
            // A peek at a link (Peek.swift): its two buttons.
            if let what = request["peeklink"] as? String {
                if what == "keep" { browser.keepPeek() } else { browser.closePeek() }
            }
            // The address of the tab on screen being edited in the tab, with
            // this typed, and that edit let go of by a click elsewhere.
            if let text = request["edittab"] as? String, let tab = browser.active {
                browser.beginTabEdit(tab)
                browser.tabDraft = text
            }
            if request["finishedit"] as? Bool == true { browser.finishTabEdit() }
            if #available(macOS 15.4, *), let on = request["extensions"] as? Bool { Extensions.shared.menuOpen = on }
            answer(["ok": true])

        case "extensions", "ext-add", "ext-folder", "ext-press", "ext-remove", "ext-reload", "ext-page", "ext-popup", "ext-menu", "ext-pin", "ext-shot", "ext-answer", "ext-enable":
            guard #available(macOS 15.4, *) else {
                answer(["error": "extensions need macOS 15.4"])
                return
            }
            extensionCommand(verb, request, browser: browser, answer)

        default:
            answer(["error": "unknown command “\(verb)”", "commands": [
                "tabs", "open", "go", "close", "wait", "sleep", "tidy", "shield", "sources", "acp", "agent-context", "select", "text", "eval", "click", "type", "submit", "shot", "probe", "key", "resize", "hit", "film", "window", "pages", "picture", "place", "field", "bookmark", "import", "menu", "keyeq", "accounts", "fill", "middle", "pull", "space", "strip", "column", "fold", "consent", "site", "little", "ui",
            ]])
        }
    }

    /// Extensions, from the shell. Installing asks as it always does, except
    /// in a test run given `yes` — a real browser can't be made to skip it.
    @available(macOS 15.4, *)
    private func extensionCommand(_ verb: String, _ request: [String: Any], browser: Browser, _ answer: @escaping ([String: Any]) -> Void) {
        let extensions = Extensions.shared
        let skip = Store.testing && (request["yes"] as? Bool ?? false)
        switch verb {
        case "extensions":
            answer(["busy": extensions.busy ?? "", "extensions": extensions.installed.map { item -> [String: Any] in
                let context = extensions.contexts[item.id]
                let action = context?.action(for: extensions.activeAdapter)
                return [
                    "id": item.id, "name": item.name, "version": item.version, "enabled": item.enabled,
                    "loaded": context != nil,
                    "base": context?.baseURL.absoluteString ?? "",
                    "errors": (context?.errors ?? []).map { error in
                        let e = error as NSError
                        let under = (e.userInfo[NSUnderlyingErrorKey] as? NSError).map { " ← \($0.localizedDescription) \($0.userInfo)" } ?? ""
                        return e.localizedDescription + under + (e.userInfo.isEmpty ? "" : " \(e.userInfo.filter { $0.key != NSLocalizedDescriptionKey && $0.key != NSUnderlyingErrorKey })")
                    },
                    "reported": extensions.errors[item.id] ?? [],
                    "action": action?.label ?? "", "badge": action?.badgeText ?? "",
                    "popup": action?.presentsPopup ?? false,
                    "pinned": item.pinned ?? false, "source": item.source ?? "",
                ]
            }])
        case "ext-add":
            guard let text = request["id"] as? String else { answer(["error": "ext-add needs an id or link"]); return }
            extensions.install(from: text, confirm: !skip)
            answer(["started": true])
        case "ext-folder":
            guard let path = request["path"] as? String else { answer(["error": "ext-folder needs a path"]); return }
            extensions.installFolder(at: URL(fileURLWithPath: path), confirm: !skip)
            answer(["started": true])
        case "ext-press":
            guard let id = request["id"] as? String else { answer(["error": "ext-press needs an id"]); return }
            extensions.press(id)
            answer(["pressed": true])
        case "ext-enable":
            guard let id = request["id"] as? String else { answer(["error": "ext-enable needs an id"]); return }
            extensions.setEnabled(id, request["on"] as? Bool ?? true)
            answer(["enabled": request["on"] as? Bool ?? true])
        case "ext-answer":
            // In a test run: answer every extension's question yes or no
            // without asking, or go back to asking.
            guard Store.testing else { answer(["error": "only in a test run"]); return }
            switch request["answer"] as? String {
            case "yes": extensions.answerForTests = true
            case "no": extensions.answerForTests = false
            default: extensions.answerForTests = nil
            }
            answer(["answer": request["answer"] as? String ?? "ask", "asked": extensions.asked])
        case "ext-shot":
            // A picture of the extension's popup, while it is open.
            guard let id = request["id"] as? String, ExtensionPopup.shared.extensionID == id,
                  let web = ExtensionPopup.shared.view, let path = request["path"] as? String
            else { answer(["error": "no popup open for that extension"]); return }
            shoot(web, to: URL(fileURLWithPath: path), width: nil, answer)
        case "ext-menu":
            // The list behind the puzzle button, as a picture.
            guard let path = request["path"] as? String, let data = extensionMenuPicture()?.representation(using: .png, properties: [:]) else {
                answer(["error": "ext-menu needs a path"])
                return
            }
            do { try data.write(to: URL(fileURLWithPath: path)); answer(["saved": path]) }
            catch { answer(["error": error.localizedDescription]) }
        case "ext-pin":
            guard let id = request["id"] as? String else { answer(["error": "ext-pin needs an id"]); return }
            extensions.setPinned(id, request["on"] as? Bool ?? true)
            answer(["pinned": request["on"] as? Bool ?? true])
        case "ext-reload":
            guard let id = request["id"] as? String else { answer(["error": "ext-reload needs an id"]); return }
            extensions.reload(id)
            answer(["reloading": true])
        case "ext-remove":
            guard let id = request["id"] as? String else { answer(["error": "ext-remove needs an id"]); return }
            extensions.remove(id)
            answer(["removed": true])
        case "ext-popup":
            // JavaScript in the extension's popup, while it is open.
            guard let id = request["id"] as? String, ExtensionPopup.shared.extensionID == id,
                  let web = ExtensionPopup.shared.view
            else { answer(["error": "no popup open for that extension"]); return }
            web.evaluateJavaScript(request["js"] as? String ?? "document.title") { value, error in
                MainActor.assumeIsolated {
                    if let error { answer(["error": error.localizedDescription]); return }
                    answer(["value": Bench.plain(value)])
                }
            }
        case "ext-page":
            // One of the extension's own pages in a bench tab, where `eval`
            // runs with the extension's APIs.
            guard let id = request["id"] as? String, let context = extensions.contexts[id] else {
                answer(["error": "no such extension loaded"])
                return
            }
            let path = (request["path"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let tab = browser.benchOpen(context.baseURL.appendingPathComponent(path))
            house(tab)
            answer(describe(tab))
        default:
            answer(["error": "unknown"])
        }
    }

    /// The tab a request names, among the ones the bench opened itself. The
    /// bench is how this browser is driven while somebody is using it, and
    /// reading, clicking or sleeping in one of their tabs is not part of
    /// that: a script here is meant for tabs marked with the flask. A
    /// SEARCH_PROBE run has nobody's tabs in it, so there any tab answers,
    /// as for `tap` and `select`: a popup a bench page opened with
    /// `window.open` carries no flask and would be out of reach otherwise.
    private func find(_ request: [String: Any], in browser: Browser) -> Tab? {
        guard let ref = (request["id"] as? String)?.lowercased(), !ref.isEmpty else { return nil }
        return browser.tabs.first { (Store.testing || $0.bench) && $0.id.uuidString.lowercased().hasPrefix(ref) }
    }

    private func missing(_ request: [String: Any]) -> [String: Any] {
        ["error": "no tab “\(request["id"] as? String ?? "")” — see tabs"]
    }

    private func describe(_ tab: Tab) -> [String: Any] {
        [
            "id": Bench.short(tab),
            "chat": tab.isChat,
            "url": tab.address?.absoluteString ?? "",
            "page": tab.pageAddress?.absoluteString ?? "",
            "title": tab.title,
            "name": tab.name ?? "",
            "loading": tab.loading,
            "hollow": tab.hollow,
            "view": tab.built?.url?.absoluteString ?? "",
            "bench": tab.bench,
            "active": tab.id == browser?.activeID,
            "asleep": tab.asleep,
            "shy": tab.shy,
            "noisy": tab.noisy,
            "muted": tab.muted,
            "extensions": { if #available(macOS 15.4, *) { return tab.carriesExtensions } else { return false } }(),
            // The page's WebKit process, for measuring what it holds.
            "process": tab.built.flatMap { $0.value(forKey: "_webProcessIdentifier") as? Int } ?? 0,
        ]
    }

    static func short(_ tab: Tab) -> String {
        String(tab.id.uuidString.prefix(8)).lowercased()
    }

    /// The address field, wherever it is in the window.
    static func addressField(in view: NSView?) -> NSTextField? {
        guard let view else { return nil }
        if let field = view as? NSTextField, field.delegate is AddressField.Coordinator { return field }
        for sub in view.subviews { if let found = addressField(in: sub) { return found } }
        return nil
    }

    /// An answer the way graff writes one — headings, paragraphs whose
    /// sentences end in a source, lists, a block of code — `size` characters
    /// of it, the same every time.
    static func longAnswer(_ size: Int) -> String {
        var out = ""
        var n = 0
        while out.count < size {
            n += 1
            out += """
            ## Part \(n): what the sources say

            WebKit lays out a page in passes, and a change to one box can move every box after it — which is why a column that grows at the bottom has to be measured again each time it grows. [source](https://webkit.org/blog/\(n)/layout/)
            The fix most renderers reach for is to keep what has finished and redo only what is still changing. [notes](https://developer.apple.com/documentation/swiftui/\(n))

            - Measure first, on the same input every time, so a change can be held against the one before.
            - Keep finished blocks as they are; only the last one is still growing.
            - Hand the screen fewer, larger updates rather than one per word.

            ```swift
            let blocks = answer.split(separator: "\\n\\n")
            for block in blocks where block.hasPrefix("##") { print(block) }
            ```

            A table of what changed would sit here in a real answer, and a line or two on what is still open. See also [the thread](https://example.com/thread/\(n)) for the longer version.


            """
        }
        return String(out.prefix(size))
    }

    /// Milliseconds from `start` to the run loop's next rest — after every
    /// observer that runs before it sleeps, Core Animation's commit included.
    static func whenResting(since start: CFTimeInterval, _ then: @escaping @MainActor (Double) -> Void) {
        var observer: CFRunLoopObserver?
        observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false, CFIndex.max) { _, _ in
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
            let rested = (CACurrentMediaTime() - start) * 1000
            MainActor.assumeIsolated { then(rested) }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    /// Once the page has stopped loading, or the time is up.
    private func wait(for tab: Tab, until limit: Date, _ answer: @escaping ([String: Any]) -> Void) {
        if !tab.loading, tab.address != nil, tab.failure == nil || true {
            // A beat for the document's own scripts to settle.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self else { return }
                var out = describe(tab)
                if let failure = tab.failure { out["failure"] = failure }
                answer(out)
            }
            return
        }
        guard Date() < limit else {
            var out = describe(tab)
            out["timeout"] = true
            answer(out)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.wait(for: tab, until: limit, answer)
        }
    }

    // MARK: - the room off screen

    private var room: NSWindow?

    /// A page nobody is looking at has to be somewhere to be laid out at all.
    /// The stage takes it back the moment you pick its tab, and it comes
    /// here again when the bench next needs it.
    private func house(_ tab: Tab) {
        guard tab.bench, tab.web.window == nil else { return }
        let window = room ?? makeRoom()
        tab.web.frame = window.contentView?.bounds ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        tab.web.autoresizingMask = [.width, .height]
        window.contentView?.addSubview(tab.web)
    }

    private func makeRoom() -> NSWindow {
        // Off every screen, and never key or main: it exists so that a web
        // view has a window, and for nothing else.
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 1280, height: 800),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.collectionBehavior = [.transient, .ignoresCycle, .stationary]
        window.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
        window.hasShadow = false
        window.orderBack(nil)
        room = window
        return window
    }

    private func shoot(_ tab: Tab, to file: URL, width: Double?, _ answer: @escaping ([String: Any]) -> Void) {
        shoot(tab.web, to: file, width: width, answer)
    }

    private func shoot(_ web: WKWebView, to file: URL, width: Double?, _ answer: @escaping ([String: Any]) -> Void) {
        let shot = WKSnapshotConfiguration()
        shot.afterScreenUpdates = true
        if let width { shot.snapshotWidth = NSNumber(value: width) }
        web.takeSnapshot(with: shot) { image, error in
            MainActor.assumeIsolated {
                guard let image, let tiff = image.tiffRepresentation,
                      let rep = NSBitmapImageRep(data: tiff),
                      let png = rep.representation(using: .png, properties: [:])
                else {
                    answer(["error": error?.localizedDescription ?? "no picture"])
                    return
                }
                do {
                    try png.write(to: file)
                    answer(["path": file.path, "width": rep.pixelsWide, "height": rep.pixelsHigh])
                } catch {
                    answer(["error": error.localizedDescription])
                }
            }
        }
    }

    // MARK: - page-side helpers

    /// A JavaScript value the way JSON can carry it.
    static func plain(_ value: Any?) -> Any {
        guard let value else { return NSNull() }
        if JSONSerialization.isValidJSONObject(["v": value]) { return value }
        return String(describing: value)
    }

    /// Where an element's middle is, in the page's own points, scrolled
    /// into view first. A selector, or `text=…` for a button or link by its
    /// words.
    private static func locate(_ selector: String) -> String {
        let sel = (try? JSONSerialization.data(withJSONObject: [selector])).flatMap { String(data: $0, encoding: .utf8) }.map { String($0.dropFirst().dropLast()) } ?? "\"\""
        return """
        (function () {
          var s = \(sel), el = null;
          if (s.indexOf('text=') === 0) {
            var want = s.slice(5).trim().toLowerCase();
            el = Array.prototype.find.call(document.querySelectorAll('button, a, [role=button], input[type=submit]'), function (e) {
              return ((e.innerText || e.value || '').trim().toLowerCase()) === want;
            }) || null;
          } else {
            el = document.querySelector(s);
          }
          if (!el) return null;
          el.scrollIntoView({ block: 'center', inline: 'nearest' });
          var r = el.getBoundingClientRect();
          return [r.left + r.width / 2, r.top + r.height / 2];
        })()
        """
    }

    /// Click, type into, or submit the element a selector names. Typing goes
    /// through the field's own setter and fires the events a keystroke
    /// would, the same as the password filler, so frameworks notice.
    static func act(_ verb: String, selector: String, text: String, reportClick: Bool = false) -> String {
        let sel = (try? JSONSerialization.data(withJSONObject: [selector])).flatMap { String(data: $0, encoding: .utf8) }.map { String($0.dropFirst().dropLast()) } ?? "\"\""
        let txt = (try? JSONSerialization.data(withJSONObject: [text])).flatMap { String(data: $0, encoding: .utf8) }.map { String($0.dropFirst().dropLast()) } ?? "\"\""
        return """
        (function () {
          var el = document.querySelector(\(sel));
          if (!el) return 'nothing matches ' + \(sel);
          if (el.scrollIntoView) el.scrollIntoView({ block: 'center', inline: 'nearest' });
          var verb = '\(verb)';
          if (verb === 'click') {
            el.focus && el.focus();
            var r = \(reportClick ? "el.getBoundingClientRect()" : "null");
            el.click();
            return r ? [r.left + r.width / 2, r.top + r.height / 2] : 'ok';
          }
          if (verb === 'submit') {
            var form = el.tagName === 'FORM' ? el : el.form || el.closest('form');
            if (!form) return 'no form around ' + \(sel);
            if (form.requestSubmit) form.requestSubmit(); else form.submit();
            return 'ok';
          }
          el.focus && el.focus();
          var value = \(txt);
          if (el.isContentEditable) {
            el.textContent = value;
            el.dispatchEvent(new InputEvent('input', { bubbles: true, data: value, inputType: 'insertText' }));
            return 'ok';
          }
          var proto = el.tagName === 'TEXTAREA' ? window.HTMLTextAreaElement.prototype : window.HTMLInputElement.prototype;
          var setter = Object.getOwnPropertyDescriptor(proto, 'value');
          if (setter && setter.set) setter.set.call(el, value); else el.value = value;
          el.dispatchEvent(new Event('input', { bubbles: true }));
          el.dispatchEvent(new Event('change', { bubbles: true }));
          return 'ok';
        })();
        """
    }
}

/// Drives continuous vertical `scrollWheel` events at 120 Hz for `./bench scroll-fps`.
@MainActor
private final class ScrollBenchDriver: NSObject {
    private weak var web: PageView?
    private let steps: Int
    private let dy: Double
    private let done: ([Double], [Double], Double, String) -> Void

    private var link: CADisplayLink?
    private var timer: Timer?
    private var mode = "timer"
    private var index = 0
    private var lastTick: CFTimeInterval = 0
    private var frameTimes: [Double] = []
    private var workTimes: [Double] = []
    private var midY: Double = 0

    init(
        web: PageView,
        steps: Int,
        dy: Double,
        done: @escaping ([Double], [Double], Double, String) -> Void
    ) {
        self.web = web
        self.steps = steps
        self.dy = dy
        self.done = done
    }

    func start() {
        lastTick = CACurrentMediaTime()
        if let web, web.window?.occlusionState.contains(.visible) == true {
            mode = "displayLink"
            let dl = web.displayLink(target: self, selector: #selector(tick))
            dl.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            dl.add(to: .main, forMode: .common)
            link = dl
        } else {
            mode = "timer"
            let t = Timer(timeInterval: 1.0 / 120, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
        tick()
    }

    private func stop() {
        link?.invalidate()
        link = nil
        timer?.invalidate()
        timer = nil
    }

    @objc private func tick() {
        guard let web else {
            stop()
            done(frameTimes, workTimes, midY, mode)
            return
        }
        let now = CACurrentMediaTime()
        if index > 0 {
            frameTimes.append((now - lastTick) * 1000)
        }
        lastTick = now

        guard index < steps else {
            stop()
            done(frameTimes, workTimes, midY, mode)
            return
        }

        let delta = index < steps / 2 ? dy : -dy
        let phase: Int64 = index == 0 ? 1 : (index == steps - 1 ? 4 : 2)
        if let cg = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 2,
            wheel1: Int32(delta),
            wheel2: 0,
            wheel3: 0
        ) {
            cg.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            cg.setIntegerValueField(CGEventField(rawValue: 99)!, value: phase)
            cg.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(delta))
            cg.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: delta / 10.0)
            if let event = NSEvent(cgEvent: cg) {
                let workStart = CACurrentMediaTime()
                web.scrollWheel(with: event)
                workTimes.append((CACurrentMediaTime() - workStart) * 1000)
            }
        }
        if index == steps / 2 {
            web.evaluateJavaScript("window.scrollY") { [weak self] val, _ in
                MainActor.assumeIsolated {
                    if let y = (val as? NSNumber)?.doubleValue { self?.midY = y }
                }
            }
        }
        index += 1
    }
}
