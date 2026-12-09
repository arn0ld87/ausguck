# Ausguck

A native macOS app (SwiftUI, AVFoundation) that shows the Mac's camera and
microphone live and streams them to a native iOS receiver over TLS-PSK inside
the user's Tailscale network. No database, no automatic recording.

## Layout

- `Sources/Ausguck/` the Mac app: `Capture/` (source, session, encoder, pipeline), `Remote/` (server, keychain), `Storage/` (the only code that writes media), `UI/`, `AppModel.swift`.
- `Sources/AusguckKit/` logic shared with the receiver, no UI: wire protocol, pairing, peer filter, storage policy.
- `Empfaenger/` the iOS receiver (hand-written Xcode project, depends on AusguckKit).
- `build.sh` builds, signs, and installs `<workspace>/App/Ausguck.app`. The workspace is the folder that contains this repository.

## Hard rules

- Everything lives on the external volume: repository, build products, DerivedData, caches, temp files, test artifacts. Every script sources `tools/env.sh`, which refuses to run on the startup volume. Never call `swift build`, `swift test`, or `xcodebuild` without the paths it sets.
- Media (stills today) is written only by `StorageGuard`, only to the configured external volume, verified by volume UUID. No fallback, no staging on the internal disk, no folder created under `/Volumes`.
- No automatic recording. Live frames stay in memory.
- Remote access listens on the private network's address only and requires the pairing key. Never log the key.
- No cameras in the UI that are not implemented and tested.
- UI text is German; code, comments, and commit messages are English.

## Build and check

- Build: `./build.sh` (add `--open` to restart the app).
- Unit tests: `tools/test.sh`.
- Self-test (synthetic frames through the real encoder and server, plus the storage guard): `tools/selftest.sh`. Exit 0 when every check passes. Add a check for every story with logic.
- Snapshots: `tools/snap.sh` writes `<workspace>/work/shots/<state>-light.png` and `-dark.png` for every window state and Settings tab. Look at them after every UI change.
- Snapshots, the self-test, and `--testbild` use a throwaway key and never touch the keychain, the camera, or saved settings.
- Then check the grid: `tools/grid-lint.sh` and `swift tools/check-layout.swift <workspace>/work/shots/*-layout.json`. Both print PASS.

## Design rules

- Use Apple's controls and system styles. Only the accent color is custom: `UI/Theme.swift` (`ThemeStore.defaultID`). People change it, and light or dark mode, in Settings > Appearance.
- Views use `.tint`, `Palette.accent`, `Palette.accentText` (accent-colored text), and `Palette.onAccent` (text on an accent fill). Never hard-code colors, radii, or durations in views.
- Compare accents: add `APP_ACCENT=<id>` to the snapshot command.
- Spacing comes from `Space` in `UI/Grid.swift`, on a 4 pt grid. Mark custom pages and cards with `.gridArea` and `.gridProbe`.
- Windows open calm: `.noInitialFocus()` on every window and sheet (no focus ring or selected text on open), `.fitsContent()` on sheets and Settings tabs (no scroll bar with nothing to scroll). System scroll bars. Both in `UI/WindowBehavior.swift`.
- Settings: one tab per topic in `SettingsView.swift`, one grouped Form per tab. Add a case to `SettingsTab` for a new tab.
- Window chrome (title bar, toolbar, sidebar, menus, sheets) stays system. Buttons use system styles, like `.borderedProminent`.
- Colors: `.primary`, `.secondary`, `.tint`, and system colors. Never fixed grays or white for text.
- Every action has a menu bar item and a keyboard shortcut.
- `Label` for icon and text pairs. SF Symbols for icons.
- `ContentUnavailableView` for empty states.
- Liquid Glass belongs to floating controls only, never to content.

## Skills

The bama plugin has a skill for each step: `mac-design` (design rules),
`design-system` (accent and tokens), `layout-grid`, `ux-design`,
`swift-swiftui`, `os-integrations`, `performance`, `build-and-verify`,
`test-mac-app`, `app-icon`, `user-stories`, and `improve-loop`. Use them.

## Git

Commit only when the user asks. Conventional Commits. Never push or publish unasked.
