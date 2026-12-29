#if os(macOS)
import FlutterMacOS
#else
import Flutter
#endif
import WidgetKit

enum HomeWidgetBridge {
  // Keep saves and clears ordered, with compression and disk access off the UI thread.
  private static let queue = DispatchQueue(label: "mirushin.widgets", qos: .utility)

  static func register(with messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: "mirushin/widgets", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        switch call.method {
        #if os(macOS)
        case "supported":
          if #available(macOS 14.0, *),
             let host = Bundle.main.bundleIdentifier,
             let url = Bundle.main.builtInPlugInsURL?.appendingPathComponent("MiruShinWidgets.appex"),
             let widget = Bundle(url: url), widget.bundleIdentifier == host + ".widgets" {
            result(true)
          } else {
            result(false)
          }
        #endif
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
            guard let url = WidgetSnapshot.fileURL,
                  let snapshot = try? WidgetSnapshot(json: json, images: images.mapValues(\.data)),
                  let changed = try? snapshot.replace(at: url) else {
              DispatchQueue.main.async { result(false) }
              return
            }
            DispatchQueue.main.async {
              let kinds = force ? changed.union(snapshot.widgets.keys) : changed
              for kind in kinds { WidgetCenter.shared.reloadTimelines(ofKind: kind) }
              result(true)
            }
          }
        default:
          result(FlutterMethodNotImplemented)
        }
      }
  }
}
