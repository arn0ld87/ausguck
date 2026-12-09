import Foundation
import Testing
@testable import AusguckKit

struct WireProtocolTests {
    private let allTypes: [FrameType] = [.hello, .status, .videoConfig, .videoFrame, .audio, .command]

    private func header(type: UInt8, length: UInt32) -> Data {
        var d = Data([type])
        d.appendBigEndian(length)
        return d
    }

    @Test(arguments: [FrameType.hello, .status, .videoConfig, .videoFrame, .audio, .command])
    func frameRoundTrip(type: FrameType) throws {
        let frame = Frame(type: type, payload: Data([1, 2, 3, 250, 0, 7]))
        var parser = FrameParser()
        let out = try parser.append(frame.encoded())
        #expect(out == [frame])
    }

    @Test func encodedLayout() {
        let bytes = Frame(type: .command, payload: Data([9, 8])).encoded()
        #expect(Array(bytes) == [10, 0, 0, 0, 2, 9, 8])
    }

    @Test func emptyPayloadFrame() throws {
        let frame = Frame(type: .hello, payload: Data())
        #expect(frame.encoded().count == WireProtocol.headerSize)
        var parser = FrameParser()
        #expect(try parser.append(frame.encoded()) == [frame])
    }

    @Test func byteByByteDeliveryYieldsSameFrames() throws {
        let frames = allTypes.enumerated().map { i, t in
            Frame(type: t, payload: Data((0..<(i * 7)).map { UInt8(truncatingIfNeeded: $0 &+ i) }))
        }
        var stream = Data()
        for f in frames { stream.append(f.encoded()) }
        var parser = FrameParser()
        var got: [Frame] = []
        for byte in stream { got += try parser.append(Data([byte])) }
        #expect(got == frames)
    }

    @Test func twoFramesInOneChunk() throws {
        let a = Frame(type: .status, payload: Data([1]))
        let b = Frame(type: .audio, payload: Data([2, 3]))
        var parser = FrameParser()
        #expect(try parser.append(a.encoded() + b.encoded()) == [a, b])
    }

    @Test func headerSplitAcrossChunks() throws {
        let frame = Frame(type: .videoFrame, payload: Data([5, 6, 7]))
        let bytes = frame.encoded()
        var parser = FrameParser()
        #expect(try parser.append(bytes.prefix(2)).isEmpty)
        #expect(try parser.append(bytes.subdata(in: 2..<4)).isEmpty)
        #expect(try parser.append(bytes.suffix(from: 4)) == [frame])
    }

    @Test func chunkWithTrailingPartialFrame() throws {
        let a = Frame(type: .status, payload: Data([1]))
        let b = Frame(type: .audio, payload: Data([2, 3, 4]))
        let bytes = a.encoded() + b.encoded()
        var parser = FrameParser()
        #expect(try parser.append(bytes.prefix(bytes.count - 2)) == [a])
        #expect(try parser.append(bytes.suffix(2)) == [b])
    }

