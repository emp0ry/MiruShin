# MiruShin ID operations

**English** · [Русский](mirushin-id-operations.ru.md) · [日本語](mirushin-id-operations.ja.md) · [Documentation](README.md)

MiruShin ID is an opt-in preview. A new installation starts with registration closed. For public signup, enable email confirmation and the Google provider in Supabase Auth, configure the native and Web return URLs, and verify the before-user-created hook and email challenge. Open the singleton registration gate and allow new users in Auth. Keep the admission limits and anonymous signup restrictions in place. Set the public build variables `MIRUSHIN_ID_REGISTRATION=true` and `MIRUSHIN_ID_GOOGLE=true` for supported clients. The server can suspend new registrations independently of installed clients. Builds without a configured MiruShin ID backend continue as guests and retain their tracker and Google Drive integrations.

## Search and library preferences

In Settings → Connections → MiruShin ID, enable **Sync settings**, then **Sync search and library** on each device. Existing cloud choices take priority on first sync. Missing settings are filled from this device. Select the same library profile to share its tab settings. Changes normally sync after 8 seconds, with at least 3 minutes between automatic settings writes. While active, the app also checks for updates every 3 minutes.

Apply `20261216154000_library_views.sql` once after the existing settings migrations. It separates `view_settings` from legacy settings in both RPC responses, preserving the existing revision, export and deletion logic. Test `supabase/tests/library_views.sql` on a disposable database.

## Development and self-hosting

