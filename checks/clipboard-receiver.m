// Link against the release client, replacing only main(). No phone, Mac
// general pasteboard, video window, or accessibility permission is needed.
#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#include <arpa/inet.h>
#include <sys/socket.h>
#include <unistd.h>
#undef MIN
#undef MAX
#include "device_msg.h"
#include "events.h"
#include "receiver.h"
#include <SDL3/SDL.h>

#define CHECK(x) do { if (!(x)) { fprintf(stderr, "FAIL line %d: %s\n", __LINE__, #x); exit(1); } } while (0)
static NSPasteboard *board;
static int writer;
static bool failed;

static id testBoard(id self, SEL cmd) { return board; }
static void ended(struct sc_receiver *r, bool error, void *userdata) { failed = error; }

static void pump(unsigned ms) {
    uint64_t until = SDL_GetTicks() + ms;
    do {
        @autoreleasepool {
            SDL_PumpEvents();
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.002]];
        }
    } while (SDL_GetTicks() < until);
}

static void sendAll(const void *bytes, size_t len) {
    while (len) {
        ssize_t n = write(writer, bytes, len);
        CHECK(n > 0);
        bytes = (const uint8_t *)bytes + n;
        len -= n;
    }
}

static void part(uint8_t phase, const void *bytes, uint32_t size) {
    uint8_t header[] = {3, phase};
    uint32_t length = htonl(size);
    sendAll(header, 2);
    sendAll(&length, 4);
    sendAll(bytes, size);
}

static void picture(NSData *data, uint8_t finish) {
    part(0, NULL, 0);
    for (size_t offset = 0; offset < data.length; offset += 65536) {
        part(1, (const uint8_t *)data.bytes + offset, MIN(65536, data.length - offset));
    }
    part(finish, NULL, 0);
}

static void text(const char *value) {
    uint8_t type = 0;
    uint32_t length = htonl(strlen(value));
    sendAll(&type, 1);
    sendAll(&length, 4);
    sendAll(value, strlen(value));
}

static void changed(NSInteger before) {
    for (int i = 0; i < 300 && board.changeCount == before; ++i) pump(10);
    CHECK(board.changeCount != before);
}

static NSString *verify(NSData *original) {
    NSPasteboardItem *item = board.pasteboardItems.firstObject;
    CHECK([item dataForType:NSPasteboardTypePNG].length);
    CHECK([board canReadObjectForClasses:@[NSImage.class] options:@{}]);
    CHECK([[[NSImage alloc] initWithPasteboard:board] isValid]);
    NSString *file = [NSURL URLWithString:[item stringForType:NSPasteboardTypeFileURL]].path;
    CHECK(file && [[NSData dataWithContentsOfFile:file] isEqualToData:original]);
    printf("FILE %s\n", file.fileSystemRepresentation);
    CHECK([item.types indexOfObjectPassingTest:^BOOL(NSString *type, NSUInteger i, BOOL *stop) {
        return [[item dataForType:type] isEqualToData:original];
    }] != NSNotFound);
    return file;
}

