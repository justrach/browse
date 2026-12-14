import Foundation

/// An optional tool server added in Settings. A local command and its
/// arguments stay separate all the way to ACP, including paths with spaces.
struct AgentMCPServer: Codable, Identifiable, Equatable {
    enum Transport: String, Codable, CaseIterable { case http, stdio }

    var id = UUID()
    var name = ""
    var transport: Transport = .http
    var endpoint = ""
    var arguments: [String] = []
    var enabled = true

    static let figmaURL = "http://127.0.0.1:3845/mcp"
    static let figmaSetup = "Open a design file in Figma Desktop, switch to Dev Mode and enable the desktop MCP server."

    /// A custom server can already own the name, even if it's switched off.
    static func figma(among servers: [Self]) -> Self? {
        guard !servers.contains(where: { $0.endpoint == figmaURL }) else { return nil }
        var preset = Self(name: "figma", endpoint: figmaURL)
        var suffix = 2
        while servers.contains(where: { $0.name.lowercased() == preset.name }) {
            preset.name = "figma-\(suffix)"
            suffix += 1
        }
        return preset
    }

    var acp: [String: Any] {
        switch transport {
        case .http:
            return ["type": "http", "name": name, "url": endpoint, "headers": []]
        case .stdio:
            return ["name": name, "command": endpoint, "args": arguments, "env": []]
        }
    }

    private static let controls = CharacterSet.controlCharacters.union(.newlines)
    private static let limit = 32

    func problem(among servers: [Self]) -> String? {
        guard (1...48).contains(name.utf8.count),
              name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }),
              name.first != "-", name.first != "_" else {
            return "Start with a letter or number. Use up to 48 English letters, numbers, hyphens or underscores."
        }
        let key = name.lowercased()
        if key == "browse" || key == "harness" {
            return "Browse reserves this name for a built-in connection. Choose another name."
        }
        let others = servers.filter { $0.id != id }
        if others.contains(where: { $0.name.lowercased() == key }) {
            return "Another server already uses this name."
        }
        guard others.count < Self.limit else { return "You can add up to \(Self.limit) MCP servers." }
        guard endpoint.utf8.count <= 2_048 else { return "Use a shorter address or executable path." }
        guard arguments.count <= 64, arguments.reduce(0, { $0 + $1.utf8.count }) <= 8_192 else {
            return "Use up to 64 arguments totaling 8 KB or less."
        }
        guard endpoint.rangeOfCharacter(from: Self.controls) == nil,
              arguments.allSatisfy({ $0.rangeOfCharacter(from: Self.controls) == nil }) else {
            return "Remove line breaks and control characters from the address, path or arguments."
        }
        switch transport {
        case .http:
            guard let url = URLComponents(string: endpoint, encodingInvalidCharacters: false),
                  let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
                  let host = url.percentEncodedHost?.lowercased(), !host.isEmpty, !host.contains("%"),
                  let range = url.rangeOfHost, url.url != nil else {
                return "Enter a complete server URL, such as https://example.org/mcp."
            }
            guard url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
                return "Remove login details, query parameters and fragments from the server URL."
            }
            guard url.path.rangeOfCharacter(from: Self.controls) == nil else {
                return "Remove encoded control characters from the server URL."
            }
            if endpoint[range.upperBound...].first == ":", !(1...65_535).contains(url.port ?? 0) {
                return "Use a port between 1 and 65535."
            }
            guard scheme == "https" || Self.isLoopback(host) else {
                return "Use HTTPS for remote servers. HTTP works only on this Mac’s loopback address."
            }
        case .stdio:
            guard endpoint.hasPrefix("/"), !endpoint.hasSuffix("/"),
                  let last = endpoint.split(separator: "/").last, last != ".", last != ".." else {
                return "Enter the full path to an executable, such as /usr/local/bin/server."
            }
        }

        // New and resumed sessions send every server on one ACP line.
        // Leave room for the browser, session id, working folder and envelope.
        let descriptors = others.map(\.acp) + [acp]
        guard let data = try? JSONSerialization.data(withJSONObject: descriptors, options: [.withoutEscapingSlashes]),
              data.count <= 48 * 1_024 else {
            return "The combined server configuration is too long. Shorten arguments or remove a server."
        }
        return nil
    }

    private static func isLoopback(_ host: String) -> Bool {
        if host == "localhost" || host == "[::1]" { return true }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        return octets.count == 4 && octets.first == "127" && octets.allSatisfy {
            guard let value = UInt8($0) else { return false }
            return String(value) == $0
        }
    }

    /// Keep the first valid occurrence of each name and id in settings order.
    static func validated(_ servers: [Self]) -> [Self] {
        var kept: [Self] = []
        for server in servers {
            if kept.count == limit { break }
            guard !kept.contains(where: { $0.id == server.id }),
                  server.problem(among: kept) == nil else { continue }
            kept.append(server)
        }
        return kept
    }
}
