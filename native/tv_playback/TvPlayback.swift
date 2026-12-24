import AVFoundation
import AVKit
#if os(iOS)
import Flutter
import UIKit
#else
import Cocoa
import FlutterMacOS
#endif

/// Finds Chromecasts and plays over AirPlay. The iOS and macOS apps share it.
final class TvPlayback {
  private static var shared: TvPlayback?

  private let devices = CastSearch()
  private let airPlay: AirPlayPlayer
  private let keeper = Keeper()

  #if os(iOS)
  typealias HostView = UIView
  #else
  typealias HostView = NSView
  #endif

  static func register(messenger: FlutterBinaryMessenger, view: @escaping () -> HostView?) {
    shared = TvPlayback(messenger: messenger, view: view)
  }

  private init(messenger: FlutterBinaryMessenger, view: @escaping () -> HostView?) {
    airPlay = AirPlayPlayer(view: view)
    FlutterEventChannel(name: "mirushin/tv/devices", binaryMessenger: messenger)
      .setStreamHandler(devices)
    FlutterEventChannel(name: "mirushin/tv/airplay/events", binaryMessenger: messenger)
      .setStreamHandler(airPlay)
    FlutterMethodChannel(name: "mirushin/tv/airplay", binaryMessenger: messenger)
      .setMethodCallHandler { [airPlay] call, result in airPlay.handle(call, result) }
    FlutterMethodChannel(name: "mirushin/tv", binaryMessenger: messenger)
      .setMethodCallHandler { [keeper] call, result in
        let args = call.arguments as? [String: Any]
        switch call.method {
        case "hold": keeper.set(args?["awake"] as? Bool == true)
        case "release": keeper.set(false)
        default: return result(FlutterMethodNotImplemented)
        }
        result(nil)
      }
  }
}

/// Lists Chromecasts through Bonjour, the only search Apple allows without a
/// special entitlement.
private final class CastSearch: NSObject, FlutterStreamHandler, NetServiceBrowserDelegate,
  NetServiceDelegate
{
  private var sink: FlutterEventSink?
  private var browser: NetServiceBrowser?
  private var services: [NetService] = []

  func onListen(withArguments _: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    stop()
    sink = events
    let browser = NetServiceBrowser()
    browser.delegate = self
    browser.searchForServices(ofType: "_googlecast._tcp.", inDomain: "local.")
    self.browser = browser
    return nil
  }

  func onCancel(withArguments _: Any?) -> FlutterError? {
    stop()
    return nil
  }

  private func stop() {
    browser?.delegate = nil
    browser?.stop()
    browser = nil
    for service in services {
      service.delegate = nil
      service.stop()
    }
    services = []
    sink = nil
  }

  func netServiceBrowser(_: NetServiceBrowser, didFind service: NetService, moreComing _: Bool) {
    services.append(service)
    service.delegate = self
    service.resolve(withTimeout: 10)
  }

  func netServiceBrowser(_: NetServiceBrowser, didRemove service: NetService, moreComing _: Bool) {
    services.removeAll { $0 == service }
    publish()
  }

  func netServiceBrowser(_: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
    sink?(FlutterError(code: "search", message: "\(errorDict)", details: nil))
  }

  func netServiceDidResolveAddress(_: NetService) { publish() }

  private func publish() {
    sink?(
      services.compactMap { service -> [String: Any]? in
        guard let host = Self.address(of: service) else { return nil }
        var details: [String: String] = [:]
        if let data = service.txtRecordData() {
          for (key, value) in NetService.dictionary(fromTXTRecord: data) {
            details[key] = String(decoding: value, as: UTF8.self)
          }
        }
        return ["name": service.name, "host": host, "port": service.port, "details": details]
      })
  }

  private static func address(of service: NetService) -> String? {
    for data in service.addresses ?? [] {
      var name = [CChar](repeating: 0, count: Int(NI_MAXHOST))
      let found = data.withUnsafeBytes { raw -> Bool in
        guard let address = raw.bindMemory(to: sockaddr.self).baseAddress,
          address.pointee.sa_family == sa_family_t(AF_INET)
        else { return false }
        return getnameinfo(
          address, socklen_t(data.count), &name, socklen_t(name.count), nil, 0, NI_NUMERICHOST) == 0
      }
      if found { return String(cString: name) }
    }
    return nil
  }
}

/// One system player that shows its video on the chosen AirPlay device.
private final class AirPlayPlayer: NSObject, FlutterStreamHandler, AVRoutePickerViewDelegate {
  private static let readyTime: TimeInterval = 30
  // An Apple TV that wakes up needs a few seconds before it takes the video.
  private static let routeTime: TimeInterval = 10

