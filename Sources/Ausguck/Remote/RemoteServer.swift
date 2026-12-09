import AusguckKit
import Foundation
import Network

/// Serves the live stream to paired receivers.
///
/// - Peers outside the private network (and this Mac) are dropped before the handshake.
/// - The TLS-PSK handshake authenticates the receiver: without the pairing key
///   a connection never becomes ready and never sees a byte of media.
/// - Nothing is written to disk. A slow receiver loses frames; it never makes the Mac buffer.
nonisolated final class RemoteServer: @unchecked Sendable {
    struct Client: Identifiable, Equatable, Sendable {
        let id: UUID
        let address: String
        let origin: PeerFilter.Origin
        let since: Date
    }

    enum State: Equatable, Sendable {
        case stopped
        case listening(port: UInt16)
        case failed(String)
    }

    /// Called on the server queue.
    struct Events: Sendable {
        var state: @Sendable (State) -> Void = { _ in }
        var clients: @Sendable ([Client]) -> Void = { _ in }
        var command: @Sendable (Command.Kind) -> Void = { _ in }
        var keyframeNeeded: @Sendable () -> Void = {}
        var rejected: @Sendable (_ address: String) -> Void = { _ in }
    }

    private final class Peer: @unchecked Sendable {
        let id = UUID()
        let connection: NWConnection
        let address: String
        let origin: PeerFilter.Origin
        let since = Date()
        var parser = FrameParser()
        var ready = false
        var pending = 0
        var waitingForKeyframe = true
        var lastHeard = Date()

        init(connection: NWConnection, address: String, origin: PeerFilter.Origin) {
            self.connection = connection
            self.address = address
            self.origin = origin
        }
    }

    private static let maxPeers = 8
    private let queue = DispatchQueue(label: "ausguck.remote")
    private var listener: NWListener?
    private var peers: [UUID: Peer] = [:]
    private var lastConfig: Frame?
    private var hello: Hello?
    private var watchdog: DispatchSourceTimer?
    private let events: Events

    private let countLock = NSLock()
    private var readyCount = 0
    /// True while at least one authenticated receiver is connected. Safe from any thread.
    var hasClients: Bool { countLock.withLock { readyCount > 0 } }

    init(events: Events) {
        self.events = events
    }

    /// Listens on `host` only: the Mac's address in the private network, or
    /// loopback in tests. Never on all interfaces. `port` 0 picks a free port (tests).
    func start(key: Data, host: String, port: UInt16, hello: Hello) {
        queue.async { [self] in
            stopNow()
            self.hello = hello
            do {
                let parameters = SecureTransport.parameters(key: key)
                parameters.allowLocalEndpointReuse = true
                parameters.requiredLocalEndpoint = .hostPort(
                    host: NWEndpoint.Host(host), port: port == 0 ? .any : NWEndpoint.Port(rawValue: port)!)
                let listener = try NWListener(using: parameters)
                listener.newConnectionHandler = { [weak self] in self?.accept($0) }
                listener.stateUpdateHandler = { [weak self, weak listener] state in
                    guard let self else { return }
                    switch state {
                    case .ready: events.state(.listening(port: listener?.port?.rawValue ?? port))
                    case .failed(let error): events.state(.failed(Self.describe(error)))
                    case .waiting(let error): events.state(.failed(Self.describe(error)))
                    default: break
                    }
                }
                listener.start(queue: queue)
                self.listener = listener
                startWatchdog()
            } catch {
                events.state(.failed(Self.describe(error)))
            }
        }
    }

    func stop() {
        queue.async { [self] in
            stopNow()
            events.state(.stopped)
        }
    }

    /// Tells every receiver about the Mac's state (live, muted, problem).
    func send(status: StreamStatus) {
        queue.async { [self] in
            hello?.status = status
            let data = Frame.json(.status, status).encoded()
            for peer in peers.values where peer.ready { send(data, to: peer) }
        }
    }

    func send(config: VideoConfig?, frame: VideoFrame) {
        queue.async { [self] in
            if let config { lastConfig = config.frame() }
            let data = frame.frame().encoded()
            for peer in peers.values where peer.ready {
                // A receiver that cannot keep up skips ahead to the next keyframe.
                if peer.pending > 45 { peer.waitingForKeyframe = true }
                if peer.waitingForKeyframe {
                    guard frame.isKeyframe, peer.pending < 20, let lastConfig else { continue }
                    peer.waitingForKeyframe = false
                    send(lastConfig.encoded(), to: peer)
                } else if frame.isKeyframe, let lastConfig {
                    send(lastConfig.encoded(), to: peer)
                }
                send(data, to: peer)
            }
        }
    }

    func send(audio: AudioChunk) {
        queue.async { [self] in
            let data = audio.frame().encoded()
            for peer in peers.values where peer.ready && peer.pending < 60 { send(data, to: peer) }
        }
    }

    // MARK: - Server queue

    private func accept(_ connection: NWConnection) {
        let address = Self.address(of: connection.endpoint)
        let origin = PeerFilter.origin(of: address)
        // A handful of receivers is plenty. More than that is someone knocking.
        guard origin != .rejected, peers.count < Self.maxPeers else {
            connection.cancel()
            events.rejected(address)
            return
        }
        let peer = Peer(connection: connection, address: address, origin: origin)
        peers[peer.id] = peer
        connection.stateUpdateHandler = { [weak self, weak peer] state in
            guard let self, let peer else { return }
            switch state {
            case .ready:
                peer.ready = true
                peer.lastHeard = Date()
                if let hello { send(Frame.json(.hello, hello).encoded(), to: peer) }
                publishClients()
                events.keyframeNeeded()
                receive(from: peer)
            case .failed, .cancelled:
                drop(peer)
            default: break
            }
        }
        connection.start(queue: queue)
    }

    private func receive(from peer: Peer) {
        peer.connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self, weak peer] data, _, done, error in
            guard let self, let peer else { return }
            if let data, !data.isEmpty {
                peer.lastHeard = Date()
                do {
                    for frame in try peer.parser.append(data) where frame.type == .command {
                        let command = try frame.decode(Command.self)
                        switch command.kind {
                        case .ping: break
                        case .requestKeyframe:
                            peer.waitingForKeyframe = true
                            events.keyframeNeeded()
                        case .startLive, .stopLive:
                            events.command(command.kind)
                        }
                    }
                } catch {
                    // A peer that sends garbage is disconnected.
                    peer.connection.cancel()
                    return
                }
            }
            if done || error != nil {
                peer.connection.cancel()
                return
            }
            receive(from: peer)
        }
    }

    private func send(_ data: Data, to peer: Peer) {
        peer.pending += 1
        peer.connection.send(content: data, completion: .contentProcessed { [weak self, weak peer] _ in
            self?.queue.async { peer?.pending -= 1 }
        })
    }

    private func drop(_ peer: Peer) {
        guard peers.removeValue(forKey: peer.id) != nil else { return }
        peer.connection.stateUpdateHandler = nil
        peer.connection.cancel()
        publishClients()
    }

    private func publishClients() {
        let ready = peers.values.filter(\.ready).sorted { $0.since < $1.since }
        countLock.withLock { readyCount = ready.count }
        events.clients(ready.map { Client(id: $0.id, address: $0.address, origin: $0.origin, since: $0.since) })
    }

    /// Receivers ping every five seconds. One that went silent (tunnel gone,
    /// phone asleep) is removed, so "connected" on the Mac stays true to life.
    private func startWatchdog() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 5, repeating: 5)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let limit = Date().addingTimeInterval(-20)
            for peer in peers.values where peer.lastHeard < limit { drop(peer) }
        }
        timer.resume()
        watchdog = timer
    }

    private func stopNow() {
        watchdog?.cancel()
        watchdog = nil
        listener?.stateUpdateHandler = nil
        listener?.cancel()
        listener = nil
        for peer in peers.values {
            peer.connection.stateUpdateHandler = nil
            peer.connection.cancel()
        }
        peers.removeAll()
        lastConfig = nil
        publishClients()
    }

    private static func address(of endpoint: NWEndpoint) -> String {
        guard case .hostPort(let host, _) = endpoint else { return "" }
        switch host {
        case .ipv4(let address): return "\(address)"
        case .ipv6(let address): return "\(address)"
        case .name(let name, _): return name
        @unknown default: return ""
        }
    }

    private static func describe(_ error: Error) -> String {
        if let error = error as? NWError, case .posix(let code) = error, code == .EADDRINUSE {
            return "Der Port ist belegt. Läuft Ausguck schon einmal?"
        }
        return error.localizedDescription
    }
}

/// This Mac's address inside the private network, if it is connected to one.
nonisolated enum PrivateNetwork {
    static func address() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        for interface in sequence(first: first, next: { $0.pointee.ifa_next }) {
            // Tailscale's tunnel is a utun interface. A carrier or hotspot can hand
            // out the same address range on Wi-Fi; that is not the private network.
            guard String(cString: interface.pointee.ifa_name).hasPrefix("utun"),
                  let address = interface.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  interface.pointee.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let text = String(cString: host)
            if PeerFilter.origin(of: text) == .privateNetwork { return text }
        }
        return nil
    }
}
