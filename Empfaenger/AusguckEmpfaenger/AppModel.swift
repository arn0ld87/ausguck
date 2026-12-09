import AusguckKit
import Observation
import SwiftUI

/// Top-level state: the stored pairing and the session built from it.
@MainActor
@Observable
final class AppModel {
    private(set) var session: CameraSession?
    private(set) var storageError: String?

    @ObservationIgnored private let store: PairingStore

    init(store: PairingStore = PairingStore()) {
        self.store = store
        if let pairing = store.load() {
            let session = CameraSession(pairing: pairing)
            self.session = session
            session.start()
        }
    }

    /// Stores the pairing and connects. Returns false when it could not be saved.
    @discardableResult
    func pair(with pairing: Pairing) -> Bool {
        do {
            try store.save(pairing)
        } catch {
            storageError = "Die Kopplung konnte nicht im Schlüsselbund gespeichert werden."
            return false
        }
        storageError = nil
        session?.stop()
        let session = CameraSession(pairing: pairing)
        self.session = session
        session.start()
        return true
    }

    func unpair() {
        session?.stop()
        session = nil
        store.delete()
    }

    func scenePhaseChanged(_ phase: ScenePhase) {
        switch phase {
        case .active: session?.start()
        case .background: session?.stop()
        case .inactive: break
        @unknown default: break
        }
    }
}
