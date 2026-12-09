import AVFoundation

/// A camera the app can show. Today that is the Mac's built-in camera; the
/// type exists so a second kind can be added without touching sessions or views.
nonisolated struct CaptureSource: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable {
        case builtInCamera
    }

    /// The device's unique ID.
    let id: String
    let name: String
    let kind: Kind
}

nonisolated enum SourceCatalog {
    /// Only cameras built into this Mac. External and Continuity cameras are
    /// left out until they are implemented and tested.
    static func videoSources() -> [CaptureSource] {
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera], mediaType: .video, position: .unspecified)
        return discovery.devices
            .filter { !$0.isContinuityCamera }
            .map { CaptureSource(id: $0.uniqueID, name: $0.localizedName, kind: .builtInCamera) }
    }

    /// The Mac's default microphone, if it has one.
    static func microphone() -> AVCaptureDevice? {
        AVCaptureDevice.default(for: .audio)
    }
}

/// Camera or microphone permission, as the app needs to explain it.
nonisolated enum Permission: Sendable, Equatable {
    case notAsked, granted, denied

    init(_ status: AVAuthorizationStatus) {
        switch status {
        case .authorized: self = .granted
        case .notDetermined: self = .notAsked
        default: self = .denied
        }
    }

    static func current(_ media: AVMediaType) -> Permission {
        Permission(AVCaptureDevice.authorizationStatus(for: media))
    }
}
