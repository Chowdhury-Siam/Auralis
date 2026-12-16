package app.auralis.core;

import java.nio.charset.StandardCharsets;

final class JniHost {
    private static byte[] bytes(String value) {
        return value.getBytes(StandardCharsets.UTF_8);
    }

    private static void contains(byte[] value, String expected) {
        if (value == null || !new String(value, StandardCharsets.UTF_8).contains(expected))
            throw new AssertionError("Missing response field: " + expected);
    }

    public static void main(String[] arguments) {
        byte[] opened = CoreNative.open(bytes("{\"account\":\"বাংলা\"}"));
        contains(opened, "\"generation\":1");
        String result = new String(opened, StandardCharsets.UTF_8);
        long app = Long.parseUnsignedLong(result.replaceFirst(".*\"handle\":([0-9]+).*", "$1"));
        try {
            long sub = CoreNative.subscribe(app);
            if (sub == 0) throw new AssertionError("Subscription unavailable");
            contains(CoreNative.command(app, bytes(
                "{\"generation\":1,\"command\":{\"op\":\"set_volume\",\"volume\":30}}")), "\"volume\":30");
            contains(CoreNative.poll(app, sub, 5), "\"service\":\"preferences\"");
            if (CoreNative.unsubscribe(app, sub) != 1) throw new AssertionError("Unsubscribe failed");
            contains(CoreNative.query(app, bytes("{\"op\":\"state\"}")), "বাংলা");
            contains(CoreNative.query(app, bytes(
                "{\"op\":\"translation_batches\",\"provider\":\"deep_l\",\"lengths\":[1,2]}")), "[[0,1]]");
            long[] bounds = new long[2];
            if (!CoreNative.byteRange(bytes("bytes=-10"), 90, bounds) || bounds[0] != 80 || bounds[1] != 89)
                throw new AssertionError("Bad range");
            if (CoreNative.byteRange(bytes("bytes=-10"), 90, new long[1]))
                throw new AssertionError("Undersized range output accepted");
            contains(CoreNative.query(app, bytes("{\"op\":\"stream_window\",\"size\":10485760,"
                + "\"offset\":5242880,\"available\":0,\"preload\":true}")), "\"download\":524288");
            int[] cues = CoreNative.lrcCues("[00:09.250]বাংলা".toCharArray());
            if (cues == null || cues.length != 3 || cues[0] != 9250)
                throw new AssertionError("Timed lyrics unavailable");
            if (CoreNative.spectrum(new byte[1024], 48000).length != 512)
                throw new AssertionError("Spectrum unavailable");
            long td = CoreNative.tdOpen(bytes(arguments[0]));
            if (td == 0) throw new AssertionError("TDLib fixture unavailable");
            try {
                CoreNative.tdPoll(td);
                if (CoreNative.tdRequest(td, bytes("{\"@type\":\"getAuthorizationState\",\"@extra\":\"1\"}"), 1000) != 1)
                    throw new AssertionError("TDLib request rejected");
                boolean matched = false;
                for (int step = 0; step < 4; ++step) {
                    byte[] frame = CoreNative.tdPoll(td);
                    if (frame != null && new String(frame, StandardCharsets.UTF_8).contains("\"@extra\":\"1\"")) {
                        matched = true;
                        break;
                    }
                }
                if (!matched) throw new AssertionError("No correlated TDLib frame");
            } finally {
                CoreNative.tdClose(td);
            }
        } finally {
            if (CoreNative.close(app) != 1) throw new AssertionError("Close failed");
        }
        contains(CoreNative.query(app, bytes("{\"op\":\"state\"}")), "\"error\":\"closed\"");
        System.out.println("JNI host verified application, Unicode, events, provider policy, ranges and TDLib");
    }
}
