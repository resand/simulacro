// Whether the app is made with Flutter, its engine, and the names of what is on screen. See Flutter.h.
#import "Flutter.h"

void SMCScreenMayHaveChanged(void); // Events.m

@interface NSObject (SMCFlutter) // FlutterEngine and FlutterViewController, asked for only after `respondsToSelector:`
- (id)engine;
- (NSURL *)vmServiceUrl;
- (void)ensureSemanticsEnabled;
- (id)parent;
@end

/// Whether the app carries Flutter's engine. Known before any of its classes is used.
BOOL SMCIsFlutter(void) {
    static BOOL flutter;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        flutter = [NSFileManager.defaultManager fileExistsAtPath:[NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:@"Flutter.framework"]];
    });
    return flutter;
}

static id SMCEngine(UIViewController *controller, NSInteger depth) {
    if (!controller || depth > 12) return nil;
    if ([controller isKindOfClass:NSClassFromString(@"FlutterViewController")] && [controller respondsToSelector:@selector(engine)]) return [controller engine];
    for (UIViewController *child in controller.childViewControllers) {
        id engine = SMCEngine(child, depth + 1);
        if (engine) return engine;
    }
    return SMCEngine(controller.presentedViewController, depth + 1);
}

/// Waits for the engine and its VM service, then stops looking.
// ponytail: the first engine only; an app that opens several shows the requests of all (they share the VM) and the
// names of the first one's screens.
static void SMCLookForEngine(int turn) {
    static BOOL named, followed;
    @try {
        id engine = nil;
        for (UIScene *scene in UIApplication.sharedApplication.connectedScenes)
            if ([scene isKindOfClass:UIWindowScene.class])
                for (UIWindow *window in ((UIWindowScene *)scene).windows) if (!engine) engine = SMCEngine(window.rootViewController, 0);
        if (engine && !named && [engine respondsToSelector:@selector(ensureSemanticsEnabled)]) { named = YES; [engine ensureSemanticsEnabled]; }
        NSURL *service = engine && !followed && [engine respondsToSelector:@selector(vmServiceUrl)] ? [engine vmServiceUrl] : nil;
        if (service) { followed = YES; SMCFollowDart(service); }
    } @catch (NSException *exception) {}
    if (named && followed) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, turn < 500 ? NSEC_PER_SEC / 50 : 2 * (int64_t)NSEC_PER_SEC), dispatch_get_main_queue(), ^{ SMCLookForEngine(turn + 1); });
}

/// Scrolls what is under a point as VoiceOver would: Flutter has no scroll view to move. The element there, or the
/// first thing around it that scrolls that way.
BOOL SMCFlutterScroll(id element, UIAccessibilityScrollDirection direction) {
    for (id each = element; [each isKindOfClass:NSClassFromString(@"SemanticsObject")]; each = [each parent])
        if ([each accessibilityScroll:direction]) return YES;
    return NO;
}

void SMCFlutterInstall(void) {
    if (!SMCIsFlutter()) return;
    SMCPauseAtStart();
    dispatch_async(dispatch_get_main_queue(), ^{
        SMCTypingInstall();
        // A new screen is, for UIKit, the same view: its names changing is what tells.
        [NSNotificationCenter.defaultCenter addObserverForName:@"FlutterSemanticsUpdate" object:nil queue:NSOperationQueue.mainQueue
                                                    usingBlock:^(NSNotification *note) { SMCScreenMayHaveChanged(); }];
        SMCLookForEngine(0);
    });
}
