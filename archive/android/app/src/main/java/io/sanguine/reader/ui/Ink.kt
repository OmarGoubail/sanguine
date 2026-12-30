package io.sanguine.reader.ui

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Typeface
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.graphics.drawable.StateListDrawable
import android.text.TextUtils
import android.util.TypedValue
import android.view.Gravity
import android.widget.TextView
import io.sanguine.reader.SanguineApp

/** Studio phone.html "Blood" theme: Full contrast, Bold rules, Sharp corners. */
object Ink {
    val paper = Color.parseColor("#fff8f0")
    val ink = Color.parseColor("#261518")
    val red = Color.parseColor("#991b32")
    val muted = mix(ink, paper, 0.30f)
    val soft = mix(ink, paper, 0.92f)
    val press = mix(ink, paper, 0.80f)

    fun mix(a: Int, b: Int, k: Float): Int = Color.rgb(
        (Color.red(a) * (1 - k) + Color.red(b) * k).toInt(),
        (Color.green(a) * (1 - k) + Color.green(b) * k).toInt(),
        (Color.blue(a) * (1 - k) + Color.blue(b) * k).toInt(),
    )

    fun serif(ctx: Context, bold: Boolean = true): Typeface =
        (ctx.applicationContext as? SanguineApp)?.serif(bold) ?: Typeface.create(Typeface.SERIF, if (bold) Typeface.BOLD else Typeface.NORMAL)

    val mono: Typeface = Typeface.MONOSPACE
    val monoBold: Typeface = Typeface.create(Typeface.MONOSPACE, Typeface.BOLD)

    /** 256 colors for engine gray levels, from ink at 0 to paper at 255. */
    val grayToTheme = IntArray(256) { g -> mix(ink, paper, g / 255f) }
}

fun Context.dp(v: Number): Int = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v.toFloat(), resources.displayMetrics).toInt()
fun Context.sp(v: Number): Float = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_SP, v.toFloat(), resources.displayMetrics)

fun Context.text(
    s: CharSequence = "",
    sizeSp: Float = 15f,
    color: Int = Ink.ink,
    face: Typeface? = null,
    caps: Boolean = false,
    tracking: Float = 0f,
    lines: Int = 0,
): TextView = TextView(this).apply {
    text = s
    setTextSize(TypedValue.COMPLEX_UNIT_SP, sizeSp)
    setTextColor(color)
    face?.let { typeface = it }
    isAllCaps = caps
    letterSpacing = tracking
    includeFontPadding = false
    if (lines > 0) { maxLines = lines; ellipsize = TextUtils.TruncateAt.END }
}

/** A mono, uppercase red section label, like `.section`. */
fun Context.sectionLabel(s: String) = text(s, 12f, Ink.red, Ink.monoBold, caps = true, tracking = 0.08f).apply {
    gravity = Gravity.CENTER_VERTICAL
    minHeight = dp(44)
}

/** The one primary action: red, square, paper text. */
fun Context.solidButton(label: String, onClick: () -> Unit) = text(label, 15f, Ink.paper, Typeface.DEFAULT_BOLD).apply {
    gravity = Gravity.CENTER
    minHeight = dp(46)
    setPadding(dp(16), 0, dp(16), 0)
    background = pressable(Ink.red, Ink.mix(Ink.red, Ink.ink, 0.35f))
    isClickable = true
    isFocusable = true
    setOnClickListener { onClick() }
}

fun Context.outlineButton(label: String, onClick: () -> Unit) = text(label, 15f, Ink.ink, Typeface.DEFAULT_BOLD).apply {
    gravity = Gravity.CENTER
    minHeight = dp(46)
    setPadding(dp(14), 0, dp(14), 0)
    background = pressable(Ink.paper, Ink.press, stroke = dp(1))
    isClickable = true
    isFocusable = true
    setOnClickListener { onClick() }
}

fun pressable(color: Int, pressed: Int, stroke: Int = 0): Drawable {
    fun shape(c: Int) = GradientDrawable().apply { setColor(c); cornerRadius = 0f; if (stroke > 0) setStroke(stroke, Ink.ink) }
    return StateListDrawable().apply {
        addState(intArrayOf(android.R.attr.state_pressed), shape(pressed))
        addState(intArrayOf(), shape(color))
    }
}

/** A plain background with rules on chosen edges, like Studio's `border-*: var(--rule)`. */
class Rules(
    private val fill: Int,
    private val top: Int = 0,
    private val bottom: Int = 0,
    private val left: Int = 0,
    private val right: Int = 0,
    private val color: Int = Ink.ink,
) : Drawable() {
    private val paint = Paint().apply { this.color = this@Rules.color }
    override fun draw(c: Canvas) {
        val b = bounds
        c.drawColor(fill)
        if (top > 0) c.drawRect(b.left.toFloat(), b.top.toFloat(), b.right.toFloat(), (b.top + top).toFloat(), paint)
        if (bottom > 0) c.drawRect(b.left.toFloat(), (b.bottom - bottom).toFloat(), b.right.toFloat(), b.bottom.toFloat(), paint)
        if (left > 0) c.drawRect(b.left.toFloat(), b.top.toFloat(), (b.left + left).toFloat(), b.bottom.toFloat(), paint)
        if (right > 0) c.drawRect((b.right - right).toFloat(), b.top.toFloat(), b.right.toFloat(), b.bottom.toFloat(), paint)
    }
    override fun setAlpha(alpha: Int) {}
    override fun setColorFilter(cf: android.graphics.ColorFilter?) {}
    @Deprecated("Deprecated in Java")
    override fun getOpacity() = android.graphics.PixelFormat.OPAQUE
}

/** A pressed state over a [Rules] background, for icon buttons in rule bars. */
fun ruled(fill: Int, left: Int = 0, top: Int = 0): Drawable = StateListDrawable().apply {
    addState(intArrayOf(android.R.attr.state_pressed), Rules(Ink.press, left = left, top = top))
    addState(intArrayOf(), Rules(fill, left = left, top = top))
}
