import AVFoundation
import Foundation

/// Exercise the file boundary with generated silence. No microphone access.
@main @MainActor struct Checks {
    static func main() async throws {
        let recorder = NanoRecorder()
        recorder.cancel()
        do {
            _ = try recorder.finish()
            preconditionFailure("An idle recorder cannot return a file")
        } catch NanoRecorder.Problem.failed {}

        let abandoned = try write(frames: 3_200, keep: false)
        precondition(!FileManager.default.fileExists(atPath: abandoned.path))
        let short = try write(frames: 3_199, keep: true)
        precondition(!FileManager.default.fileExists(atPath: short.path))
        print("PASS cancelled and too-short recordings leave no WAV")

        let accepted = try write(frames: 3_200, keep: true)
        defer { try? FileManager.default.removeItem(at: accepted) }
        let file = try AVAudioFile(forReading: accepted)
        precondition(file.length == 3_200 && file.fileFormat.commonFormat == .pcmFormatInt16)
        precondition(file.fileFormat.sampleRate == 16_000 && file.fileFormat.channelCount == 1)
        precondition(file.fileFormat.streamDescription.pointee.mFormatFlags & kAudioFormatFlagIsBigEndian == 0)
        let attributes = try FileManager.default.attributesOfItem(atPath: accepted.path)
        precondition(attributes[.posixPermissions] as? Int == 0o600)
        print("PASS a private 16 kHz mono PCM16 clip survives transfer to the transcriber")
    }

    static func write(frames: AVAudioFrameCount, keep: Bool) throws -> URL {
        let clip = NanoRecorder.Clip()
        do {
            let file = try AVAudioFile(forWriting: clip.url, settings: NanoRecorder.Clip.settings)
            guard let data = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames),
                  let samples = data.floatChannelData else { preconditionFailure() }
            data.frameLength = frames
            samples[0].initialize(repeating: 0, count: Int(frames))
            try file.write(from: data)
        }
        try clip.makePrivate()
        if keep {
            do { return try clip.takeWAV() }
            catch NanoRecorder.Problem.tooShort { precondition(frames < 3_200) }
        }
        return clip.url
    }
}
