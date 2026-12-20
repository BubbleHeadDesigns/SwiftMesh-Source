# Release provenance · SwiftMesh 1.0.2 (40)

Made by BubbleHead Designs

## Source identification

The iOS and Mac upload archives were created on December 15, 2026. The selected development revision predates both archives. Its identifiers are supplied for provenance. A separate public source tree will have different Git identifiers.

| Reference | Identifier |
| --- | --- |
| Selected development commit | `251f487943ae10132ca19ee2330b2d1f9f5d2fb8` |
| Development tree | `ea8e215347cfd86e3a75ed11654cacfabdd4e2c4` |
| Archived iOS executable SHA-256 | `4afaf213bccec05ac175e513373d22f5ff6073cb2b57b35ee44678ef85cb6684` |
| Archived universal Mac executable SHA-256 | `c2fffefde6ae921923d71ef04319747f9b9f328d51f2da24584cb685dc81ca1b` |

The hashes identify the original executables in local Xcode Organizer archives. They are unsuitable as checksums for a source download, a locally rebuilt executable or a copy processed by Apple. The selection rests on chronology, source references and packaged resource comparisons. It cannot exclude every uncommitted edit at archive time.

## Source preparation

- Internal project history, operational notes, administration tools and test probes were excluded. Five test files received synthetic contact, key or coordinate examples. The application targets retained their original logic.
- The [Codec2 guide](Packages/Codec2/MODIFICATIONS.md) describes added generation inputs, four dated source comments and the importer update. All six generated tables and the version header reproduced byte for byte. [Third-party notices](THIRD_PARTY_NOTICES.md) document the component licenses.
- The [developer-copy tool](scripts/developer-copy.py) creates a new tree with substitute identifiers. Validation used independent developer identities for hosted tests. None of those generated identities were applied to the release source.
- After validation, the guides were expanded and the developer-copy utility was updated to include all eleven guides and check for missing root files before creating the copy. Project comments now point to BUILDING.md and identify five team settings. Subsequent work on cross-device synchronization is outside this snapshot.

## Source distribution revision 2 · December 20, 2026

This revision clarifies the GPL version, artwork permissions, contact addresses, contribution process and developer attribution. It also corrects a setup reference in a Git ignore comment. Application files, tests, project settings and packages are unchanged from the first prepared archive. Revision 2 retained the original feedback address. Use the [support instructions](README.md#get-help) for current questions and [security reporting](SECURITY.md) for sensitive issues.

## Source distribution revision 3 · December 20, 2026

This is a documented reconstruction. The original signed applications are unchanged. For this source distribution, the feedback recipient in AppSettingsView.swift is now support@bubbleheaddesigns.com. Reports composed using this copy have a different destination. The five signing team values are blank and the developer-copy helper accepts this format. WardriveExportTests uses a synthetic node prefix and a second invented location. The Codec2 resource adds ten credit lines and a statement about library use ahead of the complete prior text. The codec implementation and application version are unchanged.

The [build guide](BUILDING.md) explains how to make an independent development copy. No source download location is activated by these changes.

## Earlier validation before revision 3 · December 20, 2026

The following historical results describe the earlier recovery work. They are not test counts for revision 3.

The original archives used Xcode 27.2. Fresh local builds used Xcode 27.3 and XcodeGen 2.48.0 with signing disabled. The iOS Release build included the iOS widget, Watch app and complication. The universal Mac build contained arm64 and x86_64. Selected identifiers, deployment settings, version and build numbers, architecture sets and privacy manifests matched for all five bundles.

| Test run | Passed | Failed | Skipped |
| --- | ---: | ---: | ---: |
| MeshCore package | 510 | 0 | 0 |
| Mac application, Apple Silicon | 609 | 0 | 2 |
| iOS application, iPhone 17 Pro Simulator running iOS 27.2 | 596 | 0 | 2 |

Application counts are test cases. Individual parameter values are not counted again. Both platforms skipped the live map and Comchan feed checks. The same tests may run on multiple platforms. The [testing guide](TESTING.md) describes the isolation used.

A disposable change inside Codec2 produced a marker in the modified library object and final executable for iOS arm64 and both Mac architectures. The original products lacked the marker. A separate Apple Silicon harness exercised encoding and decoding through seven voice modes. Its synthetic output was identical with and without instrumentation. The probe is excluded from this source tree.

### Limits

The rebuild used installed developer tools and available package caches. Binary equality, code signing, physical-device installation, background behavior, real radio delivery and execution on Intel or Watch hardware were outside these checks. Image thumbnail diagnostics appeared during passing media tests and the Mac test host reported App Shortcuts service diagnostics. Those features warrant separate real-device checks. This record is not a security certification.

See [build instructions](BUILDING.md) and [the changelog](CHANGELOG.md) for context.
