import AppKit
import AusguckKit
import AVFoundation
import Observation

/// Everything the window shows and every action it offers. Owns the capture
/// engine, the stream pipeline, and the server; views never talk to those directly.
@Observable
final class AppModel {
    enum Phase: Equatable { case idle, starting, live, stopping }

    struct Notice: Equatable {
        var text: String
        var isProblem: Bool
    }

    /// Replaces the keychain, the port, and the saved settings in tests.
    struct TestSetup {
        var key: Data
        var port: UInt16 = 0
        /// The address to listen on. Loopback unless a test crosses machines.
        var host = "127.0.0.1"
    }

    // MARK: - Sources and session

    private(set) var sources: [CaptureSource] = []
    private(set) var phase: Phase = .idle
    private(set) var cameraPermission = Permission.current(.video)
    private(set) var microphonePermission = Permission.current(.audio)
    /// The user's choice. Muted means the microphone is not captured at all.
    private(set) var micMuted: Bool
    /// Permission is fine, but the Mac has no usable microphone right now.
    private(set) var microphoneMissing = false
    private(set) var framesPerSecond = 0
    private(set) var microphoneLevel: Float = 0
    /// Why the session could not start, in the user's words.
    private(set) var sessionProblem: String?

    var source: CaptureSource? { sources.first }
    var isLive: Bool { phase == .live }
    var cameraActive: Bool { isLive && framesPerSecond > 0 }
    var microphoneActive: Bool { isLive && !micMuted && microphonePermission == .granted && !microphoneMissing }

    // MARK: - Remote access

    var remoteEnabled: Bool {
        didSet {
            if !isTesting { UserDefaults.standard.set(remoteEnabled, forKey: "remote.enabled") }
            applyRemoteSetting()
        }
    }
    var remoteStartAllowed: Bool {
        didSet {
            if !isTesting { UserDefaults.standard.set(remoteStartAllowed, forKey: "remote.startAllowed") }
            publishStatus()
        }
    }
    private(set) var serverState = RemoteServer.State.stopped
    private(set) var clients: [RemoteServer.Client] = []
    /// This Mac's address in the private network. Nil: not connected to one.
    private(set) var networkAddress: String?
    private(set) var key: Data
    /// The keychain could not be read or written. Remote access stays off.
    private(set) var keychainProblem = false
    /// The address the server is bound to right now.
    private var boundAddress: String?
    let port: UInt16

    /// Receivers from other devices, not this Mac's own test connections.
    var remoteClients: [RemoteServer.Client] { clients.filter { $0.origin == .privateNetwork } }

    var pairing: Pairing? {
        guard let networkAddress, case .listening(let port) = serverState else { return nil }
        return Pairing(host: networkAddress, port: port, key: key)
    }

    // MARK: - Storage

    private(set) var storage: StorageGuard?
    private(set) var storageVerdict = StorageVerdict.blocked(.notConfigured)
    var notice: Notice?

    // MARK: - Window state

    var settingsTab = SettingsTab.remote
    var showsPairing = false
    var showsMicrophoneHelp = false

    // MARK: - Engine

    let engine: CaptureEngine
    let pipeline: StreamPipeline
    private let server: RemoteServer
    private let isTesting: Bool
    private let testHost: String?
    private var refreshTimer: Timer?
    private var awake: NSObjectProtocol?
    private var noticeTask: Task<Void, Never>?

    init(testing: TestSetup? = nil) {
        isTesting = testing != nil
        testHost = testing?.host
        let defaults = UserDefaults.standard
        micMuted = testing == nil && defaults.bool(forKey: "session.micMuted")
        remoteEnabled = testing != nil || defaults.object(forKey: "remote.enabled") as? Bool ?? true
        remoteStartAllowed = testing != nil || defaults.object(forKey: "remote.startAllowed") as? Bool ?? true
        let stored = testing?.key ?? KeyStore.key()
        keychainProblem = stored == nil
        // Without a readable keychain remote access stays off; this key is never used.
        key = stored ?? Pairing.makeKey()
        port = testing?.port ?? WireProtocol.defaultPort

        let relay = Relay()
        var events = RemoteServer.Events()
        events.state = { state in Task { @MainActor in relay.model?.serverState = state } }
        events.clients = { clients in Task { @MainActor in relay.model?.clientsChanged(clients) } }
        events.command = { kind in Task { @MainActor in await relay.model?.handle(kind) } }
        events.keyframeNeeded = { relay.pipeline?.requestKeyframe() }
        server = RemoteServer(events: events)

        var readings = StreamPipeline.Readings()
        readings.framesPerSecond = { rate in Task { @MainActor in relay.model?.framesPerSecond = rate } }
        readings.microphoneLevel = { level in Task { @MainActor in relay.model?.microphoneLevel = level } }
        pipeline = StreamPipeline(server: server, readings: readings)
        engine = CaptureEngine(sink: pipeline)
        relay.pipeline = pipeline
        relay.model = self

        sources = SourceCatalog.videoSources()
        storage = StorageGuard.configured(persist: testing == nil)
        refresh()
        if boundAddress == nil { applyRemoteSetting() }
        if testing == nil { watchSurroundings() }
    }

