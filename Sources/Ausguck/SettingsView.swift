import AppKit
import AusguckKit
import SwiftUI

/// The Settings window (Command-Comma). One tab per topic. Each tab is a
/// grouped Form that sizes to its content.
struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        TabView(selection: $model.settingsTab) {
            ForEach(SettingsTab.allCases) { tab in
                page(tab)
                    .tabItem { Label(tab.title, systemImage: tab.symbol) }
                    .tag(tab)
            }
        }
        .noInitialFocus()
    }

    @ViewBuilder
    private func page(_ tab: SettingsTab) -> some View {
        Form {
            switch tab {
            case .remote: RemoteSettings()
            case .storage: StorageSettings()
            case .appearance: AppearanceSettings()
            }
        }
        .formStyle(.grouped)
        .fitsContent()
        .frame(width: 520)
    }
}

/// The Settings tabs. Snapshot mode walks through every case.
enum SettingsTab: String, CaseIterable, Identifiable {
    case remote, storage, appearance

    var id: String { rawValue }

    var title: String {
        switch self {
        case .remote: "Fernzugriff"
        case .storage: "Speicher"
        case .appearance: "Darstellung"
        }
    }

    var symbol: String {
        switch self {
        case .remote: "antenna.radiowaves.left.and.right"
        case .storage: "externaldrive"
        case .appearance: "paintpalette"
        }
    }
}

struct RemoteSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Section {
            Toggle("Fernzugriff erlauben", isOn: $model.remoteEnabled)
            Toggle("Live-Sitzung aus der Ferne starten und stoppen", isOn: $model.remoteStartAllowed)
                .disabled(!model.remoteEnabled)
        } footer: {
            Text("Ausguck nimmt nur Verbindungen aus deinem privaten Tailscale-Netz an, und nur von Geräten mit dem Kopplungsschlüssel. Im Router wird kein Port geöffnet. Solange der Fernzugriff an ist, hält Ausguck den Mac wach.")
        }
        Section("Erreichbarkeit") {
            LabeledContent("Adresse im privaten Netz", value: model.networkAddress ?? "nicht verbunden")
            LabeledContent("Port", value: portText)
            LabeledContent("Verbundene Geräte", value: String(model.remoteClients.count))
        }
    }

    private var portText: String {
        switch model.serverState {
        case .listening(let port): String(port)
        case .failed(let reason): reason
        case .stopped: "aus"
        }
    }
}

struct StorageSettings: View {
    @Environment(AppModel.self) private var model
    @State private var refused = false

    var body: some View {
        Section {
            LabeledContent("Ordner", value: model.storage?.policy.mediaPath ?? "nicht festgelegt")
            LabeledContent("Zustand", value: state)
            Button("Ordner wählen …") { choose() }
        } footer: {
            Text("Standbilder landen ausschließlich in diesem Ordner auf dem externen Laufwerk. Ausguck merkt sich das Laufwerk an seiner Kennung, nicht am Namen. Fehlt es, ist es voll oder steckt ein anderes Laufwerk am selben Platz, wird nichts geschrieben – auch nicht ersatzweise auf den Mac. Ausguck zeichnet nichts automatisch auf.")
        }
        .alert("Kein externes Laufwerk", isPresented: $refused) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Der Ordner muss auf einem angeschlossenen externen Laufwerk liegen. Der Speicherort wurde nicht geändert.")
        }
    }

    private var state: String {
        switch model.storageVerdict {
        case .ready(let free): "Bereit · \(free.formatted(.byteCount(style: .file))) frei"
        case .blocked(let problem): problem.title
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Auswählen"
        panel.directoryURL = URL(fileURLWithPath: model.storage?.policy.mountPoint ?? "/Volumes")
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        refused = !model.chooseStorage(folder)
    }
}
