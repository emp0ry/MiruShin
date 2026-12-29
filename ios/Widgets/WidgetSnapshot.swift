import Foundation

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

  static func read(from url: URL) -> WidgetSnapshot? {
    guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
    return try? PropertyListDecoder().decode(WidgetSnapshot.self, from: data)
  }

  func replace(at url: URL) throws -> Set<String> {
    let previous = Self.read(from: url)
    if widgets.isEmpty {
      guard FileManager.default.fileExists(atPath: url.path) else { return [] }
      try FileManager.default.removeItem(at: url)
      return Set(WidgetKind.allCases.map(\.rawValue))
    }

    guard self != previous else { return [] }
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let data = try PropertyListEncoder().encode(self)
    try data.write(to: url, options: [.atomic, .completeFileProtection])
    return Set(WidgetKind.allCases.map(\.rawValue).filter { key in
      guard let content = widgets[key], previous?.widgets[key] == content else {
        return widgets[key] != nil || previous?.widgets[key] != nil
      }
      return content.items.contains { previous?.images[$0.image] != images[$0.image] }
    })
  }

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
}
