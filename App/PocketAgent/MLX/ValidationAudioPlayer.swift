#if !targetEnvironment(simulator)
import AVFoundation
import Foundation
import IrodoriTTSV5

/// Plays one sentence at a time. Both the audio callback and cancellation settle the same waiter.
@MainActor
final class ValidationAudioPlayer {
    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let format: AVAudioFormat?
    private var sessionActive = false
    private var connected = false
    private var pending: (id: UUID, continuation: CheckedContinuation<Void, any Error>)?

    /// Irodori's rate by default; chibi-tts plays at 24 kHz (ChibiSpeaker.sampleRate).
    init(sampleRate: Double = Double(IrodoriV5Audio.sampleRate)) {
        format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)
    }

    func play(_ samples: [Float], started: () -> Void) async throws {
        try Task.checkCancellation()
        guard !samples.isEmpty, let format, let frames = AVAudioFrameCount(exactly: samples.count),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let channel = buffer.floatChannelData?[0] else { throw AudioBufferUnavailable() }

        buffer.frameLength = buffer.frameCapacity
        samples.withUnsafeBufferPointer { source in
            guard let base = source.baseAddress else { return }
            channel.update(from: base, count: source.count)
        }

        if !connected {
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
            connected = true
        }
        if !sessionActive {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback)
            try session.setActive(true)
            sessionActive = true
        }
        if !engine.isRunning { try engine.start() }

        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                guard !Task.isCancelled else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                pending = (id, continuation)
                node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { @Sendable [weak self] _ in
                    Task { @MainActor in self?.complete(id) }
                }
                if !node.isPlaying { node.play() }
                started()
            }
        } onCancel: {
            Task { @MainActor in
                guard self.pending?.id == id else { return }
                self.stop()
            }
        }
    }

    func stop() {
        let waiter = pending
        pending = nil
        node.stop()
        engine.stop()
        waiter?.continuation.resume(throwing: CancellationError())
        if sessionActive {
            sessionActive = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func complete(_ id: UUID) {
        guard let waiter = pending, waiter.id == id else { return }
        pending = nil
        waiter.continuation.resume()
    }
}

private struct AudioBufferUnavailable: Error {}
#endif
