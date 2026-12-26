import Foundation

private let home = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
private let files = FileManager.default

enum NanoAttention { static let bundleID = "fixture.codegraff.app" }

enum Updater {
    static func isCodeGraffCLI(_ command: URL, identifier: String) -> Bool {
        precondition(identifier == "harness" && command.path.hasPrefix(home.path + "/"))
        return files.isExecutableFile(atPath: command.path)
    }
}

enum Agent {
    static func version(of url: URL) -> [Int] {
        precondition(url.path.hasPrefix(home.path + "/"))
        let worker = Process()
        worker.executableURL = url
        worker.arguments = ["--version"]
        let pipe = Pipe()
        worker.standardOutput = pipe
        try! worker.run()
        worker.waitUntilExit()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return text.split(whereSeparator: \.isWhitespace).last!.split(separator: ".").compactMap { Int($0) }
    }
}

enum GraffRelease {
    static func stageIfNewer(than: [Int], in: URL) async throws -> URL? {
        preconditionFailure("The test must never request a real release")
    }
}

@main struct Check {
    typealias Update = CodeGraffUpdate

    static func main() async throws {
        precondition(Update.permitted([:]))
        precondition(!Update.permitted(["HARNESS_OFFLINE": "1"]))
        precondition(!Update.permitted(["DO_NOT_TRACK": " true "]))
        try await cli()
        try app()
    }

    static func cli() async throws {
        let bin = home.appendingPathComponent(".local/bin")
        try files.createDirectory(at: bin, withIntermediateDirectories: true)
        let target = bin.appendingPathComponent("graff")
        let original = home.appendingPathComponent("graff-1")
        let fresh = home.appendingPathComponent("graff-2")
        func skipped(_ expected: Update.Result) async {
            let result = await Update.updateCLI(at: target) { _, _ in preconditionFailure() }
            precondition(result == expected)
        }
        await skipped(.absent)
        try files.createSymbolicLink(at: target, withDestinationURL: original)
        await skipped(.managed)
        try files.removeItem(at: target)
        try files.linkItem(at: original, to: target)
        await skipped(.managed)
        try files.removeItem(at: target)
        try files.copyItem(at: original, to: target)
        let custom = await Update.run(custom: target.path, app: nil) { preconditionFailure() }
        precondition(custom.cli == .managed && custom.app == .absent)
        let managed = await Update.run(custom: "", app: nil) { URL(fileURLWithPath: "/opt/homebrew/bin/graff") }
        precondition(managed.cli == .managed)
        print("PASS absent, linked and custom commands are left alone")

        let current = await Update.updateCLI(at: target) { version, _ in
            precondition(version == [1, 2, 3, 4])
            return nil
        }
        precondition(current == .current)
        let failure = await Update.updateCLI(at: target) { _, _ in throw URLError(.notConnectedToInternet) }
        precondition(failure == .failed && files.contentsEqual(atPath: target.path, andPath: original.path))
        print("PASS unchanged release and failed download preserve the installed command")

        func stage(_ dir: URL) throws -> URL {
            let file = dir.appendingPathComponent("graff")
            try files.copyItem(at: fresh, to: file)
            return file
        }
        let raced = await Update.updateCLI(at: target) { _, dir in
            let replacement = bin.appendingPathComponent("another-install")
            try files.copyItem(at: original, to: replacement)
            precondition(rename(replacement.path, target.path) == 0)
            return try stage(dir)
        }
        precondition(raced == .failed && Agent.version(of: target) == [1, 2, 3, 4])
        print("PASS a concurrent install is not overwritten")

        let previous = try FileHandle(forReadingFrom: target)
        defer { try? previous.close() }
        let installed = await Update.updateCLI(at: target) { _, dir in try stage(dir) }
        precondition(installed == .updated && Agent.version(of: target) == [2, 2, 3, 4])
        let oldBytes = try Data(contentsOf: original)
        precondition(previous.readDataToEndOfFile() == oldBytes)
        print("PASS atomic replacement leaves the previous file open for existing readers")
    }

    static func app() throws {
        let bundle = home.appendingPathComponent("Applications/CodeGraff.app")
        let contents = bundle.appendingPathComponent("Contents")
        let harness = contents.appendingPathComponent("MacOS/harness")
        let info = contents.appendingPathComponent("Info.plist")
        let log = home.appendingPathComponent("invoked")
        try files.createDirectory(at: harness.deletingLastPathComponent(), withIntermediateDirectories: true)
        func version(_ value: String) throws -> Data {
            try PropertyListSerialization.data(fromPropertyList: [
                "CFBundleIdentifier": NanoAttention.bundleID, "CFBundleShortVersionString": value
            ], format: .xml, options: 0)
        }
        func run(_ script: String) throws -> Update.Result {
            let source = """
            #!/bin/sh
            set -eu
            test "$#" = 1 && test "$1" = update || exit 2
            test -z "${BROWSE_TEST_PRIVATE:-}" && test -n "$TMPDIR" || exit 3
            test "$0" = "$HOME/Applications/CodeGraff.app/Contents/MacOS/harness" || exit 4
            touch "$HOME/invoked"
            \(script)
            """
            try source.write(to: harness, atomically: true, encoding: .utf8)
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: harness.path)
            return Update.updateApp(bundle, home: home)
        }
        precondition(Update.updateApp(nil, home: home) == .absent)
        precondition(Update.updateApp(home.appendingPathComponent("Other.app"), home: home) == .managed)
        try version("1").write(to: info)
        precondition(Update.updateApp(bundle, home: home) == .managed)
        let same = try run("exit 0")
        precondition(same == .current && files.fileExists(atPath: log.path))
        let failed = try run("exit 7")
        precondition(failed == .failed)
        try version("2").write(to: home.appendingPathComponent("next.plist"))
        let updated = try run(#"cp "$HOME/next.plist" "$HOME/Applications/CodeGraff.app/Contents/Info.plist""#)
        precondition(updated == .updated)
        let unverified = try run(#"chmod 600 "$0""#)
        precondition(unverified == .failed)
        print("PASS only a recognized desktop app runs update, with a clean environment and post-update validation")
    }
}
