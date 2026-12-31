import Flutter
import UIKit
#if canImport(MarketplaceKit) && !targetEnvironment(simulator)
import MarketplaceKit
#endif

enum IosUpdateBridge {
  @MainActor
  static func register(with messenger: FlutterBinaryMessenger) {
    FlutterMethodChannel(name: "mirushin/ios_update", binaryMessenger: messenger)
      .setMethodCallHandler { call, result in
        switch call.method {
        case "detect":
          Task { @MainActor in
            let source = await distributor()
            result(detect(independent: call.arguments as? Bool == true, distributor: source))
          }
        #if MIRUSHIN_INDEPENDENT_IOS
        case "validate":
          do {
            guard let arguments = call.arguments as? [String: Any],
                  let app = arguments["app"] as? FlutterStandardTypedData, app.elementSize == 1,
                  let widget = arguments["widget"] as? FlutterStandardTypedData, widget.elementSize == 1
            else { throw ValidationError.invalid }
            let build = try validate(
              appData: app.data, widgetData: widget.data, expected: arguments,
              installed: Bundle.main.infoDictionary ?? [:],
              os: osVersion, family: UIDevice.current.userInterfaceIdiom == .pad ? 2 : 1)
            result(build)
          } catch {
            let code = (error as? ValidationError ?? .invalid).rawValue
            result(FlutterError(code: code, message: nil, details: nil))
          }
        #endif
        default: result(FlutterMethodNotImplemented)
        }
      }
  }

  private static var osVersion: String {
    let os = ProcessInfo.processInfo.operatingSystemVersion
    return "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
  }

