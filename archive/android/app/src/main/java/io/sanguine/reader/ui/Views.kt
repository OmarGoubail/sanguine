package io.sanguine.reader.ui

import android.app.Activity
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.Path
import android.os.Build
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import kotlin.math.roundToInt

/** Pads [root] by the system bars and paints them paper with dark icons, as Studio's Android frame. */
@Suppress("DEPRECATION")
fun Activity.inkWindow(root: View) {
    window.statusBarColor = Ink.paper
    window.navigationBarColor = Ink.paper
    if (Build.VERSION.SDK_INT >= 30) {
        window.insetsController?.setSystemBarsAppearance(
            WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS or WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS,
            WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS or WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS,
        )
    } else {
        window.decorView.systemUiVisibility = View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR or View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR
    }
    root.setOnApplyWindowInsetsListener { v, insets ->
        if (Build.VERSION.SDK_INT >= 30) {
            val i = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout())
            v.setPadding(i.left, i.top, i.right, i.bottom)
        } else {
            v.setPadding(insets.systemWindowInsetLeft, insets.systemWindowInsetTop, insets.systemWindowInsetRight, insets.systemWindowInsetBottom)
        }
        insets
    }
}

/** Studio's line icons: 24-unit paths, 2-unit stroke, round caps. */
class Icon(ctx: Context, private val kind: String) : View(ctx) {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
        color = Ink.ink
    }

    fun tint(color: Int) = apply { paint.color = color; invalidate() }

    override fun onDraw(c: Canvas) {
        val s = context.dp(22) / 24f
        c.save()
        c.translate((width - context.dp(22)) / 2f, (height - context.dp(22)) / 2f)
        c.scale(s, s)
        paint.strokeWidth = 2f
        val p = Path()
        when (kind) {
            "plus" -> { p.moveTo(12f, 5f); p.lineTo(12f, 19f); p.moveTo(5f, 12f); p.lineTo(19f, 12f) }
            "close" -> { p.moveTo(6f, 6f); p.lineTo(18f, 18f); p.moveTo(18f, 6f); p.lineTo(6f, 18f) }
            "back" -> { p.moveTo(15f, 5f); p.lineTo(8f, 12f); p.lineTo(15f, 19f) }
        }
        c.drawPath(p, paint)
        c.restore()
    }
}

/** Draws the engine's page. Reports its pixel size so the engine lays out exactly this area. */
class PageView(ctx: Context, private val onSize: (Int, Int) -> Unit) : View(ctx) {
    var bitmap: Bitmap? = null
        set(value) { field = value; invalidate() }

    init {
        setBackgroundColor(Ink.paper)
        isFocusable = true
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        if (w > 0 && h > 0) onSize(w, h)
    }

    private val scaled = Paint(Paint.FILTER_BITMAP_FLAG)

    override fun onDraw(c: Canvas) {
        val b = bitmap ?: return
        // A page past the engine's pixel limit arrives smaller and is scaled to the view's height.
        // A page capped at the reading measure is narrower than the view and is centred.
        val k = if (b.height < height) height / b.height.toFloat() else 1f
        c.save()
        c.translate(((width - b.width * k) / 2).coerceAtLeast(0f), 0f)
        c.scale(k, k)
        c.drawBitmap(b, 0f, 0f, if (k != 1f) scaled else null)
        c.restore()
    }

    companion object {
        /** Maps engine gray (0 ink, 255 paper) onto the theme's ink and paper. */
        fun toBitmap(w: Int, h: Int, gray: ByteArray): Bitmap {
            val lut = Ink.grayToTheme
            val argb = IntArray(w * h) { lut[gray[it].toInt() and 0xff] }
            return Bitmap.createBitmap(argb, w, h, Bitmap.Config.ARGB_8888)
        }
    }
}

/**
 * Studio's reader footer: three columns `minmax(0,1fr) clamp(56px,36%,260px) minmax(0,1fr)` with a 12 px gap.
 * The bar stays centred on the page at every width. Each side text takes the longest of its forms that fits.
 */
class ProgressFooter(ctx: Context) : View(ctx) {
    private var fraction = 0f
    private var left = listOf<String>()
    private var right = listOf<String>()
    private val text = Paint(Paint.ANTI_ALIAS_FLAG).apply { typeface = Ink.mono; color = Ink.muted; textSize = ctx.sp(11) }
    private val track = Paint().apply { color = Ink.soft }
    private val fill = Paint().apply { color = Ink.ink }
    var sidePadding = ctx.dp(24)

    fun show(fraction: Double, left: List<String>, right: List<String>, spoken: String) {
        this.fraction = fraction.toFloat().coerceIn(0f, 1f)
        this.left = left
        this.right = right
        contentDescription = spoken
        invalidate()
    }

    /** The bar's span inside this view, for tests and layout checks. */
    fun barSpan(): Pair<Int, Int> {
        val inner = width - 2 * sidePadding
        val gap = context.dp(12)
        val bar = (inner * 0.36f).roundToInt().coerceIn(context.dp(56), context.dp(260)).coerceAtMost(maxOf(0, inner - 2 * gap))
        val start = sidePadding + (inner - bar) / 2
        return start to start + bar
    }

    override fun onDraw(c: Canvas) {
        val (b0, b1) = barSpan()
        val gap = context.dp(12)
        val mid = height / 2f
        val h = context.dp(3).toFloat()
        c.drawRect(b0.toFloat(), mid - h / 2, b1.toFloat(), mid + h / 2, track)
        c.drawRect(b0.toFloat(), mid - h / 2, b0 + (b1 - b0) * fraction, mid + h / 2, fill)
        val base = mid - (text.descent() + text.ascent()) / 2
        fit(left, (b0 - gap - sidePadding).toFloat())?.let { c.drawText(it, sidePadding.toFloat(), base, text) }
        fit(right, (width - sidePadding - b1 - gap).toFloat())?.let { c.drawText(it, width - sidePadding - text.measureText(it), base, text) }
    }

    private fun fit(forms: List<String>, room: Float): String? = forms.firstOrNull { text.measureText(it) <= room }
}
