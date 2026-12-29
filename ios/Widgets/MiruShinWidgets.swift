import ImageIO
import SwiftUI
import WidgetKit

@main
struct MiruShinWidgets: WidgetBundle {
  var body: some Widget {
    WatchWidget()
    ReadWidget()
    ScheduleWidget()
    UpdatesWidget()
    LibraryWidget()
    ShortcutsWidget()
    StatsWidget()
    AnimeStatsWidget()
    MangaStatsWidget()
    ActivityWidget()
    HistoryWidget()
    StreakWidget()
    FeedWidget()
    WeeklyWidget()
    CharacterWidget()
    FavouriteAnimeWidget()
    FavouriteMangaWidget()
    FavouriteStaffWidget()
    FavouriteStudioWidget()
    CountdownWidget()
  }
}

extension WidgetKind {
  var isUpcoming: Bool { self == .schedule || self == .countdown }
  var isStats: Bool { [.stats, .animeStats, .mangaStats].contains(self) }
  var isChart: Bool { isStats || [.activity, .streak, .weekly].contains(self) }
  var isFavourite: Bool {
    [.character, .favouriteAnime, .favouriteManga, .favouriteStaff, .favouriteStudio].contains(self)
  }

  var gallery: (title: String, description: String) {
    let ru = Bundle.preferredLocalizations(from: ["en", "ru"]).first == "ru"
    switch self {
    case .watch: return ru ? ("Продолжить просмотр", "Вернитесь к недосмотренной серии.")
      : ("Continue watching", "Pick up where you paused.")
    case .read: return ru ? ("Продолжить чтение", "Вернитесь на последнюю страницу.")
      : ("Continue reading", "Return to your last page.")
    case .schedule: return ru ? ("Расписание", "Время выхода ближайших серий.")
      : ("Upcoming episodes", "See when the next episodes air.")
    case .updates: return ru ? ("Новые выпуски", "Новые выпуски из вашей коллекции.")
      : ("New releases", "See new releases from your collection.")
    case .library: return ru ? ("Моя библиотека", "Откройте тайтл из своей библиотеки.")
      : ("My library", "Open a title from your library.")
    case .shortcuts: return ru ? ("Быстрый доступ", "Поиск, библиотека, история и загрузки.")
      : ("Quick actions", "Jump to search, library, history and downloads.")
    case .stats: return ru ? ("Статистика", "Время просмотра, серии, главы и завершённые тайтлы.")
      : ("Statistics", "Viewing time, episodes, chapters and finished titles.")
    case .animeStats: return ru ? ("Статистика аниме", "Время просмотра, серии и завершённые аниме.")
      : ("Anime statistics", "Check viewing time, episodes and completed anime.")
    case .mangaStats: return ru ? ("Статистика манги", "Прочитанные главы, тома и завершённая манга.")
      : ("Manga statistics", "Check chapters, volumes and completed manga.")
    case .activity: return ru ? ("Календарь активности", "Календарь просмотра и чтения.")
      : ("Activity calendar", "See your viewing and reading calendar.")
    case .history: return ru ? ("История", "Недавно просмотренные и прочитанные тайтлы.")
      : ("History", "Revisit what you watched and read.")
    case .streak: return ru ? ("Дни подряд", "Сколько дней подряд вы смотрите и читаете.")
      : ("Streak", "Track consecutive days of watching and reading.")
    case .feed: return ru ? ("Друзья в AniList", "Последние события в ленте.")
      : ("Friends on AniList", "Catch up with the latest activity.")
    case .weekly: return ru ? ("Итоги недели", "Сравните последние семь дней с предыдущими.")
      : ("Weekly recap", "Compare the last seven days with the previous week.")
    case .character:
      #if os(macOS)
      return ru ? ("Любимый персонаж", "Портрет персонажа на рабочем столе.")
        : ("Favourite character", "Feature a character on your desktop.")
      #else
      return ru ? ("Любимый персонаж", "Портрет персонажа на домашнем экране.")
        : ("Favourite character", "Feature a character on your Home Screen.")
      #endif
    case .favouriteAnime: return ru ? ("Любимое аниме", "Постер аниме из избранного на AniList.")
      : ("Favourite anime", "Show a poster from your AniList anime favourites.")
    case .favouriteManga: return ru ? ("Любимая манга", "Обложка манги из избранного на AniList.")
      : ("Favourite manga", "Show a cover from your AniList manga favourites.")
    case .favouriteStaff: return ru ? ("Любимый автор", "Портрет автора из избранного на AniList.")
      : ("Favourite staff", "Feature a creator from your AniList favourites.")
    case .favouriteStudio: return ru ? ("Любимая студия", "Студия из избранного на AniList.")
      : ("Favourite studio", "Feature a studio from your AniList favourites.")
    case .countdown: return ru ? ("До выхода серии", "Обратный отсчёт до ближайшего выпуска.")
      : ("Next episode", "Count down to the next release.")
    }
  }

