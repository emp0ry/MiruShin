# MiruShin Watch with Friends relay

**English** · [Русский](README.ru.md) · [日本語](README.ja.md) · [Documentation](../docs/README.md)

[![Deploy to Cloudflare](https://deploy.workers.cloudflare.com/button)](https://deploy.workers.cloudflare.com/?url=https://github.com/emp0ry/MiruShin/tree/main/watch-party-relay)

This is the official reference implementation of MiruShin's optional,
self-hosted Watch with Friends relay protocol. It uses a Cloudflare Worker,
one Durable Object per room, WebSockets, and the WebSocket Hibernation API.
One host socket can serve many guests because the Durable Object performs the
fan-out.

> Self-hosted/custom relay servers are operated by third parties. MiruShin
> does not control custom relay servers and cannot guarantee their
> availability, privacy, or security.

## What it does

- Routes playback, episode, logical server/quality, permission, participant,
  and periodic drift-correction events.
- Supports one host and up to 49 guests by default. The limit is configurable.
- Keeps the host authoritative. Guest actions go to the host only after relay
  permission checks; the host publishes the resulting authoritative event.
- Keeps a short-lived authoritative snapshot so a joining guest can sync
  immediately, and gives the host 60 seconds to reconnect by default.
- Supports multiple isolated rooms in one deployment.
- Closes sockets that do not authenticate within 15 seconds.

## What it does not do

- It never proxies, downloads, or serves video or audio.
- It does not resolve streaming-provider URLs.
- It does not receive AniList tokens, OAuth credentials, provider cookies,
  provider login credentials, local files, or MiruShin authentication secrets.
- It is not a MiruShin-operated public service and has no built-in MiruShin
  fallback URL.

The operator can observe room identifiers, participant connections, logical
media/source selections, playback events, permissions, and timestamps. Do not
add raw stream URLs or credentials to protocol extensions.

## Requirements

1. A Cloudflare account with Workers and Durable Objects available.
2. Node.js 20 or newer and npm, unless using the deploy button.

## Deploy

### One click

Use the **Deploy to Cloudflare** button above, authorize Cloudflare, and follow
the deployment prompts. Copy the resulting `https://...workers.dev` URL.

### Wrangler

```sh
cd watch-party-relay
npm install
npx wrangler login
npm test
npm run deploy
```

Generate a new key with `openssl rand -hex 32`. Save it in your password manager. Set **PAIRING_KEY** as a secret on this Worker in Cloudflare or run `npx wrangler secret put PAIRING_KEY` inside this directory and paste it at the prompt. Use a separate key for Legacy Web. Without this secret the relay refuses to create rooms. The Worker creates its room storage automatically.

## Configure MiruShin

1. Open **Settings → Playback → Watch with Friends**.
2. Set **Connection Mode** to **Self-hosted Relay**.
3. Enter the HTTPS address and pairing key or choose **Import pairing file**. Check the address before selecting **Test and connect**. MiruShin verifies the Worker, pairing proof and WebSocket before saving. Guests only need the invitation.
4. **Test connection** reuses the saved key. **Change connection** lets you replace it. Switching to **Default** keeps the pairing. **Disconnect** removes it from this device.
5. To transfer the pairing, open **MiruShin ID → Encrypted connections** and select **Watch with Friends** or **Select all**. Save the recovery key outside MiruShin. Never share the pairing file or either key with guests.

The default P2P Watch with Friends connection remains selected for existing
installs. MiruShin never automatically falls back to a public relay.

## Invites

Relay invites are ordinary HTTPS links on the configured relay, including any
configured base path:

```text
https://relay.example/base/join?room=ROOM_ID&token=GUEST_JOIN_TOKEN
```

They contain only the room ID and guest join token, never the host token,
transport name, or a second relay URL. `GET /join` serves a self-contained,
non-cacheable page whose **Open in MiruShin** button passes that exact HTTPS
invite to the app through `mirushin://watch-party/join?invite=...`. The page
loads no third-party resources. A guest does not have to configure the relay
manually. Before connecting to an untrusted origin, MiruShin shows the exact
origin and a third-party relay warning. Optional trust is scoped to that exact
scheme, host, and port.

Choosing **Open on the web** passes the guest invite to MiruShin Web in the URL fragment. Review the relay address before joining.

Treat an invite as a bearer secret for that ephemeral room. Send it only to the
people you want in the party.

## Configuration

Edit `vars` in `wrangler.jsonc` before deploying:

| Variable | Default | Meaning |
| --- | ---: | --- |
| `MAX_PARTICIPANTS_PER_ROOM` | 50 | Host plus all guests |
| `MAX_MESSAGE_BYTES` | 65536 | Maximum UTF-8 WebSocket message size |
| `MAX_MESSAGES_PER_MINUTE` | 180 | Per-connection event limit |
| `ROOM_IDLE_TIMEOUT_SECONDS` | 21600 | Inactive-room lifetime (6 hours) |
| `HOST_RECONNECT_TIMEOUT_SECONDS` | 60 | Host reconnect grace period |

Values are bounded in code to prevent accidental unsafe configurations.

## Protocol compatibility

This implementation speaks `mirushin-watch-party` protocol version `1`.

- `GET /health` reports identity and protocol version.
- `GET /capabilities` reports non-sensitive capabilities.
- `GET /probe` verifies a WebSocket upgrade.
- `GET /join?room=...&token=...` serves the secure invite landing page.
- `POST /rooms` creates an ephemeral room and returns `roomId`, `hostToken`,
  and `joinToken`.
- `GET /rooms/{roomId}/connect` upgrades to the room WebSocket. Authentication
  is the first WebSocket message, so tokens are not put in URLs or normal
  access logs.

See [PROTOCOL.md](PROTOCOL.md) for the transport-neutral wire format.

## Updating

```sh
git pull
cd watch-party-relay
npm install
npm test
npm run deploy
```

Run the MiruShin **Test Connection** action after an update. The app refuses an
unsupported protocol version instead of attempting an unsafe partial session.

## Troubleshooting

- **Relay unreachable:** confirm the Worker URL and `/health` in a browser,
  then check `npx wrangler tail`.
- **Not a MiruShin relay:** confirm the URL points to this Worker, not a site or
  dashboard URL.
- **Unsupported protocol:** update either MiruShin or this relay so both use the
  same protocol version.
- **WebSocket unavailable:** check that a reverse proxy/CDN in front of a
  non-Cloudflare implementation allows WebSocket upgrades.
- **Room full:** raise `MAX_PARTICIPANTS_PER_ROOM` and redeploy if the account's
  limits can support it.
- **Host disconnected:** reconnect within `HOST_RECONNECT_TIMEOUT_SECONDS` or
  create a new room. Version 1 intentionally has no host migration.
