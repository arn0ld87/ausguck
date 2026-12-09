import AVFoundation
import AusguckKit
import SwiftUI

/// Shown while no pairing is stored: scan the QR code or paste the pairing text.
struct PairingView: View {
    let model: AppModel

    @State private var showScanner = false
    @State private var text = ""
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("Öffne Ausguck auf deinem Mac, zeige den Kopplungs-QR-Code an und scanne ihn hier. Dein iPhone muss dafür im selben privaten Netzwerk (Tailscale) sein wie der Mac.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                Section {
                    Button {
                        errorMessage = nil
                        showScanner = true
                    } label: {
                        Label("QR-Code scannen", systemImage: "qrcode.viewfinder")
                    }
                    .accessibilityLabel("QR-Code zum Koppeln scannen")
                }

                Section {
                    TextField("ausguck://pair?…", text: $text, axis: .vertical)
                        .lineLimit(1...4)
                        .font(.system(.footnote, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .accessibilityLabel("Kopplungstext")
                    PasteButton(payloadType: String.self) { strings in
                        if let first = strings.first { text = first }
                    }
                    .accessibilityLabel("Kopplungstext aus der Zwischenablage einfügen")
                    Button("Koppeln") { pair(text) }
                        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .accessibilityLabel("Mit dem eingegebenen Kopplungstext koppeln")
                } header: {
                    Text("Oder Text einfügen")
                } footer: {
                    if let message = errorMessage ?? model.storageError {
                        Text(message).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Mit Mac koppeln")
        }
        .fullScreenCover(isPresented: $showScanner) {
            ScannerScreen { pairing in
                showScanner = false
                if !model.pair(with: pairing) { errorMessage = model.storageError }
            }
        }
    }

    private func pair(_ input: String) {
        guard let pairing = Pairing(url: input) else {
            errorMessage = "Das ist kein gültiger Ausguck-Kopplungstext. Er beginnt mit ausguck://pair und enthält Adresse, Port und Schlüssel."
            return
        }
        errorMessage = nil
        if model.pair(with: pairing) { text = "" } else { errorMessage = model.storageError }
    }
}

/// Full-screen QR scanner with camera permission handling.
private struct ScannerScreen: View {
    enum Access {
        case checking, granted, denied, unavailable
    }

    let onPairing: (Pairing) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var access = Access.checking
    @State private var hint: String?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch access {
            case .checking:
                ProgressView()
            case .granted:
                QRScannerView(onCode: handle)
                    .ignoresSafeArea()
                    .accessibilityLabel("Kamerabild zum Scannen des Kopplungs-QR-Codes")
                VStack {
                    Spacer()
                    Text(hint ?? "Halte den QR-Code aus Ausguck auf dem Mac in das Bild.")
                        .font(.callout)
                        .multilineTextAlignment(.center)
                        .padding(12)
                        .background(Theme.videoBackground.opacity(0.85))
                        .padding(.bottom, 72)
                }
            case .denied:
                message(
                    title: "Kein Zugriff auf die Kamera",
                    detail: "Ausguck braucht die Kamera nur, um den Kopplungs-QR-Code zu scannen. Erlaube den Zugriff in den iOS-Einstellungen, oder füge den Kopplungstext stattdessen ein.",
                    showsSettings: true
                )
            case .unavailable:
                message(
                    title: "Keine Kamera verfügbar",
                    detail: "Auf diesem Gerät gibt es keine Kamera. Füge den Kopplungstext stattdessen ein.",
                    showsSettings: false
                )
            }
            VStack {
                HStack {
                    Spacer()
                    Button("Abbrechen") { dismiss() }
                        .buttonStyle(.bordered)
                        .accessibilityLabel("Scannen abbrechen")
                }
                .padding()
                Spacer()
            }
        }
        .task { await resolveAccess() }
    }

    private func message(title: String, detail: String, showsSettings: Bool) -> some View {
        VStack(spacing: 12) {
            Text(title).font(.headline)
            Text(detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if showsSettings {
                Button("Einstellungen öffnen") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .buttonStyle(.borderedProminent)
                .accessibilityLabel("iOS-Einstellungen für Ausguck öffnen")
            }
        }
        .padding(24)
    }

    private func resolveAccess() async {
        guard AVCaptureDevice.default(for: .video) != nil else {
            access = .unavailable
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            access = .granted
        case .notDetermined:
            access = await AVCaptureDevice.requestAccess(for: .video) ? .granted : .denied
        default:
            access = .denied
        }
    }

    private func handle(_ code: String) {
        if let pairing = Pairing(url: code) {
            onPairing(pairing)
        } else {
            hint = "Das ist kein Ausguck-Kopplungscode. Versuche es mit dem QR-Code aus der Mac-App."
        }
    }
}
