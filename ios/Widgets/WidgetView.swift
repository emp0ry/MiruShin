import SwiftUI
import WidgetKit

extension WidgetKind {
  var symbol: String {
    switch self {
    case .watch: return "play.fill"
    case .read: return "book.fill"
    case .schedule: return "calendar"
    case .updates: return "bell.fill"
    case .library: return "books.vertical.fill"
    case .shortcuts: return "square.grid.2x2.fill"
    case .stats, .animeStats, .mangaStats: return "chart.bar.fill"
    case .activity: return "square.grid.3x3.fill"
    case .history: return "clock.arrow.circlepath"
    case .streak: return "flame.fill"
    case .feed: return "person.2.fill"
    case .weekly: return "chart.line.uptrend.xyaxis"
    case .character: return "heart.fill"
    case .favouriteAnime: return "film.fill"
    case .favouriteManga: return "book.closed.fill"
    case .favouriteStaff: return "person.crop.circle.fill"
    case .favouriteStudio: return "building.2.fill"
    case .countdown: return "timer"
    }
  }

  func accent(light: Bool) -> Color {
    switch self {
    case .read, .activity, .library, .favouriteManga, .mangaStats:
      return light ? Color(rgb: 0x046C61) : Color(rgb: 0x74F5D6)
    case .streak, .countdown, .updates:
      return light ? Color(rgb: 0xA83C24) : Color(rgb: 0xFF9A7D)
    case .schedule, .weekly, .history, .favouriteStudio:
      return light ? Color(rgb: 0x2354AC) : Color(rgb: 0x8DCAFF)
    case .character, .feed, .favouriteStaff:
      return light ? Color(rgb: 0xA92464) : Color(rgb: 0xFFACD8)
    default:
      return light ? Color(rgb: 0x6137BA) : Color(rgb: 0xCCB8FF)
    }
  }
}

extension Color {
  init(rgb: Int) {
    self.init(red: Double(rgb >> 16) / 255, green: Double(rgb >> 8 & 255) / 255,
              blue: Double(rgb & 255) / 255)
  }

  // Choose the higher contrast of black or white using linear sRGB luminance.
  static func prefersBlackInk(on rgb: Int) -> Bool {
    func linear(_ component: Int) -> Double {
      let c = Double(component & 255) / 255
      return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(rgb >> 16) + 0.7152 * linear(rgb >> 8) + 0.0722 * linear(rgb) > 0.179
  }
}

private struct Cover: View {
  let image: CGImage
  var body: some View {
    GeometryReader { frame in
      // Crop above centre so a portrait's face stays in a landscape frame.
      let size = CGSize(width: image.width, height: image.height)
      let scale = max(frame.size.width / size.width, frame.size.height / size.height)
      let width = size.width * scale
      let height = size.height * scale
      Image(decorative: image, scale: 1).resizable()
        .frame(width: width, height: height)
        .offset(x: (frame.size.width - width) * 0.5, y: (frame.size.height - height) * 0.24)
    }.clipped().accessibilityHidden(true)
  }
}

struct WidgetView: View {
  let entry: MiruEntry
  @Environment(\.widgetFamily) private var family
  @Environment(\.colorScheme) private var scheme
  @Environment(\.redactionReasons) private var redaction
  @Environment(\.showsWidgetContainerBackground) private var showsContainerBackground
  private var kind: WidgetKind { entry.kind }
  private var content: WidgetContent? { entry.content }
  private var small: Bool { family == .systemSmall }
  private var large: Bool { family == .systemLarge }
  private var showsBackground: Bool {
    #if os(macOS)
    // Let WidgetKit supply its desktop treatment and the matching primary ink.
    showsContainerBackground && content?.background != "transparent"
    #else
    showsContainerBackground
    #endif
  }
  private var solid: Int? { showsBackground ? content?.solidRGB : nil }
  private var light: Bool {
    if let solid { return Color.prefersBlackInk(on: solid) }
    return content?.theme == "light" || (content?.theme != "dark" && scheme == .light)
  }
  private var ink: Color {
    if !showsBackground { return .primary }
    if solid != nil { return light ? .black : .white }
    return light ? Color(rgb: 0x16152C) : .white
  }
  private var paper: Color { light ? Color(rgb: 0xF6F5FF) : Color(rgb: 0x101022) }
  private var accent: Color { tint(kind) }
  private func tint(_ kind: WidgetKind) -> Color {
    solid == nil && showsBackground ? kind.accent(light: light) : ink
  }
  private func secondaryInk(_ opacity: Double) -> Color {
    solid == nil ? ink.opacity(opacity) : ink
  }
  private var inset: CGFloat { small ? 13 : large ? 19 : 15 }
  private var first: WidgetItem? { content?.items.first }
  private var hero: Bool {
    small || kind.isFavourite || [.watch, .read, .countdown].contains(kind)
  }
  private var destination: URL {
    if hero && !kind.isChart { return MiruEntry.link(first?.link) ?? entry.destination }
    return entry.destination
  }
  private let refreshSize = CGSize(width: 44, height: 36)
  private var supportsRefresh: Bool {
    guard kind != .shortcuts else { return false }
    if #available(iOS 17.0, macOS 14.0, *) { return true }
    return false
  }
  private var refreshAtSide: Bool {
    // These layouts need their full height for two rows or a seven-day chart.
    supportsRefresh && (family == .systemMedium || (small && kind == .weekly))
  }
  private var refreshLabel: String {
    let languages = Bundle.preferredLocalizations(
      from: ["en", "ru", "ja"], forPreferences: Locale.preferredLanguages)
    switch languages.first {
    case "ru": return "Обновить виджеты"
    case "ja": return "ウィジェットを更新"
    default: return "Refresh widgets"
    }
  }

