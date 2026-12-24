// Explicit clipboard operations and temporary Finder file ownership.
#import "clipboard/image_io.h"
#include <arpa/inet.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/stat.h>
#include <unistd.h>

// Read a length-prefixed UTF-8 message, with no text in files, argv or logs.
static int receiveText(NSPasteboard *board, NSInteger expected) {
    uint32_t size;
    if (fread(&size, sizeof(size), 1, stdin) != 1) return 4;
    size = ntohl(size);
    if (!size || size > 1024 * 1024) return 4;
    NSMutableData *data = [NSMutableData dataWithLength:size];
    if (fread(data.mutableBytes, 1, size, stdin) != size || fgetc(stdin) != EOF || ferror(stdin)) return 4;
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!text.length) return 4;
    if (board.changeCount != expected) return 5;
    [board clearContents];
    if (![board setString:text forType:NSPasteboardTypeString]) return 1;
    return [[board stringForType:NSPasteboardTypeString] isEqualToString:text] ? 0 : 1;
}

static NSData *copiedImage(NSPasteboard *board, BOOL *isFile) {
    *isFile = [board.types containsObject:NSPasteboardTypeFileURL];
    if (*isFile) {
        NSArray<NSURL *> *urls = [board readObjectsForClasses:@[NSURL.class]
            options:@{NSPasteboardURLReadingFileURLsOnlyKey: @YES}];
        if (urls.count != 1) return nil;
        NSURL *url = urls.firstObject;
        NSNumber *size, *regular;
        if (![url getResourceValue:&regular forKey:NSURLIsRegularFileKey error:nil] || !regular.boolValue ||
            ![url getResourceValue:&size forKey:NSURLFileSizeKey error:nil] ||
            size.unsignedLongLongValue > maxImageBytes) return nil;
        return [NSData dataWithContentsOfURL:url options:NSDataReadingMappedIfSafe error:nil];
    }
    NSString *type = [board availableTypeFromArray:@[NSPasteboardTypePNG, @"public.jpeg",
        @"com.compuserve.gif", @"org.webmproject.webp", NSPasteboardTypeTIFF, @"public.heic"]];
    return type ? [board dataForType:type] : nil;
}

static int exportClip(NSPasteboard *board, NSString *path, BOOL allowText) {
    NSInteger generation = board.changeCount;
    BOOL file = NO;
    NSData *data = copiedImage(board, &file);
    NSString *mime;
    if (data) {
        NSString *type = imageType(data);
        if (!type) return 4;
        mime = @{@"public.png": @"image/png", @"public.jpeg": @"image/jpeg",
            @"com.compuserve.gif": @"image/gif", @"org.webmproject.webp": @"image/webp"}[type];
        if (!mime) {
            NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:data];
            data = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
            if (!data.length || data.length > maxImageBytes) return 4;
            mime = @"image/png";
        }
    } else if (!file && allowText) {
        data = [[board stringForType:NSPasteboardTypeString] dataUsingEncoding:NSUTF8StringEncoding];
        if (!data.length || data.length > 256 * 1024) return 4;
        mime = @"text/plain";
    } else return 4;
    if (board.changeCount != generation) return 5;
    if (![data writeToFile:path options:NSDataWritingAtomic error:nil]) return 1;
    puts(mime.UTF8String);
    return 0;
}

static int importClip(NSPasteboard *board, NSString *path, NSInteger expected, BOOL finder) {
    NSPasteboardItem *item = imageItem([NSData dataWithContentsOfFile:path]);
    if (!item) return 4;
    NSString *file = nil;
    if (finder) {
        NSString *name = finderName(item);
        if (!name) return 4;
        file = [path.stringByDeletingLastPathComponent stringByAppendingPathComponent:name];
        if (![NSFileManager.defaultManager moveItemAtPath:path toPath:file error:nil]) return 1;
    }
    int result = publishImage(board, item, file, expected);
    if (!result && finder) printf("%ld\n%s\n", (long)board.changeCount, file.lastPathComponent.UTF8String);
    return result;
}

