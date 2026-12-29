package io.sanguine.reader

import io.sanguine.reader.library.ImportResult
import io.sanguine.reader.library.Library
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayOutputStream
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

/** Local import into a disposable home. Real books from the checkout; the hostile EPUBs are built here. */
class LibraryTest {
    @get:Rule val tmp = TemporaryFolder()

    private fun epub(opf: String, container: Boolean = true): ByteArray {
        val bytes = ByteArrayOutputStream()
        ZipOutputStream(bytes).use { z ->
            z.putNextEntry(ZipEntry("mimetype")); z.write("application/epub+zip".toByteArray())
            if (container) {
                z.putNextEntry(ZipEntry("META-INF/container.xml"))
                z.write("""<?xml version="1.0"?><container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0"><rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>""".toByteArray())
            }
            z.putNextEntry(ZipEntry("OEBPS/content.opf")); z.write(opf.toByteArray())
        }
        return bytes.toByteArray()
    }

    private fun opf(meta: String) =
        """<?xml version="1.0"?><package xmlns="http://www.idpf.org/2007/opf" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/">$meta</metadata></package>"""

    @Test
    fun importsEachFileOnceAndReportsWhyOthersWereNotAdded() {
        val lib = Library(tmp.root)
        val added = lib.import(Fixtures.moby.inputStream(), "moby-dick.epub") as ImportResult.Added
        assertEquals("Moby Dick; Or, The Whale", added.book.title)
        assertEquals("Herman Melville", added.book.author)
        assertEquals(Library.digest(Fixtures.moby), added.book.sha256)

        val again = lib.import(Fixtures.moby.inputStream(), "renamed.epub")
        assertTrue(again is ImportResult.AlreadyInLibrary)
        assertTrue(lib.import("%PDF-1.7".byteInputStream(), "notes.pdf") is ImportResult.NotAnEpub)
        val truncated = Fixtures.hiawatha.readBytes().let { it.copyOf(it.size / 2) }
        assertTrue(lib.import(truncated.inputStream(), "broken.epub") is ImportResult.Damaged)
        assertTrue(lib.import(epub(opf(""), container = false).inputStream(), "nocontainer.epub") is ImportResult.Damaged)
        assertTrue(lib.import(epub(opf(""), container = false).inputStream(), "archive.zip") is ImportResult.NotAnEpub)
        assertEquals(1, lib.books().size)
        assertEquals(listOf("book.epub"), tmp.root.resolve("books").listFiles()!!.flatMap { it.list()!!.toList() })
        assertTrue(tmp.root.resolve("incoming").list()!!.isEmpty())
    }

    @Test
    fun refusesDtdsAndCleansHostileMetadata() {
        val lib = Library(tmp.root)
        val xxe = """<?xml version="1.0"?><!DOCTYPE p [<!ENTITY x SYSTEM "file:///etc/passwd">]>""" + opf("<dc:title>&x;</dc:title>").substringAfter("?>")
        assertTrue(lib.import(epub(xxe).inputStream(), "xxe.epub") is ImportResult.Damaged)

        val rlo = "\u202E"
        val hostile = opf("<dc:title>  Evil$rlo\u009B Title\n\n${"x".repeat(500)}</dc:title><dc:creator>A\tB</dc:creator>")
        val b = (lib.import(epub(hostile).inputStream(), "hostile.epub") as ImportResult.Added).book
        assertTrue(b.title.startsWith("Evil Title x"))
        assertEquals(200, b.title.length)
        assertEquals("A B", b.author)

        val untitled = (lib.import(epub(opf("")).inputStream(), "Some Book.epub") as ImportResult.Added).book
        assertEquals("Some Book", untitled.title)
    }

    @Test
    fun positionsPersistAndAChangedCopyIsNotTrusted() {
        var now = 1000L
        val lib = Library(tmp.root) { now }
        val b = (lib.import(Fixtures.hiawatha.inputStream(), "hiawatha.epub") as ImportResult.Added).book
        now = 2000L
        lib.savePosition(b.sha256, Fixtures.HIAWATHA_1_206, 0.37, "Introduction")

        val reopened = Library(tmp.root)
        val saved = reopened.book(b.sha256)!!
        assertEquals(Fixtures.HIAWATHA_1_206, saved.progress)
        assertEquals("Introduction", saved.place)
        assertNotNull(reopened.file(saved))

        val copy = tmp.root.resolve("books/${b.sha256}/book.epub")
        assertTrue("the copy is read-only", !copy.canWrite())
        copy.setWritable(true)
        copy.appendBytes(byteArrayOf(0))
        assertNull(reopened.file(saved))
    }
}