  @available(iOS 17.0, macOS 14.0, *)
  private var refreshButton: some View {
    Button(intent: RefreshWidgetsIntent()) {
      Image(systemName: "arrow.clockwise")
        .font(.system(size: 12, weight: .bold))
        .foregroundColor(accent)
        .frame(width: refreshSize.width, height: refreshSize.height)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Text(refreshLabel))
  }

  var body: some View {
    if #available(iOS 17.0, macOS 14.0, *) {
      foreground.containerBackground(for: .widget) { backdrop }
    } else {
      foreground.background(backdrop)
    }
  }

  private var foreground: some View {
    VStack(alignment: .leading, spacing: large ? 10 : 5) {
      header
      details.padding(.trailing, refreshAtSide ? refreshSize.width - inset : 0)
    }
    .padding([.top, .horizontal], inset)
    .padding(.bottom, supportsRefresh && !refreshAtSide ? refreshSize.height : inset)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .overlay(alignment: .bottomTrailing) {
      if #available(iOS 17.0, macOS 14.0, *), supportsRefresh { refreshButton }
    }
    .foregroundColor(ink)
    #if os(macOS)
    // Keep Link labels in SwiftUI instead of rendering native AppKit controls.
    .buttonStyle(.plain)
    #endif
    .privacySensitive()
    .widgetURL(destination)
  }

  private var details: some View {
    VStack(alignment: .leading, spacing: large ? 10 : 5) {
      if let content, kind.isChart && !content.metrics.isEmpty {
        WidgetCharts(kind: kind, content: content, date: entry.date, accent: accent, ink: ink)
      } else if let content, let first {
        if kind == .shortcuts {
          actions(content.items)
        } else if hero {
          heroText(first, items: content.items)
        } else if kind == .library {
          shelf(content.items)
        } else {
          list(content.items, limit: large ? 5 : 2)
        }
      } else {
        empty
      }
    }
  }

  private var header: some View {
    HStack(spacing: 6) {
      Image(systemName: kind.symbol).font(.system(size: small ? 11 : 13, weight: .bold))
        .foregroundColor(accent).accessibilityHidden(true)
      Text(content?.title ?? kind.gallery.title)
        .font(.system(size: small ? 12 : 14, weight: .bold, design: .rounded))
        .lineLimit(1).minimumScaleFactor(0.68)
      Spacer(minLength: 0)
      if !small {
        Text("MIRUSHIN").tracking(1.5).font(.system(size: 9, weight: .heavy))
          .foregroundColor(secondaryInk(0.67)).accessibilityHidden(true)
      }
    }
  }

  @ViewBuilder private var backdrop: some View {
    if !showsBackground {
      Color.clear
    } else if let solid {
      Color(rgb: solid)
    } else if content?.background == "transparent" {
      // WidgetKit removes the container in Clear mode. Other hosts need an opaque fallback.
      paper
    } else {
      artwork
    }
  }

