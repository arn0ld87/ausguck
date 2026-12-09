# Ausguck Empfänger (iOS)

iOS receiver for the Ausguck Mac app: pairs via QR code or pasted `ausguck://pair?…` text,
connects over TLS-PSK inside the private network, shows live video and plays live audio.
Uses the shared `AusguckKit` package one level up (`..`).

## Build for the iOS Simulator

```sh
cd Empfaenger
source ../tools/env.sh   # keeps all build output on the external volume
xcodebuild -project AusguckEmpfaenger.xcodeproj -scheme AusguckEmpfaenger \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath "$work/DerivedData" \
  -clonedSourcePackagesDirPath "$work/SourcePackages" \
  -packageCachePath "$work/spm-cache" \
  CODE_SIGNING_ALLOWED=NO build
```

## Signing for a real device

No team is stored in the project. Either pass it on the command line:

```sh
xcodebuild … -destination 'generic/platform=iOS' DEVELOPMENT_TEAM=<your team id> build
```

or copy `Local.xcconfig.example` to `Local.xcconfig` (ignored by git) and set `DEVELOPMENT_TEAM` there;
`Base.xcconfig` includes it when present.

## Layout

`AusguckEmpfaenger/` is a synchronized folder: new Swift files are picked up without editing the project.
One `CameraSession` bundles connection, video and audio of one Mac, so a second camera is a second session.
