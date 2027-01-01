# Android port

The Android implementation is being added alongside the existing iOS app. It reuses the platform's C emulator boundary and the pinned mGBA 0.10.5 core; the Android host is Java with a JNI bridge.

## Current Android milestone

- Native Android library and ROM library screen.
- Import uncompressed GBA, GBC and GB cartridges through Android's document picker.
- Classic mGBA gameplay surface with touch controls.
- App-private game and save directories.
- GitHub Actions builds a debug APK and uploads it as the superdream-android-debug-apk artifact.

This is an initial Classic-mode port, not feature parity with iOS yet. Audio, controller customization, save-state UI, graphics-pack management, GLB model importing and the Metal-based 3D Emerald enhancement have not been ported. The Android APK does not bundle ROMs or game assets.

## Build

Open Actions → Android APK → Run workflow or push an Android source change to main. The workflow verifies the mGBA 0.10.5 archive against the same SHA-256 pin used by the iOS build, checks the bundled third-party license notices, builds with the Android NDK and uploads an APK artifact.

The first target is Android arm64. The app supports Android API 26 and newer. Use a legally obtained, uncompressed cartridge file; ROMs and saves remain in the app's private storage.

## Licensing

The Android host and reused Superdream platform boundary are covered by the repository's MIT license. The mGBA core and its bundled components retain their own licenses and notices. The Android Classic APK does not include the separately licensed Emerald enhancement or its graphics data. Review LICENSING.md and DEPENDENCY_NOTICES.md before redistributing builds.
