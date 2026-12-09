import Testing
@testable import AusguckKit

struct StoragePolicyTests {
    private let uuid = "1B2C3D4E-0000-4000-8000-ABCDEF012345"
    private var policy: StoragePolicy {
        StoragePolicy(mediaPath: "/Volumes/Extern/Ausguck/Medien", volumeUUID: uuid, minimumFreeBytes: 1_000)
    }

    private func facts(exists: Bool = true, mounted: Bool = true, uuid: String? = "1B2C3D4E-0000-4000-8000-ABCDEF012345",
                       internal isInternal: Bool? = false, readOnly: Bool = false, free: Int64? = 5_000) -> VolumeFacts {
        VolumeFacts(mountPointExists: exists, isMountedVolume: mounted, volumeUUID: uuid, isInternal: isInternal,
                    isReadOnly: readOnly, freeBytes: free)
    }

    // MARK: mountPoint

    @Test(arguments: [
        ("/Volumes/X/a/b", "/Volumes/X"),
        ("/Volumes/X/a", "/Volumes/X"),
        ("/Volumes/X", "/Volumes/X"),
        ("/Volumes/X/", "/Volumes/X"),
        ("//Volumes//Extern//Medien", "/Volumes/Extern"),
        ("/Volumes/My Disk/Medien", "/Volumes/My Disk"),
    ])
    func mountPointOfVolumePath(path: String, expected: String) {
        #expect(StoragePolicy(mediaPath: path, volumeUUID: uuid).mountPoint == expected)
    }

    @Test(arguments: ["/Users/me/Medien", "/Volumes", "/Volumes/", "relative/path", "", "/", "/tmp/Volumes/X",
                      "/volumes/X/a"])
    func mountPointNil(path: String) {
        #expect(StoragePolicy(mediaPath: path, volumeUUID: uuid).mountPoint == nil)
    }

    @Test func relativePathLookingLikeVolumesIsNotAMountPoint() {
        #expect(StoragePolicy(mediaPath: "Volumes/X/a", volumeUUID: uuid).mountPoint == nil)
        #expect(StoragePolicy(mediaPath: "/Volumes/X/../../Users/a", volumeUUID: uuid).mountPoint == nil)
    }

    // MARK: verdict

    @Test func missingFacts() {
        #expect(policy.verdict(.missing) == .blocked(.volumeMissing))
    }

    @Test func leftoverFolderDoesNotCountAsVolume() {
        #expect(policy.verdict(facts(exists: true, mounted: false)) == .blocked(.volumeMissing))
    }

    @Test func mountedButNotExistingIsMissing() {
        #expect(policy.verdict(facts(exists: false, mounted: true)) == .blocked(.volumeMissing))
    }

    @Test func uuidMismatch() {
        #expect(policy.verdict(facts(uuid: "FFFFFFFF-0000-4000-8000-ABCDEF012345")) == .blocked(.wrongVolume))
    }

    @Test func missingUUIDIsWrongVolume() {
        #expect(policy.verdict(facts(uuid: nil)) == .blocked(.wrongVolume))
    }

    @Test func uuidComparisonIsCaseInsensitive() {
        #expect(policy.verdict(facts(uuid: uuid.lowercased())).isReady)
        let lowerPolicy = StoragePolicy(mediaPath: policy.mediaPath, volumeUUID: uuid.lowercased(), minimumFreeBytes: 1_000)
        #expect(lowerPolicy.verdict(facts(uuid: uuid.uppercased())).isReady)
    }

    @Test func internalVolumeIsWrongVolume() {
        // Code behaviour: internal volumes are rejected as .wrongVolume, even with matching UUID.
        #expect(policy.verdict(facts(internal: true)) == .blocked(.wrongVolume))
    }

    @Test func unknownInternalFlagIsWrongVolume() {
        // Code behaviour: the guard is `isInternal == false`, so an unknown (nil) flag fails closed.
        #expect(policy.verdict(facts(internal: nil)) == .blocked(.wrongVolume))
    }

    @Test func readOnly() {
        #expect(policy.verdict(facts(readOnly: true)) == .blocked(.readOnly))
    }

    @Test func freeBelowMinimum() {
        #expect(policy.verdict(facts(free: 999)) == .blocked(.full(freeBytes: 999)))
        #expect(policy.verdict(facts(free: 0)) == .blocked(.full(freeBytes: 0)))
    }

    @Test func freeExactlyMinimumIsReady() {
        #expect(policy.verdict(facts(free: 1_000)) == .ready(freeBytes: 1_000))
    }

    @Test func unknownFreeBytesBlocksAsVolumeMissing() {
        // Code behaviour: nil free bytes -> .volumeMissing (fail closed), not ready.
        #expect(policy.verdict(facts(free: nil)) == .blocked(.volumeMissing))
    }

    @Test func allGood() {
        let verdict = policy.verdict(facts())
        #expect(verdict == .ready(freeBytes: 5_000))
        #expect(verdict.isReady)
    }

    @Test func defaultMinimumIsTwoGigabytes() {
        #expect(StoragePolicy(mediaPath: "/Volumes/X/a", volumeUUID: uuid).minimumFreeBytes == 2_000_000_000)
    }

    @Test func pathOutsideVolumesIsNotExternal() {
        let p = StoragePolicy(mediaPath: "/Users/me/Medien", volumeUUID: uuid, minimumFreeBytes: 1_000)
        #expect(p.verdict(facts()) == .blocked(.notExternalPath))
    }

    @Test func emptyMediaPathIsNotExternal() {
        // Code behaviour: verdict never returns .notConfigured; an empty path is .notExternalPath.
        let p = StoragePolicy(mediaPath: "", volumeUUID: uuid)
        #expect(p.verdict(facts()) == .blocked(.notExternalPath))
    }

    @Test func emptyUUIDNeverMatchesARealVolume() {
        // Code behaviour: an empty UUID is not treated as "not configured"; it just mismatches.
        let p = StoragePolicy(mediaPath: "/Volumes/X/a", volumeUUID: "", minimumFreeBytes: 1_000)
        #expect(p.verdict(facts()) == .blocked(.wrongVolume))
    }
}
