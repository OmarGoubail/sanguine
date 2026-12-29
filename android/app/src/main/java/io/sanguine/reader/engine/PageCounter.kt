package io.sanguine.reader.engine

import java.io.IOException

/**
 * Counts the pages of one spine entry with `paginate`, on its own engine session so the reader never waits.
 * Counts belong to one layout and are dropped when it changes. They label pages only: turning and resuming
 * always use `next`, `back` and the saved progress. Call from one thread.
 */
class PageCounter(private val connect: () -> EngineConnection) : AutoCloseable {
    private var session: ReaderSession? = null
    private var layout: Layout? = null
    private val counts = HashMap<Int, List<Long>?>()

    /** Page starts for [spine], or null when the engine cannot count it. */
    fun starts(l: Layout, spine: Int): List<Long>? {
        if (l != layout) { counts.clear(); layout = l }
        return counts.getOrPut(spine) {
            try {
                (session ?: ReaderSession(connect()).also { session = it }).paginate(l, spine)
            } catch (e: Refused) {
                null
            } catch (e: IOException) {
                close()
                null
            }
        }
    }

    override fun close() {
        runCatching { session?.close() }
        session = null
    }

    companion object {
        /**
         * Pages after the one holding [offset] before the section ends. A section ends at [end], the next heading
         * in the same spine entry, or with the entry when [end] is null. The page that holds a heading below its
         * top line is the section's last page; a heading at a page's top starts that page. Null for an empty entry.
         */
        fun pagesLeft(starts: List<Long>, offset: Long, end: Long? = null): Int? {
            if (starts.isEmpty()) return null
            val page = starts.indexOfLast { it <= offset }.coerceAtLeast(0)
            val last = if (end == null) starts.size - 1 else {
                val q = starts.indexOfLast { it <= end }.coerceAtLeast(0)
                if (starts[q] == end) q - 1 else q
            }
            return (last - page).coerceAtLeast(0)
        }
    }
}
