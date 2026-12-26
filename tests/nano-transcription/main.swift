import AVFoundation
import Foundation

@main struct Checks {
    static func main() async throws {
        let fs = FileManager.default
        let root = fs.temporaryDirectory.appendingPathComponent("nano test " + UUID().uuidString)
        defer { try? fs.removeItem(at: root) }
        let model = root.appendingPathComponent(".harness/models/dictation/cohere-transcribe-2.0-nano")
        try fs.createDirectory(at: model, withIntermediateDirectories: true)
        let marker = model.appendingPathComponent("verified")
        try Data("{}".utf8).write(to: model.appendingPathComponent("config.json"))
        let weights = model.appendingPathComponent("model.safetensors")
        try Data([1, 2]).write(to: weights)
        precondition(NanoTranscription.checkpoint(in: root) == nil)
        let receipt = """
        sha256 \(String(repeating: "a", count: 64))
        weights 3
        config 2
        engine nanoattention-cohere-1
        """
        try Data(receipt.utf8).write(to: marker)
        precondition(NanoTranscription.checkpoint(in: root) == nil)
        try Data([1, 2, 3]).write(to: weights)
        precondition(NanoTranscription.checkpoint(in: root)?.path == model.path)
        print("PASS incomplete dictation downloads are ignored")

        let wav = root.appendingPathComponent("synthetic silence.wav")
        try silence(wav)
        let program = root.appendingPathComponent("nano")
        func worker(_ code: String) throws {
            try Data(("#!/bin/sh\n" + code + "\n").utf8).write(to: program)
            try fs.setAttributes([.posixPermissions: 0o700], ofItemAtPath: program.path)
        }
        setenv("NANO_TEST_PRIVATE", "hidden", 1)
        try worker(#"""
        test -z "$NANO_TEST_PRIVATE" && test "$1" = transcribe && test -f "$2/verified" &&
            test -f "$3" && test "$4" = --json || exit 1
        echo 'ignored' >&2
        echo '{"text":"  Hello, 世界.  ","tokens":[1]}'
        """#)
        let reply = try await NanoTranscription.transcribe(program: program, checkpoint: model, wav: wav)
        precondition(reply == "Hello, 世界.")
        print("PASS local transcriber handles spaces, Unicode and a clean environment")

        try worker("echo '{\"text\":\"not a valid result\"}'; exit 5")
        do {
            _ = try await NanoTranscription.transcribe(program: program, checkpoint: model, wav: wav)
            preconditionFailure()
        } catch NanoTranscription.Failure.unavailable {}
        try worker("echo '{\"text\":\"  \"}'")
        do {
            _ = try await NanoTranscription.transcribe(program: program, checkpoint: model, wav: wav)
            preconditionFailure()
        } catch NanoTranscription.Failure.noSpeech {}
        print("PASS no speech and failed workers are distinct")

        try worker("exec /bin/sleep 10")
        let start = ContinuousClock.now
        do {
            _ = try await NanoTranscription.transcribe(program: program, checkpoint: model, wav: wav,
                                                        timeout: .milliseconds(120))
            preconditionFailure()
        } catch NanoTranscription.Failure.timeout {}
        let task = Task { try await NanoTranscription.transcribe(program: program, checkpoint: model, wav: wav) }
        try await Task.sleep(for: .milliseconds(120))
        task.cancel()
        do { _ = try await task.value; preconditionFailure() } catch is CancellationError {}
        precondition(start.duration(to: .now) < .seconds(5))
        precondition(fs.fileExists(atPath: wav.path))
        print("PASS timeout and cancellation stop the worker and return clip ownership")

        let speech = CommandLine.arguments.contains("--speech")
        if speech || CommandLine.arguments.contains("--local") {
            let program = URL(fileURLWithPath: "/Applications/CodeGraff.app/Contents/Resources/bin/nano")
            guard let checkpoint = NanoTranscription.checkpoint() else { preconditionFailure("Install dictation in CodeGraff") }
            do {
                _ = try await NanoTranscription.transcribe(program: program, checkpoint: checkpoint, wav: wav)
                preconditionFailure("Expected silence")
            } catch NanoTranscription.Failure.noSpeech {}
            print("PASS CodeGraff’s NanoAttention transcribed a generated one-second silent WAV as silence")
            if speech {
                let voice = URL(fileURLWithPath: CommandLine.arguments[0])
                    .deletingLastPathComponent().appendingPathComponent("voice.wav")
                let words = try await NanoTranscription.transcribe(program: program, checkpoint: checkpoint, wav: voice)
                precondition(words.lowercased().contains("welcome to the city of london"))
                print("PASS CodeGraff’s NanoAttention recognized synthetic speech without microphone access")
            }
        }
    }

    static func silence(_ url: URL) throws {
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        guard let data = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 16_000),
              let samples = data.floatChannelData else { preconditionFailure() }
        data.frameLength = 16_000
        samples[0].initialize(repeating: 0, count: 16_000)
        try file.write(from: data)
    }
}
