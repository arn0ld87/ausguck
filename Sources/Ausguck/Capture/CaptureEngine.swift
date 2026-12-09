import AVFoundation

/// Receives what the capture devices deliver. Called on capture queues.
nonisolated protocol CaptureSink: AnyObject, Sendable {
    func captured(video buffer: CVPixelBuffer, at time: CMTime)
    /// PCM Int16 little endian, mono, `CaptureEngine.audioSampleRate`.
    func captured(audio pcm: Data, at time: CMTime)
}

nonisolated enum CaptureError: Error, Equatable {
    case cameraUnavailable
    case cameraInUse(String)
    case microphoneUnavailable
}

/// One live session: a camera, optionally the microphone, and the outputs that
/// feed the preview and the stream. Knows nothing about views or the network.
/// All session work happens on its own queue; AVCaptureSession blocks while it starts.
nonisolated final class CaptureEngine: NSObject, @unchecked Sendable,
    AVCaptureVideoDataOutputSampleBufferDelegate, AVCaptureAudioDataOutputSampleBufferDelegate {
    static let audioSampleRate = 24_000
    static let audioChannels = 1

    /// The preview layer attaches to this.
    let session = AVCaptureSession()

    private let queue = DispatchQueue(label: "ausguck.capture.session")
    private let videoQueue = DispatchQueue(label: "ausguck.capture.video")
    private let audioQueue = DispatchQueue(label: "ausguck.capture.audio")
    private let videoOutput = AVCaptureVideoDataOutput()
    private let audioOutput = AVCaptureAudioDataOutput()
    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private weak var sink: CaptureSink?

    init(sink: CaptureSink) {
        self.sink = sink
        super.init()
    }

    /// Starts the camera, and the microphone when `microphone` is true.
    /// A missing microphone does not stop the picture: the result says so.
    func start(sourceID: String, microphone: Bool,
               completion: @escaping @Sendable (_ camera: CaptureError?, _ microphone: CaptureError?) -> Void) {
        queue.async { [self] in
            guard let device = AVCaptureDevice(uniqueID: sourceID) else {
                completion(.cameraUnavailable, nil)
                return
            }
            session.beginConfiguration()
            removeEverything()
            if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
            do {
                let input = try AVCaptureDeviceInput(device: device)
                guard session.canAddInput(input) else { throw CaptureError.cameraUnavailable }
                session.addInput(input)
                videoInput = input
            } catch {
                session.commitConfiguration()
                completion(.cameraInUse(error.localizedDescription), nil)
                return
            }
            videoOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            ]
            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
            if session.canAddOutput(videoOutput) { session.addOutput(videoOutput) }

            let microphoneError = microphone ? addMicrophone() : nil
            session.commitConfiguration()
            session.startRunning()
            completion(nil, microphoneError)
        }
    }

    /// Adds or removes the microphone while the session runs. Muted means the
    /// microphone is not captured at all, so the system's indicator goes off too.
    func setMicrophone(enabled: Bool, completion: @escaping @Sendable (CaptureError?) -> Void) {
        queue.async { [self] in
            session.beginConfiguration()
            var error: CaptureError?
            if enabled {
                if audioInput == nil { error = addMicrophone() }
            } else {
                removeMicrophone()
            }
            session.commitConfiguration()
            completion(error)
        }
    }

    /// Stops both devices and releases them.
    func stop(completion: @escaping @Sendable () -> Void) {
        queue.async { [self] in
            if session.isRunning { session.stopRunning() }
            session.beginConfiguration()
            removeEverything()
            session.commitConfiguration()
            completion()
        }
    }

    // MARK: - Session queue

    private func addMicrophone() -> CaptureError? {
        guard let device = SourceCatalog.microphone(),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else { return .microphoneUnavailable }
        session.addInput(input)
        audioInput = input
        audioOutput.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: Self.audioSampleRate,
            AVNumberOfChannelsKey: Self.audioChannels,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        audioOutput.setSampleBufferDelegate(self, queue: audioQueue)
        if !session.outputs.contains(audioOutput), session.canAddOutput(audioOutput) {
            session.addOutput(audioOutput)
        }
        return nil
    }

    private func removeMicrophone() {
        if let audioInput { session.removeInput(audioInput) }
        audioInput = nil
        if session.outputs.contains(audioOutput) { session.removeOutput(audioOutput) }
    }

    private func removeEverything() {
        removeMicrophone()
        if let videoInput { session.removeInput(videoInput) }
        videoInput = nil
        if session.outputs.contains(videoOutput) { session.removeOutput(videoOutput) }
    }

    // MARK: - Capture queues

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        let time = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        if output === videoOutput {
            guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
            sink?.captured(video: buffer, at: time)
        } else if output === audioOutput {
            guard let block = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
            let length = CMBlockBufferGetDataLength(block)
            guard length > 0 else { return }
            var pcm = Data(count: length)
            let status = pcm.withUnsafeMutableBytes { bytes in
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: bytes.baseAddress!)
            }
            guard status == kCMBlockBufferNoErr else { return }
            sink?.captured(audio: pcm, at: time)
        }
    }
}
