import Foundation
#if os(macOS)
import Darwin
#endif

enum WidgetKind: String, CaseIterable {
  case watch, read, schedule, updates, library, shortcuts, stats, animeStats, mangaStats
  case activity, history, streak, feed, weekly, character
  case favouriteAnime, favouriteManga, favouriteStaff, favouriteStudio
  case countdown
}

struct WidgetItem: Codable, Equatable {
  let title, subtitle, detail, link, image: String
  let progress: Double
  let time: Int

  var date: Date { Date(timeIntervalSince1970: Double(time)) }
}

struct WidgetMetric: Codable, Equatable {
  let value, label: String
}

struct WidgetContent: Codable, Equatable {
  let title, empty, link, theme: String
  var items: [WidgetItem]
  let days: [Int]
  var asOf: Int? = nil
  let metrics: [WidgetMetric]
  var background: String? = nil
  var color: Int? = nil
  var cacheKey: String? = nil
  var fallbackKey: String? = nil

  var usesArtwork: Bool { background != "solid" && background != "transparent" }
  var solidRGB: Int? {
    guard background == "solid" else { return nil }
    guard let color, (0...0xFFFFFF).contains(color) else { return 0x191933 }
    return color
  }
}

// One atomic, protected file. Image IDs are dictionary keys, never file paths.
// A reader sees either the entire previous generation or the entire new one.
struct WidgetSnapshot: Codable, Equatable {
  let widgets: [String: WidgetContent]
  let images: [String: Data]

  init(json: String, images: [String: Data]) throws {
    widgets = try JSONDecoder().decode([String: WidgetContent].self, from: Data(json.utf8))
    let referenced = Set(widgets.values.flatMap { $0.items.map(\.image) })
    self.images = images.filter { !$0.key.isEmpty && referenced.contains($0.key) }
  }

  private init(merging incoming: Self, with previous: Self?) {
    // Only a pending or failed source opts in to its last complete card.
    // A missing kind, privacy change or genuine empty result takes effect immediately.
    var cards = incoming.widgets
    for (kind, card) in incoming.widgets {
      if let key = card.fallbackKey, !key.isEmpty,
         let cached = previous?.widgets[kind], cached.cacheKey == key {
        cards[kind] = cached
      }
    }
    widgets = cards

    // The host writes text before artwork. Keep referenced thumbnails across
    // those writes, visiting every hero before secondary items in a stable order.
    let rows = WidgetKind.allCases.compactMap { cards[$0.rawValue]?.items }
    var artwork = [String: Data]()
    var remaining = 8 * 1024 * 1024
    imageRows: for index in 0..<(rows.map(\.count).max() ?? 0) {
      for row in rows where row.indices.contains(index) {
        let id = row[index].image
        guard !id.isEmpty, artwork[id] == nil,
              let bytes = incoming.images[id] ?? previous?.images[id],
              bytes.count <= remaining else { continue }
        artwork[id] = bytes
        remaining -= bytes.count
        if artwork.count == 24 || remaining == 0 { break imageRows }
      }
    }
    images = artwork
  }

  static func read(from url: URL) -> WidgetSnapshot? {
    guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
    return try? PropertyListDecoder().decode(WidgetSnapshot.self, from: data)
  }

