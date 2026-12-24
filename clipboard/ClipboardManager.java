// Clipboard adapter for the pinned scrcpy 5.0.1 server.
package com.genymobile.scrcpy.wrappers;

import android.content.ClipData;
import android.content.ClipDescription;
import android.content.ClipboardManager.OnPrimaryClipChangedListener;
import android.content.Context;
import android.net.Uri;

public final class ClipboardManager implements OnPrimaryClipChangedListener {
    // A label is metadata, never part of the text pasted into an input field.
    public static final String MAC_LABEL = "com.phone-mirror.mac";
    private final android.content.ClipboardManager manager;
    private final Context context;
    private final ThreadLocal<CharSequence> notification = new ThreadLocal<>();
    private OnPrimaryClipChangedListener listener;
    private long lastTimestamp;
    private int lastHash;

    static ClipboardManager create() {
        try {
            Context context = (Context) Class.forName("com.genymobile.scrcpy.FakeContext")
                    .getMethod("get").invoke(null);
            android.content.ClipboardManager manager =
                    (android.content.ClipboardManager) context.getSystemService(Context.CLIPBOARD_SERVICE);
            return manager == null ? null : new ClipboardManager(context, manager);
        } catch (ReflectiveOperationException e) {
            return null;
        }
    }

    private ClipboardManager(Context context, android.content.ClipboardManager manager) {
        this.context = context;
        this.manager = manager;
    }

    private static CharSequence text(ClipData clip) {
        return clip == null || clip.getItemCount() == 0 ? null : clip.getItemAt(0).getText();
    }

    public CharSequence getText() {
        // Controller calls back synchronously. Use the exact clip checked below
        // even if an IME commit or another copy has already replaced it.
        CharSequence current = notification.get();
        return current != null ? current : text(manager.getPrimaryClip());
    }

    public boolean setText(CharSequence text) {
        manager.setPrimaryClip(ClipData.newPlainText(MAC_LABEL, text));
        return true;
    }

    public void addPrimaryClipChangedListener(OnPrimaryClipChangedListener listener) {
        this.listener = listener;
        manager.addPrimaryClipChangedListener(this);
    }

    // Public since API 26. Older Android releases still deliver each event.
    private static long timestamp(ClipDescription description) {
        try {
            return (Long) ClipDescription.class.getMethod("getTimestamp").invoke(description);
        } catch (ReflectiveOperationException ignored) {
            return 0;
        }
    }

    @Override
    public void onPrimaryClipChanged() {
        ClipData clip;
        try {
            clip = manager.getPrimaryClip();
        } catch (SecurityException denied) {
            ClipboardSync.cancel();
            return;
        }
        if (clip == null || clip.getItemCount() == 0) {
            ClipboardSync.cancel();
            return;
        }
        ClipDescription description = clip.getDescription();
        // Android may notify after scrcpy's isSettingClipboard flag is reset.
        if (MAC_LABEL.equals(String.valueOf(description.getLabel()))) {
            ClipboardSync.cancel();
            return;
        }

        // Android can notify a second time after classifying the same clip.
        // A new copy of identical data has a new timestamp and must go through.
        CharSequence value = text(clip);
        boolean hasText = value != null && value.length() != 0;
        Uri uri = clip.getItemAt(0).getUri();
        boolean image = description.hasMimeType("image/*");
        // Some apps put the caption and the image in separate items.
        if (image) {
            for (int i = 1; uri == null && i < clip.getItemCount(); ++i) {
                uri = clip.getItemAt(i).getUri();
            }
        }
        long time = timestamp(description);
        int hash = uri != null ? uri.hashCode() : hasText ? value.toString().hashCode() : 0;
        if (time > 0 && time == lastTimestamp && hash == lastHash) return;
        lastTimestamp = time;
        lastHash = hash;
        // Prefer the image to its optional caption. Never follow file/HTTP URLs.
        if (image || (uri != null && !hasText)) {
            if (uri != null && "content".equals(uri.getScheme())) {
                ClipboardSync.offer(context, uri, image, null);
            } else {
                ClipboardSync.cancel();
            }
            return;
        }
        if (!hasText) {
            ClipboardSync.cancel();
            return;
        }
        if (ClipboardSync.offer(context, null, false, value.toString())) return;
        notification.set(value);
        try {
            listener.onPrimaryClipChanged();
        } finally {
            notification.remove();
        }
    }
}
