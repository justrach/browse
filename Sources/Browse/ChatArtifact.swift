import Darwin
import Foundation

/// A saved render_html result. Keep only the opaque ID so the chat can
/// reopen the snapshot without retaining the HTML or trusting a file path.
struct ChatArtifact: Equatable, Identifiable, Sendable {
    let id: String
    var url: URL { Self.root.appendingPathComponent(id + ".html") }

    private static let testRoot: URL? = {
        let env = ProcessInfo.processInfo.environment
        guard let world = env["SEARCH_PROBE"], !world.isEmpty,
              let path = env["BROWSE_TEST_VIEW_ROOT"], path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }()
    private static let root = testRoot ?? FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".graff/views", isDirectory: true)

    init?(id: String) {
        guard id.utf8.count == 32, id.allSatisfy({ $0.isASCII && $0.isHexDigit && !$0.isUppercase })
        else { return nil }
        self.id = id
    }

    private init?(path: String) {
        let prefix = Self.root.path + "/"
        guard path.hasPrefix(prefix), path.hasSuffix(".html") else { return nil }
        self.init(id: String(path.dropFirst(prefix.count).dropLast(5)))
    }

    init?(link: URL) {
        guard link.baseURL == nil, let parts = URLComponents(url: link, resolvingAgainstBaseURL: false),
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.query == nil, parts.fragment == nil else { return nil }
        if let scheme = parts.scheme {
            guard scheme.lowercased() == "file", let host = parts.host,
                  host.isEmpty || host.lowercased() == "localhost" else { return nil }
        } else if parts.host != nil {
            return nil
        }
        self.init(path: parts.path)
    }

    init?(metadata: [String: Any]) {
        guard metadata["kind"] as? String == "html", let path = metadata["path"] as? String else { return nil }
        self.init(path: path)
        guard metadata["id"] as? String == id else { return nil }
    }

    init?(output: String) {
        let marker = "[Rendered view]("
        guard output.hasPrefix(marker), let end = output.firstIndex(of: ")") else { return nil }
        self.init(path: String(output[..<end].dropFirst(marker.count)))
    }

    /// Match the tool's 1 MiB limit. It accepts HTML fragments as well as
    /// complete documents. The preview receives bytes, never a file URL.
    func readHTML() -> String? {
        let limit = 1024 * 1024
        // Test fixtures can live under macOS's /var symlink.
        let noLinks = Self.testRoot == nil ? O_NOFOLLOW_ANY : O_NOFOLLOW
        let dir = open(Self.root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | noLinks)
        guard dir >= 0 else { return nil }
        defer { close(dir) }
        let fd = openat(dir, id + ".html", O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1, info.st_size > 0, info.st_size <= limit,
              let data = try? file.read(upToCount: limit + 1), data.count == info.st_size,
              let html = String(data: data, encoding: .utf8),
              !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return html
    }
}
