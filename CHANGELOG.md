# Changelog

All notable changes to MouseLine. Versions follow [Semantic Versioning](https://semver.org).

## 0.1.9

- Fixed a brief flash of the trail dot on a plain right-click. The trail now appears only after the pointer moves more than 6 points from where you pressed the button.

## 0.1.8

- Fixed Swift Testing compatibility in the updater transaction suite while retaining the verified updater safeguards.

## 0.1.7

- Added **Check for Updates…** to Settings → General. Enabling automatic checks starts
  a check immediately. Each installation still requires explicit approval.
- The updater validates the stable GitHub release, its checksum, the arm64 app's identifier
  and version, and the pinned project signature. It replaces the running copy atomically
  and restores the previous copy if the new app fails to start.
- Localized update prompts, progress and errors in all supported languages.

## 0.1.6

- Added an automatic update preference in Settings → General. MouseLine checks the latest GitHub release, verifies its SHA-256 checksum, and offers to install it directly.

## 0.1.5

- Expanded the README with setup instructions and a detailed explanation of Maximize or restore window.

## 0.1.4

- Added “Maximize or restore window” (`toggleMaximize`) to switch between the usable
  desktop and the window's previous frame with one gesture. The default Up gesture is unchanged.

## 0.1.3

- Apple Silicon package built on an Intel GitHub Actions runner to avoid Apple Silicon runner capacity delays.

## 0.1.2

- Apple Silicon release with the macOS 15 hostless URL fix and published SHA-256 checksum.

## 0.1.1

- Fixed hostless mouseline:toggle URL parsing on macOS 15.
- Release builds now target Apple Silicon (arm64) and publish a SHA-256 checksum.

## Unreleased

- Install script: `curl -fsSL https://raw.githubusercontent.com/opendino/mouseline/main/install.sh | bash`
  installs or updates MouseLine without the Gatekeeper warning.
- Releases are signed with a fixed project certificate, so updates keep the Accessibility
  permission. Updating from 0.1.0 asks for it once more.
- Homebrew installs with one command: `brew install --cask opendino/tap/mouseline`.

## 0.1.0

The first public release.

- Mouse gestures with the right or middle button: 32 built-in shapes (lines, diagonals,
  L corners, U / arch, C, chevrons), a glowing trail, Esc to cancel, hold still for the
  context menu.
- Actions: tile, maximize, center, minimize, close and full-screen windows, move a window
  to the next display; hide or quit apps; back / forward; Mission Control, show desktop,
  lock screen, sleep display; media keys; keyboard shortcuts, open app or URL, shell
  commands and AppleScript.
- Custom gestures, per-app gestures and excluded apps.
- Calibration with the real trigger button: fits recognition to how you draw and keeps
  your strokes as personal examples.
- Recognition test area, global on/off shortcut, required modifier key, sound and haptic
  feedback, launch at login, export / import / reset of settings.
- Settings window in the style of System Settings; Liquid Glass on macOS 26 with
  fallbacks for macOS 13–15; light, dark or system theme.
- 20 languages with an in-app language picker; right-to-left layout for Arabic.
- Universal app (Apple silicon and Intel), macOS 13 or later. No network access.
