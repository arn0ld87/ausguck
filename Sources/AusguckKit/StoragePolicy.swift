import Foundation

/// Decides whether media may be written. Pure logic: the app gathers the facts
/// about the disk (`VolumeFacts`) and this type gives the verdict, so the rules
/// can be tested without unplugging anything.
///
/// The rule: media goes to the one configured external volume, identified by its
/// volume UUID, or nowhere. There is no fallback location.
public struct StoragePolicy: Sendable, Equatable {
    /// The media folder, for example `/Volumes/Extern/Ausguck/Medien`.
    public var mediaPath: String
    /// The UUID of the volume that folder must live on.
    public var volumeUUID: String
    /// Stop writing when less than this is free.
    public var minimumFreeBytes: Int64

    public init(mediaPath: String, volumeUUID: String, minimumFreeBytes: Int64 = 2_000_000_000) {
        self.mediaPath = mediaPath
        self.volumeUUID = volumeUUID
        self.minimumFreeBytes = minimumFreeBytes
    }

    /// `/Volumes/<name>` for a path below it, nil for any other path.
    public var mountPoint: String? {
        let parts = mediaPath.split(separator: "/", omittingEmptySubsequences: true)
        guard mediaPath.hasPrefix("/"), !parts.contains(".."), parts.count >= 2, parts[0] == "Volumes" else { return nil }
        return "/Volumes/\(parts[1])"
    }

    public func verdict(_ facts: VolumeFacts) -> StorageVerdict {
        guard mountPoint != nil else { return .blocked(.notExternalPath) }
        // A plain folder at /Volumes/<name> (left behind by some tool while the
        // disk was away) lives on the internal disk. It is not the volume.
        guard facts.mountPointExists, facts.isMountedVolume else { return .blocked(.volumeMissing) }
        guard facts.isInternal == false else { return .blocked(.wrongVolume) }
        guard let uuid = facts.volumeUUID, uuid.caseInsensitiveCompare(volumeUUID) == .orderedSame else {
            return .blocked(.wrongVolume)
        }
        guard !facts.isReadOnly else { return .blocked(.readOnly) }
        guard let free = facts.freeBytes else { return .blocked(.volumeMissing) }
        guard free >= minimumFreeBytes else { return .blocked(.full(freeBytes: free)) }
        return .ready(freeBytes: free)
    }
}

/// What the app found out about the mount point right now.
public struct VolumeFacts: Sendable, Equatable {
    public var mountPointExists: Bool
    /// The mount point is the root of its own volume, not a folder on another one.
    public var isMountedVolume: Bool
    public var volumeUUID: String?
    public var isInternal: Bool?
    public var isReadOnly: Bool
    public var freeBytes: Int64?

    public init(mountPointExists: Bool, isMountedVolume: Bool, volumeUUID: String?, isInternal: Bool?,
                isReadOnly: Bool, freeBytes: Int64?) {
        self.mountPointExists = mountPointExists
        self.isMountedVolume = isMountedVolume
        self.volumeUUID = volumeUUID
        self.isInternal = isInternal
        self.isReadOnly = isReadOnly
        self.freeBytes = freeBytes
    }

    public static let missing = VolumeFacts(mountPointExists: false, isMountedVolume: false, volumeUUID: nil,
                                            isInternal: nil, isReadOnly: false, freeBytes: nil)
}

public enum StorageVerdict: Sendable, Equatable {
    case ready(freeBytes: Int64)
    case blocked(StorageProblem)

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}

public enum StorageProblem: Error, Sendable, Equatable {
    case notConfigured
    case notExternalPath
    case volumeMissing
    case wrongVolume
    case readOnly
    case full(freeBytes: Int64)
    case writeFailed(String)
}
