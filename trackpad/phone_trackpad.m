// Compiled into the private scrcpy client. AppKit delivers only this process's events.
#import <AppKit/AppKit.h>
#undef MIN
#undef MAX
#include "phone_trackpad.h"
#include "screen.h"
#include "util/log.h"

@interface PhoneTrackpad : NSObject {
@public
    struct sc_screen *screen;
    NSWindow *window;
    id monitor;
    BOOL tracking, pressed, ignoreMomentum;
    NSPoint anchor, point;
    NSRect bounds;
    struct sc_position last;
    enum sc_orientation orientation;
}
- (NSEvent *)handle:(NSEvent *)event;
- (void)finish;
@end

@implementation PhoneTrackpad
- (NSRect)videoBounds {
    SDL_FRect r = screen->rect;
    return NSIntersectionRect(NSMakeRect(r.x, r.y, r.w, r.h),
                              NSMakeRect(0, 0, NSWidth(window.contentView.bounds),
                                               NSHeight(window.contentView.bounds)));
}

- (void)emit:(enum sc_touch_action)action {
    if (action != SC_TOUCH_ACTION_UP) {
        last.screen_size = screen->frame_size;
        last.point = sc_screen_convert_window_to_frame_coords(screen, floor(point.x), floor(point.y));
        // At the far edge a rotated frame may yield exactly width or height.
        last.point.x = MAX(0, MIN(last.point.x, last.screen_size.width - 1));
        last.point.y = MAX(0, MIN(last.point.y, last.screen_size.height - 1));
    }
    struct sc_touch_event touch = {
        .action = action, .pointer_id = SC_POINTER_ID_GENERIC_FINGER,
        .position = last, .pressure = action == SC_TOUCH_ACTION_UP ? 0.f : 1.f,
    };
    screen->im.mp->ops->process_touch(screen->im.mp, &touch);
}

- (void)finish {
    if (pressed) [self emit:SC_TOUCH_ACTION_UP];
    tracking = pressed = NO;
}

- (void)windowChanged:(NSNotification *)note {
    [self finish];
}

- (NSEvent *)handle:(NSEvent *)event {
    if (event.type != NSEventTypeScrollWheel) {
        [self finish]; // Release before a real click or pinch goes to SDL.
        return event;
    }
    if (event.window != window || !window.keyWindow || !event.hasPreciseScrollingDeltas)
        return event;
    if (event.momentumPhase != NSEventPhaseNone)
        return ignoreMomentum ? nil : event;
    if (event.phase == NSEventPhaseNone) return event; // Physical wheel without gesture phases.
    if (event.phase & (NSEventPhaseBegan | NSEventPhaseMayBegin)) {
        [self finish];
        ignoreMomentum = NO;
        if (!screen->window_shown || screen->paused || screen->disconnected ||
            screen->is_icon_active || [NSEvent pressedMouseButtons] ||
            (event.modifierFlags & (NSEventModifierFlagControl | NSEventModifierFlagOption |
                                    NSEventModifierFlagCommand | NSEventModifierFlagShift)))
            return event;
        bounds = [self videoBounds];
        NSView *view = window.contentView;
        NSPoint p = [view convertPoint:event.locationInWindow fromView:nil];
        anchor = NSMakePoint(p.x, view.isFlipped ? p.y : NSHeight(view.bounds) - p.y);
        if (!NSPointInRect(anchor, bounds)) return event;
        point = anchor;
        orientation = screen->orientation;
        tracking = ignoreMomentum = YES;
    }
    if (!tracking) return ignoreMomentum ? nil : event;
    if ((event.phase & NSEventPhaseCancelled) || screen->paused || screen->disconnected ||
        screen->is_icon_active || orientation != screen->orientation ||
        !NSEqualRects(bounds, [self videoBounds]) ||
        (pressed && (last.screen_size.width != screen->frame_size.width ||
                     last.screen_size.height != screen->frame_size.height))) {
        [self finish];
        return nil;
    }

    // In top-left window coordinates, natural scrolling supplies finger direction.
    // Undo the system preference for traditional scrolling so the finger still leads.
    const CGFloat gain = event.isDirectionInvertedFromDevice ? 0.65 : -0.65;
    NSPoint next = NSMakePoint(
        MAX(NSMinX(bounds), MIN(NSMaxX(bounds) - 1, point.x + gain * event.scrollingDeltaX)),
        MAX(NSMinY(bounds), MIN(NSMaxY(bounds) - 1, point.y + gain * event.scrollingDeltaY)));
    BOOL moved = !NSEqualPoints(next, point);
    point = next;
    if (!pressed && hypot(point.x - anchor.x, point.y - anchor.y) >= 4) {
        point = anchor;
        [self emit:SC_TOUCH_ACTION_DOWN];
        pressed = YES;
        point = next;
        moved = YES;
    }
    if (pressed && moved) [self emit:SC_TOUCH_ACTION_MOVE];
    if (event.phase & NSEventPhaseEnded) [self finish];
    return nil; // Consume the original wheel; Android handles any fling after UP.
}
@end

static PhoneTrackpad *mapper;

void phone_trackpad_install(struct sc_screen *screen) {
    if (getenv("PHONE_NATIVE_WHEEL")) return;
    if (!screen->video || screen->im.camera || !screen->im.mp || !screen->im.mp->ops->process_touch) return;
    NSWindow *window = (__bridge NSWindow *)SDL_GetPointerProperty(
        SDL_GetWindowProperties(screen->window), SDL_PROP_WINDOW_COCOA_WINDOW_POINTER, NULL);
    if (!window) return;
    mapper = [PhoneTrackpad new];
    mapper->screen = screen;
    mapper->window = window;
    NSEventMask mask = NSEventMaskScrollWheel | NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown |
                       NSEventMaskOtherMouseDown | NSEventMaskMagnify | NSEventMaskRotate;
    mapper->monitor = [NSEvent addLocalMonitorForEventsMatchingMask:mask handler:^NSEvent *(NSEvent *event) {
        return [mapper handle:event];
    }];
    for (NSNotificationName name in @[NSWindowDidResignKeyNotification, NSWindowDidResizeNotification,
                                      NSWindowWillCloseNotification]) {
        [NSNotificationCenter.defaultCenter addObserver:mapper selector:@selector(windowChanged:)
                                                   name:name object:window];
    }
    LOGI("phone: two-finger touch mapping enabled");
}

void phone_trackpad_remove(void) {
    if (!mapper) return;
    [mapper finish];
    [NSEvent removeMonitor:mapper->monitor];
    [NSNotificationCenter.defaultCenter removeObserver:mapper];
    mapper = nil;
}
