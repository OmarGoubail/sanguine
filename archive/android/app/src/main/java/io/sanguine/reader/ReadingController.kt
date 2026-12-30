package io.sanguine.reader

import io.sanguine.reader.engine.ContentsItem
import io.sanguine.reader.engine.EngineConnection
import io.sanguine.reader.engine.Layout
import io.sanguine.reader.engine.Located
import io.sanguine.reader.engine.Page
import io.sanguine.reader.engine.ReaderSession
import io.sanguine.reader.engine.Refused
import java.io.IOException

sealed interface ReaderState {
    /**
     * [place] names the nearest contents heading at or before the top line, with its part for a chapter.
     * [chapter] counts body chapters from 1, and is zero on any page whose heading is not a chapter.
     * [sectionEnd] is the offset of the next heading in the same spine entry, or null when the section runs to the
     * end of the entry. [sectionKnown] is false when a heading in the entry could not be located.
     */
    class Showing(
        val page: Page,
        val layout: Layout,
        val place: String,
        val chapter: Int,
        val chapters: Int,
        val sectionEnd: Long? = null,
        val sectionKnown: Boolean = true,
    ) : ReaderState
    /** The engine refused the saved position. The saved record stays unchanged. */
    class Unresolved(val reason: String) : ReaderState
    /** A request failed. The engine cursor is no longer trusted; [ReadingController.retry] reopens. */
    class Failed(val reason: String) : ReaderState
}

/**
 * Position rules from docs/reading-position.md for one open book. Call from one thread.
 *
 * Opening, resizing and failed requests never save. A turn that moves saves the new top line through [save].
 * The confirmed position is the last one opened or turned to. Any failed request, including a refused saved
 * position, discards the engine session. The next [layout] or [retry] opens the confirmed position on a new
 * connection. A failed turn is never repeated.
 */
class ReadingController(
    private val connect: () -> EngineConnection,
    private val savedProgress: String,
    private val save: (progress: String, percentage: Double, place: String) -> Unit,
) : AutoCloseable {
    private var session: ReaderSession? = null
    private var layout: Layout? = null
    private var opened = false
    private var unresolved: ReaderState.Unresolved? = null
    private var confirmed = savedProgress
    private var contents: List<ContentsItem>? = null

    /** The first call opens the book. Later calls lay the confirmed position out again at the new size. */
    fun layout(l: Layout): ReaderState {
        layout = l
        unresolved?.let { return it }
        return guard { if (opened) show(session().resize(l)) else open(confirmed) }
    }

    /** Returns null when nothing moved: the book ends in that direction, or no page is open. */
    fun turn(forward: Boolean): ReaderState? {
        if (!opened) return null
        return guard {
            val page = session().turn(forward) ?: return null
            confirmed = page.progress
            val shown = show(page)
            save(page.progress, page.percentage, shown.place)
            shown
        }
    }

    /** Reopens the confirmed position after a failure. */
    fun retry(): ReaderState = layout?.let { layout(it) } ?: ReaderState.Failed("no page size yet")

    /** Opens the first page without saving, after the reader chose to leave an unresolved position. */
    fun startFromBeginning(): ReaderState {
        unresolved = null
        confirmed = ""
        return guard { open("") }
    }

    override fun close() = discard()

    companion object {
        private val CHAPTER = Regex("""^(chapter|chap\.|ch\.)\s""", RegexOption.IGNORE_CASE)

        /** Body chapters are contents entries labelled as chapters; front and back matter are not counted. */
        fun isChapter(label: String) = CHAPTER.containsMatchIn(label.trim())
    }

    private fun session(): ReaderSession = session ?: ReaderSession(connect()).also { session = it }

    private fun open(progress: String): ReaderState {
        val l = layout ?: return ReaderState.Failed("no page size yet")
        val page = try {
            session().open(l, progress)
        } catch (e: Refused) {
            if (progress.isEmpty() || progress != savedProgress) throw e
            discard()
            return ReaderState.Unresolved(e.message.orEmpty()).also { unresolved = it }
        }
        opened = true
        confirmed = page.progress
        return show(page)
    }

    private fun show(page: Page): ReaderState.Showing {
        val items = contents ?: runCatching { session().contents() }.getOrDefault(emptyList()).also { contents = it }
        val at = lastBefore(items.indices.toList(), page)
        val chapters = items.indices.filter { isChapter(items[it].label) }
        val chapter = chapters.indexOf(at) + 1
        val label = at?.let { items[it].label.trim() }.orEmpty()
        val part = if (chapter > 0) partOf(at!!) else null
        val place = if (part != null) "$part · $label" else label
        val here = items.indices.filter { items[it].spine == page.spine }
        val spots = here.map { located(it) }
        val known = spots.all { it != null && it.spine == page.spine }
        val next = spots.filterNotNull().filter { it.spine == page.spine && it.offset > page.offset }.minOfOrNull { it.offset }
        return ReaderState.Showing(page, layout!!, place, chapter, chapters.size, next, known)
    }

    /** The part holding a chapter: its parent in nested contents. Flat contents name no part. */
    private fun partOf(index: Int): String? {
        val items = contents.orEmpty()
        val depth = items[index].depth
        if (depth == 0) return null
        for (j in index - 1 downTo 0) if (items[j].depth < depth) return items[j].label.trim()
        return null
    }

    /**
     * The last contents entry, among [candidates], that starts at or before the page's top line. Entries in the
     * page's own spine entry are placed by `locate`. When none of them can be located, the first entry of the
     * file stands for it, as before `locate` existed.
     */
    private fun lastBefore(candidates: List<Int>, page: Page): Int? {
        val items = contents.orEmpty()
        val here = candidates.filter { items[it].spine == page.spine }
        val placed = here.mapNotNull { i -> located(i)?.let { i to it } }.filter { it.second.spine == page.spine }
        if (placed.isNotEmpty()) {
            placed.lastOrNull { it.second.offset <= page.offset }?.let { return it.first }
        } else if (here.isNotEmpty()) return here.first()
        return candidates.lastOrNull { items[it].spine in 0 until page.spine }
    }

    /** `locate` results by contents index, read lazily for the spine entry in view. Null when it cannot be located. */
    private val locatedCache = HashMap<Int, Located?>()

    private fun located(index: Int): Located? = locatedCache.getOrPut(index) {
        val item = contents!![index]
        try { session().locate(item.spine, item.fragment) } catch (e: Refused) { null }
    }

    private fun discard() {
        opened = false
        runCatching { session?.close() }
        session = null
    }

    private inline fun guard(block: () -> ReaderState): ReaderState = try {
        block()
    } catch (e: Refused) {
        discard()
        ReaderState.Failed(e.message ?: "the engine refused")
    } catch (e: IOException) {
        discard()
        ReaderState.Failed(e.message ?: "the engine stopped")
    }
}
