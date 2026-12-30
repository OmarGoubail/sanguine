package io.sanguine.reader.library

import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.security.MessageDigest

/** One edition on this phone. `progress` is the chosen position, saved only after a deliberate turn. */
data class Book(
    val sha256: String,
    val title: String,
    val author: String,
    val added: Long,
    val opened: Long = 0,
    val progress: String = "",
    val percentage: Double = 0.0,
    val place: String = "",
)

sealed class ImportResult(val name: String) {
    class Added(name: String, val book: Book) : ImportResult(name)
    class AlreadyInLibrary(name: String, val book: Book) : ImportResult(name)
    class NotAnEpub(name: String) : ImportResult(name)
    class Damaged(name: String) : ImportResult(name)
}

/**
 * The local library under [home]: `books/<sha256>/book.epub` read-only copies and `library.json`.
 * Public calls are synchronized: import runs off the main thread and the reader saves from its engine thread.
 */
class Library(private val home: File, private val clock: () -> Long = System::currentTimeMillis) {
    private val index = File(home, "library.json")
    private var books: MutableList<Book> = load()

    @Synchronized
    fun books(): List<Book> = books.sortedWith(compareByDescending<Book> { maxOf(it.opened, it.added) }.thenBy { it.title })

    @Synchronized
    fun book(sha256: String): Book? = books.firstOrNull { it.sha256 == sha256 }

    /** The verified copy of the edition, or null when the file is missing or its digest changed. */
    @Synchronized
    fun file(book: Book): File? {
        val f = File(home, "books/${book.sha256}/book.epub")
        return f.takeIf { it.isFile && digest(it) == book.sha256 }
    }

    @Synchronized
    fun import(input: InputStream, displayName: String): ImportResult {
        val name = displayName.ifBlank { "book.epub" }
        val tmp = File(home, "incoming").apply { mkdirs() }.let { File.createTempFile("import", ".epub", it) }
        try {
            val sha = copyHashing(input, tmp)
            book(sha)?.let { return ImportResult.AlreadyInLibrary(name, it) }
            val looksEpub = name.endsWith(".epub", ignoreCase = true)
            if (!isZip(tmp)) return if (looksEpub) ImportResult.Damaged(name) else ImportResult.NotAnEpub(name)
            val meta = try {
                EpubReader.read(tmp)
            } catch (e: NotEpub) {
                return if (looksEpub) ImportResult.Damaged(name) else ImportResult.NotAnEpub(name)
            } catch (e: IOException) {
                return ImportResult.Damaged(name)
            }
            val dir = File(home, "books/$sha").apply { mkdirs() }
            val dest = File(dir, "book.epub")
            if (!tmp.renameTo(dest)) throw IOException("could not store $name")
            dest.setWritable(false, false)
            val fallback = EpubReader.clean(name.removeSuffix(".epub").removeSuffix(".EPUB")).ifEmpty { "Untitled" }
            val book = Book(sha, meta.title.ifEmpty { fallback }, meta.author, clock())
            books.add(book)
            save()
            return ImportResult.Added(name, book)
        } finally {
            tmp.delete()
        }
    }

    @Synchronized
    fun markOpened(sha256: String) = update(sha256) { it.copy(opened = clock()) }

    /** Saves the chosen position after a deliberate turn. */
    @Synchronized
    fun savePosition(sha256: String, progress: String, percentage: Double, place: String) =
        update(sha256) { it.copy(progress = progress, percentage = percentage.coerceIn(0.0, 1.0), place = place) }

    private fun update(sha256: String, change: (Book) -> Book) {
        val i = books.indexOfFirst { it.sha256 == sha256 }
        if (i < 0) return
        books[i] = change(books[i])
        save()
    }

    private fun load(): MutableList<Book> {
        if (!index.isFile) return mutableListOf()
        val list = JSONObject(index.readText()).optJSONArray("books") ?: JSONArray()
        return (0 until list.length()).map { i ->
            val o = list.getJSONObject(i)
            Book(
                o.getString("sha256"), o.optString("title"), o.optString("author"), o.optLong("added"),
                o.optLong("opened"), o.optString("progress"), o.optDouble("percentage", 0.0), o.optString("place"),
            )
        }.toMutableList()
    }

    private fun save() {
        val list = JSONArray()
        for (b in books) {
            list.put(
                JSONObject().put("sha256", b.sha256).put("title", b.title).put("author", b.author).put("added", b.added)
                    .put("opened", b.opened).put("progress", b.progress).put("percentage", b.percentage).put("place", b.place),
            )
        }
        home.mkdirs()
        val tmp = File(home, "library.json.tmp")
        tmp.writeText(JSONObject().put("version", 1).put("books", list).toString())
        if (!tmp.renameTo(index)) throw IOException("could not save library.json")
    }

    private fun copyHashing(input: InputStream, dest: File): String {
        val md = MessageDigest.getInstance("SHA-256")
        var total = 0L
        dest.outputStream().use { out ->
            val buf = ByteArray(64 * 1024)
            while (true) {
                val n = input.read(buf)
                if (n < 0) break
                total += n
                if (total > MAX_BOOK) throw IOException("file is larger than 1 GiB")
                md.update(buf, 0, n)
                out.write(buf, 0, n)
            }
        }
        return md.digest().joinToString("") { "%02x".format(it) }
    }

    private fun isZip(f: File): Boolean = f.inputStream().use { s ->
        val h = ByteArray(4)
        s.read(h) == 4 && h[0] == 'P'.code.toByte() && h[1] == 'K'.code.toByte() && h[2] == 3.toByte() && h[3] == 4.toByte()
    }

    companion object {
        private const val MAX_BOOK = 1L shl 30

        fun digest(f: File): String {
            val md = MessageDigest.getInstance("SHA-256")
            f.inputStream().use { s ->
                val buf = ByteArray(64 * 1024)
                while (true) { val n = s.read(buf); if (n < 0) break; md.update(buf, 0, n) }
            }
            return md.digest().joinToString("") { "%02x".format(it) }
        }
    }
}