  var prompt: String {
    Bundle.preferredLocalizations(from: ["en", "ru"]).first == "ru"
      ? "Откройте MiruShin, чтобы настроить виджет."
      : "Open MiruShin to set up this widget."
  }
}

private struct WatchWidget: MiruWidget { let kind = WidgetKind.watch }
private struct ReadWidget: MiruWidget { let kind = WidgetKind.read }
private struct ScheduleWidget: MiruWidget { let kind = WidgetKind.schedule }
private struct UpdatesWidget: MiruWidget { let kind = WidgetKind.updates }
private struct LibraryWidget: MiruWidget { let kind = WidgetKind.library }
private struct ShortcutsWidget: MiruWidget { let kind = WidgetKind.shortcuts }
private struct StatsWidget: MiruWidget { let kind = WidgetKind.stats }
private struct AnimeStatsWidget: MiruWidget { let kind = WidgetKind.animeStats }
private struct MangaStatsWidget: MiruWidget { let kind = WidgetKind.mangaStats }
private struct ActivityWidget: MiruWidget { let kind = WidgetKind.activity }
private struct HistoryWidget: MiruWidget { let kind = WidgetKind.history }
private struct StreakWidget: MiruWidget { let kind = WidgetKind.streak }
private struct FeedWidget: MiruWidget { let kind = WidgetKind.feed }
private struct WeeklyWidget: MiruWidget { let kind = WidgetKind.weekly }
private struct CharacterWidget: MiruWidget { let kind = WidgetKind.character }
private struct FavouriteAnimeWidget: MiruWidget { let kind = WidgetKind.favouriteAnime }
private struct FavouriteMangaWidget: MiruWidget { let kind = WidgetKind.favouriteManga }
private struct FavouriteStaffWidget: MiruWidget { let kind = WidgetKind.favouriteStaff }
private struct FavouriteStudioWidget: MiruWidget { let kind = WidgetKind.favouriteStudio }
private struct CountdownWidget: MiruWidget { let kind = WidgetKind.countdown }

private protocol MiruWidget: Widget {
  var kind: WidgetKind { get }
}

extension MiruWidget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: kind.rawValue, provider: MiruProvider(kind: kind)) { entry in
      WidgetView(entry: entry)
    }
    .configurationDisplayName(kind.gallery.title)
    .description(kind.gallery.description)
    .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    .contentMarginsDisabled()
    .containerBackgroundRemovable(true)
  }
}

struct MiruEntry: TimelineEntry {
  let date: Date
  let kind: WidgetKind
  let content: WidgetContent?
  let images: [String: CGImage]

  static func link(_ raw: String?) -> URL? {
    guard let raw, let url = URL(string: raw),
          url.scheme == "mirushin", url.host == "widget",
          url.user == nil, url.password == nil, url.port == nil else { return nil }
    return url
  }

  var destination: URL {
    Self.link(content?.link) ?? URL(string: "mirushin://widget/settings")!
  }
}

struct MiruProvider: TimelineProvider {
  let kind: WidgetKind

  func placeholder(in context: Context) -> MiruEntry {
    MiruEntry(date: Date(), kind: kind, content: nil, images: [:])
  }

  func getSnapshot(in context: Context, completion: @escaping (MiruEntry) -> Void) {
    // Never put a personal snapshot in the system widget picker.
    completion(context.isPreview ? preview() : entries(family: context.family, now: Date())[0])
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<MiruEntry>) -> Void) {
    let now = Date()
    let timeline = entries(family: context.family, now: now)
    // A protected snapshot can be temporarily unreadable while locked.
    let retry: TimeInterval = timeline.first?.content == nil ? 15 * 60 : 6 * 3600
    completion(Timeline(entries: timeline, policy: .after(now.addingTimeInterval(retry))))
  }

  private func entries(family: WidgetFamily, now: Date) -> [MiruEntry] {
    guard let url = WidgetSnapshot.fileURL, let snapshot = WidgetSnapshot.read(from: url),
          var content = snapshot.widgets[kind.rawValue] else {
      return [MiruEntry(date: now, kind: kind, content: nil, images: [:])]
    }
    // Advance on-device at airing time even if the host isn't open. Build
    // each thumbnail only once for the entire timeline and only for visible rows.
    var dates = [now]
    if kind.isUpcoming {
      content.items.removeAll { $0.date <= now }
      dates += Set(content.items.map(\.date)).sorted().prefix(5)
    }
    let limit = kind.isUpcoming ? 10 : (kind.isChart || kind.isFavourite ? 1 : 6)
    var images = [String: CGImage]()
    for (index, item) in content.items.prefix(limit).enumerated() where images[item.image] == nil {
      if !content.usesArtwork && (kind.isChart || (kind.isFavourite && content.solidRGB == nil)) {
        continue
      }
      guard let bytes = snapshot.images[item.image],
            let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { continue }
      let hero = index == 0 || kind == .countdown || (kind == .schedule && family == .systemSmall)
      let maxPixels = hero && content.usesArtwork ? (family == .systemSmall ? 480 : 720) :
        (kind.isFavourite && family == .systemLarge ? 480 : 192)
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maxPixels,
      ]
      images[item.image] = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
    return dates.map { date in
      if kind.isUpcoming { content.items.removeAll { $0.date <= date } }
      return MiruEntry(date: date, kind: kind, content: content, images: images)
    }
  }
}

