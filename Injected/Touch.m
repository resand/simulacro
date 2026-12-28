// A real touch, for what has no other way in: a view with a gesture recognizer (UIKit) or `onTapGesture`
// (SwiftUI), a table or collection cell. Controls and accessibility elements are still activated directly
// (Agent.m): that does not depend on any of this.
//
// The touch is not built by hand: a digitizer event, the kind a finger on the glass produces, is put in the
// application's own event queue, and UIKit makes the touch from it as it does with a real one. (A hand-made
// UITouch sent with `sendEvent:` reached UIKit recognizers but not SwiftUI gestures: seen in TestApp, iOS 27.)
//
// ponytail: private UIKit, IOKit and BackBoardServices calls, the ones UI test libraries use. Each is looked up
// before use: on a system where one is gone the tap reports it could not be done instead of crashing. One
// finger: a tap, two in a row or a long press; drags are still done by moving the scroll view.
#import <UIKit/UIKit.h>
#import <mach/mach_time.h>
#import <dlfcn.h>

typedef struct __IOHIDEvent *IOHIDEventRef;

@interface UIWindow (SMCPrivate)
- (uint32_t)_contextId;
@end

@interface UIApplication (SMCPrivate)
- (void)_enqueueHIDEvent:(IOHIDEventRef)event;
@end

static BOOL SMCEnqueueFinger(UIWindow *window, CGPoint point, BOOL touching) {
    static IOHIDEventRef (*hand)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t, uint32_t, uint32_t, double, double, double,
                                 double, double, Boolean, Boolean, uint32_t);
    static IOHIDEventRef (*finger)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t, double, double, double, double, double,
                                   Boolean, Boolean, uint32_t);
    static void (*setInteger)(IOHIDEventRef, uint32_t, long);
    static void (*setSender)(IOHIDEventRef, uint64_t);
    static void (*append)(IOHIDEventRef, IOHIDEventRef, uint32_t);
    static void (*setInfo)(IOHIDEventRef, uint32_t, Boolean, Boolean, CFStringRef, double, float);
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
        void *backboard = dlopen("/System/Library/PrivateFrameworks/BackBoardServices.framework/BackBoardServices", RTLD_LAZY);
        hand = dlsym(iokit, "IOHIDEventCreateDigitizerEvent");
        finger = dlsym(iokit, "IOHIDEventCreateDigitizerFingerEvent");
        setInteger = dlsym(iokit, "IOHIDEventSetIntegerValue");
        setSender = dlsym(iokit, "IOHIDEventSetSenderID");
        append = dlsym(iokit, "IOHIDEventAppendEvent");
        setInfo = dlsym(backboard, "BKSHIDEventSetDigitizerInfo");
    });
    UIApplication *app = UIApplication.sharedApplication;
    if (!hand || !finger || !setInteger || !setSender || !append || !setInfo) return NO;
    if (![app respondsToSelector:@selector(_enqueueHIDEvent:)] || ![window respondsToSelector:@selector(_contextId)]) return NO;
    uint64_t now = mach_absolute_time();
    const uint32_t range = 1, touch = 2, displayIntegrated = (11 << 16) | 25;
    CGPoint onScreen = [window convertPoint:point toWindow:nil];
    IOHIDEventRef event = hand(kCFAllocatorDefault, now, 3 /* hand */, 0, 0, touch, 0, 0, 0, 0, 0, 0, false, touching, 0);
    if (!event) return NO;
    setInteger(event, displayIntegrated, 1);
    setSender(event, 0x0000000123456789);
    IOHIDEventRef one = finger(kCFAllocatorDefault, now, 1, 2, range | touch, onScreen.x, onScreen.y, 0, 0, 0, touching, touching, 0);
    if (one) {
        setInteger(one, displayIntegrated, 1);
        append(event, one, 0);
        CFRelease(one);
    }
    setInfo(event, [window _contextId], false, false, NULL, 0, 0); // which window the touch is for
    [app _enqueueHIDEvent:event];
    CFRelease(event);
    return one != NULL;
}

/// Puts a finger down on that point of the window and lifts it after `hold` seconds; `times` taps, one after another.
/// NO if this system does not allow it.
BOOL SMCTouchTap(UIWindow *window, CGPoint point, double hold, NSInteger times) {
    @try {
        if (!SMCEnqueueFinger(window, point, YES)) return NO;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(hold * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            @try { SMCEnqueueFinger(window, point, NO); } @catch (NSException *exception) {}
            if (times < 2) return;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.08 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
                SMCTouchTap(window, point, hold, times - 1);
            });
        });
        return YES;
    } @catch (NSException *exception) {
        return NO;
    }
}