  private var artwork: some View {
    ZStack {
      paper
      if redaction.isEmpty, (hero || kind.isStats), let first,
         let image = entry.images[first.image] {
        Cover(image: image)
        if kind.isStats {
          paper.opacity(0.82)
        } else {
          LinearGradient(
            stops: [.init(color: paper.opacity(0.82), location: 0),
                    .init(color: paper.opacity(0.05), location: 0.31),
                    .init(color: paper.opacity(large ? 0.85 : 0.77), location: 0.69),
                    .init(color: paper, location: 1)],
            startPoint: .top, endPoint: .bottom)
          if !small {
            LinearGradient(colors: [paper.opacity(0.85), .clear], startPoint: .leading, endPoint: .trailing)
          }
        }
      } else {
        RadialGradient(colors: [accent.opacity(light ? 0.18 : 0.36), .clear],
                       center: .topTrailing, startRadius: 0, endRadius: large ? 330 : 195)
        if first == nil && (content?.metrics.isEmpty ?? true) || hero && !kind.isChart {
          GeometryReader { box in
            let side = min(box.size.width, box.size.height) * 0.7
            ZStack {
              ForEach(0..<3, id: \.self) { ring in
                Circle().stroke(accent.opacity(0.18), lineWidth: 1)
                  .padding(CGFloat(ring) * 9)
              }
              Image(systemName: kind.symbol).font(.system(size: side * 0.39, weight: .bold))
                .foregroundColor(accent.opacity(0.35))
            }
            .frame(width: side, height: side)
            .position(x: box.size.width * 0.83, y: box.size.height * 0.34)
            .accessibilityHidden(true)
          }
        }
      }
    }
  }

  @ViewBuilder private var empty: some View {
    Spacer(minLength: 0)
    Image(systemName: "arrow.up.right.circle.fill")
      .font(.system(size: small ? 24 : 32)).foregroundColor(accent)
    Text(content?.empty ?? kind.prompt)
      .font(.system(size: small ? 14 : 17, weight: .semibold, design: .rounded))
      .lineLimit(small ? 4 : 3).minimumScaleFactor(0.78)
  }

  @ViewBuilder private func heroText(_ item: WidgetItem, items: [WidgetItem]) -> some View {
    if solid != nil, kind.isFavourite, redaction.isEmpty, entry.images[item.image] != nil {
      if small || large {
        thumbnail(item, radius: small ? 7 : 13)
          .aspectRatio(0.8, contentMode: .fit).layoutPriority(-1)
        heroDetails(item)
      } else {
        HStack(spacing: 14) {
          thumbnail(item, radius: 10).aspectRatio(0.8, contentMode: .fit)
          heroDetails(item)
        }
      }
    } else {
      Spacer(minLength: 1)
      heroDetails(item)
    }
    let secondary = large && items.count > 1 && (kind == .read || kind == .watch)
    if secondary {
      list(Array(items.dropFirst()), limit: 2).frame(height: 104)
    }
  }

