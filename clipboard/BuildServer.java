// Merge one adapter into the checksum-pinned scrcpy server with the same D8
// used to build PhoneClipboard. Never silently ship an unfiltered server.
import com.android.tools.r8.D8;
import com.android.tools.r8.D8Command;
import com.android.tools.r8.OutputMode;
import com.android.tools.r8.origin.PathOrigin;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.zip.ZipFile;

public class BuildServer {
    private static final String ADAPTER = "com/genymobile/scrcpy/wrappers/ClipboardManager";

    public static void main(String[] args) throws Exception {
        Path server = Path.of(args[0]);
        Path adapter = Path.of(ADAPTER + ".class");
        PathOrigin original = new PathOrigin(server);
        PathOrigin replacement = new PathOrigin(adapter);
        boolean[] replaced = {false};
        try (ZipFile zip = new ZipFile(server.toFile())) {
            D8.run(D8Command.builder()
                    .addLibraryFiles(Path.of("android.jar"))
                    .addDexProgramData(zip.getInputStream(zip.getEntry("classes.dex")).readAllBytes(), original)
                    .addClassProgramData(Files.readAllBytes(adapter), replacement)
                    .setClassConflictResolver((type, origins, diagnostics) -> {
                        if (!type.getDescriptor().equals("L" + ADAPTER + ";") || origins.size() != 2
                                || !origins.contains(original) || !origins.contains(replacement)) {
                            throw new IllegalStateException("Unexpected duplicate class " + type);
                        }
                        replaced[0] = true;
                        return replacement;
                    })
                    .setMinApiLevel(23)
                    .setOutput(Path.of(args[1]), OutputMode.DexIndexed)
                    .build());
        }
        if (!replaced[0]) throw new IllegalStateException("Incompatible scrcpy clipboard adapter");
    }
}
