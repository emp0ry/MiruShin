# Watch with Friends: local-first source resolution

**English** · [Русский](watch_party_local_first.ru.md) · [日本語](watch_party_local_first.ja.md) · [Documentation](README.md)

The host selects the title, addon and episode. Guests follow the host’s stream
by default. In **Streams**, choose **Only for me** to remember a voiceover
on this device for future episodes of the same title and addon. **Follow host**
clears that choice. **For everyone** requests a room change when the host
allows it. Each device selects its own quality.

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