// Run in a second process to check that the pasteboard still serves the
// original image after its owner has exited. Never retry over a newer copy.
static int verifyClip(NSPasteboard *board, NSString *path, NSInteger expected) {
    if (board.changeCount != expected) return 5;
    NSData *original = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
    NSString *type = imageType(original);
    if (board.changeCount != expected) return 5;
    NSPasteboardItem *item = board.pasteboardItems.firstObject;
    BOOL verified = type && [[item stringForType:NSPasteboardTypeFileURL] isEqualToString:fileURLString(path)] &&
                    [[item dataForType:type] isEqualToData:original] &&
                    [board canReadObjectForClasses:@[NSImage.class] options:@{}];
    if (board.changeCount != expected) return 5;
    return verified ? 0 : 1;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc < 2) return 2;
        NSString *action = @(argv[1]);
#ifdef PHONE_TEST_PASTEBOARD
        // The regression test must never fall back to the user's clipboard.
        NSString *name = NSProcessInfo.processInfo.environment[@"PHONE_TEST_PASTEBOARD"];
        if (![name hasPrefix:@"phone.test."]) return 2;
        NSPasteboard *board = [NSPasteboard pasteboardWithName:name];
        if ([action isEqualToString:@"clear"]) { [board clearContents]; return 0; }
        if ([action isEqualToString:@"release"]) { [board releaseGlobally]; return 0; }
#else
        NSPasteboard *board = NSPasteboard.generalPasteboard;
#endif
        if ([action isEqualToString:@"count"] && argc == 2) {
            printf("%ld\n", (long)board.changeCount);
            return 0;
        }
        if (argc == 3 && [action isEqualToString:@"receive-text"])
            return receiveText(board, [@(argv[2]) integerValue]);
        if (argc == 3 && ([action isEqualToString:@"export"] || [action isEqualToString:@"paste"]))
            return exportClip(board, @(argv[2]), [action isEqualToString:@"paste"]);
        if (argc == 4 && ([action isEqualToString:@"import"] || [action isEqualToString:@"receive"]))
            return importClip(board, @(argv[2]), [@(argv[3]) integerValue], [action isEqualToString:@"receive"]);
        if (argc == 4 && [action isEqualToString:@"verify"])
            return verifyClip(board, @(argv[2]), [@(argv[3]) integerValue]);
        BOOL hold = argc == 4 && [action isEqualToString:@"hold"];
        if (hold || (argc == 3 && [action isEqualToString:@"wait-for-change"])) {
            NSInteger generation = [@(argv[2]) integerValue];
            NSString *file = nil;
            int directory = -1;
            if (hold) {
                // Own exactly one temporary file until the next copy, even
                // when the mirror or the terminal that started it exits.
                signal(SIGHUP, SIG_IGN);
                setsid();
                file = @(argv[3]);
                NSString *dir = file.stringByDeletingLastPathComponent;
                if (![file.lastPathComponent hasPrefix:@"Phone-"] ||
                    ![dir.lastPathComponent hasPrefix:@"phone-clip."] ||
                    ![dir.stringByDeletingLastPathComponent.stringByResolvingSymlinksInPath
                        isEqualToString:NSTemporaryDirectory().stringByResolvingSymlinksInPath]) return 2;
                directory = open(dir.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW);
                struct stat info;
                if (directory < 0 || fstat(directory, &info) || info.st_uid != getuid() ||
                    (info.st_mode & 077) != 0) return 2;
                @autoreleasepool {
                    // Only report success after reading back both representations
                    // in a different process. Stay silent on a newer copy.
                    int status = verifyClip(board, file, generation);
                    if (!status) fprintf(stderr, "phone：手机图片已复制，切回 Mac 应用或 Finder 按 ⌘V 粘贴。\n");
                    if (status == 1) fprintf(stderr, "phone：未能从 Mac 剪贴板读回图片，请重试。\n");
                }
                freopen("/dev/null", "w", stderr);
            }
            // Only check ownership. Do not read subsequent clipboard contents.
            for (;;) {
                @autoreleasepool {
                    if (board.changeCount != generation) break;
                    [NSThread sleepForTimeInterval:1.0];
                }
            }
            if (hold) {
                unlinkat(directory, file.lastPathComponent.fileSystemRepresentation, 0);
                close(directory);
                rmdir(file.stringByDeletingLastPathComponent.fileSystemRepresentation);
            }
            return 0;
        }
        return 2;
    }
}
