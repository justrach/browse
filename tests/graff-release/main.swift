import CryptoKit
import Foundation

private func run(_ program: URL, _ arguments: [String]) throws -> Data {
    let tool = Process()
    tool.executableURL = program
    tool.arguments = arguments
    let output = Pipe()
    tool.standardOutput = output
    tool.standardError = FileHandle.nullDevice
    try tool.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    tool.waitUntilExit()
    guard tool.terminationStatus == 0 else { throw GraffRelease.Refused.archive }
    return data
}

// Standalone equivalents of the app's signature check and version probe.
enum Updater {
    static func isCodeGraffCLI(_ url: URL, identifier: String) -> Bool {
        precondition(identifier == "graff")
        let requirement = #"anchor apple generic and identifier "graff" and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = "WWP9DLJ27P""#
        return (try? run(URL(fileURLWithPath: "/usr/bin/codesign"), ["--verify", "--strict", "-R=" + requirement, url.path])) != nil
    }
}

enum Agent {
    static func newer(_ one: [Int], than other: [Int]) -> Bool {
        let count = max(one.count, other.count)
        func padded(_ parts: [Int]) -> [Int] { parts + Array(repeating: 0, count: count - parts.count) }
        return padded(other).lexicographicallyPrecedes(padded(one))
    }
    static func version(of url: URL) -> [Int] {
        precondition(Updater.isCodeGraffCLI(url, identifier: "graff"), "Never run an unverified candidate")
        let data = try! run(url, ["--version"])
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: " ").last!.split(separator: ".").compactMap { Int($0) }
    }
}

@main struct Check {
    static func main() async throws {
        let files = FileManager.default
        let folder = files.temporaryDirectory.appendingPathComponent("graff release " + UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: folder) }
        let name = GraffRelease.package + ".tar.gz"
        let tag = "v1.2.3.4"
        var archive = Data()
        var sums = ""
        var paths: [String] = []
        func check(_ issue: GraffRelease.Refused?, version: String = "v1.2.3.4", installed: [Int] = [1],
                   beta: Bool = false, draft: Bool = false) async throws {
            paths = []
            do {
                let result = try await GraffRelease.stage(than: installed, in: folder) { url, _ in
                    paths.append(url.lastPathComponent)
                    if url.absoluteString == "https://api.github.com/repos/justrach/codegraff/releases/latest" {
                        return try JSONSerialization.data(withJSONObject: ["tag_name": version, "draft": draft, "prerelease": beta])
                    }
                    precondition(url.absoluteString == "https://github.com/justrach/codegraff/releases/download/\(tag)/\(url.lastPathComponent)")
                    if url.lastPathComponent == "SHA256SUMS" { return Data(sums.utf8) }
                    precondition(url.lastPathComponent == name)
                    return archive
                }
                precondition(issue == nil && result == nil)
            } catch let reason as GraffRelease.Refused {
                precondition(reason == issue, "Unexpected refusal: \(reason)")
            }
            precondition(!files.fileExists(atPath: folder.appendingPathComponent("graff").path))
        }
        for version in ["", "1.2.3", "v1..2.3", "v-1.2.3", "v1.2.3.4.5", "v1.2.3-beta.1", "v1.2.3/other"] {
            try await check(.version, version: version)
            precondition(paths == ["latest"])
        }
        try await check(.version, beta: true)
        try await check(.version, draft: true)
        try await check(.version, installed: [])
        try await check(nil, installed: [1, 2, 3, 4])
        try await check(nil, installed: [1, 2, 4])
        precondition(paths == ["latest"])
        print("PASS only newer stable releases can download assets")

        let zeros = String(repeating: "0", count: 64)
        for entry in ["", "bad  \(name)", "\(zeros)  other-\(name)", "\(zeros)  \(name)\n\(zeros)  \(name)"] {
            sums = entry
            try await check(.checksum)
            precondition(paths == ["latest", "SHA256SUMS"])
        }
        sums = "\(zeros)  \(name)"
        try await check(.checksum)
        precondition(paths == ["latest", "SHA256SUMS", name])
        print("PASS pinned tag and exact, unique archive checksum required")

        let package = folder.appendingPathComponent(GraffRelease.package)
        let binary = package.appendingPathComponent("graff")
        try files.createDirectory(at: package, withIntermediateDirectories: false)
        for symlink in [true, false] {
            if symlink {
                try files.createSymbolicLink(atPath: binary.path, withDestinationPath: "elsewhere")
            } else {
                try Data("unsigned".utf8).write(to: binary)
            }
            archive = try run(URL(fileURLWithPath: "/usr/bin/tar"), ["-czf", "-", "-C", folder.path, GraffRelease.package])
            sums = SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined() + "  " + name + "\n"
            try await check(symlink ? .archive : .signature)
            try files.removeItem(at: binary)
        }
        try files.removeItem(at: package)
        let remaining = try files.contentsOfDirectory(atPath: folder.path)
        precondition(remaining.isEmpty)
        print("PASS links and unsigned binaries rejected without execution or leftover files")

        if CommandLine.arguments.contains("--live") {
            guard let staged = try await GraffRelease.stageIfNewer(than: [0, 0, 0], in: folder) else { preconditionFailure() }
            let version = Agent.version(of: staged)
            print("PASS staged signed stable graff \(version.map(String.init).joined(separator: ".")) without installing it")
        }
    }
}
