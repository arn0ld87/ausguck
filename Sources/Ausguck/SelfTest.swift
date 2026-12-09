import AppKit
import AusguckKit
import CoreMedia
import CoreVideo
import Network
import VideoToolbox

/// Self-test for agents: runs the app's real stream path and storage guard
/// without a camera, prints PASS or FAIL per check, and quits with 0 or 1.
///   Ausguck --selftest            (tools/selftest.sh does this)
/// Synthetic frames go through the real encoder and the real TLS server to a
/// loopback receiver. No camera, no microphone, no keychain, no saved settings.
@MainActor
enum SelfTest {
    static var requested: Bool { CommandLine.arguments.contains("--selftest") }
    /// Read by AppDelegate.applicationWillTerminate.
    static var exitCode: Int32 = 0
    private static var failures = 0
    private static var count = 0

    static func runIfRequested(model: AppModel) {
        guard requested else { return }
        // Print each line at once, so a crash keeps the lines before it.
        setvbuf(stdout, nil, _IOLBF, 0)
        Task {
            await stream(model: model)
            storage()
            print(failures == 0 ? "SELFTEST PASS \(count) checks" : "SELFTEST FAIL \(failures) of \(count) checks")
            finish(code: failures == 0 ? 0 : 1)
        }
    }

    // MARK: - Stream

    private static func stream(model: AppModel) async {
        guard let port = await model.waitUntilListening() else {
            check("the server listens", false, "\(model.serverState)")
            return
        }
        check("the server listens", true)

        let stranger = LoopbackReceiver(port: port, key: Pairing.makeKey())
        stranger.start()
        try? await Task.sleep(for: .seconds(2))
        check("a receiver with the wrong key gets nothing", stranger.frames().isEmpty && !stranger.isReady)
        check("a rejected receiver does not count as connected", model.clients.isEmpty)
        stranger.stop()

        let receiver = LoopbackReceiver(port: port, key: model.key)
        receiver.start()
        let hello = await receiver.wait(for: .hello)
        check("a paired receiver gets the greeting", hello != nil)
        if let hello, let greeting = try? hello.decode(Hello.self) {
            check("the greeting describes the stream",
                  greeting.videoWidth == VideoEncoder.width && greeting.audioSampleRate == CaptureEngine.audioSampleRate)
            check("the greeting says the camera is off", greeting.status.live == false)
        }
        try? await Task.sleep(for: .milliseconds(300))
        check("the Mac shows the receiver as connected", model.clients.count == 1)
        check("a receiver on this Mac is not shown as remote", model.remoteClients.isEmpty)

        // Two seconds of moving test picture and a tone, through the real pipeline.
        let tone = Data((0..<2400).flatMap { index -> [UInt8] in
            let sample = Int16(sin(Double(index) * 0.2) * 12_000)
            return [UInt8(truncatingIfNeeded: sample), UInt8(truncatingIfNeeded: sample >> 8)]
        })
        let start = CMClockGetTime(CMClockGetHostTimeClock())
        for index in 0..<30 {
            let time = CMTimeAdd(start, CMTime(value: CMTimeValue(index), timescale: 15))
            if let buffer = testPicture(step: index) { model.pipeline.captured(video: buffer, at: time) }
            model.pipeline.captured(audio: tone, at: time)
            try? await Task.sleep(for: .milliseconds(66))
        }
        let config = await receiver.wait(for: .videoConfig)
        check("the receiver gets H.264 parameter sets",
              (config.flatMap { try? VideoConfig(payload: $0.payload) }?.parameterSets.count ?? 0) >= 2)
        let video = receiver.frames().filter { $0.type == .videoFrame }.compactMap { try? VideoFrame(payload: $0.payload) }
        check("the receiver gets encoded video", video.count >= 10, "\(video.count) frames")
        check("the first video frame is a keyframe", video.first?.isKeyframe == true)
        let order = receiver.frames().map(\.type)
        check("parameter sets arrive before the first frame",
              (order.firstIndex(of: .videoConfig) ?? .max) < (order.firstIndex(of: .videoFrame) ?? .min))
        let audio = receiver.frames().filter { $0.type == .audio }.compactMap { try? AudioChunk(payload: $0.payload) }
        check("the receiver gets audio", audio.count >= 20, "\(audio.count) chunks")
        check("audio arrives unchanged", audio.first?.pcm == tone)
        check("the video decodes to full-size pictures", decodedPictures(config: config, frames: video) >= 10)
        check("the picture can be captured as a still", (model.pipeline.stillImage()?.count ?? 0) > 1000)

        receiver.send(Command(.requestKeyframe))
        let before = video.count
        for index in 30..<36 {
            let time = CMTimeAdd(start, CMTime(value: CMTimeValue(index), timescale: 15))
            if let buffer = testPicture(step: index) { model.pipeline.captured(video: buffer, at: time) }
            try? await Task.sleep(for: .milliseconds(66))
        }
        try? await Task.sleep(for: .milliseconds(400))
        let later = receiver.frames().filter { $0.type == .videoFrame }.compactMap { try? VideoFrame(payload: $0.payload) }
        check("a keyframe request is answered", later.dropFirst(before).contains { $0.isKeyframe })

        model.remoteStartAllowed = false
        let status = await receiver.wait(for: .status)
        check("a changed setting reaches the receiver",
              (status.flatMap { try? $0.decode(StreamStatus.self) })?.remoteStartAllowed == false)
        receiver.send(Command(.startLive))
        try? await Task.sleep(for: .milliseconds(500))
        check("a remote start is ignored when it is switched off", model.phase == .idle)

        receiver.stop()
        try? await Task.sleep(for: .milliseconds(600))
        check("the Mac notices the receiver leaving", model.clients.isEmpty)

        model.remoteEnabled = false
        try? await Task.sleep(for: .milliseconds(500))
        let late = LoopbackReceiver(port: port, key: model.key)
        late.start()
        try? await Task.sleep(for: .seconds(1))
        check("nothing listens when remote access is off", !late.isReady)
        late.stop()
    }

