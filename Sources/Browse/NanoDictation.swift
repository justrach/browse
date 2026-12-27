import AppKit
import SwiftUI

/// Each editor owns its recording. Only the original, still-mounted text view
/// can receive the result. Native text insertion keeps selection and undo.
@MainActor
final class NanoDictation: ObservableObject {
    enum Phase: Equatable {
        case idle, starting, listening(Date), transcribing
    }

    @Published private(set) var phase = Phase.idle
    @Published var problem: String?
    var active: Bool { phase != .idle }
    weak var editor: NSTextView?
    private let recorder = NanoRecorder()
    private var task: Task<Void, Never>?
    private var clip: URL?
    private var runtime: (program: URL, model: URL)?

    func tap() {
        switch phase {
        case .idle: start()
        case .listening: finish()
        case .starting, .transcribing: cancel()
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        recorder.cancel()
        if let clip { try? FileManager.default.removeItem(at: clip) }
        clip = nil
        runtime = nil
        phase = .idle
    }

    private func start() {
        guard let editor, editor.window != nil else { return }
        problem = nil
        phase = .starting
        task = Task { [weak editor] in
            do {
                let program = try await NanoAttention.executable(voice: true)
                try Task.checkCancellation()
                guard let model = NanoTranscription.checkpoint() else {
                    cancel()
                    problem = NanoAttention.speechSetup
                    return
                }
                try await recorder.start()
                try Task.checkCancellation()
                guard let editor, self.editor === editor, let window = editor.window else { cancel(); return }
                runtime = (program, model)
                window.makeFirstResponder(editor)
                phase = .listening(.now)
                try await Task.sleep(for: .seconds(105))
                finish()
            } catch {
                guard !Task.isCancelled else { return }
                cancel()
                problem = error.localizedDescription
            }
        }
    }

    private func finish() {
        guard let runtime, let editor else { cancel(); return }
        task?.cancel()
        phase = .transcribing
        task = Task { [weak editor] in
            do {
                try Task.checkCancellation()
                let wav = try recorder.finish()
                clip = wav
                defer { try? FileManager.default.removeItem(at: wav) }
                let words = try await NanoTranscription.transcribe(program: runtime.program, checkpoint: runtime.model, wav: wav)
                try Task.checkCancellation()
                guard let editor, self.editor === editor, let window = editor.window else { cancel(); return }
                let selection = editor.selectedRange()
                let text = Self.insertion(words, in: editor.string, at: selection)
                cancel()
                window.makeFirstResponder(editor)
                editor.insertText(text, replacementRange: selection)
            } catch {
                guard !Task.isCancelled else { return }
                cancel()
                problem = error.localizedDescription
            }
        }
    }

    static func insertion(_ words: String, in source: String, at selection: NSRange) -> String {
        guard let range = Range(selection, in: source) else { return words }
        var result = words
        if let previous = source[..<range.lowerBound].last, !previous.isWhitespace,
           !"([{".contains(previous), words.first?.isPunctuation != true { result = " " + result }
        if let next = source[range.upperBound...].first, !next.isWhitespace, !next.isPunctuation { result += " " }
        return result
    }
}

struct DictationButton: View {
    @ObservedObject var voice: NanoDictation
    @ObservedObject var prefs: Preferences
    var prominent = false
    @State private var hovering = false

    var body: some View {
        if prefs.agentDictation && prefs.usesAgent {
            HStack(spacing: 2) {
                if case .listening(let start) = voice.phase {
                    Button { voice.cancel() } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .medium))
                            .frame(width: 20, height: 26)
                            .contentShape(Rectangle())
                    }
                    .help("Discard recording   Esc")
                    .accessibilityLabel("Discard recording")
                    TimelineView(.periodic(from: start, by: 1)) { clock in
                        let seconds = max(0, Int(clock.date.timeIntervalSince(start)))
                        Text(String(format: "%d:%02d", seconds / 60, seconds % 60))
                            .monospacedDigit()
                            .font(.system(size: 11))
                            .fixedSize()
                    }
                }
                Button { voice.tap() } label: {
                    Group {
                        switch voice.phase {
                        case .idle: Image(systemName: "mic")
                        case .starting, .transcribing: Ring(size: 12)
                        case .listening: Image(systemName: "stop.circle.fill").foregroundStyle(.red)
                        }
                    }
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 26, height: 26)
                    .contentShape(Circle())
                }
                .help(label)
                .accessibilityLabel(label)
            }
            .buttonStyle(TactilePress())
            .foregroundStyle(prominent && !voice.active ? Palette.onAccent : hovering || voice.active ? Palette.ink : Palette.muted)
            .background(prominent && !voice.active ? Palette.accent : hovering || voice.active ? Palette.wash : .clear, in: Capsule())
            .onHover { hovering = $0 }
            .animation(Motion.quick, value: hovering)
            .animation(Motion.reduced ? nil : Motion.settle, value: voice.active)
            .onDisappear { voice.cancel() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                if case .listening = voice.phase { voice.cancel() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
                voice.cancel()
            }
            .alert("Dictation", isPresented: Binding(get: { voice.problem != nil },
                                                   set: { if !$0 { voice.problem = nil } })) {
                Button("OK") { voice.problem = nil }
            } message: { Text(voice.problem ?? "") }
        }
    }

    private var label: String {
        switch voice.phase {
        case .idle: return "Dictate on this Mac"
        case .starting: return "Cancel dictation"
        case .listening: return "Finish dictation and insert text"
        case .transcribing: return "Transcribing on this Mac. Click to cancel."
        }
    }
}
