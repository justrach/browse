import Foundation

/// Graff can wrap the plan-specific reason inside a generic quota error.
struct ChatGPTSharingLimit: Error {
    static let message = "You’ve reached your ChatGPT Subscription Sharing limit. Retry after it resets, or choose another model."

    static func matches(_ message: String, data: [String: Any]? = nil) -> Bool {
        let detail = data?["detail"] as? [String: Any]
        let fields = [message, data?["code"] as? String, detail?["code"] as? String,
                      data?["message"] as? String, detail?["message"] as? String]
        return fields.compactMap { $0?.lowercased() }.contains {
            $0.contains("subscription_sharing_usage_limit_exceeded") ||
            $0.contains("subscription_sharing_v2_usage_limit_exceeded") ||
            $0.contains("reached their subscription sharing usage limit")
        }
    }
}

/// Only CodeGraff's model gateway can use the payer chosen in Browse.
/// An exhausted plan with a different provider needs that provider's remedy.
enum AgentBillingIssue: Equatable {
    case credits, denied, revoked

    static func resolve(code: Int, message: String, data: [String: Any]?, provider: String?) -> Self? {
        let details = data?["detail"] as? [String: Any] ?? data
        let reported = (details?["provider"] as? String) ?? (data?["provider"] as? String)
        let text = message.lowercased()
        if let reported, reported.lowercased() != "codegraff" { return nil }
        guard reported != nil || provider == "codegraff" || text.contains("codegraff") else { return nil }
        let kind = (details?["kind"] as? String ?? "").lowercased()
        let reason = (details?["code"] as? String ?? "").lowercased()
        let status = details?["http_status"].flatMap { Int(String(describing: $0)) } ?? code
        if status == 402 || kind == "quota_exhausted" || ["insufficient_credits", "key_budget_exceeded"].contains(reason)
            || text.contains("out of credits") || text.contains("insufficient credits")
            || text.contains("payment required") || text.contains("key_budget_exceeded")
            || text.contains("insufficient_credits") || text.contains("402") {
            return .credits
        }
        if status == 403 || kind == "access_denied" || text.contains("403") { return .denied }
        if status == 401 || kind == "auth_failed" || kind == "api_key_rejected" || text.contains("401")
            || text.contains("codegraff api key was rejected") || text.contains("authentication failed for codegraff") {
            return .revoked
        }
        return nil
    }

    func message(payer: String) -> String {
        switch self {
        case .credits: return "\(payer) is out of credits or reached a spending limit. Choose a funded account, then retry."
        case .denied: return "\(payer) can’t use this model. Check membership or choose an allowed model, then retry."
        case .revoked: return "CodeGraff declined access for \(payer). Sign in again under Model billing, then retry."
        }
    }
}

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