    /// A 720p picture with a moving bar, in the camera's pixel format.
    static func testPicture(step: Int) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        CVPixelBufferCreate(nil, VideoEncoder.width, VideoEncoder.height,
                            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, attributes, &buffer)
        guard let buffer else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        if let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) {
            let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
            let bar = (step * 40) % VideoEncoder.width
            for row in 0..<VideoEncoder.height {
                let line = luma.advanced(by: row * stride)
                memset(line, 60, VideoEncoder.width)
                memset(line.advanced(by: bar), 220, min(80, VideoEncoder.width - bar))
            }
        }
        if let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) {
            memset(chroma, 128, CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) * VideoEncoder.height / 2)
        }
        return buffer
    }

    /// Decodes the received stream the way a receiver does: a format
    /// description from the parameter sets, then each AVCC frame.
    private static func decodedPictures(config: Frame?, frames: [VideoFrame]) -> Int {
        guard let sets = (config.flatMap { try? VideoConfig(payload: $0.payload) })?.parameterSets, sets.count >= 2 else { return 0 }
        var format: CMVideoFormatDescription?
        let made: OSStatus = sets[0].withUnsafeBytes { sps in
            sets[1].withUnsafeBytes { pps in
                let pointers = [sps.bindMemory(to: UInt8.self).baseAddress!, pps.bindMemory(to: UInt8.self).baseAddress!]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: nil, parameterSetCount: 2, parameterSetPointers: pointers,
                    parameterSetSizes: [sets[0].count, sets[1].count], nalUnitHeaderLength: 4, formatDescriptionOut: &format)
            }
        }
        guard made == noErr, let format else { return 0 }
        var session: VTDecompressionSession?
        guard VTDecompressionSessionCreate(allocator: nil, formatDescription: format, decoderSpecification: nil,
                                           imageBufferAttributes: nil, outputCallback: nil,
                                           decompressionSessionOut: &session) == noErr, let session else { return 0 }
        defer { VTDecompressionSessionInvalidate(session) }
        nonisolated(unsafe) var pictures = 0
        for frame in frames {
            var block: CMBlockBuffer?
            guard CMBlockBufferCreateWithMemoryBlock(
                allocator: nil, memoryBlock: nil, blockLength: frame.data.count, blockAllocator: nil,
                customBlockSource: nil, offsetToData: 0, dataLength: frame.data.count, flags: 0,
                blockBufferOut: &block) == noErr, let block else { continue }
            _ = frame.data.withUnsafeBytes {
                CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: frame.data.count)
            }
            var sample: CMSampleBuffer?
            var size = frame.data.count
            guard CMSampleBufferCreateReady(
                allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: 1,
                sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1,
                sampleSizeArray: &size, sampleBufferOut: &sample) == noErr, let sample else { continue }
            VTDecompressionSessionDecodeFrame(session, sampleBuffer: sample, flags: [], infoFlagsOut: nil) { status, _, image, _, _ in
                if status == noErr, let image, CVPixelBufferGetWidth(image) == VideoEncoder.width,
                   CVPixelBufferGetHeight(image) == VideoEncoder.height { pictures += 1 }
            }
        }
        VTDecompressionSessionWaitForAsynchronousFrames(session)
        return pictures
    }

    // MARK: - Storage

    private static func storage() {
        let payload = Data("Ausguck self-test".utf8)

        // A volume that is not connected. Nothing may appear under /Volumes.
        let ghost = "/Volumes/Ausguck-Selbsttest-\(UUID().uuidString.prefix(8))"
        let missing = StorageGuard(policy: StoragePolicy(mediaPath: ghost + "/Medien", volumeUUID: UUID().uuidString))
        check("a missing volume blocks the write", missing.save(payload, name: "test.jpg") == .failure(.volumeMissing))
        check("no stand-in folder appears under /Volumes", !FileManager.default.fileExists(atPath: ghost))

        let home = StorageGuard(policy: StoragePolicy(
            mediaPath: NSHomeDirectory() + "/Ausguck-Selbsttest", volumeUUID: UUID().uuidString))
        check("a folder on the Mac is refused", home.save(payload, name: "test.jpg") == .failure(.notExternalPath))
        check("nothing was created on the Mac", !FileManager.default.fileExists(atPath: NSHomeDirectory() + "/Ausguck-Selbsttest"))

        guard let real = StorageGuard.configured() else {
            check("the media volume is configured", false, "start the app from the external volume, or set APP_MEDIA_PATH and APP_MEDIA_UUID")
            return
        }
        let folder = real.policy.mediaPath + "/.selbsttest-\(UUID().uuidString.prefix(8))"
        let impostor = StorageGuard(policy: StoragePolicy(mediaPath: folder, volumeUUID: UUID().uuidString))
        check("another disk at the same mount point is refused", impostor.save(payload, name: "test.jpg") == .failure(.wrongVolume))
        check("the refused write left nothing behind", !FileManager.default.fileExists(atPath: folder))

        let full = StorageGuard(policy: StoragePolicy(mediaPath: folder, volumeUUID: real.policy.volumeUUID,
                                                      minimumFreeBytes: .max))
        if case .failure(.full) = full.save(payload, name: "test.jpg") { check("a full volume blocks the write", true) }
        else { check("a full volume blocks the write", false) }

        let good = StorageGuard(policy: StoragePolicy(mediaPath: folder, volumeUUID: real.policy.volumeUUID))
        switch good.save(payload, name: "test.jpg") {
        case .success(let file):
            check("the configured volume accepts the write", (try? Data(contentsOf: file)) == payload)
            let uuid = try? file.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
            check("the file is on the configured volume", uuid == real.policy.volumeUUID)
            let leftovers = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            check("no partial file is left", leftovers == ["test.jpg"], "\(leftovers)")
        case .failure(let problem):
            check("the configured volume accepts the write", false, "\(problem)")
        }
        // Remove only what this test created.
        try? FileManager.default.removeItem(atPath: folder)
    }

    // MARK: - Reporting

    private static func check(_ name: String, _ ok: Bool, _ detail: String = "") {
        count += 1
        if !ok { failures += 1 }
        print(ok ? "PASS \(name)" : "FAIL \(name)\(detail.isEmpty ? "" : ": \(detail)")")
    }

    /// Quits through NSApp.terminate, never exit(), and closes sheets first:
    /// an open sheet refuses terminate, and the run would wait forever.
    static func finish(code: Int32) {
        exitCode = code
        for window in NSApp.windows { if let sheet = window.attachedSheet { window.endSheet(sheet) } }
        NSApp.terminate(nil)
    }
}

