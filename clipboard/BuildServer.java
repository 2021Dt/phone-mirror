// Merge clipboard adapters into the checksum-pinned scrcpy server with the same D8
// used to build PhoneClipboard. Never silently ship an unfiltered server.
import com.android.tools.r8.D8;
import com.android.tools.r8.D8Command;
import com.android.tools.r8.OutputMode;
import com.android.tools.r8.origin.PathOrigin;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.zip.ZipFile;

public class BuildServer {
    private static final String ROOT = "com/genymobile/scrcpy/";

    public static void main(String[] args) throws Exception {
        Path server = Path.of(args[0]);
        PathOrigin original = new PathOrigin(server);
        Map<String, PathOrigin> replacements = new ConcurrentHashMap<>();
        D8Command.Builder builder = D8Command.builder();
        for (String type : new String[] {"wrappers/ClipboardManager", "control/DeviceMessageWriter", "wrappers/ClipboardSync"}) {
            Path adapter = Path.of(ROOT + type + ".class");
            PathOrigin origin = new PathOrigin(adapter);
            builder.addClassProgramData(Files.readAllBytes(adapter), origin);
            if (!type.equals("wrappers/ClipboardSync")) replacements.put("L" + ROOT + type + ";", origin);
        }
        try (ZipFile zip = new ZipFile(server.toFile())) {
            D8.run(builder
                    .addLibraryFiles(Path.of("android.jar"))
                    .addDexProgramData(zip.getInputStream(zip.getEntry("classes.dex")).readAllBytes(), original)
                    .setClassConflictResolver((type, origins, diagnostics) -> {
                        PathOrigin replacement = replacements.remove(type.getDescriptor());
                        if (replacement == null || origins.size() != 2
                                || !origins.contains(original) || !origins.contains(replacement)) {
                            throw new IllegalStateException("Unexpected duplicate class " + type);
                        }
                        return replacement;
                    })
                    .setDisableDesugaring(true) // javac --release 8, no lambdas or default methods
                    .setMinApiLevel(23)
                    .setOutput(Path.of(args[1]), OutputMode.DexIndexed)
                    .build());
        }
        if (!replacements.isEmpty()) throw new IllegalStateException("Incompatible scrcpy clipboard adapters");
    }
}
