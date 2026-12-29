package io.sanguine.reader

import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.net.Uri
import android.os.Looper
import android.os.SystemClock
import android.view.MotionEvent
import android.view.View
import android.view.ViewGroup
import io.sanguine.reader.library.Library
import io.sanguine.reader.ui.LibraryActivity
import io.sanguine.reader.ui.PageView
import io.sanguine.reader.ui.ProgressFooter
import io.sanguine.reader.ui.ReaderActivity
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.android.controller.ActivityController
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode
import java.io.File
import kotlin.math.abs

/**
 * Robolectric screens on the JVM, NOT an emulator. Activities, views and the Android graphics stack run
 * for real (native graphics mode). The engine is the host `desk` transport from [Fixtures.desk], so pages are
 * real Blood pages. Set SANGUINE_SHOTS to a directory to keep the screenshots.
 */
@RunWith(RobolectricTestRunner::class)
@GraphicsMode(GraphicsMode.Mode.NATIVE)
@Config(sdk = [35], qualifiers = "w393dp-h852dp-xhdpi")
class ScreensTest {
    @get:Rule val tmp = TemporaryFolder()
    private lateinit var app: SanguineApp
    private val library: Library get() = app.library

    @Before
    fun isolate() {
        app = RuntimeEnvironment.getApplication() as SanguineApp
        app.useForTests(tmp.newFolder("home"), Fixtures.desk)
    }

    @Test
    fun importsLocalFilesAndReportsEachOne() {
        val lib = Robolectric.buildActivity(LibraryActivity::class.java).setup()
        shot(lib.get().window.decorView, "01-library-empty")

        val pdf = tmp.newFile("notes.pdf").apply { writeText("%PDF-1.7") }
        lib.get().importUris(listOf(Fixtures.hiawatha, Fixtures.warpeace, Fixtures.moby, pdf, Fixtures.moby).map(Uri::fromFile))
        settle { library.books().size == 3 && sheetShown(lib.get()) }
        assertEquals(setOf("The Song of Hiawatha, Introduction", "War and Peace", "Moby Dick; Or, The Whale"), library.books().map { it.title }.toSet())
        assertTrue(texts(lib.get().window.decorView).contains("Added 3 of 4 files"))
        assertTrue(texts(lib.get().window.decorView).contains("Not an EPUB"))
        shot(lib.get().window.decorView, "02-import-summary")

        val fresh = Robolectric.buildActivity(LibraryActivity::class.java).setup()
        shot(fresh.get().window.decorView, "03-library")
    }

    @Test
    fun readsTurnsResizesAndResumesOffline() {
        val book = importAll().first { it.title == "War and Peace" }
        val reader = openReader(book.sha256)
        val first = showing(reader)
        assertEquals("the cover is not a chapter", 0, first.chapter)
        assertEquals("opening saves nothing", "", library.book(book.sha256)!!.progress)
        checkFooterCentered(reader.get())
        shot(reader.get().window.decorView, "04-reader-phone")

        tap(reader.get(), 0.9f)
        val turned = showing(reader) { it.page.progress != first.page.progress }
        assertEquals(turned.page.progress, library.book(book.sha256)!!.progress)
        tap(reader.get(), 0.9f)
        val second = showing(reader) { it.page.progress != turned.page.progress }
        tap(reader.get(), 0.1f)
        val back = showing(reader) { it.page.progress != second.page.progress }
        assertEquals("back saves the rewind", back.page.progress, library.book(book.sha256)!!.progress)

        tap(reader.get(), 0.5f)
        idle()
        shot(reader.get().window.decorView, "05-reader-controls")
        tap(reader.get(), 0.5f)

        // The activity is destroyed and created again: the new session shows the same page.
        reader.recreate()
        val recreated = showing(reader)
        assertEquals(back.page.progress, recreated.page.progress)
        assertEquals(back.page.text, recreated.page.text)
        shot(reader.get().window.decorView, "06-reader-recreated")

        // Rotate without recreating: the page is laid out again and nothing is saved. Robolectric does not
        // resize the window on a configuration change, so the test lays the window out at the new size.
        RuntimeEnvironment.setQualifiers("+land")
        reader.configurationChange()
        resizeWindow(reader.get())
        val land = showing(reader) { it.page.width > it.page.height }
        assertEquals(back.page.progress, library.book(book.sha256)!!.progress)
        assertTrue("the resized page keeps the passage", land.page.text.contains(back.page.text.lineSequence().first().take(15)))
        checkFooterCentered(reader.get())
        shot(reader.get().window.decorView, "07-reader-landscape")
        reader.pause().stop().destroy()

        // A fresh session (the app restarted, no network) resumes the saved string exactly.
        RuntimeEnvironment.setQualifiers("+port")
        val again = openReader(book.sha256)
        assertEquals(back.page.progress, showing(again).page.progress)
        again.pause().stop().destroy()
    }

