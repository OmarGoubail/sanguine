package io.sanguine.reader.library

import org.xml.sax.Attributes
import org.xml.sax.InputSource
import org.xml.sax.helpers.DefaultHandler
import java.io.ByteArrayInputStream
import java.io.File
import java.io.IOException
import java.util.zip.ZipFile
import javax.xml.parsers.SAXParserFactory

/** Title and author from an EPUB package. The EPUB is untrusted: reads are bounded and DTDs are refused. */
data class EpubMetadata(val title: String, val author: String)

class NotEpub(message: String) : IOException(message)

object EpubReader {
    private const val MAX_XML = 1 shl 20
    private const val MAX_FIELD = 200

    /** Throws [NotEpub] when the ZIP has no EPUB container, and IOException when the archive is damaged. */
    fun read(file: File): EpubMetadata = ZipFile(file).use { zip ->
        val container = zip.getEntry("META-INF/container.xml") ?: throw NotEpub("no META-INF/container.xml")
        var rootPath: String? = null
        parse(readBounded(zip, container), object : DefaultHandler() {
            override fun startElement(uri: String, local: String, q: String, a: Attributes) {
                if (rootPath == null && name(local, q) == "rootfile") rootPath = a.getValue("full-path")
            }
        })
        val opf = rootPath?.let { zip.getEntry(it) } ?: throw IOException("container names no package document")
        var title = ""
        var author = ""
        var field: String? = null
        val text = StringBuilder()
        parse(readBounded(zip, opf), object : DefaultHandler() {
            override fun startElement(uri: String, local: String, q: String, a: Attributes) {
                val n = name(local, q)
                if ((n == "title" && title.isEmpty()) || (n == "creator" && author.isEmpty())) { field = n; text.setLength(0) }
            }
            override fun characters(ch: CharArray, start: Int, length: Int) {
                if (field != null && text.length < 4 * MAX_FIELD) text.appendRange(ch, start, start + minOf(length, 4 * MAX_FIELD))
            }
            override fun endElement(uri: String, local: String, q: String) {
                if (field == name(local, q)) {
                    if (field == "title") title = clean(text) else author = clean(text)
                    field = null
                }
            }
        })
        EpubMetadata(title, author)
    }

    /** Removes control and bidirectional formatting characters, collapses spaces and caps the length. */
    fun clean(s: CharSequence): String {
        val out = StringBuilder()
        for (c in s) {
            val bidi = c in '\u202A'..'\u202E' || c in '\u2066'..'\u2069' || c == '\u200E' || c == '\u200F' || c == '\u061C'
            if (bidi || (Character.isISOControl(c) && !c.isWhitespace())) continue
            if (c.isWhitespace()) { if (out.isNotEmpty() && out.last() != ' ') out.append(' ') } else out.append(c)
        }
        return out.toString().trim().take(MAX_FIELD)
    }

    private fun name(local: String, q: String) = (local.ifEmpty { q }).substringAfter(':')

    private fun readBounded(zip: ZipFile, entry: java.util.zip.ZipEntry): ByteArray {
        if (entry.size > MAX_XML) throw IOException("${entry.name} is larger than 1 MiB")
        zip.getInputStream(entry).use { input ->
            val bytes = input.readNBytesCompat(MAX_XML + 1)
            if (bytes.size > MAX_XML) throw IOException("${entry.name} is larger than 1 MiB")
            return bytes
        }
    }

    private fun parse(bytes: ByteArray, handler: DefaultHandler) {
        // No DTD means no entity can expand or reach outside the archive.
        if (String(bytes, Charsets.ISO_8859_1).contains("<!DOCTYPE", ignoreCase = true)) throw IOException("package XML has a DTD")
        val factory = SAXParserFactory.newInstance().apply { isNamespaceAware = true }
        for (f in listOf("http://xml.org/sax/features/external-general-entities", "http://xml.org/sax/features/external-parameter-entities")) {
            runCatching { factory.setFeature(f, false) }
        }
        try {
            factory.newSAXParser().parse(InputSource(ByteArrayInputStream(bytes)), handler)
        } catch (e: org.xml.sax.SAXException) {
            throw IOException("package XML is malformed", e)
        }
    }
}

internal fun java.io.InputStream.readNBytesCompat(limit: Int): ByteArray {
    val out = java.io.ByteArrayOutputStream()
    val buf = ByteArray(8192)
    while (out.size() < limit) {
        val n = read(buf, 0, minOf(buf.size, limit - out.size()))
        if (n < 0) break
        out.write(buf, 0, n)
    }
    return out.toByteArray()
}
