package com.emp0ry.mirushin.widgets

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint

// Draw only the graph marks. All titles, values, labels and tap targets are native views.
internal object WidgetCharts {
    fun progress(fraction: Double, accent: Int, ink: Int): Bitmap {
        val bitmap = Bitmap.createBitmap(480, 8, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        paint.color = ink
        paint.alpha = 55
        canvas.drawRoundRect(0f, 0f, 480f, 8f, 4f, 4f, paint)
        paint.color = accent
        canvas.drawRoundRect(0f, 0f, fraction.toFloat() * 480, 8f, 4f, 4f, paint)
        return bitmap
    }

    fun plot(
        days: List<Int>, kind: Kind, width: Int, height: Int, accent: Int, ink: Int,
    ): Bitmap {
        val weekly = kind == Kind.Weekly
        val w = (width * 2).coerceIn(80, 640)
        val h = height.coerceIn(60, 300)
        val bitmap = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val canvas = Canvas(bitmap)
        val paint = Paint(Paint.ANTI_ALIAS_FLAG)
        if (weekly) {
            val recent = days.takeLast(7)
            val max = recent.max().coerceAtLeast(1)
            val step = w / 7f
            val radius = minOf(step * .24f, 10f)
            for ((i, count) in recent.withIndex()) {
                val x = (i + .5f) * step
                val top = h - ((h - 4f) * count / max).coerceAtLeast(4f)
                paint.color = if (count == 0) ink else accent
                paint.alpha = when {
                    count == 0 -> 40
                    i == recent.lastIndex -> 255
                    else -> 155
                }
                canvas.drawRoundRect(x - step * .31f, top, x + step * .31f, h.toFloat(),
                    radius, radius, paint)
            }
        } else {
            // One column per seven days. The most recent day is always bottom right.
            val columns = (w * 7 / h).coerceIn(6, 23)
            val recent = days.takeLast(columns * 7)
            val max = recent.max().coerceAtLeast(1)
            val step = minOf(w.toFloat() / columns, h / 7f)
            val dot = step * .79f
            val offset = (w - columns * step) / 2
            for ((i, count) in recent.withIndex()) {
                val x = offset + i / 7 * step
                val y = i % 7 * step
                paint.color = if (count == 0) ink else accent
                paint.alpha = if (count == 0) 28 else 105 + (150f * count / max).toInt()
                canvas.drawRoundRect(x, y, x + dot, y + dot, dot / 4, dot / 4, paint)
                if (i == recent.lastIndex) {
                    paint.color = if (Color.red(ink) > 128) Color.WHITE else Color.BLACK
                    canvas.drawCircle(x + dot / 2, y + dot / 2, dot / 6, paint)
                }
            }
        }
        return bitmap
    }
}
