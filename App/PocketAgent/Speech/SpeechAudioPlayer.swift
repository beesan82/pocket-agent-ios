import AVFoundation
import Foundation

enum SpeechPlaybackKind {
    case automatic
    case explicit

    var category: AVAudioSession.Category {
        switch self {
        case .automatic: .ambient
        case .explicit: .playback
        }
    }
}

/// Plays one segment at a time. Both the audio callback and cancellation settle the same waiter.
/// Used by the chat and journal read-aloud (ADR-067) and by the validation screen.
@MainActor
final class SpeechAudioPlayer: SpeechAudioPlaying {
    /// Called when a phone call, another app or unplugged headphones end the sound. Nothing is
    /// observed while this is nil.
    var onInterrupted: (@MainActor () -> Void)?

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private let format: AVAudioFormat?
    private var sessionActive = false
    private var connected = false
    private var pending: (id: UUID, continuation: CheckedContinuation<Void, any Error>)?
    private var observers: [any NSObjectProtocol] = []

    private let kind: SpeechPlaybackKind

    init(sampleRate: Double, kind: SpeechPlaybackKind = .explicit) {
        self.kind = kind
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
            try session.setCategory(kind.category)
            try session.setActive(true)
            sessionActive = true
            observeInterruptions()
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
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        node.stop()
        engine.stop()
        waiter?.continuation.resume(throwing: CancellationError())
        if sessionActive {
            sessionActive = false
            // A recording may have taken the shared session over: deactivating it would end the recording.
            if !SpeechCapture.holdsAudioSession {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }

    private func complete(_ id: UUID) {
        guard let waiter = pending, waiter.id == id else { return }
        pending = nil
        waiter.continuation.resume()
    }

    /// The system stops the engine in these cases and the playback callback may never come.
    private func observeInterruptions() {
        guard onInterrupted != nil else { return }
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        observers = [
            center.addObserver(
                forName: AVAudioSession.interruptionNotification, object: session, queue: .main
            ) { [weak self] notification in
                guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      AVAudioSession.InterruptionType(rawValue: raw) == .began
                else { return }
                MainActor.assumeIsolated { self?.onInterrupted?() }
            },
            // Headphones unplugged: never go on through the speaker.
            center.addObserver(
                forName: AVAudioSession.routeChangeNotification, object: session, queue: .main
            ) { [weak self] notification in
                guard let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                      AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable
                else { return }
                MainActor.assumeIsolated { self?.onInterrupted?() }
            },
            center.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    // Still running (or started again since): nothing was cut off.
                    guard let self, !self.engine.isRunning else { return }
                    self.onInterrupted?()
                }
            },
        ]
    }
}

private struct AudioBufferUnavailable: Error {}
