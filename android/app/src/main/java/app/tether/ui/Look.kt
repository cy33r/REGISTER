package app.tether.ui

import android.content.Context
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.drawable.GradientDrawable
import android.view.View
import android.widget.TextView
import app.tether.R

// REGISTER 1.6: the pieces of the look both phones share (the iPhone's are in ios/Tether/App/Look.swift).

/** The sign of REGISTER: two phones and the bridge of dots between them. Dim while they are not linked. */
class BridgeView(ctx: Context) : View(ctx) {
    var linked = true
        set(v) { field = v; invalidate() }
    private val d = resources.displayMetrics.density
    private val line = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE; strokeWidth = 2.4f * d; strokeCap = Paint.Cap.ROUND }
    private val dot = Paint(Paint.ANTI_ALIAS_FLAG)
    private val phone = RectF()

    init { importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO }

    override fun onDraw(c: Canvas) {
        val colour = context.getColor(R.color.mint)
        line.color = colour; dot.color = colour
        val h = 34 * d; val w = 23 * d; val top = (height - h) / 2f
        for (x in floatArrayOf(line.strokeWidth, width - w - line.strokeWidth)) {
            phone.set(x, top, x + w, top + h)
            c.drawRoundRect(phone, 6 * d, 6 * d, line)
            c.drawLine(x + w / 2 - 3 * d, top + h - 5.5f * d, x + w / 2 + 3 * d, top + h - 5.5f * d, line)
        }
        // Nine dots on an arc; without a link the middle of the bridge is missing.
        val from = w + 20 * d; val step = (width - 2 * from) / 8f
        for (i in 0..8) {
            val off = kotlin.math.abs(i - 4)
            dot.alpha = if (linked) 255 else if (off < 2) 0 else 110
            c.drawCircle(from + i * step, top + 5 * d + off * off * 1.5f * d, (if (off < 2) 3.5f else if (off < 4) 3f else 2.5f) * d, dot)
        }
    }
}

/**
 * One character drawn exactly in the middle of its view, by the outline it really has: a font's line box puts "*" high
 * and Persian digits off centre. [getText] stays the plain digit (TalkBack, tests); [persian] only draws it as ۰–۹.
 */
class GlyphView(ctx: Context, private val persian: Boolean) : TextView(ctx) {
    private val box = Rect()
    override fun onDraw(c: Canvas) {
        val t = text.map { if (persian && it in '0'..'9') '۰' + (it - '0') else it }.joinToString("")
        val p = paint
        p.color = currentTextColor
        p.getTextBounds(t, 0, t.length, box)
        c.drawText(t, width / 2f - box.exactCenterX(), height / 2f - box.exactCenterY(), p)
    }
}

/** Rounded shapes of the look. */
object Look {
    fun shape(ctx: Context, colorId: Int, radiusDp: Int) = GradientDrawable().apply {
        setColor(ctx.getColor(colorId)); cornerRadius = radiusDp * ctx.resources.displayMetrics.density
    }
}
