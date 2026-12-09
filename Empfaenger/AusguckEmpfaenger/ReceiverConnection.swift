import AusguckKit
import Foundation
import Network
import Observation

/// Why a connection attempt or an established connection ended.
enum ConnectionFailure: Equatable, Sendable {
    /// No TCP/TLS path to the Mac (no route, refused, timeout, name not found).
    case unreachable(String)
    /// The handshake was aborted, which is what a wrong pairing key looks like.
    case keyRejected
    /// The connection worked and then ended.
    case connectionLost
    case protocolError(String)
}

/// Owns one connection to one Mac: connect, parse frames, ping, reconnect.
/// Media frames are handed to the closures below, always on the main actor.
@MainActor
@Observable
final class ReceiverConnection {
    enum State: Equatable {
        case idle
        case connecting(attempt: Int)
        case connected
        case failed(ConnectionFailure)
    }

    private(set) var state: State = .idle
    private(set) var hello: Hello?
    private(set) var status: StreamStatus?
    /// Seconds until the next automatic attempt while in `.failed`.
    private(set) var retryDelay: Int?

    @ObservationIgnored var onHello: (@MainActor (Hello) -> Void)?
    @ObservationIgnored var onStatus: (@MainActor (StreamStatus) -> Void)?
    @ObservationIgnored var onVideoConfig: (@MainActor (VideoConfig) -> Void)?
    @ObservationIgnored var onVideoFrame: (@MainActor (VideoFrame) -> Void)?
    @ObservationIgnored var onAudio: (@MainActor (AudioChunk) -> Void)?
    /// Called whenever an established or attempted connection ends.
    @ObservationIgnored var onDisconnect: (@MainActor () -> Void)?

    @ObservationIgnored private let pairing: Pairing
    @ObservationIgnored private var connection: NWConnection?
    /// Bumped on every connect and teardown; callbacks of older connections are ignored.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var failedAttempts = 0
    @ObservationIgnored private var wasReady = false
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var pingTask: Task<Void, Never>?
    @ObservationIgnored private let queue = DispatchQueue(label: "dev.alexschneider.ausguck.empfaenger.network")

    private static let backoffSeconds = [1, 2, 5, 10]
    private static let pingInterval: Duration = .seconds(5)

    init(pairing: Pairing) {
        self.pairing = pairing
    }

    // MARK: Lifecycle

    /// Connects now unless a connection exists or is being made. Resets the backoff.
    func start() {
        switch state {
        case .connected, .connecting: return
        case .idle, .failed:
            retryTask?.cancel()
            failedAttempts = 0
            connect()
        }
    }

    func stop() {
        retryTask?.cancel()
        retryTask = nil
        teardown()
        state = .idle
        retryDelay = nil
        hello = nil
        status = nil
        onDisconnect?()
    }

    func send(_ kind: Command.Kind) {
        guard state == .connected, let connection else { return }
        let data = Frame.json(.command, Command(kind)).encoded()
        connection.send(content: data, completion: .contentProcessed { _ in })
    }

    // MARK: Connecting

