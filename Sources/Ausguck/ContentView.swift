import AppKit
import AusguckKit
import SwiftUI

/// The window: the picture on top, taking all the room there is, and one
/// strip of four readouts below it. Actions live in the toolbar and the menus.
struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            Stage()
            Divider()
            StatusStrip()
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    Task { await model.setMicMuted(!model.micMuted) }
                } label: {
                    Label(model.micMuted ? "Mikrofon einschalten" : "Mikrofon stummschalten",
                          systemImage: model.micMuted ? "mic.slash" : "mic")
                }
                .help(model.micMuted ? "Mikrofon einschalten (⇧⌘M)" : "Mikrofon stummschalten (⇧⌘M)")

                Button {
                    model.saveStill()
                } label: {
                    Label("Standbild sichern", systemImage: "camera.viewfinder")
                }
                .disabled(!model.isLive)
                .help("Aktuelles Bild auf dem externen Laufwerk sichern (⇧⌘S)")

                Button {
                    model.showsPairing.toggle()
                } label: {
                    Label("Gerät koppeln", systemImage: "qrcode")
                }
                .help("Empfänger koppeln (⇧⌘K)")
                .popover(isPresented: $model.showsPairing, arrowEdge: .bottom) {
                    PairingView().environment(model).themed()
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    Task { await model.toggleLive() }
                } label: {
                    Label(model.isLive ? "Stoppen" : "Live starten",
                          systemImage: model.isLive ? "stop.fill" : "play.fill")
                        .labelStyle(.titleAndIcon)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.phase == .starting || model.phase == .stopping)
                .help(model.isLive ? "Kamera und Mikrofon freigeben (⌘↩)" : "Live-Sitzung starten (⌘↩)")
            }
        }
        .alert("Mikrofon nicht freigegeben", isPresented: $model.showsMicrophoneHelp) {
            Button("Systemeinstellungen öffnen") { SystemSettings.open(.microphone) }
            Button("Stumm lassen", role: .cancel) {}
        } message: {
            Text("Ausguck darf das Mikrofon nicht verwenden. Erlaube es unter Datenschutz & Sicherheit › Mikrofon und schalte es danach hier wieder ein. Das Bild läuft auch ohne Ton.")
        }
        .noInitialFocus()
    }
}

// MARK: - Stage

