# Personal macOS releases

This fork is configured for a personal Apple Silicon build. Releases are published publicly so the `tmcinerney/homebrew-tap` cask can download them without a GitHub token. The GPL-3.0 source remains available to everyone.

## Required one-time GitHub secrets

Create a GitHub environment named `personal-release`, add yourself as a required reviewer, and add these environment secrets:

- `DEVELOPER_ID_P12_BASE64`: Base64-encoded **dedicated** Developer ID Application certificate and private key in PKCS#12 format.
- `DEVELOPER_ID_P12_PASSWORD`: Password for that PKCS#12 file.
- `DEVELOPER_TEAM_ID`: Your Apple Developer Team ID.
- `APPLE_ID`: Apple Account used for notarization.
- `APPLE_APP_SPECIFIC_PASSWORD`: App-specific password for notarization.

Do not reuse signing material from another application. Prefer a new certificate dedicated to this workflow. The workflow only runs for a manual dispatch or a `personal-v*` tag on this repository's default branch. It never signs PR builds.

The `VoiceInk` and `VoiceInkRefineXPC` bundle IDs and XPC service identifier are namespaced to `com.tmcinerney.voiceink`. The build uses a release-only entitlement file and excludes upstream iCloud/push capabilities.

## Release

The weekly sync merges the latest upstream release tag and schedules a personal release for that version. Approve the `personal-release` environment to sign, notarize, and publish the archive. Release notes contain its SHA-256.

Conflicts stop the sync instead of being force-pushed. Builds may also contain earlier upstream changes already merged into this fork; the release notes link to the exact source.
