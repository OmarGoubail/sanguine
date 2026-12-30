package io.sanguine.reader.ui

import android.app.Activity
import android.content.Intent
import android.graphics.Typeface
import android.net.Uri
import android.os.Bundle
import android.provider.OpenableColumns
import android.text.format.DateUtils
import android.view.Gravity
import android.view.View
import android.view.ViewGroup.LayoutParams.MATCH_PARENT
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import io.sanguine.reader.SanguineApp
import io.sanguine.reader.library.Book
import io.sanguine.reader.library.ImportResult
import java.util.concurrent.Executors

class LibraryActivity : Activity() {
    private val app get() = application as SanguineApp
    private val io = Executors.newSingleThreadExecutor()
    private lateinit var root: FrameLayout
    private lateinit var body: LinearLayout
    private var sheet: View? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        root = FrameLayout(this).apply { setBackgroundColor(Ink.paper) }
        val column = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL }
        column.addView(masthead(), LinearLayout.LayoutParams(MATCH_PARENT, dp(60)))
        body = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(18), 0, dp(18), dp(18)) }
        column.addView(ScrollView(this).apply { addView(body) }, LinearLayout.LayoutParams(MATCH_PARENT, 0, 1f))
        root.addView(column)
        setContentView(root)
        inkWindow(root)
    }

    override fun onResume() {
        super.onResume()
        render()
    }

    override fun onDestroy() {
        io.shutdown()
        super.onDestroy()
    }

    @Deprecated("Deprecated in Java")
    override fun onBackPressed() {
        if (sheet != null) closeSheet() else @Suppress("DEPRECATION") super.onBackPressed()
    }

    private fun masthead() = LinearLayout(this).apply {
        gravity = Gravity.CENTER_VERTICAL
        background = Rules(Ink.paper, bottom = dp(3))
        setPadding(dp(18), 0, 0, dp(3))
        addView(text("Library", 32f, Ink.red, Ink.serif(context)).apply { letterSpacing = -0.04f }, LinearLayout.LayoutParams(0, WRAP_CONTENT, 1f))
        addView(Icon(context, "plus").apply {
            contentDescription = "Add books from Files"
            background = ruled(Ink.paper, left = dp(1))
            isClickable = true
            setOnClickListener { pickBooks() }
        }, LinearLayout.LayoutParams(dp(54), MATCH_PARENT))
    }

    private fun render() {
        body.removeAllViews()
        val books = app.library.books()
        if (books.isEmpty()) {
            body.addView(sectionLabel("Library is empty"))
            body.addView(text("Add an EPUB from Files. Sanguine keeps its own copy on this phone, so you can read offline.", 15f, Ink.muted).apply {
                setLineSpacing(0f, 1.3f)
            })
            body.addView(solidButton("Add EPUB") { pickBooks() }, spaced(top = 16))
            return
        }
        val hero = books.first()
        body.addView(sectionLabel(if (hero.progress.isEmpty()) "Up next" else "Continue"))
        body.addView(hero(hero))
        body.addView(LinearLayout(this).apply {
            gravity = Gravity.CENTER_VERTICAL
            addView(sectionLabel("All books"), LinearLayout.LayoutParams(0, WRAP_CONTENT, 1f))
            addView(text("${books.size} ${if (books.size == 1) "book" else "books"}", 12f, Ink.muted, Ink.mono))
        }, spaced(top = 8))
        for (b in books) body.addView(row(b))
    }

    private fun hero(b: Book) = LinearLayout(this).apply {
        orientation = LinearLayout.VERTICAL
        setPadding(0, dp(4), 0, dp(16))
        addView(text(b.title, 25f, Ink.ink, Ink.serif(context), lines = 3).apply { letterSpacing = -0.02f })
        if (b.author.isNotEmpty()) addView(text(b.author, 14f, Ink.muted, lines = 1), spaced(top = 5))
        if (b.progress.isNotEmpty()) addView(text(b.place.ifEmpty { "${percent(b.percentage)} read" }, 14f, Ink.ink, lines = 2), spaced(top = 12))
        addView(text(if (b.opened > 0) "On this phone · ${ago(b.opened)}" else "Added ${ago(b.added)}", 12f, Ink.muted, Ink.mono), spaced(top = if (b.progress.isEmpty()) 12 else 2))
        addView(meter(b.percentage), LinearLayout.LayoutParams(MATCH_PARENT, dp(6)).apply { topMargin = dp(8) })
        addView(solidButton(if (b.progress.isEmpty()) "Start reading" else "Continue reading") { open(b) }, spaced(top = 12))
    }

    private fun meter(fraction: Double) = object : View(this) {
        val ink = android.graphics.Paint().apply { color = Ink.ink; style = android.graphics.Paint.Style.STROKE; strokeWidth = dp(1).toFloat() }
        val red = android.graphics.Paint().apply { color = Ink.red }
        override fun onDraw(c: android.graphics.Canvas) {
            val f = fraction.toFloat().coerceIn(0f, 1f)
            c.drawRect(0f, 0f, width * f, height.toFloat(), red)
            val h = ink.strokeWidth / 2
            c.drawRect(h, h, width - h, height - h, ink)
        }
    }.apply { importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO }

    private fun row(b: Book) = LinearLayout(this).apply {
        gravity = Gravity.CENTER_VERTICAL
        minimumHeight = dp(62)
        setPadding(0, dp(6), 0, dp(6))
        background = pressableRule()
        isClickable = true
        setOnClickListener { open(b) }
        val words = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        words.addView(text(b.title, 17f, Ink.ink, Ink.serif(context), lines = 2))
        if (b.author.isNotEmpty()) words.addView(text(b.author, 13f, Ink.muted, lines = 1), spaced(top = 2))
        addView(words, LinearLayout.LayoutParams(0, WRAP_CONTENT, 1f))
        addView(text(if (b.progress.isEmpty()) "New" else percent(b.percentage), 12f, Ink.muted, Ink.mono), LinearLayout.LayoutParams(WRAP_CONTENT, WRAP_CONTENT).apply { leftMargin = dp(12) })
    }

    private fun pressableRule() = android.graphics.drawable.StateListDrawable().apply {
        addState(intArrayOf(android.R.attr.state_pressed), Rules(Ink.soft, top = dp(1)))
        addState(intArrayOf(), Rules(Ink.paper, top = dp(1)))
    }

    private fun open(b: Book) {
        startActivity(Intent(this, ReaderActivity::class.java).putExtra(ReaderActivity.BOOK, b.sha256))
    }

    private fun pickBooks() {
        val pick = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
        }
        @Suppress("DEPRECATION")
        startActivityForResult(pick, PICK)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        @Suppress("DEPRECATION")
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != PICK || resultCode != RESULT_OK || data == null) return
        val uris = data.clipData?.let { c -> (0 until c.itemCount).map { c.getItemAt(it).uri } } ?: listOfNotNull(data.data)
        importUris(uris)
    }

    /** Imports off the main thread, then reports every file once. */
    fun importUris(uris: List<Uri>) {
        io.execute {
            val results = uris.distinct().map { uri ->
                val name = displayName(uri)
                runCatching {
                    contentResolver.openInputStream(uri)?.use { app.library.import(it, name) } ?: ImportResult.Damaged(name)
                }.getOrElse { ImportResult.Damaged(name) }
            }
            runOnUiThread { if (!isDestroyed) { render(); showImport(results) } }
        }
    }

    private fun displayName(uri: Uri): String = runCatching {
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
            if (c.moveToFirst()) c.getString(0) else null
        }
    }.getOrNull() ?: uri.lastPathSegment?.substringAfterLast('/') ?: "file"

    /** Studio's import summary sheet. */
    fun showImport(results: List<ImportResult>) {
        closeSheet()
        val added = results.filterIsInstance<ImportResult.Added>()
        val panel = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = Rules(Ink.paper, top = dp(3))
            setPadding(0, dp(3), 0, 0)
            isClickable = true
        }
        val head = LinearLayout(this).apply {
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(52)
            setPadding(dp(16), dp(6), dp(6), dp(6))
            background = Rules(Ink.paper, bottom = dp(1))
            val t = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
            t.addView(text("Added ${added.size} of ${results.size} ${if (results.size == 1) "file" else "files"}", 21f, Ink.red, Ink.serif(context)))
            t.addView(text("From Files · each file is reported once", 12f, Ink.muted, Ink.mono), spaced(top = 2))
            addView(t, LinearLayout.LayoutParams(0, WRAP_CONTENT, 1f))
            addView(Icon(context, "close").apply { contentDescription = "Close"; isClickable = true; setOnClickListener { closeSheet() } }, LinearLayout.LayoutParams(dp(44), dp(44)))
        }
        panel.addView(head)
        val list = LinearLayout(this).apply { orientation = LinearLayout.VERTICAL; setPadding(dp(16), 0, dp(16), dp(4)) }
        results.forEachIndexed { i, r -> list.addView(importRow(r, i > 0)) }
        panel.addView(ScrollView(this).apply { addView(list) }, LinearLayout.LayoutParams(MATCH_PARENT, 0, 1f).apply { height = WRAP_CONTENT; weight = 0f })
        val single = added.singleOrNull()
        val foot = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            background = Rules(Ink.paper, top = dp(1))
            setPadding(dp(12), dp(9), dp(12), dp(10))
            addView(if (single != null) solidButton("Open ${single.book.title}") { closeSheet(); open(single.book) } else solidButton("Done") { closeSheet() })
        }
        panel.addView(foot)
        val scrim = View(this).apply { setBackgroundColor(0x44000000); setOnClickListener { closeSheet() } }
        val layer = FrameLayout(this).apply {
            addView(scrim, FrameLayout.LayoutParams(MATCH_PARENT, MATCH_PARENT))
            addView(panel, FrameLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT, Gravity.BOTTOM))
        }
        sheet = layer
        root.addView(layer, FrameLayout.LayoutParams(MATCH_PARENT, MATCH_PARENT))
    }

    private fun importRow(r: ImportResult, rule: Boolean) = LinearLayout(this).apply {
        gravity = Gravity.CENTER_VERTICAL
        minimumHeight = dp(62)
        setPadding(0, dp(8), 0, dp(8))
        background = Rules(Ink.paper, top = if (rule) dp(1) else 0)
        val (tag, why) = when (r) {
            is ImportResult.Added -> "Added" to "${r.book.title} is in All books."
            is ImportResult.AlreadyInLibrary -> "Already in library" to "The same book is already here. Nothing was copied."
            is ImportResult.NotAnEpub -> "Not an EPUB" to "Sanguine reads EPUB files only."
            is ImportResult.Damaged -> "Damaged" to "The file could not be read. Try exporting it again."
        }
        val words = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        words.addView(text(r.name, 14f, Ink.ink, Typeface.create(Typeface.MONOSPACE, Typeface.BOLD), lines = 2))
        words.addView(text(why, 13f, Ink.muted), spaced(top = 2))
        addView(words, LinearLayout.LayoutParams(0, WRAP_CONTENT, 1f))
        val right = if (r is ImportResult.AlreadyInLibrary) outlineButton("Open") { closeSheet(); open(r.book) }
        else text(tag, 11f, if (r is ImportResult.Added) Ink.paper else Ink.ink, Ink.monoBold).apply {
            setPadding(dp(6), dp(3), dp(6), dp(3))
            // Ink, not crimson: the sheet's one red element is its primary button.
            background = if (r is ImportResult.Added) pressable(Ink.ink, Ink.ink) else pressable(Ink.paper, Ink.paper, stroke = dp(1))
        }
        addView(right, LinearLayout.LayoutParams(WRAP_CONTENT, WRAP_CONTENT).apply { leftMargin = dp(12) })
    }

    private fun closeSheet() {
        sheet?.let { root.removeView(it) }
        sheet = null
    }

    private fun spaced(top: Int = 0) = LinearLayout.LayoutParams(MATCH_PARENT, WRAP_CONTENT).apply { topMargin = dp(top) }

    private fun ago(t: Long): String =
        if (System.currentTimeMillis() - t < DateUtils.MINUTE_IN_MILLIS) "just now"
        else DateUtils.getRelativeTimeSpanString(t, System.currentTimeMillis(), DateUtils.MINUTE_IN_MILLIS).toString()

    companion object {
        private const val PICK = 1
        /** Whole percent read. A place past the very start never reads as 0%. */
        fun percent(f: Double) = if (f > 0 && f < 0.01) "<1%" else "${(f * 100).toInt().coerceIn(0, 100)}%"
    }
}
