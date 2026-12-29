package io.sanguine.reader

import io.sanguine.reader.engine.Layout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** Position rules against the real Blood engine (host `desk` transport, see [Fixtures.desk]). */
class ReadingControllerTest {
    private val phone = Layout(1080, 1900, 50, 63)
    private val tablet = Layout(1600, 2300, 66, 63)

    private class Saves {
        val list = mutableListOf<Triple<String, Double, String>>()
        val save: (String, Double, String) -> Unit = { p, f, place -> list += Triple(p, f, place) }
    }

    private fun controller(book: File, progress: String, saves: Saves) =
        ReadingController({ Fixtures.desk.open(book, Fixtures.fontPrefix) }, progress, saves.save)

    private fun ReaderState?.showing() = this as? ReaderState.Showing ?: error("expected a page, got $this")

    @Test
    fun openingAndResizingSaveNothingButATurnSavesItsTopLine() {
        val saves = Saves()
        controller(Fixtures.hiawatha, "", saves).use { c ->
            val first = c.layout(phone).showing()
            assertEquals(0, first.page.spine)
            assertEquals("Before", first.place)
            c.layout(tablet).showing()
            assertTrue("open and resize must not save", saves.list.isEmpty())

            val turned = c.turn(true).showing()
            assertNotEquals(first.page.progress, turned.page.progress)
            assertEquals(listOf(turned.page.progress), saves.list.map { it.first })
            assertEquals(turned.place, saves.list.single().third)

            // Back to the first page saves again: a rewind is a deliberate choice.
            assertEquals(first.page.progress.substringBeforeLast(':').substringBeforeLast(':'),
                c.turn(false).showing().page.progress.substringBeforeLast(':').substringBeforeLast(':'))
            assertEquals(2, saves.list.size)
            // At the start of the book the engine repeats the page: no move, no save.
            assertNull(c.turn(false))
            assertEquals(2, saves.list.size)
        }
    }

    @Test
    fun resumesTheDocumentedPassageAtAnotherSizeWithoutSaving() {
        val saves = Saves()
        controller(Fixtures.hiawatha, Fixtures.HIAWATHA_1_206, saves).use { c ->
            val s = c.layout(tablet).showing()
            assertEquals(Fixtures.HIAWATHA_1_206, s.page.progress)
            assertEquals(1, s.page.spine)
            assertEquals("Introduction", s.place)
            // Before, Introduction and After are not labelled as chapters, so nothing is counted.
            assertEquals(0, s.chapter)
            assertEquals(0, s.chapters)
            assertTrue(s.page.text, s.page.text.contains("With their frequent repetitions,"))
            assertTrue(saves.list.isEmpty())
        }
    }

    @Test
    fun aChangedChapterIsUnresolvedAndTheSavedPlaceIsKept() {
        val saves = Saves()
        val wrong = Fixtures.HIAWATHA_1_206.replaceAfterLast(':', "0".repeat(64))
        controller(Fixtures.hiawatha, wrong, saves).use { c ->
            val s = c.layout(phone)
            assertTrue("got $s", s is ReaderState.Unresolved)
            // A later size change does not guess a place either.
            assertTrue(c.layout(tablet) is ReaderState.Unresolved)
            assertNull(c.turn(true))
            val fresh = c.startFromBeginning().showing()
            assertEquals(0, fresh.page.spine)
            // Rotation after Start Over lays out the beginning, never the rejected place.
            assertEquals(fresh.page.progress, c.layout(tablet).showing().page.progress)
            // Nor does recovery: a failed layout reopens the beginning.
            assertTrue(c.layout(Layout(300, 300, 50, 120)) is ReaderState.Failed)
            assertEquals(0, c.layout(phone).showing().page.spine)
            assertTrue("leaving an unresolved place must not overwrite it", saves.list.isEmpty())
        }
    }

    @Test
    fun aRefusedResizeReopensTheConfirmedPositionWithoutSaving() {
        val saves = Saves()
        controller(Fixtures.hiawatha, "", saves).use { c ->
            c.layout(phone).showing()
            val turned = c.turn(true).showing()
            // The engine refuses margins that leave no room for two lines.
            assertTrue(c.layout(Layout(300, 300, 50, 120)) is ReaderState.Failed)
            assertNull("no page is trusted after a failure", c.turn(true))
            val back = c.layout(tablet).showing()
            assertEquals(turned.page.progress, back.page.progress)
            assertEquals(1, saves.list.size)
        }
    }

    @Test
    fun aTransportFailureNeverRepeatsTheTurnAndReconnectsAtTheConfirmedPosition() {
        // FAULT INJECTION around the real engine: the connection breaks on the next turn request once armed,
        // like a native failure.
        var connections = 0
        var failNextTurn = false
        val saves = Saves()
        val c = ReadingController({
            connections++
            val real = Fixtures.desk.open(Fixtures.hiawatha, Fixtures.fontPrefix)
            object : io.sanguine.reader.engine.EngineConnection {
                override fun request(json: String): String {
                    if (failNextTurn && json.contains("\"op\":\"next\"")) {
                        failNextTurn = false; real.close(); throw java.io.IOException("injected transport failure")
                    }
                    return real.request(json)
                }
                override fun close() = real.close()
            }
        }, "", saves.save)
        c.use {
            c.layout(phone).showing()
            val confirmed = c.turn(true).showing()
            failNextTurn = true
            assertTrue(c.turn(true) is ReaderState.Failed)
            assertEquals("the failed turn saved nothing", 1, saves.list.size)
            val again = c.retry().showing()
            assertEquals(2, connections)
            assertEquals(confirmed.page.progress, again.page.progress)
            assertEquals(1, saves.list.size)
        }
    }