  private func heroDetails(_ item: WidgetItem) -> some View {
    VStack(alignment: .leading, spacing: small ? 3 : 5) {
      if kind == .countdown && item.date > entry.date {
        Group {
          if #available(iOS 16.0, macOS 13.0, *) {
            Text(timerInterval: entry.date...item.date, countsDown: true)
          } else {
            Text(item.date, style: .timer)
          }
        }
        .font(.system(size: small ? 25 : large ? 48 : 32, weight: .bold, design: .rounded))
        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6)
        .foregroundColor(accent)
      }
      Text(item.title)
        .font(.system(size: small ? 17 : large ? 26 : 22, weight: .bold, design: .rounded))
        .lineLimit(kind == .countdown && !large ? 1 : 2).minimumScaleFactor(0.76)
      let details = [item.subtitle, item.detail].filter { !$0.isEmpty }.joined(separator: "  ·  ")
      if !details.isEmpty {
        Text(details).font(.system(size: small ? 11 : 13, weight: .medium))
          .lineLimit(small || large ? 2 : 1).minimumScaleFactor(0.78).foregroundColor(secondaryInk(0.88))
      }
      if item.progress >= 0 {
        progress(item.progress).padding(.top, 3)
      }
    }
  }

  private func progress(_ fraction: Double) -> some View {
    GeometryReader { box in
      ZStack(alignment: .leading) {
        Capsule().fill(ink.opacity(0.24))
        Capsule().fill(accent).frame(width: box.size.width * min(1, max(0, fraction)))
      }
    }.frame(height: 4)
      .accessibilityLabel(Text("\(Int(min(1, max(0, fraction)) * 100))%"))
  }

  private func thumbnail(_ item: WidgetItem, radius: CGFloat) -> some View {
    ZStack {
      if let image = entry.images[item.image] {
        Cover(image: image)
      } else {
        accent.opacity(0.16)
        Image(systemName: kind.symbol).foregroundColor(accent).accessibilityHidden(true)
      }
    }.clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
  }

  private func list(_ items: [WidgetItem], limit: Int) -> some View {
    VStack(spacing: 6) {
      ForEach(0..<min(items.count, limit), id: \.self) { index in
        let item = items[index]
        Link(destination: MiruEntry.link(item.link) ?? entry.destination) {
          HStack(spacing: 10) {
            thumbnail(item, radius: 7).frame(width: 35).frame(maxHeight: 43)
            VStack(alignment: .leading, spacing: 3) {
              Text(item.title).font(.system(size: 14, weight: .bold, design: .rounded))
                .lineLimit(1)
              if !item.subtitle.isEmpty {
                Text(item.subtitle).font(.system(size: 12)).lineLimit(1).foregroundColor(secondaryInk(0.78))
              }
              if item.progress >= 0 { progress(item.progress) }
            }
            Spacer(minLength: 1)
            Text(item.detail).font(.system(size: 12, weight: .semibold, design: .rounded))
              .foregroundColor(accent).lineLimit(1).minimumScaleFactor(0.75).layoutPriority(1)
          }.foregroundColor(ink).contentShape(Rectangle())
        }
        .frame(maxHeight: .infinity)
      }
    }
  }

  private func shelf(_ items: [WidgetItem]) -> some View {
    let rows = large && items.count > 3 ? 2 : 1
    let columns = min(3, (items.count + rows - 1) / rows)
    return VStack(spacing: 10) {
      ForEach(0..<rows, id: \.self) { row in
        HStack(alignment: .top, spacing: 9) {
          ForEach(0..<columns, id: \.self) { column in
            let index = row * columns + column
            if items.indices.contains(index) {
              let item = items[index]
              Link(destination: MiruEntry.link(item.link) ?? entry.destination) {
                VStack(alignment: .leading, spacing: 5) {
                  thumbnail(item, radius: 11)
                  Text(item.title).font(.system(size: 12, weight: .semibold)).foregroundColor(ink)
                    .lineLimit(1).minimumScaleFactor(0.84)
                }.frame(maxWidth: .infinity)
              }
            } else {
              Color.clear
            }
          }
        }.frame(maxHeight: .infinity)
      }
    }
  }

  private func actionStyle(_ item: WidgetItem) -> (symbol: String, color: Color) {
    switch MiruEntry.link(item.link)?.path {
    case "/search": return ("magnifyingglass", accent)
    case "/library": return (WidgetKind.library.symbol, tint(.library))
    case "/history": return (WidgetKind.history.symbol, tint(.history))
    case "/downloads": return ("arrow.down.circle.fill", tint(.updates))
    default: return (kind.symbol, accent)
    }
  }

  @ViewBuilder private func actions(_ items: [WidgetItem]) -> some View {
    if small {
      let style = actionStyle(items[0])
      Spacer()
      Image(systemName: style.symbol).font(.system(size: 32, weight: .medium)).foregroundColor(style.color)
      Text(items[0].title).font(.system(size: 22, weight: .bold, design: .rounded))
        .lineLimit(1).minimumScaleFactor(0.68)
    } else {
      VStack(spacing: 8) {
        ForEach(0..<(large ? 2 : 1), id: \.self) { row in
          HStack(spacing: 7) {
            ForEach(0..<(large ? 2 : 4), id: \.self) { column in
              let index = row * 2 + column
              if items.indices.contains(index) {
                let item = items[index]
                let style = actionStyle(item)
                Link(destination: MiruEntry.link(item.link) ?? entry.destination) {
                  VStack(spacing: 8) {
                    Image(systemName: style.symbol).font(.system(size: large ? 32 : 22, weight: .semibold))
                      .foregroundColor(style.color)
                    Text(item.title).font(.system(size: large ? 15 : 11, weight: .semibold))
                      .lineLimit(1).minimumScaleFactor(0.7).foregroundColor(ink)
                  }
                  .frame(maxWidth: .infinity, maxHeight: .infinity)
                  .background(RoundedRectangle(cornerRadius: 16).fill(style.color.opacity(solid == nil ? 0.14 : 0)))
                }
              }
            }
          }
        }
      }
    }
  }
}