/// A receiver on this Mac, speaking the same protocol as the iPhone app.
nonisolated final class LoopbackReceiver: @unchecked Sendable {
    private let connection: NWConnection
    private let lock = NSLock()
    private var parser = FrameParser()
    private var received: [Frame] = []
    private var ready = false
    private var cursor: [FrameType: Int] = [:]

    init(port: UInt16, key: Data) {
        connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!,
                                  using: SecureTransport.parameters(key: key))
    }

    var isReady: Bool { lock.withLock { ready } }
    func frames() -> [Frame] { lock.withLock { received } }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, case .ready = state else { return }
            lock.withLock { ready = true }
            receive()
        }
        connection.start(queue: .global())
    }

    func stop() { connection.cancel() }

    func send(_ command: Command) {
        connection.send(content: Frame.json(.command, command).encoded(), completion: .contentProcessed { _ in })
    }

    /// The next frame of `type` that this method has not returned yet, within five seconds.
    func wait(for type: FrameType) async -> Frame? {
        for _ in 0..<50 {
            let found: Frame? = lock.withLock {
                let matches = received.filter { $0.type == type }
                let index = cursor[type, default: 0]
                guard matches.count > index else { return nil }
                cursor[type] = matches.count
                return matches.last
            }
            if let found { return found }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { [weak self] data, _, done, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                lock.withLock {
                    if let frames = try? parser.append(data) { received.append(contentsOf: frames) }
                }
            }
            if done || error != nil { return }
            receive()
        }
    }
}

