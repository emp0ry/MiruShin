// Run from the repository root on a Mac with a WindowServer session:
// swiftc macos/Runner/PlayerFullscreenController.swift \
//   test/native/macos_fullscreen_smoke.swift -o /tmp/mirushin-fullscreen-check
// /tmp/mirushin-fullscreen-check
import Cocoa

private final class TestWindow: NSWindow {
  weak var fullscreen: PlayerFullscreenController?
  var animatingSpace = false
  override func sendEvent(_ event: NSEvent) {
    if animatingSpace && (event.type == .keyDown || event.type == .keyUp) { return }
    super.sendEvent(event)
  }
  override var canBecomeKey: Bool { fullscreen?.isEdgeToEdge == true || super.canBecomeKey }
  override var canBecomeMain: Bool { fullscreen?.isEdgeToEdge == true || super.canBecomeMain }
  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
    if fullscreen?.isEdgeToEdge == true { return frameRect }
    return super.constrainFrameRect(frameRect, to: screen)
  }
}

private final class KeyboardView: NSView {
  var onToggle: (() -> Void)?
  var receivedKeys = 0
  var releasedKeys = 0
  override func keyUp(with event: NSEvent) { releasedKeys += 1 }
  override var acceptsFirstResponder: Bool { true }
  override func keyDown(with event: NSEvent) {
    receivedKeys += 1
    if event.keyCode == 3 { onToggle?() }
  }
}

