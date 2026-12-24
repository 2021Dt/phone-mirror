package com.genymobile.scrcpy.wrappers;

import android.content.ContentProviderClient;
import android.content.Context;
import android.content.res.AssetFileDescriptor;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import com.genymobile.scrcpy.control.DeviceMessage;
import com.genymobile.scrcpy.control.DeviceMessageWriter;
import java.io.FileNotFoundException;
import java.io.IOException;
import java.io.InputStream;
import java.util.concurrent.ArrayBlockingQueue;
import java.util.concurrent.ThreadPoolExecutor;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;

// One control socket, one newest clipboard event. Never block Android's
// clipboard callback, and never let a slow image provider hold up text or HID.
public final class ClipboardSync implements Runnable {
    private static final int BEGIN = 0, DATA = 1, END = 2, CANCEL = 3, ERROR = 4;
    private static final int MAX_BYTES = 64 * 1024 * 1024;
    // A second reader lets a newer image bypass a stuck provider. All writes
    // check ownership under the same lock used by the normal scrcpy writer.
    private static final ThreadPoolExecutor images = worker(2);
    private static final ThreadPoolExecutor texts = worker(1);
    private static volatile DeviceMessageWriter writer;
    private static final AtomicReference<ClipboardSync> latest = new AtomicReference<>();
    private static ClipboardSync streaming; // guarded by writer

    private final Context context;
    private final Uri uri;
    private final boolean declaredImage;
    private final String text;

    private static ThreadPoolExecutor worker(int threads) {
        ThreadPoolExecutor executor = new ThreadPoolExecutor(threads, threads, 15, TimeUnit.SECONDS,
                new ArrayBlockingQueue<Runnable>(1), new ThreadPoolExecutor.DiscardOldestPolicy());
        executor.allowCoreThreadTimeOut(true);
        return executor;
    }

    public static void attach(DeviceMessageWriter output) {
        writer = output;
    }

    static void cancel() {
        latest.set(null);
    }

    static boolean offer(Context context, Uri uri, boolean image, String text) {
        if (writer == null) return false; // stock text-only protocol
        ClipboardSync job = new ClipboardSync(context, uri, image, text);
        latest.set(job);
        (uri == null ? texts : images).execute(job);
        return true;
    }

    private ClipboardSync(Context context, Uri uri, boolean image, String text) {
        this.context = context;
        this.uri = uri;
        this.declaredImage = image;
        this.text = text;
    }

    @Override
    public void run() {
        try {
            synchronized (writer) {
                if (latest.get() != this) return;
                if (uri == null) {
                    streaming = null; // a text message also cancels partial images on the Mac
                    writer.write(DeviceMessage.createClipboard(text));
                    return;
                }
                streaming = this;
                writer.writeImage(BEGIN, null, 0);
            }
            int result;
            try {
                result = transfer();
            } catch (Exception deniedOrBroken) {
                // A provider exception can contain the original URI.
                result = declaredImage ? ERROR : CANCEL;
            }
            synchronized (writer) {
                if (streaming == this) {
                    streaming = null;
                    writer.writeImage(latest.get() == this ? result : CANCEL, null, 0);
                }
            }
        } catch (IOException disconnected) {
            // The control connection is owned by scrcpy.
        } finally {
            latest.compareAndSet(this, null); // do not keep old text or URIs
        }
    }

    private int transfer() throws Exception {
        ContentProviderClient provider = context.getContentResolver().acquireContentProviderClient(uri);
        if (provider == null) throw new IOException();
        try {
            String mime = provider.getType(uri);
            if (mime == null || "application/octet-stream".equals(mime)) {
                if (!declaredImage) return CANCEL;
            } else if (!mime.startsWith("image/")) {
                return CANCEL;
            }
            if (latest.get() != this) return CANCEL;
            ParcelFileDescriptor file;
            try {
                file = provider.openFile(uri, "r");
            } catch (FileNotFoundException noRawFile) {
                // A virtual document may expose only a typed image stream.
                // Do not retry permission failures or request another URI.
                AssetFileDescriptor asset = provider.openTypedAssetFileDescriptor(uri, "image/*", null);
                if (asset == null) return ERROR;
                try (InputStream input = asset.createInputStream()) {
                    return stream(input, asset.getLength());
                } finally {
                    asset.close();
                }
            }
            if (file == null) return ERROR;
            try (InputStream input = new ParcelFileDescriptor.AutoCloseInputStream(file)) {
                return stream(input, file.getStatSize());
            }
        } finally {
            provider.release();
        }
    }

    private int stream(InputStream input, long expected) throws IOException {
        if (expected > MAX_BYTES) return ERROR;
        byte[] chunk = new byte[65536];
        int total = 0;
        while (latest.get() == this) {
            int n = input.read(chunk);
            if (n == -1) {
                return total > 0 && (expected < 0 || expected == total) ? END : ERROR;
            }
            if (n == 0 || (total += n) > MAX_BYTES) return ERROR;
            synchronized (writer) {
                if (latest.get() != this) return CANCEL;
                writer.writeImage(DATA, chunk, n);
            }
        }
        return CANCEL;
    }
}
