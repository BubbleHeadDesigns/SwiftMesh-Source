# Contributing to SwiftMesh

Start with a small, reproducible example. For possible exposure of messages, location, credentials or radio control, use [private security reporting](SECURITY.md).

## Report a bug

Use GitHub Issues for bugs and Discussions for general questions when available. Otherwise email [support@bubbleheaddesigns.com](mailto:support@bubbleheaddesigns.com). Include the app version and build, OS, device class, connection type and firmware if relevant. Describe the starting state, exact actions, expected result and observed result. Note whether the issue repeats in [simulation](TESTING.md#try-the-simulation). Use a synthetic screenshot or a short redacted log excerpt.

For an unread badge, for example, report the starting count, whether you scrolled or used the down arrow, the count on returning to the list and whether a new message arrived during the test.

## Prepare a change

1. Read the [architecture guide](ARCHITECTURE.md). Create a [developer copy](BUILDING.md) for local execution. Keep personal identifiers and signing settings out of your patch.
2. Make one focused change against the original source. Add a regression test or explain why a manual check is needed. Reproduce the problem before the fix when practical.
3. Include localized user-facing text and review accessibility for changed controls. Edit project.yml for target changes and leave generated Xcode projects out of the patch.
4. Run the relevant [tests](TESTING.md). Include passed, failed and skipped checks, the toolchain and anything that still needs hardware.
5. Review the diff for real radio addresses, coordinates, screenshots, backups, credentials and unrelated files. For dependency changes, include upstream revision, modifications, applicable notices and regeneration instructions.

Discuss your proposal with the maintainer before sending code. Use a pull request when invited. Changes are reviewed individually. Please do not send unsolicited attachments. The maintainer decides which changes to merge.

## Licensing

Only submit work you can share under the project's [GPL version 3 only terms](LICENSE). Before accepting code, the maintainer will review rights for both the public source and any separate official distribution. If additional permission is needed, it must be agreed explicitly. Submitting a patch does not transfer copyright or automatically grant separate licensing rights. Identify third-party material and preserve its existing notices. Consult [third-party attribution](THIRD_PARTY_NOTICES.md) before updating vendored code.
