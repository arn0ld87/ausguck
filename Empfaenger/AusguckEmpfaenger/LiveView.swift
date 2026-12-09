import AusguckKit
import SwiftUI

/// The live screen: as much video as possible, one status strip, a few buttons.
struct LiveView: View {
    let session: CameraSession
    let onUnpair: () -> Void

    @State private var confirmUnpair = false

    private var connection: ReceiverConnection { session.connection }
    private var isConnected: Bool { connection.state == .connected }
    private var isLive: Bool { isConnected && connection.status?.live == true }

    var body: some View {
        ZStack {
            Theme.videoBackground.ignoresSafeArea()
            VideoLayerView(displayLayer: session.video.displayLayer)
                .ignoresSafeArea(.container, edges: [.top, .horizontal])
                .accessibilityLabel("Live-Bild vom Mac")
                .accessibilityHidden(!isLive)
            if !isLive {
                notice
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { controls }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .confirmationDialog("Kopplung entfernen?", isPresented: $confirmUnpair, titleVisibility: .visible) {
            Button("Kopplung entfernen", role: .destructive, action: onUnpair)
            Button("Abbrechen", role: .cancel) {}
        } message: {
            Text("Der Schlüssel wird von diesem Gerät gelöscht. Zum erneuten Verbinden musst du den Mac neu koppeln.")
        }
    }

    // MARK: Notice over the video

    /// Opaque, so a stale picture never stays visible while nothing is live.
    private var notice: some View {
        let content = noticeContent
        return VStack(spacing: 10) {
            if content.busy {
                ProgressView()
            }
            Text(content.title)
                .font(.headline)
            Text(content.detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.videoBackground)
        .accessibilityElement(children: .combine)
    }

    private var noticeContent: (title: String, detail: String, busy: Bool) {
        switch connection.state {
        case .idle:
            return ("Nicht verbunden", "Die Verbindung wird gleich aufgebaut.", true)
        case .connecting(let attempt):
            let detail = attempt > 1 ? "Versuch \(attempt)" : "Der Mac wird gesucht."
            return ("Verbinde …", detail, true)
        case .connected:
            let problem = connection.status?.problem
            let detail = problem ?? "Der Mac sendet gerade kein Bild."
            return ("Mac ist nicht live", detail, false)
        case .failed(let failure):
            let retry = connection.retryDelay.map { " Neuer Versuch in \($0) s." } ?? ""
            switch failure {
            case .unreachable(let detail):
                return ("Mac nicht erreichbar",
                        "Ist das private Netzwerk (Tailscale) auf diesem Gerät verbunden? \(detail)\(retry)", false)
            case .keyRejected:
                return ("Schlüssel abgelehnt",
                        "Der Mac hat die Verbindung abgewiesen. Prüfe die Kopplung oder koppel neu (Menü unten rechts).\(retry)", false)
            case .connectionLost:
                return ("Verbindung getrennt", "Die Verbindung zum Mac ist abgebrochen.\(retry)", false)
            case .protocolError(let reason):
                return ("Verbindungsfehler", "\(reason)\(retry)", false)
            }
        }
    }

    // MARK: Controls

    private var controls: some View {
        VStack(spacing: 12) {
            statusStrip
            buttons
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .background(Theme.videoBackground)
    }

    private var statusStrip: some View {
        HStack(alignment: .top, spacing: 16) {
            Readout(label: "Verbindung", value: connectionText, emphasized: isConnected)
                .layoutPriority(1)
            Readout(label: "Mac", value: macText, emphasized: isLive)
            Readout(label: "Mikrofon", value: microphoneText)
            Readout(label: "Ton", value: session.audio.isMuted ? "aus" : "an")
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var connectionText: String {
        switch connection.state {
        case .idle: "getrennt"
        case .connecting: "verbinde …"
        case .connected: "verbunden"
        case .failed(let failure):
            switch failure {
            case .unreachable: "getrennt · nicht erreichbar"
            case .keyRejected: "getrennt · Schlüssel abgelehnt"
            case .connectionLost: "getrennt · Verbindung verloren"
            case .protocolError: "getrennt · Protokollfehler"
            }
        }
    }

    private var macText: String {
        guard isConnected, let status = connection.status else { return "–" }
        return status.live ? "live" : "nicht live"
    }

    private var microphoneText: String {
        guard isLive, let status = connection.status else { return "–" }
        return status.micMuted ? "stumm" : "aktiv"
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            if isConnected, let status = connection.status, status.remoteStartAllowed {
                if status.live {
                    Button { connection.send(.stopLive) } label: {
                        Label("Live stoppen", systemImage: "stop.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Live auf dem Mac stoppen")
                } else {
                    Button { connection.send(.startLive) } label: {
                        Label("Live starten", systemImage: "play.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityLabel("Live auf dem Mac starten")
                }
            }

            let muted = session.audio.isMuted
            Button { session.audio.isMuted.toggle() } label: {
                Label(muted ? "Ton an" : "Ton aus", systemImage: muted ? "speaker.wave.2.fill" : "speaker.slash.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .accessibilityLabel(muted ? "Ton auf diesem Gerät einschalten" : "Ton auf diesem Gerät ausschalten")

            Menu {
                Button("Kopplung entfernen", systemImage: "link.badge.plus", role: .destructive) {
                    confirmUnpair = true
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .imageScale(.large)
                    .frame(minWidth: 28)
            }
            .buttonStyle(.bordered)
            .accessibilityLabel("Weitere Aktionen")
        }
        .controlSize(.large)
    }
}
