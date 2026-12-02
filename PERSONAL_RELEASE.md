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

After approving the `personal-release` environment, create a version tag such as `personal-v2.27.1`. The workflow builds the app with Developer ID, notarizes and staples it, then publishes `VoiceInk-<version>-arm64.zip` and a matching SHA-256 file as a public GitHub Release. The Homebrew cask updater opens a reviewable PR in `tmcinerney/homebrew-tap`; merge it to publish the version to your tap.

Upstream main is merged weekly by a separate workflow. Conflicts stop the sync instead of being force-pushed, so resolve any conflict in a normal PR before cutting a release.