/// The picture, or the reason there is none. Always dark, like a monitor,
/// so the camera image reads the same in light and dark mode.
private struct Stage: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ZStack {
            Color.black
            if model.isLive {
                CameraPreview(session: model.engine.session)
            } else {
                idle
            }
        }
        .overlay(alignment: .topLeading) { if model.isLive { liveBadge } }
        .overlay(alignment: .bottom) { if let notice = model.notice { NoticeBar(notice: notice) } }
        .environment(\.colorScheme, .dark)
        .frame(minHeight: 320)
        .animation(.snappy(duration: 0.2), value: model.notice)
    }

    @ViewBuilder
    private var idle: some View {
        if model.cameraPermission == .denied {
            ContentUnavailableView {
                Label("Kamera nicht freigegeben", systemImage: "video.slash")
            } description: {
                Text("Ausguck darf die Kamera nicht verwenden. Erlaube es unter Datenschutz & Sicherheit › Kamera und starte die Sitzung danach erneut.")
            } actions: {
                Button("Systemeinstellungen öffnen") { SystemSettings.open(.camera) }
                    .buttonStyle(.borderedProminent)
            }
        } else if let problem = model.sessionProblem {
            ContentUnavailableView {
                Label("Kein Bild", systemImage: "exclamationmark.triangle")
            } description: {
                Text(problem)
            } actions: {
                Button("Erneut versuchen") { Task { await model.startLive() } }
            }
        } else if model.phase == .starting {
            ProgressView("Kamera startet …")
        } else {
            ContentUnavailableView {
                Label("Kamera aus", systemImage: "video")
            } description: {
                Text(model.cameraPermission == .notAsked
                     ? "Beim ersten Start fragt macOS, ob Ausguck Kamera und Mikrofon verwenden darf."
                     : "Kamera und Mikrofon sind freigegeben und gerade nicht in Benutzung.")
            } actions: {
                Button("Live starten") { Task { await model.startLive() } }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private var liveBadge: some View {
        HStack(spacing: Space.sm) {
            Circle().fill(model.cameraActive ? Palette.accent : Color.secondary).frame(width: 8, height: 8)
            Text(model.remoteClients.isEmpty ? "LIVE" : "LIVE · WIRD ANGESEHEN")
                .font(.caption.monospaced().weight(.semibold))
                .tracking(0.8)
        }
        .padding(.horizontal, Space.md)
        .padding(.vertical, Space.sm)
        .glassEffect(.regular, in: .capsule)
        .padding(Space.lg)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(model.remoteClients.isEmpty ? "Live" : "Live, wird von unterwegs angesehen")
    }
}

private struct NoticeBar: View {
    let notice: AppModel.Notice

    var body: some View {
        Label(notice.text, systemImage: notice.isProblem ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
            .font(.callout)
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(notice.isProblem ? AnyShapeStyle(.yellow) : AnyShapeStyle(.primary))
            .padding(.horizontal, Space.lg)
            .padding(.vertical, Space.md)
            .glassEffect(.regular, in: .capsule)
            .padding(Space.lg)
            .frame(maxWidth: 640)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

// MARK: - Status strip

/// Four readouts, numbered like the sections of a logbook: picture, sound,
/// connection, storage. One look tells what the Mac is doing right now.
private struct StatusStrip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Readout(number: "01", title: "BILD", state: picture.state, value: picture.value, detail: picture.detail)
            Divider()
            Readout(number: "02", title: "TON", state: sound.state, value: sound.value, detail: sound.detail,
                    level: model.microphoneActive ? model.microphoneLevel : nil)
            Divider()
            Readout(number: "03", title: "VERBINDUNG", state: connection.state, value: connection.value,
                    detail: connection.detail)
            Divider()
            Readout(number: "04", title: "SPEICHER", state: storage.state, value: storage.value, detail: storage.detail)
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(.bar)
    }

    private typealias Reading = (state: Readout.State, value: String, detail: String)

    private var picture: Reading {
        let name = model.source?.name ?? "Keine eingebaute Kamera"
        if model.cameraPermission == .denied { return (.problem, "Kamera gesperrt", "In den Systemeinstellungen freigeben") }
        switch model.phase {
        case .live:
            return model.cameraActive
                ? (.active, "Live · \(model.framesPerSecond) B/s", name)
                : (.idle, "Wartet auf Bild", name)
        case .starting: return (.idle, "Startet …", name)
        case .stopping: return (.idle, "Stoppt …", name)
        case .idle: return (model.sessionProblem == nil ? .idle : .problem, "Aus", name)
        }
    }

    private var sound: Reading {
        if model.microphonePermission == .denied { return (.problem, "Mikrofon gesperrt", "In den Systemeinstellungen freigeben") }
        if model.micMuted { return (.idle, "Stumm", "Das Mikrofon wird nicht aufgenommen") }
        if model.microphoneMissing { return (.problem, "Kein Mikrofon", "Der Mac meldet kein Eingabegerät") }
        if model.microphoneActive { return (.active, "Mikrofon an", "Wird live übertragen, nicht gespeichert") }
        return (.idle, "Bereit", "Startet mit der Live-Sitzung")
    }

    private var connection: Reading {
        guard model.remoteEnabled else { return (.idle, "Fernzugriff aus", "In den Einstellungen einschalten") }
        if model.keychainProblem {
            return (.problem, "Schlüsselbund gesperrt", "Der Kopplungsschlüssel ist nicht lesbar. Entsperre den Schlüsselbund und starte Ausguck neu")
        }
        guard let address = model.networkAddress else {
            return (.problem, "Kein privates Netz", "Tailscale ist auf diesem Mac nicht verbunden")
        }
        if case .failed(let reason) = model.serverState { return (.problem, "Nicht erreichbar", reason) }
        let count = model.remoteClients.count
        if count > 0 {
            let who = model.remoteClients.map(\.address).joined(separator: ", ")
            return (.active, count == 1 ? "1 Gerät verbunden" : "\(count) Geräte verbunden", who)
        }
        return (.idle, "Bereit", "\(address) · verschlüsselt, nur im privaten Netz")
    }

    private var storage: Reading {
        switch model.storageVerdict {
        case .ready(let free):
            return (.idle, "\(model.volumeName) · \(free.formatted(.byteCount(style: .file))) frei",
                    "Medien landen nur auf diesem Laufwerk")
        case .blocked(let problem):
            return (.problem, problem.title, "Es wird nichts gespeichert, auch nicht auf dem Mac")
        }
    }
}

private struct Readout: View {
    enum State { case active, idle, problem }

    let number: String
    let title: String
    let state: State
    let value: String
    let detail: String
    var level: Float?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text("\(number) / \(title)")
                .font(.caption2.monospaced())
                .tracking(0.8)
                .foregroundStyle(.secondary)
            HStack(spacing: Space.sm) {
                Circle().fill(dot).frame(width: 8, height: 8)
                Text(value).font(.callout.weight(.medium)).lineLimit(1)
                if let level { LevelMeter(level: level) }
            }
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Space.lg)
        .padding(.vertical, Space.md)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(title.capitalized))
        .accessibilityValue(Text("\(value). \(detail)"))
    }

    private var dot: Color {
        switch state {
        case .active: Palette.accent
        case .idle: Color.secondary.opacity(0.5)
        case .problem: .red
        }
    }
}

/// A small bar that moves with the microphone, so "on" is something you can see.
private struct LevelMeter: View {
    let level: Float

    var body: some View {
        Capsule()
            .fill(.quaternary)
            .frame(width: 48, height: 4)
            .overlay(alignment: .leading) {
                Capsule().fill(Palette.accent).frame(width: max(4, 48 * CGFloat(min(1, level * 2.5))), height: 4)
            }
            .animation(.linear(duration: 0.12), value: level)
            .accessibilityHidden(true)
    }
}

/// The privacy panes the app sends people to.
enum SystemSettings {
    enum Pane: String {
        case camera = "Privacy_Camera"
        case microphone = "Privacy_Microphone"
    }

    static func open(_ pane: Pane) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane.rawValue)") {
            NSWorkspace.shared.open(url)
        }
    }
}
