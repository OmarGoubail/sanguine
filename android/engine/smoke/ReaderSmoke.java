import io.sanguine.engine.NativeReader;
import java.io.IOException;
import java.io.InterruptedIOException;
import java.util.Arrays;
import java.util.Base64;
import org.json.JSONObject;

/** Linux JVM check of the same Java, JNI and Blood sources as the Android library. */
public final class ReaderSmoke {
    private static String open(String progress) {
        return new JSONObject().put("op", "open").put("width", 320).put("height", 400)
                .put("margin", 20).put("size", 20).put("progress", progress).toString();
    }

    private static JSONObject page(NativeReader reader, String request) throws IOException {
        JSONObject reply = new JSONObject(reader.request(request));
        if (!reply.getBoolean("ok")) throw new AssertionError(reply.getString("error"));
        byte[] pixels = Base64.getDecoder().decode(reply.getString("pixels"));
        if (pixels.length != reply.getInt("width") * reply.getInt("height")) {
            throw new AssertionError("Wrong pixel count");
        }
        for (byte pixel : pixels) if (pixel != pixels[0]) return reply;
        throw new AssertionError("Blank page");
    }

    public static void main(String[] args) throws IOException {
        if (args.length < 2) throw new IllegalArgumentException("Pass a font prefix and at least one EPUB");
        String prefix = args[0];
        for (String path : Arrays.copyOfRange(args, 1, args.length)) {
            String saved;
            JSONObject turned;
            try (NativeReader reader = new NativeReader(path, prefix)) {
                JSONObject first = page(reader, open(""));
                if (path.endsWith("hiawatha.epub")) {
                    first = page(reader, "{\"op\":\"next\"}");
                    if (!first.getString("text").startsWith("Should you ask me")) throw new AssertionError("Missing verse");
                }
                turned = page(reader, "{\"op\":\"next\"}");
                saved = turned.getString("progress");
                if (path.endsWith("hiawatha.epub") && !saved.matches("sanguine:1:1:[1-9][0-9]*:[0-9a-f]{64}")) {
                    throw new AssertionError("Expected a point within the verse");
                }
                if (!saved.startsWith("sanguine:1:") || saved.equals(first.getString("progress"))
                        || first.getString("pixels").equals(turned.getString("pixels"))) {
                    throw new AssertionError("Turn did not advance");
                }
                if (path.endsWith("hiawatha.epub")) {
                    String huge = new JSONObject(open("")).put("width", 3072).put("height", 4096).put("size", 80).toString();
                    if (new JSONObject(reader.request(huge)).getBoolean("ok")) throw new AssertionError("Oversize open accepted");
                    Thread.currentThread().interrupt();
                    try {
                        reader.request("{\"op\":\"next\"}");
                        throw new AssertionError("Interrupted turn accepted");
                    } catch (InterruptedIOException expected) {
                        if (!Thread.interrupted()) throw new AssertionError("Interrupt flag lost");
                    }
                }
                JSONObject resized = page(reader,
                        "{\"op\":\"resize\",\"width\":520,\"height\":600,\"size\":26,\"margin\":20}");
                if (!saved.equals(resized.getString("progress"))) throw new AssertionError("Reflow moved position");
            }
            try (NativeReader reader = new NativeReader(path, prefix)) {
                JSONObject resumed = page(reader, open(saved));
                for (String key : new String[]{"progress", "text", "pixels"}) {
                    if (!turned.getString(key).equals(resumed.getString(key))) throw new AssertionError("Changed " + key);
                }
                String bad = saved.substring(0, saved.length() - 1) + (saved.endsWith("0") ? "1" : "0");
                if (new JSONObject(reader.request(open(bad))).getBoolean("ok")) throw new AssertionError("Wrong digest accepted");
                if (page(reader, "{\"op\":\"back\"}").getString("progress").equals(saved)) throw new AssertionError("Back failed");
            }
            System.out.println(path + ": turned, reflowed and resumed at " + saved.split(":")[2] + ":" + saved.split(":")[3]);
        }
    }
}