1. Install the [Supabase CLI](https://supabase.com/docs/guides/local-development/cli/getting-started) and a supported Docker-compatible runtime. Run `supabase start` from the repository root. Run `supabase db reset --local` only against a disposable stack. For local email, use the inbox URL from `supabase status`.
2. For a disposable project, briefly allow test registration with `update mirushin_private.admission set registration_open = true where singleton;`. Let the signup hook reject additional accounts after 20 admissions that UTC day. Test the signup, confirmation and recovery codes against addresses you control.
3. For a local run, pass `MIRUSHIN_ID_ENVIRONMENT=development`, `MIRUSHIN_ID_URL` and `MIRUSHIN_ID_PUBLISHABLE_KEY` as Flutter `--dart-define` values. The app accepts a modern `sb_publishable_` key. Development mode is disabled in release builds. For a hosted project, use the `staging` or `production` profile and set both the HTTPS backend and an HTTPS `MIRUSHIN_ID_CAPTCHA_URL`. Forks can use their own Supabase or compatible GoTrue and PostgREST stack. The database code requires GoTrue's user and session tables.
4. Run `flutter analyze`, `flutter test`, the two Worker test suites, and `tool/security/scan-secrets.sh tree`. Apply `supabase/tests/mirushin_id.sql` with an administrative connection against a disposable stack. Use `tool/fixtures/mirushin_id_auth_fixture.sql` only in a blank standalone PostgreSQL test database without Supabase Auth. Add real API smoke checks using separate disposable accounts before activating enrollment.
5. Keep hosted testing separate from production. Remote development projects use their own public URLs and credentials. Do not place service role, SMTP, OAuth, Supabase management or database credentials in Flutter or Web configuration.

## Hosted setup

- Create a Free project with a region approved for the intended user base. Keep grants to new tables disabled and automatic RLS enabled. Expose only the `public` API schema. Use `supabase link` and `supabase db push` for a fresh project. If the migration was first run via the Dashboard SQL Editor, verify it before registering its version with `supabase migration repair 20261211070000 --status applied`. Apply future changes as new migrations.
- Bind the Before User Created hook to `pg-functions://postgres/mirushin_private/before_signup`. Keep anonymous sign-in and manual linking disabled. Enable confirmed email, refresh rotation, secure password change, and a 15-minute access-token lifetime. Configure a minimum password length of 12 with letters and numbers. The server checks a live session and verified email on every app RPC. Export and deletion also require a session created in the past five minutes.
- Set an HTTPS site URL and allow only in-use callback URLs. The experimental native Google implementation uses `mirushin://id-auth/callback` and the SDK's PKCE exchange. Use a Google OAuth client with Supabase's exact callback and dedicated client credentials. Use separate callbacks for staging and production. Verify account linking and platform behavior with the intended client before rollout. The Web redirect is the exact app origin plus `/app/id-callback.html` and a fresh attempt parameter. Keep the returned code in the originating PKCE flow. Apple stays disabled pending approved credentials, account and token lifecycle support, and platform review.
- Publish all configured HTML bodies using the [hosted template checklist](#hosted-template-checklist). Use verified custom SMTP or the Send Email Auth Hook before public launch, with a verified sender and monitored delivery. Supabase's built-in provider only sends to project team addresses and has a two-message hourly cap. Keep resend cooldown and email volume conservative.
- Configure a Cloudflare Turnstile widget on the approved challenge origin, keep its secret in Supabase Auth Attack Protection, and set the public site key on the challenge page. Supabase validates the response. Turnstile expires tokens after five minutes and checks for reuse. Reuse detection is eventually consistent across Cloudflare regions, so the database admission guard must remain active. Web preview stores its session in memory and accepts a result only from the expected window and HTTPS challenge origin with matching state. Set the challenge page's opener allowlist to the exact HTTPS Web app origin. Verify Web CAPTCHA, native CAPTCHA and native Google independently with disposable accounts. [Cloudflare token validation](https://developers.cloudflare.com/turnstile/get-started/server-side-validation/)
- Apply the provider rate limits directly in Supabase. A proxy or official client cannot substitute for these controls. The database hook uses an atomic 20-admission daily limit and a 2,500-admission deployment budget. It tracks counters without IP history. Supabase provides perimeter, email and auth endpoint limits. Review those counters and egress before changing any cap.
- Launch on disposable accounts first. Verify confirmation email, recovery, account linking, logout on other devices, export, deletion, concurrent writes, stale revisions and network interruption. Open the database admission switch and Auth signup only after the checklist passes.

## Hosted preview checks

The official challenge page is available at `https://mirushin.emp0ry.com/account-challenge.html`. It uses a Free managed widget scoped to the website hostname. Supabase validates the response on its Auth endpoints. Supply the page as `MIRUSHIN_ID_CAPTCHA_URL` in experimental builds. Keep the server secret in Supabase Attack Protection. Confirm that HTML, JavaScript and CSS are served with `Cache-Control: no-store`. The separate assets-only Cloudflare deployment owns exactly those paths. To roll it back, remove its three exact routes after putting the account preview into maintenance. The website origin and feeds are independent of this deployment.

The preview invitation migration allows up to eight operator-managed slots and keeps the default closed. A slot contains an email digest and an expiration, can be used once, and consumes a regular admission. In staging, insert the digest of a mailbox you control into a slot with a short expiry. The dashboard Auth switch must allow signups for that staging test. Leave the unrestricted admission flag false, and close the dashboard switch again when the test completes. Treat the digest as private operational data. Review the applicable service locations, consumer, privacy and age requirements and publish the terms before rollout.

## Hosted template checklist

The Web archive and desktop builds do not update the hosted Supabase email bodies. When a template changes, open **Authentication → Emails** in the intended project. Match each editor to its file in `supabase/templates/`. The subjects and local template paths live in `supabase/config.toml`.

| Hosted editor | HTML file | Verification field |
| --- | --- | --- |
| Confirm sign up | `confirmation.html` | `{{ .Token }}` |
| Reset password | `recovery.html` | `{{ .Token }}` |
| Reauthentication | `reauthentication.html` | `{{ .Token }}` |
| Change email address | `email-change.html` | `{{ .ConfirmationURL }}` |
| Invite user | `invite.html` | `{{ .ConfirmationURL }}` |
| Magic link or OTP | `magic-link.html` | `{{ .ConfirmationURL }}` |
| Password changed | `password-changed.html` | None |
| Email address changed | `email-changed.html` | None |

1. Run `flutter test test/account_templates_test.dart`. Check the code length and expiry against the hosted email settings.
2. Paste the HTML into **Source**. In **Preview**, check the MiruShin header, title, verification field and translations. Keep the notification switches unchanged when updating the design.
3. Save the content, wait for confirmation, then reopen the editor and verify the saved preview. A successful preview only checks the template. Record any authorized inbox delivery test separately.

## Email setup and capacity

Use the isolated sender domain `auth.mirushin.emp0ry.com` and the sender display name `MiruShin ID`. Configure Resend's sending-only records for that domain using its verified DNS form. Add only the provider-issued records for this subdomain. The verified Resend configuration uses a DKIM TXT record and two DNS-only sending CNAMEs. The dedicated DMARC TXT uses `p=reject`. Check SPF, DKIM and DMARC on live delivery. Disable open and click tracking. Leave inbound receiving disabled. The hosted preview uses `smtp.resend.com` on port 465 with implicit TLS and a sending-only API key restricted to the verified sender domain. Use `support@emp0ry.com` for public support, account recovery assistance, and Reply-To where supported. The address has an active mail route. Keep private provider sign-in identities out of public contact fields. Keep the verified public support identity on both OAuth brands.

Keep code-based confirmation and password recovery so automatic email link previews cannot redeem their one-time credentials. If a user reopens the app with a code, they can choose **I have a recovery code** in the recovery screen. The hosted email-change template uses Supabase's link for each address in the two-address flow. Verify both links before public enrollment. Password and address change notices are enabled. Inspect the email-provider log for quota use. Never include a code, link or recipient in test reports.

The hosted preview is set to 3 outbound emails per hour and a 300-second Auth cooldown per user. The nominal pace is 72 per day or 2,160 in 30 days, leaving headroom under the advertised Resend Free allowance of 100 per day and 3,000 per month. Supabase bucket behavior and double confirmation can change actual usage. The 20-admission daily cap consumes up to 20 first-confirmation messages. That leaves 52 messages at the nominal pace for resends, recovery and address changes if nothing else uses the provider account. With SMTP, these categories share one provider limit. Test category quotas and add a dispatch-time budget before promising capacity specifically reserved for recovery. Public signup requires the operator's explicit approval.

## Operating the project

Use the provider dashboards and account MFA. Manage database credentials outside the repository. The `tool/mirushin-id-admin.sh` CLI uses the standard PostgreSQL connection environment or protected service files. It can show aggregate counts and bytes, close registration, pause sync, revoke a specific user's sessions, and count or remove old unverified accounts. Use the signed-in provider admin interface to suspend or reinstate users. Confirm the account identity before administrative action and record the reason privately. The official service should monitor provider authentication errors, confirmation rates, rate limits, database space and egress without adding a telemetry database.

Review expired unverified accounts daily during rollout. Run explicit cleanup only after validating the seven-day expiration policy. Suspicious signup activity calls for disabling Supabase Auth signup and running `tool/mirushin-id-admin.sh close-registration`. The command closes the database gate and expires unredeemed preview slots in one transaction. The existing account service remains available when registration is closed. Pause settings writes at the database switch if necessary. In-app export, deletion, and cached local preferences stay usable according to the active session and network.

The original settings payload permits five scalar values and a 512-byte JSON ceiling. The separate portable v2 document holds up to 100 active positions with explicit activity order and up to 12 identity hints within 8 KiB. If the server advertises `public_addons`, individually approved public references (up to 24) can extend the overall ceiling to 12 KiB. With `portable_extensions=1` the v3 procedure accepts a bounded public URL grammar and optional 16-hex source hints for locally installed addons. It also accepts title, metadata, library and player options. Its outer limit is 16 KiB. Clients must check the advertised extension before writing. Older readers see numeric positions. Use forward repairs once extended fields are present. A v1-only client cannot safely write expanded data. Back up and check for expanded accounts before any downgrade. Its database and egress costs also include row versions, indexes, Auth sessions and tokens, headers, and provider operations. Record `pg_total_relation_size` for application and Auth tables, measure actual egress, and reserve headroom for bloat before increasing capacity. Supabase Free currently lists a 500 MB database, 50,000 monthly active users and 5 GB egress. The service's explicitly enforced admission budget is tighter. [Supabase pricing](https://supabase.com/pricing)

## Cloudflare and release safety

The existing tracker broker and Watch Party code remain independent of MiruShin ID. Review the version, routes, bindings and rollback point before deploying a Worker change. Local Worker verification uses the npm lockfiles and `vitest run`. Use supported provider configuration, preserve existing OAuth callbacks and room protocols, and monitor errors after deployment. The client-facing request proof in historical builds cannot serve as a secret in an open-source client. Provider controls own perimeter throttling.

Release workflows take `MIRUSHIN_ID_URL`, `MIRUSHIN_ID_PUBLISHABLE_KEY` and `MIRUSHIN_ID_CAPTCHA_URL` from repository variables. Set all three for a configured release. All three empty produce a guest-only release, while a partial or invalid tuple fails the build. The optional `MIRUSHIN_ID_GOOGLE` variable defaults to false and only applies on supported native and Web profiles. Keep service-role keys, administrative tokens and challenge secrets out of the build inputs.

For local release QA, supply the same variables in the process environment and run `dart run tool/write_mirushin_id_defines.dart` after `flutter pub get`. The tool writes the public values into the ignored `.dart_tool/mirushin-id-defines.json` file.
Stage a restricted Web tree outside the checkout after generating envied sources.

```sh
stage="$(mktemp -d)/web"
python3 tool/stage_store_addon_build.py "$stage" --profile official-web
cp lib/core/env/env.g.dart "$stage/lib/core/env/"
defines="$PWD/.dart_tool/mirushin-id-defines.json"
(
  cd "$stage" || exit 1
  flutter pub get &&
  flutter build web --release --no-pub --base-href=/app/ --csp --no-web-resources-cdn --pwa-strategy=none --dart-define=FLUTTER_WEB_CANVASKIT_FORCE_CPU_ONLY=true --dart-define=MIRUSHIN_DISTRIBUTION=official-web --dart-define-from-file="$defines" &&
  python3 tool/security/verify_web_release.py build/web
)
```

Flutter 3.41.6 uses the bootstrap option before the compiled fallback. Keep the fallback enabled for compatibility. Safari on desktop, iOS and iPadOS uses accelerated CanvasKit after a successful WebGL 2 pixel readback. WebKit without usable WebGL 2 retains software rendering and bounded static artwork copies. Other browsers use the normal CanvasKit path. Verify the Board, login and challenge in a clean browser context when changing the engine or bootstrap. Run `node --test tool/tests/*.mjs` for startup and callback coverage.

Serve the response headers from `web/_headers` directly or configure equivalent headers on the hosting server. Confirm clickjacking protection with an actual HTTP response. The CSP allows outbound requests to user-selected addon hosts. Web restores the MiruShin ID session from a separate IndexedDB database scoped to the project. Each write uses AES-GCM with a fresh non-extractable CryptoKey. The Google provider tokens and password are excluded. If storage is unavailable, the UI reports the failure and the current session remains in memory. Sign out to delete the saved session. Same-origin code can use the browser key, so keep addon execution isolated and review changes to scripts on this origin.

Do not merge experimental changes or change signing, updates, marketplace distribution or the public release channel during the preview. The release workflow scans packaged assets, and the Web workflow scans generated files. Run a redacted history scan separately from a checkout with all authorized refs. Privately escalate any historical match to its provider and maintainers for revocation or rotation. Never rewrite history as an automatic response.

## Legal and store review

Determine the operator's contact, supported territories, retention periods, cross-border transfer basis, processors and applicable user rights before enrollment. The [Armenian personal-data law](https://www.arlis.am/Annexes/4/Law_Personal_data_protection_EN.pdf) and [EU GDPR](https://eur-lex.europa.eu/eli/reg/2016/679/oj/eng) are starting points. Self-declaration does not establish independently verified age. Keep affected content restricted until the intended distribution and legal requirements are established.

Apple reviews social sign-in equivalence, account deletion from the app, third-party content and software, and downloads. Google Play requires a usable external deletion resource for apps that support account creation, along with the in-app deletion path and disclosures in Data safety. Microsoft Store evaluates sexual content, ratings, user-generated content and the submitted product's full capabilities. An unpublished deletion information page is prepared in the website source. Turn it into a working external request path before store submission. Review addon behavior, policies and licensing for each distribution build. [Apple App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) · [Google Play account deletion](https://support.google.com/googleplay/android-developer/answer/13327111) · [Google Play content policy](https://support.google.com/googleplay/android-developer/answer/9878810) · [Microsoft Store policies](https://learn.microsoft.com/en-us/windows/apps/publish/store-policies)
