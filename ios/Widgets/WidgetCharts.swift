import SwiftUI
import WidgetKit

struct WidgetCharts: View {
  let kind: WidgetKind
  let content: WidgetContent
  let date: Date
  let accent, ink: Color
  @Environment(\.widgetFamily) private var family

  private var small: Bool { family == .systemSmall }
  private var large: Bool { family == .systemLarge }
  private var week: [Int] { Array(content.days.suffix(7)) }

  var body: some View {
    VStack(alignment: .leading, spacing: small ? 5 : 10) {
      switch kind {
      case .stats, .animeStats, .mangaStats:
        HStack(spacing: 8) { metric(0); metric(1) }
        HStack(spacing: 8) { metric(2); metric(3) }
        if large { heatmap }
      case .weekly:
        HStack(spacing: 8) {
          metric(0, primary: true)
          if !small { metric(1); metric(2) }
        }.fixedSize(horizontal: false, vertical: true)
        bars
      case .activity:
        if !small { HStack(spacing: 8) { metric(1); metric(0); metric(2) } }
        heatmap
        if small { compactMetric(1) }
        if large { bars.frame(height: 88) }
      case .streak:
        HStack(spacing: 8) {
          metric(0, primary: true)
          if !small { metric(1); metric(2) }
        }
        streak
        if large { heatmap }
      default:
        EmptyView()
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
  }

  @ViewBuilder private func metric(_ index: Int, primary: Bool = false) -> some View {
    if content.metrics.indices.contains(index) {
      let value = content.metrics[index]
      VStack(alignment: .leading, spacing: 1) {
        Text(value.value)
          .font(.system(size: primary ? (large ? 42 : 28) : (small ? 19 : large ? 28 : 21),
                        weight: .bold, design: .rounded))
          .foregroundColor(index == 0 || kind == .weekly && index == 2 ? accent : ink)
          .monospacedDigit().lineLimit(1).minimumScaleFactor(0.55)
        Text(value.label)
          .font(.system(size: small ? 10 : 11, weight: .medium))
          .foregroundColor(content.solidRGB == nil ? ink.opacity(0.76) : ink)
          .lineLimit(small || large ? 2 : 1).minimumScaleFactor(0.74)
      }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }
  }

  @ViewBuilder private func compactMetric(_ index: Int) -> some View {
    if content.metrics.indices.contains(index) {
      let value = content.metrics[index]
      HStack(spacing: 4) {
        Text(value.value).font(.system(size: 15, weight: .bold, design: .rounded)).foregroundColor(accent)
        Text(value.label).font(.system(size: 11, weight: .medium))
      }.lineLimit(1).minimumScaleFactor(0.7)
    }
  }

  // Read down each week, then across. The final cell is today's date.
  private var heatmap: some View {
    let values = Array(content.days.suffix(small ? 77 : 161))
    let peak = max(1, values.max() ?? 0)
    return Canvas { context, size in
      let columns = max(1, (values.count + 6) / 7)
      let x = size.width / CGFloat(columns)
      let y = size.height / 7
      let side = min(x, y)
      let cell = max(1, side * 0.79)
      let inset = (size.width - side * CGFloat(columns)) / 2
      for (index, count) in values.enumerated() {
        let rect = CGRect(x: inset + CGFloat(index / 7) * side,
                          y: (size.height - 7 * side) / 2 + CGFloat(index % 7) * side,
                          width: cell, height: cell)
        let fill = count == 0 ? ink.opacity(0.1) : accent.opacity(0.35 + 0.65 * sqrt(Double(count) / Double(peak)))
        context.fill(Path(roundedRect: rect, cornerRadius: cell * 0.25), with: .color(fill))
      }
    }.accessibilityHidden(true)
  }

  private func day(_ index: Int) -> String {
    let calendar = Calendar.current
    let anchor = content.asOf.map { Date(timeIntervalSince1970: Double($0)) } ?? date
    let day = calendar.date(byAdding: .day, value: index + 1 - week.count, to: anchor) ?? anchor
    return calendar.veryShortStandaloneWeekdaySymbols[calendar.component(.weekday, from: day) - 1]
  }

  private var bars: some View {
    let peak = max(week.max() ?? 0, 1)
    return HStack(alignment: .bottom, spacing: small ? 5 : 9) {
      ForEach(week.indices, id: \.self) { index in
        let value = week[index]
        VStack(spacing: 3) {
          if large { Text("\(value)").font(.system(size: 12, weight: .medium)) }
          GeometryReader { box in
            ZStack(alignment: .bottom) {
              RoundedRectangle(cornerRadius: 4).fill(ink.opacity(0.07))
              RoundedRectangle(cornerRadius: 4).fill(accent.opacity(index == week.count - 1 ? 1 : 0.66))
                .frame(height: box.size.height * CGFloat(max(0, value)) / CGFloat(peak))
            }
          }
          Text(day(index)).font(.system(size: 10, weight: .semibold))
        }.accessibilityElement(children: .ignore).accessibilityLabel(Text("\(day(index)) \(value)"))
      }
    }
  }

  private var streak: some View {
    HStack(spacing: small ? 3 : 7) {
      ForEach(week.indices, id: \.self) { index in
        let active = week[index] > 0
        VStack(spacing: 3) {
          ZStack {
            #if os(macOS)
            // A cutout stays legible when the desktop removes the background
            // and renders the entire widget in a single tint.
            Image(systemName: active ? "checkmark.circle.fill" : "circle.fill")
              .resizable().scaledToFit().foregroundColor(active ? accent : ink.opacity(0.11))
            #else
            Circle().fill(active ? accent : ink.opacity(0.11))
            if active {
              Image(systemName: "checkmark").font(.system(size: small ? 8 : 11, weight: .heavy))
                .foregroundColor(Color(rgb: content.solidRGB ?? 0x271426))
            }
            #endif
          }.frame(maxHeight: small ? 16 : 29)
          Text(day(index)).font(.system(size: 10, weight: .semibold))
        }.accessibilityElement(children: .ignore).accessibilityLabel(Text("\(day(index)) \(week[index])"))
      }
    }
  }
}
