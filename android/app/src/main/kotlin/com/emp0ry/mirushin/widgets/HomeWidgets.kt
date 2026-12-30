package com.emp0ry.mirushin.widgets

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.text.format.DateUtils
import android.util.AtomicFile
import android.util.Log
import com.emp0ry.mirushin.R
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import java.util.concurrent.Executors

internal enum class Kind(
    val key: String,
    val title: Int,
    val icon: Int,
    val receiver: Class<out WidgetProvider>,
) {
    Watch("watch", R.string.widget_watch, R.drawable.widget_icon_watch, WatchWidget::class.java),
    Read("read", R.string.widget_read, R.drawable.widget_icon_read, ReadWidget::class.java),
    Schedule("schedule", R.string.widget_schedule, R.drawable.widget_icon_schedule, ScheduleWidget::class.java),
    Updates("updates", R.string.widget_updates, R.drawable.widget_icon_updates, UpdatesWidget::class.java),
    Library("library", R.string.widget_library, R.drawable.widget_icon_library, LibraryWidget::class.java),
    Shortcuts("shortcuts", R.string.widget_shortcuts, R.drawable.widget_icon_shortcuts, ShortcutsWidget::class.java),
    Stats("stats", R.string.widget_stats, R.drawable.widget_icon_stats, StatsWidget::class.java),
    AnimeStats("animeStats", R.string.widget_anime_stats, R.drawable.widget_icon_anime_stats, AnimeStatsWidget::class.java),
    MangaStats("mangaStats", R.string.widget_manga_stats, R.drawable.widget_icon_manga_stats, MangaStatsWidget::class.java),
    Activity("activity", R.string.widget_activity, R.drawable.widget_icon_activity, ActivityWidget::class.java),
    History("history", R.string.widget_history, R.drawable.widget_icon_history, HistoryWidget::class.java),
    Streak("streak", R.string.widget_streak, R.drawable.widget_icon_streak, StreakWidget::class.java),
    Feed("feed", R.string.widget_feed, R.drawable.widget_icon_feed, FeedWidget::class.java),
    Weekly("weekly", R.string.widget_weekly, R.drawable.widget_icon_weekly, WeeklyWidget::class.java),
    Character("character", R.string.widget_character, R.drawable.widget_icon_character, CharacterWidget::class.java),
    FavouriteAnime("favouriteAnime", R.string.widget_favourite_anime, R.drawable.widget_icon_favourite_anime, FavouriteAnimeWidget::class.java),
    FavouriteManga("favouriteManga", R.string.widget_favourite_manga, R.drawable.widget_icon_favourite_manga, FavouriteMangaWidget::class.java),
    FavouriteStaff("favouriteStaff", R.string.widget_favourite_staff, R.drawable.widget_icon_favourite_staff, FavouriteStaffWidget::class.java),
    FavouriteStudio("favouriteStudio", R.string.widget_favourite_studio, R.drawable.widget_icon_favourite_studio, FavouriteStudioWidget::class.java),
    Countdown("countdown", R.string.widget_countdown, R.drawable.widget_icon_countdown, CountdownWidget::class.java);

    val isStats: Boolean get() = this == Stats || this == AnimeStats || this == MangaStats
    val isFavourite: Boolean get() = when (this) {
        Character, FavouriteAnime, FavouriteManga, FavouriteStaff, FavouriteStudio -> true
        else -> false
    }
}