@main
struct FullscreenSmoke {
  static func main() {
    let app = NSApplication.shared
    // Match the player. An accessory process can launch without key focus.
    app.setActivationPolicy(.regular)
    app.finishLaunching()
    guard let screen = NSScreen.main else { fatalError("A screen is required") }
    let window = TestWindow(
      contentRect: NSRect(x: screen.visibleFrame.minX + 50,
                          y: screen.visibleFrame.minY + 60, width: 640, height: 360),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false
    )
    window.isReleasedWhenClosed = false
    window.title = "MiruShin fullscreen check"
    let keyboard = KeyboardView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
    window.contentView = keyboard
    let autosave = NSWindow.FrameAutosaveName("MiruShin.FullscreenCheck.\(UUID().uuidString)")
    _ = window.setFrameAutosaveName(autosave)
    window.makeKeyAndOrderFront(nil)
    let originalFrame = window.frame
    let originalStyle = window.styleMask
    let originalPresentation = app.presentationOptions
    var nativeCalls = 0
    var trackingRefreshes = 0
    var published: [PlayerFullscreenController.Mode] = []
    var results: [PlayerFullscreenController.State] = []
    let fullscreen = PlayerFullscreenController(
      window: window, toggleNative: { nativeCalls += 1 },
      refreshMouseTracking: { trackingRefreshes += 1 },
      onChange: { published.append($0.mode) }
    )
    window.fullscreen = fullscreen
    func success(_ value: Result<PlayerFullscreenController.State, PlayerFullscreenController.Failure>) {
      switch value {
      case .success(let state): results.append(state)
      case .failure(let failure): fatalError("Unexpected transition failure: \(failure)")
      }
    }
    func pumpEvents() {
      let deadline = Date(timeIntervalSinceNow: 0.15)
      while Date() < deadline {
        if let event = app.nextEvent(matching: .any, until: deadline,
                                     inMode: .default, dequeue: true) {
          app.sendEvent(event)
        }
      }
    }
    func pressF(_ key: String = "f") {
      for type in [NSEvent.EventType.keyDown, .keyUp] {
        let event = NSEvent.keyEvent(
          with: type, location: .zero, modifierFlags: [], timestamp: 0,
          windowNumber: window.windowNumber, context: nil,
          characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 3
        )!
        app.sendEvent(event)
      }
      pumpEvents()
    }
    func requireKeyboardFocus(_ stage: String) {
      guard app.isActive, window.isKeyWindow, window.isMainWindow,
            window.firstResponder === keyboard else {
        fputs("FAIL: Keyboard focus lost \(stage)\n", stderr)
        exit(1)
      }
    }
    app.activate(ignoringOtherApps: true)
    window.makeFirstResponder(keyboard)
    pumpEvents()
    requireKeyboardFocus("before fullscreen")
    keyboard.onToggle = { fullscreen.request(!fullscreen.pendingFullscreen, completion: success) }
    defer {
      fullscreen.close()
      window.orderOut(nil)
      NSWindow.removeFrame(usingName: autosave)
    }

    fullscreen.configure(session: "first", enabled: true, completion: success)
    // Route actual key events through NSApplication, without mouse clicks or
    // calling the view directly. A style change must not replace its responder.
    for cycle in 0..<3 {
      pressF()
      precondition(fullscreen.mode == .edgeToEdge)
      requireKeyboardFocus("after F enters fullscreen")
      precondition(trackingRefreshes == cycle * 2 + 1)
      pressF()
      precondition(fullscreen.mode == .windowed)
      requireKeyboardFocus("after F exits fullscreen")
      precondition(trackingRefreshes == cycle * 2 + 2)
    }
    precondition(keyboard.receivedKeys == 6)
    pressF()
    requireKeyboardFocus("after repeated F toggles")
    precondition(fullscreen.mode == .edgeToEdge && nativeCalls == 0)
    precondition(window.frame == screen.frame, "Fullscreen must include the camera row")
    precondition(window.contentView?.bounds.size == screen.frame.size,
                 "The content view must use the entire display")
    precondition(window.frameAutosaveName.isEmpty)
    precondition(window.level == .normal, "The player must not cover other apps/Spaces")
    fullscreen.updateScreen(preferred: screen)

    // Reattaching the autosave name can read a frame older than the user's
    // last move. The entry snapshot has priority over that persisted value.
    let previous = NSWindow(
      contentRect: NSRect(x: 120, y: 130, width: 480, height: 300),
      styleMask: originalStyle, backing: .buffered, defer: false
    )
    previous.saveFrame(usingName: autosave)
    pressF()
    precondition(window.frame == originalFrame, "A stale autosave moved the player")
    pressF()
    requireKeyboardFocus("after restoring over stale autosave")

    // Presentation options are app-wide, but only the active player owns them.
    let other = NSWindow(
      contentRect: NSRect(x: 100, y: 100, width: 320, height: 240),
      styleMask: [.titled], backing: .buffered, defer: false
    )
    other.isReleasedWhenClosed = false
    let immersive: NSApplication.PresentationOptions = [.autoHideDock, .autoHideMenuBar]
    precondition(app.presentationOptions == immersive)
    other.makeKeyAndOrderFront(nil)
    pumpEvents()
    precondition(other.isKeyWindow && !window.isKeyWindow)
    precondition(app.presentationOptions == originalPresentation,
                 "The player must release the menu bar and Dock when it loses focus")
    window.makeKeyAndOrderFront(nil)
    pumpEvents()
    requireKeyboardFocus("when returning to the player")
    precondition(app.presentationOptions == immersive)
    other.makeKeyAndOrderFront(nil)
    pumpEvents()
    fullscreen.endSession("first", completion: success)
    pumpEvents()
    precondition(other.isKeyWindow && other.isMainWindow,
                 "Closing a background player must not take keyboard focus")
    precondition(window.frame == originalFrame && window.styleMask == originalStyle)
    other.orderOut(nil)
    window.makeKeyAndOrderFront(nil)
    pumpEvents()
    requireKeyboardFocus("after background session cleanup")
    fullscreen.configure(session: "first", enabled: true, completion: success)
    pressF()
    requireKeyboardFocus("after foreground re-entry")

    published.removeAll()
    fullscreen.configure(session: "first", enabled: false, completion: success)
    precondition(published.isEmpty && fullscreen.pendingFullscreen)
    precondition(window.frame == originalFrame && window.styleMask == originalStyle)
    precondition(nativeCalls == 1, "Disabling while fullscreen must enter standard fullscreen")
    fullscreen.nativeWillChange(to: true)
    fullscreen.nativeDidChange(to: true)
    precondition(fullscreen.mode == .system)
    fullscreen.configure(session: "first", enabled: true, completion: success)
    precondition(nativeCalls == 2)
    fullscreen.nativeDidChange(to: false)
    precondition(fullscreen.mode == .edgeToEdge && window.frame == screen.frame)
    requireKeyboardFocus("after native-to-edge conversion")
    precondition(published.first == .system && published.last == .edgeToEdge &&
                 !published.contains(.windowed),
                 "A mode switch must not publish an intermediate exit")

    fullscreen.configure(session: "next-episode", enabled: true, completion: success)
    fullscreen.endSession("first", completion: success)
    precondition(fullscreen.mode == .edgeToEdge, "Old route cleanup must not exit the next episode")
    fullscreen.endSession("next-episode", completion: success)
    precondition(fullscreen.mode == .windowed)
    precondition(window.frame == originalFrame && window.styleMask == originalStyle)
    precondition(window.frameAutosaveName == autosave)
    precondition(app.presentationOptions == originalPresentation)
    requireKeyboardFocus("after session cleanup")

    // Rapid opposite requests retain native ordering and finish in windowed mode.
    fullscreen.configure(session: "rapid", enabled: false, completion: success)
    fullscreen.request(true, completion: success)
    fullscreen.nativeWillChange(to: true)
    window.animatingSpace = true
    let releases = keyboard.releasedKeys
    pressF("а") // Cyrillic character on the F key.
    precondition(keyboard.releasedKeys == releases + 1)
    precondition(!fullscreen.pendingFullscreen, "F during animation must queue an exit")
    fullscreen.nativeDidChange(to: true)
    precondition(nativeCalls == 4)
    window.animatingSpace = false
    fullscreen.nativeDidChange(to: false)
    precondition(!fullscreen.state.fullscreen)
    window.animatingSpace = true
    pressF()
    precondition(nativeCalls == 4, "A completed transition must release key forwarding")
    window.animatingSpace = false
    var rejected = false
    fullscreen.request(true) { response in
      if case .failure(.transitionFailed) = response { rejected = true }
    }
    fullscreen.nativeDidFail()
    precondition(rejected && fullscreen.mode == .windowed)

    let recovered = PlayerFullscreenController.restoredFrame(
      NSRect(x: -3000, y: -1000, width: 1800, height: 1200),
      visibleFrame: NSRect(x: 0, y: 20, width: 800, height: 600)
    )
    precondition(recovered == NSRect(x: 0, y: 20, width: 800, height: 600),
                 "An unplugged display must leave a reachable normal window")
    fullscreen.configure(session: "close", enabled: true, completion: success)
    fullscreen.request(true, completion: success)
    fullscreen.close()
    precondition(window.frame == originalFrame && app.presentationOptions == originalPresentation)

    let top = fullscreen.state.safeInsets.top
    let cameraInset: CGFloat
    if #available(macOS 12.0, *) { cameraInset = screen.safeAreaInsets.top }
    else { cameraInset = 0 }
    print("PASS: F keyboard focus in both directions, edge-to-edge geometry, native mode conversion, ordered toggles, stale session, failure, restore and close; cameraInset=\(cameraInset), resetInset=\(top), completions=\(results.count)")
  }
}
