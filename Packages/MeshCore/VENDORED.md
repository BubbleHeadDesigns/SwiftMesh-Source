# Provenance

This directory is vendored from the `MeshCore/` Swift package inside
[Avi0n/MeshCoreOne](https://github.com/Avi0n/MeshCoreOne). It was
originally unmodified except for this file; see "Local patches" at the end
for the bug fixes applied since.

- Upstream commit: `e94c498d256f60531a4181472cc97b560f5221e0` (2026-09-09)
- License: MIT (see `LICENSE` in this directory) — a separate, standalone
  license from the MeshCoreOne app itself, which is GPL-3.0.
- Why vendored rather than a git-URL Swift Package dependency: upstream only
  ships this package as a local path dependency
  (`.package(path: "../MeshCore")`); it has no independent tag or repository
  to fetch by URL.

To refresh this vendored copy: re-copy `MeshCore/` from a newer commit of
Avi0n/MeshCoreOne, keep this file's commit hash updated, and re-run the
`MeshCoreTests` target to confirm nothing in the public API changed underneath
SwiftMesh's own code (see `Transport/`, `Session/` in the `SwiftMesh` target).

## Local patches (not upstream)

The "unmodified" statement above no longer holds for the following files,
changed 2026-10-10 after a full-repository code review. Each is a bug fix
that should be offered upstream; until then, re-apply (or re-check) them
when refreshing this vendored copy.

- `Session/MeshCoreSession+Contacts.swift` — added `seedContactCache(_:)`
  so the host app can pre-load the per-session contact cache from its own
  durable mirror. Without it an incremental `getContacts(since:)` left
  unchanged Room Server contacts unknown to the session, and the receive
  path then classified their posts as direct messages. Also: `fetchContacts`
  now subscribes with an unbounded buffer so a several-hundred-contact dump
  can't be silently truncated by the default 100-slot `.bufferingNewest`
  policy and then marked clean.
- `Events/EventDispatcher.swift` — `subscribeTracked` takes an optional
  `bufferingPolicy` (default unchanged) to support the above.
- `Protocol/NeighboursParser.swift` — `total`/`results` counts read as
  `UInt16`, not `Int16`; a count ≥ 0x8000 from a remote node made
  `0..<resultsCount` trap.
- `Transport/WiFiTransport.swift` — `.failed`/`.cancelled` on an
  *established* connection now finish the data stream and cancel the
  `NWConnection` (same teardown as a receive error), so the session's
  receive loop ends and publishes `.disconnected`. Previously the session
  stayed `.connected` on a dead link.
- `Session/MeshCoreSession+BinaryProtocol.swift` — when the event stream
  ends mid-request the exchange fails immediately (`notConnected`) instead
  of letting the retransmit loop resend into a dead link until the overall
  timeout.
- `Session/MeshCoreSession.swift` — the auto-drain task only clears its
  slot if it is still the current drain (generation token); a cancelled
  old loop finishing late could otherwise nil out a newer loop's slot and
  allow two concurrent drains.
- `Protocol/PacketBuilder.swift` — `sendAnonReq` reverses the out-path
  *hop by hop* (hash-size aware) rather than bytewise, which was wrong for
  2-/3-byte hash modes. `Tests/.../RegionTests.swift` updated to match.
  **Not verified against firmware** — the bytewise behaviour was flagged
  by review, not by a live repro; if a repeater rejects anonymous requests
  over multi-byte-hash paths, this is the first place to look.
- `Protocol/PacketSize.swift` — `statusResponseMinimum` 58 → 59; the
  parser unconditionally reads a 4-byte field at offset 55.
- `LPP/LPPDecoder.swift` — LPP `current` (type 117) decoded as unsigned,
  matching `MMAParser` and the Cayenne LPP definition.
- `Protocol/DataExtensions.swift` — `Data(hexString:)` rejects odd-length
  input and non-hex characters (previously accepted a leading `+`/`-` and
  silently dropped a trailing nibble).
- `Session/MeshCoreSession.swift` — the auto message-drain loop pauses 20 ms
  between `getMessage()` calls instead of 100 ms, so a large backlog clears
  roughly 5x faster. Not firmware-verified; if a node drops or garbles
  responses during a long drain, restore the longer gap first.
- `Session/MeshCoreSession+Contacts.swift` — `fetchContacts` clamps the
  `reserveCapacity` hint from `CONTACTS_START` to 1,024. The count is an
  untrusted UInt32 from the device; reserving `0xFFFFFFFF` verbatim trapped
  the app on a single malformed frame (rogue companion, or injection into
  the unauthenticated Wi-Fi TCP stream).
- Tests (local additions/changes, no source impact):
  `Validation/MalformedInputRobustnessTests.swift` feeds every response
  code truncated and random payloads; the slow contact-stream test now
  runs longer than the inactivity timeout so it actually exercises the
  timer reset; the Wi-Fi "invalid host" test uses a closed loopback port
  instead of real DNS.
- `Session/MeshCoreSession.swift` — a DM from a Room Server contact is
  re-parsed as a room post only when its text type is 2 (signed plain,
  the only type with a 4-byte author prefix); if that re-parse fails, the
  original direct message is delivered instead of a parse failure that
  stalled `getMessage` and lost the dequeued message.
- `Session/MeshCoreSession.swift` — `startAutoMessageFetching` filters its
  subscription to `messagesWaiting` (so other traffic can't evict it) and
  runs one drain immediately, closing the gap between a caller's initial
  drain and the subscription. New `reliableEvents(filter:)` returns an
  unbounded stream for events that exist only in the stream (auto-fetched
  messages).
- `Session/MeshCoreSession.swift` — `stop()` gives telemetry unsubscribes
  at most 3 s in total instead of a full retry budget per subscription.
- `Session/MeshCoreSession+Messaging.swift` — `sendMessageWithRetry`
  subscribes for ACKs before each send and accepts the ACK of any attempt.
- `Protocol/Parsers+Auth.swift` — a login-success frame shorter than 7
  bytes is a parse failure, not a success with an empty key prefix.

- Batch 87 adds a zero-hop raw session command with length and radio
  identity checks. It reuses the existing packet builder and OK/error
  handling. No flood fallback or automatic retransmission.
