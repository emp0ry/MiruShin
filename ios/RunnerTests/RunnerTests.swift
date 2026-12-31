import AVKit
import XCTest

@testable import Runner

class RunnerTests: XCTestCase {

  func testPlayKeepsTheChosenSpeedInTheSystemPlayer() throws {
    guard #available(iOS 16.0, *) else { throw XCTSkip("Needs AVPlayer.defaultRate") }
    for rate: Float in [0.25, 1, 1.5, 1.75, 2.5] {
      let controller = MiruShinAVPlayerViewController()
      let player = AVPlayer()
      controller.player = player

      controller.selectRate(rate)
      player.play()

      XCTAssertEqual(player.defaultRate, rate)
      XCTAssertEqual(player.rate, rate)
      XCTAssertEqual(controller.selectedSpeed?.rate, rate)
      XCTAssertEqual(controller.speeds.filter { $0.rate == rate }.count, 1)
    }
  }
}

final class IosUpdateBridgeTests: XCTestCase {
  @MainActor
  func testManagedDistributorsAndProfilesReturnNoSignals() async {
    for source in ["appStore", "testFlight", "marketplace", "web", "other", "unknown"] {
      let value = IosUpdateBridge.detect(
        independent: !["other", "unknown"].contains(source), distributor: source)
      XCTAssertEqual(value["distributor"] as? String, source)
      XCTAssertEqual(value["evidence"] as? [String], [])
      XCTAssertEqual(value["available"] as? [String], [])
      XCTAssertEqual((value["os"] as? String)?.split(separator: ".").count, 3)
    }
  }

  #if MIRUSHIN_INDEPENDENT_IOS
  private let original = "com.emp0ry.mirushin"

  func testEvidenceOnlyChecksOwnBundleMarkersAndExactGeneratedSchemes() {
    let url = URL(fileURLWithPath: "/container/Runner.app")
    let effective = original + ".TEAM"
    var paths = [String]()
    let signals = IosUpdateBridge.evidence(
      info: [
        "ALTBundleIdentifier": original,
        "CFBundleURLTypes": [
          ["CFBundleURLSchemes": ["altstore-" + original, "sidestore-" + effective]],
        ],
      ], identifier: effective, bundleURL: url, liveEnvironment: true
    ) { path in
      paths.append(path)
      return true
    }
    XCTAssertEqual(paths, [
      "/container/Runner.app/LCAppInfo.plist", "/container/_TrollStore", "/container/_TrollStoreLite",
    ])
    XCTAssertEqual(Set(signals), [
      "lcEnvironment", "lcBundle", "trollStore", "trollStoreLite", "altIdentifier", "altStore",
      "sideStore", "renamed",
    ])
    let wrong = IosUpdateBridge.evidence(
      info: [
        "ALTBundleIdentifier": effective,
        "CFBundleURLTypes": [
          ["CFBundleURLSchemes": ["altstore-" + effective, "sidestore-" + original]],
        ],
      ], identifier: effective, bundleURL: url, liveEnvironment: false, readable: { _ in false })
    XCTAssertEqual(wrong, ["renamed"])
  }

  func testAvailabilityOnlyQueriesDeclaredInstallersAndDoesNotIdentifyAnOwner() {
    var queried = [String]()
    let available = IosUpdateBridge.available(
      declared: ["discord", "apple-magnifier", "sidestore", "untrusted"]
    ) { url in
      queried.append(url.scheme ?? "")
      return url.scheme == "apple-magnifier"
    }
    XCTAssertEqual(queried, ["sidestore", "apple-magnifier"])
    XCTAssertEqual(available, ["apple-magnifier"])
    XCTAssertTrue(IosUpdateBridge.evidence(
      info: [:], identifier: original, bundleURL: URL(fileURLWithPath: "/container/Runner.app"),
      liveEnvironment: false, readable: { _ in false }).isEmpty)
  }

