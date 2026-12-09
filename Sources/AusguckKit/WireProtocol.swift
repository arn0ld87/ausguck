import Foundation

/// The wire format between the Mac app (sender) and a receiver.
///
/// Every message is one frame on a TLS-PSK protected TCP stream:
///
///     [type: UInt8][length: UInt32 big endian][payload: length bytes]
///
/// Payloads:
/// - `hello`, `status`, `command`: UTF-8 JSON (`Hello`, `StreamStatus`, `Command`).
/// - `videoConfig`: `[count: UInt8]` then per parameter set `[length: UInt16 BE][bytes]`
///   (H.264 SPS first, then PPS).
/// - `videoFrame`: `[pts: Int64 BE, microseconds][flags: UInt8, bit 0 = keyframe][AVCC data]`
///   (4-byte big-endian NAL length prefixes).
/// - `audio`: `[pts: Int64 BE, microseconds][PCM: Int16 little endian, interleaved]`.
public enum WireProtocol {
    public static let version = 1
    public static let defaultPort: UInt16 = 47_800
    /// Largest payload a peer may announce. A keyframe at 720p stays far below this.
    public static let maxPayload = 4 * 1024 * 1024
    public static let headerSize = 5
}

public enum FrameType: UInt8, Sendable {
    case hello = 1
    case status = 2
    case videoConfig = 3
    case videoFrame = 4
    case audio = 5
    case command = 10
}

public struct Frame: Sendable, Equatable {
    public var type: FrameType
    public var payload: Data

    public init(type: FrameType, payload: Data) {
        self.type = type
        self.payload = payload
    }

    /// The bytes to put on the wire.
    public func encoded() -> Data {
        var out = Data(capacity: WireProtocol.headerSize + payload.count)
        out.append(type.rawValue)
        out.appendBigEndian(UInt32(payload.count))
        out.append(payload)
        return out
    }
}

public enum WireError: Error, Equatable {
    case unknownFrameType(UInt8)
    case payloadTooLarge(Int)
    case malformedPayload(String)
}

/// Turns a byte stream back into frames. Feed it whatever the socket delivers.
public struct FrameParser: Sendable {
    private var buffer = Data()

    public init() {}

    public mutating func append(_ data: Data) throws -> [Frame] {
        buffer.append(data)
        var frames: [Frame] = []
        while buffer.count >= WireProtocol.headerSize {
            let start = buffer.startIndex
            let rawType = buffer[start]
            let length = Int(buffer.readBigEndianUInt32(at: start + 1))
            guard length <= WireProtocol.maxPayload else { throw WireError.payloadTooLarge(length) }
            guard let type = FrameType(rawValue: rawType) else { throw WireError.unknownFrameType(rawType) }
            let total = WireProtocol.headerSize + length
            guard buffer.count >= total else { break }
            let payload = buffer.subdata(in: (start + WireProtocol.headerSize)..<(start + total))
            frames.append(Frame(type: type, payload: payload))
            buffer.removeSubrange(start..<(start + total))
        }
        return frames
    }
}

// MARK: - JSON messages

public struct Hello: Codable, Sendable, Equatable {
    public var version: Int
    public var sourceName: String
    public var videoWidth: Int
    public var videoHeight: Int
    public var framesPerSecond: Int
    public var audioSampleRate: Int
    public var audioChannels: Int
    public var status: StreamStatus

    public init(version: Int = WireProtocol.version, sourceName: String, videoWidth: Int, videoHeight: Int,
                framesPerSecond: Int, audioSampleRate: Int, audioChannels: Int, status: StreamStatus) {
        self.version = version
        self.sourceName = sourceName
        self.videoWidth = videoWidth
        self.videoHeight = videoHeight
        self.framesPerSecond = framesPerSecond
        self.audioSampleRate = audioSampleRate
        self.audioChannels = audioChannels
        self.status = status
    }
}

public struct StreamStatus: Codable, Sendable, Equatable {
    /// The Mac is capturing and sending.
    public var live: Bool
    /// The Mac's microphone is muted: no audio frames are sent.
    public var micMuted: Bool
    /// The receiver may start and stop the live session.
    public var remoteStartAllowed: Bool
    /// Why the Mac cannot go live right now (permission denied, no camera). Nil when fine.
    public var problem: String?

    public init(live: Bool, micMuted: Bool, remoteStartAllowed: Bool, problem: String? = nil) {
        self.live = live
        self.micMuted = micMuted
        self.remoteStartAllowed = remoteStartAllowed
        self.problem = problem
    }
}

