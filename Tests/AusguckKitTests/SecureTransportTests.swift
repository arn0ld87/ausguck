import Foundation
import Network
import Testing
@testable import AusguckKit

/// Real TLS-PSK handshakes over the loopback interface.
@Suite(.serialized) struct SecureTransportTests {
    /// Starts a listener that sends one frame to every peer that completes the handshake.
    private func startListener(key: Data) async throws -> (NWListener, UInt16) {
        let listener = try NWListener(using: SecureTransport.parameters(key: key), on: .any)
        listener.newConnectionHandler = { connection in
            connection.stateUpdateHandler = { state in
                if case .ready = state {
                    let frame = Frame.json(.command, Command(.ping)).encoded()
                    connection.send(content: frame, completion: .contentProcessed { _ in })
                }
            }
            connection.start(queue: .global())
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let once = Once()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.claim() { continuation.resume(returning: listener.port?.rawValue ?? 0) }
                case .failed(let error):
                    if once.claim() { continuation.resume(throwing: error) }
                default: break
                }
            }
            listener.start(queue: .global())
        }
        return (listener, port)
    }

    /// Connects and returns the first frame, or nil when the handshake fails or nothing arrives.
    private func firstFrame(port: UInt16, key: Data) async -> Frame? {
        let connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!,
                                      using: SecureTransport.parameters(key: key))
        defer { connection.cancel() }
        return await withCheckedContinuation { continuation in
            let once = Once()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, _, _ in
                        var parser = FrameParser()
                        let frame = data.flatMap { try? parser.append($0).first }
                        if once.claim() { continuation.resume(returning: frame) }
                    }
                case .failed, .cancelled, .waiting:
                    if once.claim() { continuation.resume(returning: nil) }
                default: break
                }
            }
            connection.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
                if once.claim() { continuation.resume(returning: nil) }
            }
        }
    }

    @Test func sameKeyConnectsAndDelivers() async throws {
        let key = Pairing.makeKey()
        let (listener, port) = try await startListener(key: key)
        defer { listener.cancel() }
        let frame = await firstFrame(port: port, key: key)
        #expect(frame?.type == .command)
        #expect(try frame?.decode(Command.self) == Command(.ping))
    }

    @Test func wrongKeyIsRefused() async throws {
        let (listener, port) = try await startListener(key: Pairing.makeKey())
        defer { listener.cancel() }
        let frame = await firstFrame(port: port, key: Pairing.makeKey())
        #expect(frame == nil)
    }
}

/// Lets exactly one caller through, from any thread.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false
    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}