    @Test
    fun chapterPagesNameTheirPartAndCountPagesLeft() {
        val book = importAll().first { it.title == "War and Peace" }
        val reader = openReader(book.sha256)
        var s = showing(reader)
        var turns = 0
        while (s.chapter == 0 && turns++ < 80) {
            val before = s.page.progress
            tap(reader.get(), 0.9f)
            s = showing(reader) { it.page.progress != before }
        }
        assertEquals(1, s.chapter)
        // War and Peace has flat contents, so no part is named.
        assertEquals("CHAPTER I", s.place)
        settle { texts(reader.get().window.decorView).isNotEmpty() && find<ProgressFooter>(reader.get().window.decorView).contentDescription.contains("left in the chapter") }
        shot(reader.get().window.decorView, "11-reader-chapter")
    }

    @Test
    @Config(qualifiers = "w800dp-h1280dp-mdpi")
    fun tabletPageAndCenteredProgress() {
        val book = importAll().first { it.title.startsWith("Moby") }
        val reader = openReader(book.sha256)
        repeat(3) { tap(reader.get(), 0.9f); idle() }
        val s = showing(reader)
        // The 800 dp page is capped at the reading measure and centred.
        assertTrue(s.page.width < pageOf(reader.get()).width)
        checkFooterCentered(reader.get())
        shot(reader.get().window.decorView, "08-reader-tablet")
    }

    @Test
    fun frontMatterShowsNoPageCount() {
        val book = importAll().first { it.title == "War and Peace" }
        val reader = openReader(book.sha256)
        var s = showing(reader)
        repeat(2) { val before = s.page.progress; tap(reader.get(), 0.9f); s = showing(reader) { it.page.progress != before } }
        assertEquals(0, s.chapter)
        // Give the counting thread time to answer; the footer must still show no count.
        Thread.sleep(1500); idle()
        val spoken = find<ProgressFooter>(reader.get().window.decorView).contentDescription.toString()
        assertTrue(spoken, !spoken.contains("left") && !spoken.contains("Last page"))
    }

    @Test
    fun anUnknownSavedPlaceIsKeptAndOffersTheBeginning() {
        val book = importAll().first { it.title.startsWith("The Song") }
        val wrong = Fixtures.HIAWATHA_1_206.replaceAfterLast(':', "0".repeat(64))
        library.savePosition(book.sha256, wrong, 0.37, "Introduction")
        val reader = openReader(book.sha256)
        settle { reader.get().state is ReaderState.Unresolved }
        assertTrue(texts(reader.get().window.decorView).contains("Can't find your place"))
        assertEquals(null, pageOf(reader.get()).bitmap)
        shot(reader.get().window.decorView, "09-reader-unresolved")
        assertEquals(wrong, library.book(book.sha256)!!.progress)

        // Start Over, then rotate: the reader lays out the beginning and the rejected place stays saved.
        all(reader.get().window.decorView).filterIsInstance<android.widget.TextView>().first { it.text == "Start from the beginning" }.performClick()
        val start = showing(reader)
        assertEquals(0, start.page.spine)
        RuntimeEnvironment.setQualifiers("+land")
        reader.configurationChange()
        resizeWindow(reader.get())
        val rotated = showing(reader) { it.page.width > it.page.height }
        assertEquals(0, rotated.page.spine)
        assertEquals(wrong, library.book(book.sha256)!!.progress)
    }

