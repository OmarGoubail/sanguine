package io.sanguine.reader.engine

import org.json.JSONObject
import java.io.Closeable
import java.io.File
import java.io.IOException
import java.util.Base64

/** One open book in the engine. Requests and replies are the desk JSON lines in engine/tools/desk/README.md. */
interface EngineConnection : Closeable {
    @Throws(IOException::class)
    fun request(json: String): String
}

fun interface EngineFactory {
    @Throws(IOException::class)
    fun open(epub: File, fontPrefix: String): EngineConnection
}

/** The in-process engine from android/engine. */
object NativeEngineFactory : EngineFactory {
    override fun open(epub: File, fontPrefix: String): EngineConnection {
        val reader = try {
            io.sanguine.engine.NativeReader(epub.absolutePath, fontPrefix)
        } catch (e: LinkageError) {
            throw IOException("the reader library did not load on this device", e)
        }
        return object : EngineConnection {
            override fun request(json: String): String = reader.request(json)
            override fun close() = reader.close()
        }
    }
}

/**
 * Page geometry in pixels, as `open`, `resize` and `paginate` take it. Studio's default alignment is Left, so
 * text is not justified. Family and leading stay at the engine defaults, serif and 1.5, which match Studio.
 */
data class Layout(val width: Int, val height: Int, val size: Int, val margin: Int, val justify: Boolean = false)

/** A drawn page. `gray` holds width × height bytes: 0 is ink and 255 is paper. */
class Page(
    val width: Int,
    val height: Int,
    val gray: ByteArray,
    val progress: String,
    val percentage: Double,
    val spine: Int,
    val text: String,
) {
    /** The UTF-8 offset in the chapter text that `progress` names. */
    val offset: Long get() = progress.split(':').getOrNull(3)?.toLongOrNull() ?: 0
}

/** Where a contents target starts, from `locate`. */
data class Located(val spine: Int, val offset: Long)

data class ContentsItem(val label: String, val depth: Int, val spine: Int, val fragment: String)

/** The engine answered `ok:false`. The open session keeps its page and position. */
class Refused(message: String) : Exception(message)

/**
 * The desk protocol over one connection. Callers use it from one thread.
 * It does not decide what to save: [ReadingController] owns the position rules.
 */
class ReaderSession(private val connection: EngineConnection) : Closeable {
    var page: Page? = null
        private set

    fun open(layout: Layout, progress: String): Page =
        pageReply(layoutRequest("open", layout).put("progress", progress))

    /** Returns the new page, or null when the book ends there and the engine repeated the page. */
    fun turn(forward: Boolean): Page? {
        val before = page?.progress
        val next = pageReply(JSONObject().put("op", if (forward) "next" else "back"))
        return if (next.progress == before) null else next
    }

    fun resize(layout: Layout): Page = pageReply(layoutRequest("resize", layout))

    fun contents(): List<ContentsItem> {
        val items = call(JSONObject().put("op", "contents")).getJSONArray("items")
        return (0 until items.length()).map { i ->
            val o = items.getJSONObject(i)
            ContentsItem(o.optString("label"), o.optInt("depth"), o.optInt("spine", -1), o.optString("fragment"))
        }
    }

    /** Resolves a contents target without moving the page. Throws [Refused] when the target does not exist. */
    fun locate(spine: Int, fragment: String): Located {
        val o = call(JSONObject().put("op", "locate").put("spine", spine).put("fragment", fragment))
        return Located(o.getInt("spine"), o.getLong("offset"))
    }

    /** Page start offsets of one spine entry at this layout. Never moves the session. */
    fun paginate(l: Layout, spine: Int): List<Long> {
        val starts = call(layoutRequest("paginate", l).put("spine", spine)).getJSONArray("starts")
        return (0 until starts.length()).map { starts.getLong(it) }
    }

    override fun close() = connection.close()

    private fun layoutRequest(op: String, l: Layout) = JSONObject()
        .put("op", op).put("width", l.width).put("height", l.height).put("size", l.size).put("margin", l.margin)
        .put("justify", l.justify)

    private fun pageReply(request: JSONObject): Page {
        val o = call(request)
        val w = o.getInt("width")
        val h = o.getInt("height")
        val gray = Base64.getDecoder().decode(o.getString("pixels"))
        if (w <= 0 || h <= 0 || gray.size != w * h) throw IOException("page reply has ${gray.size} bytes for $w × $h")
        val progress = o.getString("progress")
        if (!progress.startsWith("sanguine:1:")) throw IOException("page reply has no sanguine:1 progress")
        return Page(w, h, gray, progress, o.optDouble("percentage", 0.0).coerceIn(0.0, 1.0), o.optInt("spine", 0), o.optString("text"))
            .also { page = it }
    }

    private fun call(request: JSONObject): JSONObject {
        val reply = try {
            JSONObject(connection.request(request.toString()))
        } catch (e: org.json.JSONException) {
            throw IOException("engine reply is not JSON", e)
        }
        if (!reply.optBoolean("ok", false)) throw Refused(reply.optString("error", "the engine refused"))
        return reply
    }
}