  func replace(at url: URL, current: () -> Bool = { true }) throws -> Set<String> {
    #if os(macOS)
    // Never follow a substituted directory or recursively remove a directory
    // in place of the snapshot during a sign-out.
    let folder = url.deletingLastPathComponent()
    let fm = FileManager.default
    if fm.fileExists(atPath: folder.path) {
      let attributes = try fm.attributesOfItem(atPath: folder.path)
      guard attributes[.type] as? FileAttributeType == .typeDirectory,
            (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid()
      else { throw CocoaError(.fileWriteNoPermission) }
    }
    if fm.fileExists(atPath: url.path) {
      let attributes = try fm.attributesOfItem(atPath: url.path)
      guard attributes[.type] as? FileAttributeType == .typeRegular
      else { throw CocoaError(.fileWriteNoPermission) }
    }
    #endif
    if widgets.isEmpty {
      guard current() else { throw CancellationError() }
      guard FileManager.default.fileExists(atPath: url.path) else { return [] }
      try FileManager.default.removeItem(at: url)
      return Set(WidgetKind.allCases.map(\.rawValue))
    }

    let previous = Self.read(from: url)
    let next = Self(merging: self, with: previous)
    guard next != previous else { return [] }
    let data = try PropertyListEncoder().encode(next)
    guard current() else { throw CancellationError() }
    #if os(macOS)
    // Only the host writes. Protect the directory as well as the final file
    // so another local user cannot read a partially written generation.
    try fm.createDirectory(at: folder, withIntermediateDirectories: true,
                           attributes: [.posixPermissions: 0o700])
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    try data.write(to: url, options: .atomic)
    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    #else
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url, options: [.atomic, .completeFileProtection])
    #endif
    return Set(WidgetKind.allCases.map(\.rawValue).filter { key in
      let content = next.widgets[key]
      if content != previous?.widgets[key] { return true }
      return content?.items.contains { previous?.images[$0.image] != next.images[$0.image] } == true
    })
  }

  #if os(macOS)
  // The sandbox redirects NSHomeDirectory() inside the extension. Resolve
  // the actual user's home to match the single read-only entitlement.
  static var fileURL: URL? {
    var entry = passwd()
    var found: UnsafeMutablePointer<passwd>?
    let size = sysconf(_SC_GETPW_R_SIZE_MAX)
    var buffer = [CChar](repeating: 0, count: size > 0 ? size : 16384)
    return buffer.withUnsafeMutableBufferPointer { bytes in
      guard getpwuid_r(getuid(), &entry, bytes.baseAddress, bytes.count, &found) == 0,
            found != nil, let path = entry.pw_dir,
            let id = Bundle.main.bundleIdentifier else { return nil }
      let home = URL(fileURLWithPath: String(cString: path), isDirectory: true)
      return fileURL(home: home, bundleID: id, isExtension: Bundle.main.bundleURL.pathExtension == "appex")
    }
  }

  static func fileURL(home: URL, bundleID: String, isExtension: Bool) -> URL {
    let folder = isExtension ? bundleID : bundleID + ".widgets"
    return home.appendingPathComponent("Library/Application Support", isDirectory: true)
      .appendingPathComponent(folder, isDirectory: true)
      .appendingPathComponent("widgets.plist")
  }
  #else
  // SideStore can rename the group and stamp ALTAppGroups in only the host.
  // Use only variants of our own configured group, never an unrelated group.
  static var fileURL: URL? {
    let bundle = Bundle.main
    guard let base = bundle.object(forInfoDictionaryKey: "MiruShinAppGroup") as? String,
          base.hasPrefix("group.") else { return nil }
    var bundles = [bundle]
    if bundle.bundleURL.pathExtension == "appex",
       let host = Bundle(url: bundle.bundleURL.deletingLastPathComponent().deletingLastPathComponent()) {
      bundles.append(host)
    }
    let groups = bundles.flatMap { $0.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] ?? [] }
    let ids = bundles.compactMap(\.bundleIdentifier)
    for group in candidates(base: base, groups: groups, identifiers: ids) {
      if let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) {
        return root.appendingPathComponent("Library/Caches/MiruShin/widgets.plist")
      }
    }
    return nil
  }

  static func candidates(base: String, groups: [String], identifiers: [String]) -> [String] {
    var result = [base]
    let name = String(base.dropFirst("group.".count))
    for id in groups + identifiers {
      for part in id.split(separator: ".") where part.count == 10 &&
        part.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) {
        for candidate in ["\(base).\(part)", "group.\(part).\(name)"] where !result.contains(candidate) {
          result.append(candidate)
        }
      }
    }
    return result
  }
  #endif
}
