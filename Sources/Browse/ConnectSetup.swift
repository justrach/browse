import Darwin
import Foundation

/// browse-mcp keeps its pairing under the app name in the current world.
/// The optional Terminal step must use the same identity as the MCP client.
struct ConnectSetup {
    enum App: String, CaseIterable {
        case codegraff = "CodeGraff"
        case codex = "Codex"
        case claude = "Claude Code"
        case json = "Other apps"

        // Names group saved grants in the UI only. The client ID and signed
        // requests still determine which grant, if any, can be used.
        func matches(_ name: String) -> Bool {
            self != .json && name == rawValue
        }
    }

    let configuration: String
    let pairingCommand: String

    init?(app: App, executable: String, world: String?) {
        // CodeGraff pairs directly with its own key. A CLI command would
        // create a second identity that the native app could never use.
        var args = ["--name", app == .json ? "Coding Agent" : app.rawValue]
        if let world { args += ["--world", world] }
        let command = ([executable] + args).map(Self.quote).joined(separator: " ")
        pairingCommand = command + " --pair-only"
        switch app {
        case .codegraff: return nil
        case .codex: configuration = "codex mcp add browse -- " + command
        case .claude: configuration = "claude mcp add browse -- " + command
        case .json:
            let server: [String: Any] = ["command": executable, "args": args]
            let config = ["mcpServers": ["browse": server]]
            guard let data = try? JSONSerialization.data(withJSONObject: config, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
            configuration = String(decoding: data, as: UTF8.self)
        }
    }

    private static func quote(_ word: String) -> String {
        if !word.isEmpty, word.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "/._-".contains($0)) }) { return word }
        return "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func publish(at file: URL, version: String, port: UInt16, key: Data) throws {
        let endpoint: [String: Any] = [
            "protocol": [version],
            "port": Int(port),
            "browse_key": key.base64EncodedString(),
            "pid": Int(ProcessInfo.processInfo.processIdentifier),
        ]
        let data = try JSONSerialization.data(withJSONObject: endpoint, options: [.prettyPrinted, .withoutEscapingSlashes])
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    static func withdraw(at file: URL) {
        // A directory blocking publication must never be removed recursively.
        _ = unlink(file.path)
    }
}
