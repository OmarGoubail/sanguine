package io.sanguine.engine;

import java.io.Closeable;
import java.io.IOException;
import java.io.InterruptedIOException;
import java.nio.charset.StandardCharsets;

/** One local EPUB session. Use off the UI thread and close when leaving the reader. */
public final class NativeReader implements Closeable {
    static {
        System.loadLibrary("sanguine_jni");
    }

    private long handle;

    public NativeReader(String epubPath, String fontPrefix) throws IOException {
        // JNI strings use modified UTF-8, which corrupts supplementary characters in paths.
        handle = create(epubPath.getBytes(StandardCharsets.UTF_8), fontPrefix.getBytes(StandardCharsets.UTF_8));
        if (handle == 0) throw new IOException("Cannot create reader");
    }

    /** One desk JSON request. Book and position errors remain ordinary {"ok":false} replies. */
    public synchronized String request(String json) throws IOException {
        if (handle == 0) throw new IOException("Reader is closed");
        byte[] request = json.getBytes(StandardCharsets.UTF_8);
        if (request.length > 65536) throw new IOException("Reader request exceeds 64 KiB");
        Thread worker = Thread.currentThread();
        if (worker.isInterrupted()) throw new InterruptedIOException("Reader request interrupted before dispatch");
        try {
            byte[] reply = exchange(handle, request);
            if (reply == null) throw new IOException("Cannot read native reply");
            String result = new String(reply, StandardCharsets.UTF_8);
            if (worker.isInterrupted()) throw new InterruptedIOException("Reader request interrupted during dispatch");
            return result;
        } catch (Throwable failure) {
            // The cursor may have moved even if JNI could not deliver the reply.
            try {
                close();
            } catch (IOException closeFailure) {
                failure.addSuppressed(closeFailure);
            }
            throw failure;
        }
    }

    @Override public synchronized void close() throws IOException {
        if (handle == 0) return;
        long session = handle;
        handle = 0;
        if (!destroy(session)) throw new IOException("Cannot close reader");
    }

    private static native long create(byte[] path, byte[] prefix);
    private static native byte[] exchange(long handle, byte[] request) throws IOException;
    private static native boolean destroy(long handle);
}
