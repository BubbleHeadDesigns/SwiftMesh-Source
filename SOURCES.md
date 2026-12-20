# Find your SwiftMesh source

Match both the version and build number in the app. The two tags mark reconstructed source snapshots. Their order records source preparation, not the original development history. The default branch also contains repository guides and templates.

If you have a Git checkout, use the matching tag in a fresh working directory. If you have a named ZIP, save the matching checksum file beside it and run the command for that version on macOS. Stop if verification fails. Automatically generated GitHub archives have different bytes. Compare the digest with a trusted copy of this guide. A checksum alone cannot authenticate a publisher.

Each snapshot documents edits in `RELEASE_PROVENANCE.md`, including the feedback recipient, blank signing teams and synthetic test data. Use your own identifiers. For a missing build or a checksum mismatch, contact [support@bubbleheaddesigns.com](mailto:support@bubbleheaddesigns.com). Follow [SECURITY.md](SECURITY.md) for sensitive reports.

## SwiftMesh 1.0 (31) · Source r1

iPhone and iPad, including the iOS widget. Read `SETUP.md` in this snapshot before running a development copy.

- Git tag `v1.0-31-source-r1`
- Commit `ee79a7ec8f6116a7d34a7d8a0fcd09d1f50a35e2`
- Archive `SwiftMesh-1.0-31-source-r1.zip`
- SHA-256 `cdc6aace8a5e61ba3c4b3f18669e080bf2336e14ee68e68097b37cca9d14bacc`

```sh
shasum -a 256 -c SwiftMesh-1.0-31-source-r1.zip.sha256
```

## SwiftMesh 1.0.2 (40) · Source r3

iPhone, iPad, Apple Watch and Mac. Read `BUILDING.md` in this snapshot before running a development copy.

- Git tag `v1.0.2-40-source-r3`
- Commit `d1c9f0d003a1aec02a328f16db7109839b27dd89`
- Archive `SwiftMesh-1.0.2-40-source-r3.zip`
- SHA-256 `2ae88f6491b201756bd105bdc79d13077a60f5250a7b1c2e510ef283eae3d3fe`

```sh
shasum -a 256 -c SwiftMesh-1.0.2-40-source-r3.zip.sha256
```
