import ImageIO
import Flutter
import UIKit
import UserNotifications
import BackgroundTasks
import flutter_local_notifications
import flutter_secure_storage_darwin
import shared_preferences_foundation
import MediaPlayer
import AVFoundation
import AVKit
import AuthenticationServices
import CoreGraphics
import Darwin
#if canImport(DeclaredAgeRange)
import DeclaredAgeRange
#endif

/// Use the running session when available. A background-only launch has
/// no Flutter scene, so run just the inbox entry point in that case.
private final class InboxRefresh {
  private let identifier = "com.emp0ry.mirushin.inbox"
  private var channel: FlutterMethodChannel?
  private var backgroundEngine: FlutterEngine?
  private var enabled: Bool?
  private var running: BGTask?

  func register() {
    BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) {
      [weak self] task in
      guard let self, self.enabled != false, self.running == nil else {
        task.setTaskCompleted(success: false)
        return
      }
      self.schedule()
      self.running = task
      task.expirationHandler = { [weak self, weak task] in
        DispatchQueue.main.async {
          guard let self, let task, self.running === task else { return }
          self.finish(false)
        }
      }
      guard let channel = self.channel else {
        self.startBackgroundEngine()
        return
      }
      channel.invokeMethod("refresh", arguments: nil) { [weak self, weak task] value in
        guard let self, let task, self.running === task else { return }
        self.finish(value as? Bool == true)
      }
    }
  }

  private func startBackgroundEngine() {
    let engine = FlutterEngine(name: "mirushin.inbox")
    backgroundEngine = engine
    guard engine.run(withEntrypoint: "refreshAniListInbox"),
          let preferences = engine.registrar(forPlugin: "SharedPreferencesPlugin"),
          let storage = engine.registrar(forPlugin: "FlutterSecureStorageDarwinPlugin"),
          let notifications = engine.registrar(forPlugin: "FlutterLocalNotificationsPlugin")
    else { return finish(false) }
    SharedPreferencesPlugin.register(with: preferences)
    FlutterSecureStorageDarwinPlugin.register(with: storage)
    FlutterLocalNotificationsPlugin.register(with: notifications)
    bind(engine.binaryMessenger, background: true)
  }

  private func finish(_ success: Bool) {
    guard let task = running else { return }
    running = nil
    task.expirationHandler = nil
    backgroundEngine?.destroyContext()
    backgroundEngine = nil
    task.setTaskCompleted(success: success)
  }

  private func schedule() {
    let request = BGAppRefreshTaskRequest(identifier: identifier)
    request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
    // Background App Refresh can be disabled. Foreground polling still works.
    try? BGTaskScheduler.shared.submit(request)
  }

  func attach(to messenger: FlutterBinaryMessenger) {
    // The main scene now owns the session, preferences and notification cursor.
    if backgroundEngine != nil { finish(false) }
    bind(messenger, background: false)
  }

  private func bind(_ messenger: FlutterBinaryMessenger, background: Bool) {
    let channel = FlutterMethodChannel(name: "mirushin/notifications", binaryMessenger: messenger)
    if !background { self.channel = channel }
    let task = running
    channel.setMethodCallHandler { [weak self, weak task] call, result in
      guard let self else { return result(FlutterMethodNotImplemented) }
      switch call.method {
      case "complete" where background:
        result(nil)
        DispatchQueue.main.async {
          guard let task, self.running === task else { return }
          let outcome = call.arguments as? String
          if outcome == "disabled" {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: self.identifier)
          }
          self.finish(outcome == "success" || outcome == "disabled")
        }
      case "access":
        UNUserNotificationCenter.current().getNotificationSettings { settings in
          let status: String
          switch settings.authorizationStatus {
          case .notDetermined: status = "undecided"
          case .authorized, .provisional: status = "allowed"
          default: status = "denied"
          }
          DispatchQueue.main.async { result(status) }
        }
      case "openSettings":
        let path: String
        if #available(iOS 16.0, *) {
          path = UIApplication.openNotificationSettingsURLString
        } else {
          path = UIApplication.openSettingsURLString
        }
        guard let url = URL(string: path) else { return result(false) }
        UIApplication.shared.open(url, options: [:]) { result($0) }
      case "setRefresh":
        self.enabled = call.arguments as? Bool == true
        if self.enabled == true {
          self.schedule()
        } else {
          BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: self.identifier)
          self.finish(false)
        }
        result(nil)
      default: result(FlutterMethodNotImplemented)
      }
    }
  }
}

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let inboxRefresh = InboxRefresh()
  private var mediaChannel: FlutterMethodChannel?
  private var googleSignIn: GoogleSignInSession?
  private var nativePlayerCoordinator: NativePlayerCoordinator?
  private var commandsRegistered = false
  private var lastArtworkUrl = ""
  private var cachedArtwork: UIImage?
  private var lastAgeBand: String?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = self
    inboxRefresh.register()
    if #available(iOS 17.0, *) {
      RefreshWidgetsIntent.refresh = HomeWidgetBridge.refresh
    }
    registerAudioObservers()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    // Only the UI plays media. A background refresh must not take over audio.
    do {
      try AVAudioSession.sharedInstance().setCategory(
        .playback, mode: .moviePlayback, options: [])
      try AVAudioSession.sharedInstance().setActive(true)
    } catch {
      // Non-fatal; FVP configures its own session for normal playback.
    }
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    // Media session channel (Now Playing + remote commands)
    guard let msReg = engineBridge.pluginRegistry.registrar(forPlugin: "MiruShinMediaSession") else {
      return
    }
    inboxRefresh.attach(to: msReg.messenger())
    HomeWidgetBridge.register(with: msReg.messenger())
    FlutterMethodChannel(name: "mirushin/id_challenge", binaryMessenger: msReg.messenger())
      .setMethodCallHandler { [weak self] call, result in
        guard let self else {
          return result(FlutterError(code: "challenge_unavailable", message: nil, details: nil))
        }
        if call.method == "cancel" {
          if let active = self.googleSignIn, let id = call.arguments as? String,
             UUID(uuidString: id) == active.attempt {
            self.googleSignIn = nil
            active.cancel()
          }
          return result(nil)
        }
        guard call.method == "google" else { return result(FlutterMethodNotImplemented) }
        guard self.googleSignIn == nil, let window = msReg.viewController?.viewIfLoaded?.window else {
          return result(FlutterError(code: "challenge_unavailable", message: nil, details: nil))
        }
        guard let login = GoogleSignInSession(call.arguments, window: window, result: result) else {
          return result(FlutterError(code: "challenge_invalid_url", message: nil, details: nil))
        }
        self.googleSignIn = login
        login.start { [weak self, weak login] in
          if self?.googleSignIn === login { self?.googleSignIn = nil }
        }
      }
    TvPlayback.register(messenger: msReg.messenger()) { msReg.viewController?.view }
    let imageQueue = DispatchQueue(label: "mirushin.reader.crop", qos: .userInitiated)
    FlutterMethodChannel(name: "mirushin/reader", binaryMessenger: msReg.messenger())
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

    let ch = FlutterMethodChannel(
      name: "mirushin/media_session",
      binaryMessenger: msReg.messenger()
    )
    mediaChannel = ch
    ch.setMethodCallHandler { [weak self] call, result in
      self?.handleCall(call, result: result)
    }

    // Native player channel (AVPlayerViewController handoff for iOS PiP)
    guard let npReg = engineBridge.pluginRegistry.registrar(forPlugin: "MiruShinNativePlayer") else {
      return
    }
    let nativeCh = FlutterMethodChannel(
      name: "mirushin/native_player",
      binaryMessenger: npReg.messenger()
    )
    nativePlayerCoordinator = NativePlayerCoordinator(channel: nativeCh, appDelegate: self)
    // Only builds with the Discord Social SDK contain this class.
    let registerDiscord = Selector(("registerWithMessenger:"))
    if let discord = NSClassFromString("MiruDiscordPresence") as? NSObject.Type,
       discord.responds(to: registerDiscord) {
      discord.perform(registerDiscord, with: npReg.messenger())
    }
    let ageChannel = FlutterMethodChannel(
      name: "mirushin/age_assurance",
      binaryMessenger: npReg.messenger()
    )
    ageChannel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "status" || call.method == "request" else {
        result(FlutterMethodNotImplemented)
        return
      }
      Task { @MainActor in
        result(await self?.platformAge(request: call.method == "request"))
      }
    }
  }

  @MainActor
  private func platformAge(request: Bool) async -> String? {
    #if canImport(DeclaredAgeRange)
    guard #available(iOS 26.0, *) else { return nil }
    let service = AgeRangeService.shared
    let required: Bool
    if #available(iOS 26.4, *) {
      required = (try? await service.requiredRegulatoryFeatures.contains(.declaredAgeRangeRequired)) == true
    } else if #available(iOS 26.2, *) {
      required = (try? await service.isEligibleForAgeFeatures) == true
    } else {
      required = false
    }
    let unresolved = lastAgeBand == "under18" ? lastAgeBand : (required ? "verification-required" : nil)
    guard request else { return unresolved }
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    guard let root = scenes.first(where: { $0.activationState == .foregroundActive })?
      .windows.first(where: \.isKeyWindow)?.rootViewController else { return unresolved }
    var presenter = root
    while let presented = presenter.presentedViewController { presenter = presented }
    guard let response = try? await service.requestAgeRange(ageGates: 18, in: presenter),
          case let .sharing(range) = response else { return unresolved }
    let band: String?
    if let upper = range.upperBound, upper < 18 {
      band = "under18"
    } else if let lower = range.lowerBound, lower >= 18 {
      if #available(iOS 26.5, *), range.ageRangeDeclaration == .confirmed {
        band = "adult-confirmed"
      } else {
        band = "adult-declared"
      }
    } else {
      band = unresolved
    }
    lastAgeBand = band
    return band
    #else
    return nil
    #endif
  }

  // MARK: - Media session method handler

  private func handleCall(_ call: FlutterMethodCall, result: FlutterResult) {
    switch call.method {
    case "updateNowPlaying":
      if let args = call.arguments as? [String: Any] { updateNowPlaying(args) }
      result(nil)
    case "clearNowPlaying":
      MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
      lastArtworkUrl = ""
      cachedArtwork = nil
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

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

  private func loadArtwork(from urlString: String, completion: @escaping (UIImage?) -> Void) {
    guard let url = URL(string: urlString) else { completion(nil); return }
    URLSession.shared.dataTask(with: url) { data, _, _ in
      let image = data.flatMap { UIImage(data: $0) }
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

  // MARK: - Audio route / interruption observers

  private func registerAudioObservers() {
    NotificationCenter.default.addObserver(
      self, selector: #selector(audioRouteChanged(_:)),
      name: AVAudioSession.routeChangeNotification, object: nil
    )
    NotificationCenter.default.addObserver(
      self, selector: #selector(audioInterruption(_:)),
      name: AVAudioSession.interruptionNotification, object: nil
    )
  }

  @objc private func audioRouteChanged(_ n: Notification) {
    guard
      let info = n.userInfo,
      let raw  = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
      AVAudioSession.RouteChangeReason(rawValue: raw) == .oldDeviceUnavailable
    else { return }
    DispatchQueue.main.async {
      self.mediaChannel?.invokeMethod("audioRouteChanged", arguments: true)
    }
  }

  @objc private func audioInterruption(_ n: Notification) {
    guard
      let info = n.userInfo,
      let raw  = info[AVAudioSessionInterruptionTypeKey] as? UInt,
      let type = AVAudioSession.InterruptionType(rawValue: raw)
    else { return }
    DispatchQueue.main.async {
      self.mediaChannel?.invokeMethod("audioInterruption", arguments: type == .began)
    }
  }
}

// Keep the OAuth return inside the initiating scene, even when a host such as
// LiveContainer owns the process and cannot route the guest's URL scheme.
private final class GoogleSignInSession: NSObject, ASWebAuthenticationPresentationContextProviding {
  let attempt: UUID
  private let url: URL
  private let window: UIWindow
  private var reply: FlutterResult?
  private var session: ASWebAuthenticationSession?

  init?(_ argument: Any?, window: UIWindow, result: @escaping FlutterResult) {
    guard let raw = argument as? String, let url = URL(string: raw),
          url.scheme == "https", url.host?.isEmpty == false, url.user == nil, url.password == nil,
          url.path == "/auth/v1/authorize", url.fragment == nil,
          let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
          fields.filter({ $0.name == "provider" }).map(\.value) == ["google"],
          fields.filter({ $0.name == "redirect_to" }).count == 1,
          let target = fields.first(where: { $0.name == "redirect_to" })?.value,
          let redirect = URLComponents(string: target),
          redirect.scheme == "mirushin", redirect.host == "id-auth", redirect.path == "/callback",
          redirect.user == nil, redirect.password == nil, redirect.port == nil, redirect.fragment == nil,
          let items = redirect.queryItems, items.count == 1, items[0].name == "attempt",
          let value = items[0].value, let id = UUID(uuidString: value) else { return nil }
    self.attempt = id
    self.url = url
    self.window = window
    self.reply = result
  }

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    window
  }

  func start(onFinish: @escaping () -> Void) {
    let handler: ASWebAuthenticationSession.CompletionHandler = { [weak self] callback, error in
      let canceled = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
      DispatchQueue.main.async {
        guard let self, let reply = self.reply else { return }
        self.reply = nil
        onFinish()
        // MirushinIdClient checks the exact route, attempt and PKCE response.
        if let callback {
          reply(callback.absoluteString)
        } else {
          let code = canceled ? "challenge_canceled" : "challenge_unavailable"
          reply(FlutterError(code: code, message: nil, details: nil))
        }
      }
    }
    let auth: ASWebAuthenticationSession
    if #available(iOS 17.4, *) {
      auth = ASWebAuthenticationSession(url: url, callback: .customScheme("mirushin"), completionHandler: handler)
    } else {
      auth = ASWebAuthenticationSession(url: url, callbackURLScheme: "mirushin", completionHandler: handler)
    }
    session = auth
    auth.presentationContextProvider = self
    if !auth.start() { handler(nil, nil) }
  }

  func cancel() {
    let pending = reply
    reply = nil
    session?.cancel()
    pending?(FlutterError(code: "challenge_canceled", message: nil, details: nil))
  }
}

// MARK: - Decoder-only seek thumbnail bridge

@_cdecl("mirushin_seek_thumbnail_decode")
public func mirushinSeekThumbnailDecode(
  _ input: UnsafePointer<CChar>?,
  _ httpHeaders: UnsafePointer<CChar>?,
  _ targetMs: Int64,
  _ targetWidth: Int32,
  _ rgba: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?,
  _ rgbaLength: UnsafeMutablePointer<Int32>?,
  _ width: UnsafeMutablePointer<Int32>?,
  _ height: UnsafeMutablePointer<Int32>?,
  _ decodedMs: UnsafeMutablePointer<Int64>?,
  _ error: UnsafeMutablePointer<CChar>?,
  _ errorCapacity: Int32
) -> Int32 {
  guard
    let input = input,
    let rgba = rgba,
    let rgbaLength = rgbaLength,
    let width = width,
    let height = height,
    let decodedMs = decodedMs
  else { return -1 }
  rgba.pointee = nil
  rgbaLength.pointee = 0
  width.pointee = 0
  height.pointee = 0
  decodedMs.pointee = -1

  let value = String(cString: input)
  let url = value.contains("://")
    ? URL(string: value)
    : URL(fileURLWithPath: value)
  guard let url = url else {
    mirushinWriteThumbnailError("Invalid thumbnail input.", error, errorCapacity)
    return -2
  }

  do {
    let headers = mirushinThumbnailHeaders(httpHeaders)
    let options: [String: Any]? = headers.isEmpty
      ? nil
      : ["AVURLAssetHTTPHeaderFieldsKey": headers]
    let asset = options == nil
      ? AVURLAsset(url: url)
      : AVURLAsset(url: url, options: options)
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.requestedTimeToleranceBefore = CMTime(seconds: 0.25, preferredTimescale: 600)
    generator.requestedTimeToleranceAfter = CMTime(seconds: 0.25, preferredTimescale: 600)
    var actual = CMTime.zero
    let image = try generator.copyCGImage(
      at: CMTime(seconds: Double(max(0, targetMs)) / 1000.0, preferredTimescale: 600),
      actualTime: &actual
    )
    let outputWidth = max(1, Int(targetWidth))
    let outputHeight = max(1, Int((Double(image.height) * Double(outputWidth) / Double(image.width)).rounded()))
    let byteCount = outputWidth * outputHeight * 4
    guard let pixels = malloc(byteCount)?.bindMemory(to: UInt8.self, capacity: byteCount) else {
      mirushinWriteThumbnailError("Allocate thumbnail pixels failed.", error, errorCapacity)
      return -3
    }
    guard
      let context = CGContext(
        data: pixels,
        width: outputWidth,
        height: outputHeight,
        bitsPerComponent: 8,
        bytesPerRow: outputWidth * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      )
    else {
      free(pixels)
      mirushinWriteThumbnailError("Create thumbnail scaler failed.", error, errorCapacity)
      return -4
    }
    context.translateBy(x: 0, y: CGFloat(outputHeight))
    context.scaleBy(x: 1, y: -1)
    context.draw(image, in: CGRect(x: 0, y: 0, width: outputWidth, height: outputHeight))
    rgba.pointee = pixels
    rgbaLength.pointee = Int32(byteCount)
    width.pointee = Int32(outputWidth)
    height.pointee = Int32(outputHeight)
    let seconds = CMTimeGetSeconds(actual)
    decodedMs.pointee = seconds.isFinite ? Int64((seconds * 1000).rounded()) : targetMs
    return 0
  } catch let caughtError {
    _ = caughtError
    mirushinWriteThumbnailError("AVFoundation thumbnail decode failed.", error, errorCapacity)
    return -5
  }
}

@_cdecl("mirushin_seek_thumbnail_free")
public func mirushinSeekThumbnailFree(_ data: UnsafeMutablePointer<UInt8>?) {
  free(data)
}

private func mirushinWriteThumbnailError(
  _ message: String,
  _ output: UnsafeMutablePointer<CChar>?,
  _ capacity: Int32
) {
  guard let output = output, capacity > 0 else { return }
  let bytes = Array(message.utf8CString.prefix(Int(capacity) - 1)) + [0]
  bytes.withUnsafeBufferPointer { buffer in
    output.update(from: buffer.baseAddress!, count: buffer.count)
  }
}

private func mirushinThumbnailHeaders(
  _ input: UnsafePointer<CChar>?
) -> [String: String] {
  guard let input = input else { return [:] }
  var headers: [String: String] = [:]
  for line in String(cString: input).components(separatedBy: "\r\n") {
    guard let colon = line.firstIndex(of: ":") else { continue }
    let name = line[..<colon].trimmingCharacters(in: .whitespaces)
    let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
    if !name.isEmpty { headers[name] = value }
  }
  return headers
}

private final class MiruShinThumbnailSession {
  private let lock = NSLock()
  private var cancelled = false
  private var generator: AVAssetImageGenerator?

  func resetCancellation() {
    lock.lock()
    cancelled = false
    lock.unlock()
  }

  func cancel() {
    lock.lock()
    cancelled = true
    let current = generator
    lock.unlock()
    current?.cancelAllCGImageGeneration()
  }

  func configure(_ value: AVAssetImageGenerator) {
    lock.lock()
    generator = value
    lock.unlock()
  }

  func state() -> (AVAssetImageGenerator?, Bool) {
    lock.lock()
    defer { lock.unlock() }
    return (generator, cancelled)
  }
}

@_cdecl("mirushin_avfoundation_seek_thumbnail_session_create")
func mirushinSeekThumbnailSessionCreate() -> UnsafeMutableRawPointer? {
  Unmanaged.passRetained(MiruShinThumbnailSession()).toOpaque()
}

private func mirushinThumbnailSession(
  _ pointer: UnsafeMutableRawPointer?
) -> MiruShinThumbnailSession? {
  guard let pointer = pointer else { return nil }
  return Unmanaged<MiruShinThumbnailSession>.fromOpaque(pointer)
    .takeUnretainedValue()
}

@_cdecl("mirushin_avfoundation_seek_thumbnail_session_reset_cancel")
func mirushinSeekThumbnailSessionResetCancel(_ pointer: UnsafeMutableRawPointer?) {
  mirushinThumbnailSession(pointer)?.resetCancellation()
}

@_cdecl("mirushin_avfoundation_seek_thumbnail_session_cancel")
func mirushinSeekThumbnailSessionCancel(_ pointer: UnsafeMutableRawPointer?) {
  mirushinThumbnailSession(pointer)?.cancel()
}

@_cdecl("mirushin_avfoundation_seek_thumbnail_session_open")
func mirushinSeekThumbnailSessionOpen(
  _ pointer: UnsafeMutableRawPointer?,
  _ input: UnsafePointer<CChar>?,
  _ httpHeaders: UnsafePointer<CChar>?,
  _ error: UnsafeMutablePointer<CChar>?,
  _ errorCapacity: Int32
) -> Int32 {
  guard let session = mirushinThumbnailSession(pointer), let input = input else {
    return -1
  }
  let value = String(cString: input)
  let url = value.contains("://") ? URL(string: value) : URL(fileURLWithPath: value)
  guard let url = url else {
    mirushinWriteThumbnailError("Invalid thumbnail input.", error, errorCapacity)
    return -10
  }
  let headers = mirushinThumbnailHeaders(httpHeaders)
  let options: [String: Any]? = headers.isEmpty
    ? nil
    : ["AVURLAssetHTTPHeaderFieldsKey": headers]
  let asset = options == nil
    ? AVURLAsset(url: url)
    : AVURLAsset(url: url, options: options)
  let generator = AVAssetImageGenerator(asset: asset)
  generator.appliesPreferredTrackTransform = true
  generator.requestedTimeToleranceBefore = CMTime(seconds: 1.5, preferredTimescale: 600)
  generator.requestedTimeToleranceAfter = CMTime(seconds: 0.25, preferredTimescale: 600)
  session.configure(generator)
  return 0
}

@_cdecl("mirushin_avfoundation_seek_thumbnail_session_decode")
func mirushinSeekThumbnailSessionDecode(
  _ pointer: UnsafeMutableRawPointer?,
  _ targetMs: Int64,
  _ targetWidth: Int32,
  _ rgba: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?,
  _ rgbaLength: UnsafeMutablePointer<Int32>?,
  _ width: UnsafeMutablePointer<Int32>?,
  _ height: UnsafeMutablePointer<Int32>?,
  _ decodedMs: UnsafeMutablePointer<Int64>?,
  _ codedWidth: UnsafeMutablePointer<Int32>?,
  _ codedHeight: UnsafeMutablePointer<Int32>?,
  _ sarNum: UnsafeMutablePointer<Int32>?,
  _ sarDen: UnsafeMutablePointer<Int32>?,
  _ rotationDegrees: UnsafeMutablePointer<Int32>?,
  _ displayAspectRatio: UnsafeMutablePointer<Double>?,
  _ error: UnsafeMutablePointer<CChar>?,
  _ errorCapacity: Int32
) -> Int32 {
  guard
    let session = mirushinThumbnailSession(pointer),
    let rgba = rgba,
    let rgbaLength = rgbaLength,
    let width = width,
    let height = height,
    let decodedMs = decodedMs,
    let codedWidth = codedWidth,
    let codedHeight = codedHeight,
    let sarNum = sarNum,
    let sarDen = sarDen,
    let rotationDegrees = rotationDegrees,
    let displayAspectRatio = displayAspectRatio
  else { return -1 }
  rgba.pointee = nil
  rgbaLength.pointee = 0
  let state = session.state()
  guard !state.1 else { return -20 }
  guard let generator = state.0 else { return -10 }
  do {
    var actual = CMTime.zero
    let image = try generator.copyCGImage(
      at: CMTime(seconds: Double(max(0, targetMs)) / 1000.0, preferredTimescale: 600),
      actualTime: &actual
    )
    guard !session.state().1 else { return -20 }
    let outputWidth = max(1, Int(targetWidth))
    let outputHeight = max(
      1,
      Int((Double(image.height) * Double(outputWidth) / Double(image.width)).rounded())
    )
    let byteCount = outputWidth * outputHeight * 4
    guard let pixels = malloc(byteCount)?.bindMemory(to: UInt8.self, capacity: byteCount) else {
      return -16
    }
    guard let context = CGContext(
      data: pixels,
      width: outputWidth,
      height: outputHeight,
      bitsPerComponent: 8,
      bytesPerRow: outputWidth * 4,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
      free(pixels)
      return -16
    }
    context.translateBy(x: 0, y: CGFloat(outputHeight))
    context.scaleBy(x: 1, y: -1)
    context.draw(image, in: CGRect(x: 0, y: 0, width: outputWidth, height: outputHeight))
    rgba.pointee = pixels
    rgbaLength.pointee = Int32(byteCount)
    width.pointee = Int32(outputWidth)
    height.pointee = Int32(outputHeight)
    let seconds = CMTimeGetSeconds(actual)
    decodedMs.pointee = seconds.isFinite ? Int64((seconds * 1000).rounded()) : targetMs
    codedWidth.pointee = Int32(image.width)
    codedHeight.pointee = Int32(image.height)
    sarNum.pointee = 1
    sarDen.pointee = 1
    rotationDegrees.pointee = 0
    displayAspectRatio.pointee = Double(image.width) / Double(image.height)
    return 0
  } catch let caughtError {
    _ = caughtError
    if session.state().1 { return -20 }
    mirushinWriteThumbnailError("AVFoundation thumbnail decode failed.", error, errorCapacity)
    return -15
  }
}

@_cdecl("mirushin_avfoundation_seek_thumbnail_session_destroy")
func mirushinSeekThumbnailSessionDestroy(_ pointer: UnsafeMutableRawPointer?) {
  guard let pointer = pointer else { return }
  let session = Unmanaged<MiruShinThumbnailSession>.fromOpaque(pointer)
  session.takeUnretainedValue().cancel()
  session.release()
}

@_cdecl("mirushin_seek_thumbnail_output_size")
public func mirushinSeekThumbnailOutputSize(
  _ codedWidth: Int32,
  _ codedHeight: Int32,
  _ sarNum: Int32,
  _ sarDen: Int32,
  _ rotationDegrees: Int32,
  _ targetWidth: Int32,
  _ outputWidth: UnsafeMutablePointer<Int32>?,
  _ outputHeight: UnsafeMutablePointer<Int32>?,
  _ displayAspectRatio: UnsafeMutablePointer<Double>?
) -> Int32 {
  guard
    codedWidth > 0,
    codedHeight > 0,
    targetWidth > 0,
    let outputWidth = outputWidth,
    let outputHeight = outputHeight,
    let displayAspectRatio = displayAspectRatio
  else { return -1 }
  let numerator = sarNum > 0 ? sarNum : 1
  let denominator = sarDen > 0 ? sarDen : 1
  var aspect = Double(codedWidth) * Double(numerator)
    / (Double(codedHeight) * Double(denominator))
  let rotation = ((rotationDegrees % 360) + 360) % 360
  if rotation == 90 || rotation == 270 { aspect = 1 / aspect }
  guard aspect.isFinite, aspect > 0.01, aspect <= 100 else { return -1 }
  let resultHeight = max(1, Int((Double(targetWidth) / aspect).rounded()))
  guard resultHeight <= 1440 else { return -1 }
  outputWidth.pointee = targetWidth
  outputHeight.pointee = Int32(resultHeight)
  displayAspectRatio.pointee = aspect
  return 0
}

// MARK: - MiruShinAVPlayerViewController

final class MiruShinAVPlayerViewController: AVPlayerViewController {
  weak var channel: FlutterMethodChannel?
  var onDismissed: ((MiruShinAVPlayerViewController) -> Void)?
  var pipActive = false
  var didReachEnd = false
  var didSendTerminalEvent = false
  var pipRestoreInFlight = false
  var didRestoreFromPip = false
  var desiredRate: Float = 1.0
  var programmaticSeekInFlight = false

  var statusObserver: NSKeyValueObservation?
  var rateObserver: NSKeyValueObservation?
  var timeObserverToken: Any?
  var endObserver: NSObjectProtocol?
  var failureObserver: NSObjectProtocol?
  var playbackWatchdog: Timer?
  var sessionId = 0

  deinit {
    // AVKit aborts when `player` is replaced while the controller deallocates.
    stopPlayback()
  }

  func cleanupForRelease() {
    stopPlayback()
    player = nil
    channel = nil
    onDismissed = nil
  }

  private func stopPlayback() {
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
    statusObserver?.invalidate()
    statusObserver = nil
    rateObserver?.invalidate()
    rateObserver = nil
    if let eo = endObserver {
      NotificationCenter.default.removeObserver(eo)
      endObserver = nil
    }
    player?.pause()
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    // PiP triggers a dismissal callback that must be ignored.
    if pipActive { return }
    if didReachEnd || didSendTerminalEvent { return }
    let actuallyDismissing = isBeingDismissed || view.window == nil
    guard actuallyDismissing, let player = player else { return }

    let posMs = CMTimeGetSeconds(player.currentTime()) * 1000.0
    let durMs = CMTimeGetSeconds(player.currentItem?.duration ?? .zero) * 1000.0
    didSendTerminalEvent = true
    channel?.invokeMethod("dismissed", arguments: [
      "sessionId": sessionId,
      "positionMs": posMs.isFinite ? posMs : 0.0,
      "durationMs": durMs.isFinite ? durMs : 0.0,
      "wasPlaying": player.rate > 0,
    ])
    onDismissed?(self)
  }

  /// Makes `rate` the speed that the system play buttons return to. Without it
  /// play in Picture in Picture falls back to 1x.
  func selectRate(_ rate: Float) {
    desiredRate = rate
    guard #available(iOS 16.0, *) else { return }
    var available = speeds
    let speed = available.first { $0.rate == rate }
      ?? AVPlaybackSpeed(rate: rate, localizedName: "\(rate)×")
    if !available.contains(speed) {
      // The system order depends on the device, so keep its direction.
      let ascending = (available.first?.rate ?? 0) <= (available.last?.rate ?? 0)
      available.append(speed)
      speeds = available.sorted { ascending ? $0.rate < $1.rate : $0.rate > $1.rate }
    }
    selectSpeed(speed)
  }

  override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
    return [.landscapeLeft, .landscapeRight, .portrait]
  }

  override var prefersHomeIndicatorAutoHidden: Bool { true }
}