    // MARK: - Live session

    /// `remote` is true when a receiver asked. A permission prompt cannot be
    /// answered from afar, so a remote start never triggers one.
    func startLive(remote: Bool = false) async {
        guard phase == .idle else { return }
        sessionProblem = nil
        sources = SourceCatalog.videoSources()
        cameraPermission = .current(.video)
        if cameraPermission == .notAsked, !remote {
            cameraPermission = await AVCaptureDevice.requestAccess(for: .video) ? .granted : .denied
        }
        guard cameraPermission == .granted else {
            publishStatus()
            return
        }
        guard let source else {
            sessionProblem = "Dieser Mac hat keine eingebaute Kamera, oder sie ist gerade nicht verfügbar."
            publishStatus()
            return
        }
        let withMicrophone = micMuted ? false : await microphoneAllowed(mayAsk: !remote)
        phase = .starting
        let (cameraError, microphoneError) = await withCheckedContinuation { continuation in
            engine.start(sourceID: source.id, microphone: withMicrophone) { camera, microphone in
                continuation.resume(returning: (camera, microphone))
            }
        }
        if let cameraError {
            phase = .idle
            sessionProblem = switch cameraError {
            case .cameraInUse(let reason): "Die Kamera ließ sich nicht starten: \(reason)"
            default: "Die Kamera ist nicht verfügbar."
            }
        } else {
            phase = .live
            microphoneMissing = withMicrophone && microphoneError != nil
        }
        publishStatus()
    }

    /// Stops the camera and the microphone and releases both devices.
    func stopLive() async {
        guard phase == .live else { return }
        phase = .stopping
        await withCheckedContinuation { continuation in
            engine.stop { continuation.resume() }
        }
        pipeline.reset()
        framesPerSecond = 0
        microphoneLevel = 0
        phase = .idle
        publishStatus()
    }

    func toggleLive() async {
        if isLive { await stopLive() } else { await startLive() }
    }

    func setMicMuted(_ muted: Bool) async {
        if !muted, !(await microphoneAllowed(mayAsk: true)) {
            // Stay muted and explain: the switch must not claim a microphone that is blocked.
            micMuted = true
            showsMicrophoneHelp = microphonePermission == .denied
            publishStatus()
            return
        }
        micMuted = muted
        if !isTesting { UserDefaults.standard.set(muted, forKey: "session.micMuted") }
        if isLive {
            let error = await withCheckedContinuation { continuation in
                engine.setMicrophone(enabled: !muted) { continuation.resume(returning: $0) }
            }
            microphoneMissing = !muted && error != nil
        }
        if muted { microphoneLevel = 0 }
        publishStatus()
    }

    private func microphoneAllowed(mayAsk: Bool) async -> Bool {
        microphonePermission = .current(.audio)
        if microphonePermission == .notAsked, mayAsk {
            microphonePermission = await AVCaptureDevice.requestAccess(for: .audio) ? .granted : .denied
        }
        return microphonePermission == .granted
    }

    // MARK: - Remote

    private func handle(_ command: Command.Kind) async {
        guard remoteStartAllowed else { return }
        switch command {
        case .startLive: await startLive(remote: true)
        case .stopLive: await stopLive()
        default: break
        }
    }

    private func clientsChanged(_ list: [RemoteServer.Client]) {
        clients = list
        if list.isEmpty { pipeline.releaseEncoder() }
    }

    private func applyRemoteSetting() {
        let address = testHost ?? networkAddress
        if remoteEnabled, !keychainProblem, let address {
            boundAddress = address
            server.start(key: key, host: address, port: port, hello: hello())
            // A Mac that sleeps cannot be reached. Hold it awake while remote access is on.
            if awake == nil, !isTesting {
                awake = ProcessInfo.processInfo.beginActivity(
                    options: [.idleSystemSleepDisabled], reason: "Ausguck ist von unterwegs erreichbar")
            }
        } else {
            boundAddress = nil
            server.stop()
            if let awake { ProcessInfo.processInfo.endActivity(awake) }
            awake = nil
        }
    }

