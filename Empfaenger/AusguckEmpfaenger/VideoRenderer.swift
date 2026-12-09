import AVFoundation
import AusguckKit
import CoreMedia
import SwiftUI
import UIKit

/// Turns H.264 parameter sets and AVCC frames into sample buffers and shows
/// them on an AVSampleBufferDisplayLayer, as soon as they arrive.
@MainActor
final class VideoRenderer {
    let displayLayer = AVSampleBufferDisplayLayer()
    /// Called when decoding needs a fresh keyframe from the Mac. Rate limited.
    var onNeedKeyframe: (@MainActor () -> Void)?

    private var parameterSets: [Data] = []
    private var formatDescription: CMVideoFormatDescription?
    /// Until a keyframe arrives, delta frames cannot be decoded and are dropped.
    private var awaitingKeyframe = true
    private var lastKeyframeRequest = Date.distantPast

    init() {
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = UIColor.clear.cgColor
    }

    func configure(_ config: VideoConfig) {
        let sets = config.parameterSets
        guard !sets.isEmpty, sets.allSatisfy({ !$0.isEmpty }) else { return }
        if sets == parameterSets, formatDescription != nil { return }

        let flat = sets.flatMap { [UInt8]($0) }
        let sizes = sets.map(\.count)
        var created: CMVideoFormatDescription?
        let status: OSStatus = flat.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return kCMFormatDescriptionBridgeError_InvalidParameter }
            var pointers: [UnsafePointer<UInt8>] = []
            var offset = 0
            for size in sizes {
                pointers.append(base + offset)
                offset += size
            }
            return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                allocator: kCFAllocatorDefault,
                parameterSetCount: pointers.count,
                parameterSetPointers: pointers,
                parameterSetSizes: sizes,
                nalUnitHeaderLength: 4,
                formatDescriptionOut: &created
            )
        }
        guard status == noErr, let created else {
            requestKeyframe()
            return
        }
        parameterSets = sets
        formatDescription = created
    }

    func enqueue(_ frame: VideoFrame) {
        let renderer = displayLayer.sampleBufferRenderer
        if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
            renderer.flush()
            awaitingKeyframe = true
        }
        if awaitingKeyframe {
            guard frame.isKeyframe else {
                requestKeyframe()
                return
            }
            guard formatDescription != nil else { return }
            awaitingKeyframe = false
        }
        guard let formatDescription, let sampleBuffer = Self.makeSampleBuffer(frame, format: formatDescription) else {
            awaitingKeyframe = true
            requestKeyframe()
            return
        }
        renderer.enqueue(sampleBuffer)
        if renderer.status == .failed {
            renderer.flush()
            awaitingKeyframe = true
            requestKeyframe()
        }
    }

    /// Drops everything queued and the shown picture; the next frame must be a keyframe.
    func reset() {
        displayLayer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        awaitingKeyframe = true
    }

    private func requestKeyframe() {
        let now = Date()
        guard now.timeIntervalSince(lastKeyframeRequest) >= 1 else { return }
        lastKeyframeRequest = now
        onNeedKeyframe?()
    }

    private static func makeSampleBuffer(_ frame: VideoFrame, format: CMVideoFormatDescription) -> CMSampleBuffer? {
        let length = frame.data.count
        guard length > 4 else { return nil }

        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: length,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: length,
            flags: kCMBlockBufferAssureMemoryNowFlag,
            blockBufferOut: &block
        ) == kCMBlockBufferNoErr, let block else { return nil }

        let copied = frame.data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return OSStatus(kCMBlockBufferBadPointerParameterErr) }
            return CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0, dataLength: length)
        }
        guard copied == kCMBlockBufferNoErr else { return nil }

        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: CMTime(value: frame.ptsMicroseconds, timescale: 1_000_000),
            decodeTimeStamp: .invalid
        )
        var size = length
        var sampleBuffer: CMSampleBuffer?
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: format,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &size,
            sampleBufferOut: &sampleBuffer
        ) == noErr, let sampleBuffer else { return nil }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: true),
           CFArrayGetCount(attachments) > 0 {
            let dictionary = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dictionary,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
            if !frame.isKeyframe {
                CFDictionarySetValue(
                    dictionary,
                    Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                    Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
                )
            }
        }
        return sampleBuffer
    }
}

/// Hosts the renderer's display layer, aspect-fit inside the view.
struct VideoLayerView: UIViewRepresentable {
    let displayLayer: AVSampleBufferDisplayLayer

    func makeUIView(context: Context) -> VideoHostView {
        VideoHostView(displayLayer: displayLayer)
    }

    func updateUIView(_ uiView: VideoHostView, context: Context) {}
}

final class VideoHostView: UIView {
    private let displayLayer: AVSampleBufferDisplayLayer

    init(displayLayer: AVSampleBufferDisplayLayer) {
        self.displayLayer = displayLayer
        super.init(frame: .zero)
        backgroundColor = .clear
        layer.addSublayer(displayLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        displayLayer.frame = bounds
        CATransaction.commit()
    }
}