// MARK: - NativePlayerCoordinator

final class NativePlayerCoordinator: NSObject, AVPlayerViewControllerDelegate {
  private let channel: FlutterMethodChannel
  private weak var appDelegate: AppDelegate?
  private var currentVC: MiruShinAVPlayerViewController?

  init(channel: FlutterMethodChannel, appDelegate: AppDelegate) {
    self.channel = channel
    self.appDelegate = appDelegate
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

  private func rootVC() -> UIViewController? {
    if let win = appDelegate?.window { return win.rootViewController }
    if #available(iOS 15.0, *) {
      return UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .first?.keyWindow?.rootViewController
    }
    return UIApplication.shared.windows.first?.rootViewController
  }

  private func handlePresent(call: FlutterMethodCall, result: FlutterResult) {
    guard currentVC == nil else {
      result(FlutterError(code: "ALREADY_ACTIVE", message: "Native player already active", details: nil))
      return
    }
    guard
      let args    = call.arguments as? [String: Any],
      let urlStr  = args["url"] as? String,
      let url     = URL(string: urlStr),
      let root    = rootVC()
    else {
      result(FlutterError(code: "BAD_ARGS", message: "Missing url or root VC", details: nil))
      return
    }

    let posMs           = (args["positionMs"]    as? Double) ?? 0.0
    let playbackRate    = Float((args["playbackRate"] as? Double) ?? 1.0)
    let volume          = min(max(Float((args["volume"] as? Double) ?? 1.0), 0.0), 1.0)
    let wasPlaying      = (args["wasPlaying"]    as? Bool)   ?? true
    let title           = (args["title"]         as? String) ?? ""
    let headers         = args["headers"]        as? [String: String]
    let openingStartMs  = args["openingStartMs"] as? Double
    let openingEndMs    = args["openingEndMs"]   as? Double
    let endingStartMs   = args["endingStartMs"]  as? Double
    let endingEndMs     = args["endingEndMs"]    as? Double
    let autoSkipOpening = (args["autoSkipOpening"] as? Bool) ?? false
    let autoSkipEnding  = (args["autoSkipEnding"]  as? Bool) ?? false

    // Build asset, injecting HTTP headers when present.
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

    let vc        = MiruShinAVPlayerViewController()
    vc.sessionId  = (args["sessionId"] as? Int) ?? 0
    vc.player     = player
    vc.title      = title
    vc.channel    = channel
    vc.delegate   = self
    vc.modalPresentationStyle = .fullScreen
    vc.allowsPictureInPicturePlayback = true
    if #available(iOS 14.2, *) {
      vc.canStartPictureInPictureAutomaticallyFromInline = true
    }
    vc.entersFullScreenWhenPlaybackBegins = true
    // We handle dismissal ourselves so we control the event timing.
    vc.exitsFullScreenWhenPlaybackEnds = false
    vc.desiredRate = playbackRate
    vc.onDismissed = { [weak self] dismissedVC in
      guard let self = self else { return }
      if let active = self.currentVC, active === dismissedVC {
        self.currentVC = nil
      }
      dismissedVC.cleanupForRelease()
    }
    currentVC = vc

