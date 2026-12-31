# macOS player fullscreen

**English** · [Русский](macos-fullscreen.ru.md) · [日本語](macos-fullscreen.ja.md) · [Documentation](README.md)

**Settings → Player → Use the entire display in fullscreen** is an opt-in macOS
setting. The same switch is available in the player's Settings sheet. It is off
by default and persists with the other player preferences.

When enabled, the player uses a borderless window on the **current desktop**,
covering the entire display including the regions beside the camera housing.
The standard mode still uses macOS's fullscreen Space. Switching the preference
while watching converts between these modes without reopening the stream.

The window and both fullscreen modes share the same video zoom. Normal shows
the entire frame. Zoom fills the viewport and crops the edges as needed.
Use the player button, pinch gesture or Z key to change the saved choice.
Controls use the display's safe-area insets while the video retains the whole
viewport. The camera housing itself remains physically obscured.

Implementation uses public AppKit APIs, `NSScreen.frame`, `safeAreaInsets`,
borderless `NSWindow` geometry and app presentation options. It does not modify
SIP or other processes. A session identifier prevents cleanup from a previous
episode from changing the next player's mode. Window style, position, autosave
name and presentation options are restored on exit or termination. A removed or
rescaled display restores the window into an available visible frame.

Native PiP handoff restores the regular desktop first. Returning to the player
restores fullscreen and the fit/fill choice; the existing PiP progress handoff
continues to restore playback position.

## Validation

Flutter regression tests cover the persisted setting, macOS-only visibility,
live mode changes, safe-area layout without reducing the video viewport,
fit/fill, Escape, PiP position/zoom restoration and desktop continuation.

To check the AppKit controller on a Mac with a WindowServer session:

```sh
swiftc macos/Runner/PlayerFullscreenController.swift \
  test/native/macos_fullscreen_smoke.swift -o /tmp/mirushin-fullscreen-check
/tmp/mirushin-fullscreen-check
```

The test sends F through AppKit and verifies keyboard focus, including a
second press during a simulated Space transition. A second window checks that
the background player releases the Dock and menu bar and leaves focus alone.
It also checks stale autosave data, session cleanup, failed transitions and
frame restoration after a simulated display disconnection.

A separate Flutter/AppKit profile probe was run on a camera-equipped display
with **SIP enabled**. The full-display viewport measured `1710×1107` logical
pixels; standard fullscreen measured `1710×1073`. Switching both ways, rapid
toggles and session cleanup restored the original `800×600` viewport. No second
video decoder is introduced by the fullscreen mode.
