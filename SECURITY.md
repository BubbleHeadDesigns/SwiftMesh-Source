# Reporting a security problem

If a problem could expose private messages, credentials, location history or control of a radio, **email [security@bubbleheaddesigns.com](mailto:security@bubbleheaddesigns.com) privately**. Use a subject such as “SwiftMesh security report — backup restore”. Keep the first email short. Ordinary email may expose sensitive details.

1. Give the SwiftMesh version and build, platform, OS version and relevant firmware version.
2. Describe who can trigger the issue, what access they need and what you observed.
3. Include the smallest reproduction you can make with invented names and disposable data. Describe the impact without sending anyone's private information.
4. If more sensitive material is necessary, ask to arrange a suitable transfer method first. Please allow time for assessment before publishing details.

Do not send private keys, channel secrets, tokens, backup files, actual conversations, exact locations or unredacted logs. A contact QR code or a screenshot can identify an operator. The in-app problem report can include a node name, firmware details and an attached log. Inspect everything before sending.

If the project offers private vulnerability reporting on GitHub, you can use that channel instead. Avoid public issues, discussions and pull requests for security disclosures.

These instructions cover this 1.0.2 (40) snapshot. Please identify the affected version even if you found the issue in another release or a fork. No response deadline, bounty or maintenance period is promised.

## Messages and media

Direct messages, channel traffic and media use different mechanisms. Anyone with a shared channel key may be able to read channel traffic. Treat public channels as public. Devices that display messages can retain readable copies.

A direct chat can announce a photo or voice clip. The [raw media fragments](SwiftMesh/Services/PeerMediaDownload.swift) lack authenticated origin and a content hash. A completed download alone cannot establish the sender or integrity of those bytes. Verify sensitive information by another trusted means.

## Protect your installation

- Use a device passcode and review notification previews, widget content and paired devices. App Lock controls access to the interface. It does not encrypt each database field.
- **Export Private Key** can display the radio identity key in plain text on supported firmware. Keep it out of screen recordings, chats and reports. An app backup does not preserve that key.
- Treat app backups like credentials. Store the password separately. Older exports may be unencrypted.
- Keep the Mac Local API on loopback unless you understand the exposure. HTTP is unencrypted and a bearer token can authorize message transmission. Only the information page at `GET /` is public to clients that can reach the listener. Even `GET /status` requires authentication.
- Review the [external data flows](PRIVACY.md) before enabling a broker, location relay or received-link preview.

Only test against devices and services you control or have permission to use. Use [simulation](TESTING.md) for reproductions where possible. Source availability and passing regression tests do not establish independent security certification.