    private func connect() {
        teardown()
        generation += 1
        let current = generation
        wasReady = false
        retryDelay = nil
        state = .connecting(attempt: failedAttempts + 1)

        guard let port = NWEndpoint.Port(rawValue: pairing.port) else {
            fail(.unreachable("Ungültiger Port in der Kopplung."), generation: current)
            return
        }
        let connection = NWConnection(
            host: NWEndpoint.Host(pairing.host),
            port: port,
            using: SecureTransport.parameters(key: pairing.key)
        )
        self.connection = connection

        connection.stateUpdateHandler = { [weak self] newState in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.handle(state: newState, generation: current) }
            }
        }
        let reader = NetworkReader(connection: connection) { [weak self] frames, event in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.handle(frames: frames, event: event, generation: current) }
            }
        }
        connection.start(queue: queue)
        reader.start()
    }

    private func teardown() {
        generation += 1
        pingTask?.cancel()
        pingTask = nil
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
    }

    private func handle(state newState: NWConnection.State, generation current: Int) {
        guard current == generation else { return }
        switch newState {
        case .ready:
            wasReady = true
            failedAttempts = 0
            state = .connected
            startPinging()
        case .waiting(let error), .failed(let error):
            fail(classify(error), generation: current)
        case .setup, .preparing, .cancelled:
            break
        @unknown default:
            break
        }
    }

    private func handle(frames: [Frame], event: NetworkReader.Event?, generation current: Int) {
        guard current == generation else { return }
        for frame in frames { dispatch(frame) }
        guard let event, current == generation else { return }
        switch event {
        case .closed: fail(.connectionLost, generation: current)
        case .error(let error): fail(classify(error), generation: current)
        case .malformed(let reason): fail(.protocolError(reason), generation: current)
        }
    }

    private func dispatch(_ frame: Frame) {
        // A single undecodable frame is skipped; the stream itself stays usable.
        switch frame.type {
        case .hello:
            guard let hello = try? frame.decode(Hello.self) else { return }
            guard hello.version == WireProtocol.version else {
                fail(.protocolError("Der Mac nutzt Protokollversion \(hello.version), diese App \(WireProtocol.version)."),
                     generation: generation)
                return
            }
            self.hello = hello
            status = hello.status
            onHello?(hello)
            onStatus?(hello.status)
            send(.requestKeyframe)
        case .status:
            guard let status = try? frame.decode(StreamStatus.self) else { return }
            self.status = status
            onStatus?(status)
        case .videoConfig:
            if let config = try? VideoConfig(payload: frame.payload) { onVideoConfig?(config) }
        case .videoFrame:
            if let video = try? VideoFrame(payload: frame.payload) { onVideoFrame?(video) }
        case .audio:
            if let chunk = try? AudioChunk(payload: frame.payload) { onAudio?(chunk) }
        case .command:
            break
        }
    }

    // MARK: Failure and retry

    private func fail(_ failure: ConnectionFailure, generation current: Int) {
        guard current == generation else { return }
        teardown()
        hello = nil
        status = nil
        state = .failed(failure)
        onDisconnect?()

        let delays = Self.backoffSeconds
        let delay = delays[min(failedAttempts, delays.count - 1)]
        failedAttempts += 1
        retryDelay = delay
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            self?.connect()
        }
    }

    /// Maps Network.framework errors to a reason. Network.framework does not say
    /// "wrong key" directly: a rejected PSK shows up as a TLS error, or as the
    /// Mac resetting the connection before the handshake finished.
    private func classify(_ error: NWError) -> ConnectionFailure {
        switch error {
        case .tls:
            return .keyRejected
        case .dns(let code):
            // kDNSServiceErr_PolicyDenied: the Local Network permission is off.
            if code == -65570 {
                return .unreachable("Der Zugriff auf das lokale Netzwerk ist für Ausguck in den iOS-Einstellungen ausgeschaltet.")
            }
            return .unreachable("Der Name des Macs lässt sich nicht auflösen.")
        case .posix(let code):
            switch code {
            case .ECONNRESET, .ECONNABORTED, .EPIPE, .EPROTO:
                return wasReady ? .connectionLost : .keyRejected
            case .ECONNREFUSED:
                return .unreachable("Der Mac nimmt keine Verbindung an. Läuft Ausguck dort?")
            case .ETIMEDOUT:
                return .unreachable("Keine Antwort vom Mac (Zeitüberschreitung).")
            default:
                return .unreachable("Netzwerkfehler (\(code.rawValue)).")
            }
        default:
            return wasReady ? .connectionLost : .unreachable("Netzwerkfehler.")
        }
    }

    private func startPinging() {
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: Self.pingInterval)
                guard !Task.isCancelled else { return }
                self?.send(.ping)
            }
        }
    }
}

/// Reads from one NWConnection on the network queue and parses frames.
/// Its state is only touched from the receive callbacks, which run serially.
private final class NetworkReader: @unchecked Sendable {
    enum Event: Sendable {
        case closed
        case error(NWError)
        case malformed(String)
    }

    typealias Handler = @Sendable (_ frames: [Frame], _ event: Event?) -> Void

    private let connection: NWConnection
    private let handler: Handler
    private var parser = FrameParser()

    init(connection: NWConnection, handler: @escaping Handler) {
        self.connection = connection
        self.handler = handler
    }

    func start() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [self] data, _, isComplete, error in
            var frames: [Frame] = []
            var event: Event?
            if let data, !data.isEmpty {
                do { frames = try parser.append(data) } catch { event = .malformed("Ungültige Daten vom Mac.") }
            }
            if event == nil {
                if let error { event = .error(error) } else if isComplete { event = .closed }
            }
            handler(frames, event)
            if event == nil { start() }
        }
    }
}
