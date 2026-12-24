// Read or replace the Mac pasteboard only for an explicit phone clipboard action.
#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <arpa/inet.h>

static const NSUInteger maxImageBytes = 64 * 1024 * 1024;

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

static NSString *imageType(NSData *data) {
    if (!data.length || data.length > maxImageBytes) return nil;
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    if (!source) return nil;
    NSDictionary *properties = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
    double width = [properties[(__bridge NSString *)kCGImagePropertyPixelWidth] doubleValue];
    double height = [properties[(__bridge NSString *)kCGImagePropertyPixelHeight] doubleValue];
    NSString *type = nil;
    if (width > 0 && height > 0 && width * height <= 64000000 &&
        CGImageSourceGetStatusAtIndex(source, 0) == kCGImageStatusComplete) {
        type = [(__bridge NSString *)CGImageSourceGetType(source) copy];
    }
    CFRelease(source);
    return type;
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

// macOS TMPDIR usually ends in '/'. NSString path components can collapse
// the resulting '//' while a URL made directly from the shell path keeps it.
static NSString *fileURLString(NSString *path) {
    return [NSURL fileURLWithPath:path].URLByStandardizingPath.absoluteString;
}

static int importClip(NSPasteboard *board, NSString *path, NSInteger expected, BOOL finder) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    NSString *type = imageType(data);
    if (!type) return 4;
    NSImage *image = [[NSImage alloc] initWithData:data];
    if (!image.isValid) return 4;
    NSPasteboardItem *item = [NSPasteboardItem new];
    if (![item setData:data forType:type]) return 4;
    if (![type isEqualToString:NSPasteboardTypePNG]) {
        NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:data];
        NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        if (!png.length || ![item setData:png forType:NSPasteboardTypePNG]) return 4;
    }
    NSString *name = nil;
    if (finder) {
        // Reuse the only copy in the private transfer directory. Finder needs
        // a live file URL, while image editors and chats need the actual data.
        NSString *ext = [UTType typeWithIdentifier:type].preferredFilenameExtension;
        if (!ext.length) return 4;
        NSDateFormatter *formatter = [NSDateFormatter new];
        formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        formatter.dateFormat = @"'Phone-'yyyyMMdd-HHmmss-SSS";
        name = [[formatter stringFromDate:[NSDate date]] stringByAppendingPathExtension:ext];
        NSString *file = [path.stringByDeletingLastPathComponent stringByAppendingPathComponent:name];
        if (![NSFileManager.defaultManager moveItemAtPath:path toPath:file error:nil] ||
            ![item setString:fileURLString(file) forType:NSPasteboardTypeFileURL]) return 1;
    }
    if (board.changeCount != expected) return 5;
    [board clearContents];
    if (![board writeObjects:@[item]]) return 1;
    if (finder) printf("%ld\n%s\n", (long)board.changeCount, name.UTF8String);
    return 0;
}

// Run in a second process to check that the pasteboard still serves the
// original image after its owner has exited. Never retry over a newer copy.
static int verifyClip(NSPasteboard *board, NSString *path, NSInteger expected) {
    if (board.changeCount != expected) return 5;
    NSData *original = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
    NSString *type = imageType(original);
    NSPasteboardItem *item = board.pasteboardItems.firstObject;
    if (!type || ![[item dataForType:type] isEqualToData:original] ||
        ![board canReadObjectForClasses:@[NSImage.class] options:@{}]) return 1;
    if (![[item stringForType:NSPasteboardTypeFileURL] isEqualToString:fileURLString(path)]) return 1;
    return board.changeCount == expected ? 0 : 5;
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
        if (argc == 3 && [action isEqualToString:@"wait-for-change"]) {
            NSInteger generation = [@(argv[2]) integerValue];
            // Only check ownership. Do not read subsequent clipboard contents.
            for (;;) {
                @autoreleasepool {
                    if (board.changeCount != generation) return 0;
                    [NSThread sleepForTimeInterval:1.0];
                }
            }
        }
        return 2;
    }
}