  private let view: () -> TvPlayback.HostView?
  private let picker = AVRoutePickerView(frame: .zero)
  private var sink: FlutterEventSink?
  private var player: AVPlayer?
  private var observers: [NSKeyValueObservation] = []
  private var endObserver: NSObjectProtocol?
  private var timer: Timer?

  private var id = 0
  private var opening: FlutterResult?
  private var openedAt = Date()
  private var readyAt: Date?
  private var start = CMTime.zero
  private var seeking = false
  private var wantsSubtitles = false
  private var wantsPlay = false
  private var rate: Float = 1
  private var completed = false
  private var commandAt = Date.distantPast
  private var inactiveSince: Date?

  init(view: @escaping () -> TvPlayback.HostView?) {
    self.view = view
    super.init()
    picker.delegate = self
    #if os(iOS)
    picker.prioritizesVideoDevices = true
    NotificationCenter.default.addObserver(
      self, selector: #selector(routeChanged),
      name: AVAudioSession.routeChangeNotification, object: nil)
    #endif
  }

  func onListen(withArguments _: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    sink = events
    return nil
  }

  func onCancel(withArguments _: Any?) -> FlutterError? {
    sink = nil
    return nil
  }

  func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "pick": return pick(args["url"] as? String, result)
    case "open": return open(args, result)
    case "play": play()
    case "pause":
      wantsPlay = false
      commandAt = Date()
      player?.pause()
    case "seek":
      return seek(Self.time(args["position"]), result)
    case "rate":
      rate = (args["rate"] as? NSNumber)?.floatValue ?? 1
      commandAt = Date()
      if wantsPlay, opening == nil { player?.rate = rate }
    case "close": close()
    case "leave":
      close()
      player = nil
      #if os(macOS)
      picker.player = nil
      #endif
    default: return result(FlutterMethodNotImplemented)
    }
    result(nil)
  }

  // MARK: Choosing a device

  private func pick(_ url: String?, _ result: @escaping FlutterResult) {
    guard let host = view() else {
      return result(FlutterError(code: "window", message: nil, details: nil))
    }
    #if os(macOS)
    // The menu of a Mac belongs to a player and stays empty until it has a
    // video.
    if let url = url.flatMap(URL.init(string:)), player?.isExternalPlaybackActive != true {
      let player = self.player ?? makePlayer()
      player.replaceCurrentItem(with: AVPlayerItem(url: url))
      picker.player = player
    }
    let top = host.isFlipped ? 44 : host.bounds.height - 60
    #else
    let top = host.safeAreaInsets.top + 24
    #endif
    // The menu opens next to this view, which itself stays invisible.
    picker.frame = CGRect(x: host.bounds.width - 140, y: top, width: 24, height: 24)
    if picker.superview !== host { host.addSubview(picker) }
    #if os(iOS)
    picker.alpha = 0.02
    picker.isUserInteractionEnabled = false
    host.sendSubviewToBack(picker)
    guard let button = Self.button(in: picker) as? UIButton else {
      return result(FlutterError(code: "picker", message: nil, details: nil))
    }
    button.sendActions(for: .touchUpInside)
    #else
    picker.alphaValue = 0.02
    picker.layoutSubtreeIfNeeded()
    guard let button = Self.button(in: picker) as? NSButton else {
      return result(FlutterError(code: "picker", message: nil, details: nil))
    }
    button.performClick(nil)
    #endif
    result(nil)
  }

  private static func button(in view: TvPlayback.HostView) -> TvPlayback.HostView? {
    #if os(iOS)
    if view is UIButton { return view }
    #else
    if view is NSButton { return view }
    #endif
    for child in view.subviews {
      if let found = button(in: child) { return found }
    }
    return nil
  }

  func routePickerViewDidEndPresentingRoutes(_ picker: AVRoutePickerView) {
    // The choice takes a moment to arrive.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
      picker.removeFromSuperview()
      self?.publishRoute()
    }
  }

  #if os(iOS)
  private static var output: AVAudioSessionPortDescription? {
    AVAudioSession.sharedInstance().currentRoute.outputs.first { $0.portType == .airPlay }
  }

  @objc private func routeChanged() {
    DispatchQueue.main.async { [weak self] in self?.publishRoute() }
  }

  private var routed: Bool { Self.output != nil }
  private var routeName: String { Self.output?.portName ?? "" }
  #else
  private var routed: Bool { player?.isExternalPlaybackActive == true }
  // macOS does not tell which device it is.
  private var routeName: String { "" }
  #endif

  private func publishRoute() {
    sink?(["type": "route", "active": routed, "name": routeName])
  }

  // MARK: Playing

  private func makePlayer() -> AVPlayer {
    let player = AVPlayer()
    player.allowsExternalPlayback = true
    player.actionAtItemEnd = .pause
    #if os(iOS)
    player.usesExternalPlaybackWhileExternalScreenIsActive = true
    #endif
    observers = [
      player.observe(\.isExternalPlaybackActive) { [weak self] _, _ in
        DispatchQueue.main.async { self?.externalChanged() }
      }
    ]
    self.player = player
    return player
  }

  private func externalChanged() {
    #if os(macOS)
    // Between two videos the Mac reports no device for a moment.
    if routed { publishRoute() }
    #endif
    tick()
  }

  private func open(_ args: [String: Any], _ result: @escaping FlutterResult) {
    guard let url = (args["url"] as? String).flatMap(URL.init(string:)) else {
      return result(FlutterError(code: "failed", message: "Bad address", details: nil))
    }
    finishOpening("left")
    id = args["id"] as? Int ?? 0
    opening = result
    openedAt = Date()
    readyAt = nil
    inactiveSince = nil
    completed = false
    start = Self.time(args["position"])
    wantsPlay = args["playing"] as? Bool == true
    wantsSubtitles = args["subtitles"] as? Bool == true
    rate = (args["rate"] as? NSNumber)?.floatValue ?? 1

    let player = self.player ?? makePlayer()
    player.appliesMediaSelectionCriteriaAutomatically = false
    let item = AVPlayerItem(url: url)
    item.audioTimePitchAlgorithm = .timeDomain
    #if os(iOS)
    try? AVAudioSession.sharedInstance().setActive(true)
    if #available(iOS 12.2, *) {
      item.externalMetadata = [
        Self.metadata(.commonIdentifierTitle, args["title"]),
        Self.metadata(.iTunesMetadataTrackSubTitle, args["subtitle"]),
      ].compactMap { $0 }
    }
    #endif
    if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    endObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
    ) { [weak self] _ in
      self?.completed = true
      self?.wantsPlay = false
      self?.tick()
    }
    // Nothing may be heard here before the device has taken the video.
    player.isMuted = true
    player.replaceCurrentItem(with: item)
    timer?.invalidate()
    let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.tick() }
    RunLoop.main.add(timer, forMode: .common)
    self.timer = timer
  }

  private func tick() {
    guard let player, let item = player.currentItem, timer != nil else { return }
    if opening != nil { return continueOpening(player, item) }
    if item.status == .failed {
      timer?.invalidate()
      timer = nil
      sink?(["type": "status", "id": id, "error": true])
      return
    }
    #if os(macOS)
    if routed {
      inactiveSince = nil
    } else if let since = inactiveSince {
      if Date().timeIntervalSince(since) > 3 {
        close()
        return publishRoute()
      }
    } else {
      inactiveSince = Date()
    }
    #endif
    publishStatus(player, item)
  }

  private func continueOpening(_ player: AVPlayer, _ item: AVPlayerItem) {
    switch item.status {
    case .failed:
      finishOpening("failed", item.error)
    case .readyToPlay:
      guard let readyAt else {
        readyAt = Date()
        chooseSubtitles(item)
        let begin = { [weak self] in
          guard let self, self.opening != nil else { return }
          // Some devices take the video only once it moves.
          player.play()
        }
        if start > .zero {
          item.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            DispatchQueue.main.async(execute: begin)
          }
        } else {
          begin()
        }
        return
      }
      if player.isExternalPlaybackActive {
        player.isMuted = false
        commandAt = Date()
        if wantsPlay { player.rate = rate } else { player.pause() }
        finishOpening(nil)
      } else if Date().timeIntervalSince(readyAt) > Self.routeTime {
        // A speaker takes the sound but never the video.
        finishOpening(routed ? "sound" : "left")
      }
    default:
      if Date().timeIntervalSince(openedAt) > Self.readyTime { finishOpening("failed") }
    }
  }

  private func finishOpening(_ code: String?, _ error: Error? = nil) {
    guard let result = opening else { return }
    opening = nil
    if let code {
      close()
      result(FlutterError(code: code, message: error?.localizedDescription, details: nil))
    } else {
      result(nil)
      tick()
    }
  }

  private func chooseSubtitles(_ item: AVPlayerItem) {
    guard let group = item.asset.mediaSelectionGroup(forMediaCharacteristic: .legible) else { return }
    item.select(wantsSubtitles ? group.options.first : nil, in: group)
  }

  private func publishStatus(_ player: AVPlayer, _ item: AVPlayerItem) {
    var status: [String: Any] = [
      "type": "status",
      "id": id,
      "duration": Self.milliseconds(item.duration),
      "width": item.presentationSize.width,
      "height": item.presentationSize.height,
      "buffering": player.timeControlStatus == .waitingToPlayAtSpecifiedRate,
      "completed": completed,
    ]
    if !seeking { status["position"] = Self.milliseconds(player.currentTime()) }
    // Right after a command the player may still tell the state before it.
    if Date().timeIntervalSince(commandAt) > 0.8 {
      status["playing"] = player.timeControlStatus != .paused
    }
    sink?(status)
  }

  private func play() {
    wantsPlay = true
    commandAt = Date()
    guard let player, opening == nil else { return }
    if completed {
      completed = false
      player.seek(to: .zero) { [weak self] _ in
        DispatchQueue.main.async { self?.resume() }
      }
    } else {
      resume()
    }
  }

  private func resume() {
    if wantsPlay { player?.rate = rate }
  }

  private func seek(_ position: CMTime, _ result: @escaping FlutterResult) {
    guard let player, opening == nil else { return result(nil) }
    completed = false
    seeking = true
    commandAt = Date()
    let near = CMTime(seconds: 0.5, preferredTimescale: 600)
    player.seek(to: position, toleranceBefore: near, toleranceAfter: near) { [weak self] finished in
      DispatchQueue.main.async {
        if finished { self?.seeking = false }
        self?.resume()
        result(nil)
      }
    }
  }

  private func close() {
    if opening != nil { return finishOpening("left") }
    timer?.invalidate()
    timer = nil
    seeking = false
    wantsPlay = false
    if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    endObserver = nil
    player?.pause()
    player?.replaceCurrentItem(with: nil)
  }

  private static func time(_ value: Any?) -> CMTime {
    CMTime(value: (value as? NSNumber)?.int64Value ?? 0, timescale: 1000)
  }

  private static func milliseconds(_ time: CMTime) -> Int {
    time.isNumeric ? Int(time.seconds * 1000) : 0
  }

  #if os(iOS)
  private static func metadata(_ identifier: AVMetadataIdentifier, _ value: Any?) -> AVMetadataItem? {
    guard let text = value as? String, !text.isEmpty else { return nil }
    let item = AVMutableMetadataItem()
    item.identifier = identifier
    item.value = text as NSString
    item.extendedLanguageTag = "und"
    return item
  }
  #endif
}

