import AppKit
import SwiftUI
import WebKit

// Browser identity and model billing share a device flow. Only the
// personal label supplies credentials for sync and browser chat.

@MainActor
final class CodegraffAccount: ObservableObject {
    static let shared = CodegraffAccount()

    enum Phase: Equatable {
        case signedOut
        /// Waiting for the code to be approved on codegraff.com.
        case waiting(code: String, page: URL)
        case signedIn
        case failed(String)
    }

    @Published private(set) var phase: Phase = .signedOut
    /// Who, as codegraff.com knows them.
    @Published private(set) var email: String?

    private var polling: Task<Void, Never>?
    private var migrating: Task<Void, Never>?

    /// The gateway, or SEARCH_LOGIN_URL for a test run.
    static let base = URL(string: (Store.testing ? ProcessInfo.processInfo.environment["SEARCH_LOGIN_URL"] : nil)
        ?? "https://gateway.codegraff.com")!

    nonisolated static var file: URL { Store.file("codegraff-login.json") }

    private init() {
        email = Store.settings.string(forKey: "codegraff.email")
        phase = CodegraffAccount.key() == nil ? .signedOut : .signedIn
    }

    nonisolated static func key() -> String? {
        guard let data = try? Data(contentsOf: file),
              let saved = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let key = saved["api_key"] as? String, !key.isEmpty else { return nil }
        return key
    }

