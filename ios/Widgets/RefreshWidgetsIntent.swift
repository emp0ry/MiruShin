import AppIntents
import Foundation
#if os(macOS)
import AppKit
#endif

@available(iOS 17.0, macOS 14.0, *)
struct RefreshWidgetsIntent: AppIntent {
  static let title: LocalizedStringResource = "Refresh widgets"
  static let isDiscoverable = false
  static let openAppWhenRun = false

  #if os(iOS)
  // Only the app installs this handler. Account access stays out of the extension.
  @MainActor static var refresh: (() async -> Bool)?

  #if compiler(>=6.2)
  // Start in the app process in the background. We never request a UI transition.
  @available(iOS 26.0, *)
  static var supportedModes: IntentModes { .foreground(.dynamic) }
  #endif
  #if compiler(>=6.4)
  @available(iOS 27.0, *)
  static var allowedExecutionTargets: IntentExecutionTargets { .main }
  #endif
  #endif

  @MainActor
  func perform() async throws -> some IntentResult {
    #if os(iOS)
    _ = await Self.refresh?()
    #else
    await refreshDesktop()
    #endif
    return .result()
  }

  #if os(macOS)
  @MainActor
  private func refreshDesktop() async {
    // The extension sandbox need not be able to read the host's Info.plist.
    let suffix = ".widgets"
    guard let bundleID = Bundle.main.bundleIdentifier, bundleID.hasSuffix(suffix) else { return }
    let id = String(bundleID.dropLast(suffix.count))

    if NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty {
      // Only the containing installation may start a new process.
      let widget = Bundle.main.bundleURL.resolvingSymlinksInPath()
      let apps = NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id)
      guard let app = apps.first(where: {
        $0.appendingPathComponent("Contents/PlugIns/MiruShinWidgets.appex", isDirectory: true)
          .resolvingSymlinksInPath().path == widget.path
      }) else { return }
      let configuration = NSWorkspace.OpenConfiguration()
      configuration.activates = false
      configuration.hides = true
      configuration.addsToRecentItems = false
      configuration.promptsUserIfNeeded = false
      configuration.allowsRunningApplicationSubstitution = false
      guard let launched = try? await NSWorkspace.shared.openApplication(at: app, configuration: configuration),
            launched.bundleIdentifier == id,
            launched.bundleURL?.resolvingSymlinksInPath().path == app.resolvingSymlinksInPath().path
      else { return }
      // Launch Services can reply before the host's nib registers the
      // refresh observer. A slow launch still publishes via the normal bridge.
      for _ in 0..<40 {
        if launched.isFinishedLaunching || launched.isTerminated { break }
        try? await Task.sleep(nanoseconds: 50_000_000)
      }
    }
    // The live Flutter session selects its own account. Its successful write
    // updates the timeline, even when startup outlasts the widget interaction.
    DistributedNotificationCenter.default().postNotificationName(
      .init(id + ".widgets.refresh"), object: nil, userInfo: nil, deliverImmediately: true)
  }
  #endif
}
