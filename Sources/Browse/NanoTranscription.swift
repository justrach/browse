import Foundation

/// CodeGraff owns the downloads. Only use a completed checkpoint and its
/// bundled NanoAttention executable, never the system's `nano` text editor.
enum NanoTranscription {
    enum Failure: LocalizedError {
        case unavailable, noSpeech, timeout

        var errorDescription: String? {
            switch self {
            case .unavailable: return "Couldn’t transcribe locally. Check the dictation model in CodeGraff."
            case .noSpeech: return "No speech detected. Try speaking a little closer to the microphone."
            case .timeout: return "Dictation took too long. Try a shorter recording."
            }
        }
    }

    static func checkpoint(in home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        // Prefer the small multilingual model when more than one is installed.
        for name in [".harness", ".harnesser"] {
            let root = home.appendingPathComponent(name + "/models/dictation")
            for model in ["cohere-transcribe-2.0-nano", "cohere-transcribe-2.0", "parakeet-unified-en-0.6b"] {
                let folder = root.appendingPathComponent(model)
                if installed(folder) { return folder }
            }
        }
        return nil
    }

    /// CodeGraff writes this receipt after verifying the weights and converting
    /// Parakeet. Check the recorded sizes without reading a multi-GB model.
    private static func installed(_ folder: URL) -> Bool {
        func size(_ file: String) -> Int? {
            let url = folder.appendingPathComponent(file)
            guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  info.isRegularFile == true, let count = info.fileSize, count > 0 else { return nil }
            return count
        }
        guard let length = size("verified"), length <= 4096,
              let marker = try? String(contentsOf: folder.appendingPathComponent("verified"), encoding: .utf8),
              let weights = size("model.safetensors"), let config = size("config.json") else { return false }
        var receipt = [String: String]()
        for line in marker.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ")
            guard parts.count == 2, receipt[String(parts[0])] == nil else { return false }
            receipt[String(parts[0])] = String(parts[1])
        }
        return receipt["engine"]?.hasPrefix("nanoattention-") == true &&
            receipt["sha256"]?.count == 64 &&
            receipt["weights"] == String(weights) && receipt["config"] == String(config)
    }

    private struct Reply: Decodable { let text: String }

    /// The caller retains the mono 16 kHz PCM WAV until this returns. The
    /// worker receives neither Graff's credentials nor the browser's context.
    static func transcribe(program: URL, checkpoint: URL, wav: URL, timeout: Duration = .seconds(60)) async throws -> String {
        try Task.checkCancellation()
        let child = Process()
        child.executableURL = program
        child.arguments = ["transcribe", checkpoint.path, wav.path, "--json"]
        child.environment = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "TMPDIR": NSTemporaryDirectory()]
        child.currentDirectoryURL = wav.deletingLastPathComponent()
        child.standardInput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        child.standardOutput = pipe
        do { try child.run() } catch { throw Failure.unavailable }

        // Drain while the child runs. Even on cancellation, wait for the
        // worker to exit before handing the caller back the recording.
        let data = try await withThrowingTaskGroup(of: Data.self) { group in
            group.addTask {
                try await Task.sleep(for: timeout)
                throw Failure.timeout
            }
            group.addTask {
                await withTaskCancellationHandler {
                    await withCheckedContinuation { completion in
                        DispatchQueue.global(qos: .userInitiated).async {
                            let data = pipe.fileHandleForReading.readDataToEndOfFile()
                            child.waitUntilExit()
                            completion.resume(returning: data)
                        }
                    }
                } onCancel: {
                    if child.isRunning { kill(child.processIdentifier, SIGKILL) }
                }
            }
            defer { group.cancelAll() }
            guard let data = try await group.next() else { throw Failure.unavailable }
            return data
        }
        try Task.checkCancellation()
        guard child.terminationStatus == 0,
              let reply = try? JSONDecoder().decode(Reply.self, from: data) else { throw Failure.unavailable }
        let text = reply.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Failure.noSpeech }
        return text
    }
}