// Each provider has its own launcher entry, with as many resizable instances as desired.
class WatchWidget : WidgetProvider(Kind.Watch)
class ReadWidget : WidgetProvider(Kind.Read)
class ScheduleWidget : WidgetProvider(Kind.Schedule)
class UpdatesWidget : WidgetProvider(Kind.Updates)
class LibraryWidget : WidgetProvider(Kind.Library)
class ShortcutsWidget : WidgetProvider(Kind.Shortcuts)
class StatsWidget : WidgetProvider(Kind.Stats)
class AnimeStatsWidget : WidgetProvider(Kind.AnimeStats)
class MangaStatsWidget : WidgetProvider(Kind.MangaStats)
class ActivityWidget : WidgetProvider(Kind.Activity)
class HistoryWidget : WidgetProvider(Kind.History)
class StreakWidget : WidgetProvider(Kind.Streak)
class FeedWidget : WidgetProvider(Kind.Feed)
class WeeklyWidget : WidgetProvider(Kind.Weekly)
class CharacterWidget : WidgetProvider(Kind.Character)
class FavouriteAnimeWidget : WidgetProvider(Kind.FavouriteAnime)
class FavouriteMangaWidget : WidgetProvider(Kind.FavouriteManga)
class FavouriteStaffWidget : WidgetProvider(Kind.FavouriteStaff)
class FavouriteStudioWidget : WidgetProvider(Kind.FavouriteStudio)
class CountdownWidget : WidgetProvider(Kind.Countdown) {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != AIRING) return super.onReceive(context, intent)
        val manager = AppWidgetManager.getInstance(context)
        val ids = manager.getAppWidgetIds(ComponentName(context, CountdownWidget::class.java))
        if (ids.isNotEmpty()) onUpdate(context, manager, ids)
    }

    override fun onDisabled(context: Context) = schedule(context, null)

    companion object {
        private const val AIRING = "com.emp0ry.mirushin.widgets.AIRING"

        // One non-wakeup alarm for all instances. The regular provider refresh is a
        // fallback if Android defers delivery while asleep or revokes alarm access.
        fun schedule(context: Context, at: Long?) {
            val alarms = context.getSystemService(Context.ALARM_SERVICE) as? AlarmManager ?: return
            val intent = Intent(context, CountdownWidget::class.java).setAction(AIRING)
            val refresh = PendingIntent.getBroadcast(context, 0, intent, PendingIntent.FLAG_IMMUTABLE)
            if (at == null) {
                alarms.cancel(refresh)
                return
            }
            try {
                if (Build.VERSION.SDK_INT < 31 || alarms.canScheduleExactAlarms()) {
                    alarms.setExact(AlarmManager.RTC, at, refresh)
                    return
                }
            } catch (_: SecurityException) {
                // Access can change between the check and setExact. Never prompt for it.
            }
            alarms.setWindow(AlarmManager.RTC, at, 10 * DateUtils.MINUTE_IN_MILLIS, refresh)
        }
    }
}

abstract class WidgetProvider internal constructor(private val kind: Kind) : AppWidgetProvider() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != WidgetRefresh.ACTION) return super.onReceive(context, intent)
        if (kind != Kind.Shortcuts) WidgetRefresh.request(context.applicationContext, goAsync())
    }

    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val result = goAsync()
        HomeWidgets.worker.execute {
            try {
                val data = WidgetSnapshot.load(context)
                HomeWidgets.render(context, manager, ids, kind, data)
            } finally {
                result.finish()
            }
        }
    }

    override fun onAppWidgetOptionsChanged(
        context: Context, manager: AppWidgetManager, id: Int, options: Bundle,
    ) = onUpdate(context, manager, intArrayOf(id))
}

internal object HomeWidgets {
    // Serialize cache replacement, launcher resizes and periodic schedule updates off the UI thread.
    val worker = Executors.newSingleThreadExecutor()

    fun bind(context: Context, messenger: BinaryMessenger, refresh: WidgetRefresh? = null) {
        val channel = MethodChannel(messenger, "mirushin/widgets")
        if (refresh == null) WidgetRefresh.attach(messenger, channel)
        val current = { refresh?.finished != true }
        channel.setMethodCallHandler { call, result ->
            if (refresh != null && call.method == "complete") {
                result.success(null)
                refresh.complete(call.arguments == true)
                return@setMethodCallHandler
            }
            if (call.method != "active" && call.method != "update") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            worker.execute {
                if (!current()) return@execute
                try {
                    val manager = AppWidgetManager.getInstance(context)
                    val pinned = Kind.entries.associateWith { kind ->
                        manager.getAppWidgetIds(ComponentName(context, kind.receiver))
                    }.filterValues { it.isNotEmpty() }
                    if (call.method == "active") {
                        if (current()) result.success(pinned.keys.map { it.key })
                    } else {
                        val snapshot = WidgetSnapshot.forUpdate(
                            context,
                            JSONObject(requireNotNull(call.argument<String>("json"))),
                            call.argument<Map<String, ByteArray>>("images").orEmpty(),
                        )
                        if (!snapshot.save(context, current)) return@execute
                        pinned.forEach { (kind, ids) ->
                            render(context, manager, ids, kind, snapshot)
                        }
                        if (current()) result.success(true)
                    }
                } catch (error: Exception) {
                    if (current()) result.error("widgets", error.javaClass.simpleName, null)
                }
            }
        }
    }

    fun unbind(messenger: BinaryMessenger) = WidgetRefresh.detach(messenger)

    fun render(
        context: Context, manager: AppWidgetManager, ids: IntArray, kind: Kind, data: WidgetSnapshot,
    ) {
        val layout = WidgetLayout(context, kind, data)
        ids.forEach { id ->
            try {
                manager.updateAppWidget(id, layout.build(manager.getAppWidgetOptions(id)))
            } catch (error: Exception) {
                // A launcher may reject a bitmap on a small screen. Never leave the old account visible.
                Log.w("MiruWidgets", "Widget update failed: " + error.javaClass.simpleName)
                runCatching { manager.updateAppWidget(id, WidgetLayout(context, kind, WidgetSnapshot()).empty()) }
            }
        }
        if (kind == Kind.Countdown) {
            runCatching { CountdownWidget.schedule(context, layout.nextAiringMillis) }
                .onFailure { Log.w("MiruWidgets", "Airing refresh unavailable: " + it.javaClass.simpleName) }
        }
    }
}