    // Track non-zero rate so skip/stall resume preserves user intent.
    vc.rateObserver = player.observe(\.rate, options: [.new]) { [weak vc] p, _ in
      guard let vc = vc else { return }
      if p.rate > 0 { vc.desiredRate = p.rate }
    }

    // Periodic observer: auto-skip OP/ED with millisecond precision.
    if autoSkipOpening || autoSkipEnding {
      var didSkipOpening = false
      var didSkipEnding  = false
      let token = player.addPeriodicTimeObserver(
        forInterval: CMTime(seconds: 0.25, preferredTimescale: 600),
        queue: .main
      ) { [weak vc] time in
        guard let vc = vc, !vc.programmaticSeekInFlight else { return }
        let ms = CMTimeGetSeconds(time) * 1000.0

        func seekAndResume(toMs target: Double) {
          vc.programmaticSeekInFlight = true
          let t = CMTime(seconds: target / 1000.0, preferredTimescale: 600)
          let r = (vc.player?.rate ?? 0) > 0 ? (vc.player?.rate ?? vc.desiredRate) : vc.desiredRate
          vc.player?.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            vc.programmaticSeekInFlight = false
            if r > 0 { vc.player?.playImmediately(atRate: r) }
          }
        }

        if autoSkipOpening, let s = openingStartMs, let e = openingEndMs,
           !didSkipOpening, ms >= s && ms < e {
          didSkipOpening = true
          seekAndResume(toMs: e)
        }
        if autoSkipEnding, let s = endingStartMs, let e = endingEndMs,
           !didSkipEnding, ms >= s && ms < e {
          didSkipEnding = true
          seekAndResume(toMs: e)
        }
      }
      vc.timeObserverToken = token
    }

    var lastPositionMs = posMs
    var lastAdvance = ProcessInfo.processInfo.systemUptime
    var playbackStarted = !wasPlaying && posMs <= 0
    let failPlayback: () -> Void = { [weak self, weak vc, weak player] in
      guard let self = self, let vc = vc, let player = player,
            self.currentVC === vc, !vc.didSendTerminalEvent else { return }
      let resume = playbackStarted
        ? player.timeControlStatus != .paused
        : wasPlaying
      let duration = CMTimeGetSeconds(player.currentItem?.duration ?? .zero) * 1000
      vc.didReachEnd = true
      vc.didSendTerminalEvent = true
      vc.playbackWatchdog?.invalidate()
      player.pause()
      self.channel.invokeMethod("failed", arguments: [
        "sessionId": vc.sessionId,
        "positionMs": lastPositionMs,
        "durationMs": duration.isFinite ? duration : 0,
        "wasPlaying": resume,
      ])
      if vc.pipActive {
        vc.allowsPictureInPicturePlayback = false
      } else {
        self.currentVC = nil
        vc.dismiss(animated: true)
        vc.cleanupForRelease()
      }
    }
    vc.failureObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemFailedToPlayToEndTime, object: item, queue: .main
    ) { _ in failPlayback() }
    vc.playbackWatchdog = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak vc, weak player] timer in
      guard let vc = vc, let player = player, !vc.didSendTerminalEvent else {
        timer.invalidate(); return
      }
      let now = ProcessInfo.processInfo.systemUptime
      let status = player.currentItem?.status
      let position = CMTimeGetSeconds(player.currentTime()) * 1000
      if status == .failed { failPlayback(); return }
      if position.isFinite && abs(position - lastPositionMs) >= 250 &&
          (playbackStarted || abs(position - posMs) < 2000) {
        lastPositionMs = position
        lastAdvance = now
        playbackStarted = true
      }
      if status == .readyToPlay && !vc.programmaticSeekInFlight &&
          player.timeControlStatus == .paused && (playbackStarted || !wasPlaying) {
        lastAdvance = now
      }
      if now - lastAdvance >= 15 { failPlayback() }
    }
    // End-of-episode notification (2 s tolerance to avoid false triggers).
    let endObs = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime,
      object: item,
      queue: .main
    ) { [weak self, weak vc] _ in
      guard let self = self, let vc = vc else { return }
      let posMs2 = CMTimeGetSeconds(player.currentTime()) * 1000.0
      let durMs2 = CMTimeGetSeconds(player.currentItem?.duration ?? .zero) * 1000.0
      // Ignore spurious end signals that fire well before the real end.
      if durMs2.isFinite && durMs2 > 0 && posMs2 < durMs2 - 2000.0 {
        failPlayback()
        return
      }
      guard !vc.didSendTerminalEvent else { return }
      vc.didReachEnd = true
      vc.didSendTerminalEvent = true
      self.channel.invokeMethod("completed", arguments: [
        "sessionId": vc.sessionId,
        "positionMs": posMs2.isFinite ? posMs2 : 0.0,
        "durationMs": durMs2.isFinite ? durMs2 : 0.0,
      ])
      if vc.pipActive {
        // Finishing while in PiP: the controller has already been auto-dismissed
        // from the view hierarchy, so `currentVC` is the only strong reference
        // keeping it alive. Releasing it now would deallocate the controller
        // mid-PiP and crash. Instead, request the PiP session to stop; the
        // controller stays retained until `didStopPictureInPicture` fires, where
        // we release it safely (see below).
        player.pause()
        vc.allowsPictureInPicturePlayback = false
      } else {
        self.currentVC = nil
        if vc.presentingViewController != nil {
          vc.dismiss(animated: true)
        }
      }
    }
    vc.endObserver = endObs

    // Present and seek/play once the item is ready.
    root.present(vc, animated: true) { [weak vc] in
      guard let vc = vc else { return }

      let startPlayback = { [weak vc] in
        guard let vc = vc, !vc.didSendTerminalEvent else { return }
        // Above 2x AVPlayer drops most frames unless the item can fast forward.
        let rate = item.canPlayFastForward ? playbackRate : min(playbackRate, 2.0)
        vc.selectRate(rate)
        if posMs > 0 {
          vc.programmaticSeekInFlight = true
          player.seek(
            to: CMTime(seconds: posMs / 1000.0, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
          ) { finished in
            vc.programmaticSeekInFlight = false
            if finished && !vc.didSendTerminalEvent && wasPlaying {
              player.playImmediately(atRate: rate)
            }
          }
        } else {
          if wasPlaying { player.playImmediately(atRate: rate) }
        }
      }

      if item.status == .readyToPlay {
        startPlayback()
      } else {
        vc.statusObserver = item.observe(\.status, options: [.new]) { _, _ in
          if item.status == .readyToPlay {
            DispatchQueue.main.async {
              startPlayback()
              vc.statusObserver?.invalidate()
              vc.statusObserver = nil
            }
          }
        }
      }
    }

    result(nil)
  }

  // MARK: - AVPlayerViewControllerDelegate (PiP lifecycle)

  func playerViewControllerShouldAutomaticallyDismissAtPictureInPictureStart(
    _ playerViewController: AVPlayerViewController
  ) -> Bool {
    if let vc = playerViewController as? MiruShinAVPlayerViewController {
      vc.pipActive = true
      vc.didRestoreFromPip = false
    }
    return true
  }

  func playerViewControllerWillStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
    if let vc = playerViewController as? MiruShinAVPlayerViewController {
      vc.pipActive = true
      vc.didRestoreFromPip = false
    }
  }

  func playerViewControllerDidStartPictureInPicture(_ playerViewController: AVPlayerViewController) {
    if let vc = playerViewController as? MiruShinAVPlayerViewController {
      vc.pipActive = true
      vc.didRestoreFromPip = false
    }
  }

  func playerViewControllerWillStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
    (playerViewController as? MiruShinAVPlayerViewController)?.pipActive = false
  }

  func playerViewControllerDidStopPictureInPicture(_ playerViewController: AVPlayerViewController) {
    guard let vc = playerViewController as? MiruShinAVPlayerViewController else { return }
    vc.pipActive = false

    // The episode finished during PiP (we stopped the session from the
    // end-of-episode observer). The window is closing now, so it is finally safe
    // to drop our strong reference and tear the player down. The Dart side has
    // already advanced to the next episode via the "completed" event.
    if vc.didReachEnd {
      if let active = self.currentVC, active === vc {
        self.currentVC = nil
      }
      vc.cleanupForRelease()
      return
    }

    // Re-arm PiP so it can be started AGAIN after returning to fullscreen.
    // After the first auto-dismiss + re-present cycle AVPlayerViewController
    // leaves its internal PiP controller stale, so the PiP button silently
    // stops working on the second attempt unless we toggle the capability off
    // and back on. Only do this when the player is still on screen (a restore),
    // never when PiP was simply closed.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak vc] in
      guard let vc = vc, vc.player != nil, vc.presentingViewController != nil else { return }
      vc.allowsPictureInPicturePlayback = false
      DispatchQueue.main.async {
        guard vc.player != nil, vc.presentingViewController != nil else { return }
        vc.allowsPictureInPicturePlayback = true
      }
    }

    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self, vc] in
      guard let self = self else { return }
      if vc.didReachEnd || vc.didSendTerminalEvent || vc.pipRestoreInFlight || vc.didRestoreFromPip { return }
      self.emitDismissed(vc, wasPlaying: false, pause: true)
      vc.cleanupForRelease()
    }
  }

  // Restore native player UI when user exits PiP (unless episode already ended).
  func playerViewController(
    _ playerViewController: AVPlayerViewController,
    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
  ) {
    guard let vc = playerViewController as? MiruShinAVPlayerViewController else {
      completionHandler(false); return
    }
    // Don't re-present if the episode already completed during PiP.
    if vc.didReachEnd || vc.didSendTerminalEvent { completionHandler(true); return }
    // The player is already on screen.
    if vc.presentingViewController != nil {
      vc.didRestoreFromPip = true
      completionHandler(true)
      return
    }

    guard let root = rootVC() else { completionHandler(false); return }

    vc.pipRestoreInFlight = true
    root.present(vc, animated: true) { [weak self] in
      guard let self = self else { return }
      let posMs = CMTimeGetSeconds(vc.player?.currentTime() ?? .zero) * 1000.0
      let durMs = CMTimeGetSeconds(vc.player?.currentItem?.duration ?? .zero) * 1000.0
      self.channel.invokeMethod("pipRestored", arguments: [
        "sessionId": vc.sessionId,
        "positionMs": posMs.isFinite ? posMs : 0.0,
        "durationMs": durMs.isFinite ? durMs : 0.0,
      ])
      vc.didRestoreFromPip = true
      vc.pipRestoreInFlight = false
      completionHandler(true)
    }
  }

  private func emitDismissed(
    _ vc: MiruShinAVPlayerViewController,
    wasPlaying: Bool,
    pause: Bool
  ) {
    guard !vc.didReachEnd && !vc.didSendTerminalEvent else { return }
    if pause { vc.player?.pause() }
    let posMs = CMTimeGetSeconds(vc.player?.currentTime() ?? .zero) * 1000.0
    let durMs = CMTimeGetSeconds(vc.player?.currentItem?.duration ?? .zero) * 1000.0
    vc.didSendTerminalEvent = true
    channel.invokeMethod("dismissed", arguments: [
      "sessionId": vc.sessionId,
      "positionMs": posMs.isFinite ? posMs : 0.0,
      "durationMs": durMs.isFinite ? durMs : 0.0,
      "wasPlaying": wasPlaying,
    ])
    if let active = currentVC, active === vc {
      currentVC = nil
    }
  }
}