    @Test
    fun aFailedExchangeClearsThePageKeepsThePlaceAndTryAgainReopensIt() {
        // FAULT INJECTION around the real engine: while `broken` is set, the next turn request fails like a native
        // transport failure (the reader is dropped), as an oversized reply would.
        var broken = false
        app.useForTests(app.home, io.sanguine.reader.engine.EngineFactory { epub, prefix ->
            val real = Fixtures.desk.open(epub, prefix)
            object : io.sanguine.reader.engine.EngineConnection {
                override fun request(json: String): String {
                    if (broken && json.contains("\"op\":\"next\"")) { broken = false; real.close(); throw java.io.IOException("reply over 16 MiB") }
                    return real.request(json)
                }
                override fun close() = real.close()
            }
        })
        val book = importAll().first { it.title.startsWith("The Song") }
        val reader = openReader(book.sha256)
        val first = showing(reader)
        tap(reader.get(), 0.9f)
        val confirmed = showing(reader) { it.page.progress != first.page.progress }
        broken = true
        tap(reader.get(), 0.9f)
        settle { reader.get().state is ReaderState.Failed }
        assertTrue("the last confirmed page stays under the sheet", pageOf(reader.get()).bitmap != null)
        assertTrue(texts(reader.get().window.decorView).contains("Details: reply over 16 MiB"))
        assertEquals(confirmed.page.progress, library.book(book.sha256)!!.progress)
        shot(reader.get().window.decorView, "10-reader-failed")

        val retry = all(reader.get().window.decorView).filterIsInstance<android.widget.TextView>().first { it.text == "Try again" }
        retry.performClick()
        assertEquals(confirmed.page.progress, showing(reader).page.progress)
        assertEquals(confirmed.page.progress, library.book(book.sha256)!!.progress)
    }

    // ---- helpers ----

    private fun importAll() = listOf(Fixtures.hiawatha, Fixtures.warpeace, Fixtures.moby).map { f ->
        f.inputStream().use { library.import(it, f.name) }
    }.let { library.books() }

    private fun openReader(sha: String): ActivityController<ReaderActivity> =
        Robolectric.buildActivity(ReaderActivity::class.java, Intent(app, ReaderActivity::class.java).putExtra(ReaderActivity.BOOK, sha)).setup()

    private fun idle() = shadowOf(Looper.getMainLooper()).idle()

    private fun settle(done: () -> Boolean) {
        val until = System.currentTimeMillis() + 60_000
        while (System.currentTimeMillis() < until) {
            idle()
            if (done()) return
            Thread.sleep(20)
        }
        error("timed out")
    }

    private fun showing(r: ActivityController<ReaderActivity>, ok: (ReaderState.Showing) -> Boolean = { true }): ReaderState.Showing {
        var s: ReaderState.Showing? = null
        settle {
            r.get().awaitEngine()
            idle()
            when (val st = r.get().state) {
                is ReaderState.Showing -> ok(st).also { if (it) s = st }
                is ReaderState.Failed -> error("reader failed: ${st.reason}")
                else -> false
            }
        }
        return s!!
    }

    private fun tap(a: ReaderActivity, fx: Float) {
        val page = pageOf(a)
        val x = page.width * fx
        val y = page.height * 0.5f
        val t = SystemClock.uptimeMillis()
        page.dispatchTouchEvent(MotionEvent.obtain(t, t, MotionEvent.ACTION_DOWN, x, y, 0))
        page.dispatchTouchEvent(MotionEvent.obtain(t, t + 50, MotionEvent.ACTION_UP, x, y, 0))
        a.awaitEngine()
        idle()
    }

    private fun checkFooterCentered(a: ReaderActivity) {
        val f = find<ProgressFooter>(a.window.decorView)
        val (b0, b1) = f.barSpan()
        assertTrue("bar centred: $b0..$b1 in ${f.width}", abs((b0 + b1) / 2 - f.width / 2) <= 1)
        assertTrue(b1 > b0)
    }

    private fun resizeWindow(a: ReaderActivity) {
        val dm = a.resources.displayMetrics
        a.window.setLayout(dm.widthPixels, dm.heightPixels)
        idle()
    }

    private fun pageOf(a: ReaderActivity) = find<PageView>(a.window.decorView)

    private inline fun <reified T : View> find(v: View): T = all(v).filterIsInstance<T>().first()

    private fun all(v: View): List<View> = listOf(v) + ((v as? ViewGroup)?.let { g -> (0 until g.childCount).flatMap { all(g.getChildAt(it)) } } ?: emptyList())

    private fun texts(v: View) = all(v).filterIsInstance<android.widget.TextView>().map { it.text.toString() }

    private fun sheetShown(a: LibraryActivity) = texts(a.window.decorView).any { it.startsWith("Added ") }

    private fun shot(v: View, name: String) {
        val dir = System.getenv("SANGUINE_SHOTS")?.takeIf { it.isNotEmpty() } ?: return
        idle()
        val b = Bitmap.createBitmap(v.width, v.height, Bitmap.Config.ARGB_8888)
        v.draw(Canvas(b))
        File(dir).mkdirs()
        File(dir, "$name.png").outputStream().use { b.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
}
