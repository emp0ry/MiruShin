# MiruShin Watch Party Relay Protocol v1

**English** · [Русский](PROTOCOL.ru.md) · [日本語](PROTOCOL.ja.md) · [Documentation](../docs/README.md)

The protocol is transport-neutral compact JSON over WebSockets. Cloudflare is
only the reference host; compatible Node.js, Bun, Deno, Go, Rust, and other
servers may implement the same HTTP and WebSocket contract.

Every WebSocket message has this envelope:

```json
{"v":1,"type":"event","data":{}}
```

Unknown versions must be rejected with `protocol_mismatch`. Unknown or invalid
message shapes must not be routed.

## Room creation and credentials

`POST /rooms` accepts:

Both `POST /pair` and `POST /rooms` require the owner signature. Use UTC milliseconds and a random 16-byte lowercase hex nonce. Send lowercase hex HMAC-SHA256 in `X-Party-Signature`. Use the 64-character UTF-8 pairing key and sign the following six fields joined with LF and no trailing newline. The fields are protocol, version, POST, absolute endpoint URL, decimal time and nonce. Verify the pairing proof as the same MAC of `paired\n` followed by the signature. Requests expire after 90 seconds. Each room nonce can create one room. Never send the key in an invite or WebSocket.

New guests set `freshSnapshot: true` on authenticate and request a host snapshot with `helloRequest`. Each sender attaches a session `epoch` and increasing `sequence`. Directed snapshots reuse the last broadcast sequence. `advancing` reports observed player progress. Legacy guests can still join.

```json
{"protocol":"mirushin-watch-party","version":1,"time":1700000000000,"nonce":"0123456789abcdef0123456789abcdef"}
```

It returns a random room ID plus independent cryptographically random host and
join tokens. A compliant server stores token hashes, does not log secrets, and
never places tokens in WebSocket URLs. The host token is never included in an
invite.

The client connects to `/rooms/{roomId}/connect`, then immediately sends:

```json
{
  "v": 1,
  "type": "authenticate",
  "data": {
    "role": "guest",
    "token": "invite join token",
    "sessionId": "stable random session id for this connection"
  }
}
```

The same session ID replaces a stale socket on reconnect and retains its
participant ID. There is exactly one authoritative host.

## Relay messages

- `welcome`: own participant ID and the current participant list.
- `participantJoined`, `participantLeft`, `participantUpdated`, `participants`:
  room membership changes.
- `hostDisconnected`, `hostReconnected`, `roomClosed`: deterministic host
  lifecycle without host election.
- `event`: an existing MiruShin `WatchPartyEvent` plus a sender ID. A host may
  optionally target a snapshot to one participant.
- `error`: stable `code`, user-safe `message`, and optional `fatal` flag.

Host playback events are broadcast to all guests. Guest control requests are
sent only to the host. The relay checks the latest host permissions, then the
host independently validates the request and broadcasts the canonical result.

## Synchronized data

Version 1 carries play, pause, seek, speed, episode/source changes, logical
server/voiceover/quality identifiers, permissions, snapshots, and periodic
position correction. A host sends immediate events for state changes and one
periodic correction approximately every ten seconds.

Raw video/audio bytes are never relayed. Clients resolve and stream content
directly. Provider credentials, cookies, OAuth tokens, local files, and raw
tokenized stream URLs are outside this protocol.

Optional v1 fields support clients with differently ordered sources.
`source.streamKey` identifies a normalized server title and voiceover within
an episode. It excludes quality, URLs and installation IDs. A host advertises
`sourceRevision` in snapshots. Guests report `buffering` for that revision on
`helloRequest`, including when controls are locked. Only the host tracks
these reports by transport sender ID and publishes `waiting` on
`positionSync` and `stateSnapshot`. A report grants no playback permissions.
Legacy clients can connect without reporting readiness.

Guests can include a fresh `playbackRequestId` (UUID) in each `play` or
`pause` request. The host echoes it in an immediate `positionSync` to all
guests. Until the latest request is acknowledged, an earlier update cannot
reverse the requesting guest’s tap. If no acknowledgement arrives within
three seconds, the guest requests a fresh snapshot. The field is optional.

## Errors

Stable error codes include `room_not_found`, `room_full`,
`authentication_failed`, `permission_denied`, `host_unavailable`,
`invalid_message`, `rate_limited`, and `protocol_mismatch`.

Servers must enforce message-size, event-rate, participant, role, room, token,
payload-shape, and protocol-version checks. Events must never cross room
boundaries.
