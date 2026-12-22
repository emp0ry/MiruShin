# Phase 4 maintainer validation

**English** · [Русский](phase-4.ru.md) · [日本語](phase-4.ja.md) · [Documentation](../README.md)

The upgrade baseline is MiruShin v3.0.10 (build 123, `9695e23`). Use
backed-up profiles and disposable test accounts. The
[public release](https://github.com/emp0ry/MiruShin/releases/tag/v3.0.10)
supplies the baseline binaries. Phase 4 retains the existing protocol and
storage formats. [Reference addons](examples/README.md) provide synthetic
video, comics and independent timing. [Protocol v1](protocol-v1.md), the
[schemas](schemas/), and the [Legacy JS migration guide](legacy-js-migration.md) cover
deployment, local-network permission, validation and the conversion prompt.

## Upgrade a copied profile

1. In v3.0.10, install two fixture Legacy JS addons. Set their priority and enabled
   state, pick a source, and add an anime and manga entry. Set a favorite,
   watch part of an episode, record chapter progress, and download a fixture
   episode. Choose a non-default theme, playback speed and OP/ED settings.
   Export the Legacy addons as a separate backup.
2. Quit MiruShin. Copy its application support data, preferences and downloads
   to an isolated profile or disposable OS user. Keep a pristine snapshot.
   On macOS, use the bundle-specific Application Support directory inside the
   active home or sandbox container. Test credentials belong in the disposable
   user's Keychain. A review build uses its own app identity and secure storage.
3. Start the candidate on a working copy. Compare installed addons, priority,
   selected sources, favorites, history, both progress values, Continue
   Watching/Reading, offline files, and settings. Review the Legacy warning
   to authorize execution. Restart with consent granted, turn the engine off,
   and verify that installed entries and downloads still appear. Managed
   Legacy paths resolve inside the copy. If the registry is unreadable,
   close MiruShin and restore the registry and the corresponding addon files
   from one consistent backup.
4. Repeat with a clean profile. End the app during a fixture download and
   check the requeued item after restart. Repeat with a deliberately paused
   transfer. Turn off the source server and reopen a saved video or chapter.
   Compare the pristine snapshot afterward.
5. In a disposable OS user, compare Keychain prompts, retained login, sign-out
   and relaunch under the maintainer's usual production signing identity.
   The repository tests cover macOS Keychain routing and repeated denial.

## Verify identity, playback and tracker delivery

- From Watch, open **Browse network sources**. Try an exact library title,
  a related anime entry, a TV special with an explicit season-zero coordinate,
  and conflicting provider IDs. Related anime use their own IDs and numbering.
  Ambiguous matches leave addon catalog and manual video ID lookup available.
  Use a known addon ID when a provider uses a different absolute numbering
  scheme or when a special has no verified episode crosswalk.
- Use [Phase 3 fixture setup](phase-3.md) for guarded MP4, finished HLS,
  indexed companion torrents, subtitles and online/offline manga. Change
  sources and audio/subtitle tracks. Verify that release timing follows the
  selected stream, test manual and automatic skip, and restore a saved video
  position after restart.
- Rotate a queued MP4 URL. For cross-URL recovery, serve the same origin,
  exact `behaviorHints.videoHash` (16 hex digits), byte size and release ID.
  Both URLs must identify the same file. The queue refetches metadata,
  requires a unique match, and still requires the strong byte validator to
  resume a partial file. Duplicate fingerprints and withdrawn permission
  should fail the retry. Old records can retry their original selection.
  Content without these file hints can require reselection. Serve signed
  resources with `Cache-Control: no-store`.
- Sign into one dedicated AniList, MyAnimeList or Shikimori account at a time.
  Start with an active anime and manga entry and record its progress/status.
  Play a verified anime episode to completion with automatic progress on,
  then repeat with it off. For manga, render the last page of the next
  verified chapter and select **Mark chapter read**. Confirm that the exact
  provider entry changed once and its other fields stayed intact.
- Block the tracker network while the fixture app runs. Finish another mapped
  unit and check local progress and the pending queue. Restore connectivity,
  simulate a provider failure followed by a working request, and confirm
  delivery without duplicate advancement. Repeat on each provider and then
  with all providers connected. Compare history and completion with the
  existing Legacy route. Automatic manga completion and edition-specific
  reading history still require independent validation.

## Verify the shipping targets

Use [the Phase 3 platform commands](phase-3.md) and
[`verify.yml`](../../.github/workflows/verify.yml) for Flutter and schema tests.
Run the redirected-host Legacy JS test on Windows with WebView2. Test authorized
LAN traffic from a real device and remote HTTPS from outside the local test
network. Check keyboard focus on desktop and D-pad focus on Android TV.
Compare CORS, localhost consent and MP4 in Firefox, Chromium and a disposable
automation-enabled Safari profile.

The iOS device and simulator packages are separate. Test standard sideloading,
AltStore, SideStore, TrollStore, Jailbreak and LiveContainer on their supported
devices using the maintainer's signing route. Use the corresponding production
bundle identifier and signing configuration for the dedicated upgrade check.
