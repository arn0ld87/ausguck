import AVFoundation
import AusguckKit
import Observation
import os

/// Plays the Mac's microphone audio live. Int16 PCM chunks are converted to
/// Float32 and scheduled on a player node; queued audio is capped so the sound
/// never drifts far behind the picture.
@MainActor
@Observable
final class AudioPlayer {
    /// Silences playback on this device only. The Mac is not told.
    var isMuted = false {
        didSet {
            guard isMuted != oldValue else { return }
            engine.mainMixerNode.outputVolume = isMuted ? 0 : 1
            if isMuted { dropQueued() }
        }
    }

    private struct Queue {
        var frames = 0
        var generation = 0
    }

    private static let maxQueuedSeconds = 0.5

    @ObservationIgnored private var engine = AVAudioEngine()
    @ObservationIgnored private var node = AVAudioPlayerNode()
    @ObservationIgnored private var format: AVAudioFormat?
    @ObservationIgnored private let queue = OSAllocatedUnfairLock(initialState: Queue())
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var isActive = false
    @ObservationIgnored private var isInterrupted = false
    @ObservationIgnored private var lastRestart = Date.distantPast

    // MARK: Lifecycle

    /// Activates the audio session and prepares the graph for this stream format.
    func start(sampleRate: Int, channels: Int) {
        guard sampleRate > 0, channels > 0,
              let newFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(sampleRate),
                                            channels: AVAudioChannelCount(channels), interleaved: false)
        else { return }
        let changed = format?.sampleRate != newFormat.sampleRate || format?.channelCount != newFormat.channelCount
        format = newFormat
        if !isActive {
            isActive = true
            addObservers()
            rebuildEngine()
        } else if changed {
            rebuildEngine()
        }
    }

    func stop() {
        guard isActive else { return }
        isActive = false
        removeObservers()
        if node.engine != nil { node.stop() }
        engine.stop()
        resetQueue()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Drops queued audio, e.g. when the connection ends.
    func reset() {
        dropQueued()
    }

    // MARK: Playback

    func play(_ chunk: AudioChunk) {
        guard isActive, !isMuted, !isInterrupted, let format else { return }
        if !engine.isRunning {
            restartEngineIfDue()
            guard engine.isRunning else { return }
        }
        let channels = Int(format.channelCount)
        let frameCount = chunk.pcm.count / (2 * channels)
        guard frameCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)),
              let channelData = buffer.floatChannelData else { return }
        buffer.frameLength = AVAudioFrameCount(frameCount)

        chunk.pcm.withUnsafeBytes { raw in
            for channel in 0..<channels {
                let destination = channelData[channel]
                for index in 0..<frameCount {
                    let offset = (index * channels + channel) * 2
                    let sample = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: Int16.self))
                    destination[index] = Float(sample) / 32768
                }
            }
        }

        let queuedFrames = queue.withLock { $0.frames }
        if Double(queuedFrames) / format.sampleRate > Self.maxQueuedSeconds {
            dropQueued()
        }

        let generation = queue.withLock { state -> Int in
            state.frames += frameCount
            return state.generation
        }
        node.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [queue] _ in
            queue.withLock { state in
                if state.generation == generation { state.frames = max(0, state.frames - frameCount) }
            }
        }
        if !node.isPlaying { node.play() }
    }

    private func dropQueued() {
        resetQueue()
        guard engine.isRunning else { return }
        node.stop()
    }

    private func resetQueue() {
        queue.withLock { state in
            state.frames = 0
            state.generation += 1
        }
    }

    // MARK: Engine

    /// Builds a fresh engine and graph for the current format and starts it.
    private func rebuildEngine() {
        if node.engine != nil { node.stop() }
        engine.stop()
        resetQueue()

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
        } catch {
            return
        }
        guard let format else { return }
        engine = AVAudioEngine()
        node = AVAudioPlayerNode()
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = isMuted ? 0 : 1
        engine.prepare()
        try? engine.start()
        lastRestart = Date()
    }

    private func restartEngineIfDue() {
        guard isActive, !isInterrupted, Date().timeIntervalSince(lastRestart) > 1 else { return }
        rebuildEngine()
    }

    private func addObservers() {
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()
        observers = [
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.restartEngineIfDue() }
            },
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: .main) { [weak self] note in
                let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                MainActor.assumeIsolated {
                    guard let self, let raw, let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
                    switch type {
                    case .began:
                        self.isInterrupted = true
                        self.resetQueue()
                    case .ended:
                        self.isInterrupted = false
                        self.rebuildEngine()
                    @unknown default:
                        break
                    }
                }
            },
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.engine.isRunning else { return }
                    self.restartEngineIfDue()
                }
            },
            center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.rebuildEngine() }
            },
        ]
    }

    private func removeObservers() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
    }
}
