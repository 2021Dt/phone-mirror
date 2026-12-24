import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.ContentProviderClient;
import android.content.ContentResolver;
import android.content.ContentUris;
import android.content.ContentValues;
import android.content.Context;
import android.database.Cursor;
import android.net.Uri;
import android.os.Build;
import android.os.Looper;
import android.os.ParcelFileDescriptor;
import android.provider.MediaStore;

import static com.genymobile.scrcpy.wrappers.ClipboardManager.MAC_LABEL;

import java.io.ByteArrayOutputStream;
import java.io.DataOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;

// Runs once per explicit shortcut with the ADB shell context from the bundled scrcpy server.
public final class PhoneClipboard {
    static final int MAX_BYTES = 64 * 1024 * 1024;
    static final Uri IMAGES = MediaStore.Images.Media.EXTERNAL_CONTENT_URI;
    static final String ALBUM = "Pictures/Phone/";
    final ClipboardManager clipboard;
    final ContentResolver resolver;

    PhoneClipboard() throws Exception {
        Looper.prepareMainLooper();
        Class.forName("com.genymobile.scrcpy.Workarounds").getMethod("apply").invoke(null);
        Context shell = (Context) Class.forName("com.genymobile.scrcpy.FakeContext").getMethod("get").invoke(null);
        clipboard = (ClipboardManager) shell.getSystemService(Context.CLIPBOARD_SERVICE);
        resolver = shell.getContentResolver();
    }

    static int copy(InputStream in, OutputStream out) throws IOException {
        if (in == null || out == null) throw new IOException();
        byte[] buffer = new byte[65536];
        int total = 0;
        for (int n; (n = in.read(buffer)) != -1; ) {
            total += n;
            if (total > MAX_BYTES) throw new IOException();
            out.write(buffer, 0, n);
        }
        if (total == 0) throw new IOException();
        return total;
    }

    ParcelFileDescriptor open(Uri uri, String mode) throws Exception {
        // scrcpy's shell resolver exposes stable providers only.
        ContentProviderClient provider = resolver.acquireContentProviderClient(uri);
        if (provider == null) throw new IOException();
        try {
            return provider.openFile(uri, mode);
        } finally {
            provider.release();
        }
    }

    Uri saveImage(String mime, String name, int size) throws Exception {
        ContentValues values = new ContentValues();
        values.put("_display_name", name);
        values.put("mime_type", mime);
        if (Build.VERSION.SDK_INT >= 29) {
            values.put("relative_path", ALBUM);
            values.put("is_pending", 1);
        }
        Uri uri = resolver.insert(IMAGES, values);
        if (uri == null) throw new IOException();
        boolean published = false;
        try {
            try (OutputStream out = new ParcelFileDescriptor.AutoCloseOutputStream(open(uri, "w"))) {
                if (copy(System.in, out) != size) throw new IOException();
            }
            if (Build.VERSION.SDK_INT >= 29) {
                values.clear();
                values.put("is_pending", 0);
                if (resolver.update(uri, values, null, null) != 1) throw new IOException();
            }
            published = true;
            return uri;
        } finally {
            if (!published) resolver.delete(uri, null, null);
        }
    }

    void setImage(Uri uri, String mime) {
        clipboard.setPrimaryClip(new ClipData(MAC_LABEL, new String[] {mime}, new ClipData.Item(uri)));
    }

    Uri clipboardImage() {
        ClipData clip = clipboard.getPrimaryClip();
        if (clip == null || clip.getItemCount() == 0) return null;
        Uri uri = clip.getItemAt(0).getUri();
        if (uri == null || !"content".equals(uri.getScheme())) return null;
        String mime = resolver.getType(uri);
        return (mime != null ? mime.startsWith("image/") : clip.getDescription().hasMimeType("image/*")) ? uri : null;
    }

    Uri savedImage() throws Exception {
        // Limit the alternative to recent saves in WeChat's public photo folders.
        boolean modern = Build.VERSION.SDK_INT >= 29;
        String where = "date_added >= ? AND " + (modern
                ? "(relative_path LIKE ? OR relative_path LIKE ? OR relative_path LIKE ?)"
                : "(_data LIKE ? OR _data LIKE ? OR _data LIKE ?)");
        String[] args = { Long.toString(System.currentTimeMillis() / 1000 - 180),
                modern ? "Pictures/WeiXin/" : "%/Pictures/WeiXin/%",
                modern ? "DCIM/WeiXin/" : "%/DCIM/WeiXin/%",
                modern ? "tencent/MicroMsg/WeiXin/" : "%/tencent/MicroMsg/WeiXin/%" };
        ContentProviderClient provider = resolver.acquireContentProviderClient(IMAGES);
        if (provider == null) throw new IOException();
        try (Cursor c = provider.query(IMAGES, new String[] {"_id"}, where, args, "date_added DESC, _id DESC")) {
            return c != null && c.moveToFirst() ? ContentUris.withAppendedId(IMAGES, c.getLong(0)) : null;
        } finally {
            provider.release();
        }
    }

    int run(String[] args) throws Exception {
        String mode = args[0];
        if (mode.equals("pull") || mode.equals("saved")) {
            Uri uri = mode.equals("pull") ? clipboardImage() : savedImage();
            if (uri == null) return 4;
            try (InputStream in = new ParcelFileDescriptor.AutoCloseInputStream(open(uri, "r"))) {
                copy(in, System.out);
                System.out.flush();
            }
        } else if (mode.equals("read-text")) {
            ClipData clip = clipboard.getPrimaryClip();
            if (clip == null || clip.getItemCount() == 0) return 4;
            CharSequence value = clip.getItemAt(0).getText();
            if (value == null || value.length() == 0) return 4;
            byte[] bytes = value.toString().getBytes("UTF-8");
            if (bytes.length > 1024 * 1024) return 5;
            // The Mac can reject a short ADB read before replacing its clipboard.
            DataOutputStream out = new DataOutputStream(System.out);
            out.writeInt(bytes.length);
            out.write(bytes);
            out.flush();
        } else if (mode.equals("text")) {
            ByteArrayOutputStream text = new ByteArrayOutputStream();
            copy(System.in, text);
            String value = text.toString("UTF-8");
            clipboard.setPrimaryClip(ClipData.newPlainText(MAC_LABEL, value));
            ClipData actual = clipboard.getPrimaryClip();
            if (actual == null || actual.getItemCount() == 0 || !value.equals(actual.getItemAt(0).getText())) return 1;
        } else if (mode.equals("push") || mode.equals("wechat")) {
            Uri uri = saveImage(args[1], args[2], Integer.parseInt(args[3]));
            if (mode.equals("push")) {
                try {
                    setImage(uri, args[1]);
                    if (!uri.equals(clipboardImage())) return 6;
                } catch (SecurityException denied) {
                    return 6;
                }
            }
            System.out.println(uri);
        } else {
            return 2;
        }
        return 0;
    }

    public static void main(String[] args) {
        try {
            System.exit(new PhoneClipboard().run(args));
        } catch (Throwable error) {
            System.err.println("phone clipboard: " + error.getClass().getSimpleName());
            System.exit(1);
        }
    }
}
