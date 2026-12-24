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
    public Object getSystemService(String name) { return clipboard; }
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
    public static ClipData newPlainText(CharSequence label, CharSequence text) {
        ClipData clip = new ClipData();
        clip.description = new ClipDescription(label);
        clip.text = text;
        return clip;
    }
    public ClipDescription getDescription() { return description; }
    public int getItemCount() { return 1; }
    public ClipData getItemAt(int index) { return this; }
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
import android.content.ClipData;
import com.genymobile.scrcpy.FakeContext;
public class Test {
    public static void main(String[] args) {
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
    }
}
EOF
javac -encoding UTF-8 -d "$work" "$work"/*.java clipboard/ClipboardManager.java
java -cp "$work" com.genymobile.scrcpy.wrappers.Test
print 'Clipboard event checks passed'
