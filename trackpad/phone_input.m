// SDL's Cocoa text client runs the current Mac input method. Only committed
// text crosses the scrcpy control socket. Never replace the Mac pasteboard.
#import <AppKit/AppKit.h>
#undef MIN
#undef MAX
#include "phone_input.h"
#include "screen.h"
#include "events.h"
#include "shortcut_mod.h"
#include "util/log.h"

// SDL indexes Unicode scalars. AppKit uses UTF-16 ranges.
static NSUInteger advance(const char **str, int count) {
    NSUInteger length = 0;
    while (**str && count-- > 0) {
        length += SDL_StepUTF8(str, NULL) > 0xffff ? 2 : 1;
    }
    return length;
}

// A non-key child window stays above the video without taking keyboard focus
// away from SDL's NSTextInputClient. macOS draws the actual candidates.
@interface PhonePreedit : NSView
@property(nonatomic, copy) NSAttributedString *text;
@property(nonatomic) CGFloat caret;
@end

@implementation PhonePreedit
- (void)drawRect:(NSRect)dirtyRect {
    NSRect bounds = self.bounds;
    [NSColor.windowBackgroundColor setFill];
    [[NSBezierPath bezierPathWithRoundedRect:bounds xRadius:7 yRadius:7] fill];
    NSRect line = NSInsetRect(bounds, 9, 0);
    NSRectClip(line);
    CGFloat x = NSMinX(line) - MAX(0, self.caret - NSWidth(line) + 2);
    [self.text drawAtPoint:NSMakePoint(x, floor((NSHeight(bounds) - self.text.size.height) / 2))];
    [NSColor.controlAccentColor setFill];
    NSRectFill(NSMakeRect(floor(x + self.caret), 6, 1.5, NSHeight(bounds) - 12));
}
@end

// scrcpy has one mirror window. All of these callbacks run on its main thread.
static NSWindow *mirror;
static NSPanel *panel;
static PhonePreedit *preview;
static NSPoint anchor;
static bool composing;

static void position(struct sc_screen *screen) {
    NSSize size = mirror.contentView.bounds.size;
    CGFloat width = MIN(MAX(48, ceil(preview.text.size.width) + 24), MAX(48, size.width - 12));
    CGFloat x = MAX(6, MIN(anchor.x * size.width - 9, size.width - width - 6));
    CGFloat y = MAX(6, MIN(anchor.y * size.height - 42, size.height - 36));
    SDL_Rect rect = {(int)x, (int)y, 1, 30};
    SDL_SetTextInputArea(screen->window, &rect, 0);
    if (composing) {
        NSRect frame = NSMakeRect(rect.x, size.height - rect.y - rect.h, width, rect.h);
        [panel setFrame:[mirror convertRectToScreen:frame] display:YES];
    }
}

static void hide_preview(void) {
    composing = false;
    [mirror removeChildWindow:panel];
    [panel orderOut:nil];
    preview.text = nil;
}

static void cancel_composition(void) {
    if (!composing) return;
    hide_preview();
    id client = mirror.firstResponder;
    if ([client conformsToProtocol:@protocol(NSTextInputClient)] && [client hasMarkedText]) {
        [[client inputContext] discardMarkedText];
        [client unmarkText];
    }
}

static void show_preview(struct sc_screen *screen, const SDL_TextEditingEvent *edit) {
    const char *p = edit->text;
    NSString *text = p ? [NSString stringWithUTF8String:p] : nil;
    if (!text.length) {
        if (composing) hide_preview();
        return;
    }
    NSUInteger start = edit->start < 0 ? text.length : advance(&p, edit->start);
    NSUInteger length = edit->start < 0 ? 0 : advance(&p, edit->length);
    NSMutableAttributedString *line = [[NSMutableAttributedString alloc] initWithString:text
        attributes:@{NSFontAttributeName: [NSFont systemFontOfSize:15],
                     NSForegroundColorAttributeName: NSColor.labelColor}];
    if (length) {
        [line addAttribute:NSBackgroundColorAttributeName value:NSColor.selectedTextBackgroundColor
                     range:NSMakeRange(start, length)];
    }
    preview.text = line;
    preview.caret = [line attributedSubstringFromRange:NSMakeRange(0, start + length)].size.width;
    preview.needsDisplay = YES;
    composing = true;
    position(screen);
    if (!panel.parentWindow) [mirror addChildWindow:panel ordered:NSWindowAbove];
}