// Gallery-only data. Installed widgets render the shared file or a setup prompt.
private extension MiruProvider {
  func preview() -> MiruEntry {
    let ru = Bundle.preferredLocalizations(from: ["en", "ru"]).first == "ru"
    let now = Date()
    let link = "mirushin://widget/settings"
    let actions = [("search", ru ? "Поиск" : "Search"), ("library", ru ? "Моё" : "Library"),
                   ("history", ru ? "История" : "History"), ("downloads", ru ? "Загрузки" : "Downloads")]
    let names = ru ? ["За облаками", "Море света", "Синий лес", "Летний поезд", "Лунный сад"]
                   : ["Above the Clouds", "Sea of Light", "Blue Forest", "Summer Train", "Moon Garden"]
    let titles: [String]
    switch kind {
    case .shortcuts: titles = actions.map { $0.1 }
    case .character: titles = ["Akari"]
    case .favouriteAnime: titles = [names[0]]
    case .favouriteManga: titles = [names[1]]
    case .favouriteStaff: titles = ["Haru Aoki"]
    case .favouriteStudio: titles = ["Studio Akari"]
    default: titles = names
    }
    let items = titles.enumerated().map { (index, name) in
      let manga = kind == .read
      let title = kind == .feed ? "Haru" : name
      let subtitle: String
      if kind.isFavourite {
        subtitle = ru ? "Избранное AniList" : "AniList favourite"
      } else if kind == .feed {
        subtitle = name
      } else {
        subtitle = manga ? (ru ? "Глава 36" : "Chapter 36") : (ru ? "Эпизод " : "Episode ") + String(index + 8)
      }
      let time = now.addingTimeInterval(Double(4200 + index * 7200))
      let detail = kind.isUpcoming ? time.formatted(date: .omitted, time: .shortened) :
        manga ? "14 / 37" : kind == .watch ? "14:32 / 23:40" : ""
      let hasProgress = kind == .watch || manga
      let destination = kind == .shortcuts ? "mirushin://widget/" + actions[index].0 : link
      return WidgetItem(title: title, subtitle: subtitle, detail: detail, link: destination,
                        image: "", progress: hasProgress ? 0.62 : -1, time: Int(time.timeIntervalSince1970))
    }
    let labels: [String]
    let values: [String]
    switch kind {
    case .stats:
      labels = ru ? ["Просмотрено", "Эпизоды", "Главы", "Завершено"] : ["Watched", "Episodes", "Chapters", "Completed"]
      values = [ru ? "≈ 492 ч" : "≈ 492 h", "1284", "762", "103"]
    case .animeStats:
      labels = ru ? ["Просмотрено", "Эпизоды", "Тайтлы", "Завершено"] : ["Watched", "Episodes", "Titles", "Completed"]
      values = [ru ? "≈ 492 ч" : "≈ 492 h", "1284", "93", "76"]
    case .mangaStats:
      labels = ru ? ["Главы", "Тома", "Тайтлы", "Завершено"] : ["Chapters", "Volumes", "Titles", "Completed"]
      values = ["762", "83", "42", "27"]
    case .weekly:
      labels = ru ? ["За 7 дней", "Предыдущие 7", "Разница"] : ["Last 7 days", "Previous 7", "Change"]
      values = ["24", "17", "+7"]
    default:
      labels = ru ? ["Дней подряд", "Активные дни", "Рекорд"] : ["Days in a row", "Active days", "Best streak"]
      values = ["9", "113", "24"]
    }
    let metrics = zip(labels, values).map { WidgetMetric(value: $1, label: $0) }
    let content = WidgetContent(title: kind.gallery.title, empty: "", link: link, theme: "auto",
                                items: kind.isChart ? [] : items,
                                days: (0..<161).map { i in i >= 152 ? 1 + i % 6 : (i * 17 % 13) % 6 },
                                metrics: kind.isChart ? metrics : [])
    return MiruEntry(date: now, kind: kind, content: content, images: [:])
  }
}
