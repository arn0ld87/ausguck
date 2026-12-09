import AusguckKit
import CoreImage
import CoreMedia
import Foundation

/// Connects one capture engine to the encoder and the server, and measures
/// what the status bar shows: frames per second and the microphone level.
/// Lives on the capture queues; reports to the model through `Readings`.
nonisolated final class StreamPipeline: CaptureSink, @unchecked Sendable {
    struct Readings: Sendable {
        /// Frames per second over the last second. 0 means the camera delivers nothing.
        var framesPerSecond: @Sendable (Int) -> Void = { _ in }
        /// 0...1, a few times per second.
        var microphoneLevel: @Sendable (Float) -> Void = { _ in }
    }

    private let server: RemoteServer
    private let readings: Readings
    private let encoder: VideoEncoder

    private let lock = NSLock()
    private var latestFrame: CVPixelBuffer?
    private var frameCount = 0
    private var countStart = Date()
    private var levelPeak: Float = 0
    private var levelStart = Date()

    init(server: RemoteServer, readings: Readings) {
        self.server = server
        self.readings = readings
        encoder = VideoEncoder { [server] config, frame in
            server.send(config: config, frame: frame)
        }
    }

    func requestKeyframe() { encoder.requestKeyframe() }

    /// Call when the last receiver left: frees the encoder, keeps the readings.
    func releaseEncoder() { encoder.reset() }

    /// Call when the session stops: frees the encoder and forgets the last picture.
    func reset() {
        encoder.reset()
        lock.withLock {
            latestFrame = nil
            frameCount = 0
            levelPeak = 0
        }
        readings.framesPerSecond(0)
        readings.microphoneLevel(0)
    }

    /// The newest camera picture as JPEG, held in memory only.
    func stillImage() -> Data? {
        guard let buffer = lock.withLock({ latestFrame }) else { return nil }
        let image = CIImage(cvPixelBuffer: buffer)
        let context = CIContext()
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return context.jpegRepresentation(of: image, colorSpace: space,
                                          options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.9])
    }

    // MARK: - CaptureSink

    func captured(video buffer: CVPixelBuffer, at time: CMTime) {
        let rate: Int? = lock.withLock {
            latestFrame = buffer
            frameCount += 1
            let elapsed = Date().timeIntervalSince(countStart)
            guard elapsed >= 1 else { return nil }
            defer { frameCount = 0; countStart = Date() }
            return Int((Double(frameCount) / elapsed).rounded())
        }
        if let rate { readings.framesPerSecond(rate) }
        // Encoding costs power. Do it only while someone is watching.
        if server.hasClients { encoder.encode(buffer, at: time) }
    }

    func captured(audio pcm: Data, at time: CMTime) {
        let peak: Float = pcm.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            var highest: Int32 = 0
            for sample in samples { highest = max(highest, abs(Int32(sample))) }
            return Float(highest) / Float(Int16.max)
        }
        let level: Float? = lock.withLock {
            levelPeak = max(levelPeak, peak)
            guard Date().timeIntervalSince(levelStart) >= 0.12 else { return nil }
            defer { levelPeak = 0; levelStart = Date() }
            return levelPeak
        }
        if let level { readings.microphoneLevel(level) }
        if server.hasClients {
            let micros = Int64((CMTimeGetSeconds(time) * 1_000_000).rounded())
            server.send(audio: AudioChunk(ptsMicroseconds: micros, pcm: pcm))
        }
    }
}