static void testParser(void) {
    struct sc_device_msg msg;
    uint8_t bytes[] = {3, 1, 0, 0, 0, 1, 42};
    for (int i = 0; i < 7; ++i) CHECK(!sc_device_msg_deserialize(bytes, i, &msg));
    CHECK(sc_device_msg_deserialize(bytes, 7, &msg) == 7 && msg.image.data[0] == 42);
    bytes[3] = 1;
    CHECK(sc_device_msg_deserialize(bytes, 7, &msg) == -1); // 65537
    bytes[3] = 0;
    bytes[1] = 0;
    CHECK(sc_device_msg_deserialize(bytes, 7, &msg) == -1); // payload on BEGIN
    bytes[1] = 5;
    bytes[5] = 0;
    CHECK(sc_device_msg_deserialize(bytes, 7, &msg) == -1);
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        CHECK(argc >= 2);
        NSString *name = NSProcessInfo.processInfo.environment[@"PHONE_TEST_PASTEBOARD"];
        CHECK([name hasPrefix:@"phone.test."]);
        board = [NSPasteboard pasteboardWithName:name];
        CHECK(board);
        Method method = class_getClassMethod(NSPasteboard.class, @selector(generalPasteboard));
        CHECK(method && method_setImplementation(method, (IMP)testBoard));
        CHECK(NSPasteboard.generalPasteboard == board);
        testParser();
        SDL_SetHint(SDL_HINT_MAC_BACKGROUND_APP, "1");
        CHECK(SDL_Init(SDL_INIT_VIDEO) && sc_main_thread_init());
        int pair[2];
        CHECK(!socketpair(AF_UNIX, SOCK_STREAM, 0, pair));
        writer = pair[0];
        struct sc_socket_wrapper sock = {.socket = pair[1], .closed = ATOMIC_FLAG_INIT};
        struct sc_receiver receiver;
        struct sc_receiver_callbacks cbs = {.on_ended = ended};
        CHECK(sc_receiver_init(&receiver, &sock, &cbs, NULL) && sc_receiver_start(&receiver));

        NSData *png = [NSData dataWithContentsOfFile:@(argv[1])];
        CHECK(png.length > 65536);
        [board clearContents];
        NSInteger before = board.changeCount;
        NSString *replay = NSProcessInfo.processInfo.environment[@"PHONE_TEST_WIRE"];
        if (replay) {
            NSData *wire = [NSData dataWithContentsOfFile:replay];
            CHECK(wire.length > png.length);
            sendAll(wire.bytes, wire.length);
        } else picture(png, 2);
        changed(before);
        NSString *first = verify(png);
        puts("OK file and application image");

        before = board.changeCount;
        picture(png, 2);
        changed(before);
        CHECK(![first isEqualToString:verify(png)]);
        before = board.changeCount;
        picture(png, 3);
        picture(png, 4);
        picture([@"invalid" dataUsingEncoding:NSUTF8StringEncoding], 2);
        picture([png subdataWithRange:NSMakeRange(0, png.length / 2)], 2);
        pump(150);
        CHECK(before == board.changeCount);
        part(0, NULL, 0);
        part(1, png.bytes, 65536);
        pump(100);
        [board clearContents];
        CHECK([board setString:@"new Mac copy" forType:NSPasteboardTypeString]);
        before = board.changeCount;
        for (size_t i = 65536; i < png.length; i += 65536)
            part(1, (const uint8_t *)png.bytes + i, MIN(65536, png.length - i));
        part(2, NULL, 0);
        pump(250);
        CHECK(before == board.changeCount && [[board stringForType:NSPasteboardTypeString] isEqual:@"new Mac copy"]);
        puts("OK repeat, cancelled, invalid and newer Mac copy");

        part(0, NULL, 0);
        part(1, png.bytes, 65536);
        text("中文 👩‍💻");
        part(2, NULL, 0);
        changed(before);
        CHECK([[board stringForType:NSPasteboardTypeString] isEqual:@"中文 👩‍💻"]);
        text("next");
        picture(png, 2);
        for (int i = 0; i < 300 && ![board.types containsObject:NSPasteboardTypeFileURL]; ++i) pump(10);
        verify(png);
        before = board.changeCount;
        text("next");
        changed(before);
        CHECK([[board stringForType:NSPasteboardTypeString] isEqual:@"next"]);
        puts("OK image to text, text to image, repeated text");

        for (int i = 2; i < argc; ++i) {
            NSData *image = [NSData dataWithContentsOfFile:@(argv[i])];
            CHECK(image.length);
            before = board.changeCount;
            picture([image subdataWithRange:NSMakeRange(0, image.length / 2)], 2);
            pump(100);
            CHECK(before == board.changeCount);
            picture(image, 2);
            changed(before);
            verify(image);
            pump(180); // let the independent reader finish before the next copy
        }
        before = board.changeCount;
        picture(png, 2);
        changed(before);
        NSString *last = verify(png);
        before = board.changeCount;
        part(0, NULL, 0);
        part(1, png.bytes, 1234);
        close(pair[0]);
        sc_receiver_join(&receiver);
        sc_main_thread_stop();
        CHECK(!failed && before == board.changeCount);
        sc_receiver_destroy(&receiver);
        sc_main_thread_destroy();
        close(pair[1]);
        SDL_Quit();
        CHECK([verify(png) isEqualToString:last]);
        puts("OK disconnect and incomplete image");
    }
    return 0;
}
