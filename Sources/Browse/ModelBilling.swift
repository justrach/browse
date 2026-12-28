import SwiftUI

/// Only model calls receive the selected credential.
/// Browser sync and the web chat relay continue to use the personal account.
@MainActor
final class ModelBilling: ObservableObject {
    static let shared = ModelBilling()
    private static let file = Store.file("model-billing.json")
    private static let state = "agent.billing.state"

    enum Phase: Equatable {
        case idle, starting, waiting(code: String, page: URL), ready, failed(String)
    }

    @Published private(set) var revision = 0
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var payer = "Personal"
    @Published private(set) var email: String?
    private var polling: Task<Void, Never>?
    private var previous: Phase = .idle

    /// A key that has been switched out may still be needed by a running
    /// turn. Each model request holds a lease until it finishes.
    final class Lease {
        fileprivate let key: String
        fileprivate var retiring = false
        fileprivate init(_ key: String) { self.key = key }
        deinit {
            if retiring { ModelBilling.revoke(key) }
        }
    }

    private var lease: Lease?

    func hold(_ key: String?) -> Lease? {
        guard let key, lease?.key == key else { return nil }
        return lease
    }

    private nonisolated static func revoke(_ key: String) {
        Task { _ = try? await CodegraffAccount.post("/v1/keys/revoke", [:], key: key) }
    }

    private init() {
        let stored = Self.read()
        lease = stored?["api_key"].map(Lease.init)
        payer = stored?["organization_name"] ?? "Personal"
        email = stored?["email"]
        switch Store.settings.string(forKey: Self.state) {
        case "blocked": phase = .failed("Choose a billing account before using CodeGraff again.")
        case "selected" where stored == nil:
            phase = .failed("The saved billing account is unavailable. Sign in again.")
        default:
            if stored != nil { phase = .ready }
            else if FileManager.default.fileExists(atPath: Self.file.path) {
                phase = .failed("Couldn’t read your billing account. Sign in again.")
            }
        }
        if !hasSelection { payer = defaultLabel }
    }

    private var defaultLabel: String {
        CodegraffAccount.key() == nil && CodegraffAccount.legacyKey() != nil ? "Graff sign-in" : "Personal"
    }

    func refreshDefault() {
        guard !hasSelection else { return }
        payer = defaultLabel
        revision += 1
    }

    /// A CLI login may already bill an organization even when sync is off.
    func checkDefault() async {
        guard !hasSelection, CodegraffAccount.key() == nil, let key = CodegraffAccount.legacyKey() else { return }
        payer = "Graff sign-in"
        guard let summary = try? await CodegraffAccount.summary(key), !Task.isCancelled,
              !hasSelection, CodegraffAccount.key() == nil, CodegraffAccount.legacyKey() == key else { return }
        payer = summary.organization ?? "Personal"
    }

    private static func read() -> [String: String]? {
        guard let data = try? Data(contentsOf: file),
              let fields = try? JSONDecoder().decode([String: String].self, from: data),
              fields["api_key"]?.hasPrefix("cg_sk_") == true else { return nil }
        return fields
    }

    var hasSelection: Bool { phase != .idle }

    func key() throws -> String? {
        if !hasSelection { return CodegraffAccount.key() }
        guard phase == .ready, let key = Self.read()?["api_key"], lease?.key == key else {
            throw CodegraffAccount.Trouble("Choose a payer in Settings › Agent › Model billing, then retry this message.")
        }
        return key
    }

    func apply(to environment: inout [String: String], model: String = "") throws {
        do {
            guard let selected = try key() else { return }
            environment["CODEGRAFF_API_KEY"] = selected
        } catch {
            // Occupy the key slot so graff cannot fall back to the CLI's
            // personal login when a different provider is selected.
            environment["CODEGRAFF_API_KEY"] = "unavailable"
            let route = model.split(separator: "/", maxSplits: 1)
            guard route.count == 2, route[0].lowercased() != "codegraff" else { throw error }
        }
        // Both helpers can consult the separate terminal login.
        environment["GRAFF_HOSTED_COMPACT"] = "0"
        environment["GRAFF_JEV_AUTO"] = "0"
    }