  private static func distributor() async -> String {
    #if canImport(MarketplaceKit) && !targetEnvironment(simulator)
    if #available(iOS 17.4, *) {
      guard let source = try? await AppDistributor.current else { return "unknown" }
      switch source {
      case .appStore: return "appStore"
      case .testFlight: return "testFlight"
      case .marketplace: return "marketplace"
      case .other: return "other"
      default:
        if #available(iOS 17.5, *) {
          if case .web = source { return "web" }
        }
      }
    }
    #endif
    return "unknown"
  }

  @MainActor
  static func detect(independent: Bool, distributor: String) -> [String: Any] {
    var response: [String: Any] = [
      "os": osVersion, "distributor": distributor, "evidence": [String](), "available": [String](),
    ]
    #if MIRUSHIN_INDEPENDENT_IOS
    if independent && (distributor == "other" || distributor == "unknown") {
      let bundle = Bundle.main
      let info = bundle.infoDictionary ?? [:]
      response["evidence"] = evidence(
        info: info, identifier: bundle.bundleIdentifier, bundleURL: bundle.bundleURL,
        liveEnvironment: getenv("LC_HOME_PATH") != nil,
        readable: FileManager.default.isReadableFile(atPath:))
      response["available"] = available(
        declared: info["LSApplicationQueriesSchemes"] as? [String] ?? [],
        canOpen: UIApplication.shared.canOpenURL)
    }
    #endif
    return response
  }

  #if MIRUSHIN_INDEPENDENT_IOS
  private static let original = "com.emp0ry.mirushin"

  // Only check fixed markers for this copy. Never enumerate a parent directory
  // or send bundle identifiers, environment values or paths over the channel.
  static func evidence(
    info: [String: Any], identifier: String?, bundleURL: URL,
    liveEnvironment: Bool, readable: (String) -> Bool
  ) -> [String] {
    var signals: [String] = []
    if liveEnvironment { signals.append("lcEnvironment") }
    if readable(bundleURL.appendingPathComponent("LCAppInfo.plist").path) {
      signals.append("lcBundle")
    }
    let parent = bundleURL.deletingLastPathComponent()
    if readable(parent.appendingPathComponent("_TrollStore").path) { signals.append("trollStore") }
    if readable(parent.appendingPathComponent("_TrollStoreLite").path) {
      signals.append("trollStoreLite")
    }
    let types = info["CFBundleURLTypes"] as? [[String: Any]] ?? []
    let schemes = types.flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }
      .map { $0.lowercased() }
    if schemes.contains("altstore-" + original) { signals.append("altStore") }
    if info["ALTBundleIdentifier"] as? String == original { signals.append("altIdentifier") }
    if let identifier, !identifier.isEmpty {
      if schemes.contains("sidestore-" + identifier.lowercased()) { signals.append("sideStore") }
      if identifier != original { signals.append("renamed") }
    }
    return signals
  }

  // A URL handler (in particular Apple's Magnifier) isn't evidence of ownership.
  static func available(declared: [String], canOpen: (URL) -> Bool) -> [String] {
    ["altstore", "altstore-classic", "sidestore", "livecontainer", "apple-magnifier", "feather"]
      .filter { scheme in
        guard declared.contains(scheme), let url = URL(string: scheme + "://") else { return false }
        return canOpen(url)
      }
  }

  enum ValidationError: String, Error {
    case invalid = "invalid_ipa"
    case incompatible = "incompatible_ios"
  }

  // Dart verifies the IPA digest and passes just the two bounded Info.plist entries.
  static func validate(
    appData: Data, widgetData: Data, expected: [String: Any],
    installed: [String: Any], os: String, family: Int
  ) throws -> Int {
    let app = try plist(appData)
    let widget = try plist(widgetData)
    guard app["CFBundleIdentifier"] as? String == original,
          widget["CFBundleIdentifier"] as? String == original + ".widgets",
          app["CFBundlePackageType"] as? String == "APPL",
          widget["CFBundlePackageType"] as? String == "XPC!",
          let extensionInfo = widget["NSExtension"] as? [String: Any],
          extensionInfo["NSExtensionPointIdentifier"] as? String == "com.apple.widgetkit-extension",
          let version = expected["version"] as? String,
          app["CFBundleShortVersionString"] as? String == version,
          widget["CFBundleShortVersionString"] as? String == version,
          let build = positiveBuild(app["CFBundleVersion"]),
          positiveBuild(widget["CFBundleVersion"]) == build,
          let currentBuild = positiveBuild(installed["CFBundleVersion"])
    else { throw ValidationError.invalid }

    if let value = expected["build"], !(value is NSNull) {
      guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
            number.stringValue == String(build) else { throw ValidationError.invalid }
    }
    if let value = expected["minimum"], !(value is NSNull) {
      guard let minimum = value as? String, app["MinimumOSVersion"] as? String == minimum
      else { throw ValidationError.invalid }
    }

    let next = try components(version)
    let current = try components(installed["CFBundleShortVersionString"])
    guard next > current || (next == current && build > currentBuild)
    else { throw ValidationError.invalid }

    let running = try components(os, system: true)
    for (index, bundle) in [app, widget].enumerated() {
      guard bundle["MiruShinAppGroup"] as? String == "group." + original,
            bundle["CFBundleSupportedPlatforms"] as? [String] == ["iPhoneOS"],
            let capabilities = bundle["UIRequiredDeviceCapabilities"] as? [String],
            let families = bundle["UIDeviceFamily"] as? [Int]
      else { throw ValidationError.invalid }
      let minimum = try components(bundle["MinimumOSVersion"], system: true)
      // The widget is optional on older iOS releases. The application itself
      // determines whether this device can install the package.
      guard (index == 1 || minimum <= running), families.contains(family), capabilities.contains("arm64")
      else { throw ValidationError.incompatible }
    }
    return build
  }

  private static func plist(_ data: Data) throws -> [String: Any] {
    guard data.count <= 256 * 1024,
          let info = try? PropertyListSerialization.propertyList(
            from: data, options: [], format: nil) as? [String: Any]
    else { throw ValidationError.invalid }
    return info
  }

  private static func positiveBuild(_ value: Any?) -> Int? {
    guard let raw = value as? String, let number = Int(raw), number > 0,
          String(number) == raw else { return nil }
    return number
  }

  private static func components(_ value: Any?, system: Bool = false) throws -> (Int, Int, Int) {
    guard let raw = value as? String else { throw ValidationError.invalid }
    let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 3 || (system && parts.count == 2) else { throw ValidationError.invalid }
    let numbers = try parts.map { part -> Int in
      guard let number = Int(part), number >= 0, String(number) == part
      else { throw ValidationError.invalid }
      return number
    }
    guard numbers.contains(where: { $0 > 0 }) else { throw ValidationError.invalid }
    return (numbers[0], numbers[1], numbers.count == 3 ? numbers[2] : 0)
  }
  #endif
}
