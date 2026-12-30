#if os(macOS)
import FlutterMacOS
#else
import AppIntents
import Flutter
import flutter_secure_storage_darwin
import shared_preferences_foundation
import sqflite_darwin

// On iOS 17–18 WidgetKit routes this intent to the app process. The
// conformance is unavailable to app extensions. A foreground transition
// would require a separate request, which this action never makes.
@available(iOS 17.0, *)
@available(*, deprecated)
extension RefreshWidgetsIntent: ForegroundContinuableIntent {}
#endif
import WidgetKit

@MainActor
enum HomeWidgetBridge {
  // Keep saves and clears ordered, with compression and disk access off the UI thread.
  private static let queue = DispatchQueue(label: "mirushin.widgets", qos: .utility)
  private static var session: FlutterMethodChannel?
  private static var running: Refresh?
  #if os(macOS)
  private static var observer: NSObjectProtocol?
  // Static properties are lazy. Initializing to now() on first comparison
  // would put the deadline just after the tap that triggered it.
  private static var nextRequest = DispatchTime(uptimeNanoseconds: 0)
  #endif

  static func register(with messenger: FlutterBinaryMessenger) {
    #if os(macOS)
    if #available(macOS 14.0, *), observer == nil, let id = Bundle.main.bundleIdentifier {
      // Treat the notification as an untrusted, rate-limited signal. All data
      // and account selection come from the current Flutter session.
      observer = DistributedNotificationCenter.default().addObserver(
        forName: .init(id + ".widgets.refresh"), object: nil, queue: .main
      ) { _ in
        Task { @MainActor in
          guard DispatchTime.now() >= nextRequest, running == nil else { return }
          nextRequest = .now() + 3
          _ = await refresh()
        }
      }
    }
    #else
    // A newly connected Flutter scene takes ownership of the account.
    if let running, running.engine != nil { finish(running, success: false) }
    #endif
    session = bind(messenger)
  }

  private final class Refresh {
    var waiters = [CheckedContinuation<Bool, Never>]()
    // The main actor can hand control back to a foreground scene while the
    // storage queue is still encoding a headless snapshot.
    private let lock = NSLock()
    private var ended = false
    var isCurrent: Bool { lock.withLock { !ended } }
    func invalidate() { lock.withLock { ended = true } }
    #if os(iOS)
    var engine: FlutterEngine?
    #endif
  }

  static func refresh() async -> Bool {
    // Join concurrent taps and wait for the write before WidgetKit reloads.
    await withCheckedContinuation { completion in
      if let running {
        running.waiters.append(completion)
        return
      }
      let request = Refresh()
      running = request
      request.waiters.append(completion)
      DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak request] in
        if let request { finish(request, success: false) }
      }
      if let session {
        session.invokeMethod("refresh", arguments: nil) { value in
          finish(request, success: value as? Bool == true)
        }
        return
      }
      #if os(iOS)
      // A background-only launch has no scene. Register only the storage
      // plugins used by the headless entry point, never the visual plugins.
      let engine = FlutterEngine(name: "mirushin.widget.refresh")
      request.engine = engine
      guard engine.run(withEntrypoint: "refreshHomeWidgets"),
            let preferences = engine.registrar(forPlugin: "SharedPreferencesPlugin"),
            let storage = engine.registrar(forPlugin: "FlutterSecureStorageDarwinPlugin"),
            let sqlite = engine.registrar(forPlugin: "SqflitePlugin")
      else { return finish(request, success: false) }
      SharedPreferencesPlugin.register(with: preferences)
      FlutterSecureStorageDarwinPlugin.register(with: storage)
      SqflitePlugin.register(with: sqlite)
      _ = bind(engine.binaryMessenger, background: request)
      #else
      finish(request, success: false)
      #endif
    }
  }

  private static func finish(_ request: Refresh, success: Bool) {
    guard running === request else { return }
    request.invalidate()
    running = nil
    #if os(iOS)
    request.engine?.destroyContext()
    request.engine = nil
    #endif
    for waiter in request.waiters { waiter.resume(returning: success) }
    request.waiters.removeAll()
  }

  private static func bind(_ messenger: FlutterBinaryMessenger, background: Refresh? = nil)
    -> FlutterMethodChannel {
    let channel = FlutterMethodChannel(name: "mirushin/widgets", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      if let background, running !== background { return result(false) }
      #if os(iOS)
      if call.method == "complete" {
        guard let background else { return result(FlutterMethodNotImplemented) }
        result(nil)
        DispatchQueue.main.async { finish(background, success: call.arguments as? Bool == true) }
        return
      }
      #elseif os(macOS)
      if call.method == "supported" {
        if #available(macOS 14.0, *),
           let host = Bundle.main.bundleIdentifier,
           let url = Bundle.main.builtInPlugInsURL?.appendingPathComponent("MiruShinWidgets.appex"),
           let widget = Bundle(url: url), widget.bundleIdentifier == host + ".widgets" {
          result(true)
        } else {
          result(false)
        }
        return
      }
      #endif
      switch call.method {
      case "active":
        guard #available(iOS 15.0, macOS 14.0, *) else { return result([String]()) }
        WidgetCenter.shared.getCurrentConfigurations { response in
          DispatchQueue.main.async {
            switch response {
            case .success(let installed):
              result(Array(Set(installed.map(\.kind))).sorted())
            case .failure:
              result(FlutterError(code: "widgets_unavailable", message: nil, details: nil))
            }
          }
        }
      case "update":
        guard #available(iOS 15.0, macOS 14.0, *),
              let args = call.arguments as? [String: Any],
              let json = args["json"] as? String else { return result(false) }
        let force = args["force"] as? Bool == true
        let images = args["images"] as? [String: FlutterStandardTypedData] ?? [:]
        queue.async {
          guard background?.isCurrent != false else { return }
          guard let url = WidgetSnapshot.fileURL,
                let snapshot = try? WidgetSnapshot(json: json, images: images.mapValues(\.data)),
                let changed = try? snapshot.replace(at: url, current: { background?.isCurrent != false }) else {
            DispatchQueue.main.async {
              if background?.isCurrent != false { result(false) }
            }
            return
          }
          DispatchQueue.main.async {
            guard background?.isCurrent != false else { return }
            let kinds = force ? changed.union(snapshot.widgets.keys) : changed
            for kind in kinds { WidgetCenter.shared.reloadTimelines(ofKind: kind) }
            result(true)
          }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    return channel
  }
}
