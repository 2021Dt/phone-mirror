#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <libkern/OSByteOrder.h>

static const NSUInteger maxImageBytes = 64 * 1024 * 1024;

// ImageIO can return a complete status and even a usable preview for half
// an image. A streaming Android provider may not supply a byte count.
static BOOL hasImageEnd(NSData *data, NSString *type) {
    const uint8_t *p = data.bytes;
    NSUInteger n = data.length;
    if (n < 12) return NO;
    if ([type isEqualToString:NSPasteboardTypePNG]) {
        // Walk the chunks, so a marker inside compressed data cannot end it.
        for (NSUInteger i = 8; i <= n - 12;) {
            uint32_t length = OSReadBigInt32(p, i);
            if (length > n - i - 12) return NO;
            if (!memcmp(p + i + 4, "IEND", 4))
                return !length && OSReadBigInt32(p, i + 8) == 0xae426082;
            i += (NSUInteger)length + 12;
        }
        return NO;
    }
    if ([type isEqualToString:@"public.jpeg"]) {
        // Skip length-prefixed segments (including EXIF thumbnails). Android
        // motion photos may legitimately have more data after the main EOI.
        for (NSUInteger i = 2; i < n;) {
            const uint8_t *mark = memchr(p + i, 0xff, n - i);
            if (!mark) return NO;
            i = mark - p + 1;
            while (i < n && p[i] == 0xff) ++i;
            if (i == n) return NO;
            uint8_t code = p[i++];
            if (code == 0xd9) return YES;
            if (!code || code == 1 || (code >= 0xd0 && code <= 0xd7)) continue;
            if (n - i < 2) return NO;
            uint16_t size = OSReadBigInt16(p, i);
            if (size < 2 || size > n - i) return NO;
            i += size;
        }
        return NO;
    }
    if ([type isEqualToString:@"com.compuserve.gif"]) {
        while (n && !p[n - 1]) --n;
        return n >= 2 && !p[n - 2] && p[n - 1] == 0x3b;
    }
    if (!memcmp(p, "RIFF", 4) && !memcmp(p + 8, "WEBP", 4))
        return OSReadLittleInt32(p, 4) <= n - 8;
    if (!memcmp(p + 4, "ftyp", 4)) { // HEIC, HEIF, AVIF
        for (NSUInteger i = 0; i < n;) {
            if (n - i < 8) return NO;
            uint64_t size = OSReadBigInt32(p, i);
            if (!size) return YES; // last box extends to EOF
            if (size == 1) {
                if (n - i < 16) return NO;
                size = OSReadBigInt64(p, i + 8);
                if (size < 16) return NO;
            }
            if (size < 8 || size > n - i) return NO;
            i += size;
        }
    }
    return YES;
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
        CGImageSourceGetStatus(source) == kCGImageStatusComplete &&
        CGImageSourceGetStatusAtIndex(source, 0) == kCGImageStatusComplete) {
        type = [(__bridge NSString *)CGImageSourceGetType(source) copy];
        if (!type || ![[UTType typeWithIdentifier:type] conformsToType:UTTypeImage] ||
            !hasImageEnd(data, type)) type = nil;
    }
    CFRelease(source);
    return type;
}

// macOS TMPDIR usually ends in '/'. NSString path components can collapse
// the resulting '//' while a URL made directly from the shell path keeps it.
static NSString *fileURLString(NSString *path) {
    return [NSURL fileURLWithPath:path].URLByStandardizingPath.absoluteString;
}

// Build all representations before touching the pasteboard. Preserve the
// provider's bytes for files and support applications that only request PNG.
static NSPasteboardItem *imageItem(NSData *data) {
    NSString *type = imageType(data);
    if (!type) return nil;
    NSImage *image = [[NSImage alloc] initWithData:data];
    if (!image.isValid) return nil;
    NSPasteboardItem *item = [NSPasteboardItem new];
    if (![item setData:data forType:type]) return nil;
    if (![type isEqualToString:NSPasteboardTypePNG]) {
        NSBitmapImageRep *rep = [NSBitmapImageRep imageRepWithData:data];
        NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
        if (!png.length || ![item setData:png forType:NSPasteboardTypePNG]) return nil;
    }
    return item;
}

static NSString *finderName(NSPasteboardItem *item) {
    NSString *ext = [UTType typeWithIdentifier:item.types.firstObject].preferredFilenameExtension;
    if (!ext.length) return nil;
    NSDateFormatter *formatter = [NSDateFormatter new];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"'Phone-'yyyyMMdd-HHmmss-SSS";
    return [[formatter stringFromDate:[NSDate date]] stringByAppendingPathExtension:ext];
}

static int publishImage(NSPasteboard *board, NSPasteboardItem *item, NSString *file, NSInteger expected) {
    if (file && ![item setString:fileURLString(file) forType:NSPasteboardTypeFileURL]) return 1;
    if (board.changeCount != expected) return 5;
    [board clearContents];
    return [board writeObjects:@[item]] ? 0 : 1;
}