public struct Command: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        case startLive, stopLive, requestKeyframe, ping
    }
    public var kind: Kind
    public init(_ kind: Kind) { self.kind = kind }
}

public extension Frame {
    static func json<T: Encodable>(_ type: FrameType, _ value: T) -> Frame {
        // These types hold only strings, numbers, and booleans: encoding cannot fail.
        Frame(type: type, payload: (try? JSONEncoder().encode(value)) ?? Data())
    }

    func decode<T: Decodable>(_ type: T.Type) throws -> T {
        do { return try JSONDecoder().decode(T.self, from: payload) } catch {
            throw WireError.malformedPayload("\(T.self)")
        }
    }
}

// MARK: - Media payloads

public struct VideoConfig: Sendable, Equatable {
    /// H.264 parameter sets without start codes: SPS, then PPS.
    public var parameterSets: [Data]
    public init(parameterSets: [Data]) { self.parameterSets = parameterSets }

    public func frame() -> Frame {
        var out = Data([UInt8(parameterSets.count)])
        for set in parameterSets {
            out.appendBigEndian(UInt16(set.count))
            out.append(set)
        }
        return Frame(type: .videoConfig, payload: out)
    }

    public init(payload: Data) throws {
        guard let count = payload.first else { throw WireError.malformedPayload("videoConfig") }
        var sets: [Data] = []
        var offset = payload.startIndex + 1
        for _ in 0..<count {
            guard offset + 2 <= payload.endIndex else { throw WireError.malformedPayload("videoConfig") }
            let length = Int(payload.readBigEndianUInt16(at: offset))
            offset += 2
            guard offset + length <= payload.endIndex else { throw WireError.malformedPayload("videoConfig") }
            sets.append(payload.subdata(in: offset..<(offset + length)))
            offset += length
        }
        parameterSets = sets
    }
}

public struct VideoFrame: Sendable, Equatable {
    public var ptsMicroseconds: Int64
    public var isKeyframe: Bool
    /// AVCC: each NAL unit has a 4-byte big-endian length prefix.
    public var data: Data

    public init(ptsMicroseconds: Int64, isKeyframe: Bool, data: Data) {
        self.ptsMicroseconds = ptsMicroseconds
        self.isKeyframe = isKeyframe
        self.data = data
    }

    public func frame() -> Frame {
        var out = Data(capacity: 9 + data.count)
        out.appendBigEndian(UInt64(bitPattern: ptsMicroseconds))
        out.append(isKeyframe ? 1 : 0)
        out.append(data)
        return Frame(type: .videoFrame, payload: out)
    }

    public init(payload: Data) throws {
        guard payload.count >= 9 else { throw WireError.malformedPayload("videoFrame") }
        let start = payload.startIndex
        ptsMicroseconds = Int64(bitPattern: payload.readBigEndianUInt64(at: start))
        isKeyframe = payload[start + 8] & 1 == 1
        data = payload.subdata(in: (start + 9)..<payload.endIndex)
    }
}

public struct AudioChunk: Sendable, Equatable {
    public var ptsMicroseconds: Int64
    /// Int16 little endian, interleaved.
    public var pcm: Data

    public init(ptsMicroseconds: Int64, pcm: Data) {
        self.ptsMicroseconds = ptsMicroseconds
        self.pcm = pcm
    }

    public func frame() -> Frame {
        var out = Data(capacity: 8 + pcm.count)
        out.appendBigEndian(UInt64(bitPattern: ptsMicroseconds))
        out.append(pcm)
        return Frame(type: .audio, payload: out)
    }

    public init(payload: Data) throws {
        guard payload.count >= 8 else { throw WireError.malformedPayload("audio") }
        let start = payload.startIndex
        ptsMicroseconds = Int64(bitPattern: payload.readBigEndianUInt64(at: start))
        pcm = payload.subdata(in: (start + 8)..<payload.endIndex)
    }
}

// MARK: - Byte helpers

extension Data {
    mutating func appendBigEndian<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.bigEndian) { append(contentsOf: $0) }
    }

    func readBigEndianUInt16(at index: Index) -> UInt16 {
        UInt16(self[index]) << 8 | UInt16(self[index + 1])
    }

    func readBigEndianUInt32(at index: Index) -> UInt32 {
        (0..<4).reduce(UInt32(0)) { $0 << 8 | UInt32(self[index + $1]) }
    }

    func readBigEndianUInt64(at index: Index) -> UInt64 {
        (0..<8).reduce(UInt64(0)) { $0 << 8 | UInt64(self[index + $1]) }
    }
}
