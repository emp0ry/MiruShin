import ImageIO
import Cocoa
import AuthenticationServices
import FlutterMacOS
import MediaPlayer
import AVKit
import WebKit
import webview_flutter_wkwebview

class MainFlutterWindow: NSWindow, NSWindowDelegate, ASWebAuthenticationPresentationContextProviding {
  private static let frameAutosaveName = NSWindow.FrameAutosaveName(
    "MiruShin.MainWindow"
  )
  private var windowChannel: FlutterMethodChannel?
  private var mediaChannel: FlutterMethodChannel?
  private var webViewChannel: FlutterMethodChannel?
  private var accountChallengeChannel: FlutterMethodChannel?
  private var accountChallenge: (id: UUID, session: ASWebAuthenticationSession, timeout: Timer, cancel: () -> Void)?
  private var nativeMacPlayerCoordinator: NativeMacPlayerCoordinator?
  private var commandsRegistered = false
  private var lastArtworkUrl = ""
  private var cachedArtwork: NSImage?
  private var fullscreenController: PlayerFullscreenController?

  override func awakeFromNib() {
    _ = self.setFrameAutosaveName(Self.frameAutosaveName)
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    self.collectionBehavior.insert(.fullScreenPrimary)
    self.delegate = self
    self.fullscreenController = PlayerFullscreenController(
      window: self,
      toggleNative: { [weak self] in self?.toggleNativeFullscreen() },
      onChange: { [weak self] state in self?.publishFullscreenState(state) }
    )

    RegisterGeneratedPlugins(registry: flutterViewController)
    let messenger = flutterViewController.engine.binaryMessenger
    (NSApp.delegate as? AppDelegate)?.installExitHandshake(messenger: messenger)
    MacCredentialStore.register(messenger: messenger)
    HomeWidgetBridge.register(with: messenger)
    installAccountChallenge(messenger)
    TvPlayback.register(messenger: messenger) { [weak self] in self?.contentView }

    let imageQueue = DispatchQueue(label: "mirushin.reader.crop", qos: .userInitiated)
    FlutterMethodChannel(name: "mirushin/reader", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        guard call.method == "crop" else { result(FlutterMethodNotImplemented); return }
        guard let args = call.arguments as? [String: Any],
              let input = args["bytes"] as? FlutterStandardTypedData,
              let top = args["top"] as? Int, (0...100000).contains(top),
              let width = args["width"] as? Int, (1...4096).contains(width),
              let height = args["height"] as? Int, (1...2048).contains(height)
        else { result(nil); return }
        let data = input.data
        imageQueue.async {
          let output: Data? = autoreleasepool {
            let options = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithData(data as CFData, options),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, options),
                  image.width == width, image.height >= top + height,
                  let band = image.cropping(to: CGRect(x: 0, y: top, width: width, height: height))
            else { return nil }
            let buffer = NSMutableData()
            guard let sink = CGImageDestinationCreateWithData(buffer, "public.png" as CFString, 1, nil)
            else { return nil }
            CGImageDestinationAddImage(sink, band, nil)
            return CGImageDestinationFinalize(sink) ? buffer as Data : nil
          }
          DispatchQueue.main.async {
            result(output.map { FlutterStandardTypedData(bytes: $0) })
          }
        }
      }