    /// A CLI login can now belong to an organization. Verify the owner
    /// before carrying an existing personal login across to this profile.
    nonisolated static func legacyKey() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let file = Store.testing ? Store.file("legacy-codegraff-login.json") : home.appendingPathComponent(".simple-harness-codegraff.json")
        if !Store.testing, let key = ProcessInfo.processInfo.environment["CODEGRAFF_API_KEY"], !key.isEmpty { return key }
        if let data = try? Data(contentsOf: file),
           let saved = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let key = saved["api_key"] as? String, !key.isEmpty {
            return key
        }
        guard !Store.testing else { return nil }
        if let data = try? Data(contentsOf: home.appendingPathComponent("forge/.credentials.json")),
           let saved = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]],
           let entry = saved.first(where: { $0["id"] as? String == "codegraff" }),
           let key = (entry["auth_details"] as? [String: Any])?["api_key"] as? String, !key.isEmpty {
            return key
        }
        return nil
    }

    func refresh() {
        if case .waiting = phase { return }
        if Self.key() != nil {
            phase = .signedIn
            if email == nil { Task { await fetchEmail() } }
            return
        }
        phase = .signedOut
        guard migrating == nil, !Store.settings.bool(forKey: "codegraff.independent"),
              email != nil || Store.settings.bool(forKey: "sync.on"),
              let candidate = Self.legacyKey() else { return }
        migrating = Task {
            defer { migrating = nil }
            guard let owner = try? await Self.summary(candidate), !Task.isCancelled,
                  owner.organization == nil, email == nil || email == owner.email,
                  candidate == Self.legacyKey(), Self.key() == nil,
                  (try? Self.save(["api_key": candidate], to: Self.file)) != nil else { return }
            remember(owner.email)
            phase = .signedIn
            ModelBilling.shared.refreshDefault()
            Sync.shared.nudge(after: 1)
        }
    }

    func signIn(show: @escaping (URL) -> Void, done: (() -> Void)? = nil) {
        cancel()
        polling = Task {
            do {
                let label = "browse on \(Host.current().localizedName ?? "a Mac")"
                let login = try await Self.authorize(label: label) { code, page in
                    phase = .waiting(code: code, page: page)
                    show(page)
                }
                try Task.checkCancellation()
                try Self.save(["api_key": login.key], to: Self.file)
                remember(login.email)
                phase = .signedIn
                ModelBilling.shared.refreshDefault()
                done?()
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed((error as? Trouble)?.why ?? "Couldn’t reach CodeGraff.")
            }
        }
    }

    static func authorize(label: String, show: (String, URL) -> Void) async throws -> (key: String, email: String?) {
        try Task.checkCancellation()
        let start = try await post("/v1/device/start", ["device_label": label])
        try Task.checkCancellation()
        guard let device = start["device_code"] as? String,
              let code = start["user_code"] as? String,
              let page = (start["verification_uri_complete"] as? String ?? start["verification_uri"] as? String).flatMap(URL.init(string:)),
              Store.testing || (page.scheme == "https" && page.host == "codegraff.com")
        else { throw Trouble("CodeGraff didn't hand out a code. Try again") }
        let every = max(1, start["interval"] as? Int ?? 2)
        let until = Date().addingTimeInterval(TimeInterval(start["expires_in"] as? Int ?? 600))
        show(code, page)
        while Date() < until {
            try await Task.sleep(for: .seconds(every))
            // A dropped connection is only a missed turn.
            guard let answer = try? await post("/v1/device/poll", ["device_code": device]) else { continue }
            switch answer["status"] as? String {
            case "ok":
                guard let key = answer["api_key"] as? String, key.hasPrefix("cg_sk_"),
                      (answer["device_label"] as? String ?? label) == label else { throw Trouble("CodeGraff's answer had no key in it") }
                return (key, answer["email"] as? String)
            case "denied": throw Trouble("The sign-in was turned down on codegraff.com")
            case "expired", "not_found", "consumed": throw Trouble("That code ran out — sign in again")
            default: continue
            }
        }
        throw Trouble("That code ran out — sign in again")
    }

    /// Where it stands, for ./bench probe on a test run.
    var probe: [String: Any] {
        switch phase {
        case .signedOut: return ["phase": "signed out"]
        case .waiting(let code, let page): return ["phase": "waiting", "code": code, "page": page.absoluteString]
        case .signedIn: return ["phase": "signed in", "email": email ?? ""]
        case .failed(let why): return ["phase": "failed: " + why]
        }
    }

    func cancel() {
        migrating?.cancel()
        polling?.cancel()
        polling = nil
        phase = CodegraffAccount.key() == nil ? .signedOut : .signedIn
    }

    func signOut() async {
        let key = CodegraffAccount.key()
        cancel()
        if let browser = AgentTools.shared.browser {
            for session in browser.loadedAgents { session.browserChat.switchOn(false) }
            if !ModelBilling.shared.hasSelection { browser.prefs.usesAgent = false }
        }
        Sync.shared.switchOff()
        try? FileManager.default.removeItem(at: CodegraffAccount.file)
        remember(nil)
        phase = .signedOut
        ModelBilling.shared.refreshDefault()
        if let key {
            _ = try? await Self.post("/v1/keys/revoke", [:], key: key)
        }
    }

    // MARK: - the wire

    struct Trouble: LocalizedError {
        var errorDescription: String? { why }
        let why: String
        init(_ why: String) { self.why = why }
    }

    private func fetchEmail() async {
        guard let key = CodegraffAccount.key(),
              let me = try? await Self.request("GET", "/v1/me", nil, key: key), key == Self.key()
        else { return }
        remember(me["email"] as? String)
    }

    private func remember(_ email: String?) {
        self.email = email
        Store.settings.set(email, forKey: "codegraff.email")
        Store.settings.set(true, forKey: "codegraff.independent")
    }

    static func summary(_ key: String) async throws -> (email: String, organization: String?) {
        let json = try await request("GET", "/v1/usage/summary", nil, key: key)
        guard let email = json["email"] as? String, !email.isEmpty, json["credits_micro_usd"] is NSNumber else {
            throw Trouble("Couldn’t check this billing account. Verify your access and sign in again.")
        }
        if json["organization_name"] != nil {
            guard let name = json["organization_name"] as? String, !name.isEmpty else {
                throw Trouble("Couldn’t verify the organization. Sign in again.")
            }
            return (email, name)
        }
        return (email, nil)
    }

    static func post(_ path: String, _ body: [String: Any], key: String? = nil) async throws -> [String: Any] {
        try await request("POST", path, body, key: key)
    }

    private static func request(_ method: String, _ path: String, _ body: [String: Any]?, key: String?) async throws -> [String: Any] {
        guard let url = URL(string: path, relativeTo: CodegraffAccount.base) else { throw Trouble("bad address") }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = method
        request.setValue("browse/\(Updater.version)", forHTTPHeaderField: "User-Agent")
        if let key { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode,
              (200..<300).contains(status) || (path == "/v1/device/poll" && [404, 410].contains(status))
        else { throw Trouble("CodeGraff couldn’t verify your access. Sign in again.") }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    /// Written the way graff writes it: whole or not at all, and readable by
    /// this user only, from the moment it exists.
    static func save(_ contents: [String: String], to file: URL) throws {
        let data = try JSONSerialization.data(withJSONObject: contents)
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let temporary = folder.appendingPathComponent(".browse-login-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw Trouble("Couldn't save the sign-in")
        }
        _ = try FileManager.default.replaceItemAt(file, withItemAt: temporary, options: .usingNewMetadataOnly)
    }
}

/// The approval page, inside whatever asks for it — the welcome, say, where
/// a tab behind it wouldn't be seen. It keeps the browser's own sign-ins, so
/// someone already signed in to codegraff.com here only has to press
/// Approve.
struct ApprovalPage: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = Store.websites
        config.applicationNameForUserAgent = Web.userAgentName
        let web = WKWebView(frame: .zero, configuration: config)
        web.load(URLRequest(url: url))
        return web
    }

    func updateNSView(_ web: WKWebView, context: Context) {
        if web.url == nil { web.load(URLRequest(url: url)) }
    }
}

