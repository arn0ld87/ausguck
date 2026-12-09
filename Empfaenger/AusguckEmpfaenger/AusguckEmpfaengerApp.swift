import AusguckKit
import SwiftUI

@main
struct AusguckEmpfaengerApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase
    @State private var offered: Pairing?

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .tint(Theme.accent)
                .preferredColorScheme(.dark)
                // The Camera app opens the pairing QR code straight in Ausguck.
                .onOpenURL { url in
                    // Any app or website can open this link. Ask before trusting it.
                    offered = Pairing(url: url.absoluteString)
                }
                .alert("Mit diesem Mac koppeln?", isPresented: Binding(get: { offered != nil }, set: { if !$0 { offered = nil } })) {
                    Button("Koppeln") { if let offered { model.pair(with: offered) } }
                    Button("Abbrechen", role: .cancel) {}
                } message: {
                    Text("Adresse: \(offered?.host ?? "")\nKopple nur mit einem Code, den dein eigener Mac in Ausguck anzeigt. Eine bestehende Kopplung wird ersetzt.")
                }
                .onChange(of: scenePhase) { _, phase in
                    model.scenePhaseChanged(phase)
                }
        }
    }
}

struct RootView: View {
    let model: AppModel

    var body: some View {
        if let session = model.session {
            LiveView(session: session, onUnpair: model.unpair)
        } else {
            PairingView(model: model)
        }
    }
}