    // Window channel (fullscreen management)
    let wch = FlutterMethodChannel(name: "mirushin/window", binaryMessenger: messenger)
    self.windowChannel = wch
    wch.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(nil); return }
      switch call.method {
      case "isFullscreen":
        DispatchQueue.main.async {
          result(self.fullscreenController?.state.fullscreen ?? false)
        }
      case "setFullscreen":
        guard let fullscreen = Self.boolArgument(call.arguments) else {
          result(FlutterError(code: "bad_args", message: "setFullscreen expects a Bool", details: nil))
          return
        }
        DispatchQueue.main.async {
          self.fullscreenController?.request(fullscreen) { response in
            self.completeFullscreenRequest(response, result: result, layout: false)
          }
        }
      case "refreshPlayerPointer":
        self.refreshPlayerPointer(controlsVisible: Self.boolArgument(call.arguments) == true)
        result(nil)
      case "getFullscreenLayout":
        result(self.fullscreenController?.state.dictionary)
      case "configurePlayerFullscreen", "endPlayerFullscreen":
        guard let args = call.arguments as? [String: Any],
              let session = args["session"] as? String else {
          result(FlutterError(code: "bad_args", message: "Missing player session", details: nil))
          return
        }
        DispatchQueue.main.async {
          let complete: PlayerFullscreenController.Completion = { response in
            self.completeFullscreenRequest(response, result: result, layout: true)
          }
          if call.method == "endPlayerFullscreen" {
            self.fullscreenController?.endSession(session, completion: complete)
          } else if let enabled = Self.boolArgument(args["enabled"]) {
            self.fullscreenController?.configure(session: session, enabled: enabled, completion: complete)
          } else {
            result(FlutterError(code: "bad_args", message: "Missing fullscreen preference", details: nil))
          }
        }
      case "foreground":
        DispatchQueue.main.async {
          self.deminiaturize(nil)
          self.makeKeyAndOrderFront(nil)
          NSApp.activate(ignoringOtherApps: true)
          result(nil)
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    // WebView channel (YouTube trailer fullscreen support)
    let webch = FlutterMethodChannel(name: "mirushin/webview", binaryMessenger: messenger)
    self.webViewChannel = webch
    webch.setMethodCallHandler { call, result in
      switch call.method {
      case "enableElementFullscreen":
        guard let identifier = Self.int64Argument(call.arguments) else {
          result(FlutterError(code: "bad_args", message: "enableElementFullscreen expects a WebView identifier", details: nil))
          return
        }
        DispatchQueue.main.async {
          guard let webView = FWFWebViewFlutterWKWebViewExternalAPI.webView(
            forIdentifier: identifier,
            withPluginRegistry: flutterViewController
          ) else {
            result(false)
            return
          }
          if #available(macOS 12.3, *) {
            webView.configuration.preferences.isElementFullscreenEnabled = true
            result(true)
          } else {
            result(false)
          }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    // Media session channel (Now Playing + remote commands)
    let mch = FlutterMethodChannel(name: "mirushin/media_session", binaryMessenger: messenger)
    self.mediaChannel = mch
    mch.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(nil); return }
      switch call.method {
      case "updateNowPlaying":
        if let args = call.arguments as? [String: Any] { self.updateNowPlaying(args) }
        result(nil)
      case "clearNowPlaying":
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        self.lastArtworkUrl = ""
        self.cachedArtwork  = nil
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    // Native player channel (AVPlayerView + PiP handoff for macOS)
    let nch = FlutterMethodChannel(name: "mirushin/native_player", binaryMessenger: messenger)
    self.nativeMacPlayerCoordinator = NativeMacPlayerCoordinator(
      channel: nch,
      parentWindow: self
    )

    super.awakeFromNib()
  }

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    self
  }

  private func installAccountChallenge(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "mirushin/id_challenge", binaryMessenger: messenger)
    accountChallengeChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      if call.method == "cancel" {
        if let active = self?.accountChallenge, let state = call.arguments as? String,
           UUID(uuidString: state) == active.id {
          active.cancel()
        }
        return result(nil)
      }
      guard call.method == "open" || call.method == "google" else {
        return result(FlutterMethodNotImplemented)
      }
      guard let self else {
        return result(FlutterError(code: "challenge_unavailable", message: nil, details: nil))
      }
      self.openAccountChallenge(call.arguments, google: call.method == "google", result: result)
    }
  }

  private func openAccountChallenge(_ argument: Any?, google: Bool, result: @escaping FlutterResult) {
    guard accountChallenge == nil else {
      return result(FlutterError(code: "challenge_already_open", message: nil, details: nil))
    }
    guard let rawURL = argument as? String, let url = URL(string: rawURL),
          url.scheme == "https", let host = url.host, !host.isEmpty,
          url.user == nil, url.password == nil else {
      return result(FlutterError(code: "challenge_invalid_url", message: nil, details: nil))
    }
    let attempt: UUID
    if google {
      guard url.path == "/auth/v1/authorize", url.fragment == nil,
            let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
            fields.filter({ $0.name == "provider" }).map(\.value) == ["google"],
            fields.filter({ $0.name == "redirect_to" }).count == 1,
            let target = fields.first(where: { $0.name == "redirect_to" })?.value,
            let redirect = URLComponents(string: target),
            redirect.scheme == "mirushin", redirect.host == "id-auth",
            redirect.path == "/callback", redirect.user == nil, redirect.password == nil,
            redirect.fragment == nil, redirect.port == nil,
            let items = redirect.queryItems, items.count == 1, items[0].name == "attempt",
            let value = items[0].value, let id = UUID(uuidString: value) else {
        return result(FlutterError(code: "challenge_invalid_url", message: nil, details: nil))
      }
      attempt = id
    } else {
      guard url.query == nil, let state = url.fragment, let id = UUID(uuidString: state) else {
        return result(FlutterError(code: "challenge_invalid_url", message: nil, details: nil))
      }
      attempt = id
    }

    let complete: (URL?, String) -> Void = { [weak self] callback, errorCode in
      guard let self, let current = self.accountChallenge, current.id == attempt else { return }
      current.timeout.invalidate()
      self.accountChallenge = nil
      if let callback {
        // Pass only a fixed reason to Flutter. Never attach a URL or query value.
        func reject(_ reason: String) {
          result(FlutterError(code: "challenge_rejected", message: nil, details: reason))
        }
        guard callback.scheme == "mirushin", callback.host == "id-auth",
              callback.path == (google ? "/callback" : "/challenge"),
              let parts = URLComponents(url: callback, resolvingAgainstBaseURL: false) else {
          return reject("route")
        }
        guard callback.user == nil, callback.password == nil, callback.port == nil else {
          return reject("authority")
        }
        let values = (parts.queryItems ?? []).filter { $0.name == (google ? "attempt" : "state") }
        guard !values.isEmpty else { return reject("missing") }
        guard values.count == 1 else { return reject("duplicate") }
        guard let value = values[0].value, UUID(uuidString: value) == attempt else {
          return reject("attempt")
        }
        self.makeKeyAndOrderFront(nil)
        if #available(macOS 14.0, *) { NSApp.activate() }
        else { NSApp.activate(ignoringOtherApps: true) }
        result(callback.absoluteString)
      } else {
        result(FlutterError(code: errorCode, message: nil, details: nil))
      }
    }
    let handler: ASWebAuthenticationSession.CompletionHandler = { callback, error in
      let canceled = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
      DispatchQueue.main.async {
        complete(callback, canceled ? "challenge_canceled" : "challenge_unavailable")
      }
    }
    let session: ASWebAuthenticationSession
    if #available(macOS 14.4, *) {
      session = ASWebAuthenticationSession(url: url, callback: .customScheme("mirushin"), completionHandler: handler)
    } else {
      session = ASWebAuthenticationSession(url: url, callbackURLScheme: "mirushin", completionHandler: handler)
    }
    session.presentationContextProvider = self
    let timeout = Timer(timeInterval: google ? 300 : 240, repeats: false) { [weak session] _ in
      guard let session else { return }
      complete(nil, "challenge_timeout")
      session.cancel()
    }
    accountChallenge = (attempt, session, timeout, { [weak session] in
      complete(nil, "challenge_canceled")
      session?.cancel()
    })
    RunLoop.main.add(timeout, forMode: .common)
    if !session.start() {
      complete(nil, "challenge_unavailable")
    }
  }

  private func toggleNativeFullscreen() { super.toggleFullScreen(nil) }

  override func toggleFullScreen(_ sender: Any?) {
    guard let fullscreen = fullscreenController, fullscreen.hasPlayerSession else {
      super.toggleFullScreen(sender)
      return
    }
    fullscreen.request(!fullscreen.pendingFullscreen) { _ in }
  }

  override var canBecomeKey: Bool {
    fullscreenController?.isEdgeToEdge == true || super.canBecomeKey
  }

  override var canBecomeMain: Bool {
    fullscreenController?.isEdgeToEdge == true || super.canBecomeMain
  }

  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
    if fullscreenController?.isEdgeToEdge == true { return frameRect }
    return super.constrainFrameRect(frameRect, to: screen)
  }

  // A borderless resize can leave Flutter tracking the stationary mouse at
  // its old window coordinates. Refresh only this view's tracking, without
  // moving the mouse, waking the controls or changing the system cursor.
  private func refreshPlayerPointer(controlsVisible: Bool) {
    let location = mouseLocationOutsideOfEventStream
    guard fullscreenController?.hasPlayerSession == true, isKeyWindow, NSApp.isActive,
          NSEvent.pressedMouseButtons == 0, let controller = contentViewController,
          let view = contentView, view.bounds.contains(view.convert(location, from: nil)),
          NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
            == windowNumber else { return }
    let timestamp = ProcessInfo.processInfo.systemUptime
    let modifiers = NSEvent.modifierFlags
    if controlsVisible {
      // Re-evaluate hover (especially the timeline) without sending an exit
      // that would dismiss the controls under the pointer.
      if let event = NSEvent.mouseEvent(
        with: .mouseMoved, location: location, modifierFlags: modifiers, timestamp: timestamp,
        windowNumber: windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0
      ) { controller.mouseMoved(with: event) }
      return
    }
    // Re-entering refreshes Flutter's cursor cache without a hover event.
    for type in [NSEvent.EventType.mouseExited, .mouseEntered] {
      guard let event = NSEvent.enterExitEvent(
        with: type, location: location, modifierFlags: modifiers, timestamp: timestamp,
        windowNumber: windowNumber, context: nil, eventNumber: 0,
        trackingNumber: 0, userData: nil
      ) else { return }
      if type == .mouseExited { controller.mouseExited(with: event) }
      else { controller.mouseEntered(with: event) }
    }
  }

  private func publishFullscreenState(_ state: PlayerFullscreenController.State) {
    windowChannel?.invokeMethod("fullscreenChanged", arguments: state.fullscreen)
    windowChannel?.invokeMethod("fullscreenLayoutChanged", arguments: state.dictionary)
  }

  private func completeFullscreenRequest(
    _ response: Result<PlayerFullscreenController.State, PlayerFullscreenController.Failure>,
    result: FlutterResult, layout: Bool
  ) {
    switch response {
    case .success(let state): result(layout ? state.dictionary : state.fullscreen)
    case .failure(let failure):
      result(FlutterError(
        code: failure == .windowClosed ? "window_closed" : "fullscreen_transition_failed",
        message: "The fullscreen transition could not be completed.", details: nil
      ))
    }
  }

  // MARK: - NSWindowDelegate

  func windowWillEnterFullScreen(_ notification: Notification) {
    fullscreenController?.nativeWillChange(to: true)
  }
  func windowDidEnterFullScreen(_ notification: Notification) {
    finishNativeFullscreen(true)
  }
  func windowWillExitFullScreen(_ notification: Notification) {
    fullscreenController?.nativeWillChange(to: false)
  }
  func windowDidExitFullScreen(_ notification: Notification) {
    finishNativeFullscreen(false)
  }

  private func finishNativeFullscreen(_ fullscreen: Bool) {
    // AppKit ignores another toggleFullScreen inside its completion delegate.
    // Keep subsequent requests queued until the animation has fully unwound.
    DispatchQueue.main.async { [weak self] in
      self?.fullscreenController?.nativeDidChange(to: fullscreen)
    }
  }
  func windowDidFailToEnterFullScreen(_ window: NSWindow) {
    fullscreenController?.nativeDidFail()
  }
  func windowDidFailToExitFullScreen(_ window: NSWindow) {
    fullscreenController?.nativeDidFail()
  }
  func windowDidChangeScreen(_ notification: Notification) {
    fullscreenController?.updateScreen(preferred: screen)
  }
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    NSApp.terminate(sender)
    return false
  }
  func windowWillClose(_ notification: Notification) {
    fullscreenController?.close()
  }

  // MARK: - Now Playing

  private func updateNowPlaying(_ args: [String: Any]) {
    let title      = args["title"]        as? String ?? ""
    let subtitle   = args["subtitle"]     as? String ?? ""
    let posMs      = args["positionMs"]   as? Double ?? 0
    let durMs      = args["durationMs"]   as? Double ?? 0
    let isPlaying  = args["isPlaying"]    as? Bool   ?? false
    let rate       = args["playbackRate"] as? Double ?? 1.0
    let hasNext    = args["hasNext"]      as? Bool   ?? false
    let artworkUrl = args["artworkUrl"]   as? String ?? ""

    var info: [String: Any] = [
      MPMediaItemPropertyTitle:                    title,
      MPNowPlayingInfoPropertyElapsedPlaybackTime: posMs / 1000.0,
      MPMediaItemPropertyPlaybackDuration:         durMs / 1000.0,
      MPNowPlayingInfoPropertyPlaybackRate:        isPlaying ? rate : 0.0,
      MPNowPlayingInfoPropertyDefaultPlaybackRate: rate,
    ]
    if !subtitle.isEmpty {
      info[MPMediaItemPropertyArtist] = subtitle
    }
    if let image = cachedArtwork {
      info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(
        boundsSize: image.size) { _ in image }
    }
    MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    registerRemoteCommands(hasNext: hasNext)

    if !artworkUrl.isEmpty && artworkUrl != lastArtworkUrl {
      lastArtworkUrl = artworkUrl
      cachedArtwork  = nil
      loadArtwork(from: artworkUrl) { [weak self] image in
        guard let self = self, self.lastArtworkUrl == artworkUrl else { return }
        self.cachedArtwork = image
        if let image = image {
          var updated = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
          updated[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(
            boundsSize: image.size) { _ in image }
          MPNowPlayingInfoCenter.default().nowPlayingInfo = updated
        }
      }
    }
  }

  private func loadArtwork(from urlString: String, completion: @escaping (NSImage?) -> Void) {
    guard let url = URL(string: urlString) else { completion(nil); return }
    URLSession.shared.dataTask(with: url) { data, _, _ in
      let image = data.flatMap { NSImage(data: $0) }
      DispatchQueue.main.async { completion(image) }
    }.resume()
  }

  // MARK: - Remote commands

  private func registerRemoteCommands(hasNext: Bool) {
    let center = MPRemoteCommandCenter.shared()
    center.nextTrackCommand.isEnabled = hasNext

    guard !commandsRegistered else { return }
    commandsRegistered = true

    center.playCommand.isEnabled = true
    center.playCommand.addTarget { [weak self] _ in
      self?.mediaChannel?.invokeMethod("play", arguments: nil)
      return .success
    }
    center.pauseCommand.isEnabled = true
    center.pauseCommand.addTarget { [weak self] _ in
      self?.mediaChannel?.invokeMethod("pause", arguments: nil)
      return .success
    }
    center.togglePlayPauseCommand.isEnabled = true
    center.togglePlayPauseCommand.addTarget { [weak self] _ in
      self?.mediaChannel?.invokeMethod("togglePlay", arguments: nil)
      return .success
    }
    center.nextTrackCommand.addTarget { [weak self] _ in
      self?.mediaChannel?.invokeMethod("next", arguments: nil)
      return .success
    }
    center.previousTrackCommand.isEnabled = false
    center.changePlaybackPositionCommand.isEnabled = true
    center.changePlaybackPositionCommand.addTarget { [weak self] event in
      guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
      self?.mediaChannel?.invokeMethod("seekTo", arguments: Int(e.positionTime * 1000))
      return .success
    }
  }

  // MARK: - Helpers

  private static func boolArgument(_ value: Any?) -> Bool? {
    if let bool = value as? Bool { return bool }
    if let number = value as? NSNumber { return number.boolValue }
    return nil
  }

  private static func int64Argument(_ value: Any?) -> Int64? {
    if let number = value as? NSNumber { return number.int64Value }
    if let int = value as? Int { return Int64(int) }
    return nil
  }
}

