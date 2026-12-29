package io.sanguine.reader

import android.app.Application
import android.graphics.Typeface
import io.sanguine.reader.engine.EngineFactory
import io.sanguine.reader.engine.NativeEngineFactory
import io.sanguine.reader.library.Library
import java.io.File

class SanguineApp : Application() {
    /** All app data: the library, its EPUB copies and the reader fonts. Tests replace it. */
    var home: File = File("")
        private set
    var engine: EngineFactory = NativeEngineFactory
    val library: Library by lazy { Library(File(home, "library")) }

    private val faces = HashMap<Boolean, Typeface?>()

    override fun onCreate() {
        super.onCreate()
        home = File(filesDir, "sanguine")
    }

    /** For tests: an isolated home and engine, set before any screen starts. */
    fun useForTests(home: File, engine: EngineFactory) {
        this.home = home
        this.engine = engine
    }

    /**
     * The absolute prefix of the four Literata files that the engine reads, ending in /Literata.
     * The engine module bundles them as assets; they are copied once into private storage.
     */
    fun fontPrefix(): String {
        val dir = File(home, "fonts").apply { mkdirs() }
        for (style in STYLES) {
            val out = File(dir, "Literata-$style.ttf")
            if (out.isFile && out.length() > 0) continue
            val tmp = File(dir, "Literata-$style.ttf.tmp")
            assets.open("fonts/Literata-$style.ttf").use { input -> tmp.outputStream().use { input.copyTo(it) } }
            tmp.renameTo(out)
        }
        return File(dir, "Literata").absolutePath
    }

    /** Literata for titles, as Studio's --serif. Falls back to the system serif. */
    fun serif(bold: Boolean): Typeface? = faces.getOrPut(bold) {
        runCatching { Typeface.createFromFile(File(fontPrefix() + if (bold) "-Bold.ttf" else "-Regular.ttf")) }.getOrNull()
    }

    companion object {
        val STYLES = listOf("Regular", "Italic", "Bold", "BoldItalic")
    }
}
