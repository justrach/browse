import Foundation

// Only validate values and serialized ACP messages. Never contact a server
// or start the commands named in the fixtures.
@main struct Checks {
    static func main() throws {
        typealias Server = AgentMCPServer
        let remote = Server(name: "Docs_2", endpoint: "https://example.org/mcp")
        let local = Server(name: "local-tools", transport: .stdio,
                           endpoint: "/Applications/My Tools.app/Contents/MacOS/server",
                           arguments: ["--path", "one two", "$HOME", "*.txt", ""], enabled: false)
        precondition(remote.problem(among: [remote]) == nil)
        precondition(local.problem(among: [remote]) == nil)
        precondition(Set(remote.acp.keys) == ["type", "name", "url", "headers"])
        precondition(remote.acp["type"] as? String == "http")
        precondition(remote.acp["url"] as? String == remote.endpoint)
        precondition((remote.acp["headers"] as? [Any])?.isEmpty == true)
        precondition(Set(local.acp.keys) == ["name", "command", "args", "env"])
        precondition(local.acp["command"] as? String == local.endpoint)
        precondition(local.acp["args"] as? [String] == local.arguments)
        precondition((local.acp["env"] as? [Any])?.isEmpty == true)
        precondition(JSONSerialization.isValidJSONObject([remote.acp, local.acp]))

        for name in ["", "BROWSE", "HaRnEss", "two words", "a.b", "/path", "-x", "_x",
                     "🚀", "ok\n", String(repeating: "a", count: 49)] {
            var candidate = remote
            candidate.name = name
            precondition(candidate.problem(among: []) != nil, "Unexpectedly accepted a malformed server name")
        }
        let duplicate = Server(name: "dOCs_2", endpoint: "https://other.example.org")
        precondition(duplicate.problem(among: [remote]) != nil)
        var reusedID = remote
        reusedID.name = "Updated"
        precondition(reusedID.problem(among: [remote]) == nil, "Renaming a server should work")
        let saved = try JSONEncoder().encode([Server(), remote, duplicate, reusedID, local])
        let restored = try JSONDecoder().decode([Server].self, from: saved)
        precondition(Server.validated(restored) == [remote, local], "Keep the original and the disabled entry")

        for endpoint in ["https://example.org:8443/a%20b", "http://localhost:8080/",
                         "http://LOCALHOST", "http://127.0.0.1:1/mcp", "http://127.1.2.3",
                         "http://[::1]:65535/mcp"] {
            var candidate = remote
            candidate.endpoint = endpoint
            precondition(candidate.problem(among: []) == nil, "Valid URL rejected")
        }
        for endpoint in ["", "example.org", "ftp://example.org/", "https:///mcp", "https://",
                         "https://example.org:", "https://example.org:0", "https://example.org:65536",
                         "https://user:pass@example.org", "https://example.org/?", "https://example.org/#",
                         "https://example.org/\n", "https://example.org/%0d%0a", "https://example.org/not valid",
                         "http://example.org", "http://localhost.example.org", "http://localhost@evil.example",
                         "http://127.0.0.1.example.org", "http://127.0.0.256", "http://127.1", "http://127.0.0.01",
                         "http://192.168.0.1", "http://[::]", "http://%6cocalhost", "http://127.0.0.1\\@example.org"] {
            var candidate = remote
            candidate.endpoint = endpoint
            precondition(candidate.problem(among: []) != nil, "Unexpectedly accepted \(endpoint.debugDescription)")
        }
        for endpoint in ["", "/", "~/server", "./server", "server", "/tmp/", "/tmp/..", "/a\u{0}b",
                         "/a\tb", "/" + String(repeating: "x", count: 2_048)] {
            var candidate = local
            candidate.endpoint = endpoint
            precondition(candidate.problem(among: []) != nil, "Invalid command path")
        }
        for arguments in [["one\ntwo"], ["a\u{2028}b"], ["bad\u{0}arg"], Array(repeating: "x", count: 65),
                          [String(repeating: "x", count: 8_193)]] {
            var candidate = local
            candidate.arguments = arguments
            precondition(candidate.problem(among: []) != nil, "Invalid command arguments")
        }
        let large = (0..<10).map { index in
            Server(name: "server\(index)", transport: .stdio, endpoint: "/usr/local/bin/server",
                   arguments: [String(repeating: "x", count: 8_000)])
        }
        let bounded = Server.validated(large)
        precondition(!bounded.isEmpty && bounded.count < large.count)
        precondition(Server.validated(bounded) == bounded)
        print("PASS MCP server addresses, command arguments, ACP descriptors, saved settings and size limits")
        directoryChecks()
    }

    static func directoryChecks() {
        var names: [String] = []
        while let name = readLine() { names.append(name) }
        precondition(names.count == 32, "Check directory coverage when the MCP server changes")
        let all = MCPToolDirectory.groups(names: names.reversed() + names, matching: "   ")
        precondition(all.map(\.title) == ["Search and reading", "Tabs and navigation", "Page interaction", "Forms", "Developer tools"])
        let tools = all.flatMap(\.tools)
        precondition(tools.count == names.count && Set(tools.map(\.id)) == Set(names))
        precondition(tools.allSatisfy {
            !$0.title.isEmpty && (1..<65).contains($0.detail.count) && !$0.detail.contains(where: \.isNewline)
        })
        func matches(_ query: String) -> [String] {
            MCPToolDirectory.groups(names: names, matching: query).flatMap(\.tools).map(\.id)
        }
        precondition(matches("  RéAd_PAGES ") == ["read_pages"])
        precondition(matches("keyboard interaction") == ["press_key"])
        precondition(matches("dévéloper") == all.last?.tools.map(\.id))
        precondition(matches("checkboxes") == ["fill"])
        precondition(matches("missing_tool").isEmpty, "Empty groups must disappear")
        precondition(MCPToolDirectory.groups(names: [], matching: "").isEmpty)

        let limited = ["future_tool", "read", "read", "future_tool"]
        let groups = MCPToolDirectory.groups(names: limited, matching: "")
        precondition(groups.map(\.title) == ["Search and reading", "Other"])
        precondition(groups.flatMap(\.tools).map(\.id) == ["read", "future_tool"])
        precondition(MCPToolDirectory.groups(names: limited, matching: "Other").first?.tools.first?.title == "Future tool")
        precondition(MCPToolDirectory.groups(names: limited, matching: "read_pages").isEmpty)
        print("PASS MCP directory coverage, search, server subsets, duplicates and new tools")
    }
}
