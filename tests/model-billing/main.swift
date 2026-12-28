import Foundation

enum Store {
    static let testing = true
    static let folder = URL(fileURLWithPath: CommandLine.arguments[1])
    static let suite = "com.codegraff.search.test." + folder.lastPathComponent
    static let settings = UserDefaults(suiteName: suite)!
    static func file(_ name: String) -> URL { folder.appendingPathComponent(name) }
}
enum Updater { static let version = "test" }
enum AgentTools {
    static let shared = AgentToolsStub()
    struct AgentToolsStub { var browser: Browser? { nil } }
    final class Browser {
        var prefs: Browser { self }
        var loadedAgents: [Browser] { [self] }
        var browserChat: Browser { self }
        var usesAgent = false, agentLoaded = false
        func switchOn(_ on: Bool) {}
    }
}
struct Sync {
    static let shared = Sync()
    func nudge(after: Int) {}
    func switchOff() {}
}

@main @MainActor
struct BillingChecks {
    static func exists(_ file: String) -> Bool { FileManager.default.fileExists(atPath: Store.file(file).path) }

    static func wait(_ ready: () -> Bool) async throws {
        for _ in 0..<300 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        fatalError("Timed out")
    }

    static func signIn(_ choice: String) throws {
        try choice.write(to: Store.file("choice"), atomically: true, encoding: .utf8)
        ModelBilling.shared.signIn(show: { _ in })
    }

    static func checkBlocked() throws {
        let model = ModelBilling.shared
        var env = ["CODEGRAFF_API_KEY": "cg_sk_personal"]
        do {
            try model.apply(to: &env, model: "codegraff/demo")
            fatalError("Unavailable billing silently fell back")
        } catch is CodegraffAccount.Trouble {}
        try model.apply(to: &env, model: "codex/demo")
        precondition(env["CODEGRAFF_API_KEY"] == "unavailable" && env["GRAFF_JEV_AUTO"] == "0")
    }

    static func main() async throws {
        defer { Store.settings.synchronize() }
        let file = Store.file("model-billing.json")
        let legacy = Store.file("legacy-codegraff-login.json")
        switch CommandLine.arguments[2] {
        case "legacy":
            Store.settings.set("member@example.invalid", forKey: "codegraff.email")
            try CodegraffAccount.save(["api_key": "cg_sk_org"], to: legacy)
            let billing = ModelBilling.shared
            await billing.checkDefault()
            precondition(billing.payer == "Funded Group")
            CodegraffAccount.shared.refresh()
            try await Task.sleep(for: .milliseconds(200))
            precondition(CodegraffAccount.key() == nil)
            try CodegraffAccount.save(["api_key": "cg_sk_identity"], to: legacy)
            CodegraffAccount.shared.refresh()
            try await wait { CodegraffAccount.key() == "cg_sk_identity" }
            precondition(billing.payer == "Personal")
            print("PASS Only verified personal credentials migrate to browser identity")
        case "activate":
            let billing = ModelBilling.shared
            try signIn("org")
            try await wait { billing.phase == .ready }
            var old = billing.hold("cg_sk_org")
            precondition(old != nil)
            try signIn("personal")
            try await wait { billing.phase == .ready }
            precondition(billing.payer == "Personal" && !exists("revoked-org"))
            old = nil
            try await wait { exists("revoked-org") }
            try signIn("slow")
            try await wait { exists("seen-slow") }
            billing.cancel()
            try await wait { exists("revoked-slow") }
            precondition(billing.phase == .ready && billing.payer == "Personal")
            try signIn("bad")
            try await wait { exists("revoked-bad") }
            try checkBlocked()
            precondition(CodegraffAccount.key() == "cg_sk_identity" && !exists("revoked-identity"))
            print("PASS Old keys survive active turns, unclaimed keys are revoked, failed approval blocks personal fallback")
        case "reload":
            try checkBlocked()
            try signIn("org")
            try await wait { ModelBilling.shared.phase == .ready }
            try await wait { exists("revoked-personal") }
            try FileManager.default.removeItem(at: file)
            try checkBlocked()
            print("PASS A rejected selection remains blocked after launch, explicit reauthorization recovers")
        case "lost":
            try checkBlocked()
            Store.settings.removePersistentDomain(forName: Store.suite)
            print("PASS Lost model login never loads a saved personal credential")
        default: fatalError()
        }
    }
}
