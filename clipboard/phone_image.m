#import "image_io.h"
#undef MIN
#undef MAX
#include "phone_image.h"
#include "events.h"
#include "util/file.h"
#include "util/log.h"
#include <unistd.h>

enum { BEGIN, DATA, END, CANCEL, ERROR };

// Just one receiver and one in-flight image per scrcpy process. The receiver
// owns the buffer. Both pasteboard callbacks use the same SDL FIFO as text.
static NSMutableData *incoming;
static NSInteger generation;

static void begin(void *unused) {
    (void)unused;
    generation = NSPasteboard.generalPasteboard.changeCount;
}

static bool keepForFinder(NSString *file, NSInteger count) {
    char *helper = sc_file_get_local_path("phone-pasteboard");
    if (!helper) return false;
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@(helper)];
    free(helper);
    task.arguments = @[@"hold", @(count).stringValue, file];
    task.standardInput = task.standardOutput = NSFileHandle.fileHandleWithNullDevice;
    return [task launchAndReturnError:nil];
}

static void publish(void *userdata) {
    @autoreleasepool {
        NSPasteboardItem *item = CFBridgingRelease(userdata);
        NSPasteboard *board = NSPasteboard.generalPasteboard;
        if (board.changeCount != generation) return;
        NSString *name = finderName(item);
        NSString *pattern = [NSTemporaryDirectory() stringByAppendingPathComponent:@"phone-clip.XXXXXXXX"];
        char *path = strdup(pattern.fileSystemRepresentation);
        if (!name || !path || !mkdtemp(path)) {
            free(path);
            LOGW("无法创建临时图片文件");
            return;
        }
        NSString *file = [@(path) stringByAppendingPathComponent:name];
        NSData *original = [item dataForType:item.types.firstObject];
        if (![original writeToFile:file options:NSDataWritingWithoutOverwriting error:nil] ||
            publishImage(board, item, file, generation) != 0 ||
            !keepForFinder(file, board.changeCount)) {
            unlink(file.fileSystemRepresentation);
            rmdir(path);
            LOGW("未能同步手机图片，或 Mac 剪贴板已有新内容");
        }
        free(path);
    }
}

void phone_image_cancel(void) {
    incoming = nil;
}

void phone_image_frame(uint8_t phase, const uint8_t *data, size_t length) {
    if (!getenv("PHONE_IMAGE_SYNC")) return;
    @autoreleasepool {
        switch (phase) {
            case BEGIN:
                incoming = sc_run_on_main_thread(begin, NULL, false) ? [NSMutableData data] : nil;
                return;
            case DATA:
                if (!incoming) return;
                if (length > maxImageBytes - incoming.length) {
                    incoming = nil;
                    LOGW("手机图片超过 64 MiB");
                    return;
                }
                [incoming appendBytes:data length:length];
                return;
            case END: {
                if (!incoming) return;
                NSPasteboardItem *item = imageItem(incoming);
                if (item) {
                    void *owned = (__bridge_retained void *)item;
                    if (!sc_run_on_main_thread(publish, owned, false)) CFRelease(owned);
                } else {
                    LOGW("手机图片不完整或格式不受支持");
                }
                break;
            }
            case ERROR:
                LOGW("无法读取手机剪贴板图片，可在投屏中按 ⌘C 复制当前画面");
                break;
            case CANCEL:
                break;
        }
        incoming = nil;
    }
}
