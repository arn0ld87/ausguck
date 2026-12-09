import AusguckKit
import CoreMedia
import VideoToolbox

/// Hardware H.264 encoder tuned for a live view over a mobile link:
/// 720p, 15 frames per second, no frame reordering, a keyframe every two seconds.
/// Everything stays in memory.
nonisolated final class VideoEncoder: @unchecked Sendable {
    static let width = 1280
    static let height = 720
    static let framesPerSecond = 15
    static let bitrate = 900_000

    private let lock = NSLock()
    private var session: VTCompressionSession?
    private var lastTime = CMTime.invalid
    private var keyframeWanted = true
    private let output: @Sendable (VideoConfig?, VideoFrame) -> Void

    /// `output` gets every encoded frame, with the parameter sets on keyframes.
    init(output: @escaping @Sendable (VideoConfig?, VideoFrame) -> Void) {
        self.output = output
    }

    /// The next frame becomes a keyframe (a receiver joined or lost sync).
    func requestKeyframe() {
        lock.withLock { keyframeWanted = true }
    }

    func encode(_ buffer: CVPixelBuffer, at time: CMTime) {
        let (session, forceKeyframe): (VTCompressionSession?, Bool) = lock.withLock {
            // The camera delivers up to 30 frames per second. Keep every second one.
            if lastTime.isValid {
                let gap = CMTimeGetSeconds(CMTimeSubtract(time, lastTime))
                if gap >= 0, gap < 1.0 / Double(Self.framesPerSecond) - 0.008 { return (nil, false) }
            }
            lastTime = time
            if self.session == nil { self.session = makeSession() }
            let force = keyframeWanted
            keyframeWanted = false
            return (self.session, force)
        }
        guard let session else { return }
        let properties: CFDictionary? = forceKeyframe
            ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let handler = output
        VTCompressionSessionEncodeFrame(
            session, imageBuffer: buffer, presentationTimeStamp: time,
            duration: CMTime(value: 1, timescale: CMTimeScale(Self.framesPerSecond)),
            frameProperties: properties, infoFlagsOut: nil
        ) { status, _, sample in
            guard status == noErr, let sample, let encoded = Self.unpack(sample) else { return }
            handler(encoded.0, encoded.1)
        }
    }

    /// Releases the encoder. The next `encode` builds a new one and starts with a keyframe.
    func reset() {
        let old: VTCompressionSession? = lock.withLock {
            defer { session = nil; lastTime = .invalid; keyframeWanted = true }
            return session
        }
        if let old { VTCompressionSessionInvalidate(old) }
    }

    private func makeSession() -> VTCompressionSession? {
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: nil, width: Int32(Self.width), height: Int32(Self.height),
            codecType: kCMVideoCodecType_H264, encoderSpecification: nil, imageBufferAttributes: nil,
            compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &session)
        guard status == noErr, let session else { return nil }
        let settings: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_Main_AutoLevel,
            kVTCompressionPropertyKey_AverageBitRate: Self.bitrate,
            kVTCompressionPropertyKey_ExpectedFrameRate: Self.framesPerSecond,
            kVTCompressionPropertyKey_MaxKeyFrameInterval: Self.framesPerSecond * 2,
            kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration: 2,
        ]
        VTSessionSetProperties(session, propertyDictionary: settings as CFDictionary)
        VTCompressionSessionPrepareToEncodeFrames(session)
        return session
    }

    private static func unpack(_ sample: CMSampleBuffer) -> (VideoConfig?, VideoFrame)? {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        let length = CMBlockBufferGetDataLength(block)
        guard length > 0 else { return nil }
        var data = Data(count: length)
        let copied = data.withUnsafeMutableBytes { bytes in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: bytes.baseAddress!)
        }
        guard copied == kCMBlockBufferNoErr else { return nil }

        var notSync = false
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]] {
            notSync = attachments.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false
        }
        let isKeyframe = !notSync
        var config: VideoConfig?
        if isKeyframe, let format = CMSampleBufferGetFormatDescription(sample) {
            var count = 0
            CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
                parameterSetCountOut: &count, nalUnitHeaderLengthOut: nil)
            var sets: [Data] = []
            for index in 0..<count {
                var pointer: UnsafePointer<UInt8>?
                var size = 0
                let status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    format, parameterSetIndex: index, parameterSetPointerOut: &pointer, parameterSetSizeOut: &size,
                    parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil)
                if status == noErr, let pointer { sets.append(Data(bytes: pointer, count: size)) }
            }
            if sets.count >= 2 { config = VideoConfig(parameterSets: sets) }
        }
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        let micros = Int64((CMTimeGetSeconds(pts) * 1_000_000).rounded())
        return (config, VideoFrame(ptsMicroseconds: micros, isKeyframe: isKeyframe, data: data))
    }
}
