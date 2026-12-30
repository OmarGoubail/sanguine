package io.sanguine.reader.ui

import android.app.Activity
import android.os.Bundle
import android.view.GestureDetector
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import io.sanguine.reader.ReaderState
import io.sanguine.reader.ReadingController
import io.sanguine.reader.SanguineApp
import io.sanguine.reader.engine.Layout
import io.sanguine.reader.engine.PageCounter
import io.sanguine.reader.library.Book
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.math.abs
import kotlin.math.roundToInt

/**
 * The reader: the engine's page between a chapter header and the progress footer.
 * Left third turns back, right third turns forward, the middle shows the controls.
 * All engine calls run on one worker thread, which owns the [ReadingController].
 */
class ReaderActivity : Activity() {
    private val app get() = application as SanguineApp
    private lateinit var book: Book
    private lateinit var root: FrameLayout
    private lateinit var page: PageView
    private lateinit var chapter: TextView
    private lateinit var footer: ProgressFooter
    private lateinit var controls: View
    private lateinit var controlsChapter: TextView
    private var sheet: View? = null

    private val engine: ExecutorService = Executors.newSingleThreadExecutor { Thread(it, "sanguine-engine") }
    private var controller: ReadingController? = null
    /** Page counts run on a second engine session and thread, so the page never waits for them. */
    private val counting: ExecutorService = Executors.newSingleThreadExecutor { Thread(it, "sanguine-count") }
    private var counter: PageCounter? = null
    @Volatile private var pendingLayout: Layout? = null
    @Volatile private var closed = false

    /** The last state shown, for tests and screenshots. */
    var state: ReaderState? = null
        private set

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val found = intent.getStringExtra(BOOK)?.let { app.library.book(it) }
        if (found == null) { finish(); return }
        book = found
        app.library.markOpened(book.sha256)

        root = FrameLayout(this).apply { setBackgroundColor(Ink.paper) }
        val mx = dp(MARGIN_DP)
        val column = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        val head = LinearLayout(this).apply {
            gravity = Gravity.CENTER_VERTICAL
            setPadding(mx, 0, mx, 0)
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO_HIDE_DESCENDANTS
        }
        chapter = text("", 11f, Ink.muted, Ink.mono, caps = true, tracking = 0.09f, lines = 1)
        // The heading, such as "BOOK ONE: 1805 · CHAPTER I", gets two thirds; the book title the rest.
        head.addView(chapter, LinearLayout.LayoutParams(0, WRAP_CONTENT, 2f))
        head.addView(text(book.title, 11f, Ink.muted, Ink.mono, lines = 1).apply { gravity = Gravity.END },
            LinearLayout.LayoutParams(0, WRAP_CONTENT, 1f).apply { leftMargin = dp(10) })
        column.addView(head, LinearLayout.LayoutParams(MATCH_PARENT, dp(30)))
        page = PageView(this) { w, h -> layoutPage(w, h) }
        page.contentDescription = "Page. Tap the left third for back, the middle for controls, the right third for next."
        column.addView(page, LinearLayout.LayoutParams(MATCH_PARENT, 0, 1f))
        footer = ProgressFooter(this).apply { sidePadding = mx }
        column.addView(footer, LinearLayout.LayoutParams(MATCH_PARENT, dp(30)))
        root.addView(column)
        controls = controlsBar()
        root.addView(controls, FrameLayout.LayoutParams(MATCH_PARENT, dp(56), Gravity.TOP))
        setContentView(root)
        inkWindow(root)
        touches()

