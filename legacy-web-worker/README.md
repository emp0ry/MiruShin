# Legacy Web on your own Cloudflare Worker

**English** · [Русский](README.ru.md) · [日本語](README.ja.md) · [Documentation](../docs/README.md)

[Legacy JS readers](../docs/addon-engine/legacy-js.md) · `READER_RULES`

[Open MiruShin Web → Addons](https://mirushin.emp0ry.com/app/#/addons), choose **⋯ → Legacy Web → Set up a new Worker → Deploy to Cloudflare**. This generates and copies a random key and opens Cloudflare setup. Keep the MiruShin tab open.

## First connection

1. Sign in to your Cloudflare account. Connect your GitHub account for your own project copy if prompted. First-time Workers users may need to choose a workers.dev subdomain.
2. Paste the 64-character key into **PAIRING_KEY**. If clipboard access is blocked, return to MiruShin and use the copy icon next to the key. Never give MiruShin your Cloudflare API token.
3. Keep **ALLOWED_HOSTS** set to `raw.githubusercontent.com` for the demo. For real modules, list the exact public hostnames for the JSON, script and APIs you trust, separated by commas. Example `raw.githubusercontent.com,api.example.org`. Omit schemes, paths, ports and wildcards.
4. Confirm **Deploy**. If a field was missing, open **Workers & Pages → your Worker → Settings → Variables and Secrets**. Save `PAIRING_KEY` as a **Secret** and `ALLOWED_HOSTS` as **Text**. Deploy the changes.
5. Copy the address, such as `https://mirushin-legacy-web.your-name.workers.dev`. Paste it into **Worker address** in MiruShin and press **Test and connect**. You should see your allowed domains. Use the origin only, without a path, credentials or query.

If the setup tab was blocked, use this button after generating the key in MiruShin.

[![Deploy to Cloudflare](https://deploy.workers.cloudflare.com/button)](https://deploy.workers.cloudflare.com/?url=https://github.com/emp0ry/MiruShin/tree/main/legacy-web-worker)

## Test the installation

Choose **Add Addon** and paste this public manifest. Press **Preview**.

```text
https://raw.githubusercontent.com/emp0ry/MiruShin/main/legacy-web-worker/example/demo.json
```

Seeing **Legacy Web Demo** confirms the Worker fetched both the manifest and script. You can cancel or press **Add**, review the warning and confirm. The demo provides no search results or video.

## Install your own module

- **Link** — paste the direct HTTPS JSON link or a GitHub file link. Select **Use Legacy JS format** if the file is named `manifest.json` and would otherwise be detected as Stremio.
- **Clipboard**. Copy one UTF-8 `.json` file and one UTF-8 `.js` file together. Press ⌘V or Ctrl+V in **Add Addon**. If your browser only pastes text, paste the HTTPS link to the manifest instead.

## Allow a domain requested by an addon

1. After a failed request, open **Addons → Legacy Web → Domains requested by addons** in the same tab. The list shows up to 16 unapproved hostnames, even if another stream worked. It clears on reload. A request is not a recommendation to trust a site.
2. Check the domain against the addon author's documentation. Copy only the hosts you need. Any enabled addon can request documents from a host you allow.
3. In Cloudflare open **Workers & Pages → your Worker → Settings → Variables and Secrets**. Edit the **Text** variable `ALLOWED_HOSTS`. Append the exact hostname after a comma, keeping the existing entries. For example, `api.example.org,player.example.org` represents two separate hosts. Omit schemes, paths, ports, wildcards and tokens.
4. Deploy the change. In **Legacy Web**, press **Test connection**, check the allowed list and retry. Keep the same pairing key. For Git deployments, keep the host list in your own `wrangler.jsonc` too. Never commit the key. Keep the Worker name you already use in that file too. A different name creates a second Worker with a new address.

For POST requests, see **Catalog POST** below. The addon author must identify the exact read-only endpoint and supported form type. MiruShin never adds permissions automatically. An HTTP 403 from the source can still occur on an allowed domain.

## Privacy and compatibility

The module runs in a fresh QuickJS environment inside a browser worker. Legacy JS document requests travel from **your browser → your Worker → allowed website**. There is no fallback through a MiruShin relay. The app itself loads from MiruShin. Account and catalog features use their normal connections.

Your Worker can see requested URLs and search terms. A module can share title data with allowed domains. Only install trusted modules and use public URLs free of credentials. Your Cloudflare account owns the usage and any charges. The browser stores the key locally, outside MiruShin backups. Requests use short-lived HMAC signatures. The Worker has no database and disables application logs by default.

Public UTF-8 documents over HTTPS GET are supported, up to 8 MiB per response and 12 requests per operation, or 40 requests for an episode or chapter list. Responses to POST requests and pages opened in Browser Run stay limited to 2 MiB. Native modules that require cookies, custom headers, interactive challenges, redirects or browser DOM access need changes. Use final URLs. Video travels directly from the source and must satisfy the browser player’s format and CORS requirements. A successful preview verifies document access only.

If a service refuses the Worker lookup and the addon returns no alternatives, **Allow in this tab** lets the displayed addon request video links from that host directly. The service sees your IP address. The browser only reads public JSON through HTTPS GET with normal CORS checks. It sends no pairing key, cookies, referrer or addon headers. POST requests stay on the Worker. By default, permission ends when you reload the tab. Choose **Cancel** to decline.

Choose **Always allow in all tabs** to remember this addon and domain in this browser, even after a reload. Revoke it in **Addons → Legacy Web → Direct playback permissions**. The saved permission includes the addon ID, a fingerprint of its code and settings, and the domain. It stays out of MiruShin ID sync. A change to the addon code requires new consent.

MiruShin tries the alternatives supplied by the addon. For up to 30 minutes, this tab can match a stream to an original media address from that addon's episode list. If no stream works, press **Retry** or **Find Sources** to choose another source inside MiruShin.

**Connection failed** — check the address, matching secret, device clock and at least one valid allowed domain. The root URL is intentionally unavailable. Use the in-app connection test.

**Disconnect or rotate** — **Disconnect** clears the browser connection and retains installed modules. On another browser, use **Import pairing file**, enter the address and key manually or restore **Legacy Web** from **MiruShin ID → Encrypted connections**. Import fills the fields for review. **Test and connect** verifies the Worker before saving. If the key is lost, generate a new one in the app, close the deployment tab, change the existing Worker secret and reconnect each browser. Delete the Worker in Cloudflare to remove the deployment.

## Developer checks

From this directory with Node.js 22 or later, run `npm ci`, `npm test` and `npx wrangler deploy --dry-run`. The Worker has no external runtime dependencies. For local development, copy `.dev.vars.example` to `.dev.vars`, use a disposable random key and run `npm run dev`. The production Web client accepts only HTTPS workers.dev deployments. [Cloudflare deployment guide](https://developers.cloudflare.com/workers/platform/deploy-buttons/)

## Troubleshooting search

Up to six modules run at once. Further requests wait in a queue. The 30-second timeout starts when the module starts running. If the queue fills up, wait for the current search to finish before retrying.

## Catalog POST

POST is opt-in for each endpoint. Update your Worker before updating its settings. In Cloudflare, add the domain to `ALLOWED_HOSTS` and set the text variable `POST_RULES` to a JSON object. Deploy, then choose **Test connection**. For example, a form accepting only a search term named `name` uses this setting.

```json
{"https://api.example.org/v1/search":"name"}
```

The entire URL must match, including the path and query string. Select `search` for the form fields `story`, `do=search`, `subaction=search`, `playlist` for a numeric `id`, or `series` for catalog episode and stream lookups. GraphQL endpoints take an object mapping `search` and/or `releaseAllSafe` to the lowercase SHA-256 hashes of explicitly reviewed query documents (trimmed UTF-8 with LF line endings). Only the expected variables are accepted. Never allow account or write operations. Removing the variable disables POST. The Worker limits bodies to 4096 characters and the signed envelope to 8192 bytes. Include these settings in your private deployment configuration if you redeploy from Git.

For an episode lookup that submits a signed player form, assign `signedPlayer` to its exact HTTPS URL in `POST_RULES`. Only enable it for a trusted read-only endpoint. The Worker checks the field list, host and signature format. The source verifies the signatures. A stream lookup can submit up to 12 of these forms to the same confirmed endpoint in addition to the 12 regular requests. The 30-second playback lookup timeout still applies.

## Encrypted connections (optional)

In Settings → Connections → MiruShin ID, open Encrypted connections. Save your recovery key outside the app, select the groups you want and confirm Save encrypted copy. To restore, sign in to the same MiruShin ID, enter the key and choose Restore selected. Manual transfers affect only the selected groups. **Select all** includes both Legacy Web and Watch with Friends in the browser. The two Workers use separate pairing keys and can share one recovery key.

For automatic updates, choose the groups on each trusted device and enable **Sync connections automatically**. Enter your recovery key once per device or browser profile. The first sync restores existing cloud groups and uploads missing ones. While MiruShin is open, it checks for changes after edits, on resume and every two minutes. If both copies changed, choose which one to save or restore.

Automatic sync is off by default. Enabling it saves the key in device secure storage or in an encrypted browser record. Scripts running on this site can use browser storage, so avoid shared browsers. Turning it off or signing out of MiruShin ID removes the saved key on this device. Keep a separate copy in your password manager. A new sign-in or clearing site data requires the key again.

The app encrypts the copy on your device with AES-256-GCM. Supabase stores the encrypted copy and its revision under your account. The recovery key is never sent to MiruShin ID or included in account exports. Anyone with access to the account and key can restore the copy. A lost key cannot be recovered. Delete cloud copy or delete your account to remove the live copy. This does not revoke sessions on other devices.

## Optional browser fallback for HTTP 520

For a trusted public catalog, add `"browser": {"binding":"BROWSER"}` at the top level of your private Wrangler configuration. Include the exact host in `ALLOWED_HOSTS`. Set the text variable `BROWSER_RULES` to a JSON object like this one, replacing the example paths and selectors with the catalog's own values.

```json
{"catalog.example.org":{"searchPath":"/search/","titlePrefixes":["/titles/"],"readySelector":"#player,.episode","formPath":"/lookup/"}}
```

For episode forms, also set `"https://catalog.example.org/lookup/":"series"` in `POST_RULES`. Keep your configuration outside Git. Deploy the Worker and test the connection.

Only matching requests that return HTTP 520 use [Cloudflare Browser Run](https://developers.cloudflare.com/browser-run/limits/). Its temporary browser opens the public page without your browser cookies. Each lookup uses quota and may take several seconds. The tab can reuse the last rendered title for 90 seconds. A single rendered lookup per form may limit available audio tracks. Remove `BROWSER_RULES` to turn this off.

For HTTP MP4 links that match the paired catalog playlist exactly, MiruShin Web tries HTTPS only. If playback fails to start, it can try a lower resolution on the same origin. The Worker does not relay the video.