    @Test
    fun placesComeFromLocatedContentsEntriesInsideOneFile() {
        // Moby-Dick's spine entry 1 holds the title page, Etymology, Extracts and chapters 1 to 7.
        val saves = Saves()
        controller(Fixtures.moby, "", saves).use { c ->
            var s = c.layout(tablet).showing()
            while (s.page.spine < 1) s = c.turn(true).showing()
            val labels = mutableListOf<String>()
            val texts = mutableListOf<String>()
            val numbers = mutableListOf<Int>()
            while (s.page.spine == 1) {
                labels += s.place; texts += s.page.text; numbers += s.chapter
                s = c.turn(true).showing()
            }
            // Text before the first heading of the file has no heading yet.
            assertEquals("MOBY-DICK; or, THE WHALE.", labels.first { it.isNotEmpty() })
            // ETYMOLOGY. is shorter than a page, so its heading never reaches a top line.
            val order = listOf("MOBY-DICK; or, THE WHALE.", "EXTRACTS. (Supplied by a Sub-Sub-Librarian).", "CHAPTER 1. Loomings.", "CHAPTER 2. The Carpet-Bag.",
                "CHAPTER 3. The Spouter-Inn.", "CHAPTER 7. The Chapel.")
            for (label in order) assertTrue("$label is shown somewhere in the file: $labels", label in labels)
            // Labels only move forward through the file.
            val firstSeen = order.map { labels.indexOf(it) }
            assertEquals(firstSeen.sorted(), firstSeen)
            // The label changes on the page whose top line is at or after the heading, so the heading is on
            // that page or the one before it.
            val i = labels.indexOf("CHAPTER 2. The Carpet-Bag.")
            assertTrue((texts[i] + texts[i - 1]).contains("The Carpet-Bag"))
            assertEquals("front matter has no chapter number", 0, numbers[labels.indexOf("EXTRACTS. (Supplied by a Sub-Sub-Librarian).")])
            assertEquals(1, numbers[labels.indexOf("CHAPTER 1. Loomings.")])
            assertEquals(7, numbers.last())
            assertEquals("the next file opens at chapter 8", 8, s.chapter)
        }
    }

    @Test
    fun pageCountsMatchForwardTurnsThroughAChapter() {
        val small = Layout(360, 500, 20, 20)
        val large = Layout(720, 1000, 20, 20)
        val counter = io.sanguine.reader.engine.PageCounter { Fixtures.desk.open(Fixtures.hiawatha, Fixtures.fontPrefix) }
        val saves = Saves()
        counter.use {
            controller(Fixtures.hiawatha, "", saves).use { c ->
                c.layout(small).showing()
                var s = c.turn(true).showing()
                assertEquals(1, s.page.spine)
                val starts = counter.starts(small, 1)!!
                assertEquals(listOf(0L, 268, 541, 798, 1084, 1413, 1685), starts)
                val left = mutableListOf<Int>()
                while (s.page.spine == 1) {
                    left += io.sanguine.reader.engine.PageCounter.pagesLeft(starts, s.page.offset)!!
                    s = c.turn(true).showing()
                }
                assertEquals((starts.size - 1 downTo 0).toList(), left)
                // Another layout gives other counts; the counter does not reuse the old ones.
                assertTrue(counter.starts(large, 1)!!.size < starts.size)
            }
        }
    }

    @Test
    fun pagesLeftStopAtTheNextHeadingInTheSameFile() {
        // Moby-Dick's spine entry 2 starts with chapter 8 and holds several more chapters.
        val counter = io.sanguine.reader.engine.PageCounter { Fixtures.desk.open(Fixtures.moby, Fixtures.fontPrefix) }
        val saves = Saves()
        counter.use {
            controller(Fixtures.moby, "", saves).use { c ->
                var s = c.layout(tablet).showing()
                while (!s.place.startsWith("CHAPTER 8.")) s = c.turn(true).showing()
                assertTrue(s.sectionKnown)
                val starts = counter.starts(tablet, s.page.spine)!!
                val toEntryEnd = io.sanguine.reader.engine.PageCounter.pagesLeft(starts, s.page.offset)!!
                val left = mutableListOf<Int>()
                while (s.place.startsWith("CHAPTER 8.")) {
                    left += io.sanguine.reader.engine.PageCounter.pagesLeft(starts, s.page.offset, s.sectionEnd)!!
                    s = c.turn(true).showing()
                }
                assertTrue(s.place.startsWith("CHAPTER 9."))
                // Counted to the chapter 9 heading, the labels fall by one a turn and reach 0 on the last page.
                assertEquals((left.size - 1 downTo 0).toList(), left)
                assertTrue("chapter count ${left.first()} is far below the entry's $toEntryEnd", left.first() * 3 < toEntryEnd)
            }
        }
    }

    @Test
    fun longBooksResumeAfterReopenAtAnotherSize() {
        for (book in listOf(Fixtures.warpeace, Fixtures.moby)) {
            val saves = Saves()
            val left = controller(book, "", saves).use { c ->
                c.layout(phone).showing()
                repeat(4) { c.turn(true).showing() }
                c.turn(true).showing()
            }
            val saved = saves.list.last()
            assertEquals(left.page.progress, saved.first)
            assertTrue(saved.second in 0.0..1.0)
            val again = Saves()
            controller(book, saved.first, again).use { c ->
                val s = c.layout(tablet).showing()
                assertEquals("${book.name} resumes the saved string", saved.first, s.page.progress)
                val firstLine = left.page.text.lineSequence().first().take(20)
                assertTrue("${book.name}: '$firstLine' on the resumed page", s.page.text.contains(firstLine))
            }
            assertTrue(again.list.isEmpty())
        }
    }
}