/// The account, as a card: who, or a way in. For Settings and the welcome.
struct AccountCard: View {
    @ObservedObject var browser: Browser
    @ObservedObject private var account = CodegraffAccount.shared
    /// In place (the welcome) or in a tab (Settings, the column).
    var inline = false
    @State private var showing: URL?
    @State private var sure = false

    var body: some View {
        Card {
            switch account.phase {
            case .signedIn:
                Line("Signed in to CodeGraff", account.email ?? "Your personal account for Browse and sync") {
                    if sure {
                        HStack(spacing: 6) {
                            Pill("Cancel") { sure = false }
                            Pill("Sign out", filled: true) {
                                sure = false
                                Task { await account.signOut() }
                            }
                        }
                    } else {
                        Pill("Sign out…") { sure = true }
                    }
                }
                if sure {
                    Text("Turns off sync and browser chat. Graff stays on if you chose a separate billing account. A shared terminal login also signs out.")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.muted)
                        .padding(.bottom, 10)
                }
            case .waiting(let code, let page):
                Line("Approve on codegraff.com", "Check the code there is \(code), then approve. This finishes on its own") {
                    HStack(spacing: 6) {
                        Ring(size: 12)
                        Pill("Cancel") { account.cancel(); showing = nil }
                    }
                }
                if inline, let url = showing ?? Optional(page) {
                    ApprovalPage(url: url)
                        .frame(height: 300)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1))
                        .padding(.bottom, 12)
                }
            case .signedOut, .failed:
                Line(inline ? "Your CodeGraff account" : "Sign in with CodeGraff", failure ?? (inline
                    ? "A code, and one click on codegraff.com to approve it"
                    : "Your personal account for sync and browser chat. Choose an organization under Model billing.")) {
                    Pill("Sign in", filled: true) { begin() }
                }
            }
        }
        .onAppear { account.refresh() }
    }

    private var failure: String? {
        if case .failed(let why) = account.phase { return why }
        return nil
    }

    private func begin() {
        account.signIn(show: { url in
            if inline {
                showing = url
            } else {
                browser.tuning = false
                browser.open(url, foreground: true)
            }
        }, done: {
            showing = nil
            browser.signedIn()
        })
    }
}