    @Test func oversizedPayloadThrowsFromHeaderAlone() {
        var parser = FrameParser()
        let length = WireProtocol.maxPayload + 1
        #expect(throws: WireError.payloadTooLarge(length)) {
            try parser.append(header(type: FrameType.videoFrame.rawValue, length: UInt32(length)))
        }
    }

    @Test func maxPayloadItselfIsAccepted() throws {
        var parser = FrameParser()
        let out = try parser.append(header(type: FrameType.videoFrame.rawValue, length: UInt32(WireProtocol.maxPayload)))
        #expect(out.isEmpty)
    }

    @Test func unknownFrameTypeThrows() {
        var parser = FrameParser()
        #expect(throws: WireError.unknownFrameType(99)) {
            try parser.append(header(type: 99, length: 0))
        }
    }

    @Test func videoConfigRoundTrip() throws {
        let config = VideoConfig(parameterSets: [Data([0x67, 1, 2, 3]), Data([0x68, 9])])
        let frame = config.frame()
        #expect(frame.type == .videoConfig)
        #expect(try VideoConfig(payload: frame.payload) == config)
    }

    @Test func videoConfigEmptyList() throws {
        let config = VideoConfig(parameterSets: [])
        #expect(try VideoConfig(payload: config.frame().payload) == config)
    }

    @Test func videoConfigMalformed() {
        #expect(throws: WireError.malformedPayload("videoConfig")) { try VideoConfig(payload: Data()) }
        // count 1, but no length field
        #expect(throws: WireError.malformedPayload("videoConfig")) { try VideoConfig(payload: Data([1, 0])) }
        // count 1, length 5, only 2 bytes follow
        #expect(throws: WireError.malformedPayload("videoConfig")) { try VideoConfig(payload: Data([1, 0, 5, 1, 2])) }
    }

    @Test(arguments: [(Int64(0), true), (Int64(123_456_789), false), (Int64(-1), true), (Int64(-9_000_000), false),
                      (Int64.max, true), (Int64.min, false)])
    func videoFrameRoundTrip(pts: Int64, key: Bool) throws {
        let vf = VideoFrame(ptsMicroseconds: pts, isKeyframe: key, data: Data([0, 0, 0, 2, 0x65, 0x88]))
        let frame = vf.frame()
        #expect(frame.type == .videoFrame)
        #expect(try VideoFrame(payload: frame.payload) == vf)
    }

    @Test func videoFrameEmptyData() throws {
        let vf = VideoFrame(ptsMicroseconds: 5, isKeyframe: false, data: Data())
        #expect(try VideoFrame(payload: vf.frame().payload) == vf)
    }

    @Test func videoFrameTooShort() {
        #expect(throws: WireError.malformedPayload("videoFrame")) { try VideoFrame(payload: Data(count: 8)) }
        #expect(throws: WireError.malformedPayload("videoFrame")) { try VideoFrame(payload: Data()) }
    }

    @Test func videoFrameWorksWithSlicedPayload() throws {
        let vf = VideoFrame(ptsMicroseconds: -42, isKeyframe: true, data: Data([1, 2, 3]))
        let padded = Data([0xAA, 0xBB]) + vf.frame().payload
        let slice = padded.suffix(from: 2)
        #expect(try VideoFrame(payload: slice) == vf)
    }

    @Test(arguments: [Int64(0), Int64(-1), Int64(1) << 40, Int64.min])
    func audioRoundTrip(pts: Int64) throws {
        let chunk = AudioChunk(ptsMicroseconds: pts, pcm: Data([1, 0, 255, 127, 0, 128]))
        let frame = chunk.frame()
        #expect(frame.type == .audio)
        #expect(try AudioChunk(payload: frame.payload) == chunk)
    }

    @Test func audioTooShort() {
        #expect(throws: WireError.malformedPayload("audio")) { try AudioChunk(payload: Data(count: 7)) }
    }

    @Test func helloRoundTrip() throws {
        let status = StreamStatus(live: true, micMuted: false, remoteStartAllowed: true, problem: "no camera")
        let hello = Hello(sourceName: "MacBook", videoWidth: 1280, videoHeight: 720, framesPerSecond: 30,
                          audioSampleRate: 48_000, audioChannels: 2, status: status)
        #expect(hello.version == WireProtocol.version)
        let frame = Frame.json(.hello, hello)
        #expect(frame.type == .hello)
        #expect(try frame.decode(Hello.self) == hello)
    }

    @Test func streamStatusRoundTripWithNilProblem() throws {
        let status = StreamStatus(live: false, micMuted: true, remoteStartAllowed: false)
        #expect(status.problem == nil)
        #expect(try Frame.json(.status, status).decode(StreamStatus.self) == status)
    }

    @Test(arguments: [Command.Kind.startLive, .stopLive, .requestKeyframe, .ping])
    func commandRoundTrip(kind: Command.Kind) throws {
        let frame = Frame.json(.command, Command(kind))
        #expect(try frame.decode(Command.self) == Command(kind))
    }

    @Test func jsonThroughParser() throws {
        let frame = Frame.json(.command, Command(.startLive))
        var parser = FrameParser()
        let out = try parser.append(frame.encoded())
        #expect(try out.first?.decode(Command.self) == Command(.startLive))
    }

    @Test func decodeGarbageThrowsMalformedPayload() {
        let frame = Frame(type: .hello, payload: Data("not json".utf8))
        #expect(throws: WireError.malformedPayload("Hello")) { try frame.decode(Hello.self) }
    }
}
