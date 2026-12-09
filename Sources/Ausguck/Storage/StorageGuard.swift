import AusguckKit
import Foundation

/// The only code that writes media. It checks the real disk against
/// `StoragePolicy` before every write and never falls back to another place.
nonisolated struct StorageGuard: Sendable {
    let policy: StoragePolicy

    /// The policy from the environment (tests), from Settings, or a first-run
    /// proposal: the `Medien` folder beside the app, when the app lives on an
    /// external volume. Nil means: not configured, nothing can be saved.
    static func configured(persist: Bool = false) -> StorageGuard? {
        let environment = ProcessInfo.processInfo.environment
        if let path = environment["APP_MEDIA_PATH"], let uuid = environment["APP_MEDIA_UUID"] {
            return StorageGuard(policy: StoragePolicy(mediaPath: path, volumeUUID: uuid))
        }
        let defaults = UserDefaults.standard
        if let path = defaults.string(forKey: Keys.path), let uuid = defaults.string(forKey: Keys.uuid) {
            return StorageGuard(policy: StoragePolicy(mediaPath: path, volumeUUID: uuid))
        }
        // <workspace>/App/Ausguck.app -> <workspace>/Medien
        let proposal = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Medien", directoryHint: .isDirectory)
        guard let guardian = adopt(folder: proposal) else { return nil }
        if persist { guardian.remember() }
        return guardian
    }

    /// A guard for `folder`, if it lies on a mounted external volume.
    static func adopt(folder: URL) -> StorageGuard? {
        let draft = StoragePolicy(mediaPath: folder.path, volumeUUID: "")
        guard let mountPoint = draft.mountPoint else { return nil }
        let facts = facts(mountPoint: mountPoint)
        guard facts.isMountedVolume, facts.isInternal == false, let uuid = facts.volumeUUID else { return nil }
        return StorageGuard(policy: StoragePolicy(mediaPath: folder.path, volumeUUID: uuid))
    }

    func remember() {
        UserDefaults.standard.set(policy.mediaPath, forKey: Keys.path)
        UserDefaults.standard.set(policy.volumeUUID, forKey: Keys.uuid)
    }

    private enum Keys {
        static let path = "storage.mediaPath"
        static let uuid = "storage.volumeUUID"
    }

    // MARK: - Checking

    func verdict() -> StorageVerdict {
        guard let mountPoint = policy.mountPoint else { return .blocked(.notExternalPath) }
        return policy.verdict(Self.facts(mountPoint: mountPoint))
    }

    /// Reads the state of `/Volumes/<name>` without creating anything.
    static func facts(mountPoint: String) -> VolumeFacts {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: mountPoint, isDirectory: &isDirectory), isDirectory.boolValue else {
            return .missing
        }
        let url = URL(fileURLWithPath: mountPoint, isDirectory: true)
        let keys: Set<URLResourceKey> = [
            .isVolumeKey, .volumeUUIDStringKey, .volumeIsInternalKey, .volumeIsReadOnlyKey,
            .volumeAvailableCapacityKey, .volumeURLKey,
        ]
        guard let values = try? url.resourceValues(forKeys: keys) else {
            return VolumeFacts(mountPointExists: true, isMountedVolume: false, volumeUUID: nil,
                               isInternal: nil, isReadOnly: false, freeBytes: nil)
        }
        // The mount point must be the root of its own volume. A leftover folder
        // at /Volumes/<name> reports the startup volume as its volume instead.
        let isRoot = values.isVolume == true && values.volume?.standardizedFileURL.path == url.standardizedFileURL.path
        return VolumeFacts(
            mountPointExists: true, isMountedVolume: isRoot, volumeUUID: values.volumeUUIDString,
            isInternal: values.volumeIsInternal, isReadOnly: values.volumeIsReadOnly ?? false,
            freeBytes: values.volumeAvailableCapacity.map(Int64.init))
    }

    // MARK: - Writing

    /// Saves `data` as `name` in the media folder. Returns the file, or the
    /// reason nothing was written. A failed write leaves no partial file behind.
    func save(_ data: Data, name: String) -> Result<URL, StorageProblem> {
        if case .blocked(let problem) = verdict() { return .failure(problem) }
        guard let mountPoint = policy.mountPoint else { return .failure(.notExternalPath) }
        let folder = URL(fileURLWithPath: policy.mediaPath, isDirectory: true)
        // No "..", and no symlink that leads off the volume.
        guard !policy.mediaPath.split(separator: "/").contains(".."),
              folder.resolvingSymlinksInPath().path.hasPrefix(mountPoint + "/") else { return .failure(.notExternalPath) }
        let file = folder.appending(path: name)
        let partial = folder.appending(path: ".\(name).teil")
        do {
            // The volume is verified, so this creates folders on it and nowhere else.
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // Never through an existing file or link at that name.
            try data.write(to: partial, options: .withoutOverwriting)
            // Between the check and the write the disk can vanish. Make sure the
            // bytes really landed on the configured volume before calling it saved.
            let landed = try partial.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
            guard landed?.caseInsensitiveCompare(policy.volumeUUID) == .orderedSame,
                  partial.resolvingSymlinksInPath().path.hasPrefix(mountPoint + "/") else {
                try? FileManager.default.removeItem(at: partial)
                return .failure(.wrongVolume)
            }
            try FileManager.default.moveItem(at: partial, to: file)
            return .success(file)
        } catch {
            try? FileManager.default.removeItem(at: partial)
            // Say why, with fresh facts: usually the disk was pulled or filled up.
            if case .blocked(let problem) = verdict() { return .failure(problem) }
            return .failure(.writeFailed(error.localizedDescription))
        }
    }
}

nonisolated extension StorageProblem {
    /// One line for the status bar.
    var title: String {
        switch self {
        case .notConfigured: "Kein Speicherort"
        case .notExternalPath: "Kein externes Laufwerk"
        case .volumeMissing: "Laufwerk fehlt"
        case .wrongVolume: "Falsches Laufwerk"
        case .readOnly: "Schreibgeschützt"
        case .full: "Laufwerk voll"
        case .writeFailed: "Schreiben fehlgeschlagen"
        }
    }

    /// What happened and what to do, for alerts and help text.
    func explanation(volumeName: String) -> String {
        switch self {
        case .notConfigured:
            "Wähle in den Einstellungen einen Ordner auf deinem externen Laufwerk. Bis dahin speichert Ausguck nichts."
        case .notExternalPath:
            "Der Speicherort liegt nicht auf einem externen Laufwerk. Ausguck speichert nur dort."
        case .volumeMissing:
            "„\(volumeName)“ ist nicht angeschlossen. Schließ das Laufwerk an – Ausguck weicht nicht auf den Mac aus."
        case .wrongVolume:
            "Unter „\(volumeName)“ liegt ein anderes Laufwerk als das eingestellte. Es wurde nichts geschrieben."
        case .readOnly:
            "„\(volumeName)“ ist schreibgeschützt."
        case .full(let free):
            "Auf „\(volumeName)“ sind nur noch \(free.formatted(.byteCount(style: .file))) frei. Schaff Platz, dann speichert Ausguck wieder."
        case .writeFailed(let reason):
            "Das Schreiben auf „\(volumeName)“ ist abgebrochen: \(reason)"
        }
    }
}