/// A test signal instead of the camera: a moving bar and a 440 Hz tone, sent
/// through the real encoder and server. For checking a receiver end to end
/// without camera permission.
///   APP_TEST_PAIRING='ausguck://pair?host=127.0.0.1&port=47811&key=…' Ausguck --testbild
@MainActor
enum TestSignal {
    static var requested: Bool { CommandLine.arguments.contains("--testbild") }

    static var setup: AppModel.TestSetup? {
        guard requested, let text = ProcessInfo.processInfo.environment["APP_TEST_PAIRING"],
              let pairing = Pairing(url: text) else { return nil }
        return .init(key: pairing.key, port: pairing.port, host: pairing.host)
    }

    static func runIfRequested(model: AppModel) {
        guard requested else { return }
        model.stageTestSignal()
        Task {
            let start = CMClockGetTime(CMClockGetHostTimeClock())
            var step = 0
            var phase = 0.0
            while !Task.isCancelled {
                let time = CMTimeAdd(start, CMTime(value: CMTimeValue(step), timescale: 15))
                if let buffer = SelfTest.testPicture(step: step) { model.pipeline.captured(video: buffer, at: time) }
                var tone = Data(capacity: 3200)
                for _ in 0..<1600 {
                    let sample = Int16(sin(phase) * 9000)
                    phase += 2 * .pi * 440 / Double(CaptureEngine.audioSampleRate)
                    tone.append(UInt8(truncatingIfNeeded: sample))
                    tone.append(UInt8(truncatingIfNeeded: sample >> 8))
                }
                model.pipeline.captured(audio: tone, at: time)
                step += 1
                try? await Task.sleep(for: .milliseconds(66))
            }
        }
    }
}
