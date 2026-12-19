# MiruShin Web Push

**English** · [Русский](README.ru.md) · [日本語](README.ja.md)

Use your own Cloudflare Worker for episode alerts in [MiruShin Web](https://mirushin.emp0ry.com/app/). One deployment supports multiple browsers. Each has its own subscription and schedule. Previous shared subscriptions need to be set up again. Native reminders and calendar entries work independently.

## Connect

1. Open **Profile → AniList Settings → Web Push → Set up a new Worker → Deploy to Cloudflare**. MiruShin copies a new 64-character key. Keep the tab open and save the key in your password manager. Use a separate key for each service.
2. Sign in to your Cloudflare account. Choose a workers.dev subdomain and connect GitHub if prompted. Paste the copied key into **PAIRING_KEY** and deploy. If the field is missing, open the Worker’s **Settings → Variables and Secrets**, add **PAIRING_KEY** as a secret and deploy the change. Never enter a Cloudflare API token in MiruShin.
3. Copy your Worker address, such as `https://mirushin-web-push.your-name.workers.dev`. Paste it into MiruShin without a path and choose **Test and connect**.
4. Save **Airing Anime Notifications** in your AniList profile settings. Turn on **Episode alerts on this device** and allow notifications. On iOS or iPadOS, launch the installed Home Screen app. Reopen MiruShin periodically to refresh up to 64 upcoming episodes within 31 days.

If the deployment tab was blocked, use the button below after copying the key.

[![Deploy to Cloudflare](https://deploy.workers.cloudflare.com/button)](https://deploy.workers.cloudflare.com/?url=https://github.com/emp0ry/MiruShin/tree/main/airing-push)

## Other devices and removal

To transfer the connection, choose **Settings → Connections → MiruShin ID → Encrypted connections → Web Push**. Save an encrypted copy or enable automatic sync. On another browser, sign in, enter your recovery key and restore Web Push. Only the Worker address and pairing key transfer. Check the address before confirming. Enable episode alerts separately in each browser.

Use the same address and key on your other devices. You can import a private UTF-8 TXT file with five lines containing `MiruShin Web Push`, `Worker address`, the URL, `Pairing key` and your key, in that order. Test the connection and enable notifications separately on each device. To rotate the key, update the secret and choose **Change connection** on each device.

Turning alerts off keeps the pairing. **Disconnect** removes the local pairing and requests deletion of this device’s queue and signing key. To remove the entire service, delete your Web Push Worker in Cloudflare.

## Technical details

MiruShin signs requests with the pairing key. The Worker verifies them and proves it holds the same secret before receiving a subscription. A SQLite Durable Object generates VAPID keys per browser and schedules empty pushes. Titles, episode numbers and poster URLs stay in the browser. The browser may request artwork from AniList. See [Privacy](../PRIVACY_POLICY.md).

For a manual deployment, use a fresh key from MiruShin or `openssl rand -hex 32`. Paste it at the secret prompt. If you host the web app yourself, set `origin` in `index.mjs` to its HTTPS origin before deploying.

```sh
cd airing-push
npm ci
npx wrangler login
npm run deploy
npx wrangler secret put PAIRING_KEY
```

## Check a local copy with Node.js 22 or later

```sh
cd airing-push
npm ci
npm test
npx wrangler deploy --dry-run
```
