# GreyLink FreeRDP

FreeRDP 3 + OpenSSL 3 for iOS, packaged as a Swift Package binary target for
[GreyLink](#) — *One App. Every connection.*

GitHub Actions builds `FreeRDP.xcframework` on a GitHub-hosted Mac
(`.github/workflows/build.yml` → `Scripts/build-freerdp-ios.sh`), publishes it as a
release, and updates `Package.swift`. GreyLink's Xcode project depends on this
package, so Xcode downloads the engine automatically.

To update FreeRDP: Actions → **Build FreeRDP.xcframework** → **Run workflow** (choose versions).
Then in Xcode: File → Packages → Update to Latest Package Versions.

## Licenses
- FreeRDP — Apache License 2.0 — https://github.com/FreeRDP/FreeRDP
- OpenSSL — Apache License 2.0 — https://www.openssl.org
