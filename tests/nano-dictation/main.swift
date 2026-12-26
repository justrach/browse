import AppKit

private let clip = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("clip.wav")

enum NanoAttention {
    static let speechSetup = "Setup"
    static func executable(voice: Bool) async throws -> URL { clip }
}

final class NanoRecorder {
    func start() async throws {}
    func cancel() {}
    func finish() throws -> URL {
        try Data("fixture".utf8).write(to: clip)
        return clip
    }
}

enum NanoTranscription {
    static func checkpoint() -> URL? { clip }
    static func transcribe(program: URL, checkpoint: URL, wav: URL) async throws -> String {
        precondition(FileManager.default.fileExists(atPath: wav.path))
        try await Task.sleep(for: .milliseconds(50))
        return "jade"
    }
}

@MainActor
final class Events: NSObject, NSTextViewDelegate {
    var edits = 0
    var submits = 0
    func textDidChange(_ notification: Notification) { edits += 1 }
    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) { submits += 1 }
        return false
    }
}

@main @MainActor struct Test {
    static func main() async throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 350, height: 80),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        let field = NSTextView(frame: window.frame)
        let events = Events()
        field.delegate = events
        window.contentView = field
        field.string = "🌱 Color: green."
        field.setSelectedRange((field.string as NSString).range(of: "green"))
        let voice = NanoDictation()
        voice.editor = field
        voice.tap()
        try await Task.sleep(for: .milliseconds(40))
        guard case .listening = voice.phase else { fatalError("Not listening") }
        voice.tap()
        for _ in 0..<80 where voice.active { try await Task.sleep(for: .milliseconds(10)) }
        precondition(field.string == "🌱 Color: jade." && events.edits == 1 && events.submits == 0)
        precondition(!FileManager.default.fileExists(atPath: clip.path))
        print("PASS Dictation replaces only the selection, updates the draft and never sends")
        voice.tap()
        try await Task.sleep(for: .milliseconds(40))
        voice.tap()
        try await Task.sleep(for: .milliseconds(10))
        voice.cancel()
        try await Task.sleep(for: .milliseconds(90))
        precondition(!voice.active && events.edits == 1 && !FileManager.default.fileExists(atPath: clip.path))
        precondition(NanoDictation.insertion("word", in: "abc", at: NSRange(location: 3, length: 0)) == " word")
        print("PASS Cancelling discards the clip and leaves the draft alone")
    }
}