static bool commit(struct sc_screen *screen, const SDL_TextInputEvent *input) {
    if (composing) hide_preview();
    const char *text = input->text;
    if (!text || !*text || screen->paused || screen->disconnected ||
            !screen->window_shown || !mirror.keyWindow) return true;
    // Keep shortcuts local, including the existing clipboard/image shortcuts.
    uint16_t mods = sc_sdl_mod_normalize(SDL_GetModState());
    if ((mods & (SDL_KMOD_GUI | SDL_KMOD_CTRL)) ||
        sc_shortcut_mods_is_shortcut_mod(screen->im.sdl_shortcut_mods, mods)) return true;
    // --prefer-text handles ordinary typing without touching either clipboard.
    const unsigned char *p = (const unsigned char *)text;
    while (*p >= ' ' && *p < 0x7f) ++p;
    if (!*p && p - (const unsigned char *)text <= SC_CONTROL_MSG_INJECT_TEXT_MAX_LENGTH) return false;
    size_t length = strlen(text);
    if (length > SC_CONTROL_MSG_CLIPBOARD_TEXT_MAX_LENGTH) {
        LOGW("phone: input too long to paste");
        return true;
    }
    // Apple Pinyin can emit the word and its punctuation as two text events
    // for one key. Paste them together before Android reads the clipboard.
    // Never read across another key, click or focus event, or wait for input.
    SDL_Event next;
    NSMutableString *joined = nil;
    while (SDL_PeepEvents(&next, 1, SDL_PEEKEVENT, SDL_EVENT_FIRST, SDL_EVENT_MOUSE_WHEEL) == 1 &&
           next.type == SDL_EVENT_TEXT_INPUT && next.text.windowID == input->windowID &&
           next.text.text && length + strlen(next.text.text) <= SC_CONTROL_MSG_CLIPBOARD_TEXT_MAX_LENGTH) {
        if (!joined) joined = [NSMutableString stringWithUTF8String:text];
        if (SDL_PeepEvents(&next, 1, SDL_GETEVENT, SDL_EVENT_TEXT_INPUT, SDL_EVENT_TEXT_INPUT) != 1) break;
        [joined appendString:[NSString stringWithUTF8String:next.text.text]];
        length += strlen(next.text.text);
    }
    struct sc_control_msg msg = {
        .type = SC_CONTROL_MSG_TYPE_SET_CLIPBOARD,
        .set_clipboard = {.sequence = SC_SEQUENCE_INVALID, .paste = true,
                          .text = strdup(joined ? joined.UTF8String : text)},
    };
    if (!msg.set_clipboard.text || !sc_controller_push_msg(screen->controller, &msg)) {
        free(msg.set_clipboard.text);
        LOGW("phone: could not send committed text");
    }
    return true;
}

void phone_input_install(struct sc_screen *screen) {
    if (!getenv("PHONE_MAC_INPUT") || !screen->video || screen->im.camera ||
            !screen->controller || !screen->im.kp || screen->im.kp->hid) return;
    mirror = (__bridge NSWindow *)SDL_GetPointerProperty(
        SDL_GetWindowProperties(screen->window), SDL_PROP_WINDOW_COCOA_WINDOW_POINTER, NULL);
    if (!mirror) return;
    anchor = NSMakePoint(0.12, 0.75);
    panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 48, 30)
        styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
        backing:NSBackingStoreBuffered defer:YES];
    panel.opaque = NO;
    panel.backgroundColor = NSColor.clearColor;
    panel.hasShadow = YES;
    panel.ignoresMouseEvents = YES;
    panel.collectionBehavior = NSWindowCollectionBehaviorFullScreenAuxiliary;
    preview = [[PhonePreedit alloc] initWithFrame:panel.contentView.bounds];
    panel.contentView = preview;
    position(screen);
    LOGI("phone: Mac input enabled");
}

bool phone_input_handle_event(struct sc_screen *screen, const SDL_Event *event) {
    if (!mirror) return false;
    switch (event->type) {
        case SC_EVENT_DEVICE_DISCONNECTED:
        case SDL_EVENT_WINDOW_FOCUS_LOST:
            cancel_composition();
            break;
        case SDL_EVENT_WINDOW_RESIZED:
        case SDL_EVENT_WINDOW_FOCUS_GAINED:
            position(screen);
            break;
        case SDL_EVENT_MOUSE_BUTTON_DOWN: {
            cancel_composition();
            NSSize size = mirror.contentView.bounds.size;
            if (size.width && size.height && event->button.button == SDL_BUTTON_LEFT) {
                anchor = NSMakePoint(event->button.x / size.width, event->button.y / size.height);
                position(screen);
            }
            break;
        }
        case SDL_EVENT_TEXT_EDITING:
            if (mirror.keyWindow && !screen->paused && !screen->disconnected) {
                show_preview(screen, &event->edit);
            }
            return true;
        case SDL_EVENT_TEXT_INPUT:
            return commit(screen, &event->text);
        case SDL_EVENT_KEY_DOWN:
        case SDL_EVENT_KEY_UP: {
            SDL_Keycode key = event->key.key;
            SDL_Keymod mod = event->key.mod;
            // Don't switch the phone IME as a side effect of switching on Mac.
            if (key == SDLK_CAPSLOCK || key == SDLK_LSHIFT || key == SDLK_RSHIFT ||
                key == SDLK_LCTRL || key == SDLK_RCTRL ||
                (key == SDLK_SPACE && (mod & SDL_KMOD_CTRL))) return true;
            if (sc_shortcut_mods_is_shortcut_mod(screen->im.sdl_shortcut_mods, mod)) {
                if (event->type == SDL_EVENT_KEY_DOWN) cancel_composition();
                return false;
            }
            // Candidate navigation, correction and confirmation belong to macOS.
            return composing;
        }
    }
    return false;
}

void phone_input_remove(void) {
    if (!mirror) return;
    if (composing) hide_preview();
    preview = nil;
    panel = nil;
    mirror = nil;
}
