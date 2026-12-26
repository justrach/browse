import AVFoundation
import Foundation

/// Only an explicit press on the dictation button can request audio access.
/// A permission sheet can outlive the draft, so recheck its identity on return.
@MainActor
final class NanoRecorder {
    enum Problem: LocalizedError {
        case denied, noInput, failed, tooShort

        var errorDescription: String? {
            switch self {
            case .denied: return "Allow Browse in System Settings › Privacy & Security › Microphone."
            case .noInput: return "Choose a microphone in System Settings › Sound › Input."
            case .failed: return "Couldn’t record audio. Check your microphone and try again."
            case .tooShort: return "The recording was too short. Try speaking for a little longer."
            }
        }
    }

    private var attempt: UUID?
    private var recorder: AVAudioRecorder?
    private var clip: Clip?

    func start() async throws {
        try Task.checkCancellation()
        cancel()
        let id = UUID()
        attempt = id
        let allowed: Bool
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: allowed = true
        case .notDetermined: allowed = await AVCaptureDevice.requestAccess(for: .audio)
        default: allowed = false
        }
        guard attempt == id else { throw CancellationError() }
        attempt = nil
        try Task.checkCancellation()
        guard allowed else { throw Problem.denied }
        guard AVCaptureDevice.default(for: .audio) != nil else { throw Problem.noInput }

        let clip = Clip()
        guard let recorder = try? AVAudioRecorder(url: clip.url, settings: Clip.settings),
              recorder.prepareToRecord() else { throw Problem.failed }
        do {
            try clip.makePrivate()
            try Task.checkCancellation()
            // Hardware stop even if the UI timer is delayed or suspended.
            guard recorder.record(forDuration: 120) else { throw Problem.failed }
        } catch {
            recorder.stop()
            throw error
        }
        self.recorder = recorder
        self.clip = clip
    }

    /// The caller owns the returned file until transcription finishes or fails.
    func finish() throws -> URL {
        guard let clip, let recorder else {
            cancel()
            throw Problem.failed
        }
        recorder.stop()
        self.recorder = nil
        self.clip = nil
        try Task.checkCancellation()
        return try clip.takeWAV()
    }

    func cancel() {
        attempt = nil
        recorder?.stop()
        recorder = nil
        clip = nil
    }

    deinit { recorder?.stop() }

    /// Remove abandoned recordings, including partial files after setup errors.
    final class Clip {
        static let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000.0,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("browse-\(UUID().uuidString).wav")
        private var transferred = false

        func makePrivate() throws {
            guard chmod(url.path, 0o600) == 0 else { throw Problem.failed }
        }

        func takeWAV() throws -> URL {
            guard let file = try? AVAudioFile(forReading: url),
                  file.fileFormat.commonFormat == .pcmFormatInt16,
                  file.fileFormat.sampleRate == 16_000,
                  file.fileFormat.channelCount == 1 else { throw Problem.failed }
            guard file.length >= 3_200 else { throw Problem.tooShort }
            transferred = true
            return url
        }

        deinit {
            if !transferred { try? FileManager.default.removeItem(at: url) }
        }
    }
}
