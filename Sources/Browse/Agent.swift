import AppKit
import Foundation

/// Isolated observable composer state so every keystroke updates only the
/// composer and send button — never invalidating `AgentColumn`, `TurnView`,
/// `MarkdownReplyView`, or `AgentHome`.
@MainActor
final class ComposerBuffer: ObservableObject {
    @Published var text: String = ""
    /// Bumped only on programmatic mutations (starters, prompt recall, slash
    /// completions, queue edit, clear) so `NanoComposerField` syncs cleanly
    /// without clobbering user typing or IME composition.
    @Published private(set) var revision: Int = 0
    /// Queued message currently being edited in place inside the composer.
    @Published var editingQueueID: Agent.Queued.ID?

    func setProgrammatic(_ value: String) {
        text = value
        revision &+= 1
    }

    func updateFromEditor(_ value: String) {
        if text != value { text = value }
    }
}

// graff, working beside the page.
//
// Search doesn't carry an agent of its own; it runs the one already on the
// Mac — `graff`, CodeGraff's command — and talks to it the way Zed and
// the CodeGraff app do, over the Agent Client Protocol: JSON-RPC, one message a line,
// on the program's stdin and stdout. Search is the client. It opens a
// session, sends what you type (with the page you're on, unless you leave it
// out), and shows what comes back as it comes: the reply, the thinking, each
// command and edit.
//
// graff runs as `graff acp --yolo`, the way the CodeGraff app runs it: every
// tool it has — the shell, reading and editing files, codedb, its MCP
// servers — and no stopping to ask before each one. Search passes words and
// a page in and shows what comes out; graff does its own talking to its
// model, with its own sign-in.
//
// What Harness learned driving graff, kept here: graff finds itself by the
// newest copy on the Mac, not the first; it reads each line into 64 KiB and
// stops listening at a longer one, so nothing sent may be longer; it owns one
// session per process, so a new conversation is a new graff; and a question
// it asks mid-turn holds the turn until it hears `session/answer`.

@MainActor
final class Agent: ObservableObject {
    enum Phase: Equatable {
        /// Not started: the column hasn't been opened since launch.
        case asleep
        case starting
        case ready
        case working
        case signedOut(AgentSignIn)
        /// No graff anywhere Search looked.
        case missing
        case broken(String)

        var words: String {
            switch self {
            case .asleep, .ready: return ""
            case .starting: return "Starting…"
            case .working: return "Working…"
            case .signedOut: return "Signed out"
            case .missing: return "Not installed"
            case .broken: return "Stopped"
            }
        }
    }

    /// One thing said or done.
    struct Entry: Identifiable, Equatable, Codable {
        /// `page`: one graff read through the browser's tools, with its
        /// address in `key`, for the user to open.
        /// `plan`: an ACP checklist refreshed in place.
        enum Kind: String, Codable { case you, reply, thought, tool, note, page, plan }
        var id = UUID()
        let kind: Kind
        var text: String
        /// Older chats stored unclassified thought chunks. Only show text
        /// identified as a provider summary when it arrived.
        var isThinkingSummary: Bool?
        /// Remember which agent handled the request when reopening the conversation.
        var guideID: String?
        var guide: BrowseGuide? { guideID.flatMap(BrowseGuide.init(rawValue:)) }
        var thinkingSummary: String? {
            guard kind == .thought, isThinkingSummary == true else { return nil }
            let summary = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return summary.isEmpty ? nil : summary
        }
        /// A tool's own id, which its updates arrive under.
        var key = ""
        /// A tool's progress: pending, in_progress, completed, failed.
        var status = ""
        /// What a tool printed or changed.
        var output = ""
        /// The snapshot ID travels with this tool call, including on replay.
        var artifactID: String?
        var artifact: ChatArtifact? {
            guard kind == .tool, status == "completed" else { return nil }
            if let artifactID { return ChatArtifact(id: artifactID) }
            // Chats saved before structured view metadata kept only the tool text.
            guard text == "render_html" else { return nil }
            return ChatArtifact(output: output)
        }
        /// What sort of thing a tool does, as ACP names it: read, edit,
        /// execute, fetch, search, think, other.
        var act = ""
        /// The page that went with something you said.
        var page: String?
        var passage: AgentPassage?
        /// Pasted or attached images sent with a user message.
        var images: [PastedImage]?
        /// A frontend request, or a finished reply with a complete document.
        /// Ordinary code examples never opt a conversation into previews.
        var frontend: Bool?
        var frontendTarget: FrontendTarget?
        /// A file-backed preview keeps its own copy. The reply stays prose,
        /// and reopening a saved revision never depends on the scratch file.
        var frontendHTML: String?
        var previewHTML: String? {
            guard kind == .reply, frontend == true else { return nil }
            return FrontendDocument.html(in: frontendHTML ?? text)
        }
        /// A tool call typed as Harness types it: Run, Read, Edit… with its
        /// one line of detail (see AgentSteps.swift).
        var step: Step?
        /// What an edit changed.
        var diff: StepDiff?
        /// An ACP plan or the proposed list on a todo_write call.
        var todo: [TodoItem]?
        /// When it began, and when it last changed: a reply grows, a tool
        /// finishes. How long a turn worked is read from these.
        var at = Date()
        var until = Date()
    }

    /// graff waiting on you: an answer to a question it asked in the middle
    /// of its work, or — from a graff that wasn't told to go ahead — leave to
    /// do something on the Mac.
    struct Ask: Identifiable, Equatable {
        enum Wants: Equatable {
            /// `session/request_permission`, answered by the request's own
            /// id — graff's are strings, `graff-permission-1`.
            case permission(request: String)
            /// graff's `gui_ask_user`, answered with `session/answer`.
            case question
        }
        struct Option: Identifiable, Equatable {
            let id: String
            let name: String
            let kind: String
            var allows: Bool { kind.hasPrefix("allow") }
            var refuses: Bool { kind.hasPrefix("reject") }
        }
        let id = UUID()
        let wants: Wants
        let title: String
        let detail: String?
        let options: [Option]

        var isQuestion: Bool { wants == .question }
    }

    /// An image pasted, dropped, or picked into the composer and sent as a
    /// native ACP `image` content block (`{type: "image", data, mimeType}`).
    struct PastedImage: Identifiable, Equatable, Codable {
        var id = UUID()
        let mimeType: String
        let base64: String
        let label: String
        let width: Int
        let height: Int

        static let maxAttachments = 6
        static let maxEncodedBytes = 10 * 1024 * 1024

        var acpBlock: [String: Any] {
            ["type": "image", "data": base64, "mimeType": mimeType]
        }

        var nsImage: NSImage? {
            guard let data = Data(base64Encoded: base64) else { return nil }
            return NSImage(data: data)
        }

        static func encode(_ image: NSImage, label: String = "Pasted image") -> PastedImage? {
            guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                // Fallback via TIFF representation for vector/PDF/multi-rep images.
                guard let tiff = image.tiffRepresentation,
                      let rep = NSBitmapImageRep(data: tiff),
                      let cg2 = rep.cgImage else { return nil }
                return encode(cgImage: cg2, label: label)
            }
            return encode(cgImage: cg, label: label)
        }

