import Foundation

enum AgentSignIn: String {
    case codeGraff, chatGPT

    var title: String {
        switch self {
        case .codeGraff: return "Sign in to continue"
        case .chatGPT: return "Sign in to ChatGPT"
        }
    }

    var detail: String {
        switch self {
        case .codeGraff: return "Approve this Mac on codegraff.com to continue."
        case .chatGPT: return "Continue in your browser. Your chat will stay here."
        }
    }

    /// ACP supplies the account that failed. The model's maker alone can't
    /// distinguish a ChatGPT plan from an OpenAI API key.
    static func resolve(message: String, data: [String: Any]? = nil, provider: String? = nil) -> Self? {
        if let kind = data?["kind"] as? String {
            if kind == "api_key_rejected" { return nil }
            if kind == "reauth_required" {
                switch data?["provider"] as? String {
                case "chatgpt-new", "chatgpt": return .chatGPT
                case "codegraff": return .codeGraff
                default: return nil
                }
            }
        }

        // Older ACP versions and saved chats only carry the message.
        let text = message.lowercased()
        if let match = text.firstMatch(of: #/\bgraff login[ \t]+([a-z0-9-]+)/#) {
            switch match.1 {
            case "chatgpt-new", "chatgpt", "codex": return .chatGPT
            case "codegraff": return .codeGraff
            default: return nil
            }
        }
        guard text.contains("authentication required") || text.contains("graff login") else { return nil }
        if text.contains("codegraff.com") { return .codeGraff }
        switch provider {
        case "chatgpt-new", "chatgpt", "codex": return .chatGPT
        case "openai": return nil
        default: return .codeGraff
        }
    }

    /// graff can exit normally on cancellation or denied plan access. Only
    /// its success message confirms access. Never log the login URL or email.
    static func confirmedChatGPTLogin(_ process: Process, output: FileHandle) -> Bool {
        var tail = Data()
        while let chunk = try? output.read(upToCount: 4096), !chunk.isEmpty {
            tail.append(chunk)
            if tail.count > 4096 { tail.removeFirst(tail.count - 4096) }
        }
        process.waitUntilExit()
        return process.terminationStatus == 0 && String(decoding: tail, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .contains { $0.hasPrefix("✓ signed in to ChatGPT as ") && $0.contains("; plan usage is on.") }
    }
}