    func signIn(show: @escaping (URL) -> Void, done: (() -> Void)? = nil) {
        cancel()
        previous = phase
        // A failed choice, a missing file, or quitting mid-approval must
        // never silently leave Personal paying for the next request.
        Store.settings.set("blocked", forKey: Self.state)
        phase = .starting
        revision += 1
        polling = Task {
            var unclaimed: String?
            defer {
                if let unclaimed, lease?.key != unclaimed { Self.revoke(unclaimed) }
            }
            do {
                let login = try await CodegraffAccount.authorize(label: "browse-agent") { code, page in
                    phase = .waiting(code: code, page: page)
                    show(page)
                }
                unclaimed = login.key
                try Task.checkCancellation()
                let summary = try await CodegraffAccount.summary(login.key)
                try Task.checkCancellation()
                var fields = ["api_key": login.key, "email": login.email ?? summary.email]
                fields["organization_name"] = summary.organization
                try CodegraffAccount.save(fields, to: Self.file)
                if lease?.key != login.key {
                    lease?.retiring = true
                    lease = Lease(login.key)
                }
                unclaimed = nil
                payer = summary.organization ?? "Personal"
                email = fields["email"]
                Store.settings.set("selected", forKey: Self.state)
                phase = .ready
                polling = nil
                revision += 1
                done?()
            } catch {
                guard !Task.isCancelled else { return }
                phase = .failed((error as? CodegraffAccount.Trouble)?.why ?? "Couldn’t verify model billing. Sign in again.")
                polling = nil
                revision += 1
            }
        }
    }

    func cancel() {
        guard let polling else { return }
        polling.cancel()
        self.polling = nil
        phase = previous
        if phase == .idle {
            Store.settings.removeObject(forKey: Self.state)
            payer = defaultLabel
        }
        if phase == .ready { Store.settings.set("selected", forKey: Self.state) }
        revision += 1
    }

    func signOut() {
        cancel()
        let oldKey = lease?.key
        lease = nil
        Store.settings.set("blocked", forKey: Self.state)
        try? FileManager.default.removeItem(at: Self.file)
        email = nil
        phase = .failed("Signed out of model billing. Choose an account before using CodeGraff again.")
        revision += 1
        if let oldKey { Self.revoke(oldKey) }
    }

    var probe: [String: Any] {
        let state: String
        switch phase {
        case .idle: state = "idle"
        case .starting: state = "starting"
        case .waiting: state = "waiting"
        case .ready: state = "ready"
        case .failed: state = "failed"
        }
        return ["phase": state, "payer": payer, "revision": revision, "email": email ?? ""]
    }
}

struct ModelBillingCard: View {
    @ObservedObject var browser: Browser
    var inline = false
    @ObservedObject private var billing = ModelBilling.shared
    @State private var confirming = false

    var body: some View {
        Card {
            switch billing.phase {
            case .starting:
                Line("Opening model billing…") { cancel }
            case .waiting(let code, let page):
                Line("Approve code \(code)", "Use your invited email. Select Personal or an eligible organization on codegraff.com.") {
                    cancel
                }
                if inline {
                    ApprovalPage(url: page)
                        .id(page)
                        .frame(height: 420)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .padding(.horizontal, 10)
                        .padding(.bottom, 10)
                }
            case .failed(let reason):
                Line("Model billing paused", reason) {
                    Pill("Choose account…", filled: true) { begin() }
                }
            case .idle, .ready:
                Line("Model billing · \(billing.payer)", detail) {
                    HStack(spacing: 6) {
                        if confirming {
                            Pill("Cancel") { confirming = false }
                            Pill("Sign out", filled: true) {
                                confirming = false
                                billing.signOut()
                            }
                        } else {
                            if billing.hasSelection { Pill("Sign out…") { confirming = true } }
                            Pill(billing.hasSelection ? "Switch…" : "Choose account…") { begin() }
                        }
                    }
                }
            }
        }
        .task(id: billing.revision) { await billing.checkDefault() }
    }

    private var detail: String {
        if confirming { return "Revoke this model sign-in and pause CodeGraff requests. Browser sync stays signed in." }
        if let email = billing.email {
            return "CodeGraff models for \(email). Switch for your next message. Other subscriptions and sync stay separate."
        }
        return "Use your invited email to choose an organization for CodeGraff models. Other subscriptions and sync stay separate."
    }

    private var cancel: some View {
        HStack(spacing: 6) {
            Ring(size: 12)
            Pill("Cancel") { billing.cancel() }
        }
    }

    private func begin() {
        billing.signIn(show: { url in
            if !inline {
                browser.tuning = false
                browser.open(url, foreground: true)
            }
        }, done: {
            browser.announce("Model billing · \(billing.payer)")
        })
    }
}