        val app = app
        val book = book
        engine.execute {
            if (closed) return@execute
            val file = app.library.file(book)
            if (file == null) { show(ReaderState.Failed(MISSING)); return@execute }
            controller = ReadingController({ app.engine.open(file, app.fontPrefix()) }, book.progress) { progress, pct, place ->
                app.library.savePosition(book.sha256, progress, pct, place)
            }
            val connect = { app.engine.open(file, app.fontPrefix()) }
            counting.execute { counter = PageCounter(connect) }
            applyLayout()
        }
    }

    /** Late results are dropped first. Queued work then drains and the engine closes on its own thread. */
    override fun onDestroy() {
        closed = true
        engine.execute { controller?.close(); controller = null }
        engine.shutdown()
        counting.execute { counter?.close(); counter = null }
        counting.shutdown()
        super.onDestroy()
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        when {
            sheet != null -> finish()
            controls.visibility == View.VISIBLE -> controls.visibility = View.GONE
            else -> @Suppress("DEPRECATION") super.onBackPressed()
        }
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean = when (keyCode) {
        KeyEvent.KEYCODE_DPAD_RIGHT, KeyEvent.KEYCODE_PAGE_DOWN, KeyEvent.KEYCODE_SPACE -> { turn(true); true }
        KeyEvent.KEYCODE_DPAD_LEFT, KeyEvent.KEYCODE_PAGE_UP -> { turn(false); true }
        else -> super.onKeyDown(keyCode, event)
    }

    /** Turns one page, as a tap in the right or left third does. */
    fun turn(forward: Boolean) {
        if (sheet != null) return
        engine.execute {
            val c = controller ?: return@execute
            if (!closed) c.turn(forward)?.let { show(it) }
        }
    }

    /** Waits for queued engine work. Tests use it; the app never blocks on the engine. */
    fun awaitEngine(seconds: Long = 30) {
        val done = java.util.concurrent.CountDownLatch(1)
        engine.execute { done.countDown() }
        done.await(seconds, TimeUnit.SECONDS)
    }

    private fun layoutPage(w: Int, h: Int) {
        pendingLayout = engineLayout(w, h, sp(TYPE_SP), dp(MARGIN_DP).toFloat())
        engine.execute { applyLayout() }
    }

    /** Runs on the engine thread. Only the newest size is laid out. A resize never saves. */
    private fun applyLayout() {
        if (closed) return
        val c = controller ?: return
        val l = pendingLayout ?: return
        pendingLayout = null
        show(c.layout(l))
    }

    /** Runs on the engine thread: builds the bitmap there and hands it to the UI. */
    private fun show(s: ReaderState) {
        val bitmap = (s as? ReaderState.Showing)?.page?.let { PageView.toBitmap(it.width, it.height, it.gray) }
        runOnUiThread {
            if (closed) return@runOnUiThread
            state = s
            when (s) {
                is ReaderState.Showing -> {
                    closeSheet()
                    page.bitmap = bitmap
                    val heading = s.place.takeUnless { sameWords(it, book.title) }.orEmpty()
                    chapter.text = heading
                    controlsChapter.text = heading.ifEmpty { book.author }
                    showFooter(s, null)
                    countPages(s)
                    page.announceForAccessibility(s.page.text.lineSequence().firstOrNull().orEmpty())
                }
                // A failure keeps the last confirmed page under the sheet, which blocks every tap on it.
                // The engine session behind it is already discarded.
                else -> {}
            }
            when (s) {
                is ReaderState.Showing -> {}
                is ReaderState.Unresolved -> showSheet(
                    "Can't find your place",
                    "The saved place is not in this copy of the book. It stays saved. Nothing changes until you choose.",
                    "Start from the beginning",
                    null,
                ) { closeSheet(); engine.execute { if (!closed) controller?.startFromBeginning()?.let { show(it) } } }
                is ReaderState.Failed ->
                    if (s.reason == MISSING) showSheet("Can't open this book", s.reason, "Back to Library", null) { finish() }
                    else showSheet("The page could not be drawn", "Your saved place is kept. Try again reopens it.", "Try again", s.reason) {
                        closeSheet(); engine.execute { if (!closed) controller?.retry()?.let { show(it) } }
                    }
            }
        }
    }

    /** Percent read on the left. Pages left in the chapter on the right once counted, else the chapter number. */
    private fun showFooter(s: ReaderState.Showing, pagesLeft: Int?) {
        val pct = LibraryActivity.percent(s.page.percentage)
        val c = s.chapter
        val n = s.chapters
        val (right, spoken) = when {
            pagesLeft == null && c > 0 -> listOf("Chapter $c of $n", "Ch. $c of $n", "$c/$n") to " Chapter $c of $n."
            pagesLeft == null -> emptyList<String>() to ""
            pagesLeft == 0 -> listOf("Last page of chapter", "Last page", "Last p", "End") to " Last page of the chapter."
            else -> {
                val pages = if (pagesLeft == 1) "page" else "pages"
                listOf("$pagesLeft $pages left in chapter", "$pagesLeft $pages left", "$pagesLeft p left", "$pagesLeft left") to " $pagesLeft $pages left in the chapter."
            }
        }
        footer.show(s.page.percentage, listOf("$pct read", pct), right, "$pct read.$spoken")
    }

    /** Asks the counting session for this chapter's pages and labels the footer if the page is still shown. */
    private fun countPages(s: ReaderState.Showing) {
        counting.execute {
            // Only a verified count for this layout, ending at a located heading, is shown. Otherwise the
            // footer keeps percent read and the chapter number.
            // Front matter and other headings that are not chapters get no count.
            if (closed || !s.sectionKnown || s.chapter == 0) return@execute
            val starts = counter?.starts(s.layout, s.page.spine) ?: return@execute
            val left = PageCounter.pagesLeft(starts, s.page.offset, s.sectionEnd) ?: return@execute
            runOnUiThread { if (!closed && state === s) showFooter(s, left) }
        }
    }

    private fun controlsBar(): View = LinearLayout(this).apply {
        visibility = View.GONE
        background = Rules(Ink.paper, bottom = dp(3))
        setPadding(0, 0, 0, dp(3))
        isClickable = true
        addView(Icon(context, "back").apply {
            contentDescription = "Back to Library"
            isClickable = true
            background = ruled(Ink.paper)
            setOnClickListener { finish() }
        }, LinearLayout.LayoutParams(dp(52), MATCH_PARENT))
        val ttl = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(8), 0, dp(8), 0)
            background = Rules(Ink.paper, left = dp(1))
        }
        ttl.addView(text(book.title, 16f, Ink.ink, Ink.serif(context), lines = 1))
        controlsChapter = text("", 11f, Ink.muted, Ink.mono, lines = 1)
        ttl.addView(controlsChapter, LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT).apply { topMargin = dp(2) })
        addView(ttl, LinearLayout.LayoutParams(0, MATCH_PARENT, 1f))
    }

    private fun touches() {
        val detector = GestureDetector(this, object : GestureDetector.SimpleOnGestureListener() {
            override fun onDown(e: MotionEvent) = true
            override fun onSingleTapUp(e: MotionEvent): Boolean {
                val third = page.width / 3f
                when {
                    e.x < third -> turn(false)
                    e.x > 2 * third -> turn(true)
                    else -> controls.visibility = if (controls.visibility == View.VISIBLE) View.GONE else View.VISIBLE
                }
                return true
            }
            override fun onFling(e1: MotionEvent?, e2: MotionEvent, vx: Float, vy: Float): Boolean {
                if (abs(vx) < abs(vy) || abs(vx) < dp(300)) return false
                turn(vx < 0)
                return true
            }
        })
        page.setOnTouchListener { v, e ->
            if (e.action == MotionEvent.ACTION_UP) v.performClick()
            detector.onTouchEvent(e)
        }
    }

    private fun showSheet(title: String, message: String, action: String, details: String?, onAction: () -> Unit) {
        closeSheet()
        val panel = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = Rules(Ink.paper, top = dp(3))
            setPadding(dp(16), dp(3 + 12), dp(16), dp(12))
            isClickable = true
            addView(text(title, 21f, Ink.red, Ink.serif(context)))
            addView(text(message, 15f, Ink.ink).apply { setLineSpacing(0f, 1.3f) },
                LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT).apply { topMargin = dp(10) })
            if (details != null) addView(text("Details: $details", 12f, Ink.muted, Ink.mono, lines = 2),
                LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT).apply { topMargin = dp(6) })
            addView(solidButton(action, onAction), LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT).apply { topMargin = dp(16) })
            if (action != "Back to Library") {
                addView(outlineButton("Back to Library") { finish() }, LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT).apply { topMargin = dp(8) })
            }
        }
        val layer = FrameLayout(this).apply {
            addView(View(context).apply { setBackgroundColor(0x44000000); isClickable = true }, FrameLayout.LayoutParams(MATCH_PARENT, MATCH_PARENT))
            addView(panel, FrameLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT, Gravity.BOTTOM))
        }
        sheet = layer
        root.addView(layer, FrameLayout.LayoutParams(MATCH_PARENT, MATCH_PARENT))
    }

    private fun closeSheet() {
        sheet?.let { root.removeView(it) }
        sheet = null
    }

    companion object {
        const val BOOK = "book"
        private const val MISSING = "The copy of this book on the phone is missing or changed."
        /** The mobile engine draws at most 4096 px a side and 8,388,608 pixels a page. */
        private const val MAX_SIDE = 4096f
        private const val MAX_PIXELS = 8_388_608f

        /** Lines stay near 70 characters: Literata averages about half an em per character. */
        private const val MEASURE_EMS = 33f

        /**
         * The engine page for a view of [w] × [h]: at most [MEASURE_EMS] of text wide, centred by [PageView], then
         * fitted into the engine's limits with type and margins scaled alike. [PageView] scales it back up.
         */
        fun engineLayout(w: Int, h: Int, size: Float, margin: Float): Layout {
            val pw = minOf(w.toFloat(), MEASURE_EMS * size + 2 * margin)
            val k = minOf(1f, MAX_SIDE / pw, MAX_SIDE / h, kotlin.math.sqrt(MAX_PIXELS / (pw * h)))
            return Layout((pw * k).toInt().coerceAtLeast(1), (h * k).toInt().coerceAtLeast(1), (size * k).roundToInt(), (margin * k).roundToInt())
        }

        /** True when two labels have the same letters and digits, such as a contents heading and the book title. */
        fun sameWords(a: String, b: String): Boolean {
            fun key(s: String) = s.lowercase().filter { it.isLetterOrDigit() }
            return key(a).isNotEmpty() && key(a) == key(b)
        }
        /** Studio's defaults: 19 px type, Medium margins of 24 px. */
        private const val TYPE_SP = 19f
        private const val MARGIN_DP = 24
    }
}
