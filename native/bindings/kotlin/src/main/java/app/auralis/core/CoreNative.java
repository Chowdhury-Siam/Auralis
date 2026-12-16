package app.auralis.core;

/** JNI wire calls. Use AuralisSession and TelegramTransport to own handles. */
final class CoreNative {
    static {
        System.loadLibrary("auralis_core_jni");
        if (abi() != 1) throw new UnsatisfiedLinkError("Unsupported Auralis core ABI");
    }

    private CoreNative() {}
    private static native int abi();
    static native byte[] open(byte[] json);
    static native byte[] command(long app, byte[] json);
    static native byte[] query(long app, byte[] json);
    static native int close(long app);
    static native long subscribe(long app);
    static native byte[] poll(long app, long subscription, int limit);
    static native int unsubscribe(long app, long subscription);
    static native long mediaOpen(long app, byte[] json);
    static native byte[] mediaRead(long app, long reader, int offset, int limit);
    static native int mediaClose(long app, long reader);
    static native byte[] library(byte[] path, byte[] json);
    static native byte[] offline(byte[] path, byte[] json);
    static native byte[] identify(byte[] json);
    static native int[] lrcCues(char[] text);
    static native float[] spectrum(byte[] waveform, int rate);
    static native byte[] listeningSummary(byte[] json);
    static native byte[] lyricTiming(char[] text, int format);
    static native byte[] cacheRead(byte[] path, int limit);
    static native boolean cacheWrite(byte[] path, byte[] data);
    static native boolean byteRange(byte[] header, long size, long[] bounds);
    static native long tdOpen(byte[] path);
    static native int tdRequest(long transport, byte[] json, int timeout);
    static native int tdAuth(long transport, byte[] json, int timeout);
    static native int tdScan(long transport, byte[] json, int timeout);
    static native int tdState(long transport);
    static native int tdCancel(long transport, byte[] key);
    static native int tdAttachMusic(long transport, byte[] path);
    static native int tdAttachVideo(long transport, byte[] path);
    static native byte[] tdPoll(long transport);
    static native void tdClose(long transport);
}
