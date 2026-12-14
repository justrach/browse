import Foundation

@main struct ConnectSetupChecks {
    static func main() throws {
        let path = #"/Apps/O'Brien "test" $HOME\bin/browse-mcp"#
        let quoted = #"'/Apps/O'\''Brien "test" $HOME\bin/browse-mcp'"#
        let cases: [(ConnectSetup.App, String, String)] = [
            (.codex, "codex mcp add browse -- ", "Codex"),
            (.claude, "claude mcp add browse -- ", "'Claude Code'"),
            (.json, "", "'Coding Agent'"),
        ]
        for (app, prefix, name) in cases {
            for world in [nil, "smoke-test"] as [String?] {
                guard let setup = ConnectSetup(app: app, executable: path, world: world) else { fatalError("No configuration") }
                let command = quoted + " --name " + name + (world.map { " --world " + $0 } ?? "")
                precondition(setup.pairingCommand == command + " --pair-only")
                let config = setup.configuration
                if app == .json {
                    let json = try JSONSerialization.jsonObject(with: Data(config.utf8)) as? [String: [String: [String: Any]]]
                    let server = json?["mcpServers"]?["browse"]
                    let args = ["--name", "Coding Agent"] + (world.map { ["--world", $0] } ?? [])
                    precondition(server?["command"] as? String == path)
                    precondition(server?["args"] as? [String] == args)
                } else {
                    precondition(config == prefix + command)
                }
            }
        }
        precondition(ConnectSetup.App.allCases == [.codegraff] + cases.map { $0.0 })
        precondition(ConnectSetup(app: .codegraff, executable: path, world: nil) == nil)
        precondition(ConnectSetup.App.codegraff.matches("CodeGraff"))
        precondition(!ConnectSetup.App.codegraff.matches("CodeGraff CLI"))
        precondition(!ConnectSetup.App.json.matches("Other apps"))

        // Simulate a blocked discovery file, then retry without touching a profile.
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: root) }
        let file = root.appendingPathComponent("Agent/connect.json")
        let key = Data([0, 42, 255])
        func publish() throws {
            try ConnectSetup.publish(at: file, version: "test-v1", port: 4321, key: key)
        }
        try files.createDirectory(at: file, withIntermediateDirectories: true)
        let marker = file.appendingPathComponent("keep")
        try Data().write(to: marker)
        do {
            try publish()
            fatalError("Unexpected success writing over a directory")
        } catch {
            ConnectSetup.withdraw(at: file)
            precondition(files.fileExists(atPath: marker.path))
        }
        try files.removeItem(at: root)
        try publish()
        let endpoint = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
        precondition(endpoint?["protocol"] as? [String] == ["test-v1"])
        precondition(endpoint?["port"] as? Int == 4321)
        precondition(endpoint?["browse_key"] as? String == key.base64EncodedString())
        let attributes = try files.attributesOfItem(atPath: file.path)
        precondition(attributes[.posixPermissions] as? Int == 0o600)
        ConnectSetup.withdraw(at: file)
        precondition(!files.fileExists(atPath: file.path))
        print("Connected apps setup passed")
    }
}
