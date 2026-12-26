import CryptoKit
import Foundation

/// Stages a verified CLI in the caller's private scratch directory. The caller
/// decides whether and where to install it.
enum GraffRelease {
    enum Refused: Error { case download, version, checksum, archive, signature }

    #if arch(arm64)
    static let package = "graff-aarch64-macos"
    #else
    static let package = "graff-x86_64-macos"
    #endif

    private struct Release: Decodable {
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
    }

    static func stageIfNewer(than installed: [Int], in directory: URL) async throws -> URL? {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 120
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        return try await stage(than: installed, in: directory) { url, limit in
            let (file, response) = try await session.download(from: url)
            defer { try? FileManager.default.removeItem(at: file) }
            guard (response as? HTTPURLResponse)?.statusCode == 200, response.url?.scheme == "https",
                  let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size > 0, size <= limit else { throw Refused.download }
            return try Data(contentsOf: file)
        }
    }

    static func stage(than installed: [Int], in directory: URL,
                      fetch: (URL, Int) async throws -> Data) async throws -> URL? {
        guard !installed.isEmpty, installed.allSatisfy({ $0 >= 0 }) else { throw Refused.version }
        let latest = URL(string: "https://api.github.com/repos/justrach/codegraff/releases/latest")!
        let release = try JSONDecoder().decode(Release.self, from: await fetch(latest, 2 << 20))
        let tag = release.tag_name
        let version = tag.dropFirst().split(separator: ".").compactMap { Int($0) }
        guard !release.draft, !release.prerelease, (3...4).contains(version.count),
              version.allSatisfy({ $0 >= 0 }), tag == "v" + version.map(String.init).joined(separator: ".")
        else { throw Refused.version }
        guard Agent.newer(version, than: installed) else { return nil }

        // Pin both downloads to the same release even if latest changes.
        let base = URL(string: "https://github.com/justrach/codegraff/releases/download/")!.appendingPathComponent(tag)
        let name = package + ".tar.gz"
        let sums = try await fetch(base.appendingPathComponent("SHA256SUMS"), 128 << 10)
        let hashes = String(decoding: sums, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { line -> Substring? in
            let fields = line.split(whereSeparator: \.isWhitespace)
            return fields.count == 2 && fields[1] == name ? fields[0] : nil
        }
        guard hashes.count == 1, let expected = hashes.first, expected.count == 64,
              expected.allSatisfy(\.isHexDigit) else { throw Refused.checksum }
        let bytes = try await fetch(base.appendingPathComponent(name), 64 << 20)
        guard SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == expected.lowercased()
        else { throw Refused.checksum }

        try Task.checkCancellation()
        let archive = directory.appendingPathComponent(name)
        try bytes.write(to: archive, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: archive) }
        let member = package + "/graff"
        let listing = try tar("-tvzf", archive, member, limit: 4096)
        let lines = String(decoding: listing, as: UTF8.self).split(whereSeparator: \.isNewline)
        guard lines.count == 1, lines[0].first == "-", lines[0].hasSuffix(" " + member) else { throw Refused.archive }
        let executable = directory.appendingPathComponent("graff")
        try tar("-xOzf", archive, member, limit: 96 << 20).write(to: executable, options: .withoutOverwriting)
        do {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
            guard Updater.isCodeGraffCLI(executable, identifier: "graff") else { throw Refused.signature }
            try Task.checkCancellation()
            guard Agent.version(of: executable) == version else { throw Refused.version }
            return executable
        } catch {
            try? FileManager.default.removeItem(at: executable)
            throw error
        }
    }

    /// Read a single regular member through stdout. Nothing from the archive
    /// supplies a destination path, permissions or links.
    private static func tar(_ flags: String, _ archive: URL, _ member: String, limit: Int) throws -> Data {
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tool.arguments = [flags, archive.path, "--no-recursion", "--", member]
        tool.environment = ["LC_ALL": "C"]
        tool.standardInput = FileHandle.nullDevice
        tool.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        tool.standardOutput = pipe
        try tool.run()
        defer { if tool.isRunning { tool.terminate() } }
        var bytes = Data()
        while let part = try pipe.fileHandleForReading.read(upToCount: 1 << 20), !part.isEmpty {
            try Task.checkCancellation()
            guard bytes.count + part.count <= limit else { throw Refused.archive }
            bytes.append(part)
        }
        tool.waitUntilExit()
        guard tool.terminationStatus == 0, !bytes.isEmpty else { throw Refused.archive }
        return bytes
    }
}
