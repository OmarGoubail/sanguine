package io.sanguine.reader

import io.sanguine.reader.engine.EngineConnection
import io.sanguine.reader.engine.EngineFactory
import org.junit.Assume
import java.io.BufferedReader
import java.io.File
import java.io.IOException
import java.util.concurrent.TimeUnit

/**
 * Test fixtures. Books come from the Sanguine checkout:
 * engine/bench/controlled/hiawatha.epub and prototypes/assets/books/{warpeace,moby}.epub.
 */
object Fixtures {
    val root: File = generateSequence(File("").absoluteFile) { it.parentFile }.first { File(it, "engine/tools/desk").isDirectory }
    val hiawatha = File(root, "engine/bench/controlled/hiawatha.epub")
    val warpeace = File(root, "prototypes/assets/books/warpeace.epub")
    val moby = File(root, "prototypes/assets/books/moby.epub")
    val fontPrefix = File(root, "engine/assets/fonts/Literata").absolutePath

    /** The example position from docs/reading-position.md: “With their frequent repetitions,”. */
    const val HIAWATHA_1_206 = "sanguine:1:1:206:704f0fb0dd187d67c6b8b2ef75a175bc9cce2fc9417d5f46d0b69998fcfbf98c"

    /**
     * HOST ENGINE TRANSPORT, not the Android JNI library: the real Blood engine built for Linux as
     * `desk` (engine/tools/desk), driven over a pipe with the same JSON lines that NativeReader takes.
     * Set SANGUINE_DESK to the binary. Tests that need it are skipped, and say so, without it.
     */
    val desk: EngineFactory = EngineFactory { epub, fontPrefix ->
        val path = System.getenv("SANGUINE_DESK")
        Assume.assumeTrue("SANGUINE_DESK is not set: engine tests skipped", path != null && File(path).canExecute())
        DeskProcess(ProcessBuilder(path, epub.absolutePath, fontPrefix).redirectError(File("/dev/null")).start())
    }

    private class DeskProcess(private val p: Process) : EngineConnection {
        private val out = p.outputStream.bufferedWriter()
        private val input: BufferedReader = p.inputStream.bufferedReader()

        @Synchronized
        override fun request(json: String): String {
            out.write(json); out.write("\n"); out.flush()
            return input.readLine() ?: throw IOException("desk exited")
        }

        override fun close() {
            runCatching { out.close() }
            if (!p.waitFor(5, TimeUnit.SECONDS)) p.destroyForcibly()
        }
    }
}
