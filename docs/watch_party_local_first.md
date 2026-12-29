# Watch with Friends: local-first source resolution

**English** · [Русский](watch_party_local_first.ru.md) · [日本語](watch_party_local_first.ja.md) · [Documentation](README.md)

The host selects the title, addon and episode. In **Streams**, the host can
choose **Only for me** to change the server or voiceover for the current
episode on this device. **For everyone** changes the default for the room,
including guests who join later. Guests can request this change with permission.

For guests, **Only for me** remembers the voiceover for future episodes of
the same title and addon. **Follow host** clears that choice. Each device
selects its own quality.

When the host or a guest with permission pauses, guests align to the host’s
position. Playback stays at the chosen speed. If the players drift apart
for a sustained period, guests seek to the host’s position.

After 1.5 seconds of buffering, the room waits until all affected participants
are ready or leave. The host can choose **Continue without waiting** to skip
the current wait. A manual pause stays in effect.

| Host playback | Matching guest download | Guest addon | Guest result |
| --- | --- | --- | --- |
| Online or offline | Complete file exists | Any | Matching local file |
| Online or offline | Missing or unreadable | Installed | Same stream online |
| Online or offline | Missing or unreadable | Missing | Stay connected and show retryable module error |

Each device resolves its own media. Stream URLs, credentials, file paths and
request headers stay local. Updated clients match the server title and
voiceover across reordered lists, including during Retry. An unavailable
choice requires an explicit selection. A legacy download without matching
metadata is eligible only when the host did not supply a stream key.