#if os(iOS)
/// iOS stops an app behind a locked screen unless it plays sound. A Chromecast
/// reads the video through this app, so the app has to stay.
private final class Keeper {
  private var player: AVAudioPlayer?
  private var observer: NSObjectProtocol?

  func set(_ on: Bool) {
    guard on != (player != nil) else { return }
    if let observer { NotificationCenter.default.removeObserver(observer) }
    observer = nil
    player?.stop()
    player = nil
    guard on, let player = try? AVAudioPlayer(data: Self.second) else { return }
    self.player = player
    player.numberOfLoops = -1
    resume()
    observer = NotificationCenter.default.addObserver(
      forName: AVAudioSession.interruptionNotification, object: nil, queue: .main
    ) { [weak self] note in
      let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
      if type == AVAudioSession.InterruptionType.ended.rawValue { self?.resume() }
    }
  }

  private func resume() {
    try? AVAudioSession.sharedInstance().setActive(true)
    player?.play()
  }

  /// A second of silence as a WAV file.
  private static let second: Data = {
    let rate: UInt32 = 8000
    var data = Data("RIFF".utf8)
    func add<T: FixedWidthInteger>(_ value: T) {
      withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
    add(UInt32(36) + rate * 2)
    data.append(contentsOf: "WAVEfmt ".utf8)
    add(UInt32(16))
    add(UInt16(1))
    add(UInt16(1))
    add(rate)
    add(rate * 2)
    add(UInt16(2))
    add(UInt16(16))
    data.append(contentsOf: "data".utf8)
    add(rate * 2)
    data.append(Data(count: Int(rate) * 2))
    return data
  }()
}
#else
/// A Mac slows an app down behind other windows and goes to sleep by itself.
/// Neither may happen while a TV reads the video through it.
private final class Keeper {
  private var activity: NSObjectProtocol?

  func set(_ on: Bool) {
    guard on != (activity != nil) else { return }
    if let activity { ProcessInfo.processInfo.endActivity(activity) }
    activity = on
      ? ProcessInfo.processInfo.beginActivity(
        options: .userInitiated, reason: "Playing a video on a TV") : nil
  }
}
#endif
