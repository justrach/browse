import Foundation
import Security

/// Only existing installations participate. Each product can finish even
/// when the other is missing or its release service is unavailable.
enum CodeGraffUpdate {
    enum Result: Equatable {
        case current, updated, absent, managed, failed

        var detail: String {
            switch self {
            case .current: return "up to date"
            case .updated: return "updated"
            case .absent: return "not installed"
            case .managed: return "managed separately"
            case .failed: return "update failed"
            }
        }
    }

    struct Report {
        let cli: Result
        let app: Result
        var succeeded: Bool { cli != .failed && app != .failed }
        var changed: Bool { cli == .updated || app == .updated }
        var detail: String { "graff command \(cli.detail) · Mac app \(app.detail)" }
    }

    static func permitted(_ environment: [String: String]) -> Bool {
        !["HARNESS_OFFLINE", "DO_NOT_TRACK"].contains {
            ["1", "yes", "true"].contains(environment[$0]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "")
        }
    }

    static func run(custom: String, app: URL?, resolve: () async -> URL?) async -> Report {
        let environment = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser
        let cli: Result
        if !custom.isEmpty || environment["GRAFF_NO_UPDATE_CHECK"] != nil
            || !(environment["GRAFF_EXECUTABLE"] ?? "").isEmpty
            || ["0", "false", "off", "no"].contains(environment["HARNESS_GRAFF_AUTO_UPDATE"]?.lowercased() ?? "") {
            cli = .managed
        } else if let target = await resolve() {
            let allowed = [".local/bin/graff", "bin/graff"].map { home.appendingPathComponent($0).path }
            cli = allowed.contains(target.path)
                ? await updateCLI(at: target, stage: GraffRelease.stageIfNewer) : .managed
        } else {
            cli = .absent
        }
        let desktop = Task.isCancelled ? Result.managed : updateApp(app, home: home)
        return Report(cli: cli, app: desktop)
    }

    // The general installer can rewrite every copy on PATH and shell startup
    // files. Limit replacement to the user's standalone install.
    static func updateCLI(at target: URL, stage: ([Int], URL) async throws -> URL?) async -> Result {
        let fm = FileManager.default
        guard fm.fileExists(atPath: target.path) else { return .absent }
        guard let original = standalone(target) else { return .managed }
        let version = Agent.version(of: target)
        guard !version.isEmpty else { return .managed }
        do {
            let scratch = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                     appropriateFor: target, create: true)
            defer { try? fm.removeItem(at: scratch) }
            guard let fresh = try await stage(version, scratch) else { return .current }
            try Task.checkCancellation()
            // Another installer might have changed the file while we downloaded.
            guard standalone(target) == original else { return .failed }
            guard rename(fresh.path, target.path) == 0 else { return .failed }
            return .updated
        } catch {
            return .failed
        }
    }

    /// Some older standalone releases are ad hoc signed. A downloaded
    /// replacement always needs the CodeGraff Developer ID.
    private static func standalone(_ url: URL) -> UInt64? {
        let fm = FileManager.default
        guard url.resolvingSymlinksInPath().path == url.standardizedFileURL.path,
              let info = try? fm.attributesOfItem(atPath: url.path),
              info[.type] as? FileAttributeType == .typeRegular,
              info[.ownerAccountID] as? UInt32 == getuid(),
              info[.referenceCount] as? Int == 1, fm.isExecutableFile(atPath: url.path)
        else { return nil }
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString("identifier \"graff\"" as CFString, [], &requirement) == errSecSuccess,
              let requirement, SecStaticCodeCheckValidity(code, [], requirement) == errSecSuccess else { return nil }
        return info[.systemFileNumber] as? UInt64
    }

    static func updateApp(_ app: URL?, home: URL) -> Result {
        guard let app else { return .absent }
        let locations = [URL(fileURLWithPath: "/Applications/CodeGraff.app"), home.appendingPathComponent("Applications/CodeGraff.app")]
        guard locations.contains(where: { $0.path == app.resolvingSymlinksInPath().path }) else { return .managed }
        let command = app.appendingPathComponent("Contents/MacOS/harness")
        guard let before = version(of: app), Updater.isCodeGraffCLI(command, identifier: "harness") else { return .managed }

        // CodeGraff owns the bundle swap. A running copy stays open.
        let process = Process()
        process.executableURL = command
        process.arguments = ["update"]
        process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                               "TMPDIR": FileManager.default.temporaryDirectory.path]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let exit = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exit.signal() }
        do { try process.run() } catch { return .failed }
        guard exit.wait(timeout: .now() + 600) == .success else {
            if process.isRunning { process.terminate() }
            return .failed
        }
        guard process.terminationStatus == 0, let after = version(of: app),
              Updater.isCodeGraffCLI(command, identifier: "harness") else { return .failed }
        return before == after ? .current : .updated
    }

    private static func version(of app: URL) -> String? {
        guard let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              info["CFBundleIdentifier"] as? String == NanoAttention.bundleID else { return nil }
        return info["CFBundleShortVersionString"] as? String
    }
}
