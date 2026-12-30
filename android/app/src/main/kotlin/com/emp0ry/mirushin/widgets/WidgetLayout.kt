package com.emp0ry.mirushin.widgets

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.text.format.DateUtils
import android.util.SizeF
import android.util.TypedValue
import android.view.View
import android.widget.RemoteViews
import com.emp0ry.mirushin.MainActivity
import com.emp0ry.mirushin.R
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.math.roundToInt

private fun JSONObject.rows(field: String): List<JSONObject> {
    val rows = optJSONArray(field) ?: return emptyList()
    return (0 until rows.length()).mapNotNull { rows.optJSONObject(it) }
}

internal class WidgetLayout(
    private val context: Context,
    private val kind: Kind,
    private val snapshot: WidgetSnapshot,
) {
    private val card = snapshot.cards.optJSONObject(kind.key) ?: JSONObject()
    private val now = System.currentTimeMillis()
    private val items = card.rows("items").let { rows ->
        when {
            kind.isFavourite -> rows.take(1)
            kind == Kind.Schedule || kind == Kind.Countdown -> rows.filter { it.optLong("time") > now / 1000 }
            else -> rows
        }
    }
    val nextAiringMillis = items.firstOrNull()?.optLong("time")?.times(1000)
    private val metrics = card.rows("metrics")
    private val link = card.optString("link")
    private val config = context.resources.configuration
    private val background = card.optString("background")
    private val artwork = background != "solid" && background != "transparent"
    private val solid = if (background == "solid") {
        val rgb = card.optInt("color", -1).takeIf { it in 0..0xFFFFFF } ?: 0x191933
        rgb or 0xFF000000.toInt()
    } else null
    // Above this relative luminance, black has better contrast than white.
    private val light = solid?.let { Color.luminance(it) > 0.179f } ?: when (card.optString("theme")) {
        "light" -> true
        "dark" -> false
        else -> config.uiMode and Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_NO
    }
    private val ink = when {
        solid != null -> if (light) Color.BLACK else Color.WHITE
        light -> 0xFF17152B.toInt()
        else -> 0xFFFAF9FF.toInt()
    }
    private val muted = if (solid != null) ink else if (light) 0xFF534F66.toInt() else 0xFFD8D5E8.toInt()
    private val accent = if (solid != null) ink else when (kind) {
        Kind.Read, Kind.Activity, Kind.Library, Kind.FavouriteManga, Kind.MangaStats ->
            if (light) 0xFF046C61 else 0xFF74F5D6
        Kind.Streak, Kind.Countdown, Kind.Updates -> if (light) 0xFFA83C24 else 0xFFFF9A7D
        Kind.Schedule, Kind.Weekly, Kind.History, Kind.FavouriteStudio -> if (light) 0xFF2354AC else 0xFF8DCAFF
        Kind.Character, Kind.Feed, Kind.FavouriteStaff -> if (light) 0xFFA92464 else 0xFFFFACD8
        else -> if (light) 0xFF6137BA else 0xFFCCB8FF
    }.toInt()
    private val images = mutableMapOf<Pair<String, Int>, Bitmap?>()
    private val actions = mutableMapOf<Uri, PendingIntent>()

    @Suppress("DEPRECATION")
    fun build(options: Bundle): RemoteViews {
        // New launchers supply exact sizes for each orientation/fold posture. Older launchers
        // expose portrait width/max height and landscape width/min height separately.
        if (Build.VERSION.SDK_INT >= 31) {
            val sizes = options.getParcelableArrayList<SizeF>(AppWidgetManager.OPTION_APPWIDGET_SIZES)
                .orEmpty().filter { it.width > 0 && it.height > 0 }.distinct()
            if (sizes.size in 1..4) {
                return RemoteViews(sizes.associateWith { layout(it.width.toInt(), it.height.toInt()) })
            }
        }
        fun size(name: String, fallback: Int) = options.getInt(name).takeIf { it > 0 } ?: fallback
        val w = size(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH, 150)
        val h = size(AppWidgetManager.OPTION_APPWIDGET_MIN_HEIGHT, 120)
        val portrait = layout(w, size(AppWidgetManager.OPTION_APPWIDGET_MAX_HEIGHT, h))
        val landscape = layout(size(AppWidgetManager.OPTION_APPWIDGET_MAX_WIDTH, w), h)
        return RemoteViews(landscape, portrait)
    }

    fun empty() = layout(140, 110)

    private fun dp(size: Int) = (context.resources.displayMetrics.density * size).roundToInt()
    private fun views(resource: Int) = RemoteViews(context.packageName, resource)
    private fun RemoteViews.show(id: Int, visible: Boolean) =
        setViewVisibility(id, if (visible) View.VISIBLE else View.GONE)

    private fun RemoteViews.text(id: Int, text: String, size: Int, color: Int = ink) {
        show(id, text.isNotBlank())
        setTextViewText(id, text)
        // Cap the effective scale to keep labels within fixed launcher cells.
        setTextViewTextSize(id, TypedValue.COMPLEX_UNIT_DIP, size * config.fontScale.coerceIn(.9f, 1.2f))
        setTextColor(id, color)
    }

    private fun RemoteViews.tap(id: Int, url: String) {
        val uri = Uri.parse(url).takeIf { it.scheme == "mirushin" && it.host == "widget" }
            ?: Uri.parse("mirushin://widget/settings")
        val action = actions.getOrPut(uri) {
            val intent = Intent(Intent.ACTION_VIEW, uri, context, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            PendingIntent.getActivity(context, 0, intent, PendingIntent.FLAG_IMMUTABLE)
        }
        setOnClickPendingIntent(id, action)
    }

    // Reuse decoded bitmaps across orientations. Flutter normally sends thumbnails <=500px.
    private fun image(item: JSONObject?, limit: Int): Bitmap? {
        val key = item?.optString("image") ?: return null
        val bytes = snapshot.images[key] ?: return null
        return images.getOrPut(key to limit) {
            val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
            val side = maxOf(options.outWidth, options.outHeight)
            if (side !in 1..2048) return@getOrPut null
            options.inJustDecodeBounds = false
            while (side / options.inSampleSize.coerceAtLeast(1) > limit) {
                options.inSampleSize = options.inSampleSize.coerceAtLeast(1) * 2
            }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
        }
    }

    private val emblem by lazy { icon(kind.icon, 144) }
    private val refresh by lazy { icon(R.drawable.widget_icon_refresh, dp(18)) }
    private val refreshAction by lazy {
        val intent = Intent(context, kind.receiver).setAction(WidgetRefresh.ACTION)
        PendingIntent.getBroadcast(context, 0, intent, PendingIntent.FLAG_IMMUTABLE)
    }

    private fun icon(resource: Int, side: Int = dp(20)): Bitmap {
        val bitmap = Bitmap.createBitmap(side, side, Bitmap.Config.ARGB_8888)
        context.getDrawable(resource)?.mutate()?.apply {
            setTint(accent)
            setBounds(0, 0, side, side)
            draw(Canvas(bitmap))
        }
        return bitmap
    }

    private fun layout(width: Int, height: Int) = views(R.layout.widget_card).apply {
        val wide = width >= 215
        val padding = when {
            width < 130 || height < 128 -> 10
            wide && height > 215 -> 17
            else -> 13
        }
        val edge = dp(padding)
        // Preserve the full height of the countdown. Static shortcuts
        // have no refresh target and keep their normal symmetric insets.
        val showRefresh = kind != Kind.Shortcuts
        val rightInset = if (!showRefresh) padding else if (wide) 48 else padding + 24
        val contentWidth = width - rightInset - padding
        val body = height - 2 * padding - 18
        val rowCount = (body / 48).coerceIn(0, 6)
        val first = items.firstOrNull()
        val shelf = wide && kind == Kind.Library && items.size > 1 && body >= 68
        val list = wide && rowCount >= 2 && items.size > 1 &&
            kind in setOf(Kind.Schedule, Kind.History, Kind.Updates, Kind.Feed)
        val cover = artwork && !list && !shelf && kind != Kind.Shortcuts
        val showHeader = kind != Kind.Shortcuts || height >= 148 || wide
        val countdown = kind == Kind.Countdown && first != null
        // Set all layers on every update because launchers can reapply an existing view.
        setInt(R.id.widget_root, "setBackgroundResource", when {
            artwork -> R.drawable.widget_background
            solid != null -> R.drawable.widget_solid
            else -> 0
        })
        setViewPadding(R.id.widget_column, edge, edge, edge, edge)
        setViewPadding(R.id.widget_body, 0, 0, dp(rightInset) - edge, 0)
        show(R.id.widget_refresh, showRefresh)
        if (showRefresh) {
            setViewPadding(R.id.widget_refresh, dp(rightInset) - edge - refresh.width,
                dp(48) - edge - refresh.height, edge, edge)
            setImageViewBitmap(R.id.widget_refresh, refresh)
            val refreshLabel = if (Locale.getDefault().language == "ja") "ウィジェットを更新"
                else context.getString(R.string.widget_refresh)
            setContentDescription(R.id.widget_refresh, refreshLabel)
            setOnClickPendingIntent(R.id.widget_refresh, refreshAction)
        }
        val art = if (cover) image(first, 512) else null
        setImageViewBitmap(R.id.widget_cover, art)
        // AniList studios have no poster. Keep a visible motif even without artwork.
        val showEmblem = artwork && kind.isFavourite && first != null && art == null
        show(R.id.widget_emblem, showEmblem)
        if (showEmblem) {
            val side = minOf(width, height) / 2
            setViewPadding(R.id.widget_emblem, dp(width - side - padding), dp(padding + 10),
                edge, dp(height - side - padding - 10))
            setImageViewBitmap(R.id.widget_emblem, emblem)
        }
        setImageViewResource(R.id.widget_scrim, when {
            !artwork -> 0
            light -> R.drawable.widget_scrim_light
            else -> R.drawable.widget_scrim
        })
        val dim = kind.isStats || (cover && items.size > 1 && body >= 158)
        setInt(R.id.widget_column, "setBackgroundColor", when {
            !artwork -> solid ?: 0
            !dim -> 0
            light -> 0xB3FCFBFF.toInt()
            else -> 0xB30D1229.toInt()
        })
        val title = card.optString("title").ifEmpty { context.getString(kind.title) }
        show(R.id.widget_header, showHeader || first == null)
        setImageViewBitmap(R.id.widget_icon, icon(kind.icon))
        val heading = if (countdown && !wide) first!!.optString("subtitle").ifBlank { title } else title
        text(R.id.widget_heading, heading, if (wide) 13 else 11)
        val badge = when {
            countdown && wide -> relative()
            width >= 278 -> "MIRUSHIN"
            else -> ""
        }
        text(R.id.widget_badge, badge, if (countdown) 12 else 10, if (countdown) accent else muted)
        tap(R.id.widget_root, link)
        tap(R.id.widget_header, link)
        removeAllViews(R.id.widget_body)
        when {
            metrics.isNotEmpty() -> numbers(contentWidth, body)
            first == null -> {
                val empty = card.optString("empty").ifEmpty { context.getString(R.string.widget_open) }
                val message = views(R.layout.widget_hero).apply {
                    text(R.id.widget_name, empty, if (wide) 17 else 13)
                    setInt(R.id.widget_name, "setMaxLines", if (body < 64) 2 else 3)
                    show(R.id.widget_info, false)
                    show(R.id.widget_detail, false)
                    show(R.id.widget_progress, false)
                }
                addView(R.id.widget_body, message)
            }
            kind == Kind.Shortcuts -> shortcuts(wide, height)
            shelf -> shelf(width, body)
            list -> items.take(rowCount).forEach { addView(R.id.widget_body, row(it)) }
            else -> {
                val extra = ((body - 105) / 48).coerceIn(0, minOf(5, items.size - 1))
                addView(R.id.widget_body, hero(first, wide, contentWidth, body - extra * 48))
                items.drop(1).take(extra).forEach { addView(R.id.widget_body, row(it)) }
            }
        }
    }

    // A launcher Chronometer continues below zero if a refresh is deferred. Keep
    // the exact local air time visible, even in the smallest two-column widget.
    private fun relative(): String {
        val at = nextAiringMillis ?: return ""
        if (at - now < DateUtils.HOUR_IN_MILLIS) return context.getString(R.string.widget_within_hour)
        return DateUtils.getRelativeTimeSpanString(at, now, DateUtils.HOUR_IN_MILLIS,
            DateUtils.FORMAT_ABBREV_RELATIVE).toString()
    }

    private fun hero(item: JSONObject, wide: Boolean, width: Int, body: Int) = views(R.layout.widget_hero).apply {
        val progress = item.optDouble("progress", -1.0)
        val countdown = kind == Kind.Countdown
        val subtitle = if (countdown && !wide) relative() else item.optString("subtitle")
        val detail = if (countdown) {
            val pattern = if (width < 95) "d.MM HH:mm" else "d MMM, HH:mm"
            SimpleDateFormat(pattern, Locale.getDefault()).format(Date(item.optLong("time") * 1000))
        } else item.optString("detail")
        val compact = body < 83
        val split = countdown || (!wide && !compact)
        val font = when {
            wide && body >= 110 -> 23
            wide -> 18
            compact -> 15
            else -> 17
        }
        tap(R.id.widget_hero, item.optString("link"))
        if (kind.isFavourite && solid != null) {
            val poster = image(item, 320)
            show(R.id.widget_hero_art, poster != null)
            setImageViewBitmap(R.id.widget_hero_art, poster)
        }
        text(R.id.widget_name, item.optString("title"), font)
        setInt(R.id.widget_name, "setMaxLines", if (body >= (if (wide) 92 else 98)) 2 else 1)
        text(R.id.widget_info, if (split) subtitle else join(subtitle, detail),
            if (wide) 13 else 11, if (kind == Kind.Feed) ink else accent)
        text(R.id.widget_detail, if (split) detail else "", if (countdown && !wide) 10 else 11, muted)
        show(R.id.widget_progress, progress in 0.0..1.0)
        if (progress in 0.0..1.0) {
            setImageViewBitmap(R.id.widget_progress, WidgetCharts.progress(progress, accent, ink))
        }
    }

    private fun join(vararg text: String) = text.filter { it.isNotBlank() }.joinToString("  ·  ")

    private fun row(item: JSONObject) = views(R.layout.widget_row).apply {
        val thumb = image(item, 144)
        show(R.id.widget_thumb, thumb != null)
        setImageViewBitmap(R.id.widget_thumb, thumb)
        text(R.id.widget_name, item.optString("title"), 14)
        text(R.id.widget_info, join(item.optString("subtitle"), item.optString("detail")), 11, muted)
        tap(R.id.widget_row, item.optString("link"))
    }

    private fun RemoteViews.shelf(width: Int, height: Int) {
        val columns = (width / 79).coerceIn(2, 5)
        val rows = if (height > 202) 2 else 1
        items.take(columns * rows).chunked(columns).forEach { titles ->
            val line = views(R.layout.widget_line)
            titles.forEach { item ->
                val tile = views(R.layout.widget_tile).apply {
                    val cover = image(item, 256)
                    setImageViewBitmap(R.id.widget_thumb, cover ?: icon(kind.icon))
                    text(R.id.widget_name, item.optString("title"), 11)
                    tap(R.id.widget_tile, item.optString("link"))
                }
                line.addView(R.id.widget_line, tile)
            }
            addView(R.id.widget_body, line)
        }
    }

    private fun RemoteViews.shortcuts(wide: Boolean, height: Int) {
        val columns = if (wide && height < 200) 4 else 2
        items.take(4).chunked(columns).forEach { actions ->
            val line = views(R.layout.widget_line)
            actions.forEach { item ->
                val link = item.optString("link")
                val symbol = when (Uri.parse(link).path) {
                    "/search" -> R.drawable.widget_icon_search
                    "/library" -> R.drawable.widget_icon_library
                    "/history" -> R.drawable.widget_icon_history
                    "/downloads" -> R.drawable.widget_icon_downloads
                    else -> kind.icon
                }
                val action = views(R.layout.widget_shortcut).apply {
                    if (!artwork) setInt(R.id.widget_shortcut, "setBackgroundColor", 0)
                    setImageViewBitmap(R.id.widget_symbol, icon(symbol))
                    text(R.id.widget_label, item.optString("title"), if (wide && columns == 2) 13 else 10)
                    tap(R.id.widget_shortcut, link)
                }
                line.addView(R.id.widget_line, action)
            }
            addView(R.id.widget_body, line)
        }
    }

    private fun RemoteViews.numbers(width: Int, height: Int) {
        val stats = kind.isStats
        val columns = when {
            stats && width >= 310 && height < 100 -> 4
            stats && width >= 156 -> 2
            width >= 218 -> 3
            width >= 140 -> 2
            else -> 1
        }
        val rows = if (stats) (height / 44).coerceIn(1, 4) else 1
        val groups = metrics.take(columns * rows).chunked(columns)
        groups.forEach { group ->
            val line = views(R.layout.widget_line)
            group.forEach { metric ->
                val cell = views(R.layout.widget_metric).apply {
                    val size = if (width / columns > 104 && height / groups.size > 60) 24 else 17
                    text(R.id.widget_value, metric.optString("value"), size,
                        if (metric === metrics.first()) accent else ink)
                    text(R.id.widget_label, metric.optString("label"), 10, muted)
                }
                line.addView(R.id.widget_line, cell)
            }
            addView(R.id.widget_body, line)
        }
        if (stats || height < 68) return
        val days = card.optJSONArray("days") ?: return
        val counts = List(days.length()) { days.optInt(it).coerceAtLeast(0) }
        if (counts.isEmpty()) return
        val chart = views(R.layout.widget_plot)
        val image = WidgetCharts.plot(counts, kind, width, height, accent, ink)
        chart.setImageViewBitmap(R.id.widget_plot, image)
        addView(R.id.widget_body, chart)
    }
}
