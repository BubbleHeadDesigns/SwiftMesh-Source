# Reconstruction of SwiftMesh 1.0 (31)

The retained iOS archive was created on December 6, 2026 at 21:53:15 UTC and records an upload to Apple at 22:10:01 UTC. It contains the app and its widget. Its source revision was inferred from the commit immediately preceding the archive, matching version settings, historical feedback literal and source paths in the app and widget debug symbols. No source revision identifier was embedded in the inspected archive metadata. Historical uncommitted edits cannot be ruled out.

The original compiler environment was Xcode 27.2 (27B52), iPhoneOS 27.2. A recovery build using Xcode 27.3 matched the source paths in the debug symbols and the linked library names, with differences in compiled files, tool metadata and signing. Source path matches cannot prove file contents. The archived binary and this package are distinct artifacts.

## Preparation changes · December 20, 2026

- Changed the feedback recipient in SwiftMesh/Views/Settings/AppSettingsView.swift to the project support alias. A report composed from this source goes to a different mailbox. The historical address was omitted for privacy.
- Cleared five development team settings and updated the signing guidance in project.yml. Original bundle IDs and shared group declarations remain for reference. Use [an independent copy](SETUP.md) for running.
- Replaced contact and room identifiers and location examples in ContactImportViewTests, RoomAnnouncementTests, WardriveExportTests and WatchModelsTests with synthetic values. Changed the corresponding expectations.
- Added the supplemental Python MIT notice, release documentation, ignore rules and a developer-copy utility. Excluded unrelated planning material, distribution administration, research and development tools outside the build inputs. No version or build number was changed.

The ZIP does not include the original developer's credentials, signing profiles, Git history, compiled applications or Apple frameworks. Use the separately supplied SHA-256 digest to check the archive before extracting it.