  private func validate(
    app: [String: Any] = [:], widget: [String: Any] = [:], expected: [String: Any] = [:],
    installedVersion: String = "3.9.9", installedBuild: String = "240", family: Int = 1
  ) throws -> Int {
    var info: [String: Any] = [
      "CFBundleIdentifier": original, "CFBundlePackageType": "APPL",
      "CFBundleShortVersionString": "3.10.0", "CFBundleVersion": "241",
      "MiruShinAppGroup": "group." + original, "MinimumOSVersion": "15.1",
      "CFBundleSupportedPlatforms": ["iPhoneOS"], "UIDeviceFamily": [1, 2],
      "UIRequiredDeviceCapabilities": ["arm64"],
    ]
    let appData = try PropertyListSerialization.data(
      fromPropertyList: info.merging(app) { _, new in new }, format: .binary, options: 0)
    info["CFBundleIdentifier"] = original + ".widgets"
    info["CFBundlePackageType"] = "XPC!"
    info["NSExtension"] = ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"]
    let widgetData = try PropertyListSerialization.data(
      fromPropertyList: info.merging(widget) { _, new in new }, format: .xml, options: 0)
    return try IosUpdateBridge.validate(
      appData: appData, widgetData: widgetData,
      expected: ["version": "3.10.0", "build": 241, "minimum": "15.1"].merging(expected) { _, new in new },
      installed: ["CFBundleShortVersionString": installedVersion, "CFBundleVersion": installedBuild],
      os: "18.6.0", family: family)
  }

  func testOnlyNewerMatchingVersionsAndBuildsPass() throws {
    XCTAssertEqual(try validate(family: 2), 241)
    XCTAssertEqual(try validate(expected: ["build": NSNull(), "minimum": NSNull()]), 241)
    XCTAssertEqual(try validate(installedVersion: "3.10.0"), 241)
    XCTAssertThrowsError(try validate(installedVersion: "3.10.0", installedBuild: "241"))
    XCTAssertThrowsError(try validate(installedVersion: "3.10.0", installedBuild: "242"))
    XCTAssertThrowsError(try validate(installedVersion: "3.11.0"))
    XCTAssertThrowsError(try validate(installedBuild: "invalid"))
    XCTAssertThrowsError(try validate(expected: ["version": "4.0.0"]))
    XCTAssertThrowsError(try validate(expected: ["build": 242]))
    XCTAssertThrowsError(try validate(expected: ["minimum": "15.0"]))
    for invalid in ["0", "-1", "2.1", "+241", "9223372036854775808"] {
      XCTAssertThrowsError(try validate(
        app: ["CFBundleVersion": invalid], widget: ["CFBundleVersion": invalid],
        expected: ["build": NSNull()]))
    }
  }

  func testRejectsForeignOrInconsistentAppAndWidget() {
    let invalid: [[String: Any]] = [
      ["CFBundleIdentifier": "foreign.app"], ["MiruShinAppGroup": "group.other"],
      ["CFBundleShortVersionString": "3.11.0"], ["CFBundleVersion": "242"],
      ["CFBundleSupportedPlatforms": ["iPhoneSimulator"]], ["MinimumOSVersion": "15.x"],
    ]
    for changes in invalid {
      XCTAssertThrowsError(try validate(app: changes)) {
        XCTAssertEqual($0 as? IosUpdateBridge.ValidationError, .invalid)
      }
      XCTAssertThrowsError(try validate(widget: changes)) {
        XCTAssertEqual($0 as? IosUpdateBridge.ValidationError, .invalid)
      }
    }
    XCTAssertThrowsError(try validate(widget: [
      "NSExtension": ["NSExtensionPointIdentifier": "com.apple.other-extension"],
    ]))
    XCTAssertThrowsError(try IosUpdateBridge.validate(
      appData: Data([0, 1, 2]), widgetData: Data(), expected: [:], installed: [:],
      os: "18.6.0", family: 1)) {
      XCTAssertEqual($0 as? IosUpdateBridge.ValidationError, .invalid)
    }
  }

  func testRejectsUnsupportedOSArchitectureAndDeviceFamily() throws {
    XCTAssertEqual(try validate(widget: ["MinimumOSVersion": "19.0"]), 241)
    for changes: [String: Any] in [
      ["MinimumOSVersion": "18.6.1"], ["UIRequiredDeviceCapabilities": ["armv7"]],
      ["UIDeviceFamily": [1]],
    ] {
      XCTAssertThrowsError(try validate(app: changes, expected: ["minimum": NSNull()], family: 2)) {
        XCTAssertEqual($0 as? IosUpdateBridge.ValidationError, .incompatible)
      }
      if changes["MinimumOSVersion"] != nil { continue }
      XCTAssertThrowsError(try validate(widget: changes, family: 2)) {
        XCTAssertEqual($0 as? IosUpdateBridge.ValidationError, .incompatible)
      }
    }
  }
  #endif
}