// MARK: - NativeMacPlayerCoordinator
// macOS PiP requires AVPlayerLayer to be in a real, on-screen window with
// content rendered before isPictureInPicturePossible becomes true.
// Strategy: open a small source window off to the side, start playback,
// auto-trigger PiP once possible, then hide the source window.
// If PiP fails to start the source window stays visible as a fallback.

final class NativeMacPlayerCoordinator: NSObject, NSWindowDelegate, AVPictureInPictureControllerDelegate {
  private let channel: FlutterMethodChannel
  private weak var parentWindow: NSWindow?
  private var sourceWindow: NSWindow?
  private var pipController: AVPictureInPictureController?
  private var player: AVPlayer?
  private var endObserver: NSObjectProtocol?
  private var failureObserver: NSObjectProtocol?
  private var playbackWatchdog: Timer?
  private var sessionId = 0
  private var timeObserverToken: Any?
  private var pipPossibleObservation: NSKeyValueObservation?
  private var statusObservation: NSKeyValueObservation?
  private var pipActive           = false
  private var didReachEnd         = false
  private var isCleaningUp        = false  // guards against cleanup re-entry via windowWillClose

  init(channel: FlutterMethodChannel, parentWindow: NSWindow) {
    self.channel      = channel
    self.parentWindow = parentWindow
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(nil); return }
      switch call.method {
      case "present":
        self.handlePresent(call: call, result: result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private func handlePresent(call: FlutterMethodCall, result: FlutterResult) {
    guard sourceWindow == nil else {
      result(FlutterError(code: "ALREADY_ACTIVE", message: "Native player already active", details: nil))
      return
    }
    guard
      let args   = call.arguments as? [String: Any],
      let urlStr = args["url"] as? String,
      let url    = URL(string: urlStr)
    else {
      result(FlutterError(code: "BAD_ARGS", message: "Missing url", details: nil))
      return
    }

    didReachEnd         = false
    pipActive           = false
    sessionId           = (args["sessionId"] as? Int) ?? 0

    let posMs           = (args["positionMs"]    as? Double) ?? 0.0
    let playbackRate    = Float((args["playbackRate"] as? Double) ?? 1.0)
    let volume          = min(max(Float((args["volume"] as? Double) ?? 1.0), 0.0), 1.0)
    let wasPlaying      = (args["wasPlaying"]    as? Bool)   ?? true
    let title           = (args["title"]         as? String) ?? "MiruShin"
    let headers         = args["headers"]        as? [String: String]
    let openingStartMs  = args["openingStartMs"] as? Double
    let openingEndMs    = args["openingEndMs"]   as? Double
    let endingStartMs   = args["endingStartMs"]  as? Double
    let endingEndMs     = args["endingEndMs"]    as? Double
    let autoSkipOpening = (args["autoSkipOpening"] as? Bool) ?? false
    let autoSkipEnding  = (args["autoSkipEnding"]  as? Bool) ?? false

    // Build AVPlayer
    let assetOptions: [String: Any]? = headers.flatMap { h in
      h.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": h]
    }
    let asset  = assetOptions != nil
      ? AVURLAsset(url: url, options: assetOptions)
      : AVURLAsset(url: url)
    let item   = AVPlayerItem(asset: asset)
    let player = AVPlayer(playerItem: item)
    player.automaticallyWaitsToMinimizeStalling = true
    player.volume = volume
    player.isMuted = volume <= 0
    // defaultRate ensures that the PiP native play/pause controls use the
    // user's chosen speed when resuming, instead of hardcoded 1.0x.
    if #available(macOS 13.0, *) {
      player.defaultRate = playbackRate
    }
    // Above 2x AVPlayer drops most frames unless the item can fast forward,
    // which is known only once the item is ready.
    var supportedRate = playbackRate
    statusObservation = item.observe(\.status, options: [.new]) { [weak player] item, _ in
      DispatchQueue.main.async {
        guard let player = player, item.status == .readyToPlay,
              supportedRate > 2, !item.canPlayFastForward else { return }
        supportedRate = 2
        if #available(macOS 13.0, *) { player.defaultRate = 2 }
        if player.rate > 2 { player.rate = 2 }
      }
    }
    self.player = player

    // Small source window: AVPlayerLayer needs a real on-screen window with
    // rendered content before isPictureInPicturePossible becomes true.
    // Position it in the bottom-right so it's briefly visible while buffering.
    let winW: CGFloat = 1
    let winH: CGFloat = 1
    let origin: NSPoint
    if let screen = NSScreen.main {
      let vf = screen.visibleFrame
      origin = NSPoint(x: vf.maxX - winW, y: vf.minY + winH)
    } else {
      origin = .zero
    }
    // Use a single AVPlayerLayer for both display and AVPictureInPictureController.
    // (AVPlayerView.playerLayer was removed from the macOS 26 SDK.)
    let playerLayer = AVPlayerLayer(player: player)
    playerLayer.videoGravity = .resizeAspect

    let hostView = NSView(frame: NSRect(x: 0, y: 0, width: winW, height: winH))
    hostView.wantsLayer = true
    hostView.layer = playerLayer

    let win = NSWindow(
      contentRect: NSRect(origin: origin, size: CGSize(width: winW, height: winH)),
      styleMask: [.titled, .closable, .resizable],
      backing: .buffered,
      defer: false
    )
    win.title                = title
    win.contentView          = hostView
    win.delegate             = self
    win.isReleasedWhenClosed = false
    win.orderFront(nil)
    self.sourceWindow = win

    // Auto-skip OP/ED periodic observer
    if autoSkipOpening || autoSkipEnding {
      var didSkipOpening = false
      var didSkipEnding  = false
      var seekInFlight   = false
      let token = player.addPeriodicTimeObserver(
        forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
        queue: .main
      ) { [weak player] time in
        guard let player = player, !seekInFlight else { return }
        let ms = CMTimeGetSeconds(time) * 1000.0
        func seekAndResume(toMs target: Double) {
          seekInFlight = true
          let t = CMTime(seconds: target / 1000.0, preferredTimescale: 600)
          let r = player.rate > 0 ? player.rate : supportedRate
          player.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            seekInFlight = false
            if r > 0 { player.playImmediately(atRate: r) }
          }
        }
        if autoSkipOpening, let s = openingStartMs, let e = openingEndMs,
           !didSkipOpening, ms >= s && ms < e {
          didSkipOpening = true; seekAndResume(toMs: e)
        }
        if autoSkipEnding, let s = endingStartMs, let e = endingEndMs,
           !didSkipEnding, ms >= s && ms < e {
          didSkipEnding = true; seekAndResume(toMs: e)
        }
      }
      self.timeObserverToken = token
    }

    var lastPositionMs = posMs
    var lastAdvance = ProcessInfo.processInfo.systemUptime
    var initialSeekFinished = posMs <= 0
    var playbackStarted = !wasPlaying && initialSeekFinished
    let failPlayback: () -> Void = { [weak self, weak player] in
      guard let self = self, let player = player, self.player === player,
            !self.didReachEnd else { return }
      let position = lastPositionMs
      let duration = CMTimeGetSeconds(player.currentItem?.duration ?? .zero) * 1000
      let resume = playbackStarted ? player.timeControlStatus != .paused : wasPlaying
      let session = self.sessionId
      self.didReachEnd = true
      self.cleanup()
      self.channel.invokeMethod("failed", arguments: [
        "sessionId": session,
        "positionMs": position,
        "durationMs": duration.isFinite ? duration : 0,
        "wasPlaying": resume,
      ])
    }
    failureObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
    ) { _ in failPlayback() }
    playbackWatchdog = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self, weak player] timer in
      guard let self = self, let player = player, self.player === player else {
        timer.invalidate(); return
      }
      let now = ProcessInfo.processInfo.systemUptime
      let status = player.currentItem?.status
      let position = CMTimeGetSeconds(player.currentTime()) * 1000
      if status == .failed { failPlayback(); return }
      if initialSeekFinished && position.isFinite &&
          abs(position - lastPositionMs) >= 250 {
        lastPositionMs = position
        lastAdvance = now
        playbackStarted = true
      }
      if status == .readyToPlay && initialSeekFinished &&
          player.timeControlStatus == .paused && (playbackStarted || !wasPlaying) {
        lastAdvance = now
      }
      if now - lastAdvance >= 15 { failPlayback() }
    }
    // End-of-episode notification (2 s tolerance)
    let endObs = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime,
      object: item,
      queue: .main
    ) { [weak self] _ in
      guard let self = self else { return }
      let posMs2 = CMTimeGetSeconds(player.currentTime()) * 1000.0
      let durMs2 = CMTimeGetSeconds(player.currentItem?.duration ?? .zero) * 1000.0
      if durMs2.isFinite && durMs2 > 0 && posMs2 < durMs2 - 2000.0 {
        failPlayback()
        return
      }
      guard self.player === player, !self.didReachEnd else { return }
      self.didReachEnd = true
      self.channel.invokeMethod("completed", arguments: [
        "sessionId": self.sessionId,
        "positionMs": posMs2.isFinite ? posMs2 : 0.0,
        "durationMs": durMs2.isFinite ? durMs2 : 0.0,
      ])
      self.cleanup()
    }
    self.endObserver = endObs

    item.preferredForwardBufferDuration = 2
    if posMs > 0 {
      let time = CMTime(seconds: posMs / 1000.0, preferredTimescale: 600)
      player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self, weak player] finished in
        DispatchQueue.main.async {
          guard let self = self, let player = player, self.player === player else { return }
          if !finished { failPlayback(); return }
          initialSeekFinished = true
          if wasPlaying { player.playImmediately(atRate: supportedRate) }
        }
      }
    } else if wasPlaying {
      player.playImmediately(atRate: supportedRate)
    }

    // Auto-start PiP once the player layer has rendered enough content.
    // Falls back to leaving the source window open if PiP is unavailable.
    if AVPictureInPictureController.isPictureInPictureSupported(),
       let pip = AVPictureInPictureController(playerLayer: playerLayer) {
      pip.delegate = self
      self.pipController = pip

      if pip.isPictureInPicturePossible {
        pip.startPictureInPicture()
      } else {
        let obs: NSKeyValueObservation = pip.observe(
          \.isPictureInPicturePossible, options: [.new]
        ) { [weak self, weak pip] (_: AVPictureInPictureController,
                                   change: NSKeyValueObservedChange<Bool>) in
          guard change.newValue == true, let pip = pip else { return }
          self?.pipPossibleObservation = nil
          DispatchQueue.main.async { pip.startPictureInPicture() }
        }
        pipPossibleObservation = obs
      }
    }
    // If PiP is not supported the source window stays open as a plain player.

    result(nil)
  }

  // MARK: - AVPictureInPictureControllerDelegate

  func pictureInPictureControllerWillStartPictureInPicture(
    _ controller: AVPictureInPictureController
  ) {
    pipActive = true
  }

  func pictureInPictureControllerDidStartPictureInPicture(
    _ controller: AVPictureInPictureController
  ) {
    // Hide the source window while its player layer remains active for PiP.
    sourceWindow?.orderOut(nil)
  }

  func pictureInPictureController(
    _ controller: AVPictureInPictureController,
    failedToStartPictureInPictureWithError error: Error
  ) {
    // Show the source window as a standard player when PiP cannot start.
    pipActive = false
    if let window = sourceWindow {
      window.setContentSize(NSSize(width: 640, height: 360))
      window.center()
      window.makeKeyAndOrderFront(nil)
    }
  }

  func pictureInPictureControllerWillStopPictureInPicture(
    _ controller: AVPictureInPictureController
  ) {
    pipActive = false
  }

  func pictureInPictureControllerDidStopPictureInPicture(
    _ controller: AVPictureInPictureController
  ) {
    guard pipController === controller else { return }
    if !didReachEnd { sendDismissedAndCleanup() }
    else            { cleanup() }
  }

  func pictureInPictureController(
    _ controller: AVPictureInPictureController,
    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
  ) {
    // Expand: bring parent Flutter window to front; PiP then stops -> didStop fires.
    parentWindow?.makeKeyAndOrderFront(nil)
    completionHandler(true)
  }

  // MARK: - NSWindowDelegate (source window closed manually)

  func windowWillClose(_ notification: Notification) {
    // Guard: cleanup() nils sourceWindow before calling close(), so this
    // fires synchronously from within cleanup(). Bail immediately.
    guard !isCleaningUp else { return }
    if !pipActive && !didReachEnd { sendDismissedAndCleanup() }
    else if !pipActive            { cleanup() }
    // If pipActive: PiP keeps running; handle it in the PiP delegate.
  }

  // MARK: - Helpers

  private func sendDismissedAndCleanup() {
    guard !isCleaningUp else { return }
    let wasPlaying = (player?.rate ?? 0) > 0
    player?.pause()
    let posMs = CMTimeGetSeconds(player?.currentTime() ?? .zero) * 1000.0
    let durMs = CMTimeGetSeconds(player?.currentItem?.duration ?? .zero) * 1000.0
    channel.invokeMethod("dismissed", arguments: [
      "sessionId": sessionId,
      "positionMs": posMs.isFinite ? posMs : 0.0,
      "durationMs": durMs.isFinite ? durMs : 0.0,
      "wasPlaying": wasPlaying,
    ])
    cleanup()
  }

  private func cleanup() {
    guard !isCleaningUp else { return }
    isCleaningUp = true
    defer { isCleaningUp = false }

    pipPossibleObservation = nil
    statusObservation = nil
    playbackWatchdog?.invalidate()
    playbackWatchdog = nil
    if let observer = failureObserver {
      NotificationCenter.default.removeObserver(observer)
      failureObserver = nil
    }
    if let token = timeObserverToken {
      player?.removeTimeObserver(token)
      timeObserverToken = nil
    }
    if let eo = endObserver {
      NotificationCenter.default.removeObserver(eo)
      endObserver = nil
    }
    player?.pause()
    player = nil

    // Nil pipController before stopping (prevents re-entrant delegate call).
    let pip = pipController
    pipController = nil
    pip?.stopPictureInPicture()

    // Nil sourceWindow before closing (prevents re-entrant windowWillClose).
    let win = sourceWindow
    sourceWindow = nil
    win?.close()

    pipActive           = false
    didReachEnd         = false
  }
}
