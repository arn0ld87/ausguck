import AppKit
import AusguckKit
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Shows what a receiver needs: the QR code, or the same thing as text.
/// Whoever holds this code can watch and listen, so the popover says so.
struct PairingView: View {
    @Environment(AppModel.self) private var model
    @State private var confirmsReset = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.lg) {
            Text("Empfänger koppeln").font(.headline)
            if let pairing = model.pairing {
                HStack(alignment: .top, spacing: Space.lg) {
                    if let code = QRCode.image(for: pairing.url) {
                        Image(nsImage: code)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 168, height: 168)
                            .accessibilityLabel("QR-Code zum Koppeln")
                    }
                    VStack(alignment: .leading, spacing: Space.sm) {
                        Text("Öffne Ausguck auf deinem iPhone und scanne den Code. Beide Geräte müssen im selben Tailscale-Netz sein.")
                        Text("\(pairing.host):\(String(pairing.port))")
                            .font(.callout.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        Button(copied ? "Kopiert" : "Als Text kopieren") {
                            // Keep the key off other devices and out of clipboard histories,
                            // and take it back after a minute.
                            let board = NSPasteboard.general
                            board.prepareForNewContents(with: .currentHostOnly)
                            board.setString(pairing.url, forType: .string)
                            board.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
                            let mine = board.changeCount
                            Task {
                                try? await Task.sleep(for: .seconds(60))
                                if board.changeCount == mine { board.clearContents() }
                            }
                            copied = true
                        }
                    }
                    .frame(width: 240, alignment: .leading)
                }
                Text("Der Code enthält den Schlüssel zu Bild und Ton. Zeig ihn niemandem und schick ihn nicht über fremde Dienste.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text(unavailable)
                    .foregroundStyle(.secondary)
                    .frame(width: 424, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            Button("Neuen Schlüssel erzeugen …", role: .destructive) { confirmsReset = true }
                .confirmationDialog("Neuen Schlüssel erzeugen?", isPresented: $confirmsReset) {
                    Button("Neuen Schlüssel erzeugen", role: .destructive) { model.resetPairingKey() }
                } message: {
                    Text("Alle gekoppelten Geräte verlieren sofort den Zugriff und müssen neu gekoppelt werden.")
                }
        }
        .padding(Space.xl)
        .noInitialFocus()
    }

    private var unavailable: String {
        if model.keychainProblem { return "Der Kopplungsschlüssel im Schlüsselbund ist nicht lesbar. Entsperre den Schlüsselbund und starte Ausguck neu." }
        if !model.remoteEnabled { return "Der Fernzugriff ist ausgeschaltet. Schalte ihn in den Einstellungen ein." }
        if case .failed(let reason) = model.serverState { return "Der Fernzugriff läuft nicht: \(reason)" }
        if model.networkAddress == nil {
            return "Dieser Mac ist mit keinem privaten Netz verbunden. Starte Tailscale und melde dich an, dann erscheint hier der Code."
        }
        return "Der Fernzugriff startet …"
    }
}

enum QRCode {
    static func image(for text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        let rep = NSCIImageRep(ciImage: output)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}
