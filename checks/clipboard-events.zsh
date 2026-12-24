#!/bin/zsh -f
# A JDK is enough. No device, SDK or actual clipboard is accessed.
set -eu
cd "${0:A:h:h}"
work=$(mktemp -d "${TMPDIR:-/tmp}/phone-events.XXXXXXXX")
trap '/bin/rm -rf -- "$work"' EXIT
cat > "$work/Context.java" <<'EOF'
package android.content;
public class Context {
    public static final String CLIPBOARD_SERVICE = "clipboard";
    public final ClipboardManager clipboard = new ClipboardManager();
    public final ContentResolver resolver = new ContentResolver();
    public ContentResolver getContentResolver() { return resolver; }
    public Object getSystemService(String name) { return clipboard; }
}
EOF
cat > "$work/Uri.java" <<'EOF'
package android.net;
public class Uri {
    private final String scheme;
    public Uri(String scheme) { this.scheme = scheme; }
    public String getScheme() { return scheme; }
}
EOF
cat > "$work/ContentResolver.java" <<'EOF'
package android.content;
import android.net.Uri;
public class ContentResolver {
    public ContentProviderClient provider = new ContentProviderClient();
    public ContentProviderClient acquireContentProviderClient(Uri uri) { return provider; }
}
EOF
cat > "$work/ContentProviderClient.java" <<'EOF'
package android.content;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import java.util.concurrent.CountDownLatch;
public class ContentProviderClient {
    public String mime = "image/png";
    public long size = -1;
    public CountDownLatch gate = new CountDownLatch(0);
    public CountDownLatch entered = new CountDownLatch(0);
    public volatile int opens;
    public String getType(Uri uri) { return mime; }
    public ParcelFileDescriptor openFile(Uri uri, String mode) throws Exception {
        ++opens;
        entered.countDown();
        gate.await();
        if (size == -2) throw new SecurityException();
        if (size == -3) throw new java.io.FileNotFoundException();
        return new ParcelFileDescriptor(size);
    }
    public android.content.res.AssetFileDescriptor openTypedAssetFileDescriptor(Uri uri, String type, Object opts) {
        if (size != -3 || !"image/*".equals(type)) throw new AssertionError();
        return new android.content.res.AssetFileDescriptor();
    }
    public boolean release() { return true; }
}
EOF
cat > "$work/AssetFileDescriptor.java" <<'EOF'
package android.content.res;
public class AssetFileDescriptor {
    public long getLength() { return 3; }
    public java.io.InputStream createInputStream() { return new java.io.ByteArrayInputStream(new byte[3]); }
    public void close() {}
}
EOF
cat > "$work/ParcelFileDescriptor.java" <<'EOF'
package android.os;
public class ParcelFileDescriptor {
    private final long size;
    public ParcelFileDescriptor(long size) { this.size = size; }
    public long getStatSize() { return size; }
    public static class AutoCloseInputStream extends java.io.ByteArrayInputStream {
        public AutoCloseInputStream(ParcelFileDescriptor file) { super(new byte[65537]); }
    }
}
EOF
cat > "$work/DeviceMessage.java" <<'EOF'
package com.genymobile.scrcpy.control;
public class DeviceMessage {
    final String value;
    DeviceMessage(String value) { this.value = value; }
    public static DeviceMessage createClipboard(String text) { return new DeviceMessage(text); }
}
EOF
cat > "$work/DeviceMessageWriter.java" <<'EOF'
package com.genymobile.scrcpy.control;
import java.io.IOException;
import java.util.concurrent.*;
public class DeviceMessageWriter {
    final BlockingQueue<String> events = new LinkedBlockingQueue<>();
    public synchronized void write(DeviceMessage msg) throws IOException { events.add(msg.value); }
    public synchronized void writeImage(int phase, byte[] data, int size) throws IOException {
        events.add(phase + "/" + size);
    }
    public void expect(String... events) throws Exception {
        for (String expected : events) {
            String actual = this.events.poll(3, TimeUnit.SECONDS);
            if (!expected.equals(actual)) throw new AssertionError("Expected " + expected + " got " + actual);
        }
    }
    public void empty() throws Exception {
        if (events.poll(100, TimeUnit.MILLISECONDS) != null) throw new AssertionError("Extra frame");
    }
}
EOF
cat > "$work/FakeContext.java" <<'EOF'
package com.genymobile.scrcpy;
public final class FakeContext extends android.content.Context {
    private static final FakeContext INSTANCE = new FakeContext();
    public static FakeContext get() { return INSTANCE; }
}
EOF
cat > "$work/ClipDescription.java" <<'EOF'
package android.content;
public class ClipDescription {
    static long clock;
    final long timestamp = ++clock;
    boolean image;
    public boolean hasMimeType(String type) { return image && type.equals("image/*"); }
    final CharSequence label;
    ClipDescription(CharSequence label) { this.label = label; }
    public CharSequence getLabel() { return label; }
    public long getTimestamp() { return timestamp; }
}
EOF
cat > "$work/ClipData.java" <<'EOF'
package android.content;
public class ClipData {
    ClipDescription description;
    CharSequence text;
    android.net.Uri uri;
    ClipData second;
    public android.net.Uri getUri() { return uri; }
    public static ClipData image(CharSequence label, android.net.Uri uri, boolean declared, String caption) {
        ClipData clip = newPlainText(label, caption);
        clip.description.image = declared;
        clip.uri = uri;
        return clip;
    }
    public static ClipData captioned(android.net.Uri uri) {
        ClipData clip = image(null, null, true, "a separate caption");
        clip.second = image(null, uri, true, null);
        return clip;
    }
    public static ClipData newPlainText(CharSequence label, CharSequence text) {
        ClipData clip = new ClipData();
        clip.description = new ClipDescription(label);
        clip.text = text;
        return clip;
    }
    public ClipDescription getDescription() { return description; }
    public int getItemCount() { return second == null ? 1 : 2; }
    public ClipData getItemAt(int index) { return index == 0 ? this : second; }
    public CharSequence getText() { return text; }
}
EOF
cat > "$work/ClipboardManager.java" <<'EOF'
package android.content;
public class ClipboardManager {
    public interface OnPrimaryClipChangedListener { void onPrimaryClipChanged(); }
    private OnPrimaryClipChangedListener listener;
    private ClipData current;
    public void addPrimaryClipChangedListener(OnPrimaryClipChangedListener l) { listener = l; }
    public void setPrimaryClip(ClipData clip) { current = clip; }
    public ClipData getPrimaryClip() { return current; }
    public void notifyChange() { listener.onPrimaryClipChanged(); }
}
EOF
cat > "$work/Test.java" <<'EOF'
package com.genymobile.scrcpy.wrappers;
import java.util.*;
import java.util.concurrent.CountDownLatch;
import android.content.ClipData;
import android.content.ContentProviderClient;
import android.net.Uri;
import com.genymobile.scrcpy.control.DeviceMessageWriter;
import com.genymobile.scrcpy.FakeContext;
public class Test {
    public static void main(String[] args) throws Exception {
        try { run(); } catch (Throwable e) { e.printStackTrace(); System.exit(1); }
        System.exit(0); // no need to wait for idle worker threads
    }
    static void run() throws Exception {
        android.content.ClipboardManager phone = FakeContext.get().clipboard;
        phone.setPrimaryClip(ClipData.newPlainText(null, "before mirror"));
        ClipboardManager bridge = ClipboardManager.create();
        List<CharSequence> received = new ArrayList<>();
        bridge.addPrimaryClipChangedListener(() -> {
            if (received.size() == 2) bridge.setText("interleaved input");
            received.add(bridge.getText());
        });
        String word = "中文 👩‍💻\n";
        bridge.setText(word);
        phone.notifyChange(); // IME observer can run after setText returns
        phone.setPrimaryClip(ClipData.newPlainText(ClipboardManager.MAC_LABEL, "Mac paste"));
        phone.notifyChange();
        phone.setPrimaryClip(ClipData.newPlainText(null, word));
        phone.notifyChange();
        phone.notifyChange(); // Android classifies the same clip later
        phone.setPrimaryClip(ClipData.newPlainText(null, word));
        phone.notifyChange(); // a second user copy of the same value
        phone.setPrimaryClip(ClipData.newPlainText("user", "selected"));
        phone.notifyChange(); // another write between notification and read
        if (!"interleaved input".equals(bridge.getText())) throw new AssertionError();
        phone.notifyChange();
        phone.setPrimaryClip(ClipData.newPlainText(null, null)); // image without text
        phone.notifyChange();
        phone.setPrimaryClip(ClipData.newPlainText(null, ""));
        phone.notifyChange();
        phone.setPrimaryClip(null);
        phone.notifyChange();
        if (!received.equals(Arrays.asList(word, word, "selected"))) throw new AssertionError();

        Uri image = new Uri("content");
        ContentProviderClient provider = FakeContext.get().resolver.provider;
        phone.setPrimaryClip(ClipData.image(null, image, true, "caption"));
        phone.notifyChange(); // disabled: do not open the provider or sync its caption
        if (provider.opens != 0 || received.size() != 3) throw new AssertionError();
        DeviceMessageWriter output = new DeviceMessageWriter();
        ClipboardSync.attach(output);
        phone.setPrimaryClip(ClipData.image(ClipboardManager.MAC_LABEL, image, true, null));
        phone.notifyChange();
        for (String scheme : Arrays.asList("file", "https")) {
            phone.setPrimaryClip(ClipData.image(null, new Uri(scheme), true, "not text"));
            phone.notifyChange();
        }
        output.empty();
        if (provider.opens != 0) throw new AssertionError();
        for (boolean declared : new boolean[]{true, false}) {
            phone.setPrimaryClip(ClipData.image(null, image, declared, declared ? "caption" : null));
            phone.notifyChange();
            phone.notifyChange();
            output.expect("0/0", "1/65536", "1/1", "2/0");
            output.empty();
        }
        provider.mime = "application/pdf";
        phone.setPrimaryClip(ClipData.image(null, image, false, null));
        phone.notifyChange();
        output.expect("0/0", "3/0");
        if (provider.opens != 2) throw new AssertionError();
        provider.mime = "image/png";
        provider.size = -3;
        phone.setPrimaryClip(ClipData.image(null, image, true, null));
        phone.notifyChange();
        output.expect("0/0", "1/3", "2/0");
        for (long size : new long[]{-2, 67108865, 80000}) {
            provider.size = size;
            phone.setPrimaryClip(ClipData.image(null, image, true, null));
            phone.notifyChange();
            output.expect("0/0");
            if (size == 80000) output.expect("1/65536", "1/1");
            output.expect("4/0"); // permission denied, too large or short read
        }
        provider.size = -1;
        provider.gate = new CountDownLatch(1);
        provider.entered = new CountDownLatch(1);
        phone.setPrimaryClip(ClipData.image(null, image, true, null));
        phone.notifyChange();
        output.expect("0/0");
        if (!provider.entered.await(3, java.util.concurrent.TimeUnit.SECONDS)) throw new AssertionError();
        phone.setPrimaryClip(ClipData.newPlainText(null, word));
        phone.notifyChange();
        output.expect(word); // a slow image must not stall or replace newer text
        provider.gate.countDown();
        output.empty();
        provider = new ContentProviderClient();
        FakeContext.get().resolver.provider = provider;
        provider.gate = new CountDownLatch(1);
        provider.entered = new CountDownLatch(1);
        phone.setPrimaryClip(ClipData.image(null, image, true, null));
        phone.notifyChange();
        output.expect("0/0");
        if (!provider.entered.await(3, java.util.concurrent.TimeUnit.SECONDS)) throw new AssertionError();
        FakeContext.get().resolver.provider = new ContentProviderClient();
        phone.setPrimaryClip(ClipData.captioned(new Uri("content")));
        phone.notifyChange();
        output.expect("0/0", "1/65536", "1/1", "2/0");
        provider.gate.countDown();
        output.empty(); // an old provider must not send late bytes or cancel the newer image
        phone.setPrimaryClip(ClipData.newPlainText(null, word));
        phone.notifyChange();
        phone.notifyChange();
        output.expect(word);
        bridge.setText("Mac IME");
        phone.notifyChange();
        output.empty();
    }
}
EOF
javac -encoding UTF-8 -d "$work" "$work"/*.java clipboard/{ClipboardManager,ClipboardSync}.java
java -cp "$work" com.genymobile.scrcpy.wrappers.Test
print 'Clipboard event checks passed'