        private static func encode(cgImage: CGImage, label: String) -> PastedImage? {
            let maxEdge = 2048
            let srcW = cgImage.width
            let srcH = cgImage.height
            guard srcW > 0, srcH > 0 else { return nil }
            let targetCG: CGImage
            if max(srcW, srcH) > maxEdge {
                let scale = Double(maxEdge) / Double(max(srcW, srcH))
                let newW = max(1, Int((Double(srcW) * scale).rounded()))
                let newH = max(1, Int((Double(srcH) * scale).rounded()))
                let cs = cgImage.colorSpace ?? CGColorSpaceCreateDeviceRGB()
                if let ctx = CGContext(
                    data: nil, width: newW, height: newH,
                    bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) {
                    ctx.interpolationQuality = .high
                    ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: newW, height: newH))
                    targetCG = ctx.makeImage() ?? cgImage
                } else {
                    targetCG = cgImage
                }
            } else {
                targetCG = cgImage
            }

            let rep = NSBitmapImageRep(cgImage: targetCG)
            let alpha = targetCG.alphaInfo
            let hasAlpha = alpha != .none && alpha != .noneSkipFirst && alpha != .noneSkipLast
            let png = rep.representation(using: .png, properties: [:])
            let chosen: (data: Data, mime: String)?
            if let png, png.count <= 900_000 || hasAlpha {
                chosen = png.count <= maxEncodedBytes ? (png, "image/png") : nil
            } else if let jpg = rep.representation(using: .jpeg, properties: [.compressionFactor: 0.85]),
                      jpg.count <= maxEncodedBytes {
                chosen = (jpg, "image/jpeg")
            } else if let png, png.count <= maxEncodedBytes {
                chosen = (png, "image/png")
            } else {
                chosen = nil
            }
            guard let chosen else { return nil }
            return PastedImage(
                mimeType: chosen.mime,
                base64: chosen.data.base64EncodedString(),
                label: label,
                width: targetCG.width,
                height: targetCG.height
            )
        }

        static func fromFileURLs(_ urls: [URL]) -> [PastedImage] {
            let exts: Set<String> = ["png", "jpg", "jpeg", "webp", "gif", "heic", "heif", "tiff", "tif", "bmp"]
            var out: [PastedImage] = []
            for url in urls where url.isFileURL {
                guard exts.contains(url.pathExtension.lowercased()),
                      let img = NSImage(contentsOf: url),
                      let encoded = encode(img, label: url.lastPathComponent)
                else { continue }
                out.append(encoded)
                if out.count >= maxAttachments { break }
            }
            return out
        }

        /// Extracts pasted images from `NSPasteboard` (screenshots, Copy Image
        /// from browsers/Meld/Figma, or copied image files from Finder).
        static func fromPasteboard(_ pb: NSPasteboard = .general) -> [PastedImage] {
            if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
                let fromFiles = fromFileURLs(urls)
                if !fromFiles.isEmpty { return fromFiles }
            }
            let imageTypes: [NSPasteboard.PasteboardType] = [
                .png,
                NSPasteboard.PasteboardType("public.jpeg"),
                NSPasteboard.PasteboardType("public.heic"),
                NSPasteboard.PasteboardType("org.webmproject.webp"),
                .tiff,
            ]
            for type in imageTypes {
                if let data = pb.data(forType: type), let img = NSImage(data: data),
                   let encoded = encode(img, label: "Pasted image") {
                    return [encoded]
                }
            }
            if let imgs = pb.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage],
               let first = imgs.first, let encoded = encode(first, label: "Pasted image") {
                return [encoded]
            }
            return []
        }
    }

    /// Codex / ChatGPT service tier (matching NanoHarness Standard / Fast / Ultra Fast).
    enum ServiceTier: String, CaseIterable, Equatable, Identifiable {
        case standard = "default"
        case fast = "fast"
        case ultrafast = "ultrafast"

        var id: String { rawValue }

        var label: String {
            switch self {
            case .standard: return "Standard"
            case .fast: return "Fast"
            case .ultrafast: return "Ultra Fast"
            }
        }

        var shortLabel: String {
            switch self {
            case .standard: return ""
            case .fast: return "Fast"
            case .ultrafast: return "Ultra"
            }
        }

        var hint: String {
            switch self {
            case .standard: return "Standard response speed"
            case .fast: return "Faster responses with priority tier"
            case .ultrafast: return "Maximum speed tier on supported models"
            }
        }

        var slashCommand: String {
            switch self {
            case .standard: return "/fast off"
            case .fast: return "/fast on"
            case .ultrafast: return "/fast ultrafast"
            }
        }
    }

    /// Supported ACP agent backends that `browse` can auto-discover and drive
    /// natively over stdin/stdout JSON-RPC (matching NanoHarness).
    enum Backend: String, CaseIterable, Identifiable, Codable {
        case graff
        case antigravity
        case opencode
        case gemini
        case grok
        case devin
        case hermes
        case pi

        var id: String { rawValue }

        var title: String {
            switch self {
            case .graff: return "graff"
            case .antigravity: return "Antigravity"
            case .opencode: return "OpenCode"
            case .gemini: return "Gemini CLI"
            case .grok: return "Grok"
            case .devin: return "Devin"
            case .hermes: return "Hermes"
            case .pi: return "Pi"
            }
        }

        var shortName: String {
            switch self {
            case .graff: return "graff"
            case .antigravity: return "Antigravity"
            case .opencode: return "OpenCode"
            case .gemini: return "Gemini"
            case .grok: return "Grok"
            case .devin: return "Devin"
            case .hermes: return "Hermes"
            case .pi: return "Pi"
            }
        }

        var providerKey: String {
            switch self {
            case .graff: return "codegraff"
            case .antigravity: return "antigravity"
            case .opencode: return "opencode"
            case .gemini: return "google"
            case .grok: return "xai"
            case .devin: return "devin"
            case .hermes: return "hermes"
            case .pi: return "pi"
            }
        }

        var acpArguments: [String] {
            switch self {
            case .graff: return ["acp", "--yolo"]
            case .antigravity: return ["acp", "--dangerously-skip-permissions"]
            case .opencode: return ["acp"]
            case .gemini: return ["--acp"]
            case .grok: return ["--no-auto-update", "agent", "--no-leader", "stdio"]
            case .devin: return ["acp"]
            case .hermes: return ["acp"]
            case .pi: return []
            }
        }

        /// Whether this backend cleanly handles multiple sequential
        /// `session/new` calls on the same already-warm ACP process.
        var supportsMultiSession: Bool {
            self != .graff
        }
    }

    /// A model an ACP backend can reach from here (`graff/models`, ACP
    /// `configOptions[category=model]`, or `models.availableModels`).
    struct Model: Identifiable, Equatable {
        let provider: String
        let name: String
        var displayName: String? = nil
        var acpValue: String? = nil
        var context = 0
        var rawMaker: String? = nil
        var billing: String? = nil
        var effortLevels: [String] = []
        var fastSupported = false
        var ultrafastSupported = false
        var serviceTiers: [String] = []
        let label: String
        var id: String { "\(provider)/\(name)" }

        init(
            provider: String,
            name: String,
            displayName: String? = nil,
            acpValue: String? = nil,
            context: Int = 0,
            rawMaker: String? = nil,
            billing: String? = nil,
            effortLevels: [String] = [],
            fastSupported: Bool = false,
            ultrafastSupported: Bool = false,
            serviceTiers: [String] = []
        ) {
            self.provider = provider
            self.name = name
            self.displayName = displayName
            self.acpValue = acpValue
            self.context = context
            self.rawMaker = rawMaker
            self.billing = billing
            self.effortLevels = effortLevels
            self.fastSupported = fastSupported
            self.ultrafastSupported = ultrafastSupported
            self.serviceTiers = serviceTiers
            self.label = Model.computeLabel(name: name, displayName: displayName)
        }

        var supportedServiceTiers: [ServiceTier] {
            let hasFast = fastSupported || serviceTiers.contains { $0.caseInsensitiveCompare("fast") == .orderedSame || $0.caseInsensitiveCompare("priority") == .orderedSame }
            let hasUltra = ultrafastSupported || serviceTiers.contains { $0.caseInsensitiveCompare("ultrafast") == .orderedSame }
            guard hasFast || hasUltra else { return [] }
            return hasUltra ? [.standard, .fast, .ultrafast] : [.standard, .fast]
        }

        static func == (a: Model, b: Model) -> Bool { a.id == b.id }

        /// The model's own part of its name: after any "vendor/", without a
        /// ":free" or ":beta" on the end.
        private static func bareName(of name: String) -> String {
            var bare = name
            if let slash = bare.lastIndex(of: "/") { bare = String(bare[bare.index(after: slash)...]) }
            if let colon = bare.firstIndex(of: ":") { bare = String(bare[..<colon]) }
            return bare
        }

        private var bare: String { Model.bareName(of: name) }

        /// What follows a colon — OpenRouter's "free", "beta", "extended".
        var tag: String? {
            name.split(separator: ":").dropFirst().first.map(String.init)
        }

        /// Canonical maker key (1:1 with NanoHarness `model_picker.zig:maker`),
        /// used for the row's logo and the reasoning slider's brand accent.
        var makerKey: String {
            if let rawMaker, !rawMaker.isEmpty { return rawMaker.lowercased() }
            let clean = bare.lowercased()
            let prefixes: [(String, String)] = [
                ("claude", "anthropic"), ("gpt", "openai"), ("codex", "openai"),
                ("o1", "openai"), ("o3", "openai"), ("o4", "openai"),
                ("grok", "xai"), ("gemini", "google"), ("gemma", "google"),
                ("deepseek", "deepseek"), ("mimo", "xiaomi"),
                ("kimi", "moonshot"), ("k2", "moonshot"), ("k3", "moonshot"),
                ("glm", "zai"), ("qwen", "alibaba"), ("minimax", "minimax"),
                ("mistral", "mistral"), ("codestral", "mistral"), ("devstral", "mistral"),
                ("muse-spark", "meta"), ("llama", "meta"),
            ]
            for (prefix, lab) in prefixes where clean.hasPrefix(prefix) { return lab }
            if let slash = name.firstIndex(of: "/") {
                let vendor = String(name[..<slash]).lowercased()
                if !vendor.isEmpty { return vendor }
            }
            let p = provider.lowercased()
            if p == "codex" || p == "chatgpt-new" { return "openai" }
            if p == "claude-agent" { return "anthropic" }
            if p == "kimi" || p == "moonshot" { return "moonshot" }
            return p
        }

        /// Whose model it is, when a router carries it: "anthropic/…" is
        /// Anthropic's.
        var maker: String? {
            guard let slash = name.firstIndex(of: "/") else { return nil }
            return Model.said(String(name[..<slash]))
        }

        /// Subscription (`plan` / `plan*`) lead, then `local`, then `credits`/unknown,
        /// then `api` — 1:1 with NanoHarness `model_picker.zig:billingRank`.
        var billingRank: Int {
            switch billing {
            case "plan", "plan*": return 0
            case "local": return 1
            case "api": return 3
            default: return 2
            }
        }

        /// Billing tag in words (`model_picker.zig:billingLabel`).
        var billingLabel: String? {
            switch billing {
            case "plan": return "Your plan"
            case "plan*": return "Your plan · separate limit"
            case "credits": return "Credits"
            case "api": return "API usage"
            case "local": return "Runs locally"
            case let other?: return other
            case nil: return nil
            }
        }

        /// Whether this model uses a binary Off/On reasoning switch.
        var binaryEffort: Bool {
            effortLevels.count == 2 && effortLevels.contains("high")
                && (effortLevels.contains("none") || effortLevels.contains("off"))
        }

        /// Human-readable reasoning range ("Low – Ultra") from the catalog.
        var reasoningRange: String? {
            guard let first = effortLevels.first, let last = effortLevels.last else { return nil }
            let a = Model.reasoningLabel(first, binary: binaryEffort)
            let b = Model.reasoningLabel(last, binary: binaryEffort)
            return a == b ? a : "\(a) – \(b)"
        }

        static func reasoningLabel(_ level: String, binary: Bool = false) -> String {
            let low = level.lowercased()
            if binary && low == "high" { return "On" }
            switch low {
            case "none", "off": return "Off"
            case "minimal": return "Minimal"
            case "low": return "Low"
            case "medium": return "Medium"
            case "high": return "High"
            case "xhigh": return "XHigh"
            case "max": return "Max"
            case "ultra": return "Ultra"
            case "ultracode": return "Ultracode"
            case "ultrathink": return "Ultrathink"
            default: return level.prefix(1).uppercased() + level.dropFirst()
            }
        }

        /// Search ranking 1:1 with NanoHarness `model_picker.zig:searchRank`:
        /// 0 = prefix on label/name, 1 = substring on label/name, 2 = match on
        /// full `provider/name` id, route display name, or maker. Nil = no match.
        func searchRank(for rawQuery: String) -> Int? {
            let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !trimmed.isEmpty else { return 0 }
            let labelLow = label.lowercased()
            let nameLow = name.lowercased()
            if labelLow.hasPrefix(trimmed) || nameLow.hasPrefix(trimmed) { return 0 }
            let words = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
            if words.allSatisfy({ labelLow.contains($0) || nameLow.contains($0) }) { return 1 }
            let hay = "\(id) \(Model.said(provider)) \(maker ?? "") \(makerKey)".lowercased()
            if words.allSatisfy({ hay.contains($0) }) { return 2 }
            return nil
        }

        /// "gpt-6-sol" as people say it: "GPT-6 Sol"; "claude-opus-4-8" is
        /// "Claude Opus 4.8", and a date on the end is left off.
        private static func computeLabel(name: String, displayName: String?) -> String {
            if let displayName, !displayName.isEmpty { return displayName }
            let bare = bareName(of: name)
            var words: [String] = []
            var dated = false
            for part in bare.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init) {
                let lower = part.lowercased()
                // 20251101, or 2024-05-13: a snapshot's date, not part of
                // what it's called.
                if part.count == 8, part.allSatisfy(\.isNumber) { continue }
                if part.count == 4, part.hasPrefix("20"), part.allSatisfy(\.isNumber) { dated = true; continue }
                if dated, part.count <= 2, part.allSatisfy(\.isNumber) { continue }
                dated = false
                if let cased = Model.cased[lower] {
                    words.append(cased)
                    continue
                }
                if let last = words.last {
                    // 4-8 → 4.8; GPT 6 → GPT-6.
                    if part.allSatisfy(\.isNumber), part.count <= 2, last.last?.isNumber == true, !last.hasSuffix("B") {
                        words[words.count - 1] = last + "." + part
                        continue
                    }
                    if last == "GPT", part.first?.isNumber == true {
                        words[words.count - 1] = "GPT-" + part
                        continue
                    }
                }
                if ["gpt", "glm", "ui", "ai", "oss", "vl", "moe", "r1", "v3", "v4", "k2", "k3", "4o"].contains(lower) {
                    words.append(part.uppercased())
                } else if isParamSizeToken(lower) {
                    // 72b → 72B, the size of the thing; a10b → A10B.
                    words.append(part.uppercased())
                } else if isOpenAINumbered(lower) {
                    // OpenAI's o1, o3, o4 are written small.
                    words.append(lower)
                } else {
                    words.append(part.prefix(1).uppercased() + part.dropFirst())
                }
            }
            return words.isEmpty ? name : words.joined(separator: " ")
        }

        private static func isParamSizeToken(_ lower: String) -> Bool {
            let bytes = Array(lower.utf8)
            var idx = 0
            guard idx < bytes.count else { return false }
            if bytes[idx] == 0x61 { idx += 1 }
            let intStart = idx
            while idx < bytes.count && bytes[idx] >= 0x30 && bytes[idx] <= 0x39 { idx += 1 }
            guard idx > intStart, idx < bytes.count else { return false }
            if bytes[idx] == 0x2E {
                idx += 1
                let fracStart = idx
                while idx < bytes.count && bytes[idx] >= 0x30 && bytes[idx] <= 0x39 { idx += 1 }
                guard idx > fracStart, idx < bytes.count else { return false }
            }
            guard idx == bytes.count - 1 else { return false }
            let suffix = bytes[idx]
            return suffix == 0x62 || suffix == 0x6B || suffix == 0x6D
        }

        private static func isOpenAINumbered(_ lower: String) -> Bool {
            let bytes = lower.utf8
            guard bytes.count == 2 else { return false }
            let first = bytes[bytes.startIndex]
            let second = bytes[bytes.index(after: bytes.startIndex)]
            return first == 0x6F && second >= 0x30 && second <= 0x39
        }

        /// Words their makers write their own way.
        private static let cased = [
            "deepseek": "DeepSeek", "minimax": "MiniMax", "lmstudio": "LM Studio", "hy4": "HY4",
            "openai": "OpenAI", "chatgpt": "ChatGPT", "gemma": "Gemma", "phi": "Phi",
        ]

        /// Its window in words a person reads at a glance: "1M", "1.05M", "270k"
        /// (1:1 with NanoHarness `model_picker.zig:contextLabel`).
        var window: String? {
            guard context > 0 else { return nil }
            if context >= 1024, (context & (context - 1)) == 0 {
                return context >= (1 << 20) ? "\(context >> 20)M" : "\(context >> 10)k"
            }
            if context < 1_000 { return "\(context)" }
            let thousands = (context + 500) / 1_000
            if thousands < 1_000 { return "\(thousands)k" }
            let hundredths = (context + 5_000) / 10_000
            let whole = hundredths / 100
            let frac = hundredths % 100
            if frac == 0 { return "\(whole)M" }
            if frac % 10 == 0 { return "\(whole).\(frac / 10)M" }
            return String(format: "%d.%02dM", whole, frac)
        }

        /// Only for making pictures and sounds, or for batch jobs: nothing to
        /// talk to.
        var talks: Bool {
            let lower = name.lowercased()
            return !["imagine", "-image", "image-", "video", "lyria", "embedding", "embed-", "tts", "whisper", "transcribe", ":batch"]
                .contains { lower.contains($0) }
        }

        /// A provider or maker by the name it goes by (1:1 with NanoHarness
        /// `model_picker.zig:providerInfo`).
        static func said(_ key: String) -> String {
            let known = [
                "codegraff": "CodeGraff",
                "nanoattention-app": "NanoAttention",
                "antigravity": "Antigravity",
                "opencode": "OpenCode",
                "devin": "Devin",
                "hermes": "Hermes",
                "pi": "Pi",
                "claude-agent": "Claude Agent",
                "codex": "Codex / ChatGPT",
                "chatgpt-new": "ChatGPT plan",
                "openai": "OpenAI",
                "anthropic": "Anthropic",
                "xai": "xAI", "x-ai": "xAI",
                "kimi": "Kimi", "moonshot": "Moonshot", "moonshotai": "Moonshot",
                "deepseek": "DeepSeek",
                "openrouter": "OpenRouter",
                "google": "Google",
                "meta-llama": "Meta", "meta": "Meta",
                "mistralai": "Mistral", "mistral": "Mistral",
                "qwen": "Qwen", "alibaba": "Qwen",
                "z-ai": "Z.ai", "zai": "Z.ai",
                "cerebras": "Cerebras",
                "groq": "Groq",
                "kilo": "Kilo Gateway",
                "vercel": "Vercel AI Gateway",
                "fireworks": "Fireworks",
                "mlx": "MLX", "lmstudio": "LM Studio", "omlx": "oMLX",
                "fugu": "Sakana",
                "xiaomi": "Xiaomi",
                "nvidia": "NVIDIA", "microsoft": "Microsoft",
                "amazon": "Amazon", "cohere": "Cohere",
                "minimax": "MiniMax", "baidu": "Baidu",
                "bytedance": "ByteDance", "ibm-granite": "IBM", "perplexity": "Perplexity",
            ]
            if let name = known[key.lowercased()] { return name }
            return key.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
        }
    }

    /// How hard it thinks: graff's `thought_level`, a session config option
    /// with the levels the model on offer takes.
    struct Effort: Equatable {
        let id: String
        var current: String
        var levels: [(value: String, name: String)]

        static func == (a: Effort, b: Effort) -> Bool {
            a.id == b.id && a.current == b.current && a.levels.map(\.value) == b.levels.map(\.value)
        }

        var currentName: String {
            levels.first { $0.value == current }?.name ?? current.capitalized
        }
    }

    @Published private(set) var phase: Phase = .asleep {
        didSet { if phase != .working && phase != .starting { retryTabSwitch() } }
    }
    @Published private(set) var entries: [Entry] = []
    @Published private(set) var asking: Ask?
    @Published private(set) var models: [Model] = []
    /// The model graff says it is running.
    @Published private(set) var model: Model?
    @Published private(set) var nanoModel: String?
    @Published private(set) var nanoModels: [String] = []
    @Published private(set) var nanoStatus = NanoAttention.setup
    private var nanoCatalog: Task<Void, Never>?
    private var nanoRequest: NanoAttentionBridge?
    private var nanoCancelled = false
    var pickerModel: Model? { nanoModel.map(NanoAttention.model) ?? model }
    var pickerModels: [Model] { nanoModels.map(NanoAttention.model) + models }
    var pickerEffortLevels: [String] {
        guard nanoModel == nil else { return [] }
        // The open session decides which values it can actually accept.
        if session == nil, let model, !model.effortLevels.isEmpty { return model.effortLevels }
        return effort?.levels.map(\.value) ?? []
    }
    var pickerEffort: String? {
        let levels = pickerEffortLevels
        guard levels.count > 1 else { return nil }
        if session == nil, levels.contains(preferredEffort) { return preferredEffort }
        if let value = effort?.current, levels.contains(value) { return value }
        return nil
    }
    var nanoPreferences: Preferences { prefs }
    @Published private(set) var effort: Effort?
    /// Active Codex / ChatGPT service tier (Standard / Fast / Ultra Fast).
    @Published private(set) var serviceTier: ServiceTier = .standard
    private var pendingServiceTier: ServiceTier?
    private var applyingServiceTier = false
    /// Suppresses visible transcript chunks while a live control slash command
    /// (`/fast` or `/model`) executes in-session.
    private var suppressingControlOutput = false
    /// Isolated typing buffer observed only by the composer and Write view.
    let composer = ComposerBuffer()
    /// Flips only when draft transitions between empty and non-empty so views
    /// like the header's New Chat button stay accurate without per-keystroke redraws.
    @Published private(set) var hasDraft = false
    /// NanoHarness full-page distraction-free Write editor (`⌘⇧E`).
    @Published var writeMode = false
    @Published var frontend: FrontendSession?
    /// Mount one saved result per transcript. Earlier revisions stay available
    /// by name without keeping a WebKit process alive for every turn.
    func inlineArtifact(full: Bool) -> Entry? {
        guard full, !writeMode, frontend == nil else { return nil }
        return entries.last { $0.artifact != nil }
    }

    var requestsPage: Bool { frontend?.requestsPage == true }

    var streamingPage: Bool {
        guard phase == .working, let entry = entries.last, entry.kind == .reply,
              entries.last(where: { $0.kind == .you })?.frontend == true else { return false }
        return FrontendDocument.startsPage(entry.text)
    }
    /// Unsent draft text, backed by `composer` so keystrokes never trigger
    /// full-transcript SwiftUI invalidations.
    var draft: String {
        get { composer.text }
        set {
            composer.setProgrammatic(newValue)
            let nonEmpty = !newValue.isEmpty || !pendingImages.isEmpty
            if hasDraft != nonEmpty { hasDraft = nonEmpty }
        }
    }
    /// Called by the native AppKit editor on every keystroke.
    func syncDraftFromEditor(_ text: String) {
        composer.updateFromEditor(text)
        let nonEmpty = !text.isEmpty || !pendingImages.isEmpty
        if hasDraft != nonEmpty { hasDraft = nonEmpty }
    }
    @Published var passage: AgentPassage?
    lazy var tasks = AgentTasks.shared
    lazy var browserChat = AgentBrowserChat(agent: self, prefs: prefs)
    var guidesEnabled: Bool {
        prefs.usesAgent && prefs.agentGuides && backend == .graff && nanoModel == nil
    }

    var activeGuide: BrowseGuide? {
        guard guidesEnabled else { return nil }
        return entries.last(where: { $0.kind == .you })?.guide
    }

    /// Unsent words and excerpts stay in memory, including on private tabs.
    /// They are never added to history or written to a draft file.
    private struct Draft {
        var text = ""
        var passage: AgentPassage?
        var withPage = true
        var images: [PastedImage] = []
        var tabs: [Tab] = []
        var history: [HistoryMention] = []
        var comparison: ComparisonPages?
        var isEmpty: Bool {
            text.isEmpty && passage == nil && images.isEmpty && tabs.isEmpty && history.isEmpty
        }
    }
    private var drafts: [UUID: Draft] = [:]
    private var generalDraft = Draft()
    private(set) var draftTab: UUID?
    private var separatesDrafts = false

    // Only the currently displayed chat owns an ACP connection. Tab associations
    // last for this window, and use the existing chat store for completed turns.
    private var separatesChats = false
    private var tabChats: [UUID: UUID] = [:]
    private var sharedChatID: UUID?
    private weak var conversationTab: Tab?
    private(set) var chatTab: UUID?
    @Published private(set) var waitingForTab = false
    private var readingPrompts = 0
    /// A stopped conversation must not be revived by a page read or a
    /// graff lookup that finishes after shutdown (or a later restart).
    private var generation = UUID()
    enum Outcome: Equatable {
        case finished, stopped, interrupted(String), signIn(AgentSignIn)

        var signInTarget: AgentSignIn? {
            if case .signIn(let target) = self { return target }
            return nil
        }
    }
    @Published private(set) var outcome: Outcome?
    /// Whether the page you are on goes with the next message.
    @Published var withPage = true

    /// Where to get graff, for a Mac without it.
    static let download = URL(string: "https://github.com/justrach/codegraff/releases/latest")!

    /// graff takes a line at a time into 64 KiB; anything longer and it stops
    /// listening. Kept well under, for the envelope around what is sent.
    private static let longestLine = 60_000

    private let prefs: Preferences
    @Published private(set) var backend: Backend = .graff
    @Published private(set) var availableBackends: [Backend] = [.graff]
    private var modelConfigID: String?
    private var pipe: AcpPipe?
    private var launchOptions: AgentEngine.Launch?
    var needsMCPReconnect: Bool {
        started && launchOptions?.sameTools(as: AgentEngine.Launch(prefs, backend: backend)) != true
    }
    private var needsBillingReload: Bool {
        backend == .graff && nanoModel == nil && launchOptions?.billingRevision != ModelBilling.shared.revision
    }
    private(set) var turnBilling: Jev.Billing?
    private(set) var billingIssue = false
    /// Keep the exact reviewed request in memory for one explicit retry,
    /// including its excerpts and images. Never re-read the active page.
    private var billingRetry: [[String: Any]]?
    private var program: URL?
    private var session: String?
    /// A session to pick up again when graff comes back — after a change
    /// of model, the conversation carries on rather than starting over.
    private var resuming: String?
    /// True while `session/load` replays what was said, which the column
    /// already shows.
    private var replaying = false
    private var next = 1
    private var waiting: [Int: (Result<Any, Failure>) -> Void] = [:]
    /// Requests from graff that are still to be answered, by id, with the
    /// id as it came so the answer carries it back the same.
    private var owed: [String: Any] = [:]
    /// What was typed while graff was still starting, sent once it is up.
    private var held: [[String: Any]]?
    /// True from a prompt going out until its answer comes back.
    private var prompting = false
    /// A tool ID can start over at call-1 on each prompt. Track the row
    /// for this turn, even across an answer to a mid-turn question.
    private var turnTools: [String: UUID] = [:]
    /// Whether this session has been told where it is. Once is enough.
    private var introduced = false

    /// Every conversation so far, for the Ask tab's page (see Chats.swift).
    let chats: Chats
    /// The one on screen, once something has been said in it.
    @Published private(set) var chatID: UUID?
    /// How much of the model's context the conversation fills, as graff's
    /// `usage_update` says: tokens used, and the window.
    @Published private(set) var context: (used: Int, window: Int)?
    /// What graff calls the conversation (`session_info_update`), for its
    /// title where nobody has named it.
    @Published private(set) var named: String?
    /// The slash commands graff offers (`available_commands_update`).
    @Published private(set) var commands: [String] = []
    /// Last moment a streaming update arrived during an active turn (for NanoHarness quiet banner).
    @Published private(set) var lastStreamAt = Date()
    /// Saved draft text while editing a queued row in place inside the composer.
    private var savedDraftBeforeQueueEdit: String?
    /// Pending coalesced streaming reply/thought pieces flushed at ~60 Hz so
    /// high-throughput streaming never starves 120 FPS scrolling or typing.
    private var pendingFlow: (kind: Entry.Kind, text: String)?
    private var flowFlushTask: Task<Void, Never>?

    /// A message typed while graff was working: it waits its turn, and goes
    /// once the turn before it ends — Harness's queue (crates/ui/src/
    /// queue.rs), docked above the composer.
    struct Queued: Identifiable {
        let id = UUID()
        var text: String
        /// The tab to send along, read when the message goes, not now.
        var tab: Tab?
        var passage: AgentPassage?
        var mentioned: [Tab] = []
        var history: [HistoryMention] = []
        var images: [PastedImage] = []
        var comparison: ComparisonPages?
        var frontend = false
        var frontendTarget: FrontendTarget?
    }
    @Published private(set) var queue: [Queued] = [] {
        didSet { if queue.isEmpty { retryTabSwitch() } }
    }

    /// Images pasted, dropped, or picked into the composer for the next prompt.
    @Published private(set) var pendingImages: [PastedImage] = []

    func attachImages(_ images: [PastedImage]) {
        guard !images.isEmpty else { return }
        let room = max(0, PastedImage.maxAttachments - pendingImages.count)
        guard room > 0 else { return }
        pendingImages.append(contentsOf: images.prefix(room))
        if !hasDraft { hasDraft = true }
    }

    func removeImage(_ id: PastedImage.ID) {
        pendingImages.removeAll { $0.id == id }
        let nonEmpty = !composer.text.isEmpty || !pendingImages.isEmpty
        if hasDraft != nonEmpty { hasDraft = nonEmpty }
    }

    func clearImages() {
        if !pendingImages.isEmpty {
            pendingImages.removeAll()
            if composer.text.isEmpty { hasDraft = false }
        }
    }

    /// A recently visited history item explicitly `@`-mentioned in the composer
    /// (Dia-style `@history` context). Sent with the next prompt and cleared on send.
    struct HistoryMention: Identifiable, Equatable {
        let id: String
        let title: String
        let url: URL

        var host: String {
            let h = url.host() ?? ""
            return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
        }
    }

    @Published private(set) var mentionedHistory: [HistoryMention] = []

    func mentionHistory(title: String, url: URL) {
        let key = url.absoluteString
        guard !mentionedHistory.contains(where: { $0.id == key }) else { return }
        mentionedHistory.append(HistoryMention(id: key, title: title.isEmpty ? (url.host() ?? key) : title, url: url))
    }

    func unmentionHistory(_ id: String) {
        mentionedHistory.removeAll { $0.id == id }
    }

    func clearMentionedHistory() {
        if !mentionedHistory.isEmpty { mentionedHistory.removeAll() }
    }

    /// Additional open tabs explicitly `@`-mentioned in the composer (Dia-style
    /// multi-tab context). Sent alongside the next prompt and cleared on send.
    @Published private(set) var mentionedTabs: [Tab] = []
    @Published var choosingComparison = false
    @Published private(set) var comparison: ComparisonPages?

    /// Include every selected tab explicitly, even the one currently in view.
    /// Keep the user's ordinary "attach current page" preference untouched.
    func prepareComparison(_ selection: ComparisonPages, tabs: [Tab], focus: String) -> Bool {
        guard selection.matches(tabs), pinned.map({ selection.matches($0) }) ?? true else { return false }
        // The comparison replaces the draft, including its preview selection.
        frontend?.picking = false
        frontend?.target = nil
        mentionedTabs = tabs
        comparison = selection
        draft = "/compare " + focus.trimmingCharacters(in: .whitespacesAndNewlines)
        return true
    }

    /// Restored tabs can be picked before they have a web view. Leave the
    /// decision to load one to the user, and keep all attachments together.
    private func checkMentions(_ tabs: [Tab], queued: Bool = false) -> Bool {
        guard let tab = tabs.first(where: { $0.asleep || $0.isBlank || $0.hollow || $0.failure != nil }) else {
            return true
        }
        let name = String(tab.label.prefix(48))
        if queued {
            let reason = tab.asleep ? "was asleep" : "was unavailable"
            entries.append(Entry(kind: .note, text: "“\(name)” \(reason). Open the tab before sending the queued message, or remove the message."))
        } else {
            // A draft warning shouldn't stay in the chat after the tab wakes.
            let action = tab.asleep ? "Wake" : "Open"
            AgentTools.shared.browser?.announce("\(action) “\(name)” or remove its mention before sending")
        }
        return false
    }

    private func checkAttachments() -> Bool {
        guard let comparison else {
            // Typed commands and recalled prompts have no reviewed selection.
            guard ComparisonPages.criteria(in: draft) != nil else { return checkMentions(mentionedTabs) }
            choosingComparison = true
            return false
        }
        guard comparison.matches(mentionedTabs), pinned.map({ comparison.matches($0) }) ?? true else {
            choosingComparison = true
            return false
        }
        return true
    }

    func mentionTab(_ tab: Tab) {
        guard !tab.isBlank, !mentionedTabs.contains(where: { $0.id == tab.id }) else { return }
        mentionedTabs.append(tab)
        if comparison != nil { comparison?.documents[tab.id] = ComparisonPages.Document(tab) }
    }

    func unmentionTab(_ id: Tab.ID) {
        mentionedTabs.removeAll { $0.id == id }
        if comparison != nil {
            if mentionedTabs.isEmpty { comparison = nil }
            else { comparison?.documents[id] = nil }
        }
    }

    func clearMentionedTabs() {
        if comparison != nil { comparison = nil }
        if !mentionedTabs.isEmpty { mentionedTabs.removeAll() }
    }

    /// The tab this conversation is about, and the only one it works in:
    /// every message carries it, graff is told to stay in it, and the
    /// browser's tools act on it when graff names no other page
    /// (AgentTools.on). A form to fill in, a page to work through — an
    /// agent on that tab alone.
    @Published private(set) var pinned: Tab? {
        didSet {
            AgentTools.shared.browser?.overlayState.agentPinnedTabID = pinned?.id
        }
    }

    func pin(_ tab: Tab?) {
        if let tab {
            guard !waitingForTab else { return }
            if pinned !== tab { pinned = nil }
            let owner = AgentTools.shared.browser?.conversationOwner
            moveDraft(to: owner?.isChat == true ? owner : tab)
            guard !waitingForTab else { return }
        }
        pinned = tab
        if tab == nil { moveDraft(to: AgentTools.shared.browser?.conversationOwner) }
    }

    /// Starters and saved tasks leave any words already typed intact.
    func prepareDraft(_ text: String) {
        guard asking?.isQuestion != true || waitingForTab, composer.editingQueueID == nil else { return }
        draft = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? text : draft + "\n\n" + text
    }

    func configureTabs(drafts: Bool, chats: Bool, page: Tab?) {
        let owner = (pinned ?? page)?.id
        if page?.isChat == true {
            separatesDrafts = drafts || chats
            separatesChats = chats
            moveDraft(to: page)
            return
        }
        if separatesChats != chats {
            separatesChats = chats
            chatTab = chats ? owner : nil
            tabChats.removeAll()
            waitingForTab = false
        }
        if separatesDrafts != (drafts || chats) {
            separatesDrafts = drafts || chats
            if separatesDrafts {
                // A previously parked draft may already belong to this tab.
                // Keep the shared text available on the tab it came from.
                if let owner, let saved = self.drafts.removeValue(forKey: owner), !saved.isEmpty {
                    if let draftTab, draftTab != owner, !currentDraft.isEmpty {
                        self.drafts[draftTab] = currentDraft
                    }
                    restoreDraft(saved)
                }
                draftTab = owner
            } else {
                draftTab = nil
            }
        }
    }

    private var currentDraft: Draft {
        Draft(text: draft, passage: passage, withPage: withPage, images: pendingImages,
              tabs: mentionedTabs, history: mentionedHistory, comparison: comparison)
    }

    /// Closing a tab drops both its draft and references to it in other drafts.
    /// While a turn runs, graff can move to any page in the space.
    var tabsProtectedFromCleanup: Set<UUID>? {
        guard phase != .working, phase != .starting, readingPrompts == 0,
              !prompting, asking == nil, !waitingForTab else { return nil }
        var protected = Set(tabChats.keys)
        protected.formUnion([pinned?.id, draftTab, chatTab].compactMap { $0 })
        protected.formUnion(mentionedTabs.map(\.id))
        protected.formUnion(generalDraft.tabs.map(\.id))
        for (id, draft) in drafts where !draft.isEmpty {
            protected.insert(id)
            protected.formUnion(draft.tabs.map(\.id))
        }
        for message in queue {
            if let tab = message.tab { protected.insert(tab.id) }
            protected.formUnion(message.mentioned.map(\.id))
        }
        return protected
    }

    private func restoreDraft(_ next: Draft) {
        pendingImages = next.images
        mentionedTabs = next.tabs
        comparison = next.comparison
        mentionedHistory = next.history
        passage = next.passage
        withPage = next.withPage
        draft = next.text
    }

    func moveDraft(to tab: Tab?) {
        guard pinned == nil else { return }
        let independent = tab?.isChat == true
        let switchingChat = independent || conversationTab != nil
        if separatesChats || switchingChat || waitingForTab { followChat(to: tab) }
        // An answer belongs to the conversation. A shared chat keeps its
        // answer field across tabs, while separate chats restore it on return.
        let target = separatesDrafts || independent ? tab?.id : nil
        guard separatesChats || switchingChat || asking?.isQuestion != true,
              composer.editingQueueID == nil, draftTab != target else { return }
        if let draftTab { drafts[draftTab] = currentDraft } else { generalDraft = currentDraft }
        draftTab = target
        if let draftTab {
            restoreDraft(drafts.removeValue(forKey: draftTab) ?? Draft())
        } else {
            restoreDraft(generalDraft)
            generalDraft = Draft()
        }
    }

    private var betweenTurns: Bool {
        !prompting && readingPrompts == 0 && phase != .working && held == nil && chatGPTLogin == nil
            && asking == nil && queue.isEmpty && composer.editingQueueID == nil && !browserChat.on
    }

    /// Changing sessions tears down the live connection, including pending turns.
    var canSwitchChat: Bool { phase != .starting && betweenTurns }
    var canLeaveChatTab: Bool { betweenTurns }
    var ownsChatTab: Bool { conversationTab != nil }

    var canSendInNewChatTab: Bool { betweenTurns && !waitingForTab }

    var canStartNewTabChat: Bool {
        // Search may already be warming a fresh session. Its first question
        // can wait for startup just as it does in the full composer.
        (chatID == nil || phase != .starting) && betweenTurns && !waitingForTab
            && currentDraft.isEmpty && comparison == nil && pinned == nil
    }

    private func followChat(to tab: Tab?) {
        let destination = tab?.isChat == true ? tab : nil
        let target = separatesChats || destination != nil ? tab?.id : nil
        guard target != chatTab else {
            if waitingForTab { waitingForTab = false }
            return
        }
        // Never tear down a pending turn, an interactive request, a queue
        // or a shared browser chat. Recheck the latest tab once it settles.
        guard canSwitchChat || (betweenTurns && (destination != nil || conversationTab != nil)) else {
            if !waitingForTab { waitingForTab = true }
            return
        }
        if waitingForTab { waitingForTab = false }
        if conversationTab == nil {
            if let chatTab { tabChats[chatTab] = chatID }
            else { sharedChatID = chatID }
        }
        let next: UUID?
        if let destination {
            next = destination.chatID
            if let next {
                if sharedChatID == next { sharedChatID = nil }
                tabChats = tabChats.filter { $0.value != next }
            }
        }
        else if let target { next = tabChats.removeValue(forKey: target) }
        else { next = sharedChatID; sharedChatID = nil }
        // A tab switch can happen many times in a second. Show the transcript
        // locally and let the next send wake the session, as after idle sleep.
        if chatID != next || (next == nil && !entries.isEmpty) {
            let chat = next.flatMap { id in chats.all.first { $0.id == id } }
            let selectedLocalModel = nanoModel
            loadConversation(chat)
            if destination != nil && next == nil { nanoModel = selectedLocalModel }
        }
        chatTab = target
        conversationTab = destination
        if let next, destination != nil { chats.markUnread(next, false) }
    }

    func retryTabSwitch() {
        guard waitingForTab else { return }
        // Wait until the rest of the ACP callback (including sendQueued) ran.
        Task { @MainActor [weak self] in
            guard let self, self.waitingForTab, let browser = AgentTools.shared.browser else { return }
            self.moveDraft(to: browser.conversationOwner)
        }
    }

    func forgetDraft(_ id: UUID) {
        if pinned?.id == id { pin(nil) }
        if chatTab == id, conversationTab == nil { chatTab = nil }
        tabChats[id] = nil
        if draftTab == id {
            draftTab = nil
            if separatesDrafts {
                savedDraftBeforeQueueEdit = nil
                composer.editingQueueID = nil
                restoreDraft(Draft())
                moveDraft(to: AgentTools.shared.browser?.conversationOwner)
            }
        }
        // A closed comparison page invalidates the selection until reviewed.
        // Only explicit removal from the composer should change that selection.
        if mentionedTabs.contains(where: { $0.id == id }) { mentionedTabs.removeAll { $0.id == id } }
        drafts[id] = nil
        generalDraft.tabs.removeAll { $0.id == id }
        for key in drafts.keys where drafts[key]?.tabs.contains(where: { $0.id == id }) == true {
            drafts[key]?.tabs.removeAll { $0.id == id }
        }
    }
    /// Stopped by hand or reconnected: the queue waits for the next thing sent
    /// or an explicit resume — a stop means stop.
    @Published private(set) var queueHeld = false
    /// Why the last turn went wrong, for its card; nothing once one works.
    private var stumble: String?
    /// What was said before, for a graff that couldn't pick the session
    /// back up: it goes ahead of the next message instead.
    private var lost: String?
    /// When graff last did something or was asked something.
    private var lastActive = Date()
    private var idleWatch: Task<Void, Never>?
    /// graff and its pages hold ~40 MB and more for as long as it runs. With
    /// nothing to do for this long it goes, and the next message brings the
    /// same conversation back with `session/load`.
    private static let idleLimit: TimeInterval = 20 * 60

    init(prefs: Preferences, chats: Chats) {
        self.chats = chats
        self.prefs = prefs
        self.backend = Backend(rawValue: prefs.agentBackend) ?? .graff
        // Hydrate cached model catalog in <1 ms so the model picker is never empty.
        hydrateCachedCatalog(for: self.backend)
        // graff saves its session when its input ends, and ends with it.
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.keep()
                self?.chats.flush()
                self?.nanoRequest?.cancel()
                self?.pipe?.stop()
                AgentEngine.shared.shutdownAll()
                // The port dies with the app; nothing should be told of it.
                AgentTools.withdraw()
            }
        }
        // Defer backend CLI discovery + pre-warm off cold launch so frame 1 stays unblocked.
        Task { @MainActor [weak self] in
            if !Store.testing {
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            guard let self else { return }
            self.refreshBackends()
            guard !Store.testing, self.prefs.usesAgent, self.pipe == nil, self.phase == .asleep else { return }
            AgentEngine.shared.prewarm(backend: self.backend, prefs: self.prefs)
        }
    }

    private func hydrateCachedCatalog(for target: Backend) {
        guard let cached = AgentEngine.shared.cachedCatalog(for: target) else { return }
        let savedID = prefs.agentModel(for: target.rawValue)
        var list = cached.models
        let chosen = (!savedID.isEmpty ? list.first(where: { $0.id == savedID || $0.acpValue == savedID }) : nil)
            ?? cached.current
            ?? list.first
        if let chosen {
            list.removeAll { $0 == chosen }
            list.insert(chosen, at: 0)
        }
        self.models = list
        self.model = chosen
        self.effort = chosen == cached.current ? cached.effort : nil
        if let tier = ServiceTier(rawValue: prefs.agentServiceTier),
           chosen?.supportedServiceTiers.contains(tier) == true {
            self.serviceTier = tier
        }
        self.modelConfigID = cached.modelConfigID
    }

    func refreshBackends() {
        let custom = prefs.agentPath
        Task {
            let found = await AgentEngine.shared.discoverAll(customGraff: custom)
            if !found.isEmpty {
                self.availableBackends = found
            }
        }
    }

    func refreshNanoAttention() {
        nanoCatalog?.cancel()
        guard prefs.agentNanoAttention, prefs.usesAgent else {
            nanoModels = []
            nanoStatus = NanoAttention.setup
            return
        }
        nanoStatus = "Checking CodeGraff…"
        nanoCatalog = Task { [weak self] in
            do {
                let bridge = try await NanoAttention.connect()
                try Task.checkCancellation()
                let ids = try await bridge.models()
                guard !Task.isCancelled, let self, prefs.agentNanoAttention else { return }
                nanoModels = ids
                nanoStatus = ids.isEmpty ? NanoAttention.setup
                    : "Ready in the model picker · " + ids.map { NanoAttention.model($0).label }.joined(separator: ", ")
            } catch {
                guard !Task.isCancelled, let self else { return }
                nanoModels = []
                nanoStatus = error.localizedDescription
            }
        }
    }

    /// Do not pass these IDs to the regular graff process. Only the app's
    /// engine has access to its managed NanoAttention service.
    func chooseNanoAttention(_ id: String) {
        guard id != nanoModel else { return }
        guard betweenTurns else {
            AgentTools.shared.browser?.announce("Finish the current request before switching models")
            return
        }
        guard prefs.agentNanoAttention, nanoModels.contains(id) else {
            AgentTools.shared.browser?.announce("Refresh NanoAttention in the model picker")
            return
        }
        keep()
        shutDown()
        nanoModel = id
        if outcome?.signInTarget != nil { outcome = nil }
        effort = nil
        context = nil
        stumble = nil
        lost = nil
        resuming = nil
        if !entries.isEmpty { entries.append(Entry(kind: .note, text: "Now \(NanoAttention.model(id).label) via CodeGraff")) }
        start()
    }

    func leaveNanoAttention(for selection: Model? = nil) {
        guard nanoModel != nil, betweenTurns else { return }
        keep()
        shutDown()
        nanoModel = nil
        if let selection {
            prefs.setAgentModel(selection.id, for: backend.rawValue)
            model = selection
        }
        resuming = nil
        lost = Agent.transcript(entries)
        if !entries.isEmpty { entries.append(Entry(kind: .note, text: "Now \(model?.label ?? backend.title)")) }
        start()
    }

    /// Quietly pre-warms the top secondary installed backend(s) when the user
    /// opens the Model Picker so clicking another agent pill is 0 ms instant.
    func prewarmSecondaryBackends() {
        guard prefs.usesAgent, !Store.testing else { return }
        let others = availableBackends.filter { $0 != backend }
        // Prioritize Antigravity and Codegraff first since they're the primary daily drivers.
        let ordered = others.sorted { a, b in
            let rank: (Backend) -> Int = {
                switch $0 {
                case .antigravity: return 0
                case .graff: return 1
                case .opencode: return 2
                case .grok: return 3
                default: return 4
                }
            }
            return rank(a) < rank(b)
        }
        for candidate in ordered.prefix(2) {
            AgentEngine.shared.prewarm(backend: candidate, prefs: prefs)
        }
    }

    /// Parks the currently active idle worker into `AgentEngine`'s warm pool
    /// instead of killing it, so switching back to it takes 0 ms.
    private func parkCurrentWorker() {
        cancelSignIn()
        flushFlow()
        generation = UUID()
        replaying = false
        asking = nil
        owed = [:]
        held = nil
        fail(Failure(code: -1, message: "Switched backend"))

        guard let launchOptions, launchOptions.canPrewarm, !needsMCPReconnect,
              let livePipe = pipe, livePipe.isRunning, let liveSession = session, !prompting, phase == .ready else {
            let dying = pipe
            pipe = nil
            dying?.stop()
            session = nil
            prompting = false
            phase = .asleep
            return
        }
        let worker = AgentEngine.WarmWorker(backend: backend, pipe: livePipe, program: program ?? URL(fileURLWithPath: "/usr/bin/env"), launch: launchOptions)
        worker.session = liveSession
        worker.conversation = chatID
        worker.models = models
        worker.model = model
        worker.effort = effort
        worker.modelConfigID = modelConfigID
        worker.serviceTier = serviceTier
        worker.commands = commands
        worker.nextID = next
        worker.ready = true
        worker.lastUsed = Date()

        // Detach before parking so the pool owns this pipe cleanly.
        pipe = nil
        session = nil
        prompting = false
        phase = .asleep
        AgentEngine.shared.park(worker)
    }

    /// Attaches an already-warm worker from `AgentEngine` in 0 ms!
    private func attach(warm worker: AgentEngine.WarmWorker) {
        self.launchOptions = worker.launch
        self.program = worker.program
        self.pipe = worker.pipe
        self.session = worker.session
        self.next = max(self.next, worker.nextID)
        self.serviceTier = worker.serviceTier
        self.commands = worker.commands
        self.modelConfigID = worker.modelConfigID
        if !worker.models.isEmpty { self.models = worker.models }
        if let m = worker.model { self.model = m }
        self.effort = worker.effort
        self.phase = .ready
        self.lastActive = Date()
        self.introduced = false
        watchIdle()

        let livePipe = worker.pipe
        livePipe.onMessage = { [weak self, weak livePipe] message in
            guard let self, let livePipe, self.pipe === livePipe else { return }
            self.take(message)
        }
        livePipe.onExit = { [weak self, weak livePipe] status, said in
            guard let self, let livePipe, self.pipe === livePipe else { return }
            self.ended(status: status, said: said)
        }

        // Apply only options advertised by this session, even if the picker
        // already has a catalog from disk.
        let savedModel = prefs.agentModel(for: backend.rawValue)
        let wantedEffort = prefs.agentEffort
        if !savedModel.isEmpty,
           let match = worker.models.first(where: { $0.id == savedModel || $0.acpValue == savedModel }),
           match != self.model {
            // A model switch refreshes its own catalog and speed settings.
            choose(match, effort: match.effortLevels.contains(wantedEffort) ? wantedEffort : nil)
        } else {
            if let effort, !wantedEffort.isEmpty, wantedEffort != effort.current,
               effort.levels.contains(where: { $0.value == wantedEffort }) {
                choose(effort: wantedEffort)
            }
            if backend == .graff {
                if let id = worker.catalogRequestID {
                    // The same pipe now delivers the outstanding reply here.
                    waiting[id] = { [weak self] result in self?.receiveModels(result) }
                } else if worker.models.isEmpty || worker.model == nil {
                    listModels()
                } else {
                    restoreServiceTier()
                }
            }
        }
        if let blocks = held {
            held = nil
            prompt(blocks)
        }
    }

    /// Switch the active ACP agent backend (e.g. Codegraff → Antigravity →
    /// OpenCode → Gemini CLI → Grok → Devin), parking the old warm worker so
    /// switching back is 0 ms instant and carrying over visible context.
    func choose(backend next: Backend) {
        if nanoModel != nil {
            guard betweenTurns else { return }
            if next == backend { leaveNanoAttention(); return }
            keep()
            nanoModel = nil
        }
        guard next != backend else { return }
        prefs.agentBackend = next.rawValue
        keep()
        parkCurrentWorker()
        if outcome?.signInTarget != nil {
            outcome = nil
            stumble = nil
        }
        backend = next
        model = nil
        models = []
        effort = nil
        modelConfigID = nil
        serviceTier = .standard
        pendingServiceTier = nil
        resuming = nil
        lost = entries.contains(where: { $0.kind == .you }) ? Agent.transcript(entries) : nil
        if !entries.isEmpty {
            entries.append(Entry(kind: .note, text: "Switched to \(next.title)"))
        }
        // Populate model picker in <1 ms from persistent catalog cache.
        hydrateCachedCatalog(for: next)
        start()
    }

    struct Failure: Error {
        let code: Int
        let message: String
        var signIn: AgentSignIn? = nil
        var billing = false
    }

    private func failure(code: Int, message: String, data: [String: Any]? = nil) -> Failure {
        let selected = model?.provider ?? prefs.agentModel.split(separator: "/").first.map(String.init)
        if backend == .graff, let issue = AgentBillingIssue.resolve(code: code, message: message, data: data, provider: selected) {
            let payer = launchOptions?.payer ?? ModelBilling.shared.payer
            return Failure(code: code, message: issue.message(payer: payer), billing: true)
        }
        let target = backend == .graff
            ? AgentSignIn.resolve(message: message, data: data, provider: selected) : nil
        return Failure(code: code, message: message, signIn: target)
    }

    var canSend: Bool {
        guard prefs.usesAgent, !waitingForTab, chatGPTLogin == nil else { return false }
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pendingImages.isEmpty else { return false }
        if asking?.isQuestion == true { return true }
        switch phase {
        case .ready, .working: return true
        // One message can wait for graff to be up, not a queue of them.
        case .asleep, .starting: return readingPrompts == 0 && held == nil
        default: return false
        }
    }

    // MARK: - starting and stopping

    /// Browser access is tied to one conversation, even before its first turn.
    func identifyConversation() -> UUID {
        if let chatID { return chatID }
        let id = UUID()
        chatID = id
        return id
    }

    /// A second composer must never consume the draft or excerpt on this Mac.
    /// Pages are only attached from the native composer; browser tools remain
    /// available when the remote message explicitly asks to use them.
    func sendFromBrowser(_ text: String) -> Bool {
        guard prefs.usesAgent, chatGPTLogin == nil, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              text.utf8.count < 40_000 else { return false }
        switch phase {
        case .ready, .asleep, .working: break
        default: return false
        }
        if let asking {
            guard asking.isQuestion else { return false }
            entries.append(Entry(kind: .you, text: text, guideID: activeGuide?.rawValue))
            respond(asking, text: text, preserveDraft: true)
        } else if phase == .working || prompting {
            guard queue.count < 8 else { return false }
            queue.append(Queued(text: text, tab: nil, passage: nil))
        } else {
            queueHeld = false
            submit(text, page: nil)
        }
        return true
    }

    /// The column opened: start graff if it isn't already.
    func wake() {
        guard prefs.usesAgent else { return }
        lastActive = Date()
        if phase == .asleep { start() }
    }

    /// graff stopped after a long quiet, to give back what it holds: the
    /// conversation stays on screen and its session is picked up again
    /// with the next message (see idleLimit).
    func rest() {
        guard pipe != nil, phase == .ready, asking == nil, !prompting, chatGPTLogin == nil else { return }
        let carried = session
        keep()
        shutDown()
        resuming = carried
        AgentTools.shared.dropPages()
    }

    /// Checks once a minute, while graff runs, whether it has been quiet
    /// for idleLimit.
    private func watchIdle() {
        idleWatch?.cancel()
        idleWatch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60 * 1_000_000_000)
                guard let self, self.pipe != nil else { return }
                if Date().timeIntervalSince(self.lastActive) > Agent.idleLimit {
                    self.rest()
                    return
                }
            }
        }
    }

    /// graff afresh: after signing in, after it stopped, after the path to
    /// it changed.
    func restart() {
        if outcome?.signInTarget == .codeGraff { reconnect(); return }
        shutDown()
        start()
    }

    /// Recovery is not a new conversation. Carry the session across the
    /// new process, with the visible transcript as fallback if it was lost.
    /// Nothing queued is replayed until the person sends another message.
    func reconnect() {
        if phase == .missing { AgentEngine.shared.invalidateBinaries() }
        let signingBackIn = taskState.signIn != nil
        if signingBackIn {
            stumble = nil
            outcome = nil
        }
        let carried = lost == nil ? (session ?? chats.all.first(where: { $0.id == chatID })?.session) : nil
        keep()
        queueHeld = true
        shutDown()
        settle(false)
        resuming = carried
        lost = carried == nil ? Agent.transcript(entries) : nil
        stumble = nil
        outcome = signingBackIn ? nil : .stopped
        start()
    }

    /// Turned off in Settings, or about to be started afresh.
    func shutDown() {
        cancelSignIn()
        turnBilling = nil
        nanoRequest?.cancel()
        nanoRequest = nil
        flushFlow()
        generation = UUID()
        let dying = pipe
        pipe = nil
        dying?.stop()
        session = nil
        replaying = false
        prompting = false
        fail(Failure(code: -1, message: "Stopped"))
        asking = nil
        owed = [:]
        held = nil
        phase = .asleep
    }

    /// A clean slate. Multi-session ACP backends (Antigravity, OpenCode,
    /// Gemini, Grok, Devin, Hermes, Pi) open a fresh `session/new` over the
    /// already-warm pipe (~10 ms vs ~1.4 s cold start); `graff` starts fresh
    /// using cached binary/PATH resolution.
    func startOver() {
        guard !waitingForTab else { return }
        billingIssue = false
        billingRetry = nil
        frontend = nil
        keep()
        AgentTools.shared.dropPages()
        entries = []
        chatID = nil
        pinned = nil
        passage = nil
        clearMentionedTabs()
        clearMentionedHistory()
        clearImages()
        outcome = nil
        queue = []
        queueHeld = false
        composer.editingQueueID = nil
        savedDraftBeforeQueueEdit = nil
        writeMode = false
        named = nil
        context = nil
        stumble = nil
        lost = nil
        resuming = nil
        if backend.supportsMultiSession, !needsMCPReconnect, let livePipe = pipe, livePipe.isRunning, !prompting, phase == .ready {
            // Keep the warm process alive and just open a fresh session!
            flushFlow()
            asking = nil
            owed = [:]
            session = nil
            introduced = false
            phase = .starting
            open()
        } else {
            restart()
        }
        moveDraft(to: AgentTools.shared.browser?.conversationOwner)
    }

    /// A conversation from before, back on screen, and graff picking it up
    /// where it was left: its session loaded again, or — if graff has lost
    /// it — what was said, sent ahead of the next message.
    func resume(_ chat: Chat) {
        guard !waitingForTab else { return }
        if chat.isUnread { chats.markUnread(chat.id, false) }
        guard chat.id != chatID else { return }
        pinned = nil
        moveDraft(to: AgentTools.shared.browser?.conversationOwner)
        passage = nil
        tabChats = tabChats.filter { $0.value != chat.id }
        loadConversation(chat)
        if let conversationTab {
            conversationTab.showChat(chat.id, title: chat.title)
            AgentTools.shared.browser?.writeSession()
        }
        start()
    }

    var canBranchChat: Bool {
        prefs.usesAgent && chatID != nil && canStartNewTabChat
            && !writeMode && !choosingComparison && !suppressingControlOutput
            && AgentTools.shared.browser?.active?.shy == false
            && frontend == nil && !entries.contains(where: { $0.frontend == true })
            && entries.contains(where: { $0.kind == .reply })
    }

    /// Fork the visible conversation at a finished answer. A fresh ACP session
    /// gets the prefix as text only when the user sends the first follow-up.
    func branchChat(through replyID: UUID) -> Bool {
        guard canBranchChat, let original = chatID,
              let index = entries.firstIndex(where: { $0.id == replyID && $0.kind == .reply }),
              entries[..<index].contains(where: { $0.kind == .you }) else { return false }
        // A reply followed by more tool calls is an intermediate update.
        let later = entries[(index + 1)...]
        guard later.prefix(while: { $0.kind != .you }).allSatisfy({ $0.kind == .note }),
              later.contains(where: { $0.kind == .you }) || (stumble == nil && outcome != .stopped) else { return false }

        let parent = chats.all.first { $0.id == original }
        let source = parent?.title ?? title
        let name = source.isEmpty ? "Untitled" : source
        let now = Date()
        let branch = Chat(
            id: UUID(), session: nil,
            title: name.hasPrefix("Branch of ") ? name : "Branch of " + name,
            started: now, updated: now, entries: Array(entries[...index]), named: true, nanoModel: nanoModel,
            project: parent?.project
        )
        chats.keep(branch, preserving: original)
        guard chats.all.first?.id == branch.id else { return false }
        resume(branch)
        return true
    }

    private func loadConversation(_ chat: Chat?) {
        frontend = nil
        billingIssue = false
        billingRetry = nil
        keep()
        AgentTools.shared.dropPages()
        shutDown()
        entries = chat?.entries ?? []
        nanoModel = chat?.nanoModel
        chatID = chat?.id
        outcome = chat?.failed.map { message in
            if backend == .graff, nanoModel == nil {
                let saved = chat?.signInTarget.flatMap(AgentSignIn.init(rawValue:))
                if let saved { return .signIn(saved) }
                if AgentSignIn.resolve(message: message) == .chatGPT { return .signIn(.chatGPT) }
            }
            return .interrupted(message)
        }
        queue = []
        queueHeld = false
        composer.editingQueueID = nil
        savedDraftBeforeQueueEdit = nil
        writeMode = false
        named = nil
        context = nil
        stumble = chat?.failed
        lost = chat.flatMap { $0.session == nil ? Agent.transcript($0.entries) : nil }
        resuming = chat?.session
    }

    /// The conversation on screen, saved with the others.
    func keep() {
        guard let chatID, entries.contains(where: { $0.kind == .you }) else { return }
        if let conversationTab {
            let firstSave = conversationTab.chatID != chatID
            conversationTab.showChat(chatID, title: title)
            if firstSave { AgentTools.shared.browser?.writeSession() }
        }
        let before = chats.all.first { $0.id == chatID }
        // Until the first follow-up sends the transcript, the new session
        // knows nothing about it. A reopened branch still needs that text.
        let savedSession = lost == nil && nanoModel == nil ? (session ?? before?.session) : nil
        // Only when something changed: leaving a chat as it was mustn't
        // make it the newest.
        if let before, before.entries == entries, before.failed == stumble,
           before.signInTarget == outcome?.signInTarget?.rawValue,
           before.session == savedSession { return }
        chats.keep(Chat(
            id: chatID,
            session: savedSession,
            // A name somebody gave it outlasts what's said after.
            title: before?.named == true ? before?.title ?? "" : named ?? before?.title ?? Chat.title(for: entries),
            started: before?.started ?? entries.first?.at ?? Date(),
            updated: Date(),
            entries: entries,
            failed: stumble,
            signInTarget: outcome?.signInTarget?.rawValue,
            named: before?.named,
            pinned: before?.pinned,
            nanoModel: nanoModel
        ))
    }

    /// What the conversation on screen is called: the name somebody gave
    /// it, or the first thing asked.
    var title: String {
        if let chatID, let saved = chats.all.first(where: { $0.id == chatID }), saved.named == true { return saved.title }
        return named ?? Chat.title(for: entries)
    }

    /// One taken off the list; the one on screen goes back to a clean slate.
    func forget(_ chat: Chat) {
        chats.remove(chat.id)
        if let browser = AgentTools.shared.browser {
            for tab in browser.tabs where tab.chatID == chat.id { tab.showChat(nil, title: "") }
            browser.writeSession()
        }
        if chat.id == chatID {
            chatID = nil
            startOver()
        }
    }

    /// Another model. graff takes it at launch, so graff starts again — and
    /// picks the conversation up where it was.
    /// The models chosen last, newest first, for the top of the picker.
    var recentModels: [Model] {
        (Store.settings.stringArray(forKey: "agent.recent") ?? []).compactMap { id in
            models.first { $0.id == id }
        }
    }

    func choose(_ model: Model, effort wantedEffort: String? = nil) {
        if model.provider == NanoAttention.provider {
            if let id = model.acpValue { chooseNanoAttention(id) }
            return
        }
        if nanoModel != nil { leaveNanoAttention(for: model); return }
        if let wantedEffort {
            prefs.agentEffort = wantedEffort
            if model == self.model {
                choose(effort: wantedEffort)
                return
            }
        }
        guard model != self.model else { return }
        if outcome?.signInTarget != nil {
            cancelSignIn()
            outcome = nil
            stumble = nil
        }
        var recent = Store.settings.stringArray(forKey: "agent.recent") ?? []
        if let leaving = self.model?.id { recent.removeAll { $0 == leaving }; recent.insert(leaving, at: 0) }
        recent.removeAll { $0 == model.id }
        recent.insert(model.id, at: 0)
        Store.settings.set(Array(recent.prefix(6)), forKey: "agent.recent")
        prefs.setAgentModel(model.id, for: backend.rawValue)

        // Standard ACP backends (Antigravity, OpenCode, Gemini CLI, Grok,
        // Devin, Hermes, Pi) switch models live in-session without restarting.
        if backend != .graff, let session {
            let previous = self.model
            self.model = model
            var reordered = self.models
            reordered.removeAll { $0 == model }
            reordered.insert(model, at: 0)
            self.models = reordered
            let wire = model.acpValue ?? model.name
            let finish: (Result<Any, Failure>) -> Void = { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let reply):
                    self.adopt(reply)
                    if let wantedEffort { self.choose(effort: wantedEffort) }
                case .failure(let failure):
                    self.model = previous
                    self.entries.append(Entry(kind: .note, text: failure.message))
                }
            }
            if let configId = modelConfigID {
                call("session/set_config_option", ["sessionId": session, "configId": configId, "value": wire], then: finish)
            } else {
                call("session/set_model", ["sessionId": session, "modelId": wire], then: finish)
            }
            return
        }

        // Codegraff live in-session `/model` switch (~6 ms vs ~2.2 s cold
        // restart!) when idle and connected. Falls back to restart if busy.
        if backend == .graff, let session, !prompting, phase == .ready, !needsBillingReload {
            let previous = self.model
            self.model = model
            var reordered = self.models
            reordered.removeAll { $0 == model }
            reordered.insert(model, at: 0)
            self.models = reordered
            suppressingControlOutput = true
            let cmd = "/model \(model.provider)/\(model.name)"
            call("session/prompt", ["sessionId": session, "prompt": [["type": "text", "text": cmd]]]) { [weak self] result in
                guard let self else { return }
                self.suppressingControlOutput = false
                switch result {
                case .success:
                    if !self.entries.isEmpty {
                        self.entries.append(Entry(kind: .note, text: "Now \(model.label)"))
                    }
                    self.listModels()
                    if let wantedEffort { self.choose(effort: wantedEffort) }
                case .failure:
                    // Fallback to full restart if this graff build doesn't accept `/model`.
                    self.model = previous
                    let carried = self.session
                    self.shutDown()
                    self.resuming = carried
                    self.entries.append(Entry(kind: .note, text: "Now \(model.label)"))
                    self.start()
                }
            }
            return
        }

        let carried = session
        shutDown()
        resuming = carried
        entries.append(Entry(kind: .note, text: "Now \(model.label)"))
        start()
    }

    /// Starred model ids, persisted across launches (1:1 with NanoHarness favorites).
    private var cachedFavoriteModelIDs: Set<String> = Set(Store.settings.stringArray(forKey: "agent.favorites") ?? [])

    var favoriteModelIDs: Set<String> {
        cachedFavoriteModelIDs
    }

    var preferredEffort: String { prefs.agentEffort }

    func toggleFavorite(_ model: Model) {
        var list = Store.settings.stringArray(forKey: "agent.favorites") ?? []
        if let idx = list.firstIndex(of: model.id) {
            list.remove(at: idx)
            cachedFavoriteModelIDs.remove(model.id)
        } else {
            list.insert(model.id, at: 0)
            cachedFavoriteModelIDs.insert(model.id)
        }
        Store.settings.set(list, forKey: "agent.favorites")
        objectWillChange.send()
    }

    private func start() {
        guard prefs.usesAgent else { return }
        if nanoModel != nil {
            phase = .ready
            if let blocks = held {
                held = nil
                prompt(blocks)
            }
            return
        }
        let activeBackend = self.backend

        // 0 ms fast path: attach an already-warm worker from AgentEngine's pool
        // when we aren't resuming a specific older session ID.
        if resuming == nil, let warm = AgentEngine.shared.checkout(activeBackend, for: chatID, prefs: prefs) {
            attach(warm: warm)
            return
        }

        // If a background pre-warm for this backend is already mid-handshake,
        // wait for it to finish instead of spawning a duplicate subprocess!
        if resuming == nil, let pending = AgentEngine.shared.pendingWorker(for: activeBackend) {
            phase = .starting
            let generation = self.generation
            pending.waiters.append { [weak self] ok in
                guard let self, self.generation == generation, self.backend == activeBackend, self.phase == .starting, self.pipe == nil else { return }
                if ok, let warm = AgentEngine.shared.checkout(activeBackend, for: self.chatID, prefs: self.prefs) {
                    self.attach(warm: warm)
                } else {
                    self.startCold(activeBackend: activeBackend, generation: generation)
                }
            }
            return
        }

        phase = .starting
        let generation = self.generation
        startCold(activeBackend: activeBackend, generation: generation)
    }

    private func startCold(activeBackend: Backend, generation: UUID) {
        let custom = prefs.agentPath
        Task {
            // The browser's own tools first, so the file that tells the agent
            // where they are is there before it looks (see AgentTools.swift).
            if !(await AgentTools.shared.start()) {
                AgentTools.withdraw()
            }
            guard self.generation == generation, prefs.usesAgent else { return }
            if activeBackend == .graff { Agent.leaveKuriOut() }
            let resolved = await AgentEngine.shared.binary(for: activeBackend, customGraff: custom)
            let discovered = await AgentEngine.shared.discoverAll(customGraff: custom)
            guard self.generation == generation, prefs.usesAgent else { return }
            if !discovered.isEmpty { self.availableBackends = discovered }
            guard phase == .starting, pipe == nil else { return }
            guard let resolved else {
                phase = .missing
                return
            }
            launch(resolved.program, path: resolved.shellPath, backend: activeBackend)
        }
    }

    private func launch(_ program: URL, path: String?, backend activeBackend: Backend) {
        self.program = program
        let options = AgentEngine.Launch(prefs, backend: activeBackend)
        launchOptions = options
        var arguments = activeBackend.acpArguments
        if activeBackend == .graff, !prefs.agentModel.isEmpty {
            arguments += ["--model", prefs.agentModel]
        }
        let environment: [String: String]
        do {
            environment = try options.environment(for: program, path: path, model: prefs.agentModel)
        } catch {
            stumbled(Failure(code: 0, message: error.localizedDescription, billing: true))
            return
        }
        let pipe = AcpPipe(program: program, arguments: arguments, environment: environment, folder: Agent.folder)
        pipe.onMessage = { [weak self, weak pipe] message in
            guard let self, let pipe, self.pipe === pipe else { return }
            self.take(message)
        }
        pipe.onExit = { [weak self, weak pipe] status, said in
            guard let self, let pipe, self.pipe === pipe else { return }
            self.ended(status: status, said: said)
        }
        do {
            try pipe.start()
        } catch {
            phase = .broken("Couldn't run \(program.path): \(error.localizedDescription)")
            return
        }
        self.pipe = pipe
        call("initialize", [
            "protocolVersion": 1,
            "clientCapabilities": ["fs": [String: Any]()],
            "clientInfo": ["name": "browse", "title": "browse", "version": Updater.version],
        ]) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success: self.open()
            case .failure(let failure): self.stumbled(failure)
            }
        }
    }

    /// A session, in graff's own folder: the one being carried over if
    /// there is one, a new one otherwise. The first request that needs
    /// someone signed in — a graff with nobody signed in says so here.
    private func open() {
        let extra = launchOptions?.servers.map(\.acp) ?? []
        let params: [String: Any] = ["cwd": Agent.folder.path, "mcpServers": AgentTools.shared.acpServers + extra]
        if let carried = resuming {
            resuming = nil
            replaying = true
            var loading = params
            loading["sessionId"] = carried
            call("session/load", loading) { [weak self] result in
                guard let self else { return }
                self.replaying = false
                switch result {
                case .success(let value): self.opened(carried, value)
                case .failure(let failure):
                    if failure.signIn != nil || failure.billing {
                        self.stumbled(failure)
                    } else {
                        // A fresh session, told what was said in the old one.
                        var earlier = self.entries
                        if self.held != nil, earlier.last?.kind == .you { earlier.removeLast() }
                        self.lost = Agent.transcript(earlier)
                        self.open()
                    }
                }
            }
            return
        }
        call("session/new", params) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let value):
                guard let id = (value as? [String: Any])?["sessionId"] as? String else {
                    self.stumbled(Failure(code: 0, message: "graff opened no session"))
                    return
                }
                self.opened(id, value)
            case .failure(let failure):
                self.stumbled(failure)
            }
        }
    }

    private func opened(_ id: String, _ reply: Any) {
        session = id
        phase = .ready
        lastActive = Date()
        watchIdle()
        introduced = false
        // Discard cached session options even when this reply has no configOptions.
        effort = nil
        adopt(reply)
        // The level last chosen, where this model offers it.
        let wanted = prefs.agentEffort
        if let effort, !wanted.isEmpty, wanted != effort.current, effort.levels.contains(where: { $0.value == wanted }) {
            choose(effort: wanted)
        }
        if backend == .graff {
            listModels()
        } else {
            let savedModel = prefs.agentModel(for: backend.rawValue)
            if !savedModel.isEmpty,
               let match = models.first(where: { $0.id == savedModel || $0.acpValue == savedModel }),
               match != self.model {
                choose(match)
            }
        }
        if let blocks = held {
            held = nil
            prompt(blocks)
        }
    }

    /// Shared parser for `graff/models` used by both live sessions and
    /// `AgentEngine` background pre-warming.
    static func parseGraffModels(_ reply: [String: Any]) -> (models: [Model], current: Model?, serviceTier: ServiceTier) {
        let rows = reply["models"] as? [[String: Any]] ?? []
        var seen = Set<String>()
        var models: [Model] = rows.compactMap { row in
            guard row["authenticated"] as? Bool == true,
                  let provider = row["provider"] as? String, let name = row["name"] as? String,
                  !provider.isEmpty, !name.isEmpty
            else { return nil }
            let rawMaker = (row["maker"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let cost = (row["cost"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let separate = row["separateQuota"] as? Bool == true
            let billing = (cost == "plan" && separate) ? "plan*" : cost
            let effortLevels = (row["effortLevels"] as? [Any] ?? []).compactMap { $0 as? String }
            let fast = row["fastSupported"] as? Bool == true
            let ultrafast = row["ultrafastSupported"] as? Bool == true
            let serviceTiers = (row["serviceTiers"] as? [Any] ?? []).compactMap { $0 as? String }
            let model = Model(
                provider: provider,
                name: name,
                context: row["context"] as? Int ?? 0,
                rawMaker: rawMaker,
                billing: billing,
                effortLevels: effortLevels,
                fastSupported: fast,
                ultrafastSupported: ultrafast,
                serviceTiers: serviceTiers
            )
            guard model.talks else { return nil }
            return seen.insert(model.id).inserted ? model : nil
        }
        var currentModel: Model?
        var tier: ServiceTier = .standard
        if let current = reply["current"] as? [String: Any],
           let provider = current["provider"] as? String, let name = current["model"] as? String {
            let now = models.first { $0.provider == provider && $0.name == name } ?? Model(provider: provider, name: name)
            currentModel = now
            if let rawTier = current["serviceTier"] as? String, let parsed = ServiceTier(rawValue: rawTier) {
                tier = parsed
            } else if current["fast"] as? Bool == true {
                tier = .fast
            }
            models.removeAll { $0 == now }
            models.insert(now, at: 0)
        }
        return (models, currentModel, tier)
    }

    /// What graff can reach with the keys it has, for the picker, and which
    /// one it is on — graff's own `graff/models`, the catalog its `/models`
    /// prints.
    private func listModels(restoreSpeed: Bool = true) {
        call("graff/models", [:]) { [weak self] result in
            self?.receiveModels(result, restoreSpeed: restoreSpeed)
        }
    }

    private func receiveModels(_ result: Result<Any, Failure>, restoreSpeed: Bool = true) {
        guard case .success(let value) = result, let reply = value as? [String: Any] else { return }
        let parsed = Agent.parseGraffModels(reply)
        if let now = parsed.current {
            model = now
            if !applyingServiceTier {
                serviceTier = parsed.serviceTier
                if restoreSpeed { restoreServiceTier() }
            }
        }
        if !parsed.models.isEmpty {
            models = parsed.models
            AgentEngine.shared.saveCatalog(
                for: .graff,
                models: parsed.models,
                current: parsed.current ?? model,
                effort: effort,
                modelConfigID: nil
            )
        }
    }

    private func restoreServiceTier() {
        pendingServiceTier = nil
        if let wanted = ServiceTier(rawValue: prefs.agentServiceTier),
           model?.supportedServiceTiers.contains(wanted) == true,
           wanted != serviceTier {
            choose(serviceTier: wanted)
        }
    }

    /// Switches Codex / ChatGPT service tier (`Standard` / `Fast` / `Ultra Fast`)
    /// via graff's persistent `/fast` slash command without polluting the chat transcript.
    func choose(serviceTier tier: ServiceTier) {
        guard backend == .graff, nanoModel == nil else { return }
        if let model, !model.supportedServiceTiers.isEmpty, !model.supportedServiceTiers.contains(tier) {
            return
        }
        prefs.agentServiceTier = tier.rawValue
        guard tier != serviceTier || pendingServiceTier != nil else { return }
        serviceTier = tier
        if session == nil || prompting || phase == .working || applyingServiceTier {
            pendingServiceTier = tier
            return
        }
        applyServiceTierNow(tier)
    }

    private func applyServiceTierNow(_ tier: ServiceTier) {
        guard let session else {
            pendingServiceTier = tier
            return
        }
        pendingServiceTier = nil
        applyingServiceTier = true
        call("session/prompt", ["sessionId": session, "prompt": [["type": "text", "text": tier.slashCommand]]]) { [weak self] _ in
            guard let self else { return }
            self.applyingServiceTier = false
            if let next = self.pendingServiceTier {
                self.applyServiceTierNow(next)
            } else {
                // Confirm the actual tier without retrying a rejected selection.
                self.listModels(restoreSpeed: false)
            }
        }
    }

    /// A reasoning level, for the session graff has now. The model decides
    /// which there are; the choice is remembered for the next session.
    func choose(effort value: String) {
        if session == nil, pickerEffortLevels.contains(value) {
            objectWillChange.send()
            prefs.agentEffort = value
            return
        }
        guard let session, let effort, effort.levels.contains(where: { $0.value == value }) else { return }
        prefs.agentEffort = value
        guard value != effort.current else { return }
        self.effort?.current = value
        call("session/set_config_option", ["sessionId": session, "configId": effort.id, "value": value]) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let reply): self.adopt(reply)
            case .failure(let failure):
                self.effort?.current = effort.current
                self.entries.append(Entry(kind: .note, text: failure.message))
            }
        }
    }

    /// Shared parser for ACP `configOptions` (`thought_level` + `model`) and
    /// `models.availableModels`, used by both live sessions and `AgentEngine`.
    static func parseSessionOptions(_ reply: Any, backend: Backend) -> (
        effort: Effort?,
        hasConfigOptions: Bool,
        models: [Model],
        current: Model?,
        modelConfigID: String?
    ) {
        guard let dict = reply as? [String: Any] else {
            return (nil, false, [], nil, nil)
        }
        let hasConfig = dict["configOptions"] != nil
        let options = dict["configOptions"] as? [[String: Any]] ?? []

        var parsedEffort: Effort?
        if let option = options.first(where: {
            ($0["category"] as? String == "thought_level" || $0["id"] as? String == "thought_level")
                && ($0["type"] as? String ?? "select") == "select"
        }), let id = option["id"] as? String {
            let levels = (option["options"] as? [[String: Any]] ?? []).compactMap { choice -> (value: String, name: String)? in
                guard let value = choice["value"] as? String else { return nil }
                return (value, choice["name"] as? String ?? value.capitalized)
            }
            parsedEffort = levels.isEmpty ? nil : Effort(id: id, current: option["currentValue"] as? String ?? "", levels: levels)
        }

        guard backend != .graff else {
            return (parsedEffort, hasConfig, [], nil, nil)
        }

        let effortValues = parsedEffort?.levels.map(\.value) ?? []
        let fallbackProvider = backend.providerKey

        func makeACPModel(rawID: String, rawName: String?) -> Model {
            let trimmedName = rawName?.trimmingCharacters(in: .whitespacesAndNewlines)
            if backend == .opencode, let slash = rawID.firstIndex(of: "/") {
                let vendor = String(rawID[..<slash])
                let rest = String(rawID[rawID.index(after: slash)...])
                let cleanDisplay = trimmedName.flatMap { name -> String? in
                    if let s = name.firstIndex(of: "/") {
                        let tail = String(name[name.index(after: s)...])
                        return tail.isEmpty ? name : tail
                    }
                    return name.isEmpty ? nil : name
                }
                return Model(
                    provider: vendor,
                    name: rest,
                    displayName: cleanDisplay,
                    acpValue: rawID,
                    billing: "plan",
                    effortLevels: effortValues
                )
            }
            return Model(
                provider: fallbackProvider,
                name: rawID,
                displayName: (trimmedName?.isEmpty == false) ? trimmedName : nil,
                acpValue: rawID,
                billing: "plan",
                effortLevels: effortValues
            )
        }

        var parsedModels: [Model] = []
        var parsedCurrent: Model?
        var parsedConfigID: String?

        if let modelOpt = options.first(where: {
            ($0["category"] as? String == "model" || $0["id"] as? String == "model")
                && ($0["type"] as? String ?? "select") == "select"
        }), let configID = modelOpt["id"] as? String {
            parsedConfigID = configID
            let choices = modelOpt["options"] as? [[String: Any]] ?? []
            var seen = Set<String>()
            parsedModels = choices.compactMap { choice in
                guard let value = choice["value"] as? String, !value.isEmpty else { return nil }
                let m = makeACPModel(rawID: value, rawName: choice["name"] as? String)
                return seen.insert(m.id).inserted ? m : nil
            }
            if let currentValue = modelOpt["currentValue"] as? String, !currentValue.isEmpty {
                let now = parsedModels.first { $0.acpValue == currentValue } ?? makeACPModel(rawID: currentValue, rawName: nil)
                parsedCurrent = now
                parsedModels.removeAll { $0 == now }
                parsedModels.insert(now, at: 0)
            } else {
                parsedCurrent = parsedModels.first
            }
        } else if let modelsObj = dict["models"] as? [String: Any],
                  let available = modelsObj["availableModels"] as? [[String: Any]] {
            var seen = Set<String>()
            parsedModels = available.compactMap { row in
                guard let modelId = row["modelId"] as? String, !modelId.isEmpty else { return nil }
                let m = makeACPModel(rawID: modelId, rawName: row["name"] as? String)
                return seen.insert(m.id).inserted ? m : nil
            }
            if let currentID = modelsObj["currentModelId"] as? String, !currentID.isEmpty {
                let now = parsedModels.first { $0.acpValue == currentID } ?? makeACPModel(rawID: currentID, rawName: nil)
                parsedCurrent = now
                parsedModels.removeAll { $0 == now }
                parsedModels.insert(now, at: 0)
            } else {
                parsedCurrent = parsedModels.first
            }
        }

        return (parsedEffort, hasConfig, parsedModels, parsedCurrent, parsedConfigID)
    }

    /// Session options from opening a session or changing one: `thought_level`
    /// for all ACP backends, plus standard ACP `model` configOptions /
    /// `models.availableModels` for non-graff backends.
    private func adopt(_ reply: Any) {
        let parsed = Agent.parseSessionOptions(reply, backend: backend)
        if let e = parsed.effort {
            effort = e
        } else if parsed.hasConfigOptions {
            effort = nil
        }
        guard backend != .graff else { return }
        if parsed.modelConfigID != nil || !parsed.models.isEmpty {
            modelConfigID = parsed.modelConfigID
        }
        if let cur = parsed.current {
            model = cur
        }
        if !parsed.models.isEmpty {
            models = parsed.models
            AgentEngine.shared.saveCatalog(
                for: backend,
                models: parsed.models,
                current: parsed.current ?? model,
                effort: effort,
                modelConfigID: modelConfigID
            )
        }
    }

    /// A page graff read through the browser's tools, named in the column.
    func saw(_ url: URL, title: String) {
        entries.append(Entry(kind: .page, text: title, key: url.absoluteString))
    }

    /// What was said, with pages read one after another kept together, so
    /// the column can draw them as one card.
    static func grouped(_ entries: [Entry]) -> [[Entry]] {
        var runs: [[Entry]] = []
        for entry in entries {
            if entry.kind == .page, runs.last?.last?.kind == .page {
                runs[runs.count - 1].append(entry)
            } else {
                runs.append([entry])
            }
        }
        return runs
    }

    private func stumbled(_ failure: Failure) {
        if failure.billing {
            billingIssue = true
            billingRetry = held
            held = nil
            queueHeld = !queue.isEmpty
            stumble = failure.message
            outcome = .interrupted(failure.message)
            phase = .broken(failure.message)
            keep()
            return
        }
        if let target = failure.signIn {
            phase = .signedOut(target)
            held = nil
            return
        }
        phase = .broken(failure.message)
    }

    private func ended(status: Int32, said: String) {
        pipe = nil
        session = nil
        asking = nil
        owed = [:]
        prompting = false
        replaying = false
        let why = said.isEmpty ? "graff stopped (status \(status))." : said
        let error = failure(code: Int(status), message: why)
        fail(error)
        if case .signedOut = phase { return }
        if phase == .missing { return }
        stumbled(error)
        stumble = why
        keep()
    }

    // The sign-in page can open in a new Browse tab. Keep the original
    // conversation alive until graff finishes handling the callback.
    @Published private(set) var chatGPTLogin: Process? {
        didSet { if chatGPTLogin == nil { retryTabSwitch() } }
    }
    @Published private(set) var loginFailed = false

    func signIn() {
        guard let target = taskState.signIn else { return }
        switch target {
        case .codeGraff:
            guard let browser = AgentTools.shared.browser else { return }
            ModelBilling.shared.signIn(show: { browser.open($0, foreground: true) }, done: { [weak self] in
                if self?.phase == .signedOut(.codeGraff) { self?.reconnect() }
            })
        case .chatGPT:
            guard backend == .graff, let program, chatGPTLogin == nil else { return }
            let process = Process()
            let output = Pipe()
            process.executableURL = program
            process.arguments = ["login", "chatgpt-new"]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch {
                loginFailed = true
                return
            }
            loginFailed = false
            chatGPTLogin = process
            Task { [weak self] in
                let confirmed = await Task.detached {
                    AgentSignIn.confirmedChatGPTLogin(process, output: output.fileHandleForReading)
                }.value
                guard let self, self.chatGPTLogin === process else { return }
                self.chatGPTLogin = nil
                guard confirmed else { self.loginFailed = true; return }
                self.reconnect()
            }
        }
    }

    func cancelSignIn() {
        if let process = chatGPTLogin {
            chatGPTLogin = nil
            if process.isRunning { process.terminate() }
        }
        if loginFailed { loginFailed = false }
    }

    /// `graff login`, in Terminal, for the providers graff signs in to
    /// itself — Codex, Kimi and the rest. A .command file opens there on its
    /// own, without the browser needing leave to drive Terminal.
    func loginInTerminal() {
        Task {
            let program: URL?
            if let cached = await AgentEngine.shared.binary(for: .graff, customGraff: prefs.agentPath)?.program {
                program = cached
            } else {
                program = await Agent.locate(custom: prefs.agentPath)?.program
            }
            guard let found = program else {
                phase = .missing
                return
            }
            let script = FileManager.default.temporaryDirectory.appendingPathComponent("graff-login.command")
            let body = """
            #!/bin/sh
            clear
            \(Agent.quoted(found.path)) login
            """
            do {
                try body.write(to: script, atomically: true, encoding: .utf8)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
            } catch {
                return
            }
            NSWorkspace.shared.open(script)
        }
    }

    /// Whether graff is running now, rather than waiting to be asked.
    var started: Bool { pipe != nil }

    // MARK: - talking

    var canPickFrontendElement: Bool {
        frontend?.html != nil && prefs.agentFrontends && !waitingForTab && !writeMode &&
            phase != .working && !prompting && held == nil && readingPrompts == 0 && asking == nil &&
            composer.editingQueueID == nil && comparison == nil
    }

    /// A selector belongs to a particular reply, even when the next version
    /// looks identical. Never apply a queued edit or retry to its replacement.
    private func currentTarget(_ target: FrontendTarget) -> Bool {
        prefs.agentFrontends && entries.last(where: { $0.kind == .reply && $0.frontend == true })?.id == target.revision
    }

    /// Earlier user prompts in this conversation, oldest first (deduplicating
    /// consecutive repeats), for NanoHarness ↑/↓ prompt recall.
    var sessionPrompts: [String] {
        var out: [String] = []
        for entry in entries where entry.kind == .you {
            let trimmed = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, out.last != trimmed else { continue }
            out.append(trimmed)
        }
        return out
    }

    /// What was typed. An answer, if graff is waiting on one; otherwise a
    /// prompt, with the page as an embedded resource — graff's way of taking
    /// a document along with the words.
    func send(page tab: Tab?, frontend: Bool = false) {
        if composer.editingQueueID != nil {
            commitQueueEdit()
            return
        }
        guard prefs.usesAgent, !waitingForTab, chatGPTLogin == nil else { return }
        if phase == .asleep || phase == .starting {
            guard readingPrompts == 0, held == nil else { return }
        }
        let comparison = self.comparison
        let tab = pinned ?? (comparison == nil ? tab : nil)
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let images = pendingImages
        guard !text.isEmpty || !images.isEmpty else { return }
        if nanoModel != nil && !images.isEmpty {
            AgentTools.shared.browser?.announce(NanoAttention.Problem.textOnly.rawValue)
            return
        }
        if !text.isEmpty, let details = AgentFeedbackDraft.command(text), let browser = AgentTools.shared.browser {
            draft = ""
            browser.reportAgentProblem(details)
            return
        }
        if let asking, asking.isQuestion {
            guard !text.isEmpty else { return }
            draft = ""
            entries.append(Entry(kind: .you, text: text, guideID: activeGuide?.rawValue))
            respond(asking, text: text)
            return
        }
        guard checkAttachments() else { return }
        let build = frontend && prefs.agentFrontends && comparison == nil
        if build, self.frontend?.picking == true {
            AgentTools.shared.browser?.announce("Select an element or press Escape before sending")
            return
        }
        let target = build ? self.frontend?.target : nil
        if let target, !currentTarget(target) {
            AgentTools.shared.browser?.announce("The preview changed. Select the element again.")
            return
        }
        let words = build ? FrontendSession.prompt(text, target: target) : text
        guard Agent.wire((passage?.blocks ?? []) + [["type": "text", "text": words]]) < Agent.longestLine - (passage == nil ? 0 : 16_000) else {
            entries.append(Entry(kind: .note, text: "That's too long to send in one message"))
            return
        }
        draft = ""
        if self.frontend?.inline == true {
            self.frontend?.designNext = false
            self.frontend?.missingDocument = false
        }
        if target != nil { self.frontend?.target = nil }
        writeMode = false
        let excerpt = passage
        passage = nil
        clearImages()
        let extras = mentionedTabs
        clearMentionedTabs()
        let hist = mentionedHistory
        clearMentionedHistory()
        // Mid-turn, it waits its turn.
        if phase == .working || prompting {
            queue.append(Queued(text: text, tab: tab, passage: excerpt, mentioned: extras, history: hist,
                                images: images, comparison: comparison, frontend: build, frontendTarget: target))
            return
        }
        queueHeld = false
        submit(text, page: tab, passage: excerpt, mentioned: extras, history: hist, images: images,
               comparison: comparison, frontend: build, target: target)
    }

    /// Re-sends an earlier user prompt without discarding anything the user
    /// currently has typed in the composer.
    func resend(_ text: String, page tab: Tab?, frontend: Bool = false, target: FrontendTarget? = nil) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, prefs.usesAgent, !waitingForTab, chatGPTLogin == nil, phase != .working,
              !prompting, held == nil, readingPrompts == 0 else { return }
        if ComparisonPages.criteria(in: trimmed) != nil {
            guard draft.isEmpty else {
                entries.append(Entry(kind: .note, text: "Finish your draft before retrying this comparison."))
                return
            }
            draft = trimmed
            choosingComparison = true
            return
        }
        if let target, !currentTarget(target) {
            AgentTools.shared.browser?.announce("The preview changed. Select the element again.")
            return
        }
        submit(trimmed, page: pinned ?? tab, frontend: frontend && prefs.agentFrontends, target: target)
    }

    /// NanoHarness ⌘↩ shortcut:
    /// - Editing a queued item → save back to queue.
    /// - Empty draft while queued items exist → interrupt and send newest queued item now.
    /// - Non-empty draft while working → interrupt current turn and send this immediately.
    /// - Otherwise → standard send.
    func sendInterrupt(page tab: Tab?, frontend: Bool = false) {
        if nanoModel != nil && !pendingImages.isEmpty {
            AgentTools.shared.browser?.announce(NanoAttention.Problem.textOnly.rawValue)
            return
        }
        if composer.editingQueueID != nil {
            commitQueueEdit()
            return
        }
        guard !waitingForTab else { return }
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty && pendingImages.isEmpty {
            if frontend, self.frontend?.target != nil || self.frontend?.picking == true { return }
            if let newest = queue.last { sendNow(newest.id) }
            return
        }
        if (phase == .working || prompting), asking?.isQuestion != true {
            guard prefs.usesAgent, checkAttachments() else { return }
            if frontend, self.frontend?.target != nil || self.frontend?.picking == true {
                AgentTools.shared.browser?.announce("Wait for the preview to finish before editing an element")
                return
            }
            let comparison = self.comparison
            let targetTab = pinned ?? (comparison == nil ? tab : nil)
            let excerpt = passage
            let images = pendingImages
            let extras = mentionedTabs
            let hist = mentionedHistory
            draft = ""
            if self.frontend?.inline == true { self.frontend?.designNext = false }
            writeMode = false
            passage = nil
            clearImages()
            clearMentionedTabs()
            clearMentionedHistory()
            let item = Queued(text: trimmed, tab: targetTab, passage: excerpt, mentioned: extras, history: hist,
                              images: images, comparison: comparison, frontend: frontend && prefs.agentFrontends && comparison == nil)
            queue.insert(item, at: 0)
            queueHeld = false
            if let asking { answer(asking, with: nil) }
            if nanoModel != nil { cancelNanoTurn() }
            else if let session { notify("session/cancel", ["sessionId": session]) }
            return
        }
        send(page: tab, frontend: frontend)
    }

    private func submit(
        _ text: String,
        page tab: Tab?,
        passage: AgentPassage? = nil,
        mentioned attachments: [Tab] = [],
        history: [HistoryMention] = [],
        images: [PastedImage] = [],
        comparison: ComparisonPages? = nil,
        frontend: Bool = false,
        target: FrontendTarget? = nil
    ) {
        // Graff's credential commands can replace a running worker's key
        // independently of the account shown here. Keep keys out of chats.
        if backend == .graff, nanoModel == nil,
           text.lowercased().firstMatch(of: #/^\s*\/(key(\s|$)|login\s+(codegraff|graff)(\s|$))/#) != nil {
            entries.append(Entry(kind: .note, text: "Manage CodeGraff access in Settings › Agent › Model billing. Use Terminal for other provider keys."))
            queueHeld = !queue.isEmpty
            return
        }
        billingIssue = false
        billingRetry = nil
        // Classify only the outgoing request, never drafts, attachments or
        // page text. A queued follow-up gets its own choice on dispatch.
        let guide: BrowseGuide? = guidesEnabled ? (frontend ? .muse : BrowseGuide.matching(text)) : nil
        let generation = self.generation
        // The current page can also be an explicit mention. Read it once,
        // but keep that requirement even if this message waited in the queue.
        let mentioned = attachments.filter { $0 !== tab }
        let pageRequired = attachments.contains { $0 === tab }
        let skillExpansion = DiaSkill.expand(text, customTasks: prefs.agentTasks ? tasks.all : [])
        let wireText = frontend ? FrontendSession.prompt(text, target: target) : (skillExpansion?.prompt ?? text)
        let pageTitle = tab.flatMap { tab -> String? in
            guard !tab.isBlank else { return nil }
            return tab.title.isEmpty ? (tab.address?.host() ?? "This page") : tab.title
        }
        let extraTitles = mentioned.compactMap { extra -> String? in
            guard !extra.isBlank else { return nil }
            return extra.title.isEmpty ? (extra.address?.host() ?? "Tab") : extra.title
        } + history.map(\.title)
        let displayPage: String? = {
            let names = ([pageTitle].compactMap { $0 }) + extraTitles.map { "@\($0)" }
            return names.isEmpty ? nil : names.joined(separator: " · ")
        }()
        lastActive = Date()
        if let chatID {
            // Reading an archived chat leaves it filed. A new turn brings it back.
            chats.archive(chatID, false)
            chats.markUnread(chatID, false)
        } else {
            chatID = UUID()
        }
        let entry = Entry(kind: .you, text: text, guideID: guide?.rawValue, page: displayPage, passage: passage,
                          images: images.isEmpty ? nil : images, frontend: frontend ? true : nil, frontendTarget: target)
        entries.append(entry)
        outcome = nil
        nanoCancelled = false
        keep()
        if phase == .ready { phase = .working }
        readingPrompts += 1
        Task {
            defer {
                readingPrompts -= 1
                retryTabSwitch()
            }
            var page: (address: String, title: String, text: String, tab: String)?
            if let tab, comparison?.matches(tab) != false { page = await Agent.read(tab, required: pageRequired) }
            var extras: [(address: String, title: String, text: String, tab: String)] = []
            for extra in mentioned {
                if comparison?.matches(extra) == false { break }
                guard let read = await Agent.read(extra, required: true) else { break }
                extras.append(read)
            }
            guard self.generation == generation, prefs.usesAgent else { return }
            // Navigation can race an asynchronous WebKit read. Never forward
            // partial results or content from a replacement document.
            if let comparison {
                let tabs = [tab].compactMap { $0 } + mentioned
                guard comparison.matches(tabs), extras.count == mentioned.count, tab == nil || page != nil else {
                    if phase == .working { phase = .ready }
                    queueHeld = !queue.isEmpty
                    entries.append(Entry(kind: .note, text: "A page changed while reading. Nothing sent. Retry to choose pages again."))
                    keep()
                    return
                }
            } else if extras.count != mentioned.count || (pageRequired && page == nil) {
                // A tab can close or go to sleep while WebKit reads another.
                // Keep this message without replacing a newly typed draft.
                if phase == .working { phase = .ready }
                entries.removeAll { $0.id == entry.id }
                queue.insert(Queued(text: text, tab: tab, passage: passage, mentioned: attachments,
                                    history: history, images: images, frontend: frontend, frontendTarget: target), at: 0)
                queueHeld = true
                entries.append(Entry(kind: .note, text: "A mentioned tab became unavailable. Nothing sent. Open it and choose Send next, or remove the queued message."))
                keep()
                return
            }
            var blocks = Agent.blocks(
                wireText,
                page: page,
                extras: extras,
                history: history,
                passage: passage,
                images: images,
                only: self.pinned != nil && tab === self.pinned
            )
            if let guide {
                blocks.insert(["type": "text", "text": guide.instructions], at: 0)
            }
            switch phase {
            case .ready, .working:
                prompt(blocks)
            case .asleep, .starting:
                held = blocks
                wake()
            default:
                entries.append(Entry(kind: .note, text: "graff isn't running"))
            }
        }
    }

    /// A change of payer affects the next actual dispatch. A queued turn
    /// takes this path too, after its predecessor and its tools have finished.
    private func relaunchForBilling(_ blocks: [[String: Any]]) {
        let carried = lost == nil ? (session ?? chats.all.first(where: { $0.id == chatID })?.session) : nil
        shutDown()
        resuming = carried
        held = blocks
        start()
    }

    func retryBilling() {
        guard billingIssue, !prompting, !waitingForTab, prefs.usesAgent,
              phase != .starting, phase != .working, nanoModel == nil, backend == .graff else { return }
        billingIssue = false
        guard let blocks = billingRetry else { reconnect(); return }
        billingRetry = nil
        outcome = nil
        stumble = nil
        if needsBillingReload || session == nil { relaunchForBilling(blocks) }
        else { prompt(blocks) }
    }

    private func prompt(_ request: [[String: Any]]) {
        if needsBillingReload {
            relaunchForBilling(request)
            return
        }
        guard session != nil || nanoModel != nil else {
            held = request
            return
        }
        var credentials: [String: String] = [:]
        if backend == .graff, nanoModel == nil, ModelBilling.shared.hasSelection {
            do {
                try ModelBilling.shared.apply(to: &credentials, model: prefs.agentModel)
            } catch {
                held = request
                stumbled(Failure(code: 0, message: error.localizedDescription, billing: true))
                return
            }
            if let key = credentials["CODEGRAFF_API_KEY"], pipe?.usesModelKey(key) != true {
                relaunchForBilling(request)
                return
            }
        }
        let lease = ModelBilling.shared.hold(credentials["CODEGRAFF_API_KEY"])
        phase = .working
        prompting = true
        turnBilling = nanoModel == nil && prefs.agentJev ? Jev.Billing() : nil
        turnTools.removeAll()
        var blocks = request
        if let lost, nanoModel == nil {
            self.lost = nil
            blocks.insert(["type": "text", "text": "Earlier in this conversation, before you were restarted:\n\n" + lost], at: 0)
        }
        if !introduced && nanoModel == nil {
            introduced = true
            var intro = Agent.introduction
            if backend == .graff {
                intro += " For research with several distinct stages, use `todo_write` if available to keep a short checklist current as you work. Skip it for simple lookups."
            }
            let memory = prefs.agentMemory.trimmingCharacters(in: .whitespacesAndNewlines)
            if !memory.isEmpty {
                let cappedMemory = memory.count > 8_000 ? String(memory.prefix(8_000)) + "\n…" : memory
                intro += "\n\nUser's personal preferences and memory (always honor these):\n" + cappedMemory
            }
            blocks.insert(["type": "text", "text": intro], at: 0)
        }
        let firstReply = entries.count
        let building = entries.last(where: { $0.kind == .you })?.frontend == true
        let finish: (Result<Any, Failure>) -> Void = { [weak self] result in
            defer { _ = lease }
            guard let self else { return }
            self.flushFlow()
            self.prompting = false
            self.turnBilling = nil
            if self.phase == .working { self.phase = .ready }
            self.asking = nil
            switch result {
            case .success(let value):
                let reason = (value as? [String: Any])?["stopReason"] as? String
                if reason == "cancelled" {
                    self.entries.append(Entry(kind: .note, text: "Stopped"))
                } else if reason == "max_turn_requests" {
                    self.entries.append(Entry(kind: .note, text: "Stopped at its limit for one turn"))
                }
                self.settle(reason == "end_turn")
                if building, reason == "end_turn" { self.finishFrontend(since: firstReply) }
                self.stumble = nil
                self.outcome = reason == "end_turn" ? .finished : .stopped
            case .failure(let failure):
                self.settle(false)
                self.queueHeld = !self.queue.isEmpty
                if failure.billing {
                    self.billingIssue = true
                    self.billingRetry = request
                    self.stumble = failure.message
                    self.outcome = .interrupted(failure.message)
                } else if let target = failure.signIn {
                    self.phase = .signedOut(target)
                    self.outcome = .signIn(target)
                    self.stumble = target.title
                } else if failure.code != -1 {
                    self.outcome = .interrupted(failure.message)
                    self.entries.append(Entry(kind: .note, text: failure.message))
                    self.stumble = failure.message
                }
            }
            self.keep()
            if let pendingTier = self.pendingServiceTier, !self.prompting, self.phase == .ready {
                self.applyServiceTierNow(pendingTier)
            }
            self.sendQueued()
        }
        if let nanoModel {
            promptNanoAttention(nanoModel, blocks: blocks, finish: finish)
        } else if let session {
            call("session/prompt", ["sessionId": session, "prompt": blocks], then: finish)
        }
    }

    private func cancelNanoTurn() {
        nanoCancelled = true
        nanoRequest?.cancel()
    }

    func nanoPreferenceChanged() {
        if !prefs.agentNanoAttention, nanoModel != nil, phase == .working { stop() }
        refreshNanoAttention()
    }

    private func promptNanoAttention(_ id: String, blocks: [[String: Any]],
                                     finish: @escaping (Result<Any, Failure>) -> Void) {
        let turn = generation
        let history = Agent.transcript(Array(entries.dropLast()))
        Task {
            defer { if generation == turn { nanoRequest = nil } }
            do {
                guard prefs.agentNanoAttention else { throw NanoAttention.Problem.disabled }
                let words = try NanoAttention.prompt(blocks, history: history)
                let bridge = try await NanoAttention.connect()
                guard generation == turn else { return }
                guard !nanoCancelled, prefs.agentNanoAttention else { throw CancellationError() }
                nanoRequest = bridge
                let reply = try await bridge.ask(model: id, prompt: words)
                guard generation == turn else { return }
                guard !nanoCancelled else { throw CancellationError() }
                entries.append(Entry(kind: .reply, text: reply))
                finish(.success(["stopReason": "end_turn"]))
            } catch is CancellationError {
                if generation == turn { finish(.success(["stopReason": "cancelled"])) }
            } catch {
                guard generation == turn else { return }
                nanoModels = []
                nanoStatus = error.localizedDescription
                finish(.failure(Failure(code: 0, message: error.localizedDescription)))
            }
        }
    }

    /// Keep the last working version while a revision streams or fails.
    private func finishFrontend(since start: Int) {
        guard let i = entries.indices.last(where: { $0 >= start && entries[$0].kind == .reply }) else {
            frontend?.missingDocument = true
            return
        }
        let embedded = FrontendDocument.html(in: entries[i].text)
        guard let html = embedded ?? writtenFrontend(since: start, reply: i) else {
            frontend?.missingDocument = FrontendDocument.startsPage(entries[i].text)
            return
        }
        attachFrontend(html, to: i, snapshot: embedded == nil)
    }

    private func attachFrontend(_ html: String, to index: Int, snapshot: Bool) {
        var reply = entries[index]
        reply.frontendHTML = snapshot ? html : nil
        reply.frontend = true
        entries[index] = reply
        if let preview = frontend {
            frontend = FrontendSession(html: html, revision: reply.id, inline: preview.inline,
                                       designNext: preview.designNext)
        }
    }

    /// Some agents write a complete page and return a report instead of code.
    /// Only a successful write in this specific design turn can supply its page.
    private func writtenFrontend(since start: Int, reply: Int) -> String? {
        guard prefs.agentFrontends, start > 0, entries[start - 1].kind == .you,
              entries[start - 1].frontend == true, reply == entries.indices.last else { return nil }
        let paths = entries[start..<reply].compactMap { entry -> String? in
            guard entry.kind == .tool, entry.status == "completed", let step = entry.step,
                  step.kind == .write || step.kind == .edit else { return nil }
            return step.detail
        }
        return FrontendDocument.writtenPage(paths, in: Agent.folder,
                                            from: entries[start - 1].at, through: entries[reply].until)
    }

    /// An explicit request to open a preview can recover an older completed
    /// design turn. Resuming the conversation alone never reads a local file.
    func recoverFrontend() {
        guard !prompting, phase != .working, outcome == .finished || outcome == nil,
              let question = entries.lastIndex(where: { $0.kind == .you }),
              let reply = entries.indices.last, entries[reply].kind == .reply,
              entries[reply].frontend != true,
              let html = writtenFrontend(since: question + 1, reply: reply) else { return }
        attachFrontend(html, to: reply, snapshot: true)
        keep()
    }

    // MARK: - the queue

    private func checkQueuedAttachments(_ item: Queued) -> Bool {
        if let target = item.frontendTarget, !currentTarget(target) {
            entries.append(Entry(kind: .note, text: "The queued edit refers to an older preview. Remove it and select the element again."))
            return false
        }
        guard let comparison = item.comparison else { return checkMentions(item.mentioned, queued: true) }
        guard comparison.matches(item.mentioned) else {
            entries.append(Entry(kind: .note, text: "A queued comparison changed. Remove it and choose the pages again."))
            return false
        }
        return true
    }

    /// The next queued message, once a turn is over — unless it ended by
    /// hand, or badly, or graff is waiting on an answer.
    private func sendQueued() {
        guard !queueHeld, !prompting, asking == nil, phase == .ready, !queue.isEmpty else { return }
        let first = queue[0]
        guard checkQueuedAttachments(first) else {
            queueHeld = true
            return
        }
        queue.removeFirst()
        submit(first.text, page: first.tab, passage: first.passage, mentioned: first.mentioned,
               history: first.history, images: first.images, comparison: first.comparison,
               frontend: first.frontend, target: first.frontendTarget)
    }

    /// Harness's Send now: this one goes next, and the turn under way is
    /// stopped so it can.
    func sendNow(_ id: Queued.ID) {
        guard let index = queue.firstIndex(where: { $0.id == id }) else { return }
        // Don't cancel a live turn for a follow-up that can't run yet.
        if prompting || phase == .working, !checkQueuedAttachments(queue[index]) { return }
        let item = queue.remove(at: index)
        queue.insert(item, at: 0)
        queueHeld = false
        if prompting || phase == .working {
            if let asking { answer(asking, with: nil) }
            if nanoModel != nil { cancelNanoTurn() }
            else if let session { notify("session/cancel", ["sessionId": session]) }
        } else {
            sendQueued()
        }
    }

    /// NanoHarness inline queue editing: opens the queued row in the composer
    /// while keeping the row visible as "Editing in composer".
    func edit(_ id: Queued.ID) {
        if composer.editingQueueID == id { return }
        if composer.editingQueueID != nil { cancelQueueEdit() }
        guard let item = queue.first(where: { $0.id == id }) else { return }
        if frontend?.picking == true { frontend?.picking = false }
        savedDraftBeforeQueueEdit = draft
        composer.editingQueueID = id
        draft = item.text
    }

    func commitQueueEdit() {
        guard let id = composer.editingQueueID else { return }
        let edited = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if let index = queue.firstIndex(where: { $0.id == id }) {
            if edited.isEmpty {
                queue.remove(at: index)
            } else {
                queue[index].text = edited
            }
        }
        composer.editingQueueID = nil
        draft = savedDraftBeforeQueueEdit ?? ""
        savedDraftBeforeQueueEdit = nil
        moveDraft(to: AgentTools.shared.browser?.conversationOwner)
    }

    func cancelQueueEdit() {
        guard composer.editingQueueID != nil else { return }
        composer.editingQueueID = nil
        draft = savedDraftBeforeQueueEdit ?? ""
        savedDraftBeforeQueueEdit = nil
        moveDraft(to: AgentTools.shared.browser?.conversationOwner)
    }

    func unqueue(_ id: Queued.ID) {
        if composer.editingQueueID == id { cancelQueueEdit() }
        queue.removeAll { $0.id == id }
        if queue.isEmpty { queueHeld = false }
    }

    /// Explicitly release a held queue after Stop/Reconnect and send the next item.
    func resumeHeldQueue() {
        guard queueHeld, !prompting, asking == nil, phase == .ready, !queue.isEmpty else { return }
        queueHeld = false
        sendQueued()
    }

    /// Discard every waiting queued message and cancel any active inline queue edit.
    func clearQueued() {
        if composer.editingQueueID != nil { cancelQueueEdit() }
        queue.removeAll()
        queueHeld = false
    }

    /// The turn is over: anything still spinning has finished, or never will.
    private func settle(_ finished: Bool) {
        turnTools.removeAll()
        for index in entries.indices where entries[index].kind == .tool
            && (entries[index].status == "pending" || entries[index].status == "in_progress") {
            entries[index].status = finished ? "completed" : "failed"
        }
    }

    /// Esc for graff: the turn ends at its next step. A question it was
    /// waiting on goes unanswered.
    func stop() {
        if nanoModel != nil {
            if !queue.isEmpty { queueHeld = true }
            cancelNanoTurn()
            return
        }
        if !queue.isEmpty { queueHeld = true }
        if let asking { answer(asking, with: nil) }
        guard let session else { return }
        notify("session/cancel", ["sessionId": session])
    }

    func answer(_ ask: Ask, with option: Ask.Option?, preserveDraft: Bool = false) {
        guard asking?.id == ask.id else { return }
        switch ask.wants {
        case .permission(let request):
            asking = nil
            let outcome: [String: Any] = option.map { ["outcome": "selected", "optionId": $0.id] }
                ?? ["outcome": "cancelled"]
            reply(to: request, result: ["outcome": outcome])
        case .question:
            if let option { entries.append(Entry(kind: .you, text: option.name, guideID: activeGuide?.rawValue)) }
            respond(ask, text: option?.name, preserveDraft: preserveDraft)
        }
    }

    /// A question answered in words, or left — `session/answer` either way,
    /// or graff's turn waits for ever.
    private func respond(_ ask: Ask, text: String?, preserveDraft: Bool = false) {
        asking = nil
        if !preserveDraft { moveDraft(to: AgentTools.shared.browser?.conversationOwner) }
        guard let session else { return }
        notify("session/answer", ["sessionId": session, "text": text ?? "", "cancelled": text == nil])
    }

    // MARK: - what graff says

    private func take(_ message: [String: Any]) {
        lastActive = Date()
        let method = message["method"] as? String
        let id = message["id"]
        if let method, let id, !(id is NSNull) {
            asked(method, id: id, params: message["params"] as? [String: Any] ?? [:])
        } else if let method {
            guard method == "session/update", !replaying,
                  let params = message["params"] as? [String: Any],
                  let update = params["update"] as? [String: Any]
            else { return }
            if let session, let from = params["sessionId"] as? String, from != session { return }
            if applyingServiceTier || suppressingControlOutput {
                // Still adopt effort/config changes emitted by live `/model` or `/fast`.
                if update["sessionUpdate"] as? String == "config_option_update" {
                    updated(update)
                }
                return
            }
            updated(update)
        } else if let id = Agent.number(id), let answer = waiting.removeValue(forKey: id) {
            if let error = message["error"] as? [String: Any] {
                answer(.failure(failure(code: Agent.number(error["code"]) ?? 0,
                                        message: error["message"] as? String ?? "graff refused",
                                        data: error["data"] as? [String: Any])))
            } else {
                answer(.success(message["result"] ?? NSNull()))
            }
        }
    }

    private func updated(_ update: [String: Any]) {
        let updateKind = update["sessionUpdate"] as? String
        if updateKind != "agent_message_chunk" && updateKind != "agent_thought_chunk" {
            lastStreamAt = Date()
        }
        switch updateKind {
        case "agent_message_chunk":
            flow(.reply, Agent.text(update["content"]))
        case "agent_thought_chunk":
            // These graff routes forward Responses reasoning_summary_text.
            // Other ACP backends use the same event for different content.
            guard backend == .graff, nanoModel == nil,
                  model?.provider == "codex" || model?.provider == "chatgpt-new",
                  let block = update["content"] as? [String: Any], block["type"] as? String == "text",
                  let text = block["text"] as? String else {
                if Date().timeIntervalSince(lastStreamAt) >= 0.25 { lastStreamAt = Date() }
                return
            }
            flow(.thought, text)
        case "tool_call":
            flushFlow()
            let key = update["toolCallId"] as? String ?? ""
            let title = update["title"] as? String ?? "Working"
            // graff finding and unfolding its own tools: its business, not
            // something done.
            if Agent.plumbing.contains(title) { return }
            let status = update["status"] as? String ?? "pending"
            let act = update["kind"] as? String ?? ""
            let index: Int
            if !key.isEmpty, let id = turnTools[key], let found = entries.lastIndex(where: { $0.id == id }) {
                index = found
                entries[index].text = title
                entries[index].status = status
                if !act.isEmpty { entries[index].act = act }
            } else {
                entries.append(Entry(kind: .tool, text: title, key: key, status: status, act: act))
                index = entries.count - 1
                turnTools[key] = entries[index].id
            }
            entries[index].step = Steps.typed(update)
            took(update, into: index)
        case "tool_call_update":
            let key = update["toolCallId"] as? String ?? ""
            guard let id = turnTools[key], let index = entries.lastIndex(where: { $0.id == id }) else { return }
            entries[index].until = Date()
            if let status = update["status"] as? String { entries[index].status = status }
            if let title = update["title"] as? String, !title.isEmpty { entries[index].text = title }
            // Only an update that says something about the call's shape
            // re-types it, as Harness does: a completion that carries only
            // the result keeps the Run a Run.
            if Steps.reshapes(update) {
                var merged = update
                if merged["kind"] == nil, !entries[index].act.isEmpty { merged["kind"] = entries[index].act }
                if merged["title"] == nil { merged["title"] = entries[index].text }
                let revised = Steps.typed(merged)
                // A title-only completion has no query or progress of its own.
                if let prior = entries[index].step, prior.isWebSearch || prior.progress != nil,
                   update["rawInput"] == nil, update["kind"] == nil || revised.name == prior.name {
                    entries[index].step = prior
                } else {
                    entries[index].step = revised
                }
            }
            took(update, into: index)
        case "plan":
            flushFlow()
            // No id of its own on the wire: one plan per turn, refreshed in
            // place, as Harness keeps it under one id.
            let items = Steps.plan(update)
            let turn = entries.lastIndex { $0.kind == .you } ?? -1
            if let index = entries.lastIndex(where: { $0.kind == .plan }), index > turn {
                entries[index].todo = items
                entries[index].until = Date()
            } else {
                var plan = Entry(kind: .plan, text: "Todo")
                plan.todo = items
                entries.append(plan)
            }
        case "usage_update":
            let used = Agent.number(update["used"])
            let window = ["max", "limit", "size", "contextWindow", "context_window"]
                .lazy.compactMap { Agent.number(update[$0]) }.first { $0 > 0 }
            if used != nil || window != nil { context = (used ?? context?.used ?? 0, window ?? context?.window ?? 0) }
        case "session_info_update":
            // graff naming the conversation. A name somebody gave it stays.
            if let title = update["title"] as? String, !title.trimmingCharacters(in: .whitespaces).isEmpty {
                named = title.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        case "available_commands_update":
            commands = (update["availableCommands"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        case "user_message_chunk", "current_mode_update":
            // A live user chunk is the prompt echoed back; modes aren't
            // something the column offers. Harness drops both too.
            break
        case "gui_ask_user":
            flushFlow()
            if let asking { answer(asking, with: nil) }
            let input = update["input"] as? [String: Any] ?? [:]
            let options = (input["options"] as? [Any] ?? []).compactMap { option -> Ask.Option? in
                let name = option as? String
                    ?? (option as? [String: Any]).flatMap { $0["label"] as? String ?? $0["name"] as? String ?? $0["value"] as? String }
                return name.map { Ask.Option(id: $0, name: $0, kind: "answer") }
            }
            asking = Ask(
                wants: .question,
                title: update["question"] as? String ?? "graff has a question",
                detail: nil,
                options: options
            )
        case "config_option_update":
            adopt(update)
        case "gui_turn_end":
            flushFlow()
            // A turn graff woke up for on its own has ended; one Search
            // started ends with its answer instead.
            if !prompting { settle(true) }
        default:
            break
        }
    }

    /// A call's result as it arrives: what it printed, and what an edit
    /// changed.
    private func took(_ update: [String: Any], into index: Int) {
        // An ordinary question may turn into research. Attribute the lookup
        // to the turn that issued it, without changing an explicit task.
        if guidesEnabled, entries[index].step?.isWebSearch == true,
           let user = entries.lastIndex(where: { $0.kind == .you }), user < index,
           entries[user].guideID == nil, entries[user].frontend != true {
            entries[user].guideID = BrowseGuide.scout.rawValue
        }
        if entries[index].step?.kind == .todo, let items = Steps.todoWrite(update) {
            entries[index].todo = items
        }
        if let meta = update["_meta"] as? [String: Any], let view = meta["graff/view"] as? [String: Any] {
            entries[index].artifactID = ChatArtifact(metadata: view)?.id
        }
        let shown = Agent.shown(update["content"])
        if !shown.isEmpty { entries[index].output = String(shown.prefix(16_000)) }
        if let diff = Steps.diff(update) { entries[index].diff = diff }
    }

    /// A reply or a thought arrives a few words at a time; coalesce bursts to
    /// ~60 Hz (16 ms) so rapid streaming never starves 120 FPS scrolling or typing,
    /// and flush immediately on every structural boundary (tool, plan, end).
    private func flow(_ kind: Entry.Kind, _ piece: String) {
        guard !piece.isEmpty else { return }
        if let pending = pendingFlow, pending.kind == kind {
            pendingFlow = (kind, pending.text + piece)
        } else {
            flushFlow()
            pendingFlow = (kind, piece)
        }
        guard flowFlushTask == nil else { return }
        flowFlushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(16))
            self?.flushFlow()
        }
    }

    private func flushFlow() {
        flowFlushTask?.cancel()
        flowFlushTask = nil
        guard let pending = pendingFlow else { return }
        pendingFlow = nil
        let now = Date()
        let summary: Bool? = pending.kind == .thought ? true : nil
        if let last = entries.indices.last, entries[last].kind == pending.kind, entries[last].isThinkingSummary == summary {
            var entry = entries[last]
            entry.text += pending.text
            entry.until = now
            entries[last] = entry
        } else {
            entries.append(Entry(kind: pending.kind, text: pending.text, isThinkingSummary: summary))
        }
        if now.timeIntervalSince(lastStreamAt) >= 0.25 {
            lastStreamAt = now
        }
    }

    /// The bench's `stream`: a question, then its answer arriving a piece at
    /// a time through the same door graff's updates come in by, with the
    /// column drawing it as it would a turn at work. Test runs only.
    func rehearse(asking: String) {
        guard Store.testing else { return }
        turnTools.removeAll()
        entries.append(Entry(kind: .you, text: asking))
        outcome = nil
        before = phase
        phase = .working
    }

    func rehearse(piece: String) {
        guard Store.testing else { return }
        take(["jsonrpc": "2.0", "method": "session/update", "params": [
            "update": ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": piece]],
        ]])
        flushFlow()
    }

    /// Any `session/update` at all, as graff would send it — the bench's
    /// `acp`, for drawing a turn's steps, plan and diffs without a model
    /// having to do them. Test runs only.
    func rehearse(update: [String: Any]) {
        guard Store.testing else { return }
        take(["jsonrpc": "2.0", "method": "session/update", "params": ["update": update]])
    }

    /// Back to what it was before: ready, or no graff at all.
    func rehearsed() {
        guard Store.testing, let was = before else { return }
        flushFlow()
        before = nil
        if phase == .working, !prompting { phase = was }
        outcome = .finished
    }

    private var before: Phase?

    private func asked(_ method: String, id: Any, params: [String: Any]) {
        let key = "\(id)"
        owed[key] = id
        switch method {
        case "session/request_permission":
            // Only from a graff that wasn't started with --yolo, such as one
            // named in Settings that ignores it. Asked, not assumed.
            if let session, let from = params["sessionId"] as? String, from != session {
                reply(to: key, result: ["outcome": ["outcome": "cancelled"]])
                return
            }
            let call = params["toolCall"] as? [String: Any] ?? [:]
            let options = (params["options"] as? [[String: Any]] ?? []).compactMap { option -> Ask.Option? in
                guard let id = option["optionId"] as? String else { return nil }
                return Ask.Option(id: id, name: option["name"] as? String ?? id, kind: option["kind"] as? String ?? "")
            }
            if let asking { answer(asking, with: nil) }
            asking = Ask(
                wants: .permission(request: key),
                title: call["title"] as? String ?? "graff wants to do something on your Mac",
                detail: Agent.brief(call["rawInput"]),
                options: options
            )
        default:
            reply(to: key, error: ["code": -32601, "message": "Method not found: \(method)"])
        }
    }

    // MARK: - the wire

    private func call(_ method: String, _ params: [String: Any], then: @escaping (Result<Any, Failure>) -> Void) {
        guard let pipe else {
            then(.failure(Failure(code: -1, message: "graff isn't running")))
            return
        }
        let id = next
        next += 1
        waiting[id] = then
        if !pipe.send(["jsonrpc": "2.0", "id": id, "method": method, "params": params]) {
            waiting[id] = nil
            then(.failure(Failure(code: 0, message: "That's too long to send in one message")))
        }
    }

    private func notify(_ method: String, _ params: [String: Any]) {
        pipe?.send(["jsonrpc": "2.0", "method": method, "params": params])
    }

    private func reply(to key: String, result: Any? = nil, error: [String: Any]? = nil) {
        guard let id = owed.removeValue(forKey: key) else { return }
        var message: [String: Any] = ["jsonrpc": "2.0", "id": id]
        if let error { message["error"] = error } else { message["result"] = result ?? NSNull() }
        pipe?.send(message)
    }

    /// Everything still waiting on graff hears that it won't come.
    private func fail(_ failure: Failure) {
        let answers = waiting.values
        waiting = [:]
        answers.forEach { $0(.failure(failure)) }
    }

    // MARK: - pieces

    /// graff's own browser, kuri, switched off for the graff that runs here:
    /// in a browser, the browser is the one to use, and a second one driven
    /// from the shell only competes with it. graff reads the switch from
    /// .harness/settings.json in the folder it works in — {"skills": {"kuri":
    /// false}}, the same one `/skills remove kuri` writes — so graff
    /// everywhere else keeps it. Anything else in the file is left as it is.
    private static var didLeaveKuriOut = false

    static func leaveKuriOut() {
        guard !didLeaveKuriOut else { return }
        didLeaveKuriOut = true
        let folder = Agent.folder.appendingPathComponent(".harness", isDirectory: true)
        let file = folder.appendingPathComponent("settings.json")
        var settings = (try? Data(contentsOf: file))
            .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        var skills = settings["skills"] as? [String: Any] ?? [:]
        guard skills["kuri"] as? Bool != false else { return }
        skills["kuri"] = false
        settings["skills"] = skills
        guard let data = try? JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    /// graff's own steps for finding and loading tools.
    private static let plumbing: Set<String> = ["mcp_search_tools", "load_tool_schemas", "mcp_select_tool", "read_tool_result"]

    /// Said once at the start of each session, ahead of the first message:
    /// where graff is, and what it has to hand here that it wouldn't at a
    /// terminal.
    private static var introduction: String {
        var text = """
        You are graff (CodeGraff), running inside browse, the web browser the user is using right now; \
        they are talking to you from beside the page, or from a page of its own. The `browse` MCP \
        tools (mcp__browse__*) can be called directly when available. If unavailable, say so \
        when the task needs them. When a page comes with the question, answer from it; when you \
        know the answer well, say it. Go to the web for what is current, specific or checkable, \
        or when asked for sources: `search`, then `read_pages` with many \
        links at once — they load in parallel in pages the user doesn't see — and `open` a page to \
        act on it. For steps on a page — a form, a search and its filters — `drive` takes the goal \
        and the values to type and does the clicking and typing quickly; `form_fields` and `fill` \
        are there too, and set many fields at once. When it is on the page the user is looking at, act on their tab \
        (its id comes with the page) so they watch it happen. Fill freely, but ask before \
        submitting anything that pays, sends, posts, books, deletes or signs them up, and never \
        make up details about them — ask. The folder you are in is just your scratch space, not a \
        project. Answer plainly and briefly unless asked for more, and name the sources you used, \
        as Markdown links. For a specific claim, put its link after the sentence. When you have \
        read the supporting passage, link to a short exact quote using a percent-encoded text \
        fragment, e.g. [Guide](https://example.org/guide#:~:text=ships%20in%20two%20days). \
        Only quote public page text, never user input, secrets or private data. If there is no \
        exact match use a normal source link. For render_html, use a self-contained page with a title, \
        inline styles, scripts and data. External resources are blocked. Use ordinary HTTPS links for \
        sources. Browse shows the saved preview in the conversation. Leave it there unless asked to open a separate tab.
        """
        if AgentTools.harnessAvailable {
            text += " The local CodeGraff app was detected. If its MCP tools (`harness`, mcp__harness__*) are available, use them when the user asks to inspect or coordinate with CodeGraff app chats, projects, devices, rooms, or bots."
        }
        return text
    }

    /// A conversation as words, for a graff that has lost its own record
    /// of it: what was asked and what was answered, the newest kept whole.
    static func transcript(_ entries: [Entry]) -> String? {
        let said = entries.compactMap { entry -> String? in
            switch entry.kind {
            case .you: return "User: " + entry.text
            case .reply: return "You: " + entry.text
            default: return nil
            }
        }
        guard !said.isEmpty else { return nil }
        let whole = said.joined(separator: "\n\n")
        return whole.count > 12_000 ? "…\n" + String(whole.suffix(12_000)) : whole
    }

    /// graff's folder for anything it makes when nobody said where: inside
    /// Search's own, so nothing lands loose in the home folder.
    static var folder: URL {
        let url = Store.folder.appendingPathComponent("Agent", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// An id or a code, whether it came as a number or as a string.
    static func number(_ value: Any?) -> Int? {
        if let value = value as? Int { return value }
        if let value = value as? String { return Int(value) }
        return nil
    }

    /// The text of a content block.
    private static func text(_ content: Any?) -> String {
        guard let block = content as? [String: Any] else { return "" }
        return block["text"] as? String ?? ""
    }

    /// A tool update's content, as the column shows it: text as it is, a
    /// diff as its path and new text.
    private static func shown(_ content: Any?) -> String {
        guard let items = content as? [[String: Any]] else { return "" }
        return items.compactMap { item -> String? in
            switch item["type"] as? String {
            case "content": return text(item["content"])
            case "diff":
                let path = item["path"] as? String ?? ""
                let new = item["newText"] as? String ?? ""
                return path.isEmpty ? new : "\(path)\n\(new)"
            default: return nil
            }
        }
        .joined(separator: "\n")
    }

    /// The command or arguments behind a question, short enough to read.
    private static func brief(_ input: Any?) -> String? {
        guard let input else { return nil }
        if let object = input as? [String: Any] {
            for key in ["command", "cmd", "path", "file_path", "url"] {
                if let value = object[key] as? String { return value }
            }
        }
        guard JSONSerialization.isValidJSONObject(input),
              let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys, .withoutEscapingSlashes]),
              let string = String(data: data, encoding: .utf8)
        else { return nil }
        return String(string.prefix(600))
    }

    /// A reply's markdown, inline: bold, code, links. Anything it can't read
    /// shows as it was written.
    static func rich(_ text: String) -> AttributedString {
        (try? AttributedString(
            markdown: text,
            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(text)
    }

    /// How many bytes something takes on the wire.
    private static func wire(_ object: Any) -> Int {
        (try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]))?.count ?? .max
    }

    /// The prompt: the active page and any `@`-mentioned tabs, trimmed fairly to
    /// fit within one ACP line, followed by any excerpt, pasted images, and the user's words.
    private static func blocks(
        _ text: String,
        page: (address: String, title: String, text: String, tab: String)?,
        extras: [(address: String, title: String, text: String, tab: String)] = [],
        history: [HistoryMention] = [],
        passage: AgentPassage? = nil,
        images: [PastedImage] = [],
        only: Bool = false
    ) -> [[String: Any]] {
        let imageBlocks = images.map(\.acpBlock)
        let historyBlock: [[String: Any]] = history.isEmpty ? [] : [[
            "type": "text",
            "text": "Also referencing recently visited pages from browser history (use `read_pages` to inspect them if needed):\n"
                + history.map { "- \($0.title): \($0.url.absoluteString)" }.joined(separator: "\n"),
        ]]
        let words: [[String: Any]] = text.isEmpty ? [] : [["type": "text", "text": text]]
        let excerpt = passage?.blocks ?? []
        var sources: [(lead: String, address: String, whole: String)] = []
        if let page {
            let lead = only
                ? "Work only in my browser tab \(page.tab): pass page \"\(page.tab)\" to every browser tool, act on it rather than opening pages of your own, and don't submit a form or go past a step that pays, sends or signs up until I say so. Here it is now:"
                : "I'm looking at this page in my browser (tab \(page.tab)):"
            let whole = page.title.isEmpty ? page.text : "\(page.title)\n\n\(page.text)"
            sources.append((lead, page.address, whole))
        }
        for extra in extras {
            let title = extra.title.isEmpty ? extra.address : extra.title
            let lead = "Also referencing open browser tab \(extra.tab) (\(title)):"
            let whole = extra.title.isEmpty ? extra.text : "\(extra.title)\n\n\(extra.text)"
            sources.append((lead, extra.address, whole))
        }
        guard !sources.isEmpty else { return historyBlock + excerpt + imageBlocks + words }

        func assemble(_ bodies: [String]) -> [[String: Any]] {
            var out: [[String: Any]] = []
            for (src, body) in zip(sources, bodies) where !body.isEmpty {
                out.append(["type": "text", "text": src.lead])
                out.append(["type": "resource", "resource": [
                    "uri": src.address,
                    "mimeType": "text/plain",
                    "text": body,
                ]])
            }
            return out + historyBlock + excerpt + words
        }

        var bodies = sources.map { src -> String in
            src.whole.count > 48_000 ? String(src.whole.prefix(48_000)) : src.whole
        }
        let room = longestLine - 16_000
        var size = wire(assemble(bodies))
        while size > room {
            let totalChars = bodies.reduce(0) { $0 + $1.count }
            guard totalChars > 0 else { break }
            let ratio = Double(room) / Double(size) * 0.92
            bodies = bodies.map { body in
                guard !body.isEmpty else { return "" }
                let keep = max(0, Int(Double(body.count) * ratio))
                return keep < body.count ? String(body.prefix(keep)) : body
            }
            size = wire(assemble(bodies.enumerated().map { idx, b in
                b.count < sources[idx].whole.count && !b.isEmpty ? b + "\n…" : b
            }))
        }
        let finalBodies = bodies.enumerated().map { idx, b in
            b.count < sources[idx].whole.count && !b.isEmpty ? b + "\n…" : b
        }
        // Append native ACP image blocks after text trimming (graff accepts up to 64 MiB per line).
        return assemble(finalBodies) + imageBlocks
    }

    /// Bounded, layout-free page text extractor so huge feeds (like X.com) do
    /// not pay a multi-megabyte `document.body.innerText` layout & XPC tax only
    /// to get trimmed down to ~44 KB afterward. Falls back to sliced `innerText`
    /// only when the light DOM yields no text nodes (for example, built-in PDFs).
    nonisolated static func pageTextScript(limit: Int = 48_000, maxNodes: Int = 25_000) -> String {
        let clampedLimit = max(256, limit)
        let clampedNodes = max(500, maxNodes)
        return #"""
        (function () {
          var limit = \#(clampedLimit), maxNodes = \#(clampedNodes);
          var root = document.body || document.documentElement;
          if (!root) return '';
          var skip = { SCRIPT: 1, STYLE: 1, NOSCRIPT: 1, SVG: 1, TEMPLATE: 1, IFRAME: 1, CANVAS: 1, HEAD: 1 };
          var blocks = {
            ADDRESS: 1, ARTICLE: 1, ASIDE: 1, BLOCKQUOTE: 1, BR: 1, DD: 1, DIV: 1, DL: 1, DT: 1,
            FIELDSET: 1, FIGCAPTION: 1, FIGURE: 1, FOOTER: 1, FORM: 1, H1: 1, H2: 1, H3: 1, H4: 1, H5: 1, H6: 1,
            HEADER: 1, HGROUP: 1, HR: 1, LI: 1, MAIN: 1, NAV: 1, OL: 1, P: 1, PRE: 1, SECTION: 1, TABLE: 1, TR: 1, UL: 1
          };
          var parts = [], len = 0, nodes = 0, truncated = false;
          var walker = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, {
            acceptNode: function (node) {
              if (node.nodeType === 1) {
                var tag = (node.tagName || '').toUpperCase();
                if (skip[tag]) return NodeFilter.FILTER_REJECT;
                if (node.hidden) return NodeFilter.FILTER_REJECT;
                if (node.getAttribute && node.getAttribute('aria-hidden') === 'true') return NodeFilter.FILTER_REJECT;
                var st = node.style;
                if (st && (st.display === 'none' || st.visibility === 'hidden')) return NodeFilter.FILTER_REJECT;
                return NodeFilter.FILTER_ACCEPT;
              }
              return NodeFilter.FILTER_ACCEPT;
            }
          });
          var cur;
          while ((cur = walker.nextNode())) {
            if (++nodes > maxNodes) { truncated = true; break; }
            if (cur.nodeType === 1) {
              var tag = (cur.tagName || '').toUpperCase();
              if (blocks[tag] && len > 0 && parts.length > 0 && parts[parts.length - 1] !== '\n') {
                parts.push('\n');
                len += 1;
              }
              continue;
            }
            var raw = cur.nodeValue;
            if (!raw) continue;
            var s = raw.replace(/[ \t\r]+/g, ' ').replace(/\n+/g, '\n').trim();
            if (!s) continue;
            if (len > 0 && parts[parts.length - 1] !== '\n') {
              parts.push(' ');
              len += 1;
            }
            if (len + s.length > limit) {
              var take = Math.max(0, limit - len);
              if (take > 0) parts.push(s.slice(0, take));
              truncated = true;
              break;
            }
            parts.push(s);
            len += s.length;
          }
          var out = parts.join('').replace(/\n{3,}/g, '\n\n').trim();
          if (!out && document.body && document.body.innerText) {
            var fallback = document.body.innerText;
            if (fallback.length > limit) return fallback.slice(0, limit) + '\n…';
            return fallback;
          }
          if (truncated && out.length > 0) out += '\n…';
          return out;
        })()
        """#
    }

    private final class OnceResume<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Value, Never>?
        private var timer: DispatchWorkItem?

        init(_ continuation: CheckedContinuation<Value, Never>) {
            self.continuation = continuation
        }

        func armTimeout(_ seconds: TimeInterval, fallback: Value) {
            let work = DispatchWorkItem { [self] in
                self.resume(fallback)
            }
            lock.lock()
            if continuation != nil {
                timer = work
                lock.unlock()
                DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
            } else {
                lock.unlock()
            }
        }

        func resume(_ value: Value) {
            lock.lock()
            let cont = continuation
            continuation = nil
            let work = timer
            timer = nil
            lock.unlock()
            work?.cancel()
            cont?.resume(returning: value)
        }
    }

    /// The page's words, as a reader would take them: its text, not its
    /// markup — and the tab's id as the browser's tools know it, so graff can
    /// act on the page it was shown.
    private static func read(_ tab: Tab, required: Bool) async -> (address: String, title: String, text: String, tab: String)? {
        guard let web = tab.built, let address = tab.address else { return nil }
        let revision = tab.documentRevision
        let title = tab.title
        var text: String = await withCheckedContinuation { done in
            let gate = OnceResume(done)
            gate.armTimeout(3.0, fallback: "")
            web.evaluateJavaScript(pageTextScript(limit: 48_000)) { value, _ in
                gate.resume((value as? String) ?? "")
            }
        }
        if YouTubeHelper.isYouTubeWatch(address) {
            let yt: String = await withCheckedContinuation { done in
                let gate = OnceResume(done)
                gate.armTimeout(3.0, fallback: "")
                web.callAsyncJavaScript(
                    "return await \(YouTubeHelper.contextScript)",
                    arguments: [:],
                    in: nil,
                    in: .page
                ) { result in
                    gate.resume((try? result.get() as? String) ?? "")
                }
            }
            if !yt.isEmpty {
                text = yt + "\n\n---\nPage text:\n" + text
            }
        }
        if required {
            guard tab.built === web, tab.documentRevision == revision, tab.address == address else { return nil }
        }
        return (address.absoluteString, title, text, String(tab.id.uuidString.prefix(8)).lowercased())
    }
}