    /// A new key locks out every paired receiver, then the server restarts with it.
    func resetPairingKey() {
        guard let fresh = KeyStore.reset() else {
            keychainProblem = true
            applyRemoteSetting()
            return
        }
        key = fresh
        keychainProblem = false
        applyRemoteSetting()
    }

    private func hello() -> Hello {
        Hello(sourceName: source?.name ?? "Kamera", videoWidth: VideoEncoder.width, videoHeight: VideoEncoder.height,
              framesPerSecond: VideoEncoder.framesPerSecond, audioSampleRate: CaptureEngine.audioSampleRate,
              audioChannels: CaptureEngine.audioChannels, status: status())
    }

    private func status() -> StreamStatus {
        var problem = sessionProblem
        if problem == nil, cameraPermission != .granted {
            problem = cameraPermission == .denied
                ? "Die Kamera ist auf dem Mac nicht freigegeben."
                : "Die Kamera muss auf dem Mac einmal freigegeben werden."
        }
        return StreamStatus(live: isLive, micMuted: !microphoneActive, remoteStartAllowed: remoteStartAllowed,
                            problem: isLive ? nil : problem)
    }

    private func publishStatus() {
        server.send(status: status())
    }

    // MARK: - Storage

    /// Saves the current picture to the external volume, or says why not.
    func saveStill() {
        guard isLive, let data = pipeline.stillImage() else {
            show("Kein Bild: Die Live-Sitzung läuft nicht.", problem: true)
            return
        }
        guard let storage else {
            show(StorageProblem.notConfigured.explanation(volumeName: ""), problem: true)
            return
        }
        let name = "Standbild_\(Date().formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day().time(includingFractionalSeconds: false)).replacingOccurrences(of: ":", with: "-")).jpg"
        switch storage.save(data, name: name) {
        case .success(let file):
            show("Standbild gespeichert: \(file.lastPathComponent)", problem: false)
        case .failure(let problem):
            show(problem.explanation(volumeName: volumeName), problem: true)
        }
        refresh()
    }

    func chooseStorage(_ folder: URL) -> Bool {
        guard let guardian = StorageGuard.adopt(folder: folder) else { return false }
        guardian.remember()
        storage = guardian
        refresh()
        return true
    }

    var volumeName: String {
        storage?.policy.mountPoint.map { URL(fileURLWithPath: $0).lastPathComponent } ?? "Laufwerk"
    }

    private func show(_ text: String, problem: Bool) {
        notice = Notice(text: text, isProblem: problem)
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(problem ? 8 : 4))
            if !Task.isCancelled { notice = nil }
        }
    }

    // MARK: - Surroundings

    /// Disk, network, and permissions change behind the app's back. Look again.
    func refresh() {
        storageVerdict = storage?.verdict() ?? .blocked(.notConfigured)
        networkAddress = PrivateNetwork.address()
        // The server listens on the private network's address only. Follow it.
        if !isTesting, remoteEnabled, networkAddress != boundAddress { applyRemoteSetting() }
        if !isLive {
            cameraPermission = .current(.video)
            microphonePermission = .current(.audio)
        }
    }

    private func watchSurroundings() {
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        }
    }

    /// Snapshot mode only: puts the window into a state without touching devices.
    func stage(_ page: Snapshot.Page) {
        guard isTesting else { return }
        // An example address, so screenshots can be shared.
        networkAddress = "100.64.0.7"
        cameraPermission = page == .denied ? .denied : .granted
        microphonePermission = page == .denied ? .denied : .granted
        sessionProblem = page == .problem ? "Die Kamera ließ sich nicht starten: Sie wird von einem anderen Programm exklusiv verwendet." : nil
        storageVerdict = page == .nodisk ? .blocked(.volumeMissing) : (storage?.verdict() ?? .blocked(.notConfigured))
        notice = page == .nodisk ? Notice(text: StorageProblem.volumeMissing.explanation(volumeName: volumeName), isProblem: true) : nil
    }

    /// Test signal mode only: reports a live session without opening any device.
    func stageTestSignal() {
        guard isTesting else { return }
        cameraPermission = .granted
        microphonePermission = .granted
        phase = .live
        publishStatus()
    }

    /// Lets tests wait for the server without sleeping blindly.
    func waitUntilListening() async -> UInt16? {
        for _ in 0..<50 {
            if case .listening(let port) = serverState { return port }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }
}

/// Hands engine callbacks to objects that exist only after `init` has wired everything.
private nonisolated final class Relay: @unchecked Sendable {
    @MainActor weak var model: AppModel?
    private let lock = NSLock()
    private weak var storedPipeline: StreamPipeline?
    var pipeline: StreamPipeline? {
        get { lock.withLock { storedPipeline } }
        set { lock.withLock { storedPipeline = newValue } }
    }
}