/**
 * A single versioned file keeps text and thumbnails together across process restarts.
 * Only thumbnails referenced by the current cards are retained. No user-derived
 * paths, cloud backups, external storage or network calls are involved.
 */
internal class WidgetSnapshot(
    val cards: JSONObject = JSONObject(),
    val images: Map<String, ByteArray> = emptyMap(),
) {
    fun save(context: Context, current: () -> Boolean = { true }): Boolean {
        if (!current()) return false
        val target = storage(context)
        if (cards.length() == 0) {
            target.delete()
            return true
        }
        val stream = target.startWrite()
        try {
            val output = DataOutputStream(stream.buffered())
            output.writeBlock(cards.toString().toByteArray(), MAX_JSON)
            require(images.size <= MAX_FILES)
            output.writeInt(images.size)
            var remaining = MAX_TOTAL
            for ((id, bytes) in images) {
                output.writeUTF(id)
                output.writeBlock(bytes, minOf(remaining, MAX_IMAGE))
                remaining -= bytes.size
            }
            output.flush()
            // A foreground engine or receiver timeout may supersede the
            // headless refresh while thumbnails are being written.
            if (!current()) {
                target.failWrite(stream)
                return false
            }
            target.finishWrite(stream)
            return true
        } catch (error: Exception) {
            target.failWrite(stream)
            throw error
        }
    }

    companion object {
        private const val MAX_JSON = 1_048_576
        private const val MAX_FILES = 24
        private const val MAX_IMAGE = 1_048_576
        private const val MAX_TOTAL = 8 * MAX_IMAGE

        fun forUpdate(
            context: Context, incoming: JSONObject, images: Map<String, ByteArray>,
        ): WidgetSnapshot {
            if (incoming.length() == 0) return WidgetSnapshot()
            val previous by lazy { load(context) }
            val cards = JSONObject()
            val rows = mutableListOf<JSONArray>()
            for (key in incoming.keys()) {
                var card = incoming.getJSONObject(key)
                // Only an explicit retry in the same account and visibility scope can
                // reuse a card. Empty, private and removed widgets must stay cleared.
                val fallback = card.opt("fallbackKey") as? String
                if (!fallback.isNullOrEmpty()) {
                    val cached = previous.cards.optJSONObject(key)
                    if (cached?.opt("cacheKey") == fallback) card = cached
                }
                cards.put(key, card)
                card.optJSONArray("items")?.let(rows::add)
            }

            // Flutter publishes text before thumbnails. Prefer each card's first image
            // before filling shelves, and keep only IDs still requested by these cards.
            val thumbnails = mutableMapOf<String, ByteArray>()
            var remaining = MAX_TOTAL
            val count = rows.maxOfOrNull { it.length() } ?: 0
            columns@ for (index in 0 until count) {
                for (row in rows) {
                    val id = row.optJSONObject(index)?.opt("image") as? String ?: continue
                    if (id.isEmpty() || id in thumbnails) continue
                    val bytes = images[id] ?: previous.images[id] ?: continue
                    if (bytes.size !in 1..minOf(remaining, MAX_IMAGE)) continue
                    thumbnails[id] = bytes
                    remaining -= bytes.size
                    if (thumbnails.size == MAX_FILES || remaining == 0) break@columns
                }
            }
            return WidgetSnapshot(cards, thumbnails)
        }

        private fun storage(context: Context) =
            AtomicFile(File(context.noBackupFilesDir, "widgets-v1"))

        private fun DataOutputStream.writeBlock(bytes: ByteArray, limit: Int) {
            require(bytes.size <= limit)
            writeInt(bytes.size)
            write(bytes)
        }

        private fun DataInputStream.readBlock(limit: Int): ByteArray {
            val size = readInt()
            require(size in 0..limit)
            return ByteArray(size).also { readFully(it) }
        }

        fun load(context: Context): WidgetSnapshot = try {
            DataInputStream(storage(context).openRead().buffered()).use { input ->
                val cards = JSONObject(input.readBlock(MAX_JSON).toString(Charsets.UTF_8))
                val count = input.readInt()
                require(count in 0..MAX_FILES)
                var remaining = MAX_TOTAL
                val images = buildMap {
                    repeat(count) {
                        val id = input.readUTF()
                        val image = input.readBlock(minOf(remaining, MAX_IMAGE))
                        remaining -= image.size
                        put(id, image)
                    }
                }
                WidgetSnapshot(cards, images)
            }
        } catch (_: Exception) {
            WidgetSnapshot()
        }
    }
}
